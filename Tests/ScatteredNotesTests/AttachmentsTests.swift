import XCTest
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import ScatteredNotes

final class AttachmentsTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// A photo-sized picture, as a camera would give it
    private func photo(width: Int, height: Int, type: UTType = .jpeg, alpha: Bool = false) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    func testFindsPictureLinksButNotWebImagesOrOtherLinks() {
        let text = """
        Prescription
        ![](attachments/2026-12-03-101500-ab12.jpg)
        see [the doctor's site](https://example.com) and ![logo](https://example.com/logo.png)
        ![scan](<attachments/receipt one.pdf>) ![](notes.md)
        """
        XCTAssertEqual(Attachments.links(in: text).map(\.path), ["attachments/2026-12-03-101500-ab12.jpg", "attachments/receipt one.pdf"])
        XCTAssertEqual(Attachments.link(onlyIn: "  ![](attachments/a.png) ")?.path, "attachments/a.png")
        XCTAssertNil(Attachments.link(onlyIn: "before ![](attachments/a.png)"))
    }

    func testSavesASmallerJPEGAndLinksItFromTheTopOfTheNotesFolder() throws {
        let root = try makeRoot()
        let markdown = try Attachments.save(imageData: photo(width: 4000, height: 3000), root: root)
        let link = try XCTUnwrap(Attachments.links(in: markdown).first)
        XCTAssertTrue(link.path.hasPrefix("attachments/") && link.path.hasSuffix(".jpg"), link.path)

        // Read from the top of the notes folder whatever folder the note is in
        let file = try XCTUnwrap(Attachments.fileURL(for: link.path, root: root, noteFolder: root.appendingPathComponent("Projects/Health")))
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, Attachments.maxPixelSize)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 1800)
    }

    func testPNGWithTransparencyStaysPNGAndPDFIsKeptAsIs() throws {
        let root = try makeRoot()
        let png = try Attachments.save(imageData: photo(width: 300, height: 200, type: .png, alpha: true), root: root)
        XCTAssertTrue(png.hasSuffix(".png)"), png)

        let pdfData = Data("%PDF-1.4\n%fake\n".utf8)
        let pdf = try Attachments.save(imageData: pdfData, typeHint: .pdf, root: root)
        let file = try XCTUnwrap(Attachments.fileURL(for: Attachments.links(in: pdf)[0].path, root: root))
        XCTAssertEqual(try Data(contentsOf: file), pdfData)
    }

    func testALinkCanNotReachOutsideTheNotesFolder() throws {
        let root = try makeRoot()
        let outside = root.deletingLastPathComponent().appendingPathComponent("secret-\(UUID().uuidString).png")
        try photo(width: 10, height: 10, type: .png).write(to: outside)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        XCTAssertNil(Attachments.fileURL(for: "../\(outside.lastPathComponent)", root: root))
        XCTAssertNil(Attachments.fileURL(for: outside.path, root: root))
    }

    func testNotADataPictureIsRefused() throws {
        let root = try makeRoot()
        XCTAssertThrowsError(try Attachments.save(imageData: Data("hello".utf8), root: root))
    }

    /// The attachments folder holds no notes, so it is never shown as a project, even with a stray .md in it
    @MainActor
    func testAttachmentsFolderIsNotAProject() throws {
        let root = try makeRoot()
        let folder = root.appendingPathComponent(Attachments.folderName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "stray".write(to: folder.appendingPathComponent("readme.md"), atomically: true, encoding: .utf8)
        let suite = "com.scatterednotes.app.tests.attachments.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let manager = NoteStorageManager(settings: AppSettings(notesDirectoryURL: root, defaults: UserDefaults(suiteName: suite)!),
                                         enableFileWatcher: false)
        XCTAssertFalse(manager.projects.contains { $0.name == Attachments.folderName })
    }
}

/// Draws the note editor with a picture in its text, as opening such a note does
final class AttachmentLayoutTests: XCTestCase {
    @MainActor
    func testPreviewWithAPictureLaysOut() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let png = NSBitmapImageRep(data: NSImage(size: NSSize(width: 64, height: 48), flipped: false) { rect in
            NSColor.systemTeal.setFill(); rect.fill(); return true
        }.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        let markdown = try Attachments.save(imageData: png, root: root)
        let link = Attachments.links(in: markdown)

        XCTAssertEqual(link.count, 1)
        XCTAssertEqual(Note(title: "Rx", content: "Prescription\n" + markdown).previewExcerpt, "Prescription 🖼")

        let preview = NSHostingView(rootView: MarkdownRendererView(content: .constant("Prescription\n" + markdown), attachmentRoot: root).frame(width: 600, height: 400))
        preview.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        preview.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(1.5))
        preview.layoutSubtreeIfNeeded()
    }
}

final class PictureLinkInsertTests: XCTestCase {
    @MainActor
    func testLinksGoOnLinesOfTheirOwnAtTheCursorOrAtTheEnd() {
        let link = ["![](attachments/a.png)"]
        // Mid-line: the link gets a line of its own and the cursor goes after it
        let mid = NoteAttachments.inserting(link, into: "image test more", at: NSRange(location: 10, length: 0))
        XCTAssertEqual(mid.text, "image test\n![](attachments/a.png)\n more")
        XCTAssertEqual((mid.text as NSString).substring(to: mid.cursor), "image test\n![](attachments/a.png)\n")
        // At the start of an empty line
        XCTAssertEqual(NoteAttachments.inserting(link, into: "a\n\nb", at: NSRange(location: 2, length: 0)).text, "a\n![](attachments/a.png)\n\nb")
        // No cursor in the text: at the end
        let end = NoteAttachments.inserting(link, into: "image test", at: nil)
        XCTAssertEqual(end.text, "image test\n![](attachments/a.png)\n")
        XCTAssertEqual(end.cursor, (end.text as NSString).length)
    }
}

final class DroppedPathTests: XCTestCase {
    @MainActor
    func testADroppedPicturePathIsFoundButTypingIsNot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Screenshots \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("Screenshot 2026-12-02 at 6.42.58 PM.png")
        try Data([0x89]).write(to: picture)
        let other = folder.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: other)

        // Dropped: the whole path arrives at once
        let dropped = try XCTUnwrap(NoteAttachments.droppedPicturePaths(from: "image test\n", to: "image test\n" + picture.path))
        XCTAssertEqual(dropped.files, [picture])
        XCTAssertEqual(dropped.without, "image test\n")
        XCTAssertEqual(dropped.at, 11)
        // As a file:// address too
        XCTAssertEqual(NoteAttachments.droppedPicturePaths(from: "a", to: "a" + picture.absoluteString)?.files, [picture])
        // Typed: one character at a time
        let path = picture.path
        XCTAssertNil(NoteAttachments.droppedPicturePaths(from: "a " + path.dropLast(), to: "a " + path))
        // Not a picture, or not there
        XCTAssertNil(NoteAttachments.droppedPicturePaths(from: "a", to: "a" + other.path))
        XCTAssertNil(NoteAttachments.droppedPicturePaths(from: "a", to: "a/Users/nobody/missing.png"))
        // Ordinary text
        XCTAssertNil(NoteAttachments.droppedPicturePaths(from: "a", to: "a pasted sentence about a photo.png"))
    }
}
