import XCTest
@testable import ScatteredNotes

/// Text shared from another app waits in a queue and becomes a note when the app is opened.
@MainActor
final class SharedCaptureTests: XCTestCase {
    private var folder: URL!
    private var notesFolder: URL!

    override func setUp() {
        super.setUp()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        folder = base.appendingPathComponent("group", isDirectory: true)
        notesFolder = base.appendingPathComponent("notes", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder.deletingLastPathComponent())
        super.tearDown()
    }

    func testTheAppAndTheExtensionShareAFolder() {
        XCTAssertNotNil(SharedCaptures.shared, "the App Group is in the app's entitlements")
    }

    func testTheTextOfASharedPageOrSnippet() {
        let link = URL(string: "https://example.com/a")!
        XCTAssertEqual(SharedCaptures.noteText(text: nil, url: link, title: "A page"), "A page\nhttps://example.com/a")
        XCTAssertEqual(SharedCaptures.noteText(text: "read this", url: link, title: nil), "read this\nhttps://example.com/a")
        XCTAssertEqual(SharedCaptures.noteText(text: "https://example.com/a", url: link, title: nil), "https://example.com/a",
                       "the link only once")
        XCTAssertEqual(SharedCaptures.noteText(text: "  call the bank tomorrow \n", url: nil, title: nil), "call the bank tomorrow")
    }

    func testTheQueueKeepsItemsInOrderUntilTheyAreRemoved() throws {
        let queue = SharedCaptures(container: folder)
        let later = SharedCapture(content: "second", createdAt: Date(timeIntervalSince1970: 2_000))
        let earlier = SharedCapture(content: "first", project: "Garden", createdAt: Date(timeIntervalSince1970: 1_000))
        try queue.add(later)
        try queue.add(earlier)
        XCTAssertEqual(queue.waiting(), [earlier, later])
        queue.remove(earlier)
        XCTAssertEqual(queue.waiting(), [later])

        queue.setProjectNames(["Garden", "Taxes"])
        XCTAssertEqual(SharedCaptures(container: folder).projectNames(), ["Garden", "Taxes"])
    }

    func testTheAppFilesEachSharedItemAsANoteOnTheDayItWasShared() throws {
        let suite = "shared-capture-tests-" + UUID().uuidString
        let storage = NoteStorageManager(
            settings: AppSettings(notesDirectoryURL: notesFolder, defaults: UserDefaults(suiteName: suite)!), enableFileWatcher: false)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let queue = SharedCaptures(container: folder)
        let shared = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9)))
        let inbox = SharedCapture(content: "call the bank tomorrow", createdAt: shared)
        let project = SharedCapture(content: "Seed list\nhttps://example.com/seeds", project: "Garden", createdAt: shared)
        try queue.add(inbox)
        try queue.add(project)

        SharedCaptureImport.run(storage: storage, captures: queue)

        XCTAssertTrue(queue.waiting().isEmpty)
        let call = try XCTUnwrap(storage.notes.first { $0.id == inbox.id })
        XCTAssertEqual(call.content, "call the bank tomorrow 📅 2026-12-02", "tomorrow from the day it was shared")
        XCTAssertEqual(call.categoryType, .inbox)
        let seeds = try XCTUnwrap(storage.notes.first { $0.id == project.id })
        XCTAssertEqual(seeds.targetName, "Garden")
        XCTAssertEqual(seeds.createdAt, shared)

        // Opening the app again files nothing twice
        try queue.add(inbox)
        SharedCaptureImport.run(storage: storage, captures: queue)
        XCTAssertEqual(storage.notes.filter { $0.id == inbox.id }.count, 1)
        XCTAssertTrue(queue.waiting().isEmpty)
    }
}
