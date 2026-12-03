import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures and scans kept with the notes. Each is a file in the `attachments` folder at the top of the
/// notes folder, and a note shows it with a Markdown image link, `![](attachments/2026-12-03-1415-a1b2.jpg)`.
/// The link is read from the top of the notes folder, so moving a note to another project never breaks it,
/// and Obsidian finds the file by its name. Photos are made smaller before they are saved, so a page of a
/// receipt takes a few hundred kilobytes of iCloud rather than several megabytes.
public enum Attachments {
    public static let folderName = "attachments"
    /// The longest side of a saved photo, in pixels: sharp enough to read small print on a full page
    public static let maxPixelSize = 2400
    public static let jpegQuality = 0.8

    /// One image link in a note's text
    public struct Link: Equatable, Sendable {
        public let alt: String
        public let path: String
        /// Where the link is in the text, in UTF-16 units
        public let range: NSRange
    }

    private static let linkRegex = try! NSRegularExpression(pattern: "!\\[([^\\]\\n]*)\\]\\(<?([^)>\\n]+?)>?\\)")
    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "pdf"]

    /// The image links in `text`, in order. Links to web addresses are left out: the app only shows files
    /// kept with the notes.
    public static func links(in text: String) -> [Link] {
        let ns = text as NSString
        return linkRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let path = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
            guard !path.contains("://"), isImagePath(path) else { return nil }
            return Link(alt: ns.substring(with: match.range(at: 1)), path: path, range: match.range)
        }
    }

    /// The image link a line consists of, e.g. `![](attachments/x.jpg)`, or nil
    public static func link(onlyIn line: String) -> Link? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let link = links(in: trimmed).first,
              link.range.length == (trimmed as NSString).length else { return nil }
        return link
    }

    /// `content` with picture links added at its end, each on a line of its own
    public static func appending(_ markdown: [String], to content: String) -> String {
        guard !markdown.isEmpty else { return content }
        var text = content
        if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
        return text + markdown.joined(separator: "\n") + "\n"
    }

    /// `content` without a picture's link, and without its line when nothing else is on it. The file stays
    /// in the attachments folder, so undo, or another note linking it, still finds it.
    public static func removing(_ link: Link, from content: String) -> String {
        let ns = content as NSString
        guard NSMaxRange(link.range) <= ns.length, ns.substring(with: link.range).contains(link.path) else { return content }
        let line = ns.lineRange(for: link.range)
        let rest = (ns.substring(with: line) as NSString).replacingCharacters(
            in: NSRange(location: link.range.location - line.location, length: link.range.length), with: "")
        let range = rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? line : link.range
        return ns.replacingCharacters(in: range, with: "")
    }

    static func isImagePath(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// The file a link points to. Read from the top of the notes folder first, then, as Obsidian also
    /// allows, from the note's own folder. Never a file outside the notes folder.
    public static func fileURL(for path: String, root: URL, noteFolder: URL? = nil) -> URL? {
        let decoded = path.removingPercentEncoding ?? path
        guard !decoded.hasPrefix("/") else { return nil }
        let base = root.standardizedFileURL
        let candidates = [base.appendingPathComponent(decoded)] + (noteFolder.map { [$0.appendingPathComponent(decoded)] } ?? [])
        for url in candidates.map(\.standardizedFileURL) where url.path.hasPrefix(base.path + "/") {
            if FileManager.default.fileExists(atPath: url.path) || isCloudPlaceholder(for: url) { return url }
        }
        return nil
    }

    /// Whether iCloud keeps the file only in the cloud for now ("x.jpg" shows as ".x.jpg.icloud")
    static func isCloudPlaceholder(for url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        return FileManager.default.fileExists(atPath: placeholder.path)
    }

    /// Asks iCloud for a file it keeps only in the cloud. Returns whether the file can be read now.
    @discardableResult
    public static func ensureDownloaded(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        return false
    }

    public enum SaveError: Error { case unreadableImage }

    /// Saves a picture into the attachments folder and returns the Markdown that shows it. Photos are made
    /// smaller and saved as JPEG; a PDF is kept as it is; a PNG keeps its format when it has transparency
    /// (a screenshot or a drawing), since JPEG would blur its text.
    public static func save(imageData data: Data, typeHint: UTType? = nil, root: URL, now: Date = Date()) throws -> String {
        let folder = root.appendingPathComponent(folderName, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let (bytes, ext): (Data, String)
        if typeHint?.conforms(to: .pdf) == true || data.starts(with: Array("%PDF".utf8)) {
            (bytes, ext) = (data, "pdf")
        } else {
            (bytes, ext) = try smaller(data)
        }
        let url = folder.appendingPathComponent(fileName(now: now, ext: ext))
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordinationError) { url in
            do { try bytes.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
        return markdown(forFileNamed: url.lastPathComponent)
    }

    public static func markdown(forFileNamed name: String) -> String {
        "![](\(folderName)/\(name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name))"
    }

    static func fileName(now: Date, ext: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let suffix = UUID().uuidString.prefix(4).lowercased()
        return "\(formatter.string(from: now))-\(suffix).\(ext)"
    }

    /// The picture at most `maxPixelSize` on its longest side, turned the right way up, as JPEG; or as
    /// PNG when it has transparency
    static func smaller(_ data: Data) throws -> (Data, String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
              ] as CFDictionary) else { throw SaveError.unreadableImage }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = (CGImageSourceGetType(source) as String?) == UTType.png.identifier
        }
        let type = hasAlpha ? UTType.png : UTType.jpeg
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw SaveError.unreadableImage
        }
        CGImageDestinationAddImage(destination, image, hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SaveError.unreadableImage }
        return (out as Data, hasAlpha ? "png" : "jpg")
    }

    /// A small version of the picture for showing in a note, made without reading the whole image into memory
    public static func thumbnail(of url: URL, maxPixelSize: Int) -> CGImage? {
        if url.pathExtension.lowercased() == "pdf" { return pdfThumbnail(of: url, maxPixelSize: maxPixelSize) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary)
    }

    /// The first page of a PDF drawn at most `maxPixelSize` on its longest side
    static func pdfThumbnail(of url: URL, maxPixelSize: Int) -> CGImage? {
        guard let document = CGPDFDocument(url as CFURL), let page = document.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(maxPixelSize) / max(box.width, box.height)
        let width = Int(box.width * scale), height = Int(box.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }
}
