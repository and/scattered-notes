import Foundation

/// Files what other apps shared through the share extension as notes. See `SharedCaptures`.
@MainActor
enum SharedCaptureImport {
    /// Turns each waiting item into a note, oldest first, and leaves the project names for the extension.
    /// An item that cannot be written stays in the queue for the next time the app is opened.
    static func run(storage: NoteStorageManager = .shared, captures: SharedCaptures? = .shared) {
        guard let captures else { return }
        captures.setProjectNames(storage.projects.filter { $0.type == .project }.map(\.name))
        for capture in captures.waiting() {
            // Already filed, when the app stopped between writing the note and emptying the queue
            if storage.notes.contains(where: { $0.id == capture.id }) {
                captures.remove(capture)
                continue
            }
            // Words such as "tomorrow" are read from the day the item was shared
            let content = AgendaExtractor.resolvingDates(
                in: capture.content, previous: nil, previousUpdatedAt: nil, now: capture.createdAt)
            let made = storage.createNote(
                content: content,
                category: capture.project == nil ? .inbox : .project,
                targetName: capture.project,
                tags: Note.tags(in: content),
                id: capture.id,
                createdAt: capture.createdAt)
            // The storage manager has told the person why; the rest waits for the next time
            guard storage.isStored(made) else { return }
            captures.remove(capture)
        }
    }
}
