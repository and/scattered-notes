import ImageIO
import QuickLookThumbnailing
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sheet another app's Share button opens: the shared photos, and the text or link ready to
/// edit, and where to file them. Saving puts it in the queue the app files as a note when it is next opened (see `SharedCaptures`).
@MainActor
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.projects = SharedCaptures.shared?.projectNames() ?? []
        model.finish = { [weak self] saved in
            guard let context = self?.extensionContext else { return }
            if saved {
                context.completeRequest(returningItems: nil)
            } else {
                context.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
        let host = UIHostingController(rootView: ShareSheet(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task {
            model.text = await Self.noteText(from: items)
            for provider in items.flatMap({ $0.attachments ?? [] }) where Self.isPhoto(provider) {
                if let file = await Self.photoFile(from: provider) {
                    model.photos.append(SharedPhoto(file: file, preview: await Self.preview(of: file)))
                } else {
                    model.unreadablePhotos += 1
                }
            }
            model.isLoading = false
        }
    }

    /// The words, page title and link the other app shared, as the text of a note
    private static func noteText(from items: [NSExtensionItem]) async -> String {
        var text: String?
        var url: URL?
        var title: String?
        for item in items {
            if title == nil, let value = item.attributedTitle?.string { title = value }
            if text == nil, let value = item.attributedContentText?.string { text = value }
            // A photo can come with the address of its file, which is no link to keep
            for provider in item.attachments ?? [] where !isPhoto(provider) {
                if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let value = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) {
                    url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
                    // A file shared from Files is not a link to keep in a note
                    if url?.isFileURL == true { url = nil }
                } else if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let value = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) {
                    text = (value as? String) ?? (value as? Data).flatMap { String(data: $0, encoding: .utf8) }
                }
            }
        }
        return SharedCaptures.noteText(text: text, url: url, title: title)
    }

    private static func isPhoto(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
    }

    /// A copy of a shared photo, as the other app gave it, or nil when it cannot be read as a picture. The
    /// photo is never opened whole here: iOS stops an extension that uses much memory.
    private static func photoFile(from provider: NSItemProvider) async -> URL? {
        let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
        let copied: URL? = await withCheckedContinuation { done in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { file, _ in
                // The file is gone when this returns
                done.resume(returning: file.flatMap { file in
                    let copy = temporaryFile(ext: file.pathExtension.isEmpty ? UTType(type)?.preferredFilenameExtension : file.pathExtension)
                    return (try? FileManager.default.copyItem(at: file, to: copy)) == nil ? nil : copy
                })
            }
        }
        if let copied, isPicture(copied) { return copied }
        // Some apps, such as the screenshot editor, share a picture that has no file
        guard let item = try? await provider.loadItem(forTypeIdentifier: type) else { return nil }
        let file = temporaryFile(ext: "png")
        if let url = item as? URL {
            try? FileManager.default.copyItem(at: url, to: file)
        } else if let data = (item as? Data) ?? (item as? UIImage)?.pngData() {
            try? data.write(to: file)
        }
        return isPicture(file) ? file : nil
    }

    private nonisolated static func temporaryFile(ext: String?) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + (ext ?? "img"))
    }

    private static func isPicture(_ file: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    /// A small picture for the sheet, drawn by iOS outside the extension
    private static func preview(of file: URL) async -> UIImage? {
        let request = QLThumbnailGenerator.Request(
            fileAt: file, size: CGSize(width: 120, height: 120), scale: 3, representationTypes: .thumbnail)
        return await withCheckedContinuation { done in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { made, _ in
                done.resume(returning: made?.uiImage)
            }
        }
    }
}

struct SharedPhoto: Identifiable {
    let id = UUID()
    let file: URL
    let preview: UIImage?
}

@MainActor
final class ShareModel: ObservableObject {
    @Published var text = ""
    @Published var photos: [SharedPhoto] = []
    @Published var unreadablePhotos = 0
    /// Until everything shared has been read, so a photo still on its way is not left out
    @Published var isLoading = true
    @Published var projects: [String] = []
    var finish: (Bool) -> Void = { _ in }
}

private struct ShareSheet: View {
    @ObservedObject var model: ShareModel
    /// nil is the Inbox
    @State private var project: String?
    @State private var failure: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if !model.photos.isEmpty || model.unreadablePhotos > 0 {
                    Section {
                        if !model.photos.isEmpty { photoRow }
                    } footer: {
                        if model.unreadablePhotos > 0 {
                            Text(model.unreadablePhotos == 1 ? "1 photo could not be read and will not be saved."
                                 : "\(model.unreadablePhotos) photos could not be read and will not be saved.")
                        }
                    }
                }
                Section {
                    TextEditor(text: $model.text)
                        .frame(minHeight: model.photos.isEmpty ? 160 : 80)
                        .focused($focused)
                        .accessibilityLabel("Note text")
                } footer: {
                    Text("The note is filed the next time you open Scattered Notes.")
                }
                Section {
                    Picker("Save to", selection: $project) {
                        Label("Inbox", systemImage: "tray").tag(String?.none)
                        ForEach(model.projects, id: \.self) { name in
                            Label(name, systemImage: "folder").tag(String?.some(name))
                        }
                    }
                }
            }
            .navigationTitle("Scattered Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.finish(false) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.isLoading {
                        ProgressView()
                    } else {
                        Button("Save", action: save).disabled(isEmpty)
                    }
                }
            }
            // With photos the keyboard would cover where to save them, and the text can stay empty
            .onChange(of: model.isLoading) { _, loading in
                if !loading, model.photos.isEmpty { focused = true }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private var photoRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.photos) { photo in
                    Group {
                        if let preview = photo.preview {
                            Image(uiImage: preview).resizable().scaledToFill()
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 96, height: 96)
                    .background(Color(.secondarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityElement()
                    .accessibilityLabel("Photo")
                }
            }
        }
    }

    private var isEmpty: Bool {
        model.photos.isEmpty && model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
        let content = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isEmpty else { return }
        guard let captures = SharedCaptures.shared else {
            failure = "Scattered Notes has no place to keep shared notes. Reinstall the app and try again."
            return
        }
        do {
            try captures.add(SharedCapture(content: content, project: project), photos: model.photos.map(\.file))
            model.finish(true)
        } catch {
            failure = error.localizedDescription
        }
    }
}
