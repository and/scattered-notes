import AppKit
import SwiftUI

/// Settings → AI Apps: what AI apps on this Mac may do with the notes, how to connect one, and what they did
struct AIAccessView: View {
    @AppStorage(AIPermissions.readKey) private var canRead = false
    @AppStorage(AIPermissions.writeKey) private var canWrite = false
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AIAuditEntry] = []
    @State private var app = ""
    @State private var copied: String?

    private let log = AIAuditLog.standard
    private static let mostShown = 500

    private var program: String { Bundle.main.executablePath ?? "" }

    private var claudeSetup: String {
        """
        "scattered-notes": {
          "command": "\(program)",
          "args": ["\(MCPServer.argument)"]
        }
        """
    }

    private var chatGPTSetup: String {
        """
        [mcp_servers.scattered-notes]
        command = "\(program)"
        args = ["\(MCPServer.argument)"]
        """
    }

    private var shown: [AIAuditEntry] { app.isEmpty ? entries : entries.filter { $0.app == app } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Let AI apps on this Mac read notes", isOn: $canRead)
            Toggle("Let them also create notes and add text to notes", isOn: $canWrite)
                .disabled(!canRead)
            Text("An AI app sends the notes it reads to its own company, such as Anthropic or OpenAI. No AI app can delete a note or change text already in it.")
                .font(.caption)
                .foregroundColor(.wcagSecondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                copyButton("Copy Setup for Claude Desktop", claudeSetup)
                    .help("Paste inside \"mcpServers\" in claude_desktop_config.json (Claude → Settings → Developer → Edit Config), then restart Claude")
                copyButton("Copy Setup for ChatGPT", chatGPTSetup)
                    .help("Paste at the end of ~/.codex/config.toml, then restart ChatGPT")
            }

            Divider()

            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Picker("App", selection: $app) {
                    Text("All Apps").tag("")
                    ForEach(Set(entries.map(\.app)).sorted(), id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Button("Reload") { reload() }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([log.file]) }
                    .disabled(entries.isEmpty)
            }

            Table(shown) {
                TableColumn("Time") { Text($0.time.formatted(date: .abbreviated, time: .standard)) }
                    .width(min: 130, ideal: 160, max: 175)
                TableColumn("App") { entry in Text(entry.app).help(entry.client ?? "") }
                    .width(min: 70, ideal: 90, max: 110)
                TableColumn("Model") { entry in
                    Text(entry.model ?? "Not given")
                        .foregroundColor(entry.model == nil ? .wcagSecondaryText : .primary)
                        .help(entry.modelSource == .selfReported ? "Stated by the model itself; not checked" : "")
                }
                .width(min: 80, ideal: 120, max: 150)
                TableColumn("Action") { Text($0.action) }
                    .width(min: 80, ideal: 110, max: 120)
                TableColumn("Details") { entry in Text(Self.details(entry)).help(Self.details(entry)) }
            }
            .overlay {
                if shown.isEmpty { Text("No AI app has connected yet").foregroundColor(.wcagSecondaryText) }
            }

            HStack {
                Text("The newest \(Self.mostShown) entries. The file keeps all of them, on this Mac only. It holds searches and note titles, not the text of notes.")
                    .font(.caption)
                    .foregroundColor(.wcagSecondaryText)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 820, height: 560)
        .onAppear(perform: reload)
    }

    private func reload() {
        entries = log.entries(limit: Self.mostShown)
        if !app.isEmpty, !entries.contains(where: { $0.app == app }) { app = "" }
    }

    private func copyButton(_ title: String, _ text: String) -> some View {
        Button(copied == title ? "Copied" : title) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = title
        }
    }

    static func details(_ entry: AIAuditEntry) -> String {
        var parts: [String] = []
        if entry.outcome != .ok { parts.append("\(entry.outcome == .refused ? "Refused" : "Failed"): \(entry.message ?? "")") }
        parts += entry.request.sorted { $0.key < $1.key }.filter { $0.key != "id" }.map { "\($0.key): \($0.value)" }
        if !entry.notes.isEmpty { parts.append(entry.notes.map(\.title).joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}
