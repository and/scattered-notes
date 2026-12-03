import AppKit
import ImageIO
import SwiftUI

/// Shows the pictures of a note inside its text while it is edited. A line that holds only a picture link
/// (`![](attachments/x.jpg)`) keeps its link, in small grey type, and the picture is drawn in the space
/// opened up below it. The text itself is unchanged: the space is the line's paragraph spacing, and the
/// pictures are views laid over the text view that move with it.
struct InlinePictureLayer: NSViewRepresentable {
    let content: String
    let root: URL
    let noteFolder: URL?
    let onRemove: (Attachments.Link) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let pictures = context.coordinator
        pictures.root = root
        pictures.noteFolder = noteFolder
        pictures.onRemove = onRemove
        let content = content
        // After SwiftUI has put the new text in the text view
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            pictures.attach(to: EditorFocus.noteTextView(in: window, showing: content))
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: InlinePictures) {
        coordinator.attach(to: nil)
    }

    func makeCoordinator() -> InlinePictures { InlinePictures(root: root) }
}

@MainActor
final class InlinePictures {
    var root: URL
    var noteFolder: URL?
    var onRemove: (Attachments.Link) -> Void = { _ in }

    /// The widest and tallest a picture is drawn in the text, in points
    static let maxWidth: CGFloat = 520
    static let maxHeight: CGFloat = 420
    static let gap: CGFloat = 8

    private weak var textView: NSTextView?
    private var observers: [NSObjectProtocol] = []
    private var views: [String: InlinePictureView] = [:]
    /// Width over height of each picture, read once from the file
    private var aspects: [URL: CGFloat] = [:]
    private var refreshQueued = false

    init(root: URL) { self.root = root }

    func attach(to textView: NSTextView?) {
        if textView !== self.textView {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            views.values.forEach { $0.removeFromSuperview() }
            views = [:]
            self.textView = textView
            if let textView {
                Self.leaveFileDropsToTheNote(textView)
                textView.postsFrameChangedNotifications = true
                let center = NotificationCenter.default
                for name in [NSText.didChangeNotification, NSView.frameDidChangeNotification] {
                    observers.append(center.addObserver(forName: name, object: textView, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.queueRefresh() }
                    })
                }
            }
        }
        queueRefresh()
    }

    /// Kinds of drag the text view would take as text, inserting a file's path: files, pictures and file
    /// promises (from Photos). Without them the drop reaches the note's own handler, which saves the picture.
    private static let fileDragTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL, .URL, .png, .tiff, .pdf, .fileContents,
        NSPasteboard.PasteboardType("NSFilenamesPboardType"),
        NSPasteboard.PasteboardType("NSFilesPromisePboardType"),
        NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url"),
        NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData"),
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("public.heic"),
    ]

    /// The text view keeps taking dragged text; dragged files and pictures go to the note (see `fileDragTypes`)
    static func leaveFileDropsToTheNote(_ textView: NSTextView) {
        let registered = textView.registeredDraggedTypes
        guard registered.contains(where: fileDragTypes.contains) else { return }
        let kept = registered.filter { !fileDragTypes.contains($0) }
        textView.unregisterDraggedTypes()
        textView.registerForDraggedTypes(kept)
    }

    private func queueRefresh() {
        guard !refreshQueued else { return }
        refreshQueued = true
        // Once the text has been laid out again
        DispatchQueue.main.async { [weak self] in
            self?.refreshQueued = false
            self?.refresh()
        }
    }

    /// The picture lines of the text: where each line is, its link and its file
    private func pictureLines(in text: String) -> [(range: NSRange, link: Attachments.Link, url: URL)] {
        guard text.contains("![") else { return [] }
        let ns = text as NSString
        var found: [(NSRange, Attachments.Link, URL)] = []
        var location = 0
        while location < ns.length {
            let line = ns.lineRange(for: NSRange(location: location, length: 0))
            let lineText = ns.substring(with: line)
            if lineText.contains("!["), Attachments.link(onlyIn: lineText.trimmingCharacters(in: .newlines)) != nil,
               let link = Attachments.links(in: lineText).first,
               let url = Attachments.fileURL(for: link.path, root: root, noteFolder: noteFolder) {
                // The link's place in the whole text, so taking it out of the note finds it
                let whole = NSRange(location: line.location + link.range.location, length: link.range.length)
                found.append((line, Attachments.Link(alt: link.alt, path: link.path, range: whole), url))
            }
            location = NSMaxRange(line)
        }
        return found
    }

    private func aspect(of url: URL) -> CGFloat? {
        if let known = aspects[url] { return known }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var ratio: CGFloat?
        if url.pathExtension.lowercased() == "pdf" {
            if let page = CGPDFDocument(url as CFURL)?.page(at: 1) {
                let box = page.getBoxRect(.cropBox)
                if box.height > 0 { ratio = box.width / box.height }
            }
        } else if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
                  let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, height > 0 {
            // Photos taken sideways say so in their orientation
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            ratio = orientation >= 5 ? height / width : width / height
        }
        aspects[url] = ratio
        return ratio
    }

    private func refresh() {
        guard let textView, let storage = textView.textStorage else { return }
        Self.leaveFileDropsToTheNote(textView)
        let text = textView.string
        let lines = pictureLines(in: text)
        let base = (textView.typingAttributes[.paragraphStyle] as? NSParagraphStyle) ?? .default
        let available = max(120, textView.bounds.width - textView.textContainerInset.width * 2
            - 2 * (textView.textContainer?.lineFragmentPadding ?? 5) - 8)

        // The space and small type of earlier picture lines go back to normal first
        storage.beginEditing()
        storage.enumerateAttribute(.inlinePicture, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            storage.removeAttribute(.inlinePicture, range: range)
            storage.addAttribute(.paragraphStyle, value: base, range: range)
            if let font = textView.font { storage.addAttribute(.font, value: font, range: range) }
            storage.addAttribute(.foregroundColor, value: textView.textColor ?? NSColor.textColor, range: range)
        }
        var sizes: [String: NSSize] = [:]
        for line in lines {
            let ratio = aspect(of: line.url) ?? 4.0 / 3.0
            var width = min(available, Self.maxWidth)
            var height = width / ratio
            if height > Self.maxHeight { height = Self.maxHeight; width = height * ratio }
            let size = NSSize(width: width.rounded(), height: height.rounded())
            sizes["\(line.range.location)"] = size
            let style = (base.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.paragraphSpacing = size.height + Self.gap * 2
            storage.addAttributes([
                .inlinePicture: true,
                .paragraphStyle: style,
                .font: NSFont.systemFont(ofSize: 10),
                .foregroundColor: NSColor.tertiaryLabelColor,
            ], range: line.range)
        }
        storage.endEditing()

        // Lay the pictures under their lines
        var kept: [String: InlinePictureView] = [:]
        for line in lines {
            let key = line.url.path + "@\(line.range.location)"
            guard let size = sizes["\(line.range.location)"], let lineRect = rect(of: line.range, in: textView) else { continue }
            let view = views.removeValue(forKey: key) ?? InlinePictureView(url: line.url)
            view.link = line.link
            view.onRemove = { [weak self] link in self?.onRemove(link) }
            view.frame = NSRect(x: lineRect.minX, y: lineRect.maxY + Self.gap, width: size.width, height: size.height)
            if view.superview !== textView { textView.addSubview(view) }
            kept[key] = view
        }
        views.values.forEach { $0.removeFromSuperview() }
        views = kept
    }

    /// Where the first line of a range is drawn, in the text view's own coordinates
    private func rect(of range: NSRange, in textView: NSTextView) -> NSRect? {
        guard let window = textView.window else { return nil }
        var length = range.length
        let ns = textView.string as NSString
        while length > 0, ns.character(at: range.location + length - 1) == 10 { length -= 1 }
        let screen = textView.firstRect(forCharacterRange: NSRange(location: range.location, length: max(length, 0)), actualRange: nil)
        guard screen.height > 0 else { return nil }
        let inWindow = window.convertFromScreen(screen)
        let local = textView.convert(inWindow, from: nil)
        return NSRect(x: textView.textContainerInset.width + (textView.textContainer?.lineFragmentPadding ?? 5),
                      y: local.minY, width: local.width, height: local.height)
    }
}

extension NSAttributedString.Key {
    /// Marks a line drawn as a picture by `InlinePictures`, so it can be put back to normal
    static let inlinePicture = NSAttributedString.Key("ScatteredNotes.inlinePicture")
}

/// One picture laid over the text. Click to open it; its menu shows it in Finder or takes it out of the note.
@MainActor
final class InlinePictureView: NSView {
    let url: URL
    var link: Attachments.Link?
    var onRemove: (Attachments.Link) -> Void = { _ in }
    private let host: NSHostingView<AnyView>

    init(url: URL) {
        self.url = url
        host = NSHostingView(rootView: AnyView(
            AttachmentImageView(url: url, maxPixelSize: 1400)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
        ))
        super.init(frame: .zero)
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Picture \(url.lastPathComponent)")
        setAccessibilityIdentifier("inlinePicture")
        toolTip = url.lastPathComponent
        let menu = NSMenu()
        menu.addItem(withTitle: "Open", action: #selector(open), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remove from Note", action: #selector(remove), keyEquivalent: "").target = self
        self.menu = menu
    }

    required init?(coder: NSCoder) { nil }

    /// The pictures on screen. The text view under them takes clicks for itself, so clicks are caught before
    /// it gets them (see `installClicks`)
    private static let shown = NSHashTable<InlinePictureView>.weakObjects()
    private static var clicksInstalled = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Self.shown.add(self) } else { Self.shown.remove(self) }
        Self.installClicks()
    }

    /// A click on a picture opens it; a right-click (or Control-click) shows its menu
    private static func installClicks() {
        guard !clicksInstalled else { return }
        clicksInstalled = true
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let window = event.window else { return false }
                for view in shown.allObjects where view.window === window && !view.isHiddenOrHasHiddenAncestor {
                    let point = view.convert(event.locationInWindow, from: nil)
                    // Only where the picture shows, not where the text's scroll view hides it
                    guard view.bounds.contains(point), view.visibleRect.contains(point) else { continue }
                    let contextClick = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                    if contextClick, let menu = view.menu {
                        NSMenu.popUpContextMenu(menu, with: event, for: view)
                    } else if event.clickCount == 1 {
                        view.open()
                    }
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    @objc fileprivate func open() { NSWorkspace.shared.open(url) }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    @objc private func remove() { if let link { onRemove(link) } }
}
