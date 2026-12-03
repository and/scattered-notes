import SwiftUI

/// A picture kept with the notes (see `Attachments`), drawn from a small version made off the main thread.
/// While iCloud is still downloading the file, a placeholder shows and the picture appears once it arrives.
public struct AttachmentImageView: View {
    let url: URL
    let maxPixelSize: Int

    @State private var image: CGImage?
    @State private var failed = false

    public init(url: URL, maxPixelSize: Int = 1200) {
        self.url = url
        self.maxPixelSize = maxPixelSize
    }

    public var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.12))
                    if failed {
                        Image(systemName: "photo.badge.exclamationmark").foregroundColor(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .aspectRatio(4 / 3, contentMode: .fit)
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        let url = url, size = maxPixelSize
        // A file only in iCloud is asked for, then looked for again for up to half a minute
        for _ in 0..<30 {
            if Attachments.ensureDownloaded(url) {
                let made = await Task.detached(priority: .utility) { Attachments.thumbnail(of: url, maxPixelSize: size) }.value
                image = made
                failed = made == nil
                return
            }
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { return }
        }
        failed = true
    }
}
