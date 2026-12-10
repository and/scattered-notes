import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    /// Picture links to put in at the cursor of the note whose id is `userInfo["noteID"]`; the links are
    /// `userInfo["markdown"]`
    static let addPictureLinks = Notification.Name("ScatteredNotes.addPictureLinks")
}

/// Putting pictures into a note on the Mac: dropped on the text, pasted with ⌘V, or picked with Add Picture….
/// Each is saved in the attachments folder (see `Attachments`) and its link goes in where the cursor is.
@MainActor
enum NoteAttachments {
    nonisolated static let pickableTypes: [UTType] = [.image, .pdf]

    /// Saves pictures off the main thread and returns the Markdown for them. A photo is made smaller and
    /// written as a new file, which takes long enough for typing to stutter when done on the main thread.
    static func saveInBackground(files: [URL], root: URL) async -> [String] {
        await Task.detached(priority: .userInitiated) { save(files: files, root: root) }.value
    }

    /// Saves pictures and returns the Markdown for them, one per line. Files that are not pictures are skipped.
    nonisolated static func save(files: [URL], root: URL) -> [String] {
        files.compactMap { file in
            let type = UTType(filenameExtension: file.pathExtension)
            guard let type, pickableTypes.contains(where: { type.conforms(to: $0) }),
                  let data = try? Data(contentsOf: file) else { return nil }
            return try? Attachments.save(imageData: data, typeHint: type, root: root)
        }
    }

    /// `content` with `markdown` put in on lines of its own at `selection` (replacing it), or at the end
    /// when there is no selection; and where the cursor goes after it, in UTF-16 units
    static func inserting(_ markdown: [String], into content: String, at selection: NSRange?) -> (text: String, cursor: Int) {
        let ns = content as NSString
        guard !markdown.isEmpty else { return (content, selection?.location ?? ns.length) }
        guard let at = selection, NSMaxRange(at) <= ns.length else {
            let text = Attachments.appending(markdown, to: content)
            return (text, (text as NSString).length)
        }
        // A line break before when the cursor is mid-line; the one after ends the links' line
        let before = at.location > 0 && ns.character(at: at.location - 1) != 10 ? "\n" : ""
        let block = before + markdown.joined(separator: "\n") + "\n"
        return (ns.replacingCharacters(in: at, with: block), at.location + (block as NSString).length)
    }

    /// Where the cursor is in the open note's text, when the text view shows `content`
    static func selection(showing content: String) -> NSRange? {
        guard let window = NSApp.keyWindow, !(window is NSPanel),
              let textView = window.firstResponder as? NSTextView, textView.isEditable, !textView.isFieldEditor,
              textView.string == content else { return nil }
        return textView.selectedRange()
    }

    /// When `new` is `old` with only paths (or file:// addresses) of picture files put in at one place, as the
    /// text view does with files dropped on it: those files, the text without them, and where they were.
    /// Typing one character at a time never matches, since a path is only complete on its last character.
    static func droppedPicturePaths(from old: String, to new: String) -> (files: [URL], without: String, at: Int)? {
        let o = old as NSString, n = new as NSString
        guard n.length > o.length + 4 else { return nil }
        var prefix = 0
        while prefix < o.length, o.character(at: prefix) == n.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < o.length - prefix, o.character(at: o.length - 1 - suffix) == n.character(at: n.length - 1 - suffix) { suffix += 1 }
        let inserted = NSRange(location: prefix, length: n.length - prefix - suffix)
        guard inserted.length > 4 else { return nil }
        let parts = n.substring(with: inserted).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        var files: [URL] = []
        for part in parts {
            let url = part.hasPrefix("file://") ? URL(string: part) : (part.hasPrefix("/") ? URL(fileURLWithPath: part) : nil)
            guard let url, url.isFileURL, Attachments.isImagePath(url.path),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            files.append(url)
        }
        return (files, n.replacingCharacters(in: inserted, with: ""), prefix)
    }

    /// Asks for pictures to add, as Add Picture… in the note's menu does
    static func pick() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = pickableTypes
        panel.allowsMultipleSelection = true
        panel.message = "Choose pictures or PDFs to add to the note"
        panel.prompt = "Add"
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// The picture on the pasteboard when it holds a picture and no text, e.g. a screenshot copied with
    /// ⌃⇧⌘4; a copied picture file counts too
    static func pastedImage(from pasteboard: NSPasteboard = .general) -> (data: Data, type: UTType)? {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let file = files.first, let type = UTType(filenameExtension: file.pathExtension),
           pickableTypes.contains(where: { type.conforms(to: $0) }), let data = try? Data(contentsOf: file) {
            return (data, type)
        }
        guard pasteboard.string(forType: .string) == nil else { return nil }
        for type in [UTType.png, .tiff, .jpeg, .heic, .pdf] {
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)) { return (data, type) }
        }
        return nil
    }

    /// ⌘V with a picture on the pasteboard, in a note's text, adds the picture instead of nothing
    static func installPaste(root: @escaping @MainActor () -> URL) {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.shift, .command, .option, .control]) == .command,
                  event.charactersIgnoringModifiers == "v",
                  let window = event.window, !(window is NSPanel),
                  let textView = window.firstResponder as? NSTextView, textView.isEditable, !textView.isFieldEditor
            else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let noteID = EditorFocus.openNoteID, let image = pastedImage() else { return false }
                let folder = root()
                Task {
                    // Made smaller and written off the main thread; the link goes in when the file is there
                    let markdown = await Task.detached(priority: .userInitiated) {
                        try? Attachments.save(imageData: image.data, typeHint: image.type, root: folder)
                    }.value
                    guard let markdown else { return }
                    // The open note's editor puts the link in its text (see NoteDetailEditorView)
                    NotificationCenter.default.post(name: .addPictureLinks, object: nil,
                                                    userInfo: ["noteID": noteID, "markdown": [markdown]])
                }
                return true
            }
            return handled ? nil : event
        }
    }
}
