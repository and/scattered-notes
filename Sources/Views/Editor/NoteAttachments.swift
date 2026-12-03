import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Putting pictures into a note on the Mac: dropped on the text, pasted with ⌘V, or picked with Add Picture….
/// Each is saved in the attachments folder (see `Attachments`) and its link goes in where the cursor is.
@MainActor
enum NoteAttachments {
    static let pickableTypes: [UTType] = [.image, .pdf]

    /// Saves pictures and returns the Markdown for them, one per line. Files that are not pictures are skipped.
    static func save(files: [URL], root: URL) -> [String] {
        files.compactMap { file in
            let type = UTType(filenameExtension: file.pathExtension)
            guard let type, pickableTypes.contains(where: { type.conforms(to: $0) }),
                  let data = try? Data(contentsOf: file) else { return nil }
            return try? Attachments.save(imageData: data, typeHint: type, root: root)
        }
    }

    /// Puts `markdown` on lines of its own at the cursor in the open note's text, or at the end of the text
    /// when the cursor is not in it. Goes through the text view, so ⌘Z takes it out again.
    static func insert(_ markdown: [String], into content: inout String) {
        guard !markdown.isEmpty else { return }
        let block = markdown.joined(separator: "\n")
        if let window = NSApp.keyWindow, !(window is NSPanel),
           let textView = window.firstResponder as? NSTextView, textView.isEditable, !textView.isFieldEditor,
           EditorFocus.openNoteID != nil {
            let ns = textView.string as NSString
            let at = textView.selectedRange()
            let before = at.location > 0 && ns.character(at: at.location - 1) != 10 ? "\n" : ""
            let after = NSMaxRange(at) < ns.length && ns.character(at: NSMaxRange(at)) != 10 ? "\n" : ""
            textView.insertText(before + block + "\n" + after, replacementRange: at)
            return
        }
        content = Attachments.appending(markdown, to: content)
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
                guard EditorFocus.openNoteID != nil, let image = pastedImage(),
                      let markdown = try? Attachments.save(imageData: image.data, typeHint: image.type, root: root()) else { return false }
                var unused = ""
                insert([markdown], into: &unused)
                return true
            }
            return handled ? nil : event
        }
    }
}

/// The pictures of a note, in a row under its text, so they are seen while the text shows only their links.
/// Click one to open it; its menu shows it in Finder or takes it out of the note.
struct AttachmentStrip: View {
    let links: [Attachments.Link]
    let root: URL
    let noteFolder: URL?
    let onRemove: (Attachments.Link) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    if let url = Attachments.fileURL(for: link.path, root: root, noteFolder: noteFolder) {
                        AttachmentImageView(url: url, maxPixelSize: 240)
                            .frame(height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.wcagSecondaryText.opacity(0.3), lineWidth: 0.5))
                            .contentShape(Rectangle())
                            .onTapGesture { NSWorkspace.shared.open(url) }
                            .help(url.lastPathComponent)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Picture \(url.lastPathComponent)")
                            .accessibilityAddTraits(.isImage)
                            .accessibilityIdentifier("attachment")
                            .contextMenu {
                                Button("Open") { NSWorkspace.shared.open(url) }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                Divider()
                                Button("Remove from Note") { onRemove(link) }
                            }
                    } else {
                        Label("Missing: \(link.path)", systemImage: "photo.badge.exclamationmark")
                            .font(.caption)
                            .foregroundColor(.wcagSecondaryText)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .accessibilityIdentifier("attachmentStrip")
    }
}
