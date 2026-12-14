import Foundation

/// Whether an answer picked in the notch has a way to reach the Codex question it is for.
///
/// Both ways in are Codex's own undocumented sockets, and an app update can take one away:
/// ChatGPT 26.1120 no longer listens on the app's (found 2026-11-30, when picked options went
/// nowhere and nothing said so). Options that can be picked but are never delivered are worse
/// than a read-only list with the way to the session, so a question is answerable here only
/// while its socket has someone behind it.
enum CodexAnswerRoute {
    /// The Codex app's windows talk here (`CodexAppIPC`).
    static let appSocket = NSHomeDirectory() + "/.codex/ipc/ipc.sock"
    /// The shared app-server daemon terminal sessions use (`CodexDaemonIPC`).
    static let daemonSocket = NSHomeDirectory() + "/.codex/app-server-control/app-server-control.sock"

    /// The one rule the 질문 드롭다운 and the brief ask. A question the app keeps past its turn
    /// (`isAsync`) goes through the app; a terminal session's goes through the daemon; the
    /// app's own Plan mode questions have neither.
    static func canAnswer(hasOptions: Bool, isRemote: Bool, isAsync: Bool, hasTerminalThread: Bool,
                          appListening: Bool, daemonListening: Bool) -> Bool {
        guard hasOptions, !isRemote else { return false }
        return isAsync ? appListening : hasTerminalThread && daemonListening
    }

    /// Something accepts connections at `path`. A socket file nobody serves any more (the app
    /// quit, or stopped using it) refuses, and so does a path with nothing there.
    static func isListening(_ path: String) -> Bool {
        let fd = CodexAppIPC.connect(to: path, timeout: 1)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }
}
