import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Adding pictures to a note on the iPhone: from Photos, or scanned with the camera (pages are found,
/// cropped and straightened by iOS). Each is saved in the attachments folder (see `Attachments`).
struct AddPictureMenu: View {
    /// Called with the Markdown for the saved pictures, one link per item
    let onAdd: ([String]) -> Void

    @ObservedObject private var storage = NoteStorageManager.shared
    @State private var picked: [PhotosPickerItem] = []
    @State private var choosingPhotos = false
    @State private var scanning = false
    @State private var failed = false

    var body: some View {
        Menu {
            if VNDocumentCameraViewController.isSupported {
                Button { scanning = true } label: { Label("Scan Document", systemImage: "doc.viewfinder") }
            }
            Button { choosingPhotos = true } label: { Label("Choose Photos", systemImage: "photo.on.rectangle") }
        } label: {
            Label("Add Picture", systemImage: "photo.badge.plus")
        }
        .photosPicker(isPresented: $choosingPhotos, selection: $picked, matching: .images)
        .onChange(of: picked) { _, items in
            guard !items.isEmpty else { return }
            picked = []
            Task { await addPhotos(items) }
        }
        .fullScreenCover(isPresented: $scanning) {
            DocumentScanner { pages in
                scanning = false
                addScanned(pages)
            }
            .ignoresSafeArea()
        }
        .alert("The picture could not be added", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        let root = storage.rootURL
        var links: [String] = []
        for item in items {
            // Made smaller and written off the main thread, so the screen keeps moving meanwhile
            guard let data = try? await item.loadTransferable(type: Data.self),
                  let markdown = await Task.detached(priority: .userInitiated, operation: { try? Attachments.save(imageData: data, root: root) }).value
            else { failed = true; continue }
            links.append(markdown)
        }
        onAdd(links)
    }

    private func addScanned(_ pages: [UIImage]) {
        let root = storage.rootURL
        // Each page as JPEG data here; making it smaller and writing it happens off the main thread
        let scans = pages.compactMap { $0.jpegData(compressionQuality: 0.9) }
        Task {
            let links = await Task.detached(priority: .userInitiated) {
                scans.compactMap { try? Attachments.save(imageData: $0, root: root) }
            }.value
            if links.count < pages.count { failed = true }
            onAdd(links)
        }
    }
}

/// iOS's document camera, which hands back each scanned page as a picture
struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void
        init(onFinish: @escaping ([UIImage]) -> Void) { self.onFinish = onFinish }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            onFinish((0..<scan.pageCount).map { scan.imageOfPage(at: $0) })
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onFinish([])
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish([])
        }
    }
}

/// The pictures of a note in a row under its text. Tap one to see it full screen, where it can be zoomed
/// and shared; hold it to take it out of the note.
struct AttachmentRow: View {
    let links: [Attachments.Link]
    let noteFolder: URL?
    let onRemove: (Attachments.Link) -> Void

    @ObservedObject private var storage = NoteStorageManager.shared
    @State private var shown: URL?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                    if let url = Attachments.fileURL(for: link.path, root: storage.rootURL, noteFolder: noteFolder) {
                        AttachmentImageView(url: url, maxPixelSize: 300)
                            .frame(height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .onTapGesture { shown = url }
                            .contextMenu {
                                Button(role: .destructive) { onRemove(link) } label: {
                                    Label("Remove from Note", systemImage: "minus.circle")
                                }
                            }
                            .accessibilityLabel("Picture")
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .quickLookPreview($shown)
    }
}
