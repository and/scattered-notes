import Foundation

/// Files what other apps shared through the share extension as notes. See `SharedCaptures`.
@MainActor
enum SharedCaptureImport {
    private static var isRunning = false

    /// Turns each waiting item into a note, oldest first, and leaves the project names for the extension.
    /// An item that cannot be written stays in the queue for the next time the app is opened.
    static func run(storage: NoteStorageManager = .shared, captures: SharedCaptures? = .shared) async {
        // Photos take a moment to file, and the app can come to the front again meanwhile
        guard let captures, !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        // Until then there are no projects to name, and no telling which items are notes already
        await storage.whenNotesAreRead()
        captures.setProjectNames(storage.projects.filter { $0.type == .project }.map(\.name))
        for capture in captures.waiting() {
            // Already filed, when the app stopped between writing the note and emptying the queue
            if storage.notes.contains(where: { $0.id == capture.id }) {
                captures.remove(capture)
                continue
            }
            let root = storage.rootURL
            let files = captures.photoFiles(of: capture)
            // Made smaller and written off the main thread, so the screen keeps moving meanwhile
            let photos = await Task.detached(priority: .userInitiated) { save(files, root: root, now: capture.createdAt) }.value
            guard let photos else { continue }
            // Words such as "tomorrow" are read from the day the item was shared
            var text = AgendaExtractor.resolvingDates(
                in: capture.content, previous: nil, previousUpdatedAt: nil, now: capture.createdAt)
            // The first line names the note, and a picture's link is no name
            if text.isEmpty, !photos.isEmpty { text = photos.count == 1 ? "Photo" : "\(photos.count) photos" }
            let content = Attachments.appending(photos, to: text)
            let made = storage.createNote(
                content: content,
                category: capture.project == nil ? .inbox : .project,
                targetName: capture.project,
                tags: Note.tags(in: content),
                id: capture.id,
                createdAt: capture.createdAt)
            // The storage manager has told the person why; the rest waits for the next time
            guard storage.isStored(made) else {
                discard(photos, root: root)
                return
            }
            captures.remove(capture)
        }
    }

    /// The Markdown for each photo, saved with the notes; nil when the folder could not be written to, and
    /// then none is left there. A file that is no picture is said in the note, so the rest is still filed.
    private nonisolated static func save(_ files: [URL], root: URL, now: Date) -> [String]? {
        var saved: [String] = []
        for file in files {
            do {
                guard let data = try? Data(contentsOf: file) else { throw Attachments.SaveError.unreadableImage }
                saved.append(try Attachments.save(imageData: data, root: root, now: now))
            } catch Attachments.SaveError.unreadableImage {
                saved.append("(A shared photo could not be read)")
            } catch {
                discard(saved, root: root)
                return nil
            }
        }
        return saved
    }

    private nonisolated static func discard(_ photos: [String], root: URL) {
        for link in photos.flatMap(Attachments.links(in:)) {
            if let file = Attachments.fileURL(for: link.path, root: root) { try? FileManager.default.removeItem(at: file) }
        }
    }
}
