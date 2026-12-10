import XCTest
import Combine
@testable import ScatteredNotes

/// The folder watcher must notice edits inside subfolders (synced from another device), reloads must
/// only re-read changed files, and cached agenda items must never go stale.
final class WatcherAndCacheTests: XCTestCase {
    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    private func makeManager(root: URL, watch: Bool = false) -> NoteStorageManager {
        let suite = "com.scatterednotes.app.tests.watcher.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let manager = NoteStorageManager(settings: AppSettings(notesDirectoryURL: root, defaults: defaults), enableFileWatcher: watch)
        addTeardownBlock { await MainActor.run { manager.stopWatching() } }
        return manager
    }

    /// Waits for `condition` while letting the main queue run, as the watcher delivers on it.
    @MainActor
    private func waitUntil(timeout: TimeInterval = 10, _ condition: @MainActor () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        return condition()
    }

    @MainActor
    func testWatcherPicksUpNoteSyncedIntoSubfolder() throws {
        let root = makeRoot()
        let manager = makeManager(root: root, watch: true)
        XCTAssertTrue(manager.notes.isEmpty)

        // As iCloud or OneDrive would deliver a note written on another device
        let synced = Note(title: "From the PC", content: "- [ ] call bank tomorrow")
        try FileManager.default.createDirectory(at: manager.inboxURL, withIntermediateDirectories: true)
        try synced.serializeToMarkdown().write(to: manager.inboxURL.appendingPathComponent("2026-10-27_From-the-PC.md"), atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil { manager.notes.contains { $0.id == synced.id } }, "new note in Inbox/ not picked up")
        XCTAssertEqual(manager.agendaItems.map(\.text), ["call bank tomorrow"])

        // An edit to an existing note inside a project folder
        manager.createProject(name: "Alpha")
        let note = manager.createNote(title: "Plan", content: "v1", category: .project, targetName: "Alpha")
        let file = try XCTUnwrap(note.filePath)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7)) // past the app's own-write quiet period
        var edited = note
        edited.content = "v2 edited elsewhere"
        try edited.serializeToMarkdown().write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil { manager.notes.first { $0.id == note.id }?.content == "v2 edited elsewhere" }, "edit in Projects/Alpha not picked up")
    }

    /// A note synced from another device just as the app saves a note of its own: the folder event comes
    /// in while the app's own write settles, and must still be read once it has
    @MainActor
    func testEditFromElsewhereDuringOwnSaveIsNotLost() throws {
        let root = makeRoot()
        let manager = makeManager(root: root, watch: true)
        let other = manager.createNote(title: "Synced", content: "v1")
        let file = try XCTUnwrap(other.filePath)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))

        _ = manager.createNote(title: "Typed here", content: "x")
        var edited = other
        edited.content = "v2 from the iPhone"
        try edited.serializeToMarkdown().write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(waitUntil { manager.notes.first { $0.id == other.id }?.content == "v2 from the iPhone" },
                      "edit that arrived during the app's own save was dropped")
    }

    /// Opening a note checks its file, so an edit no folder event reported is still shown
    @MainActor
    func testReloadIfChangedReadsAnEditTheWatcherMissed() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let note = manager.createNote(title: "Pen", content: "old")
        let file = try XCTUnwrap(note.filePath)
        manager.loadAll()

        let loads = manager.loadStats.loadCount
        manager.reloadIfChanged(noteID: note.id)
        XCTAssertEqual(manager.loadStats.loadCount, loads, "an unchanged file must not reload the folder")

        var edited = note
        edited.content = "new from the iPhone"
        try edited.serializeToMarkdown().write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        // Past the quiet period of the app's own create above
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        manager.reloadIfChanged(noteID: note.id)
        XCTAssertEqual(manager.notes.first { $0.id == note.id }?.content, "new from the iPhone")
    }

    @MainActor
    func testReloadReadsChangedFilesEvenWithSameSize() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let note = manager.createNote(title: "Same size", content: "aaaa")
        let file = try XCTUnwrap(note.filePath)

        var edited = note
        edited.content = "bbbb"
        try edited.serializeToMarkdown().write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        manager.loadAll()

        XCTAssertEqual(manager.notes.first?.content, "bbbb")
    }

    @MainActor
    func testDeletedFileDisappearsOnReload() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let note = manager.createNote(title: "Gone soon", content: "x")
        try FileManager.default.removeItem(at: XCTUnwrap(note.filePath))
        manager.loadAll()
        XCTAssertTrue(manager.notes.isEmpty)
    }

    @MainActor
    func testCachedAgendaFollowsEveryChange() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        var note = manager.createNote(title: "Errands", content: "- [ ] buy stamps\npost letter tomorrow")
        XCTAssertEqual(manager.agendaItems.map(\.text), ["buy stamps", "post letter tomorrow"])
        XCTAssertEqual(manager.agendaItems.map(\.text), ["buy stamps", "post letter tomorrow"], "second read differs")

        note.content += "\n- [ ] new item"
        manager.save(note: note)
        XCTAssertEqual(manager.agendaItems.map(\.text), ["buy stamps", "post letter tomorrow", "new item"])

        manager.toggleChecklistItem(noteID: note.id, lineIndex: 0)
        XCTAssertEqual(manager.agendaItems.filter(\.isDone).map(\.text), ["buy stamps"])

        let other = manager.createNote(title: "Other", content: "- [ ] second note")
        XCTAssertEqual(Set(manager.agendaItems.map(\.text)), ["buy stamps", "post letter tomorrow", "new item", "second note"])

        manager.delete(note: other)
        XCTAssertFalse(manager.agendaItems.contains { $0.text == "second note" })
        XCTAssertEqual(manager.agendaItems(for: try XCTUnwrap(manager.notes.first)).count, 3)
    }

    // MARK: - The notes are published only when they change

    @MainActor
    func testASaveSetsTheNotesOnceAndAReloadThatFindsNothingNewNotAtAll() throws {
        // The folder under the name a listing gives its files, as a real notes folder has
        let temporary = makeRoot()
        let root = temporary.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + temporary.path, isDirectory: true) : temporary
        let manager = makeManager(root: root)
        manager.createProject(name: "Website")
        let first = manager.createNote(title: "First", content: "one")
        manager.createNote(title: "Second", content: "two", category: .project, targetName: "Website")

        var notesSet = 0
        var projectsSet = 0
        var kept: Set<AnyCancellable> = []
        manager.$notes.dropFirst().sink { _ in notesSet += 1 }.store(in: &kept)
        manager.$projects.dropFirst().sink { _ in projectsSet += 1 }.store(in: &kept)

        var edited = first
        edited.content = "one, and more"
        manager.save(note: edited)
        XCTAssertEqual(notesSet, 1, "one save, one change to draw")

        manager.loadAll()
        manager.loadAll()
        XCTAssertEqual(notesSet, 1, "nothing new on disk, nothing to draw")
        XCTAssertEqual(projectsSet, 0)

        // A change from elsewhere still comes in
        let file = try XCTUnwrap(manager.notes.first { $0.id == first.id }?.filePath)
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "and more", with: "and much more")
            .write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
        manager.loadAll()
        XCTAssertEqual(notesSet, 2)
        XCTAssertEqual(manager.notes.first { $0.id == first.id }?.content, "one, and much more")
    }

    // MARK: - The first read in the background

    @MainActor
    func testNotesReadInTheBackgroundAreTheSameAsNotesReadAtOnce() async throws {
        let temporary = makeRoot()
        let root = temporary.path.hasPrefix("/var/") ? URL(fileURLWithPath: "/private" + temporary.path, isDirectory: true) : temporary
        let writer = makeManager(root: root)
        writer.createProject(name: "Website", icon: "globe")
        writer.createNote(title: "Inbox idea", content: "call the bank tomorrow")
        writer.createNote(title: "Landing page", content: "Hero copy", category: .project, targetName: "Website")
        let fm = FileManager.default
        try "At the top\n".write(to: root.appendingPathComponent("Top.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appendingPathComponent("Journal"), withIntermediateDirectories: true)
        try "Slept well\n".write(to: root.appendingPathComponent("Journal/Monday.md"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: root.appendingPathComponent("Areas/Health"), withIntermediateDirectories: true)
        try "Go to bed earlier\n".write(to: root.appendingPathComponent("Areas/Health/Sleep.md"), atomically: true, encoding: .utf8)
        let atOnce = makeManager(root: root)

        let suite = "com.scatterednotes.app.tests.watcher.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let later = NoteStorageManager(settings: AppSettings(notesDirectoryURL: root, defaults: defaults), enableFileWatcher: false, readsInBackground: true)
        XCTAssertTrue(later.isReadingNotes)
        XCTAssertTrue(later.notes.isEmpty, "nothing is read on the main thread at launch")
        // Asked to read the folder meanwhile, as the app is when it becomes active: still nothing on the main thread
        later.loadAll()
        XCTAssertTrue(later.notes.isEmpty)

        await later.whenNotesAreRead()
        XCTAssertFalse(later.isReadingNotes)
        XCTAssertEqual(later.notes, atOnce.notes)
        XCTAssertEqual(later.notes.count, 5)
        XCTAssertEqual(later.projects, atOnce.projects)
        XCTAssertEqual(later.loadStats.loadCount, 1)
    }

    func testLookingForNotesFromICloudSlowsDownWhenNoneArrive() {
        // Walk the wait as the app does and note when it looks
        var quiet = 0
        var looks: [Int] = []
        while quiet < 60 {
            quiet += NoteStorageManager.iCloudPause(afterQuietSeconds: quiet)
            looks.append(quiet)
        }
        XCTAssertEqual(Array(looks.prefix(6)), [1, 2, 3, 4, 6, 8], "every second at first, so notes that come show at once")
        XCTAssertEqual(looks.filter { $0 > NoteStorageManager.iCloudQuietLimit }, [35, 50, 65], "four looks a minute when iCloud does not answer")
        XCTAssertEqual(NoteStorageManager.iCloudPause(afterQuietSeconds: 0), 1, "a note that arrives starts the wait over")
    }
}
