import Foundation

/// Text, a link or photos shared into Scattered Notes from another app, waiting for the app to file it as a note.
///
/// The share extension cannot reach every notes folder: a folder picked in Files is open to the app only
/// through its own bookmark, and the folder on this device is inside the app. So the extension writes each
/// shared item into a folder both can reach (the App Group's container), and the app turns the items into
/// notes the next time it is opened. The app also leaves its project names there, for the extension's
/// "Save to" list.
public struct SharedCapture: Codable, Equatable, Sendable {
    public var id: UUID
    public var content: String
    /// The project to file the note in; nil for the Inbox
    public var project: String?
    /// When it was shared: words such as "tomorrow" are read from this day, not the day the app files it
    public var createdAt: Date
    /// The names of the photos' files, kept beside the item in the queue. They are as the other app gave
    /// them: the app makes them smaller when it files them, since an extension has little memory.
    public var photos: [String]

    public init(id: UUID = UUID(), content: String, project: String? = nil, createdAt: Date = Date(), photos: [String] = []) {
        self.id = id
        self.content = content
        self.project = project
        self.createdAt = createdAt
        self.photos = photos
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        content = try values.decode(String.self, forKey: .content)
        project = try values.decodeIfPresent(String.self, forKey: .project)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        // Items queued by a version that took only text have none
        photos = try values.decodeIfPresent([String].self, forKey: .photos) ?? []
    }
}

public struct SharedCaptures: Sendable {
    public static let appGroup = "group.com.scatterednotes"

    /// The App Group's folder, or nil where there is none (on the Mac, or a build without the group)
    public static var shared: SharedCaptures? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map(SharedCaptures.init(container:))
    }

    public let container: URL

    public init(container: URL) {
        self.container = container
    }

    private var queueFolder: URL { container.appendingPathComponent("Shared captures", isDirectory: true) }
    private var projectsFile: URL { container.appendingPathComponent("projects.json") }

    // MARK: The share extension's side

    /// Puts a shared item in the queue. Each item is a file of its own, written whole, so the app never
    /// reads half of one. `photos` are copied in first, so an item in the queue always has its photos.
    public func add(_ capture: SharedCapture, photos: [URL] = []) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: queueFolder, withIntermediateDirectories: true)
        var capture = capture
        do {
            for (index, photo) in photos.enumerated() {
                let name = "\(capture.id.uuidString)-\(index + 1).\(photo.pathExtension)"
                capture.photos.append(name)
                try fileManager.copyItem(at: photo, to: queueFolder.appendingPathComponent(name))
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(capture).write(to: queueFolder.appendingPathComponent(capture.id.uuidString + ".json"), options: .atomic)
        } catch {
            removePhotos(of: capture)
            throw error
        }
    }

    /// The project names the app left last, for the "Save to" list
    public func projectNames() -> [String] {
        guard let data = try? Data(contentsOf: projectsFile) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    // MARK: The app's side

    public func setProjectNames(_ names: [String]) {
        guard names != projectNames(), let data = try? JSONEncoder().encode(names) else { return }
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try? data.write(to: projectsFile, options: .atomic)
    }

    /// The items waiting, oldest first. An item that cannot be read is left in place.
    public func waiting() -> [SharedCapture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: queueFolder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(SharedCapture.self, from: Data(contentsOf: $0)) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// Where an item's photos are while it waits
    public func photoFiles(of capture: SharedCapture) -> [URL] {
        capture.photos.map { queueFolder.appendingPathComponent(($0 as NSString).lastPathComponent) }
    }

    private func removePhotos(of capture: SharedCapture) {
        photoFiles(of: capture).forEach { try? FileManager.default.removeItem(at: $0) }
    }

    /// Takes an item out of the queue once it is a note
    public func remove(_ capture: SharedCapture) {
        removePhotos(of: capture)
        try? FileManager.default.removeItem(at: queueFolder.appendingPathComponent(capture.id.uuidString + ".json"))
    }

    /// The text of a note made from what another app shared: the words it shared, then the link, each
    /// once. A page's title becomes the note's first line, so it names the note.
    public static func noteText(text: String?, url: URL?, title: String?) -> String {
        var lines: [String] = []
        for part in [title, text] {
            let trimmed = part?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmed.isEmpty, !lines.contains(trimmed), trimmed != url?.absoluteString { lines.append(trimmed) }
        }
        if let link = url?.absoluteString, !lines.contains(where: { $0.contains(link) }) { lines.append(link) }
        return lines.joined(separator: "\n")
    }
}
