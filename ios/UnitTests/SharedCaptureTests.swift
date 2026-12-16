import UIKit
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

    func testTheAppFilesEachSharedItemAsANoteOnTheDayItWasShared() async throws {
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

        await SharedCaptureImport.run(storage: storage, captures: queue)

        XCTAssertTrue(queue.waiting().isEmpty)
        let call = try XCTUnwrap(storage.notes.first { $0.id == inbox.id })
        XCTAssertEqual(call.content, "call the bank tomorrow 📅 2026-12-02", "tomorrow from the day it was shared")
        XCTAssertEqual(call.categoryType, .inbox)
        let seeds = try XCTUnwrap(storage.notes.first { $0.id == project.id })
        XCTAssertEqual(seeds.targetName, "Garden")
        XCTAssertEqual(seeds.createdAt, shared)

        // Opening the app again files nothing twice
        try queue.add(inbox)
        await SharedCaptureImport.run(storage: storage, captures: queue)
        XCTAssertEqual(storage.notes.filter { $0.id == inbox.id }.count, 1)
        XCTAssertTrue(queue.waiting().isEmpty)
    }

    private func photo(_ name: String, width: CGFloat) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: 100)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let base = folder.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent(name)
        try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: file)
        return file
    }

    private func queuedFiles() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("Shared captures").path)) ?? []
    }

    func testSharedPhotosAreFiledWithTheirNote() async throws {
        let suite = "shared-capture-tests-" + UUID().uuidString
        let storage = NoteStorageManager(
            settings: AppSettings(notesDirectoryURL: notesFolder, defaults: UserDefaults(suiteName: suite)!), enableFileWatcher: false)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let queue = SharedCaptures(container: folder)
        let noText = SharedCapture(content: "")
        let withText = SharedCapture(content: "The whiteboard", project: "Garden")
        try queue.add(noText, photos: [photo("a.jpg", width: 3000)])
        try queue.add(withText, photos: [photo("b.jpg", width: 200), photo("c.jpg", width: 200)])
        XCTAssertEqual(queuedFiles().count, 5)

        await SharedCaptureImport.run(storage: storage, captures: queue)

        XCTAssertTrue(queuedFiles().isEmpty, "the queue keeps no photos once they are filed")
        let alone = try XCTUnwrap(storage.notes.first { $0.id == noText.id })
        let links = Attachments.links(in: alone.content)
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(alone.displayTitle, "Photo", "the title is not the picture's link")
        let file = try XCTUnwrap(Attachments.fileURL(for: links[0].path, root: notesFolder))
        XCTAssertEqual(UIImage(contentsOfFile: file.path)?.size.width, CGFloat(Attachments.maxPixelSize), "made smaller")

        let board = try XCTUnwrap(storage.notes.first { $0.id == withText.id })
        XCTAssertTrue(board.content.hasPrefix("The whiteboard\n!["))
        XCTAssertEqual(Attachments.links(in: board.content).count, 2)
        XCTAssertEqual(board.targetName, "Garden")
    }

    func testAPhotoThatCannotBeReadDoesNotHoldUpTheRest() async throws {
        let suite = "shared-capture-tests-" + UUID().uuidString
        let storage = NoteStorageManager(
            settings: AppSettings(notesDirectoryURL: notesFolder, defaults: UserDefaults(suiteName: suite)!), enableFileWatcher: false)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let queue = SharedCaptures(container: folder)
        let good = try photo("good.jpg", width: 200)
        let bad = good.deletingLastPathComponent().appendingPathComponent("bad.jpg")
        try Data("no picture".utf8).write(to: bad)
        let capture = SharedCapture(content: "Two photos")
        try queue.add(capture, photos: [bad, good])

        await SharedCaptureImport.run(storage: storage, captures: queue)

        let note = try XCTUnwrap(storage.notes.first { $0.id == capture.id })
        XCTAssertTrue(note.content.contains("could not be read"))
        XCTAssertEqual(Attachments.links(in: note.content).count, 1)
        XCTAssertTrue(queue.waiting().isEmpty)
    }

    func testAnItemQueuedBeforePhotosCouldBeSharedIsStillRead() throws {
        let queue = folder.appendingPathComponent("Shared captures", isDirectory: true)
        try FileManager.default.createDirectory(at: queue, withIntermediateDirectories: true)
        let id = UUID()
        try Data(#"{"id":"\#(id.uuidString)","content":"old","createdAt":"2026-12-01T09:00:00Z"}"#.utf8)
            .write(to: queue.appendingPathComponent(id.uuidString + ".json"))
        XCTAssertEqual(SharedCaptures(container: folder).waiting().map(\.content), ["old"])
    }
}
