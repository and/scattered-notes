import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The sheet another app's Share button opens: the shared text or link, ready to edit, and where to file
/// it. Saving puts it in the queue the app files as a note when it is next opened (see `SharedCaptures`).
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
        Task { model.text = await Self.noteText(from: items) }
    }

    /// The words, page title and link the other app shared, as the text of a note
    private static func noteText(from items: [NSExtensionItem]) async -> String {
        var text: String?
        var url: URL?
        var title: String?
        for item in items {
            if title == nil, let value = item.attributedTitle?.string { title = value }
            if text == nil, let value = item.attributedContentText?.string { text = value }
            for provider in item.attachments ?? [] {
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
}

@MainActor
final class ShareModel: ObservableObject {
    @Published var text = ""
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
                Section {
                    TextEditor(text: $model.text)
                        .frame(minHeight: 160)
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
                    Button("Save", action: save)
                        .disabled(model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
            .alert("Couldn't Save", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
        }
    }

    private func save() {
        let content = model.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty else { return }
        guard let captures = SharedCaptures.shared else {
            failure = "Scattered Notes has no place to keep shared notes. Reinstall the app and try again."
            return
        }
        do {
            try captures.add(SharedCapture(content: content, project: project))
            model.finish(true)
        } catch {
            failure = error.localizedDescription
        }
    }
}
