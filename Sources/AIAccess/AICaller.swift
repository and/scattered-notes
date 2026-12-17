import Darwin
import Foundation

/// Works out which program started the server, from macOS rather than from what the client says of itself
enum AICaller {
    /// Programs that only pass the start on, so the one before them is meant
    private static let passThrough: Set<String> = ["sh", "bash", "zsh", "env", "disclaimer"]

    static func current() -> String {
        var pid = getppid()
        var steps = 0
        while pid > 1, steps < 6 {
            guard let path = path(of: pid) else { break }
            if let name = name(forPath: path) { return name }
            pid = parent(of: pid)
            steps += 1
        }
        return "Unknown"
    }

    /// The app a program belongs to (the outermost one, for a helper inside an app), or the program's own name.
    /// Nil for one that only passes the start on.
    static func name(forPath path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        guard let last = parts.last, !passThrough.contains(last) else { return nil }
        // Claude Code's program file is named after its version
        if parts.contains("claude") { return "Claude Code" }
        return last
    }

    private static func path(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? pid_t(info.pbi_ppid) : 0
    }
}
