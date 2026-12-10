import AppKit
import ObjectiveC

/// Writes today's date, or the date and the time, where the cursor is. It is in the Insert menu and in the menu
/// a right-click on text shows, for every text the app lets you edit: a note, Quick Capture, the floating note
/// and the title.
@MainActor
enum DateInsert {
    enum Kind: Int {
        case date, dateAndTime

        var title: String {
            switch self {
            case .date: "Today's Date"
            case .dateAndTime: "Date and Time"
            }
        }
    }

    /// `2026-12-10`, or `2026-12-10 14:05`: the form the agenda reads as a day, in the 24-hour clock, the same
    /// whatever the Mac's region is set to
    nonisolated static func text(_ kind: Kind, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = kind == .date ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return formatter.string(from: now)
    }

    /// The text being edited in the front window, if any
    static var focusedTextView: NSTextView? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.isEditable else { return nil }
        return textView
    }

    /// Writes over the selection, as typing does, so Undo takes it back and the note is saved
    static func insert(_ kind: Kind, into textView: NSTextView? = nil) {
        guard let textView = textView ?? focusedTextView else {
            NSSound.beep()
            return
        }
        textView.insertText(text(kind), replacementRange: textView.selectedRange())
    }

    /// Adds the two items to the menu of a right-click on editable text, after Paste
    static func addItems(to menu: NSMenu, for textView: NSTextView) {
        guard textView.isEditable, !menu.items.contains(where: { $0.target === MenuTarget.shared }) else { return }
        var items: [NSMenuItem] = [.separator()]
        for kind in [Kind.date, .dateAndTime] {
            let item = NSMenuItem(title: "Insert " + kind.title, action: #selector(MenuTarget.insert(_:)), keyEquivalent: "")
            item.target = MenuTarget.shared
            item.tag = kind.rawValue
            item.representedObject = textView
            items.append(item)
        }
        let paste = menu.items.lastIndex { $0.action == #selector(NSText.paste(_:)) || $0.action == #selector(NSTextView.pasteAsPlainText(_:)) }
        var index = paste.map { $0 + 1 } ?? menu.items.count
        for item in items {
            menu.insertItem(item, at: index)
            index += 1
        }
    }

    @MainActor
    private final class MenuTarget: NSObject {
        static let shared = MenuTarget()

        @objc func insert(_ sender: NSMenuItem) {
            guard let kind = Kind(rawValue: sender.tag) else { return }
            DateInsert.insert(kind, into: sender.representedObject as? NSTextView)
        }
    }

    private static var installed = false

    /// The text views are SwiftUI's own, so there is no subclass or delegate of ours to build their menu in:
    /// every text view's `menu(for:)` is wrapped instead
    static func install() {
        guard !installed else { return }
        installed = true
        let original = #selector(NSTextView.menu(for:))
        let wrapped = #selector(NSTextView.scatteredNotes_menu(for:))
        guard let originalMethod = class_getInstanceMethod(NSTextView.self, original),
              let wrappedMethod = class_getInstanceMethod(NSTextView.self, wrapped) else { return }
        // If NSTextView only inherits the method, give it one of its own, so no other kind of view changes
        if class_addMethod(NSTextView.self, original, method_getImplementation(wrappedMethod), method_getTypeEncoding(wrappedMethod)) {
            class_replaceMethod(NSTextView.self, wrapped, method_getImplementation(originalMethod), method_getTypeEncoding(originalMethod))
        } else {
            method_exchangeImplementations(originalMethod, wrappedMethod)
        }
    }
}

extension NSTextView {
    /// After `DateInsert.install()` this is `menu(for:)`, and the call inside reaches the system's own
    @objc fileprivate func scatteredNotes_menu(for event: NSEvent) -> NSMenu? {
        let menu = scatteredNotes_menu(for: event)
        if let menu { DateInsert.addItems(to: menu, for: self) }
        return menu
    }
}
