import Foundation
import SwiftUI

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()
    
    public static var defaultNotesDirectoryURL: URL {
        let defaultDocs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return defaultDocs.appendingPathComponent("ScatteredNotes", isDirectory: true)
    }
    
    private let storageKeyNotesDirectory = "settings.notesDirectory"
    #if os(macOS)
    private let storageKeyQuickCaptureShortcut = "settings.quickCaptureShortcut"
    private let storageKeySearchShortcut = "settings.searchShortcut"
    #endif
    private let storageKeyDefaultEditorFontSize = "settings.editorFontSize"
    private let storageKeyQuickNoteAutoSave = "settings.quickNoteAutoSave"
    private let storageKeyHiddenRecents = "settings.hiddenRecentNotes"
    private let storageKeySuggestNotes = "settings.suggestNotes"
    private let storageKeyLastNote = "settings.lastNoteID"
    private let storageKeyLastCursor = "settings.lastCursorOffset"
    private let storageKeyCursorMemory = "settings.cursorMemory"
    
    // Injected so tests can use an isolated suite instead of the app's real preferences
    private let defaults: UserDefaults
    
    @Published public var notesDirectoryURL: URL {
        didSet {
            defaults.set(notesDirectoryURL.path, forKey: storageKeyNotesDirectory)
        }
    }
    
    /// Whether a notes folder was ever set, as opposed to the app running on the default one
    public var hasChosenNotesFolder: Bool {
        defaults.string(forKey: storageKeyNotesDirectory) != nil
    }

    @Published public var editorFontSize: Double {
        didSet {
            defaults.set(editorFontSize, forKey: storageKeyDefaultEditorFontSize)
        }
    }

    /// The text sizes a note can be shown in, in points
    public static let editorFontSizes: ClosedRange<Double> = 10...32
    public static let defaultEditorFontSize = 14.0

    public func makeTextBigger() {
        editorFontSize = min(Self.editorFontSizes.upperBound, editorFontSize + 1)
    }

    public func makeTextSmaller() {
        editorFontSize = max(Self.editorFontSizes.lowerBound, editorFontSize - 1)
    }

    public func resetTextSize() {
        editorFontSize = Self.defaultEditorFontSize
    }
    
    /// Whether Quick Note saves as you type, instead of only when Save is pressed
    @Published public var quickNoteAutoSave: Bool {
        didSet {
            defaults.set(quickNoteAutoSave, forKey: storageKeyQuickNoteAutoSave)
        }
    }

    /// Notes taken off the sidebar's Recent list, each with the time it was last edited when it was taken off,
    /// so it comes back once it is edited again. Kept on this device only.
    @Published public var hiddenRecents: [UUID: Date] {
        didSet {
            let saved = Dictionary(uniqueKeysWithValues: hiddenRecents.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) })
            defaults.set(saved, forKey: storageKeyHiddenRecents)
        }
    }

    /// Whether the Links column suggests notes close in meaning, using the word model built into the Mac. Off to begin with.
    @Published public var suggestNotes: Bool {
        didSet { defaults.set(suggestNotes, forKey: storageKeySuggestNotes) }
    }

    /// The note and cursor position last typed in, kept on this device. Not published: nothing on screen
    /// follows it, and it is written on every cursor move.
    public var lastPlace: LastPlace? {
        get {
            guard let text = defaults.string(forKey: storageKeyLastNote), let id = UUID(uuidString: text) else { return nil }
            return LastPlace(noteID: id, offset: defaults.integer(forKey: storageKeyLastCursor))
        }
        set {
            defaults.set(newValue?.noteID.uuidString, forKey: storageKeyLastNote)
            defaults.set(newValue?.offset ?? 0, forKey: storageKeyLastCursor)
        }
    }

    /// The cursor position of each note last typed in, kept on this device. Held in memory and written a moment
    /// after the last move, since it changes on every key press.
    private var cursorMemoryStore: CursorMemory?
    private var cursorSave: DispatchWorkItem?

    private var cursorMemory: CursorMemory {
        if let cursorMemoryStore { return cursorMemoryStore }
        let loaded = defaults.data(forKey: storageKeyCursorMemory).flatMap { try? JSONDecoder().decode(CursorMemory.self, from: $0) } ?? CursorMemory()
        cursorMemoryStore = loaded
        return loaded
    }

    /// Where the cursor was in a note, or nil when it was never in it
    public func cursorOffset(for noteID: UUID) -> Int? {
        cursorMemory.offset(for: noteID)
    }

    public func rememberCursor(_ offset: Int, for noteID: UUID) {
        var memory = cursorMemory
        memory.remember(offset, for: noteID)
        cursorMemoryStore = memory
        cursorSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.flushCursorMemory() }
        cursorSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    public func flushCursorMemory() {
        cursorSave?.cancel()
        cursorSave = nil
        guard let memory = cursorMemoryStore else { return }
        defaults.set(try? JSONEncoder().encode(memory), forKey: storageKeyCursorMemory)
    }

    #if os(macOS)
    /// Global shortcut that opens Quick Capture from any app
    @Published public var quickCaptureShortcut: HotKeyShortcut {
        didSet { save(quickCaptureShortcut, forKey: storageKeyQuickCaptureShortcut) }
    }
    
    /// Global shortcut that opens search over all notes from any app
    @Published public var searchShortcut: HotKeyShortcut {
        didSet { save(searchShortcut, forKey: storageKeySearchShortcut) }
    }
    
    private func save(_ shortcut: HotKeyShortcut, forKey key: String) {
        defaults.set(try? JSONEncoder().encode(shortcut), forKey: key)
    }
    
    private static func loadShortcut(from defaults: UserDefaults, key: String, fallback: HotKeyShortcut) -> HotKeyShortcut {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HotKeyShortcut.self, from: $0) } ?? fallback
    }
    #endif
    
    /// Names this install in the files it writes next to the notes, so two devices never write the same file
    public var deviceID: String {
        if let saved = defaults.string(forKey: "deviceID") { return saved }
        let made = UUID().uuidString.prefix(8).lowercased()
        defaults.set(String(made), forKey: "deviceID")
        return String(made)
    }

    public init(notesDirectoryURL: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        
        if let customURL = notesDirectoryURL {
            self.notesDirectoryURL = customURL
        } else if let savedPath = defaults.string(forKey: storageKeyNotesDirectory),
           !savedPath.isEmpty {
            self.notesDirectoryURL = URL(fileURLWithPath: savedPath, isDirectory: true)
        } else {
            self.notesDirectoryURL = Self.defaultNotesDirectoryURL
        }
        
        let savedFontSize = defaults.double(forKey: storageKeyDefaultEditorFontSize)
        self.editorFontSize = savedFontSize > 0 ? savedFontSize : 14.0
        self.quickNoteAutoSave = defaults.object(forKey: storageKeyQuickNoteAutoSave) as? Bool ?? true
        self.suggestNotes = defaults.bool(forKey: storageKeySuggestNotes)
        let savedHidden = defaults.dictionary(forKey: storageKeyHiddenRecents) as? [String: Double] ?? [:]
        self.hiddenRecents = savedHidden.reduce(into: [:]) { result, entry in
            if let id = UUID(uuidString: entry.key) { result[id] = Date(timeIntervalSince1970: entry.value) }
        }
        #if os(macOS)
        self.quickCaptureShortcut = Self.loadShortcut(from: defaults, key: storageKeyQuickCaptureShortcut, fallback: .quickCaptureDefault)
        self.searchShortcut = Self.loadShortcut(from: defaults, key: storageKeySearchShortcut, fallback: .searchDefault)
        #endif
    }
    
    public func resetToDefault() {
        self.notesDirectoryURL = Self.defaultNotesDirectoryURL
        self.editorFontSize = 14.0
    }
}
