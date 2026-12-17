import XCTest
@testable import ScatteredNotes

/// The server AI apps use: what it answers, what it refuses, and that all of it is logged
@MainActor
final class MCPServerTests: XCTestCase {
    private var root: URL!
    private var log: AIAuditLog!
    private var storage: NoteStorageManager!
    private var permissions = AIPermissions(canRead: true, canWrite: true)
    private var server: MCPServer!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        log = AIAuditLog(file: root.appendingPathComponent("log/ai-activity.jsonl"))
        let suite = "com.scatterednotes.app.tests.mcp.\(UUID().uuidString)"
        let settings = AppSettings(notesDirectoryURL: root.appendingPathComponent("notes"), defaults: UserDefaults(suiteName: suite)!)
        storage = NoteStorageManager(settings: settings, enableFileWatcher: false, tidiesFolder: false)
        server = MCPServer(app: "Claude", log: log, permissions: { [unowned self] in self.permissions }, storage: { [unowned self] in self.storage })
        addTeardownBlock { [root] in
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root!)
        }
    }

    private func send(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        let line = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        let answer = try XCTUnwrap(server.handle(line))
        XCTAssertFalse(answer.contains(0x0A), "an answer must be one line")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: answer) as? [String: Any])
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:], meta: [String: Any]? = nil) throws -> (text: String, isError: Bool) {
        var params: [String: Any] = ["name": tool, "arguments": arguments]
        params["_meta"] = meta
        let result = try XCTUnwrap(send("tools/call", params)["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (try XCTUnwrap(content.first?["text"] as? String), result["isError"] as? Bool ?? false)
    }

    private func values(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testConnectingIsAnsweredAndLogged() throws {
        let result = try XCTUnwrap(send("initialize", ["protocolVersion": "2025-06-18", "clientInfo": ["name": "claude-ai", "version": "0.1.0"]])["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        XCTAssertNil(server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)))
        let entry = try XCTUnwrap(log.entries().first)
        XCTAssertEqual(entry.action, "connect")
        XCTAssertEqual(entry.app, "Claude")
        XCTAssertEqual(entry.client, "claude-ai 0.1.0")
    }

    func testUnknownMethodAndBrokenMessageGetErrors() throws {
        XCTAssertNotNil(try send("resources/list")["error"])
        let answer = try XCTUnwrap(server.handle(Data("not json".utf8)))
        XCTAssertTrue(String(decoding: answer, as: UTF8.self).contains("-32700"))
    }

    func testNoToolDeletesOrReplaces() throws {
        let names = MCPServer.tools.compactMap { $0["name"] as? String }
        XCTAssertEqual(names, ["search_notes", "list_notes", "read_note", "list_projects", "list_todos", "create_note", "append_to_note"])
    }

    func testSearchAndReadGiveTheNoteAndLogItsTitleNotItsText() throws {
        let note = storage.createNote(title: "Dentist", content: "Ask about the secret molar")
        let found = try values(call("search_notes", ["query": "molar", "model": "Opus"]).text)
        XCTAssertEqual((found["notes"] as? [[String: Any]])?.first?["id"] as? String, note.id.uuidString)
        let read = try values(call("read_note", ["id": note.id.uuidString]).text)
        XCTAssertEqual(read["text"] as? String, "Ask about the secret molar")

        let entries = log.entries()
        XCTAssertEqual(entries.map(\.action), ["read_note", "search_notes"])
        XCTAssertEqual(entries[0].notes, [.init(id: note.id.uuidString, title: "Dentist")])
        XCTAssertEqual(entries[1].request, ["query": "molar"])
        XCTAssertEqual(entries[1].model, "Opus")
        XCTAssertEqual(entries[1].modelSource, .selfReported)
        XCTAssertFalse(try String(contentsOf: log.file, encoding: .utf8).contains("secret"))
    }

    func testModelSentByTheAppWinsOverTheOneStated() throws {
        _ = try call("list_projects", ["model": "wrong"], meta: ["turn": "{\"session\":\"a\",\"model\":\"gpt-6\"}"])
        XCTAssertEqual(log.entries().first?.model, "gpt-6")
        XCTAssertEqual(log.entries().first?.modelSource, .app)
    }

    func testLongNoteIsReadInParts() throws {
        let text = String(repeating: "é🚀b", count: 20_000)
        let note = storage.createNote(title: "Long", content: text)
        let first = try values(call("read_note", ["id": note.id.uuidString]).text)
        let offset = try XCTUnwrap(first["next_offset"] as? Int)
        let second = try values(call("read_note", ["id": note.id.uuidString, "offset": offset]).text)
        XCTAssertNil(second["next_offset"])
        XCTAssertEqual((first["text"] as? String ?? "") + (second["text"] as? String ?? ""), text)
    }

    func testOffMeansNothingIsReadAndTheRefusalIsLogged() throws {
        storage.createNote(title: "Private", content: "x")
        permissions = AIPermissions(canRead: false, canWrite: true)
        let answer = try call("list_notes")
        XCTAssertTrue(answer.isError)
        XCTAssertFalse(answer.text.contains("Private"))
        XCTAssertEqual(log.entries().first?.outcome, .refused)
    }

    func testReadOnlyRefusesWriting() throws {
        permissions = AIPermissions(canRead: true, canWrite: false)
        XCTAssertTrue(try call("create_note", ["text": "hello"]).isError)
        XCTAssertTrue(storage.notes.isEmpty)
        XCTAssertFalse(try call("list_notes").isError)
    }

    func testCreateGoesToAnExistingProjectOnly() throws {
        storage.createProject(name: "Home")
        let made = try values(call("create_note", ["text": "Paint the door #diy", "project": "home"]).text)
        XCTAssertEqual(made["project"] as? String, "Home")
        XCTAssertEqual(made["tags"] as? [String], ["diy"])
        XCTAssertEqual(try values(call("list_notes", ["project": "Home", "tag": "#DIY"]).text)["total"] as? Int, 1)

        XCTAssertTrue(try call("create_note", ["text": "x", "project": "Hme"]).isError)
        XCTAssertEqual(storage.projects.map(\.name), ["Home"])
        XCTAssertEqual(storage.notes.count, 1)
    }

    func testAppendKeepsWhatIsThereAndAChangeMadeByTheApp() throws {
        let note = storage.createNote(title: "List", content: "one\n")
        let file = try XCTUnwrap(note.filePath)
        // The app writes the file while the server still holds the old text
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "one", with: "one and a half").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertFalse(try call("append_to_note", ["id": note.id.uuidString, "text": "two"]).isError)
        XCTAssertEqual(storage.notes.first?.content, "one and a half\n\ntwo")
        XCTAssertEqual(log.entries().first?.request["text"], "3 characters")
    }

    func testTodosListOpenOnesWithTheirDay() throws {
        storage.createNote(title: "Plan", content: "- [ ] pay rent 📅 2020-01-02\n- [x] done 📅 2020-01-01\n- [ ] far 📅 2999-01-01")
        let todos = try XCTUnwrap(values(call("list_todos").text)["todos"] as? [[String: Any]])
        XCTAssertEqual(todos.map { $0["day"] as? String }, ["2020-01-02"])
        XCTAssertTrue(try call("list_todos", ["until": "soon"]).isError)
    }

    func testNothingHappensWhenTheLogCannotBeWritten() throws {
        // A folder where the log file should be
        try FileManager.default.createDirectory(at: log.file, withIntermediateDirectories: true)
        XCTAssertTrue(try call("create_note", ["text": "hello"]).isError)
        XCTAssertTrue(storage.notes.isEmpty)
    }

    func testLogIsForThisPersonOnlyAndSkipsBrokenLines() throws {
        _ = try call("list_projects")
        let mode = try FileManager.default.attributesOfItem(atPath: log.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let handle = try FileHandle(forWritingTo: log.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{broken\n".utf8))
        try handle.close()
        _ = try call("list_notes")
        XCTAssertEqual(log.entries().map(\.action), ["list_notes", "list_projects"])
    }

    func testCallerIsNamedAfterTheOutermostApp() {
        XCTAssertEqual(AICaller.name(forPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"), "ChatGPT")
        XCTAssertEqual(AICaller.name(forPath: "/Users/a/.local/share/claude/versions/2.1.351"), "Claude Code")
        XCTAssertEqual(AICaller.name(forPath: "/opt/homebrew/bin/codex"), "codex")
        XCTAssertNil(AICaller.name(forPath: "/bin/zsh"))
    }
}
