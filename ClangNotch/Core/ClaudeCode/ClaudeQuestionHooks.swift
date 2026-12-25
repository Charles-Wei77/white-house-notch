import Foundation

/// Installs only the question lifecycle hooks; existing Claude settings stay intact.
enum ClaudeQuestionHooks {
    static func install(in directory: URL, port: UInt16) throws {
        let file = directory.appendingPathComponent("settings.json")
        let marker = "# ClangNotch AskUserQuestion"
        let command = "curl -s --connect-timeout 0.2 --max-time 1 -X POST http://127.0.0.1:\(port)/claude-hook -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1 || true \(marker)"
        try AgentSettingsFile.update(file, backup: "clangnotch-question-bak") { settings in
            var hooks = try AgentSettingsFile.hooks(in: settings)
            for event in ["PreToolUse", "PostToolUse", "PostToolUseFailure"] {
                var groups = try AgentSettingsFile.groups(event, in: hooks)
                var installed = false
                for index in groups.indices where groups[index]["matcher"] as? String == "AskUserQuestion" {
                    var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
                    for handler in handlers.indices {
                        guard let current = handlers[handler]["command"] as? String, current.hasSuffix(marker) else { continue }
                        installed = true
                        if current != command {
                            handlers[handler]["command"] = command
                            groups[index]["hooks"] = handlers
                        }
                    }
                }
                if !installed {
                    groups.append(["matcher": "AskUserQuestion", "hooks": [["type": "command", "command": command]]])
                }
                hooks[event] = groups
            }
            settings["hooks"] = hooks
        }
    }
}
