import XCTest
@testable import ScatteredNotes

/// Guards against losing or corrupting notes: lossless file round trips, crash leftovers,
/// and the rule that merely opening the app never rewrites a note file.
final class DataSafetyTests: XCTestCase {
    // MARK: - Helpers
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private let nastyPieces = [
        "---", "--- ", "----", "\n", "\n\n", "\r\n", "title: x", "id: nope", "type: project", "\"", "\\", "\\\"",
        "'", ":", "#tag", "- [ ] todo", "- [x] done", "---\ntitle: fake\n---", "emoji 🍅🚀", "日本語", "é", "\t",
        "   ", "[]", "tags: [\"a\"]", "<!-- c -->", "```", "a---b", "%", "{{}}", "\u{0}", "\u{2028}"
    ]

    private func randomText(_ rng: inout SeededGenerator, maxPieces: Int = 14) -> String {
        (0..<Int.random(in: 0...maxPieces, using: &rng))
            .map { _ in nastyPieces.randomElement(using: &rng)! }
            .joined(separator: Bool.random(using: &rng) ? "" : " ")
    }

    @MainActor
    private func makeManager(root: URL) -> NoteStorageManager {
        let suite = "com.scatterednotes.app.tests.safety.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return NoteStorageManager(settings: AppSettings(notesDirectoryURL: root, defaults: defaults), enableFileWatcher: false)
    }

    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func mdFiles(in root: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (enumerator?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "md" }
    }

    // MARK: - Serialization round trip
    func testRoundTripPreservesContentAndTitleExactly() {
        var rng = SeededGenerator(state: 42)
        for i in 0..<3000 {
            let note = Note(
                title: randomText(&rng, maxPieces: 5).replacingOccurrences(of: "\u{0}", with: ""),
                content: randomText(&rng),
                categoryType: [.inbox, .project, .area].randomElement(using: &rng)!,
                targetName: Bool.random(using: &rng) ? "Proj \(i)" : nil,
                isPinned: Bool.random(using: &rng)
            )
            let parsed = Note.parse(from: note.serializeToMarkdown())
            // A two-character line break (CR LF) is read as a plain one; nothing else about the text changes
            XCTAssertEqual(parsed.content, note.content.replacingOccurrences(of: "\r\n", with: "\n"), "content changed in iteration \(i): \(note.content.debugDescription)")
            XCTAssertEqual(parsed.id, note.id, "id changed in iteration \(i)")
            XCTAssertEqual(parsed.categoryType, note.categoryType)
            XCTAssertEqual(parsed.isPinned, note.isPinned)
            // Blank titles are replaced by the first line of the body on load, by design
            if !note.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                XCTAssertEqual(parsed.title.unicodeScalars.map(\.value), note.title.unicodeScalars.map(\.value), "title changed in iteration \(i): \(note.title.debugDescription)")
            }
        }
    }

    func testRepeatedSaveLoadCyclesAreStable() {
        var note = Note(title: "He said \"hi\" \\ --- ok", content: "---\nbody\n\n\n")
        let first = note.serializeToMarkdown()
        for _ in 0..<50 {
            note = Note.parse(from: note.serializeToMarkdown())
        }
        XCTAssertEqual(note.serializeToMarkdown(), first, "title or body drifts with every save")
    }

    func testTitleContainingDelimiterDoesNotLeakIntoBody() {
        let note = Note(title: "Plan --- phase 2", content: "real body")
        let parsed = Note.parse(from: note.serializeToMarkdown())
        XCTAssertEqual(parsed.title, "Plan --- phase 2")
        XCTAssertEqual(parsed.content, "real body")
    }

    func testBodyKeepsLeadingAndTrailingBlankLines() {
        let note = Note(title: "t", content: "\n\nstart\nend\n\n")
        XCTAssertEqual(Note.parse(from: note.serializeToMarkdown()).content, "\n\nstart\nend\n\n")
    }

    func testLegacyFilesStillParse() {
        let legacy = """
        ---
        id: 02EFF95A-FF15-4719-990A-0A091ABE49F6
        title: "Old \\"quoted\\" title"
        type: project
        target: "dsa"
        created_at: 2026-10-26T10:00:00.000Z
        updated_at: 2026-10-26T11:00:00.000Z
        pinned: true
        tags: ["a", "b"]
        ---

        Body line 1
        --- not frontmatter
        Body line 3
        """
        let note = Note.parse(from: legacy)
        XCTAssertEqual(note.title, "Old \"quoted\" title")
        XCTAssertEqual(note.targetName, "dsa")
        XCTAssertTrue(note.isPinned)
        XCTAssertEqual(note.tags, ["a", "b"])
        XCTAssertEqual(note.content, "Body line 1\n--- not frontmatter\nBody line 3")
    }

    func testTextWithoutFrontmatterIsKeptWhole() {
        for raw in ["plain text", "--- \nhr only\nno closing", "---\nunterminated: yes", "", "---", "----\ntext\n----\nmore"] {
            XCTAssertEqual(Note.parse(from: raw).content, raw, "lost text of \(raw.debugDescription)")
        }
    }

    // MARK: - Disk behaviour
    @MainActor
    func testManySavesAllSurviveAFreshLoad() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        var rng = SeededGenerator(state: 7)
        var expected: [UUID: String] = [:]

        var notes: [Note] = (0..<25).map { manager.createNote(title: "Note \($0)", content: "seed \($0)") }
        for round in 0..<200 {
            let index = Int.random(in: 0..<notes.count, using: &rng)
            var note = notes[index]
            note.content = randomText(&rng) + " round \(round)"
            manager.save(note: note)
            notes[index] = manager.notes.first { $0.id == note.id }!
        }
        for note in notes { expected[note.id] = note.content }

        // Simulates a crash and relaunch: a brand new manager reads only what is on disk
        let reloaded = makeManager(root: root)
        XCTAssertEqual(reloaded.notes.count, 25)
        XCTAssertEqual(mdFiles(in: root).count, 25)
        for note in reloaded.notes {
            // A two-character line break (CR LF) is kept as a plain one; nothing else about the text changes
            XCTAssertEqual(note.content, expected[note.id]?.replacingOccurrences(of: "\r\n", with: "\n"), "note \(note.title) differs after reload")
        }
    }

    @MainActor
    func testNotesLeftInAreasMoveToTheInboxAsTags() throws {
        let root = makeRoot()
        let fm = FileManager.default
        let home = root.appendingPathComponent("Areas/Home Office", isDirectory: true)
        let empty = root.appendingPathComponent("Areas/ideas", isDirectory: true)
        let kept = root.appendingPathComponent("Areas/Scans", isDirectory: true)
        for dir in [home, empty, kept] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        try Data("{\"icon\":\"heart.fill\"}".utf8).write(to: empty.appendingPathComponent(".metadata.json"))
        try Data("not a note".utf8).write(to: kept.appendingPathComponent("scan.pdf"))
        let desk = Note(title: "Desk", content: "Buy a lamp\n", categoryType: .area, targetName: "Home Office")
        try desk.serializeToMarkdown().write(to: home.appendingPathComponent("desk.md"), atomically: true, encoding: .utf8)
        let tagged = Note(title: "Chair", content: "Fix the chair #home-office", categoryType: .area, targetName: "Home Office")
        try tagged.serializeToMarkdown().write(to: home.appendingPathComponent("chair.md"), atomically: true, encoding: .utf8)

        let manager = makeManager(root: root)

        let moved = try XCTUnwrap(manager.notes.first { $0.id == desk.id })
        XCTAssertEqual(moved.categoryType, .inbox)
        XCTAssertEqual(moved.content, "Buy a lamp\n\n#home-office")
        XCTAssertEqual(moved.tags, ["home-office"])
        XCTAssertEqual(moved.filePath?.deletingLastPathComponent().path, manager.inboxURL.path)
        let chair = try XCTUnwrap(manager.notes.first { $0.id == tagged.id })
        XCTAssertEqual(chair.content, "Fix the chair #home-office", "a tag already there isn't added twice")
        XCTAssertEqual(mdFiles(in: root).count, 2)
        XCTAssertFalse(fm.fileExists(atPath: home.path))
        XCTAssertFalse(fm.fileExists(atPath: empty.path))
        XCTAssertTrue(fm.fileExists(atPath: kept.appendingPathComponent("scan.pdf").path), "other files are never removed")

        let reloaded = makeManager(root: root)
        XCTAssertEqual(Set(reloaded.notes.map(\.id)), [desk.id, tagged.id])
        XCTAssertTrue(reloaded.notes.allSatisfy { $0.categoryType == .inbox })
    }

    // MARK: - A file without an id is the same note at every launch

    @MainActor
    func testANoteWithoutAnIDKeepsItsIdentityBetweenLaunches() throws {
        let root = makeRoot()
        let fm = FileManager.default
        let journal = root.appendingPathComponent("Journal", isDirectory: true)
        try fm.createDirectory(at: journal, withIntermediateDirectories: true)
        try "Slept well\n".write(to: journal.appendingPathComponent("Monday.md"), atomically: true, encoding: .utf8)
        try "Slept badly\n".write(to: journal.appendingPathComponent("Tuesday.md"), atomically: true, encoding: .utf8)
        try "At the top\n".write(to: root.appendingPathComponent("Monday.md"), atomically: true, encoding: .utf8)

        let first = makeManager(root: root)
        let second = makeManager(root: root)
        XCTAssertEqual(first.notes.count, 3, "three files, three notes: none hides another")
        XCTAssertEqual(Set(first.notes.map(\.id)).count, 3)
        for note in first.notes {
            XCTAssertEqual(second.notes.first { $0.filePath?.lastPathComponent == note.filePath?.lastPathComponent && $0.content == note.content }?.id, note.id)
        }

        // The same folder at another place, as on another device, gives the same ids
        let copy = makeRoot()
        try fm.copyItem(at: root, to: copy)
        XCTAssertEqual(Set(makeManager(root: copy).notes.map(\.id)), Set(first.notes.map(\.id)))

        // Once the app saves the note, the id is in the file and moves with it
        var monday = try XCTUnwrap(first.notes.first { $0.content.contains("Slept well") })
        monday.content += "Woke at six\n"
        first.save(note: monday)
        let file = try XCTUnwrap(first.notes.first { $0.id == monday.id }?.filePath)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains("id: \(monday.id.uuidString)"))
    }

    // MARK: - Typing stays quick

    /// Each save used to be reported back by the folder watcher and read the whole folder again, which in
    /// iCloud Drive held up typing for about a second at every pause
    @MainActor
    func testTheAppsOwnSavesDoNotReadTheFolderAgain() throws {
        let root = makeRoot()
        let suite = "com.scatterednotes.app.tests.safety.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let manager = NoteStorageManager(settings: AppSettings(notesDirectoryURL: root, defaults: UserDefaults(suiteName: suite)!),
                                         enableFileWatcher: true)
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(1.5)) }
        var note = manager.createNote(content: "first line")
        settle()

        let before = manager.loadStats.loadCount
        for word in ["two", "three", "four"] {
            note.content += "\n" + word
            // As the editor does: look for a version saved elsewhere, then save
            manager.reloadIfChanged(noteID: note.id)
            manager.save(note: note)
            manager.reloadIfChanged(noteID: note.id)
            settle()
        }
        XCTAssertEqual(manager.loadStats.loadCount, before, "the app's own saves are not read back")

        // A change made by another app is still read
        let file = try XCTUnwrap(manager.notes.first { $0.id == note.id }?.filePath)
        let text = try String(contentsOf: file, encoding: .utf8)
        try (text + "\nfrom elsewhere").write(to: file, atomically: true, encoding: .utf8)
        settle()
        XCTAssertGreaterThan(manager.loadStats.loadCount, before)
        XCTAssertTrue(manager.notes.first { $0.id == note.id }?.content.hasSuffix("from elsewhere") == true)
    }

    // MARK: - A delete can be taken back

    @MainActor
    func testDeletedNotesAndProjectsGoToTheTrash() throws {
        let fm = FileManager.default
        let manager = makeManager(root: makeRoot())
        let trash = makeRoot()
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        manager.moveToTrash = { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) }

        let note = manager.createNote(title: "Idea", content: "Keep this")
        let file = try XCTUnwrap(note.filePath)
        manager.delete(note: note)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        XCTAssertTrue(manager.notes.isEmpty)
        XCTAssertTrue(try String(contentsOf: trash.appendingPathComponent(file.lastPathComponent), encoding: .utf8).contains("Keep this"))

        // A project goes as one folder, with its notes and its icon
        manager.createProject(name: "Website", icon: "globe")
        manager.createNote(title: "Landing page", content: "Hero copy", category: .project, targetName: "Website")
        manager.deleteProject(name: "Website")
        XCTAssertTrue(manager.projects.isEmpty)
        XCTAssertTrue(manager.notes.isEmpty)
        let trashed = trash.appendingPathComponent("Website", isDirectory: true)
        XCTAssertTrue(fm.fileExists(atPath: trashed.appendingPathComponent(".metadata.json").path))
        XCTAssertEqual(mdFiles(in: trashed).count, 1)

        // A draft the app made itself and that was emptied again leaves nothing behind
        let draft = manager.createNote(title: "", content: "x")
        manager.delete(note: draft, permanently: true)
        XCTAssertFalse(fm.fileExists(atPath: try XCTUnwrap(draft.filePath).path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: trash.path).sorted(), ["Website", file.lastPathComponent].sorted())
    }

    @MainActor
    func testAPinnedProjectComesFirstAndKeepsItsIcon() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        manager.createProject(name: "Apples")
        manager.createProject(name: "Website", icon: "globe")
        // A folder of the vault's own, as in Obsidian, can be pinned too
        let journal = root.appendingPathComponent("Journal", isDirectory: true)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        try "Slept well".write(to: journal.appendingPathComponent("Monday.md"), atomically: true, encoding: .utf8)
        manager.loadAll()
        XCTAssertEqual(manager.projects.map(\.name), ["Apples", "Journal", "Website"])

        for name in ["Website", "Journal"] {
            XCTAssertTrue(manager.togglePin(project: try XCTUnwrap(manager.projects.first { $0.name == name })))
        }
        XCTAssertEqual(manager.projects.map(\.name), ["Journal", "Website", "Apples"])

        // The same at the next launch, or on another device
        let later = makeManager(root: root)
        XCTAssertEqual(later.projects.map(\.name), ["Journal", "Website", "Apples"])
        let website = try XCTUnwrap(later.projects.first { $0.name == "Website" })
        XCTAssertTrue(website.isPinned)
        XCTAssertEqual(website.customIcon, "globe")

        XCTAssertTrue(later.togglePin(project: website))
        XCTAssertEqual(later.projects.map(\.name), ["Journal", "Apples", "Website"])
        XCTAssertEqual(later.projects.last?.customIcon, "globe")
    }

    @MainActor
    func testPinningNeverWritesOverAFileItCannotRead() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        manager.createProject(name: "Website")
        let file = root.appendingPathComponent("Projects/Website/.metadata.json")
        try Data("not what the app writes".utf8).write(to: file)
        XCTAssertFalse(manager.togglePin(project: try XCTUnwrap(manager.projects.first)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not what the app writes")
    }

    @MainActor
    func testANoteIsStillDeletedWhereThereIsNoTrash() throws {
        struct NoTrash: Error {}
        let manager = makeManager(root: makeRoot())
        manager.moveToTrash = { _ in throw NoTrash() }
        let note = manager.createNote(title: "Idea", content: "Gone")
        manager.delete(note: note)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(note.filePath).path))
        XCTAssertTrue(manager.notes.isEmpty)
    }

    // MARK: - A project name is one folder name

    func testProjectNameIsOneFolderName() {
        XCTAssertEqual(NoteStorageManager.projectName("Website"), "Website")
        XCTAssertEqual(NoteStorageManager.projectName("  Q4 plan  "), "Q4 plan")
        XCTAssertEqual(NoteStorageManager.projectName("Client/Acme"), "Client-Acme")
        XCTAssertEqual(NoteStorageManager.projectName("a:b\\c"), "a-b-c")
        XCTAssertEqual(NoteStorageManager.projectName("../../Library"), "-..-Library")
        XCTAssertEqual(NoteStorageManager.projectName(".hidden"), "hidden")
        XCTAssertNil(NoteStorageManager.projectName("."))
        XCTAssertNil(NoteStorageManager.projectName(".."))
        XCTAssertNil(NoteStorageManager.projectName("   "))
        XCTAssertNil(NoteStorageManager.projectName(nil))
    }

    @MainActor
    func testAProjectNameNeverLeadsOutOfTheProjectsFolder() throws {
        let fileManager = FileManager.default
        let manager = makeManager(root: makeRoot())
        let projects = manager.projectsURL.resolvingSymlinksInPath().path + "/"
        // A folder next to the notes folder that no project name may reach
        let outside = manager.rootURL.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try Data("keep".utf8).write(to: outside.appendingPathComponent("keep.txt"))
        let escape = "../../" + outside.lastPathComponent

        XCTAssertEqual(manager.createProject(name: "Client/Acme"), "Client-Acme")
        XCTAssertEqual(manager.projects.map(\.name), ["Client-Acme"])
        XCTAssertNil(manager.createProject(name: ".."))

        // Deleting by a name that is a path deletes nothing
        manager.deleteProject(name: escape)
        manager.deleteProject(name: "..")
        XCTAssertTrue(fileManager.fileExists(atPath: outside.appendingPathComponent("keep.txt").path))
        XCTAssertTrue(fileManager.fileExists(atPath: manager.projectsURL.path))

        // A new note, and a note whose file names such a project, stay inside Projects/
        let made = manager.createNote(title: "Brief", content: "Scope", category: .project, targetName: escape)
        XCTAssertTrue(try XCTUnwrap(made.filePath).resolvingSymlinksInPath().path.hasPrefix(projects))
        try fileManager.createDirectory(at: manager.inboxURL, withIntermediateDirectories: true)
        let file = manager.inboxURL.appendingPathComponent("Foreign.md")
        try "---\nid: \(UUID().uuidString)\ntitle: \"Foreign\"\ntype: project\ntarget: \"\(escape)\"\n---\nFrom elsewhere\n"
            .write(to: file, atomically: true, encoding: .utf8)
        manager.loadAll()
        var foreign = try XCTUnwrap(manager.notes.first { $0.title == "Foreign" })
        foreign.content += "more"
        manager.save(note: foreign)
        let saved = try XCTUnwrap(manager.notes.first { $0.title == "Foreign" })
        XCTAssertTrue(try XCTUnwrap(saved.filePath).resolvingSymlinksInPath().path.hasPrefix(projects))
        XCTAssertEqual(saved.targetName, made.targetName)
        XCTAssertTrue(manager.projects.contains { $0.name == saved.targetName })
        XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: outside.path), ["keep.txt"])
    }

    /// An Obsidian vault laid out as Projects/Areas/Resources has an Areas/ folder of its own
    @MainActor
    func testAVaultsOwnAreasFolderIsLeftAsItIs() throws {
        let root = makeRoot()
        let fm = FileManager.default
        let health = root.appendingPathComponent("Areas/Health", isDirectory: true)
        try fm.createDirectory(at: health, withIntermediateDirectories: true)
        let file = health.appendingPathComponent("Sleep.md")
        let text = "---\ntags:\n  - health\n---\nGo to bed earlier\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        // One note an older version of the app filed in the same area
        let old = Note(title: "Old", content: "from the app", categoryType: .area, targetName: "Health")
        try old.serializeToMarkdown().write(to: health.appendingPathComponent("old.md"), atomically: true, encoding: .utf8)

        let manager = makeManager(root: root)

        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text, "the vault's note is not rewritten")
        let sleep = try XCTUnwrap(manager.notes.first { $0.filePath?.lastPathComponent == "Sleep.md" })
        XCTAssertEqual(sleep.categoryType, .project)
        XCTAssertEqual(sleep.targetName, "Health")
        XCTAssertTrue(manager.projects.contains { $0.name == "Health" })
        XCTAssertEqual(manager.notes.first { $0.id == old.id }?.categoryType, .inbox, "the app's own area note still moves to the Inbox")

        var edited = sleep
        edited.content = "Go to bed earlier\nNo screens"
        XCTAssertEqual(manager.save(note: edited), .saved)
        XCTAssertTrue(fm.fileExists(atPath: file.path), "an edit keeps the note in the vault's folder")
        XCTAssertEqual(manager.notes.first { $0.id == sleep.id }?.filePath?.resolvingSymlinksInPath().path, file.resolvingSymlinksInPath().path)
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("Projects/Health").path))
    }

    @MainActor
    func testMovingNotesBetweenFoldersNeverLosesOrDuplicatesThem() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        manager.createProject(name: "Alpha")
        manager.createProject(name: "Beta")
        var note = manager.createNote(title: "Traveller", content: "keep me --- safe\n- [ ] item")
        var rng = SeededGenerator(state: 99)

        for _ in 0..<40 {
            switch Int.random(in: 0..<3, using: &rng) {
            case 0: manager.move(note: note, to: .inbox, targetName: nil)
            case 1: manager.move(note: note, to: .project, targetName: "Alpha")
            default: manager.move(note: note, to: .project, targetName: "Beta")
            }
            note = try XCTUnwrap(manager.notes.first { $0.id == note.id })
            XCTAssertEqual(mdFiles(in: root).count, 1, "move left a duplicate or lost the file")
            XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(note.filePath).path))
        }

        let reloaded = makeManager(root: root)
        XCTAssertEqual(reloaded.notes.count, 1)
        XCTAssertEqual(reloaded.notes[0].content, "keep me --- safe\n- [ ] item")
        XCTAssertEqual(reloaded.notes[0].categoryType, note.categoryType)
    }

    @MainActor
    func testLoadingNeverRewritesExistingFiles() throws {
        let root = makeRoot()
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)

        let samples: [String: Data] = [
            "no-frontmatter.md": Data("just text\n--- \nmore".utf8),
            "broken-frontmatter.md": Data("---\ntitle: \"oops\nid: not-a-uuid\n".utf8),
            "crlf.md": Data("---\r\ntitle: \"crlf\"\r\n---\r\n\r\nbody\r\n".utf8),
            "empty.md": Data(),
            "invalid-utf8.md": Data([0xFF, 0xFE, 0x00, 0x41, 0xC3, 0x28]),
            "legacy.md": Data("---\nid: 02EFF95A-FF15-4719-990A-0A091ABE49F6\ntitle: \"Legacy\"\n---\n\nhello\n\n\n".utf8)
        ]
        for (name, data) in samples { try data.write(to: inbox.appendingPathComponent(name)) }

        let manager = makeManager(root: root)
        manager.loadAll()
        manager.loadAll()

        for (name, data) in samples {
            XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent(name)), data, "\(name) was modified by loading")
        }
        XCTAssertEqual(mdFiles(in: root).count, samples.count, "a file was added or removed by loading")
    }

    @MainActor
    func testUnreadableFileSurvivesOtherNotesBeingSaved() throws {
        let root = makeRoot()
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let garbage = Data([0xFF, 0xFE, 0xFD, 0xC3, 0x28])
        try garbage.write(to: inbox.appendingPathComponent("2026-01-01_garbled.md"))

        let manager = makeManager(root: root)
        for i in 0..<10 { manager.createNote(title: "n\(i)", content: "c\(i)") }

        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("2026-01-01_garbled.md")), garbage)
    }

    @MainActor
    func testCrashLeftoversDoNotBreakOrDuplicateNotes() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let note = manager.createNote(title: "Survivor", content: "important")
        let file = try XCTUnwrap(note.filePath)

        // Leftovers a crash can leave behind: temp files from an atomic write, and a note copied
        // to a second folder halfway through a move
        try Data("partial".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent(".Survivor.md.sb-1234-abcd"))
        try Data("partial".utf8).write(to: file.deletingLastPathComponent().appendingPathComponent("tmp.md.partial"))
        manager.createProject(name: "Alpha")
        let copyDir = root.appendingPathComponent("Projects/Alpha", isDirectory: true)
        try FileManager.default.copyItem(at: file, to: copyDir.appendingPathComponent(file.lastPathComponent))

        let reloaded = makeManager(root: root)
        XCTAssertEqual(reloaded.notes.count, 1, "duplicate copy shows twice")
        XCTAssertEqual(reloaded.notes.first?.content, "important")
        XCTAssertEqual(Set(reloaded.notes.map(\.id)).count, reloaded.notes.count)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: copyDir.appendingPathComponent(file.lastPathComponent).path), "loader must not delete the extra copy")
    }

    @MainActor
    func testOpeningANoteWithoutMarkersNeverRewritesIt() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let note = manager.createNote(title: "Plans", content: "x")
        let file = try XCTUnwrap(note.filePath)
        let written = "---\nid: \(note.id)\ntitle: Plans\n---\n\nbuy tomatoes today\n- [x] call bank tomorrow\n"
        try written.write(to: file, atomically: true, encoding: .utf8)

        let reloaded = makeManager(root: root)

        XCTAssertEqual(reloaded.agendaItems(for: reloaded.notes[0]).count, 2)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), written, "opening a note rewrote its file")
    }

    @MainActor
    func testDeletingOneNoteLeavesAllOthersIntact() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        let keep = (0..<5).map { manager.createNote(title: "same title", content: "body \($0)") }
        let doomed = manager.createNote(title: "same title", content: "delete me")

        manager.delete(note: doomed)

        let reloaded = makeManager(root: root)
        XCTAssertEqual(Set(reloaded.notes.map(\.content)), Set(keep.map(\.content)))
    }

    @MainActor
    func testSameTitleNotesGetSeparateFiles() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        for i in 0..<30 { manager.createNote(title: "Untitled Note", content: "n\(i)") }

        XCTAssertEqual(mdFiles(in: root).count, 30, "a note overwrote another one's file")
        XCTAssertEqual(Set(makeManager(root: root).notes.map(\.content)).count, 30)
    }

    // MARK: - A file changed by another device is never saved over unseen

    /// Rewrites a note's file the way another device does: new text, later date, no reload in the app
    @MainActor
    private func changeElsewhere(_ note: Note, content: String, in manager: NoteStorageManager) throws {
        var other = try XCTUnwrap(manager.notes.first { $0.id == note.id })
        other.content = content
        let file = try XCTUnwrap(other.filePath)
        try other.serializeToMarkdown().write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: file.path)
    }

    @MainActor
    func testSavingAnOlderCopyDoesNotReplaceANewerFile() throws {
        let manager = makeManager(root: makeRoot())
        let note = manager.createNote(title: "Trip", content: "pack bag")
        try changeElsewhere(note, content: "pack bag\nbook taxi", in: manager)

        var typed = note
        typed.content = "pack bag and shoes"
        XCTAssertEqual(manager.save(note: typed), .changedElsewhere)
        XCTAssertEqual(manager.notes.first?.content, "pack bag\nbook taxi", "the newer version is shown")
        XCTAssertTrue(try String(contentsOf: XCTUnwrap(note.filePath), encoding: .utf8).contains("book taxi"))

        // Once the newer version has been seen, saving over it is the person's choice
        var kept = try XCTUnwrap(manager.notes.first)
        kept.content = "pack bag and shoes"
        XCTAssertEqual(manager.save(note: kept), .saved)
        XCTAssertEqual(manager.notes.first?.content, "pack bag and shoes")
    }

    @MainActor
    func testAFileWhoseDateAloneChangedIsStillSaved() throws {
        let manager = makeManager(root: makeRoot())
        var note = manager.createNote(title: "Same", content: "text")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: XCTUnwrap(note.filePath).path)
        note.content = "text and more"
        XCTAssertEqual(manager.save(note: note), .saved)
        XCTAssertEqual(manager.save(note: try XCTUnwrap(manager.notes.first)), .unchanged)
    }

    @MainActor
    func testTickingAndPinningKeepAChangeMadeElsewhere() throws {
        let manager = makeManager(root: makeRoot())
        let note = manager.createNote(title: "List", content: "- [ ] milk\n- [ ] eggs")
        try changeElsewhere(note, content: "added on the phone\n- [ ] milk\n- [ ] eggs", in: manager)

        // The Dashboard still shows the older copy, where eggs is line 1
        manager.toggleChecklistItem(noteID: note.id, lineIndex: 1)
        XCTAssertTrue(try XCTUnwrap(manager.notes.first).content.hasPrefix("added on the phone\n- [ ] milk\n- [x] eggs"), manager.notes.first?.content ?? "")

        try changeElsewhere(note, content: "second change\n- [ ] milk", in: manager)
        manager.togglePin(note: note)
        let pinned = try XCTUnwrap(manager.notes.first)
        XCTAssertTrue(pinned.isPinned)
        XCTAssertEqual(pinned.content, "second change\n- [ ] milk")
    }

    @MainActor
    func testTickingALineThatIsGoneElsewhereChangesNothing() throws {
        let manager = makeManager(root: makeRoot())
        let note = manager.createNote(title: "List", content: "- [ ] milk\n- [ ] eggs")
        try changeElsewhere(note, content: "- [ ] milk\n- [ ] bread", in: manager)
        manager.toggleChecklistItem(noteID: note.id, lineIndex: 1)
        XCTAssertEqual(manager.notes.first?.content, "- [ ] milk\n- [ ] bread")
    }

    // MARK: - A version iCloud could not merge is kept as a copy

    func testTheLosingVersionBecomesACopyBesideItsNote() throws {
        let note = Note(title: "Plan", content: "written on the Mac", categoryType: .project, targetName: "Trip")
        var other = note
        other.content = "written on the iPhone"
        let copy = try XCTUnwrap(NoteStorageManager.conflictCopy(of: note, holding: other.serializeToMarkdown()))
        XCTAssertEqual(copy.title, "Plan (conflicting copy)")
        XCTAssertEqual(copy.content, "written on the iPhone")
        XCTAssertEqual(copy.categoryType, .project)
        XCTAssertEqual(copy.targetName, "Trip")
        XCTAssertNotEqual(copy.id, note.id)
        // A second device that finds the same version makes the same note, so it shows once
        XCTAssertEqual(NoteStorageManager.conflictCopy(of: note, holding: other.serializeToMarkdown())?.id, copy.id)
    }

    func testAVersionThatSaysTheSameMakesNoCopy() {
        let note = Note(title: "Plan", content: "the same on both")
        XCTAssertNil(NoteStorageManager.conflictCopy(of: note, holding: note.serializeToMarkdown()))
    }

    // MARK: - A note that cannot be written is never lost quietly

    /// A notes folder that cannot be written to, as a full disk or a folder that went away behaves
    @MainActor
    private func lock(_ folder: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
    }

    @MainActor
    func testAFailedSaveIsReportedAndLeavesTheNoteAsItWas() throws {
        let manager = makeManager(root: makeRoot())
        var note = manager.createNote(title: "Kept", content: "first")
        XCTAssertNil(manager.saveFailure)
        try lock(XCTUnwrap(note.filePath).deletingLastPathComponent())

        note.content = "second"
        guard case .failed = manager.save(note: note) else { return XCTFail("the save should fail") }
        XCTAssertEqual(manager.notes.first?.content, "first", "memory keeps what is on disk")
        XCTAssertEqual(manager.saveFailure?.noteID, note.id)

        // Tried again every few seconds: the person is told once, not each time
        manager.saveFailure = nil
        guard case .failed = manager.save(note: note) else { return XCTFail("the save should fail") }
        XCTAssertNil(manager.saveFailure)

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: XCTUnwrap(note.filePath).deletingLastPathComponent().path)
        XCTAssertEqual(manager.save(note: note), .saved)
        XCTAssertEqual(manager.notes.first?.content, "second")
    }

    @MainActor
    func testANewNoteThatCannotBeWrittenIsNotStored() throws {
        let root = makeRoot()
        let manager = makeManager(root: root)
        _ = manager.createNote(title: "Makes the Inbox", content: "x")
        try lock(root.appendingPathComponent("Inbox"))
        let made = manager.createNote(title: "Lost?", content: "typed text")
        XCTAssertFalse(manager.isStored(made))
        XCTAssertEqual(manager.saveFailure?.noteTitle, "Lost?")
    }

    @MainActor
    func testUnsavedTextIsKeptInAFileOutsideTheNotesFolder() throws {
        let manager = makeManager(root: makeRoot())
        let folder = makeRoot()
        let file = try XCTUnwrap(manager.keepUnsaved(title: "Plan: a/b", content: "typed text", in: folder))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "# Plan: a/b\n\ntyped text")
        XCTAssertEqual(file.deletingLastPathComponent().path, folder.path)
        XCTAssertEqual(manager.saveFailure?.keptAt, file)
    }

    // MARK: - Files from Windows: two-character line breaks and a byte-order mark

    private let windowsFile = "---\r\nid: 02EFF95A-1111-4B5B-9C8E-1234567890AB\r\ntitle: \"From Windows\"\r\ntype: inbox\r\ncreated_at: 2026-11-01T10:00:00.000Z\r\nupdated_at: 2026-11-01T10:00:00.000Z\r\nrating: 4\r\n---\r\n\r\n- [ ] a\r\n- [ ] b\r\ntext"

    func testAWindowsFileIsReadWholeAndWrittenBackAsItWas() throws {
        for file in [windowsFile, "\u{FEFF}" + windowsFile] {
            let note = Note.parse(from: file)
            XCTAssertEqual(note.id.uuidString, "02EFF95A-1111-4B5B-9C8E-1234567890AB")
            XCTAssertEqual(note.title, "From Windows")
            XCTAssertEqual(note.content, "- [ ] a\n- [ ] b\ntext", "plain line breaks in memory")
            XCTAssertEqual(note.extraFrontmatter, "rating: 4")
            XCTAssertEqual(note.serializeToMarkdown(), file, "saved in the form it was read in")
        }
    }

    func testTickingInAWindowsFileKeepsEveryLineWhereItWas() {
        var note = Note.parse(from: windowsFile)
        note.content = Note.togglingChecklistLine(0, in: note.content)
        XCTAssertTrue(note.content.hasPrefix("- [x] a"), note.content)
        XCTAssertEqual(note.content.components(separatedBy: "\n").count, 3, "no blank lines between the lines")
        let saved = note.serializeToMarkdown()
        XCTAssertFalse(saved.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "every line break is still CR LF")
        XCTAssertEqual(saved.components(separatedBy: "---\r\n").count, 3, "one frontmatter block")
    }

    func testCRLFPastedIntoAPlainFileIsReadAsPlainBreaks() {
        let note = Note.parse(from: Note(title: "Plain", content: "one\r\ntwo\nthree").serializeToMarkdown())
        XCTAssertEqual(note.content, "one\ntwo\nthree")
        XCTAssertFalse(note.fileForm.crlf)
        XCTAssertFalse(note.serializeToMarkdown().contains("\r"))
    }
}
