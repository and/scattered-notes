import AppKit

extension Notification.Name {
    static let focusNoteEditor = Notification.Name("ScatteredNotes.focusNoteEditor")
    static let focusNoteList = Notification.Name("ScatteredNotes.focusNoteList")
}

/// Moves keyboard focus into a note's text so the user can start typing.
@MainActor
enum EditorFocus {
    struct Request {
        let noteID: UUID
        /// Search words that led to the note; the cursor goes after the first one found in the text
        let terms: [String]
        /// A position to put the cursor at instead, e.g. where it was when the app was last used
        var offset: Int? = nil
    }

    /// The request the next editor for that note should act on
    static var pending: Request?

    static func request(noteID: UUID, terms: [String] = [], offset: Int? = nil) {
        pending = Request(noteID: noteID, terms: terms, offset: offset)
        NotificationCenter.default.post(name: .focusNoteEditor, object: nil)
    }

    /// The note whose text is open in the editor, so a cursor move can be saved against it
    static var openNoteID: UUID?

    /// Saves the cursor position whenever the person moves it in the open note, so the app can start there
    /// next time. Quick Capture's panel and search boxes are left out.
    static func installPlaceTracking() {
        NotificationCenter.default.addObserver(placeTracker, selector: #selector(PlaceTracker.selectionChanged(_:)),
                                               name: NSTextView.didChangeSelectionNotification, object: nil)
    }

    private static let placeTracker = PlaceTracker()

    /// Left arrow with the cursor before the first character of the note goes back to the note list, with
    /// the open note still selected, as the left arrow does from the list to the project list.
    static func installLeftArrowExit() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let plain = event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty
            guard event.keyCode == 123, plain, !UITesting.isActive,
                  let window = event.window, !(window is NSPanel),
                  let textView = window.firstResponder as? NSTextView,
                  textView.isEditable, !textView.isFieldEditor,
                  textView.selectedRange() == NSRange(location: 0, length: 0),
                  MainActor.assumeIsolated({ openNoteID != nil }) else { return event }
            NotificationCenter.default.post(name: .focusNoteList, object: nil)
            return nil
        }
    }

    /// UTF-16 offset for the cursor: just after the first search term found in `text`, else the end of the text.
    static func cursorOffset(in text: String, terms: [String]) -> Int {
        let nsText = text as NSString
        for term in terms where !term.isEmpty {
            let range = nsText.range(of: term, options: [.caseInsensitive, .diacriticInsensitive])
            if range.location != NSNotFound { return range.location + range.length }
        }
        return nsText.length
    }

    /// Focuses the editor's text view and places the cursor. The view may not exist yet when a
    /// note was just opened, so this retries for about a second.
    static func focusTextView(showing text: String, atOffset offset: Int, attemptsLeft: Int = 16) {
        if let window = NSApp.mainWindow ?? NSApp.keyWindow,
           window.attachedSheet == nil,
           let textView = editorTextView(in: window.contentView, showing: text) {
            CursorMark.hide()
            window.makeFirstResponder(textView)
            let range = NSRange(location: min(offset, (textView.string as NSString).length), length: 0)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            return
        }
        guard attemptsLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            focusTextView(showing: text, atOffset: offset, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// Puts the cursor where it was left in a note without taking the keyboard from where it is, so the
    /// arrow keys still move through the note list. The text view keeps the place until the person clicks
    /// into the text or presses Return.
    static func placeCursor(showing text: String, atOffset offset: Int, attemptsLeft: Int = 16) {
        if let window = NSApp.mainWindow ?? NSApp.keyWindow, !(window is NSPanel),
           let textView = editorTextView(in: window.contentView, showing: text) {
            let range = NSRange(location: min(offset, (textView.string as NSString).length), length: 0)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
            CursorMark.show(in: textView, at: range.location)
            return
        }
        guard attemptsLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            placeCursor(showing: text, atOffset: offset, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// Replaces `range` of the open note's text with `replacement` through the text view, as if typed, so ⌘Z undoes it
    /// and the editor's own text and saving follow. False when the text view is not on screen showing `text`.
    @discardableResult
    static func replaceText(in range: NSRange, with replacement: String, showing text: String) -> Bool {
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow,
              let textView = editorTextView(in: window.contentView, showing: text),
              NSMaxRange(range) <= (textView.string as NSString).length,
              textView.shouldChangeText(in: range, replacementString: replacement) else { return false }
        textView.textStorage?.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        return true
    }

    /// Where a position in `old` lands in `new` when `new` is `old` with date markers written into its
    /// lines: the same place in the words, so a cursor typing at the end of a line stays before the marker
    /// written there, and one right after a marker stays after it.
    static func mappedOffset(_ offset: Int, from old: String, to new: String) -> Int {
        let oldMarkers = AgendaExtractor.markerRanges(in: old)
        let newMarkers = AgendaExtractor.markerRanges(in: new)
        func isMarker(_ index: Int, _ markers: [NSRange]) -> Bool {
            markers.contains { index >= $0.location && index < $0.location + $0.length }
        }
        let wordsBefore = (0..<min(offset, (old as NSString).length)).filter { !isMarker($0, oldMarkers) }.count
        let afterMarker = oldMarkers.contains { $0.location + $0.length == offset }
        var words = 0
        var result: Int?
        let length = (new as NSString).length
        for index in 0...length {
            if words == wordsBefore {
                result = index
                if !afterMarker { break }
            }
            if index < length, !isMarker(index, newMarkers) { words += 1 }
            if words > wordsBefore { break }
        }
        return result ?? min(offset, length)
    }

    /// Keeps the cursor where it was in the same text when the editor's text is about to be replaced
    /// by `new`, e.g. when the app writes a date marker into the line being typed.
    static func keepCursor(from old: String, to new: String, attemptsLeft: Int = 10) {
        guard let window = NSApp.mainWindow ?? NSApp.keyWindow,
              let textView = editorTextView(in: window.contentView, showing: old),
              window.firstResponder === textView else { return }
        let selection = textView.selectedRange()
        let start = mappedOffset(selection.location, from: old, to: new)
        let end = mappedOffset(selection.location + selection.length, from: old, to: new)
        restoreSelection(NSRange(location: start, length: end - start), in: textView, showing: new, attemptsLeft: attemptsLeft)
    }

    private static func restoreSelection(_ range: NSRange, in textView: NSTextView, showing text: String, attemptsLeft: Int) {
        if textView.string == text {
            textView.setSelectedRange(range)
            return
        }
        guard attemptsLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            restoreSelection(range, in: textView, showing: text, attemptsLeft: attemptsLeft - 1)
        }
    }

    /// The note editor's text view in `window` while it shows `text`
    static func noteTextView(in window: NSWindow?, showing text: String) -> NSTextView? {
        editorTextView(in: window?.contentView, showing: text)
    }

    private static func editorTextView(in view: NSView?, showing text: String) -> NSTextView? {
        guard let view else { return nil }
        if let textView = view as? NSTextView, textView.isEditable, !textView.isFieldEditor, textView.string == text {
            return textView
        }
        for subview in view.subviews {
            if let found = editorTextView(in: subview, showing: text) { return found }
        }
        return nil
    }
}

/// Receives every text selection change in the app and saves the ones made in the open note
@MainActor
private final class PlaceTracker: NSObject {
    @objc func selectionChanged(_ notification: Notification) {
        guard let id = EditorFocus.openNoteID, !UITesting.isActive,
              let textView = notification.object as? NSTextView,
              textView.isEditable, !textView.isFieldEditor,
              let window = textView.window, !(window is NSPanel), window.firstResponder === textView else { return }
        let offset = textView.selectedRange().location
        AppSettings.shared.lastPlace = LastPlace(noteID: id, offset: offset)
        AppSettings.shared.rememberCursor(offset, for: id)
    }
}

/// A grey cursor drawn where the cursor was left in a note that is shown but doesn't have the keyboard.
/// macOS draws the real cursor only in the text view that has the keyboard, so without this the place is
/// scrolled to but not seen. The mark goes as soon as the text view's selection or text changes (a click
/// into the text, Return, typing) or another note is shown.
@MainActor
enum CursorMark {
    private static weak var mark: NSView?
    private static var observers: [NSObjectProtocol] = []

    static func show(in textView: NSTextView, at location: Int) {
        hide()
        guard textView.window?.firstResponder !== textView, let frame = markFrame(in: textView, at: location) else { return }
        let view = NSView(frame: frame)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.secondaryLabelColor.cgColor
        view.layer?.cornerRadius = 1
        view.setAccessibilityElement(false)
        textView.addSubview(view)
        mark = view

        let center = NotificationCenter.default
        observers = [NSTextView.didChangeSelectionNotification, NSText.didChangeNotification].map { name in
            center.addObserver(forName: name, object: textView, queue: .main) { _ in
                MainActor.assumeIsolated { hide() }
            }
        }
        // The text reflows when the window is resized: keep the mark on its character
        observers.append(center.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak textView] _ in
            MainActor.assumeIsolated {
                guard let textView, let frame = markFrame(in: textView, at: location) else { return hide() }
                mark?.frame = frame
            }
        })
    }

    private static func markFrame(in textView: NSTextView, at location: Int) -> NSRect? {
        guard let window = textView.window else { return nil }
        let screenRect = textView.firstRect(forCharacterRange: NSRange(location: location, length: 0), actualRange: nil)
        guard screenRect.height > 0 else { return nil }
        let rect = textView.convert(window.convertFromScreen(screenRect), from: nil)
        return NSRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height)
    }

    static func hide() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        mark?.removeFromSuperview()
        mark = nil
    }
}
