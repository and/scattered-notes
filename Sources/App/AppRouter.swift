import AppKit

extension Notification.Name {
    static let showGlobalSearch = Notification.Name("ScatteredNotes.showGlobalSearch")
    static let showGoTo = Notification.Name("ScatteredNotes.showGoTo")
}

/// Brings the main window forward for actions triggered from outside it, such as a global hot key.
@MainActor
enum AppRouter {
    /// Set when search was requested before the main window could listen for it
    static var pendingSearch = false

    static func showSearch() {
        pendingSearch = true
        showMainWindow()
        NotificationCenter.default.post(name: .showGlobalSearch, object: nil)
    }

    /// Set when a note was asked for before the main window could listen for it
    static var pendingNoteID: UUID?

    /// Brings the main window forward with the note open in it
    static func open(noteID: UUID) {
        pendingNoteID = noteID
        let window = showMainWindow()
        // The window that came forward opens it; with none yet, the new one does when it appears
        guard let window else { return }
        NotificationCenter.default.post(name: .openNote, object: window, userInfo: ["id": noteID])
    }

    static func showGoTo() {
        showMainWindow()
        NotificationCenter.default.post(name: .showGoTo, object: nil)
    }

    /// Brings only the main window forward. Ordering every window in `NSApp.windows` front also
    /// re-shows AppKit's own helper windows, such as the menu bar menu as it fades out, which then
    /// sit on screen invisible and swallow clicks on that part of the screen.
    @discardableResult
    static func showMainWindow() -> NSWindow? {
        NSApp.activate(ignoringOtherApps: true)

        if let window = NSApp.windows.first(where: {
            $0.canBecomeMain && !($0 is NSPanel) && $0.level == .normal && $0.contentView != nil
        }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return window
        } else {
            // No window left: relaunching the bundle makes SwiftUI open a new one
            NSWorkspace.shared.open(Bundle.main.bundleURL)
            return nil
        }
    }
}
