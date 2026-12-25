import Foundation

/// The `clangnotch` entry in Antigravity's global `~/.gemini/config/hooks.json` (the CLI's and the
/// app's): four events
/// posted to `/gemini-hook`, for `GeminiManager`. Other entries stay as they were.
///
/// `agy` runs hooks synchronously in its loop and reads each one's stdout as JSON, so the command
/// prints `{}` whatever curl does (0.2 s to give up on a closed port). No `PreToolUse`: measured
/// 2026-11-29 on agy 1.5.19, a `PreToolUse` hook that answers `{}` (no `decision`) denies the tool
/// ("tool call denied by pre-tool hook"), so there is no neutral way to watch a tool start.
enum GeminiHooks {
    static let key = "clangnotch"

    /// Only for a Mac that has run `agy` or the Antigravity app (both read this file): never
    /// creates `~/.gemini` for someone without either.
    static var configFile: URL? {
        guard GeminiHost.allCases.contains(where: { FileManager.default.fileExists(atPath: $0.root.path) }) else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/config/hooks.json")
    }

    static func entry(port: UInt16) -> [String: Any] {
        let command = "curl -s --connect-timeout 0.2 --max-time 1 -X POST http://127.0.0.1:\(port)/gemini-hook"
            + " -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1; echo '{}'"
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        return [
            "SessionStart": [handler],
            "PreInvocation": [handler],
            "PostToolUse": [["matcher": "*", "hooks": [handler]]],
            "Stop": [handler],
        ]
    }

    static func install(in file: URL, port: UInt16) throws {
        try AgentSettingsFile.update(file, backup: "clangnotch-bak") { $0[key] = entry(port: port) }
    }

    /// With ours the only entry, the file goes too.
    static func remove(from file: URL) throws {
        try AgentSettingsFile.update(file, backup: "clangnotch-bak", removesEmpty: true) { $0.removeValue(forKey: key) }
    }
}
