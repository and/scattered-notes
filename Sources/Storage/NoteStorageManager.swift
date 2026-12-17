import Foundation
import Combine
import CryptoKit
import SwiftUI

@MainActor
public final class NoteStorageManager: ObservableObject {
    #if os(iOS)
    // The phone shows its first screen at once and fills in the notes: see `readNotesInBackground`
    public static let shared = NoteStorageManager(readsInBackground: true)
    #else
    public static let shared = NoteStorageManager()
    #endif
    
    @Published public private(set) var notes: [Note] = [] {
        didSet {
            allAgendaItems = nil
            // The indexes of the notes as they were stay, to be built on: see `linkIndex`
            linkIndexIsCurrent = false
            relatedIndexIsCurrent = false
        }
    }
    @Published public private(set) var projects: [ProjectArea] = []
    
    private let settings: AppSettings
    #if os(macOS)
    private var folderWatcher: FolderWatcher?
    #endif
    private var iCloudWatcher: ICloudWatcher?
    /// How many of the app's own writes are still settling. Folder events that come in meanwhile are
    /// mostly the app's own, so the reload waits until the last one settles instead of running now
    private var internalOperations = 0
    /// A folder event came in during the app's own write; reload once it settles, so a note changed by
    /// another device at that moment is never missed
    private var reloadPending = false
    private var cancellables = Set<AnyCancellable>()
    private let enableFileWatcher: Bool
    private let tidiesFolder: Bool

    /// Parsed notes by file path, reused by `loadAll()` while a file's modification date and size are
    /// unchanged, so a reload only reads the files that changed
    private struct CachedFile {
        let modified: Date
        let size: Int
        let note: Note
    }
    private var fileCache: [String: CachedFile] = [:]

    /// How many notes are not shown yet because iCloud keeps them only in the cloud (a Mac short of
    /// space removes the local copies). Reading such a file waits for its download, about a second
    /// each and one at a time, so `loadAll()` asks iCloud for all of them at once instead and shows
    /// each note when it has arrived.
    @Published public private(set) var notesWaitingForICloud = 0
    /// True when notes have been asked for from iCloud and none has arrived for a while, as when the
    /// device is offline. The notes are then not "on their way".
    @Published public private(set) var iCloudIsNotAnswering = false
    /// The files the last `loadAll()` left unread because they are only in iCloud
    private var filesOnlyInICloud: [URL] = []
    private var iCloudWait: Task<Void, Never>?
    /// The note files the last look at iCloud found with versions it could not merge
    private var filesWithConflicts: [URL] = []
    private var lookingForConflicts = false
    private var lookForConflictsAgain = false
    private var keepingConflictVersions = false

    /// Agenda items per note, valid while the note's text and update time are unchanged, because the
    /// update time decides what relative words without a `📅` marker resolve to
    private struct CachedAgenda {
        let content: String
        let updatedAt: Date
        /// The day the items were made on: a repeating to-do has a different set of days each day
        let day: Date
        let items: [AgendaItem]
    }
    private var agendaCache: [UUID: CachedAgenda] = [:]
    private var allAgendaItems: [AgendaItem]?
    private var allAgendaDay: Date?
    private var linkIndexCache: NoteLinkIndex?
    private var relatedIndexCache: RelatedIndex?
    private var linkIndexIsCurrent = false
    private var relatedIndexIsCurrent = false

    /// Which notes look related to which, brought up to date the first time it is asked for after the
    /// notes change. Only the notes that changed are read again.
    public var relatedIndex: RelatedIndex {
        if relatedIndexIsCurrent, let cached = relatedIndexCache { return cached }
        let built = RelatedIndex(notes: notes, reusing: relatedIndexCache)
        relatedIndexCache = built
        relatedIndexIsCurrent = true
        return built
    }

    /// Which notes mention which, brought up to date the first time it is asked for after the notes
    /// change. Only the notes that changed are read again, unless a title changed.
    public var linkIndex: NoteLinkIndex {
        if linkIndexIsCurrent, let cached = linkIndexCache { return cached }
        let built = NoteLinkIndex(notes: notes, reusing: linkIndexCache)
        linkIndexCache = built
        linkIndexIsCurrent = true
        return built
    }

    /// The `@people` of each note, valid while its text is unchanged, so the sidebar does not rescan
    /// every note's text each time one note is saved
    private struct CachedPeople {
        let content: String
        let names: [String]
    }
    private var peopleCache: [UUID: CachedPeople] = [:]
    
    /// True from launch until the notes have been read for the first time, when they are read in the
    /// background. Until then `notes` is empty, which does not mean there are none.
    @Published public private(set) var isReadingNotes = false
    private var firstRead: Task<Void, Never>?

    /// Returns once the notes have been read for the first time
    public func whenNotesAreRead() async {
        await firstRead?.value
    }

    /// `readsInBackground`: the first read of the folder, which opens every note's file, runs off the
    /// main thread, so the first screen is there at once however many notes there are. `notes` fills in
    /// when it is done (see `isReadingNotes`).
    ///
    /// `tidiesFolder`: whether reading the folder also settles iCloud conflicts and moves notes out of old areas.
    /// Off for the server for AI apps, which runs beside the app: two processes doing it would make copies twice.
    public init(settings: AppSettings = .shared, enableFileWatcher: Bool = true, readsInBackground: Bool = false, tidiesFolder: Bool = true) {
        self.settings = settings
        self.tidiesFolder = tidiesFolder
        self.enableFileWatcher = enableFileWatcher
        setupDirectories()
        if readsInBackground {
            readNotesInBackground()
        } else {
            loadAll()
        }
        if enableFileWatcher {
            startWatching()
            #if os(macOS)
            reloadOnActivationAndWake()
            #endif
        }
        
        // Listen for directory changes in settings
        // @Published emits on willSet, so hop to the next main-queue turn to read the new value
        settings.$notesDirectoryURL
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.setupDirectories()
                self.loadAll()
                if self.enableFileWatcher {
                    self.startWatching()
                }
            }
            .store(in: &cancellables)
    }
    
    public func stopWatching() {
        #if os(macOS)
        folderWatcher?.stop()
        folderWatcher = nil
        #endif
        iCloudWatcher?.stop()
        iCloudWatcher = nil
    }
    
    // MARK: - Directory Structure
    public var rootURL: URL {
        settings.notesDirectoryURL
    }
    
    public var inboxURL: URL {
        rootURL.appendingPathComponent("Inbox", isDirectory: true)
    }
    
    public var projectsURL: URL {
        rootURL.appendingPathComponent("Projects", isDirectory: true)
    }
    
    /// Where areas were kept before tags replaced them; see `migrateAreasToTags()`
    var areasURL: URL {
        rootURL.appendingPathComponent("Areas", isDirectory: true)
    }
    
    
    /// Creates only the notes folder. Inbox/ and Projects/ are made when a note or project first needs
    /// them, so a folder shared with Obsidian doesn't fill up with empty folders.
    public func setupDirectories() {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: rootURL.path) {
            try? fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true, attributes: nil)
        }
    }

    /// The app's own folders, never read as loose project folders
    private static let appFolders: Set<String> = ["inbox", "projects", "areas", Attachments.folderName]

    /// Top-level folders of the notes folder that hold notes but aren't the app's own, as an Obsidian
    /// vault has. Each shows as a project of the same name and its notes stay where they are.
    /// By name in lower case, with where the folder is: at the top of the notes folder, or inside a
    /// vault's own Areas/ folder (see `loadAll`).
    private var looseFolders: [String: URL] = [:]

    private func discoverLooseFolders() -> [ProjectArea] {
        let fileManager = FileManager.default
        guard let dirs = try? fileManager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return dirs.compactMap { dir -> ProjectArea? in
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  !Self.appFolders.contains(dir.lastPathComponent.lowercased()) else { return nil }
            let files = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            guard files.contains(where: { $0.pathExtension.lowercased() == "md" }) else { return nil }
            return project(at: dir)
        }
    }

    /// The project a folder is, with the icon and pin kept in its `.metadata.json`
    private func project(at dir: URL) -> ProjectArea {
        let metadata = localData(at: dir.appendingPathComponent(".metadata.json"))
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        return ProjectArea(name: dir.lastPathComponent, type: .project, customIcon: metadata["icon"], isPinned: metadata["pinned"] == "true")
    }

    private func isLooseFolder(_ name: String) -> Bool {
        looseFolders[name.lowercased()] != nil
    }
    
    // MARK: - Loading & Discovery
    /// How long loading took, for the phone's Settings → Diagnostics, so a slow launch can be told
    /// apart: reading the notes, building the Dashboard's items, or waiting for iCloud.
    public struct LoadStats: Sendable {
        /// Times `loadAll()` ran since launch; iCloud arrivals and folder changes each add one
        public var loadCount = 0
        public var firstLoadMilliseconds = 0.0
        public var lastLoadMilliseconds = 0.0
        /// The last time the Dashboard's items had to be rebuilt from the notes' text
        public var agendaMilliseconds = 0.0
    }
    public private(set) var loadStats = LoadStats()

    /// Reads every note's file off the main thread, then lets `loadAll()` build the lists from what was
    /// read: it finds each file already known and opens none.
    private func readNotesInBackground() {
        isReadingNotes = true
        let root = rootURL
        firstRead = Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) { Self.readNoteFiles(in: root, of: root) }.value
            guard let self else { return }
            // The folder was changed meanwhile: what was read is of the old one
            guard self.rootURL.standardizedFileURL == root.standardizedFileURL else {
                self.isReadingNotes = false
                self.loadAll()
                return
            }
            for (path, file) in read where self.fileCache[path] == nil {
                self.fileCache[path] = file
            }
            self.isReadingNotes = false
            self.loadAll()
        }
    }

    /// Every note file `loadAll()` would read, parsed: the notes folder and the folders in it, three
    /// levels down (`Areas/<name>` is the deepest). Files that are only in iCloud are left for `loadAll()`.
    private nonisolated static func readNoteFiles(in folder: URL, of root: URL, depth: Int = 0) -> [String: CachedFile] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else {
            return [:]
        }
        var result: [String: CachedFile] = [:]
        for item in items {
            let values = try? item.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                // The same way of making the folder's address as `loadAll()`, so the paths are the same text
                if depth < 2 {
                    let inner = folder.appendingPathComponent(item.lastPathComponent, isDirectory: true)
                    result.merge(readNoteFiles(in: inner, of: root, depth: depth + 1)) { first, _ in first }
                }
                continue
            }
            guard item.pathExtension.lowercased() == "md", values?.ubiquitousItemDownloadingStatus != .notDownloaded,
                  let modified = values?.contentModificationDate, let size = values?.fileSize,
                  let content = try? String(contentsOf: item, encoding: .utf8) else { continue }
            result[item.path] = CachedFile(modified: modified, size: size,
                                           note: Note.parse(from: content, fileURL: item, idWhenMissing: stableID(forFile: item, in: root)))
        }
        return result
    }

    public func loadAll() {
        // The first read is still running; it ends with this very call
        guard !isReadingNotes else { return }
        dateLogStore?.reload()
        let started = CFAbsoluteTimeGetCurrent()
        defer {
            let elapsed = (CFAbsoluteTimeGetCurrent() - started) * 1000
            loadStats.loadCount += 1
            if loadStats.loadCount == 1 { loadStats.firstLoadMilliseconds = elapsed }
            loadStats.lastLoadMilliseconds = elapsed
        }
        setupDirectories()
        let fileManager = FileManager.default
        filesOnlyInICloud = []
        defer {
            if tidiesFolder { lookForConflictVersions() }
            let waiting = filesOnlyInICloud.filter { $0.pathExtension.lowercased() == "md" }.count
            if waiting != notesWaitingForICloud { notesWaitingForICloud = waiting }
            waitForICloudDownloads()
        }
        
        // 1. Discover Projects
        var discoveredProjects: [ProjectArea] = []
        if let projectDirs = try? fileManager.contentsOfDirectory(at: projectsURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for dir in projectDirs {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue {
                    discoveredProjects.append(project(at: dir))
                }
            }
        }
        let appProjects = discoveredProjects
        let loose = discoverLooseFolders()
        looseFolders = Dictionary(loose.map { ($0.name.lowercased(), rootURL.appendingPathComponent($0.name, isDirectory: true)) }, uniquingKeysWith: { first, _ in first })
        // A loose folder named like a project in Projects/ shows once; its notes still load
        let taken = Set(appProjects.map { $0.name.lowercased() })
        discoveredProjects += loose.filter { !taken.contains($0.name.lowercased()) }
        publish(projects: discoveredProjects)
        
        // 2. Find folders left from areas, so their notes can be moved out (see migrateAreasToTags)
        let areaDirs = (try? fileManager.contentsOfDirectory(at: areasURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true } ?? []
        
        // 3. Discover Notes
        var loadedNotes: [Note] = []
        
        // Load Inbox notes
        loadedNotes.append(contentsOf: loadNotesInDirectory(inboxURL, defaultCategory: .inbox, targetName: nil))
        
        // Notes at the top of the notes folder, as in an Obsidian vault, show in the Inbox
        loadedNotes.append(contentsOf: loadNotesInDirectory(rootURL, defaultCategory: .inbox, targetName: nil))
        
        // Load Project notes
        for project in appProjects {
            let pDir = projectsURL.appendingPathComponent(project.name, isDirectory: true)
            loadedNotes.append(contentsOf: loadNotesInDirectory(pDir, defaultCategory: .project, targetName: project.name))
        }
        for folder in loose {
            let pDir = rootURL.appendingPathComponent(folder.name, isDirectory: true)
            loadedNotes.append(contentsOf: loadNotesInDirectory(pDir, defaultCategory: .project, targetName: folder.name))
        }
        
        // Notes in Areas/. One the app itself filed in an area says so in its frontmatter (`type: area`) and
        // is moved out by `migrateAreasToTags`. Any other note there is the vault's own, as in Obsidian's
        // Projects/Areas/Resources layout: it stays where it is, untouched, and shows as a project named
        // after its folder.
        for dir in areaDirs {
            let name = dir.lastPathComponent
            let found = loadNotesInDirectory(dir, defaultCategory: .project, targetName: name)
            if found.contains(where: { $0.categoryType != .area }), looseFolders[name.lowercased()] == nil {
                looseFolders[name.lowercased()] = dir
                if !discoveredProjects.contains(where: { $0.name.lowercased() == name.lowercased() }) {
                    discoveredProjects.append(project(at: dir))
                    publish(projects: discoveredProjects)
                }
            }
            loadedNotes.append(contentsOf: found)
        }
        
        // Forget files that are gone, so the cache never outgrows the folder
        let loadedPaths = Set(loadedNotes.compactMap { $0.filePath?.path })
        fileCache = fileCache.filter { loadedPaths.contains($0.key) }

        // A crash while moving a note can leave its file in two folders. Show the newest copy and
        // leave the other file on disk untouched
        var newestByID: [UUID: Note] = [:]
        for note in loadedNotes where (newestByID[note.id]?.updatedAt ?? .distantPast) <= note.updatedAt {
            newestByID[note.id] = note
        }
        loadedNotes = loadedNotes.filter { newestByID[$0.id]?.filePath == $0.filePath }
        
        let liveIDs = Set(loadedNotes.map(\.id))
        agendaCache = agendaCache.filter { liveIDs.contains($0.key) }
        peopleCache = peopleCache.filter { liveIDs.contains($0.key) }
        
        // Sort notes: pinned first, then newest updated
        let sorted = Self.sorted(loadedNotes)
        // Every view that shows notes is drawn again when `notes` is set, and the Dashboard's items and
        // the link indexes are made again. Most reloads find nothing new (the folder events of the app's
        // own save, a sync service touching a file), so then nothing is set.
        if sorted != notes { notes = sorted }
        if tidiesFolder, FileManager.default.fileExists(atPath: areasURL.path) || notes.contains(where: { $0.categoryType == .area }) {
            migrateAreasToTags()
        }
    }
    
    private func loadNotesInDirectory(_ directory: URL, defaultCategory: CategoryType, targetName: String?) -> [Note] {
        let fileManager = FileManager.default
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        
        var result: [Note] = []
        for file in files where file.pathExtension.lowercased() == "md" {
            if var note = cachedOrParsedNote(at: file) {
                // If frontmatter didn't specify category/target, infer from directory location
                if note.categoryType == .inbox && defaultCategory != .inbox {
                    note.categoryType = defaultCategory
                    note.targetName = targetName
                }
                result.append(note)
            }
        }
        return result
    }

    /// The parsed note at `file`, read from disk only when the file changed since it was last parsed.
    /// A note that is only in iCloud and was never read is left out until it has downloaded.
    private func cachedOrParsedNote(at file: URL) -> Note? {
        // A URL from listing the folder carries these values as they are now. Nothing here asks iCloud about
        // a file already held: each such question takes about 4 ms, so a folder of 137 notes held up the
        // app for half a second at every reload.
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modified = values?.contentModificationDate ?? .distantPast
        let size = values?.fileSize ?? -1
        if let cached = fileCache[file.path], cached.modified == modified, cached.size == size {
            return cached.note
        }
        // A note read before that changed on another device is still read now, though the read waits
        // for its download: the editor must never save over a version it has not seen
        if fileCache[file.path] == nil, Self.isOnlyInICloud(file) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            filesOnlyInICloud.append(file)
            return nil
        }
        guard let content = try? String(contentsOf: file, encoding: .utf8) else {
            fileCache[file.path] = nil
            return nil
        }
        let note = Note.parse(from: content, fileURL: file, idWhenMissing: Self.stableID(forFile: file, in: rootURL))
        fileCache[file.path] = CachedFile(modified: modified, size: size, note: note)
        return note
    }
    
    /// The id of a note whose file has no `id:` line, as a file made in another app has none until
    /// this app saves it. It comes from where the file is in the notes folder, so it is the same at
    /// every launch and on every Apple device: the note stays selected, and its date history and the
    /// Dashboard's memory of it keep pointing at it. A random id, as before, was new at each launch.
    nonisolated static func stableID(forFile file: URL, in root: URL) -> UUID {
        let rootPath = root.resolvingSymlinksInPath().path
        let path = file.resolvingSymlinksInPath().path
        let relative = path.hasPrefix(rootPath + "/") ? String(path.dropFirst(rootPath.count + 1)) : file.lastPathComponent
        // One spelling of accented letters, whichever one the disk or the sync service uses
        let digest = SHA256.hash(data: Data(("note-file\n" + relative.precomposedStringWithCanonicalMapping).utf8))
        let bytes = Array(digest)
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    private static func isOnlyInICloud(_ file: URL) -> Bool {
        // The disk marks a file whose contents are not on it, which is much quicker to read than asking iCloud
        var info = stat()
        if lstat(file.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) != 0 { return true }
        // A new URL, because a URL keeps the values it was first asked for
        let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        return values?.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    /// The contents of a small file beside the notes, or nil while it is only in iCloud
    private func localData(at file: URL) -> Data? {
        if Self.isOnlyInICloud(file) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: file)
            filesOnlyInICloud.append(file)
            return nil
        }
        return try? Data(contentsOf: file)
    }

    /// Checks each second whether a file that was only in iCloud has arrived, and reloads when one
    /// has. The folder watchers usually report it first; this makes sure the notes appear without them.
    private func waitForICloudDownloads() {
        guard iCloudWait == nil, !filesOnlyInICloud.isEmpty else { return }
        iCloudWait = Task { [weak self] in
            // Seconds since a note last arrived
            var quiet = 0
            while true {
                let pause = Self.iCloudPause(afterQuietSeconds: quiet)
                try? await Task.sleep(for: .seconds(pause))
                guard let self, !Task.isCancelled else { return }
                if self.filesOnlyInICloud.isEmpty {
                    self.iCloudWait = nil
                    if self.iCloudIsNotAnswering { self.iCloudIsNotAnswering = false }
                    return
                }
                if self.filesOnlyInICloud.contains(where: { !Self.isOnlyInICloud($0) }) {
                    quiet = 0
                    if self.iCloudIsNotAnswering { self.iCloudIsNotAnswering = false }
                    self.reloadFromDisk()
                } else {
                    quiet += pause
                    if quiet >= Self.iCloudQuietLimit, !self.iCloudIsNotAnswering { self.iCloudIsNotAnswering = true }
                }
            }
        }
    }

    /// After this many seconds without a note arriving, iCloud counts as not answering
    nonisolated static let iCloudQuietLimit = 20

    /// How long to wait before looking again for notes that arrived: every second while they come in,
    /// every 2 seconds while it is quiet, and every 15 seconds once iCloud does not answer. Looking is
    /// cheap, but a Mac that is offline for hours has no use for a look every second.
    nonisolated static func iCloudPause(afterQuietSeconds quiet: Int) -> Int {
        quiet < 4 ? 1 : quiet < iCloudQuietLimit ? 2 : 15
    }
    
    // MARK: - Versions iCloud could not merge
    /// When a note is edited on two devices before they sync, iCloud keeps one version in the file and
    /// the other beside it, out of sight. That other version as a note of its own, or nil when it says
    /// the same as the note. Its id comes from the note and the text, so two devices that both find the
    /// version make the same copy, which shows once.
    nonisolated static func conflictCopy(of note: Note, holding raw: String) -> Note? {
        let other = Note.parse(from: raw, fileURL: note.filePath)
        guard other.content != note.content || other.title != note.title else { return nil }
        let digest = SHA256.hash(data: Data((note.id.uuidString + "\n" + other.title + "\n" + other.content).utf8))
        let bytes = Array(digest.prefix(16))
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        let title = (other.title.isEmpty ? other.displayTitle : other.title) + " (conflicting copy)"
        return Note(id: id, title: title, content: other.content, categoryType: note.categoryType, targetName: note.targetName)
    }

    /// Asks iCloud, off the main thread, which notes have a version it could not merge, and keeps those
    /// versions. One look at a time: a reload during a look asks for one more after it.
    private func lookForConflictVersions() {
        guard !lookingForConflicts else {
            lookForConflictsAgain = true
            return
        }
        let files = fileCache.keys.map { URL(fileURLWithPath: $0) }
        guard !files.isEmpty else { return }
        lookingForConflicts = true
        Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                files.filter {
                    (try? $0.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey]))?.ubiquitousItemHasUnresolvedConflicts == true
                }
            }.value
            guard let self else { return }
            self.lookingForConflicts = false
            self.filesWithConflicts = found
            self.keepConflictVersions()
            if self.lookForConflictsAgain {
                self.lookForConflictsAgain = false
                self.lookForConflictVersions()
            }
        }
    }

    /// Saves each version iCloud could not merge as a "(conflicting copy)" note beside its note, then
    /// tells iCloud the conflict is settled. Until this ran, the losing version could not be seen at all.
    private func keepConflictVersions() {
        guard !keepingConflictVersions, !filesWithConflicts.isEmpty else { return }
        keepingConflictVersions = true
        let files = filesWithConflicts
        Task { [weak self] in
            // Reading a version can wait for its download, so it is read off the main thread
            let found = await Task.detached { () -> [(file: URL, texts: [String], versions: Int)] in
                files.map { file in
                    let versions = NSFileVersion.unresolvedConflictVersionsOfItem(at: file) ?? []
                    return (file, versions.compactMap { try? String(contentsOf: $0.url, encoding: .utf8) }, versions.count)
                }
            }.value
            guard let self else { return }
            defer { self.keepingConflictVersions = false }
            for (file, texts, versions) in found {
                // A version that could not be read stays as it is, for the next try
                guard versions > 0, texts.count == versions,
                      let note = self.notes.first(where: { $0.filePath?.path == file.path }) else { continue }
                var kept = true
                for text in texts {
                    guard let copy = Self.conflictCopy(of: note, holding: text),
                          !self.notes.contains(where: { $0.id == copy.id }) else { continue }
                    self.createNote(title: copy.title, content: copy.content, category: copy.categoryType,
                                    targetName: copy.targetName, tags: Note.tags(in: copy.content), id: copy.id)
                    if !self.notes.contains(where: { $0.id == copy.id }) { kept = false }
                }
                guard kept else { continue }
                try? self.coordinate(writingTo: file) { url in
                    let current = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
                    // One more arrived meanwhile: leave them all for the next load
                    guard current.count == versions else { return }
                    current.forEach { $0.isResolved = true }
                    try NSFileVersion.removeOtherVersionsOfItem(at: url)
                }
            }
        }
    }

    // MARK: - CRUD Operations
    @discardableResult
    public func createNote(
        title: String = "",
        content: String = "",
        category: CategoryType = .inbox,
        targetName: String? = nil,
        tags: [String] = [],
        id: UUID = UUID(),
        createdAt: Date = Date()
    ) -> Note {
        // The note carries the name its folder gets
        let targetName = category == .inbox ? targetName : Self.projectName(targetName)
        var note = Note(
            id: id,
            title: title,
            content: content,
            categoryType: category,
            targetName: targetName,
            createdAt: createdAt,
            updatedAt: Date(),
            tags: tags
        )
        
        let destinationDir = targetDirectory(for: category, targetName: targetName)
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: destinationDir.path) {
            try? fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        }
        
        let fileName = generateUniqueFileName(for: note, in: destinationDir)
        let fileURL = destinationDir.appendingPathComponent(fileName)
        note.filePath = fileURL
        
        save(note: note)
        return notes.first { $0.id == note.id } ?? note
    }
    
    /// What `save(note:)` did
    public enum SaveResult: Equatable, Sendable {
        case saved
        /// The note already was as given, so nothing was written
        case unchanged
        /// The note's file was changed by another device or app since it was last read. Nothing was written,
        /// and the newer version is now in `notes`, for the caller to show or to ask which to keep.
        case changedElsewhere
        /// The file could not be written, for the reason given. The note in memory is as it was, and
        /// `saveFailure` tells the person.
        case failed(String)
    }

    /// A note that could not be written, for the window to tell the person about
    public struct SaveFailure: Equatable, Sendable {
        public let noteID: UUID
        public let noteTitle: String
        public let reason: String
        /// Where the text was put instead, when the note was left or the app quit before it could be saved
        public var keptAt: URL?
    }

    /// Set when a note cannot be written, once for each note until a save of it works again, so a save
    /// that is tried again every few seconds does not ask for attention each time
    @Published public var saveFailure: SaveFailure?
    private var notesFailingToSave: Set<UUID> = []

    /// Whether the note is in the notes folder: false for one `createNote` could not write
    public func isStored(_ note: Note) -> Bool {
        notes.contains { $0.id == note.id }
    }

    /// Where text is put that could not be saved into the notes folder and would be lost otherwise
    public static var unsavedFolder: URL {
        #if os(macOS)
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScatteredNotes", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #endif
        return base.appendingPathComponent("Unsaved Notes", isDirectory: true)
    }

    /// Writes text that could not be saved as a note into a file outside the notes folder, so leaving
    /// the note or quitting does not lose it. Returns the file, and names it in `saveFailure`.
    @discardableResult
    public func keepUnsaved(title: String, content: String, noteID: UUID? = nil, in folder: URL = NoteStorageManager.unsavedFolder) -> URL? {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime])
        let name = title.components(separatedBy: CharacterSet(charactersIn: "/:\\\n")).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).prefix(60)
        let file = folder.appendingPathComponent("\(stamp) \(name.isEmpty ? "note" : String(name)) \(UUID().uuidString.prefix(4)).md")
        let text = title.isEmpty || content.hasPrefix(title) ? content : "# \(title)\n\n\(content)"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        if saveFailure != nil, noteID == nil || saveFailure?.noteID == noteID {
            saveFailure?.keptAt = file
        } else {
            saveFailure = SaveFailure(noteID: noteID ?? UUID(), noteTitle: title, reason: "", keptAt: file)
        }
        return file
    }

    private static func sameNote(_ a: Note, _ b: Note) -> Bool {
        a.title == b.title && a.content == b.content && a.categoryType == b.categoryType
            && a.targetName == b.targetName && a.tags == b.tags && a.isPinned == b.isPinned
    }

    /// Whether the file changed on disk since the app last read or wrote it. A file that is gone has
    /// nothing in it to lose.
    private func fileChangedElsewhere(_ file: URL) -> Bool {
        guard let cached = fileCache[file.path] else { return false }
        // A new URL, because a URL keeps the values it was first asked for
        let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let modified = values?.contentModificationDate else { return false }
        return cached.modified != modified || cached.size != values?.fileSize
    }

    /// The note as it is on disk now: `note`'s file is read again when it changed since it was last read,
    /// so a change made from an older copy in memory never goes over a version saved on another device
    private func upToDate(_ note: Note) -> Note {
        if let file = notes.first(where: { $0.id == note.id })?.filePath, fileChangedElsewhere(file) {
            loadAll()
        }
        return notes.first { $0.id == note.id } ?? note
    }

    /// The same for a change to one line: also finds the line again when the newer version moved it.
    /// Nil when the note is gone, or the line is no longer there or cannot be told from another.
    private func upToDate(noteID: UUID, lineIndex: Int) -> (note: Note, lineIndex: Int)? {
        guard let shown = notes.first(where: { $0.id == noteID }) else { return nil }
        let fresh = upToDate(shown)
        guard notes.contains(where: { $0.id == noteID }) else { return nil }
        if fresh.content == shown.content { return (fresh, lineIndex) }
        let old = shown.content.components(separatedBy: .newlines)
        let new = fresh.content.components(separatedBy: .newlines)
        guard old.indices.contains(lineIndex) else { return nil }
        if new.indices.contains(lineIndex), new[lineIndex] == old[lineIndex] { return (fresh, lineIndex) }
        let places = new.indices.filter { new[$0] == old[lineIndex] }
        return places.count == 1 ? (fresh, places[0]) : nil
    }

    /// Writes the note. A note whose file was changed elsewhere since it was last read is not written:
    /// see `SaveResult.changedElsewhere`.
    @discardableResult
    public func save(note given: Note) -> SaveResult {
        // Text pasted from a Windows app can hold two-character line breaks. A note's text has plain ones
        // (see `Note.FileForm`), so what is kept in memory is what reading the file back gives.
        var note = given
        if note.content.contains("\r\n") { note.content = note.content.replacingOccurrences(of: "\r\n", with: "\n") }
        // The note carries the name its folder gets, so it shows under that project
        if note.categoryType != .inbox, let target = note.targetName, let name = Self.projectName(target), name != target {
            note.targetName = name
        }
        // If note already exists, verify something actually changed before updating timestamp and re-sorting
        if let existing = notes.first(where: { $0.id == note.id }) {
            if Self.sameNote(existing, note) {
                return .unchanged
            }
            if let file = existing.filePath, fileChangedElsewhere(file) {
                loadAll()
                // Only the file's date may have changed, as a sync service does; then there is nothing newer
                if let newer = notes.first(where: { $0.id == note.id }), !Self.sameNote(newer, existing) {
                    return .changedElsewhere
                }
            }
        }
        
        var updatedNote = note
        updatedNote.updatedAt = Date()
        
        let fileManager = FileManager.default
        let destinationDir = targetDirectory(for: updatedNote.categoryType, targetName: updatedNote.targetName)
        
        // Determine file URL
        let fileURL: URL
        var staleURL: URL?
        if let existing = updatedNote.filePath, isHomeFolder(existing.deletingLastPathComponent(), of: updatedNote, destination: destinationDir) {
            fileURL = existing
        } else {
            // Moved to a different directory or no file path yet. The old file goes only after the
            // new one is safely on disk, so a crash in between leaves a duplicate, never a lost note
            if let oldURL = updatedNote.filePath, fileManager.fileExists(atPath: oldURL.path) {
                staleURL = oldURL
            }
            let fileName = generateUniqueFileName(for: updatedNote, in: destinationDir)
            fileURL = destinationDir.appendingPathComponent(fileName)
            updatedNote.filePath = fileURL
        }
        // Only the folder the file goes in is made, so a vault doesn't get empty Inbox/ and Projects/ folders
        let fileFolder = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: fileFolder.path) {
            try? fileManager.createDirectory(at: fileFolder, withIntermediateDirectories: true)
        }
        
        beginInternalOperation()
        defer { endInternalOperation() }
        
        let previous = notes.first { $0.id == updatedNote.id }
        updatedNote.content = AgendaExtractor.resolvingDates(
            in: updatedNote.content, previous: previous?.content, previousUpdatedAt: previous?.updatedAt, now: updatedNote.updatedAt)
        let markdown = updatedNote.serializeToMarkdown()
        do {
            try coordinate(writingTo: fileURL) { try markdown.write(to: $0, atomically: true, encoding: .utf8) }
            // The file as written is what is known of it now, so a later change is recognised as coming from elsewhere
            // The times as the file holds them (whole milliseconds), so reading the file back gives this same note
            if let written = remember(fileAt: fileURL, holding: markdown) {
                updatedNote.updatedAt = written.updatedAt
                updatedNote.createdAt = written.createdAt
            }
            if let staleURL, staleURL.path != fileURL.path {
                try? coordinate(writingTo: staleURL, options: .forDeleting) { try fileManager.removeItem(at: $0) }
            }
            
            // Update in-memory state
            // Set once: each change to `notes` draws every view that shows notes again
            var all = notes
            if let idx = all.firstIndex(where: { $0.id == updatedNote.id }) {
                all[idx] = updatedNote
            } else {
                all.insert(updatedNote, at: 0)
            }
            notes = Self.sorted(all)
            notesFailingToSave.remove(updatedNote.id)
            if saveFailure?.noteID == updatedNote.id, saveFailure?.keptAt == nil { saveFailure = nil }
            return .saved
        } catch {
            if notesFailingToSave.insert(updatedNote.id).inserted {
                saveFailure = SaveFailure(noteID: updatedNote.id, noteTitle: updatedNote.displayTitle, reason: error.localizedDescription)
            }
            return .failed(error.localizedDescription)
        }
    }
    
    /// How a deleted file or folder leaves the notes folder: into the Trash on a Mac, into Recently
    /// Deleted of the Files app on an iPhone, so a delete by mistake can be taken back. Tests set
    /// their own, and a test that does not still never fills the Trash of the person running it.
    var moveToTrash: (URL) throws -> Void = { url in
        if NSClassFromString("XCTestCase") != nil {
            let trash = FileManager.default.temporaryDirectory
                .appendingPathComponent("ScatteredNotes Test Trash/\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        } else {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
    }

    /// Moves a file or folder to the Trash. Where there is no Trash (a folder on the iPhone itself,
    /// some network drives) it is deleted for good, as the Finder does.
    private func discard(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try coordinate(writingTo: url, options: .forMoving) { try self.moveToTrash($0) }
        } catch {
            try? coordinate(writingTo: url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
        }
    }

    /// Deletes the note. Its file goes to the Trash, unless `permanently` is set, which is for a
    /// draft the app made itself and that was emptied again.
    public func delete(note: Note, permanently: Bool = false) {
        beginInternalOperation()
        defer { endInternalOperation() }
        
        if let fileURL = note.filePath {
            if permanently {
                try? coordinate(writingTo: fileURL, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
            } else {
                discard(fileURL)
            }
        }
        notes.removeAll { $0.id == note.id }
        agendaCache[note.id] = nil
        peopleCache[note.id] = nil
    }
    
    public func move(note: Note, to category: CategoryType, targetName: String?) {
        var updatedNote = upToDate(note)
        updatedNote.categoryType = category
        updatedNote.targetName = targetName
        save(note: updatedNote)
    }
    
    /// `occurrence` is the day of a repeating to-do to tick; see `Note.togglingChecklistLine`
    public func toggleChecklistItem(noteID: UUID, lineIndex: Int, occurrence: Date? = nil) {
        guard let current = upToDate(noteID: noteID, lineIndex: lineIndex) else { return }
        var note = current.note
        note.content = Note.togglingChecklistLine(current.lineIndex, in: note.content, occurrence: occurrence)
        save(note: note)
    }
    
    private var dateLogStore: DateChangeLog?

    private var dateLog: DateChangeLog {
        if let dateLogStore, dateLogStore.directory == rootURL { return dateLogStore }
        let made = DateChangeLog(directory: rootURL, device: settings.deviceID)
        dateLogStore = made
        return made
    }

    /// Sets the day the to-do on `lineIndex` refers to, writes it into the note as a `📅` marker and
    /// records the change in the date log. Does nothing when the line already has that day.
    public func setDate(noteID: UUID, lineIndex: Int, to day: Date, calendar: Calendar = .current) {
        guard let current = upToDate(noteID: noteID, lineIndex: lineIndex),
              let key = AgendaExtractor.lineKey(onLine: current.lineIndex, in: current.note.content) else { return }
        var note = current.note
        let lineIndex = current.lineIndex
        let day = calendar.startOfDay(for: day)
        let old = agendaItems(for: note).first { $0.lineIndex == lineIndex }?.date
        guard old != day else { return }
        note.content = AgendaExtractor.settingDate(day, onLine: lineIndex, in: note.content, calendar: calendar)
        logDateChange(noteID: noteID, lineText: key, from: old, to: day)
        save(note: note)
    }

    /// Adds a change of day to the date log. For a caller that writes the `📅` marker itself, such as the
    /// editor, which changes its own live text.
    public func logDateChange(noteID: UUID, lineText: String, from: Date?, to day: Date) {
        let change = DateChange(at: Date(), noteID: noteID, lineText: lineText, from: from, to: day, device: settings.deviceID)
        try? dateLog.append(change) { url, body in try self.coordinate(writingTo: url, body) }
    }

    /// The date changes of one agenda item, oldest first
    public func dateHistory(for item: AgendaItem) -> [DateChange] {
        guard let note = notes.first(where: { $0.id == item.noteID }),
              let key = AgendaExtractor.lineKey(onLine: item.lineIndex, in: note.content) else { return [] }
        return dateLog.history(noteID: item.noteID, lineText: key)
    }

    /// Checklist items and dated lines from every note, for the dashboard.
    public var agendaItems: [AgendaItem] {
        if let allAgendaItems, allAgendaDay == Calendar.current.startOfDay(for: Date()) { return allAgendaItems }
        let started = CFAbsoluteTimeGetCurrent()
        let items = notes.flatMap { agendaItems(for: $0) }
        loadStats.agendaMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
        allAgendaItems = items
        allAgendaDay = Calendar.current.startOfDay(for: Date())
        return items
    }
    
    /// The people mentioned in a note as `@name`, in the order they first appear.
    public func people(in note: Note) -> [String] {
        if let cached = peopleCache[note.id], cached.content == note.content { return cached.names }
        let names = note.people
        peopleCache[note.id] = CachedPeople(content: note.content, names: names)
        return names
    }

    /// Checklist items and dated lines of one note, dated from when each line was first written.
    public func agendaItems(for note: Note) -> [AgendaItem] {
        let day = Calendar.current.startOfDay(for: Date())
        if let cached = agendaCache[note.id], cached.updatedAt == note.updatedAt, cached.content == note.content, cached.day == day {
            return cached.items
        }
        let items = AgendaExtractor.items(from: note)
        agendaCache[note.id] = CachedAgenda(content: note.content, updatedAt: note.updatedAt, day: day, items: items)
        return items
    }
    
    /// The ticked items among `items` that were ticked on the same day as `day`.
    public func itemsDone(on day: Date, in items: [AgendaItem], calendar: Calendar = .current) -> [AgendaItem] {
        items.filter { item in
            item.isDone && item.doneOn.map { calendar.isDate($0, inSameDayAs: day) } == true
        }
    }

    /// Runs a write through NSFileCoordinator, so iCloud and other sync clients never upload a
    /// half-written file and don't swap in another device's copy while the app is writing.
    private func coordinate(
        writingTo url: URL,
        options: NSFileCoordinator.WritingOptions = [],
        _ write: (URL) throws -> Void
    ) throws {
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordinationError) { url in
            do { try write(url) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
    }
    
    public func togglePin(note: Note) {
        var updated = upToDate(note)
        updated.isPinned.toggle()
        save(note: updated)
    }
    
    // MARK: - Project / Area Management
    /// The name a project gets from what was typed or read from a file. A project is a folder, so its
    /// name must be one folder name: "A/B" would make a folder inside a folder, ".." would lead out of
    /// the notes folder, and a name starting with a dot would make a hidden folder the app never reads.
    /// Nil when nothing usable is left.
    public nonisolated static func projectName(_ name: String?) -> String? {
        guard let name else { return nil }
        let separators = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { separators.contains($0) ? "-" : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Creates the project and returns the name it got (see `projectName`), or nil when the name
    /// cannot be used
    @discardableResult
    public func createProject(name: String, icon: String? = nil) -> String? {
        guard let trimmed = Self.projectName(name) else { return nil }
        let dir = projectsURL.appendingPathComponent(trimmed, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let icon = icon, !icon.isEmpty {
            let meta = ["icon": icon]
            if let data = try? JSONEncoder().encode(meta) {
                try? data.write(to: dir.appendingPathComponent(".metadata.json"))
            }
        }
        loadAll()
        return trimmed
    }
    
    /// Pins a project, or unpins it. The pin is kept beside the project's icon in its folder, so it goes
    /// along to the person's other devices. Returns whether it could be written.
    @discardableResult
    public func togglePin(project: ProjectArea) -> Bool {
        guard Self.projectName(project.name) == project.name else { return false }
        var dir = projectsURL.appendingPathComponent(project.name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            guard let folder = looseFolders[project.name.lowercased()] else { return false }
            dir = folder
        }
        let file = dir.appendingPathComponent(".metadata.json")
        // Text values, as older versions of the app read the file that way and would lose the icon otherwise
        var metadata: [String: String] = [:]
        if FileManager.default.fileExists(atPath: file.path) {
            // Never written over unread: it holds the icon, and may still be only in iCloud
            guard let data = localData(at: file), let held = try? JSONDecoder().decode([String: String].self, from: data) else { return false }
            metadata = held
        }
        metadata["pinned"] = project.isPinned ? nil : "true"
        do {
            let data = try JSONEncoder().encode(metadata)
            try coordinate(writingTo: file) { try data.write(to: $0, options: .atomic) }
        } catch {
            return false
        }
        loadAll()
        return true
    }

    public func deleteProject(name: String) {
        // A name that is not one folder name is no project; as a path it could point anywhere
        guard Self.projectName(name) == name else { return }
        let dir = projectsURL.appendingPathComponent(name, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path), let folder = looseFolders[name.lowercased()] {
            deleteLooseFolderNotes(folder)
        } else {
            // The whole folder as one item, so Put Back in the Trash brings the project back as it was
            discard(dir)
        }
        loadAll()
    }

    /// A loose folder may hold more than notes (an Obsidian vault keeps images and attachments beside
    /// them), so only its notes are deleted, and the folder only when nothing else is left in it.
    private func deleteLooseFolderNotes(_ dir: URL) {
        let fileManager = FileManager.default
        let files = (try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for file in files where file.pathExtension.lowercased() == "md" {
            discard(file)
        }
        let rest = (try? fileManager.contentsOfDirectory(atPath: dir.path)) ?? []
        if rest.allSatisfy({ $0 == ".DS_Store" || $0 == ".metadata.json" }) {
            try? fileManager.removeItem(at: dir)
        }
    }
    
    // MARK: - Areas
    /// Areas were replaced by tags. Moves each note still in an area (written by an older version,
    /// perhaps on another device) to the Inbox and tags it with the area's name, then removes area
    /// folders that are left with nothing but their icon file. A note is written to the Inbox before
    /// its old file is removed, as with any move, so a crash can leave a duplicate but never lose it.
    func migrateAreasToTags() {
        for note in notes where note.categoryType == .area {
            var moved = note
            let tag = Self.tagName(forArea: note.targetName ?? "")
            if !Note.tags(in: note.content).contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                let body = note.content.trimmingCharacters(in: .newlines)
                moved.content = body.isEmpty ? "#\(tag)" : body + "\n\n#\(tag)"
            }
            moved.categoryType = .inbox
            moved.targetName = nil
            moved.tags = note.tags(afterEditingTo: moved.content)
            save(note: moved)
        }

        let fileManager = FileManager.default
        let leftovers: Set<String> = [".metadata.json", ".DS_Store"]
        let dirs = (try? fileManager.contentsOfDirectory(at: areasURL, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where dir.lastPathComponent != ".DS_Store" {
            guard let files = try? fileManager.contentsOfDirectory(atPath: dir.path),
                  files.allSatisfy(leftovers.contains) else { continue }
            try? coordinate(writingTo: dir, options: .forDeleting) { try fileManager.removeItem(at: $0) }
        }
        if let rest = try? fileManager.contentsOfDirectory(atPath: areasURL.path), rest.allSatisfy({ $0 == ".DS_Store" }) {
            try? coordinate(writingTo: areasURL, options: .forDeleting) { try fileManager.removeItem(at: $0) }
        }
    }

    /// The tag an area becomes: "Home Office" becomes "home-office"
    nonisolated static func tagName(forArea area: String) -> String {
        let words = area.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        let name = words.joined(separator: "-")
        return name.first?.isLetter == true ? name : "area-" + name
    }

    // MARK: - Storage Folder Relocation
    public enum RelocationError: LocalizedError {
        case nestedFolder

        public var errorDescription: String? {
            switch self {
            case .nestedFolder:
                return "The new folder can't be inside a folder that currently holds your notes."
            }
        }
    }

    /// Points the app at `newRoot` and moves everything the app keeps in the current folder and the
    /// default folder into it: notes at the top level, in Inbox, Projects and Areas and in any other
    /// folder that holds notes, project icons, pictures and the date history.
    /// When a file cannot be moved, the files moved so far go back and the app stays on the old folder.
    /// Returns the number of note files moved.
    @discardableResult
    public func relocateStorage(
        to newRoot: URL,
        defaultRoot: URL = AppSettings.defaultNotesDirectoryURL
    ) throws -> Int {
        let destination = newRoot.standardizedFileURL
        var sources = [rootURL.standardizedFileURL]
        if !sources.contains(defaultRoot.standardizedFileURL) {
            sources.append(defaultRoot.standardizedFileURL)
        }
        sources.removeAll { $0.path == destination.path }

        for source in sources where Self.isInside(destination, source) {
            throw RelocationError.nestedFolder
        }

        stopWatching()
        beginInternalOperation()
        defer {
            endInternalOperation()
            // Also after a failed move, so the app never ends up blind to its folder
            loadAll()
            if enableFileWatcher {
                startWatching()
            }
        }

        var move = FolderMove()
        do {
            for source in sources {
                try moveEverything(from: source, to: destination, move: &move)
            }
        } catch {
            move.undo()
            throw error
        }
        // From here nothing can fail: the date history is added to, never replaced, and an empty
        // source folder that stays behind does no harm
        for source in sources {
            moveDateLogs(from: source, to: destination)
        }
        dateLogStore = nil
        move.removeEmptiedFolders()

        if settings.notesDirectoryURL.standardizedFileURL.path != destination.path {
            settings.notesDirectoryURL = destination
        }
        return move.noteCount
    }

    private static func isInside(_ child: URL, _ parent: URL) -> Bool {
        let parentPath = parent.path.hasSuffix("/") ? parent.path : parent.path + "/"
        return child.path.hasPrefix(parentPath)
    }

    /// The files one change of notes folder has moved, so a failure part way can put them back
    private struct FolderMove {
        var moved: [(from: URL, to: URL)] = []
        var createdFolders: [URL] = []
        var sourceFolders: [URL] = []
        var noteCount = 0

        mutating func moveItem(at source: URL, to target: URL) throws {
            try FileManager.default.moveItem(at: source, to: target)
            moved.append((source, target))
        }

        mutating func createFolder(at url: URL) throws {
            guard !FileManager.default.fileExists(atPath: url.path) else { return }
            try createFolder(at: url.deletingLastPathComponent())
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            createdFolders.append(url)
        }

        /// Puts every moved file back and removes the folders made for them
        func undo() {
            let fileManager = FileManager.default
            for (from, to) in moved.reversed() {
                try? fileManager.moveItem(at: to, to: from)
            }
            for folder in createdFolders.reversed() where Self.holdsNothing(folder) {
                try? fileManager.removeItem(at: folder)
            }
        }

        /// Removes the source folders that hold nothing but Finder clutter now, deepest first
        func removeEmptiedFolders() {
            for folder in sourceFolders.reversed() where Self.holdsNothing(folder) {
                try? FileManager.default.removeItem(at: folder)
            }
        }

        private static func holdsNothing(_ folder: URL) -> Bool {
            guard let rest = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
            return rest.allSatisfy { $0 == ".DS_Store" }
        }
    }

    private func moveEverything(from source: URL, to destination: URL, move: inout FolderMove) throws {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return
        }
        for item in items {
            let name = item.lastPathComponent
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if !isFolder {
                // A note at the top of the folder
                guard item.pathExtension.lowercased() == "md" else { continue }
                try move.createFolder(at: destination)
                try move.moveItem(at: item, to: uniqueDestination(for: name, in: destination))
                move.noteCount += 1
            } else if name.lowercased() == Attachments.folderName {
                try movePictures(from: item, to: destination.appendingPathComponent(Attachments.folderName, isDirectory: true), move: &move)
            } else {
                // Inbox, Projects, Areas, and any other folder with notes in it. A folder with no
                // notes is not the app's, so it stays where it is.
                try moveNotes(of: item, into: destination.appendingPathComponent(name, isDirectory: true), move: &move)
            }
        }
    }

    /// Recursively moves `.md` notes and `.metadata.json` files, keeping the folder layout.
    /// Name clashes on notes get a numeric suffix; existing metadata in the destination wins.
    private func moveNotes(of sourceDir: URL, into destDir: URL, move: inout FolderMove) throws {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: [.isDirectoryKey]) else {
            return
        }
        move.sourceFolders.append(sourceDir)
        let notesBefore = move.noteCount
        var metadata: URL?
        for item in items {
            let name = item.lastPathComponent
            let isFolder = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isFolder {
                guard !name.hasPrefix(".") else { continue }
                try moveNotes(of: item, into: destDir.appendingPathComponent(name, isDirectory: true), move: &move)
            } else if name == ".metadata.json" {
                metadata = item
            } else if item.pathExtension.lowercased() == "md", !name.hasPrefix(".") {
                try move.createFolder(at: destDir)
                try move.moveItem(at: item, to: uniqueDestination(for: name, in: destDir))
                move.noteCount += 1
            }
        }
        // The icon goes with a folder that had notes, and with a project that has none yet
        if let metadata, move.noteCount > notesBefore || isEmptyProject(sourceDir) {
            try move.createFolder(at: destDir)
            let target = destDir.appendingPathComponent(".metadata.json")
            if !fileManager.fileExists(atPath: target.path) {
                try move.moveItem(at: metadata, to: target)
            } else {
                // The destination's icon wins; the source's copy must not keep its folder alive
                try? fileManager.removeItem(at: metadata)
            }
        }
    }

    /// A folder directly in a Projects/ folder: a project, also when it has no notes yet
    private func isEmptyProject(_ folder: URL) -> Bool {
        folder.deletingLastPathComponent().lastPathComponent.lowercased() == "projects"
    }

    /// Moves every picture. A note finds a picture by its name, so a picture never gets a new name:
    /// when the destination has one of the same name, that one is kept and the source's stays behind
    /// unless both are the same file.
    private func movePictures(from sourceDir: URL, to destDir: URL, move: inout FolderMove) throws {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return
        }
        move.sourceFolders.append(sourceDir)
        for item in items where (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            let target = destDir.appendingPathComponent(item.lastPathComponent)
            if fileManager.fileExists(atPath: target.path) {
                if fileManager.contentsEqual(atPath: item.path, andPath: target.path) {
                    try? fileManager.removeItem(at: item)
                }
                continue
            }
            try move.createFolder(at: destDir)
            try move.moveItem(at: item, to: target)
        }
    }

    /// Adds each device's date history to the destination's file for that device. Reading drops
    /// repeated entries, so adding the same lines twice does no harm.
    private func moveDateLogs(from source: URL, to destination: URL) {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: source.path)) ?? []
        for name in names where DateChangeLog.isLogFile(name) {
            let file = source.appendingPathComponent(name)
            let target = destination.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: target.path) {
                try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
                try? fileManager.moveItem(at: file, to: target)
                continue
            }
            guard var lines = try? Data(contentsOf: file), !lines.isEmpty,
                  let handle = try? FileHandle(forWritingTo: target) else { continue }
            defer { try? handle.close() }
            if lines.last != 0x0A { lines.append(0x0A) }
            guard (try? handle.seekToEnd()) != nil, (try? handle.write(contentsOf: lines)) != nil else { continue }
            try? fileManager.removeItem(at: file)
        }
    }

    private func uniqueDestination(for fileName: String, in directory: URL) -> URL {
        let candidate = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var index = 2
        while true {
            let next = directory.appendingPathComponent("\(base)_\(index).\(ext)")
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            index += 1
        }
    }

    // MARK: - Helpers
    /// Whether a note in `directory` belongs where it is, so saving it keeps the file in place
    private func isHomeFolder(_ directory: URL, of note: Note, destination: URL) -> Bool {
        // /var and /private/var are one folder, so compare where the folders really are
        let here = directory.resolvingSymlinksInPath().path
        if here == destination.resolvingSymlinksInPath().path { return true }
        // A vault's own note in Areas/<name> stays there while it belongs to the project of that name
        if note.categoryType == .project, let target = note.targetName,
           directory.deletingLastPathComponent().resolvingSymlinksInPath().path == areasURL.resolvingSymlinksInPath().path,
           directory.lastPathComponent.caseInsensitiveCompare(target) == .orderedSame {
            return true
        }
        guard note.categoryType == .inbox else { return false }
        return here == rootURL.resolvingSymlinksInPath().path
    }

    private func targetDirectory(for category: CategoryType, targetName: String?) -> URL {
        switch category {
        case .inbox:
            return inboxURL
        case .project:
            if let name = Self.projectName(targetName) {
                // A note moved into a loose folder's project goes into that folder, unless Projects/ has one too
                if let folder = looseFolders[name.lowercased()], !FileManager.default.fileExists(atPath: projectsURL.appendingPathComponent(name).path) {
                    return folder
                }
                return projectsURL.appendingPathComponent(name, isDirectory: true)
            }
            return projectsURL.appendingPathComponent("General", isDirectory: true)
        case .area:
            if let name = Self.projectName(targetName) {
                return areasURL.appendingPathComponent(name, isDirectory: true)
            }
            return areasURL.appendingPathComponent("General", isDirectory: true)
        }
    }
    
    private nonisolated(unsafe) static let fileDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private func generateUniqueFileName(for note: Note, in directory: URL) -> String {
        let rawTitle = note.displayTitle
        let sanitized = sanitizeFileName(rawTitle)
        let baseName = sanitized.isEmpty ? "note" : sanitized
        
        let datePrefix = Self.fileDateFormatter.string(from: note.createdAt)
        
        let candidate = "\(datePrefix)_\(baseName).md"
        let target = directory.appendingPathComponent(candidate)
        if !FileManager.default.fileExists(atPath: target.path) || target.path == note.filePath?.path {
            return candidate
        }
        
        // Otherwise append a short slice of the ID, or the whole ID if even that is taken, so a new
        // note never overwrites another note's file
        let short = "\(datePrefix)_\(baseName)_\(note.id.uuidString.prefix(6)).md"
        let shortTarget = directory.appendingPathComponent(short)
        if !FileManager.default.fileExists(atPath: shortTarget.path) || shortTarget.path == note.filePath?.path {
            return short
        }
        return "\(datePrefix)_\(baseName)_\(note.id.uuidString).md"
    }
    
    private func sanitizeFileName(_ string: String) -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>| \n\t\r")
        let parts = string.components(separatedBy: invalid).filter { !$0.isEmpty }
        let joined = parts.joined(separator: "-")
        return String(joined.prefix(40))
    }
    
    /// Pinned first, then the newest
    private static func sorted(_ notes: [Note]) -> [Note] {
        notes.sorted {
            if $0.isPinned != $1.isPinned {
                return $0.isPinned && !$1.isPinned
            }
            return $0.updatedAt > $1.updatedAt
        }
    }

    private func publish(projects found: [ProjectArea]) {
        // Pinned first, then by name
        let sorted = found.sorted {
            $0.isPinned != $1.isPinned ? $0.isPinned : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
        if sorted != projects { projects = sorted }
    }
    
    // MARK: - File System Monitoring
    /// Watches the whole notes folder, subfolders included, so notes edited by other apps or synced
    /// from another device appear without a relaunch. Only changed files are re-read.
    /// Reloads when files change on disk. iOS has no FSEvents, so outside iCloud the app reloads when
    /// it comes to the foreground. In the app's iCloud folder iCloud's own index also reports notes
    /// changed on other devices, on both platforms, and gets notes that are only in the cloud downloaded.
    private func startWatching() {
        stopWatching()
        #if os(macOS)
        folderWatcher = FolderWatcher(url: rootURL) { [weak self] paths in self?.reloadFromDisk(changed: paths) }
        #endif
        if ICloudFolder.contains(rootURL) {
            iCloudWatcher = ICloudWatcher { [weak self] urls in self?.reloadFromDisk(changed: urls?.map(\.path)) }
        }
    }

    private func beginInternalOperation() {
        internalOperations += 1
    }

    /// The folder events of a write arrive up to about half a second later, so the write counts as
    /// settled only then
    private func endInternalOperation() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.internalOperations = max(0, self.internalOperations - 1)
            if self.internalOperations == 0, self.reloadPending {
                self.reloadPending = false
                self.loadAll()
            }
        }
    }

    /// Re-reads the notes folder: only files whose modification date or size changed are read again,
    /// so this is cheap. While the app's own write settles, the reload waits for it instead of being dropped.
    ///
    /// `changed` are the paths the watchers say changed. When each one is a note file already held as it
    /// is on disk, which is what the app's own save looks like when it is reported back, nothing is read.
    /// A full read, even of unchanged files, asks iCloud about each one, and ran after every pause in typing.
    public func reloadFromDisk(changed: [String]? = nil) {
        if let changed, holdsAsTheyAre(changed) { return }
        if internalOperations > 0 {
            reloadPending = true
        } else {
            loadAll()
        }
    }

    /// Whether each path is a note file read or written by the app and not changed since
    func holdsAsTheyAre(_ paths: [String]) -> Bool {
        guard !paths.isEmpty else { return false }
        return paths.allSatisfy { path in
            // The temporary file of a safe save ("note.md.sb-1a2b3c4d-xYz12"), renamed over the note at once
            if path.contains(".md.sb-"), !FileManager.default.fileExists(atPath: path) { return true }
            guard path.lowercased().hasSuffix(".md") else { return false }
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return false }
            // The watchers give the path with symbolic links resolved ("/private/var/…" for "/var/…"), which
            // need not be the spelling the file was read or written under
            let spellings = Set([path, url.resolvingSymlinksInPath().path, url.standardizedFileURL.path, Self.unresolved(path)])
            return spellings.contains { spelling in
                guard let cached = fileCache[spelling] else { return false }
                return values.contentModificationDate == cached.modified && values.fileSize == cached.size
            }
        }
    }

    /// "/private/var/…" as "/var/…", the spelling a path in the temporary folder is usually given in
    private static func unresolved(_ path: String) -> String {
        for top in ["/var/", "/tmp/", "/etc/"] where path.hasPrefix("/private" + top) {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// Re-reads the folder when the file of note `id` changed on disk since it was last read, e.g. when
    /// another device saved it and the change was not reported. Costs one file lookup when nothing changed.
    public func reloadIfChanged(noteID id: UUID) {
        guard let path = notes.first(where: { $0.id == id })?.filePath else { return }
        let values = try? Self.current(path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let cached = fileCache[path.path], let values,
              cached.modified == values.contentModificationDate, cached.size == values.fileSize else {
            // A known change, so read it now, even while the app's own write settles: the editor checks
            // this just before saving, and must not save over a version it has not seen
            loadAll()
            return
        }
    }

    /// The file as it is now. A URL keeps the resource values it read, so the check before a save would
    /// otherwise give the date from before the write to the cache, and every later check would see a
    /// change and read the whole folder again
    private static func current(_ url: URL) -> URL {
        var fresh = url
        fresh.removeAllCachedResourceValues()
        return fresh
    }

    @discardableResult
    private func remember(fileAt url: URL, holding markdown: String) -> Note? {
        let values = try? Self.current(url).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let modified = values?.contentModificationDate, let size = values?.fileSize else { return nil }
        let note = Note.parse(from: markdown, fileURL: url, idWhenMissing: Self.stableID(forFile: url, in: rootURL))
        fileCache[url.path] = CachedFile(modified: modified, size: size, note: note)
        return note
    }

    #if os(macOS)
    /// Folder events can be missed, e.g. across sleep, so the folder is also checked each time the app
    /// comes to the front, and the watchers are started afresh after the Mac wakes
    private func reloadOnActivationAndWake() {
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reloadFromDisk() }
            .store(in: &cancellables)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.startWatching()
                self.reloadFromDisk()
            }
            .store(in: &cancellables)
    }
    #endif
}
