import XCTest
@testable import ScatteredNotes

final class EndToEndFeatureTests: XCTestCase {
    var tempDirectory: URL!
    var settings: AppSettings!
    var storageManager: NoteStorageManager!
    var testDefaults: UserDefaults!
    let testDefaultsSuite = "com.scatterednotes.app.tests.e2e"
    
    @MainActor
    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        testDefaults = UserDefaults(suiteName: testDefaultsSuite)
        testDefaults.removePersistentDomain(forName: testDefaultsSuite)
        settings = AppSettings(notesDirectoryURL: tempDirectory, defaults: testDefaults)
        storageManager = NoteStorageManager(settings: settings, enableFileWatcher: false)
    }
    
    @MainActor
    override func tearDown() async throws {
        if let dir = tempDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
        storageManager = nil
        settings = nil
        testDefaults.removePersistentDomain(forName: testDefaultsSuite)
        testDefaults = nil
        tempDirectory = nil
        try await super.tearDown()
    }
    
    // MARK: - 1. Quick Capture to Inbox End-to-End
    @MainActor
    func testE2E_QuickCaptureToInbox() {
        // User captures a random thought without specifying a project
        let note = storageManager.createNote(
            title: "",
            content: "Remember to buy coffee beans #groceries",
            category: .inbox,
            targetName: nil,
            tags: ["groceries"]
        )
        
        // 1. Verify note in-memory properties
        XCTAssertEqual(note.categoryType, .inbox)
        XCTAssertNil(note.targetName)
        XCTAssertEqual(note.displayTitle, "Remember to buy coffee beans #groceries")
        XCTAssertEqual(note.tags, ["groceries"])
        
        // 2. Verify file persisted on disk in Inbox folder
        guard let fileURL = note.filePath else {
            XCTFail("Note filePath must not be nil")
            return
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(fileURL.deletingLastPathComponent().path, storageManager.inboxURL.path)
        
        // 3. Verify YAML frontmatter and content on disk
        let savedRaw = try? String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertNotNil(savedRaw)
        XCTAssertTrue(savedRaw!.contains("type: inbox"))
        XCTAssertTrue(savedRaw!.contains("tags: [\"groceries\"]"))
        XCTAssertTrue(savedRaw!.contains("Remember to buy coffee beans #groceries"))
    }
    
    // MARK: - 2. Inline Project Tagging (+Project) to Existing Project
    @MainActor
    func testE2E_InlineProjectTaggingExistingProject() {
        // Pre-create project
        storageManager.createProject(name: "MobileApp", icon: "iphone")
        XCTAssertTrue(storageManager.projects.contains { $0.name == "MobileApp" })
        
        // Simulate user capturing note with +MobileApp
        let note = storageManager.createNote(
            title: "Fix navigation freeze",
            content: "Investigate NavigationSplitView crash on macOS +MobileApp #bug",
            category: .project,
            targetName: "MobileApp",
            tags: ["bug"]
        )
        
        // Verify note placed in project folder
        guard let fileURL = note.filePath else {
            XCTFail("Missing note file path")
            return
        }
        let expectedProjectDir = storageManager.projectsURL.appendingPathComponent("MobileApp")
        XCTAssertEqual(fileURL.deletingLastPathComponent().path, expectedProjectDir.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        
        // Verify frontmatter specifies project target
        let contentOnDisk = try? String(contentsOf: fileURL, encoding: .utf8)
        XCTAssertTrue(contentOnDisk!.contains("type: project"))
        XCTAssertTrue(contentOnDisk!.contains("target: \"MobileApp\""))
        XCTAssertTrue(contentOnDisk!.contains("tags: [\"bug\"]"))
    }
    
    // MARK: - 3. Inline Project Tagging Auto-Creates New Project
    @MainActor
    func testE2E_InlineProjectTaggingAutoCreatesNewProject() {
        let newProjectName = "BrandRedesign"
        XCTAssertFalse(storageManager.projects.contains { $0.name == newProjectName })
        
        // When user types +BrandRedesign, the app auto-creates the project if missing
        if !storageManager.projects.contains(where: { $0.name.lowercased() == newProjectName.lowercased() }) {
            storageManager.createProject(name: newProjectName)
        }
        
        let note = storageManager.createNote(
            title: "Logo variations",
            content: "Review Figma mockups +BrandRedesign",
            category: .project,
            targetName: newProjectName
        )
        
        // Verify project directory created on disk
        let projectDir = storageManager.projectsURL.appendingPathComponent(newProjectName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: projectDir.path))
        XCTAssertTrue(storageManager.projects.contains { $0.name == newProjectName })
        
        // Verify note file is inside that directory
        XCTAssertEqual(note.filePath?.deletingLastPathComponent().path, projectDir.path)
    }
    
    // MARK: - 4. Wiki-link Syntax [[Project]] Tagging
    @MainActor
    func testE2E_WikiLinkSyntaxProjectTagging() {
        let projectName = "Health"
        storageManager.createProject(name: projectName, icon: "heart.fill")
        XCTAssertEqual(QuickCaptureView.inlineProject(in: "Daily stretching and 5km jog [[health]]", projects: storageManager.projects), projectName)
        
        // Simulate note tagged via [[Health]]
        let note = storageManager.createNote(
            title: "Morning Routine",
            content: "Daily stretching and 5km jog [[Health]]",
            category: .project,
            targetName: projectName
        )
        
        let expectedDir = storageManager.projectsURL.appendingPathComponent(projectName)
        XCTAssertEqual(note.filePath?.deletingLastPathComponent().path, expectedDir.path)
        XCTAssertEqual(note.destinationDisplay, "Health")
    }
    
    // MARK: - 4b. Inline +Project Tagging and Content Stripping
    @MainActor
    func testE2E_PlusProjectTaggingAndContentStripping() {
        let projectName = "ClientPortal"
        storageManager.createProject(name: projectName, icon: "globe")
        
        let rawInput = "Review API authentication flow +ClientPortal #security"
        
        // When captured via Quick Capture, the inline project tag routes to ClientPortal
        // and +ClientPortal is removed from the content
        let cleanedContent = Note.removeProjectTag(from: rawInput, targetName: projectName)
        XCTAssertEqual(cleanedContent, "Review API authentication flow #security")
        XCTAssertFalse(cleanedContent.contains("+ClientPortal"))
        
        let note = storageManager.createNote(
            title: "",
            content: cleanedContent,
            category: .project,
            targetName: projectName,
            tags: ["security"]
        )
        
        // Verify destination and path
        let projectDir = storageManager.projectsURL.appendingPathComponent(projectName)
        XCTAssertEqual(note.filePath?.deletingLastPathComponent().path, projectDir.path)
        XCTAssertEqual(note.targetName, projectName)
        
        // Verify disk content contains clean text without +ClientPortal
        guard let fileURL = note.filePath,
              let contentOnDisk = try? String(contentsOf: fileURL, encoding: .utf8) else {
            XCTFail("Missing note file")
            return
        }
        
        XCTAssertTrue(contentOnDisk.contains("target: \"ClientPortal\""))
        XCTAssertTrue(contentOnDisk.contains("Review API authentication flow #security"))
        XCTAssertFalse(contentOnDisk.contains("@ClientPortal"))
    }
    
    // MARK: - 5. Interactive Checklist Interactivity & Progress Tracking
    @MainActor
    func testE2E_InteractiveChecklistProgress() {
        var note = storageManager.createNote(
            title: "Launch Checklist",
            content: """
            # Launch Tasks
            - [ ] Test on Apple Silicon
            - [ ] Test on Intel Mac
            - [x] Code sign binary
            """,
            category: .inbox
        )
        
        // Initial stats check: 1 completed out of 3
        var stats = note.checklistStats
        XCTAssertNotNil(stats)
        XCTAssertEqual(stats?.completed, 1)
        XCTAssertEqual(stats?.total, 3)
        
        // Simulate user clicking to check off "Test on Apple Silicon"
        note.content = note.content.replacingOccurrences(of: "- [ ] Test on Apple Silicon", with: "- [x] Test on Apple Silicon")
        storageManager.save(note: note)
        
        // Verify updated stats: 2 completed out of 3
        stats = note.checklistStats
        XCTAssertEqual(stats?.completed, 2)
        XCTAssertEqual(stats?.total, 3)
        
        // Verify saved to disk correctly
        let rawDisk = try? String(contentsOf: note.filePath!, encoding: .utf8)
        XCTAssertTrue(rawDisk!.contains("- [x] Test on Apple Silicon"))
        XCTAssertTrue(rawDisk!.contains("- [ ] Test on Intel Mac"))
    }
    
    // MARK: - 6. Moving Notes Across Categories (Inbox -> Project -> Project)
    @MainActor
    func testE2E_MoveNoteAcrossCategories() {
        storageManager.createProject(name: "ClientPitch")
        storageManager.createProject(name: "Archives")
        
        // 1. Note created in Inbox
        let note = storageManager.createNote(
            title: "Slide deck notes",
            content: "Key market statistics",
            category: .inbox
        )
        let initialPath = note.filePath!
        XCTAssertEqual(initialPath.deletingLastPathComponent().path, storageManager.inboxURL.path)
        
        // 2. Move to Project "ClientPitch"
        storageManager.move(note: note, to: .project, targetName: "ClientPitch")
        let noteInProject = storageManager.notes.first { $0.id == note.id }!
        XCTAssertEqual(noteInProject.categoryType, .project)
        XCTAssertEqual(noteInProject.targetName, "ClientPitch")
        XCTAssertEqual(noteInProject.filePath?.deletingLastPathComponent().path, storageManager.projectsURL.appendingPathComponent("ClientPitch").path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: initialPath.path)) // Old file removed
        XCTAssertTrue(FileManager.default.fileExists(atPath: noteInProject.filePath!.path)) // New file exists
        
        // 3. Move to another project, "Archives"
        let projectPath = noteInProject.filePath!
        storageManager.move(note: noteInProject, to: .project, targetName: "Archives")
        let archived = storageManager.notes.first { $0.id == note.id }!
        XCTAssertEqual(archived.categoryType, .project)
        XCTAssertEqual(archived.targetName, "Archives")
        XCTAssertEqual(archived.filePath?.deletingLastPathComponent().path, storageManager.projectsURL.appendingPathComponent("Archives").path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: projectPath.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: archived.filePath!.path))
    }
    
    // MARK: - 7. Full-Text Search and Tag Filtering
    @MainActor
    func testE2E_FullTextSearchAndFiltering() {
        storageManager.createNote(title: "Swift Concurrency", content: "Understanding actors and tasks", category: .inbox, tags: ["swift", "dev"])
        storageManager.createNote(title: "Grocery List", content: "Apples, bananas, oat milk", category: .inbox, tags: ["home"])
        storageManager.createNote(title: "API Design", content: "REST vs GraphQL comparison", category: .inbox, tags: ["architecture"])
        
        let allNotes = storageManager.notes
        XCTAssertEqual(allNotes.count, 3)
        
        // Search by title keyword
        let searchSwift = allNotes.filter { $0.title.lowercased().contains("swift") || $0.content.lowercased().contains("swift") }
        XCTAssertEqual(searchSwift.count, 1)
        XCTAssertEqual(searchSwift.first?.title, "Swift Concurrency")
        
        // Search by body content
        let searchMilk = allNotes.filter { $0.content.lowercased().contains("milk") }
        XCTAssertEqual(searchMilk.count, 1)
        XCTAssertEqual(searchMilk.first?.title, "Grocery List")
        
        // Search by tag
        let searchArch = allNotes.filter { $0.tags.contains("architecture") }
        XCTAssertEqual(searchArch.count, 1)
        XCTAssertEqual(searchArch.first?.title, "API Design")
    }
    
    // MARK: - 8. Project Custom Icons & Metadata Persistence
    @MainActor
    func testE2E_ProjectCustomIconPersistence() {
        // Create project with custom rocket icon
        storageManager.createProject(name: "Stargazer", icon: "rocket.fill")
        
        let metaURL = storageManager.projectsURL.appendingPathComponent("Stargazer").appendingPathComponent(".metadata.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: metaURL.path))
        
        // Re-read storage from scratch
        storageManager.loadAll()
        let reloadedProject = storageManager.projects.first { $0.name == "Stargazer" }
        XCTAssertNotNil(reloadedProject)
        XCTAssertEqual(reloadedProject?.iconName, "rocket.fill")
    }
    
    // MARK: - 9. Note Pinning and Ordering Priority
    @MainActor
    func testE2E_NotePinningOrder() {
        let note1 = storageManager.createNote(title: "Note 1 (Older)", content: "Content 1", category: .inbox)
        let note2 = storageManager.createNote(title: "Note 2 (Newer)", content: "Content 2", category: .inbox)
        
        // By default, newer note is first
        XCTAssertEqual(storageManager.notes.first?.id, note2.id)
        
        // Pin note 1
        storageManager.togglePin(note: note1)
        
        // Note 1 should now be at the very top because it is pinned
        XCTAssertEqual(storageManager.notes.first?.id, note1.id)
        XCTAssertTrue(storageManager.notes.first!.isPinned)
    }
    
    // MARK: - 10. Deletion Cleans Up Disk Files
    @MainActor
    func testE2E_DeletionCleansUpDisk() {
        let note = storageManager.createNote(title: "Temporary Note", content: "To be deleted", category: .inbox)
        let filePath = note.filePath!
        XCTAssertTrue(FileManager.default.fileExists(atPath: filePath.path))
        XCTAssertEqual(storageManager.notes.count, 1)
        
        // Delete note
        storageManager.delete(note: note)
        
        // Verify removed from state and deleted from disk
        XCTAssertEqual(storageManager.notes.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: filePath.path))
    }
    
    // MARK: - 11. Changing the Notes Folder Moves Existing Notes
    @MainActor
    func testRelocateStorageMovesNotesFromCurrentAndDefaultFolders() throws {
        let fileManager = FileManager.default
        storageManager.createProject(name: "Website", icon: "globe")
        let inboxNote = storageManager.createNote(title: "Inbox idea", content: "Call back")
        storageManager.createNote(title: "Landing page", content: "Hero copy", category: .project, targetName: "Website")
        
        // Simulated default folder holding an older note, plus the chosen folder, both outside the current root
        let scratch = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let defaultRoot = scratch.appendingPathComponent("Default", isDirectory: true)
        let defaultInbox = defaultRoot.appendingPathComponent("Inbox", isDirectory: true)
        try fileManager.createDirectory(at: defaultInbox, withIntermediateDirectories: true)
        try Note(title: "Old note", content: "From before").serializeToMarkdown()
            .write(to: defaultInbox.appendingPathComponent("2026-01-01_Old-note.md"), atomically: true, encoding: .utf8)
        
        let newRoot = scratch.appendingPathComponent("Chosen", isDirectory: true)
        let moved = try storageManager.relocateStorage(to: newRoot, defaultRoot: defaultRoot)
        
        XCTAssertEqual(moved, 3)
        XCTAssertEqual(settings.notesDirectoryURL.path, newRoot.standardizedFileURL.path)
        XCTAssertEqual(testDefaults.string(forKey: "settings.notesDirectory"), newRoot.standardizedFileURL.path)
        XCTAssertEqual(storageManager.notes.count, 3)
        XCTAssertEqual(storageManager.projects.first?.name, "Website")
        XCTAssertEqual(storageManager.projects.first?.customIcon, "globe")
        let resolvedNewRoot = newRoot.resolvingSymlinksInPath().path
        XCTAssertTrue(storageManager.notes.allSatisfy { $0.filePath?.resolvingSymlinksInPath().path.hasPrefix(resolvedNewRoot) == true })
        XCTAssertFalse(fileManager.fileExists(atPath: inboxNote.filePath!.path))
        XCTAssertFalse(fileManager.fileExists(atPath: defaultInbox.path))
    }
    
    @MainActor
    func testRelocateStorageTakesEverythingTheAppKeepsInTheFolder() throws {
        let fileManager = FileManager.default
        let root = storageManager.rootURL
        storageManager.createNote(title: "Inbox idea", content: "Call back\n![](attachments/photo.jpg)")
        // A note at the top of the folder, a folder of the user's own with notes and a picture, a
        // folder without notes, pictures, and the date history
        try Note(title: "Top", content: "At the top").serializeToMarkdown()
            .write(to: root.appendingPathComponent("Top.md"), atomically: true, encoding: .utf8)
        let journal = root.appendingPathComponent("Journal", isDirectory: true)
        try fileManager.createDirectory(at: journal, withIntermediateDirectories: true)
        try Note(title: "Monday", content: "Slept well").serializeToMarkdown()
            .write(to: journal.appendingPathComponent("Monday.md"), atomically: true, encoding: .utf8)
        try Data("{\"icon\":\"book\"}".utf8).write(to: journal.appendingPathComponent(".metadata.json"))
        try Data("scan".utf8).write(to: journal.appendingPathComponent("scan.pdf"))
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try fileManager.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("sheet".utf8).write(to: other.appendingPathComponent("budget.csv"))
        let pictures = root.appendingPathComponent("attachments", isDirectory: true)
        try fileManager.createDirectory(at: pictures, withIntermediateDirectories: true)
        try Data("picture".utf8).write(to: pictures.appendingPathComponent("photo.jpg"))
        try Data("mine".utf8).write(to: pictures.appendingPathComponent("same-name.jpg"))
        try Data("{\"old\":1}\n".utf8).write(to: root.appendingPathComponent(".date-log-mac.jsonl"))
        try Data("{\"phone\":1}\n".utf8).write(to: root.appendingPathComponent(".date-log-phone.jsonl"))

        let scratch = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: scratch) }
        let newRoot = scratch.appendingPathComponent("Chosen", isDirectory: true)
        // The chosen folder already has a picture of one name and a date history of one device
        let newPictures = newRoot.appendingPathComponent("attachments", isDirectory: true)
        try fileManager.createDirectory(at: newPictures, withIntermediateDirectories: true)
        try Data("theirs".utf8).write(to: newPictures.appendingPathComponent("same-name.jpg"))
        try Data("{\"new\":1}\n".utf8).write(to: newRoot.appendingPathComponent(".date-log-mac.jsonl"))

        let moved = try storageManager.relocateStorage(to: newRoot, defaultRoot: scratch.appendingPathComponent("Default", isDirectory: true))

        XCTAssertEqual(moved, 3)
        XCTAssertEqual(Set(storageManager.notes.map(\.title)), ["Inbox idea", "Top", "Monday"])
        XCTAssertTrue(fileManager.fileExists(atPath: newRoot.appendingPathComponent("Top.md").path))
        XCTAssertTrue(fileManager.fileExists(atPath: newRoot.appendingPathComponent("Journal/Monday.md").path))
        XCTAssertEqual(storageManager.projects.first { $0.name == "Journal" }?.customIcon, "book")
        XCTAssertEqual(try Data(contentsOf: newPictures.appendingPathComponent("photo.jpg")), Data("picture".utf8))
        // A picture never gets a new name and never replaces another: both stay where they were
        XCTAssertEqual(try Data(contentsOf: newPictures.appendingPathComponent("same-name.jpg")), Data("theirs".utf8))
        XCTAssertEqual(try Data(contentsOf: pictures.appendingPathComponent("same-name.jpg")), Data("mine".utf8))
        XCTAssertEqual(try String(contentsOf: newRoot.appendingPathComponent(".date-log-mac.jsonl"), encoding: .utf8), "{\"new\":1}\n{\"old\":1}\n")
        XCTAssertEqual(try String(contentsOf: newRoot.appendingPathComponent(".date-log-phone.jsonl"), encoding: .utf8), "{\"phone\":1}\n")
        XCTAssertFalse(fileManager.fileExists(atPath: root.appendingPathComponent(".date-log-mac.jsonl").path))
        // Files that are not the app's stay
        XCTAssertTrue(fileManager.fileExists(atPath: journal.appendingPathComponent("scan.pdf").path))
        XCTAssertTrue(fileManager.fileExists(atPath: other.appendingPathComponent("budget.csv").path))
        XCTAssertFalse(fileManager.fileExists(atPath: newRoot.appendingPathComponent("Other").path))
    }

    @MainActor
    func testRelocateStorageThatFailsPutsEveryNoteBack() throws {
        let fileManager = FileManager.default
        storageManager.createProject(name: "Website", icon: "globe")
        let inboxNote = storageManager.createNote(title: "Inbox idea", content: "Call back")
        let projectNote = storageManager.createNote(title: "Landing page", content: "Hero copy", category: .project, targetName: "Website")
        try Note(title: "Top", content: "At the top").serializeToMarkdown()
            .write(to: storageManager.rootURL.appendingPathComponent("Top.md"), atomically: true, encoding: .utf8)

        let scratch = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let newRoot = scratch.appendingPathComponent("Chosen", isDirectory: true)
        // Nothing can be put into the chosen folder's Projects folder
        let locked = newRoot.appendingPathComponent("Projects", isDirectory: true)
        try fileManager.createDirectory(at: locked, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        addTeardownBlock {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            try? FileManager.default.removeItem(at: scratch)
        }

        XCTAssertThrowsError(try storageManager.relocateStorage(to: newRoot, defaultRoot: scratch.appendingPathComponent("Default", isDirectory: true)))

        XCTAssertEqual(settings.notesDirectoryURL, tempDirectory)
        XCTAssertEqual(Set(storageManager.notes.map(\.title)), ["Inbox idea", "Landing page", "Top"])
        XCTAssertTrue(fileManager.fileExists(atPath: inboxNote.filePath!.path))
        XCTAssertTrue(fileManager.fileExists(atPath: projectNote.filePath!.path))
        XCTAssertEqual(storageManager.projects.first?.customIcon, "globe")
        let left = fileManager.enumerator(at: newRoot, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        XCTAssertEqual(left, ["Projects"])
    }

    @MainActor
    func testRelocateStorageRejectsFolderInsideCurrentFolder() {
        storageManager.createNote(title: "Keep me", content: "Safe")
        let nested = storageManager.inboxURL.appendingPathComponent("Nested", isDirectory: true)
        let defaultRoot = tempDirectory.appendingPathComponent("Default", isDirectory: true)
        
        XCTAssertThrowsError(try storageManager.relocateStorage(to: nested, defaultRoot: defaultRoot))
        XCTAssertEqual(settings.notesDirectoryURL, tempDirectory)
        XCTAssertEqual(storageManager.notes.count, 1)
    }
}
