import Foundation

/// Adds the `Notification` hook that tells the notch a session is waiting for an approval or
/// for input (`ClaudeCodeManager.handleNotificationHook`): the "Needs OK" wing and the
/// NEEDS YOU 카드. Everything else in `~/.claude/settings.json` stays as it was.
///
/// Until 2026-11-13 this hook was only ever put there by hand, so a fresh install showed
/// neither for an approval.
enum ClaudeNotificationHooks {
    static let marker = "# ClangNotch Notification"

    /// `types` are the notification kinds the notch acts on; they become the matcher, so
    /// Claude Code runs the hook for those only.
    static func install(in file: URL, port: UInt16, types: [String]) throws {
        let command = "curl -s --connect-timeout 0.2 --max-time 1 -X POST http://127.0.0.1:\(port)/claude-hook -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1 || true \(marker)"
        try AgentSettingsFile.update(file, backup: "clangnotch-notification-bak") { settings in
            var hooks = try AgentSettingsFile.hooks(in: settings)
            var groups = try AgentSettingsFile.groups("Notification", in: hooks)
            var installed = false
            for index in groups.indices {
                var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
                for handler in handlers.indices {
                    guard let current = handlers[handler]["command"] as? String else { continue }
                    if current.hasSuffix(marker) {
                        installed = true
                        if current != command {
                            handlers[handler]["command"] = command
                            groups[index]["hooks"] = handlers
                        }
                    } else if current.contains("/claude-hook") {
                        // A hook set up by hand already posts here: a second one would report
                        // every prompt twice. It is the user's, so it is left as it is.
                        installed = true
                    }
                }
            }
            if !installed {
                groups.append(["matcher": types.joined(separator: "|"), "hooks": [["type": "command", "command": command]]])
            }
            hooks["Notification"] = groups
            settings["hooks"] = hooks
        }
    }
}
