import SwiftUI

/// Tells the person when a note could not be written, and where its text was put if it had to be kept
/// outside the notes folder. Without it a full disk or a notes folder that went away looked like nothing
/// was wrong, and the text was lost when the app quit.
struct SaveFailureAlert: ViewModifier {
    @ObservedObject var storage: NoteStorageManager

    func body(content: Content) -> some View {
        let failure = storage.saveFailure
        content.alert(
            failure?.keptAt == nil ? "Couldn't Save Note" : "Note Kept Outside the Notes Folder",
            isPresented: Binding(get: { storage.saveFailure != nil }, set: { if !$0 { storage.saveFailure = nil } })
        ) {
            #if os(macOS)
            if let file = failure?.keptAt {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            #endif
            Button("OK", role: .cancel) {}
        } message: {
            Text(Self.message(for: failure))
        }
    }

    static func message(for failure: NoteStorageManager.SaveFailure?) -> String {
        guard let failure else { return "" }
        let name = failure.noteTitle.isEmpty ? "The note" : "\u{201C}\(failure.noteTitle)\u{201D}"
        if let file = failure.keptAt {
            #if os(macOS)
            let place = "\(file.deletingLastPathComponent().path)"
            #else
            let place = "On My iPhone \u{2192} Scattered Notes \u{2192} Unsaved Notes, in the Files app"
            #endif
            return "\(name) could not be saved into the notes folder\(failure.reason.isEmpty ? "" : ": \(failure.reason)") Its text was kept as \u{201C}\(file.lastPathComponent)\u{201D} in \(place)."
        }
        return "\(name) could not be saved: \(failure.reason) What you typed is still in the note. Check that the notes folder is there and has room."
    }
}

extension View {
    func saveFailureAlert(_ storage: NoteStorageManager = .shared) -> some View {
        modifier(SaveFailureAlert(storage: storage))
    }
}
