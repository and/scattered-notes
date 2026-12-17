import Foundation

/// One line of the activity log: an AI app that connected, or one thing it asked for.
/// Holds what was asked and which notes were touched, never the text of a note.
struct AIAuditEntry: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Sendable { case ok, refused, failed }
    /// Where the model's name came from: sent by the app with the request, or stated by the model itself
    enum ModelSource: String, Codable, Sendable { case app, selfReported = "self-reported" }
    struct NoteRef: Codable, Equatable, Sendable {
        var id: String
        var title: String
    }

    var id = UUID()
    var time = Date()
    /// The program that started the server, as macOS reports it, e.g. "Claude" or "ChatGPT"
    var app: String
    /// The name and version the client gave when it connected
    var client: String?
    /// One value for each connection, so the entries of one can be told from another's
    var session: String
    var model: String?
    var modelSource: ModelSource?
    /// "connect" or the tool that was called
    var action: String
    /// What was asked for, e.g. the words searched
    var request: [String: String] = [:]
    var notes: [NoteRef] = []
    var outcome: Outcome = .ok
    var message: String?
}

/// The history of what AI apps did, kept as JSON Lines and only ever appended. It stays on this Mac,
/// outside the notes folder, so it is neither synced nor readable through the server.
struct AIAuditLog: Sendable {
    let file: URL

    static var standard: AIAuditLog {
        let folder = Bundle.main.bundleIdentifier == "com.scatterednotes.app" ? "ScatteredNotes" : "ScatteredNotes Debug"
        return AIAuditLog(file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(folder, isDirectory: true).appendingPathComponent("ai-activity.jsonl"))
    }

    /// Adds the entry with one write in append mode, so servers started by different apps can share the file
    func append(_ entry: AIAuditEntry) throws {
        var line = try Self.encoder.encode(entry)
        line.append(0x0A)
        let descriptor = try openForAppending()
        defer { close(descriptor) }
        let written = line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard written == line.count else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    /// Throws when nothing could be logged, so a request can be refused before it does anything
    func checkWritable() throws {
        close(try openForAppending())
    }

    private func openForAppending() throws -> Int32 {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(file.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return descriptor
    }

    /// The entries, newest first. A line that cannot be read is left out.
    func entries(limit: Int = .max) -> [AIAuditEntry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return data.split(separator: 0x0A).suffix(limit).reversed().compactMap {
            try? Self.decoder.decode(AIAuditEntry.self, from: Data($0))
        }
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
