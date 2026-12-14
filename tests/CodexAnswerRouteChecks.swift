import Foundation

/// Options that can be picked but are never delivered (user, 2026-11-30: 选了没有用): a Codex
/// question is answerable from the notch only while the socket its answer goes through has
/// someone behind it.
@main
struct CodexAnswerRouteChecks {
    static func main() throws {
        func can(options: Bool = true, remote: Bool = false, async isAsync: Bool, terminal: Bool = false,
                 app: Bool, daemon: Bool) -> Bool {
            CodexAnswerRoute.canAnswer(hasOptions: options, isRemote: remote, isAsync: isAsync, hasTerminalThread: terminal,
                                       appListening: app, daemonListening: daemon)
        }
        precondition(can(async: true, app: true, daemon: false), "An app question goes through the app's socket")
        precondition(!can(async: true, app: false, daemon: true),
                     "With nobody on the app's socket an app question can't be answered here: the daemon's is no way in for it")
        precondition(can(async: false, terminal: true, app: false, daemon: true), "A terminal question goes through the daemon")
        precondition(!can(async: false, terminal: true, app: true, daemon: false), "...and not without the daemon")
        precondition(!can(async: false, terminal: false, app: true, daemon: true), "The app's own Plan mode questions have no way in")
        precondition(!can(options: false, async: true, app: true, daemon: true), "A question without options is typed where it was asked")
        precondition(!can(remote: true, async: true, app: true, daemon: true), "A session on an SSH host is out of reach")

        // The sockets themselves, in a short path (a socket's is limited to about 100 bytes).
        let folder = URL(fileURLWithPath: "/tmp/cn-route-\(getpid())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        precondition(!CodexAnswerRoute.isListening(folder.appendingPathComponent("none.sock").path), "Nothing there: not listening")

        func bound(_ name: String, listening: Bool) -> Int32 {
            let path = folder.appendingPathComponent(name).path
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            let ok = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            precondition(fd >= 0 && ok == 0, "The check could bind its own socket")
            if listening { precondition(listen(fd, 4) == 0, "...and listen on it") }
            return fd
        }

        // What ChatGPT 26.1120 left behind: the socket file is there, nobody answers.
        close(bound("stale.sock", listening: false))
        let stale = folder.appendingPathComponent("stale.sock").path
        precondition(FileManager.default.fileExists(atPath: stale) && !CodexAnswerRoute.isListening(stale),
                     "A socket file nobody serves is not a way in")

        let live = bound("live.sock", listening: true)
        defer { close(live) }
        precondition(CodexAnswerRoute.isListening(folder.appendingPathComponent("live.sock").path), "A served socket is")

        print("CodexAnswerRouteChecks: all passed")
    }
}
