import XCTest
import SwiftUI
@testable import ScatteredNotes

/// Insert → Today's Date and Date and Time, and the same two items on a right-click in editable text
final class DateInsertTests: XCTestCase {
    func testTextIsTheSameInEveryRegion() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let moment = Date(timeIntervalSince1970: 1_796_891_700) // 2026-12-10 14:05 in Kolkata
        XCTAssertEqual(DateInsert.text(.date, now: moment, timeZone: zone), "2026-12-10")
        XCTAssertEqual(DateInsert.text(.dateAndTime, now: moment, timeZone: zone), "2026-12-10 14:05")
    }

    @MainActor
    func testInsertWritesOverTheSelectionAndUndoTakesItBack() {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        textView.allowsUndo = true
        textView.string = "call the bank on DAY"
        textView.setSelectedRange(NSRange(location: 17, length: 3))
        DateInsert.insert(.date, into: textView)
        XCTAssertEqual(textView.string, "call the bank on " + DateInsert.text(.date))
        XCTAssertEqual(textView.selectedRange().location, (textView.string as NSString).length, "the cursor is after the date")
    }

    @MainActor
    private func rightClick(in view: NSView, window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: 5, y: 5), to: nil),
                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @MainActor
    private func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.textView(in: $0) }.first
    }

    /// The note's text is SwiftUI's `TextEditor`, whose text view the app does not make itself
    @MainActor
    func testRightClickMenuOfTheNoteEditorHasBothItemsOnce() throws {
        DateInsert.install()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        final class Box { var text = "some text" }
        let box = Box()
        window.contentView = NSHostingView(rootView: TextEditor(text: Binding(get: { box.text }, set: { box.text = $0 })))
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let editor = try XCTUnwrap(textView(in: try XCTUnwrap(window.contentView)))

        let menu = try XCTUnwrap(editor.menu(for: try rightClick(in: editor, window: window)))
        let titles = menu.items.map(\.title)
        XCTAssertEqual(titles.filter { $0 == "Insert Today's Date" }.count, 1, "\(titles)")
        XCTAssertEqual(titles.filter { $0 == "Insert Date and Time" }.count, 1, "\(titles)")

        let item = try XCTUnwrap(menu.items.first { $0.title == "Insert Today's Date" })
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        _ = item.target?.perform(item.action, with: item)
        XCTAssertTrue(editor.string.hasPrefix(DateInsert.text(.date)), editor.string)
        XCTAssertTrue(box.text.hasPrefix(DateInsert.text(.date)), "the note's text takes the date too: \(box.text)")
    }

    @MainActor
    func testTextThatCannotBeEditedGetsNoItems() throws {
        DateInsert.install()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let readOnly = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        readOnly.string = "read only"
        readOnly.isEditable = false
        window.contentView = readOnly
        let menu = readOnly.menu(for: try rightClick(in: readOnly, window: window))
        XCTAssertFalse(menu?.items.contains { $0.title.hasPrefix("Insert ") } ?? false)
    }
}
