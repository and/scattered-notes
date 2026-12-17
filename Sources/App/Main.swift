import Foundation

/// Where the program starts: the app, or, when an AI app starts it with `--mcp`, only the server for the notes
@main
enum Main {
    @MainActor
    static func main() {
        if CommandLine.arguments.dropFirst().first == MCPServer.argument {
            MCPServer.runProcess()
        }
        ScatteredNotesApp.main()
    }
}
