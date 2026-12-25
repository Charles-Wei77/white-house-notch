import Foundation

/// The `Stop` hook that lets the 다음 단계 드롭다운 answer the Claude app's next-step box
/// (설정 › 실험 기능). It runs in the background after the turn has ended (`asyncRewake`)
/// and waits on the notch, which is how the notch knows the box can be answered now.
///
/// The answer itself never goes back through the hook: Claude Code shows a hook's output to
/// Claude as a system reminder, not as the user's message, so Claude can't take it as the
/// user's answer or approval. The answer is typed into the session's composer in the app
/// (`ComposerSender`). The command throws away whatever comes back and always exits 0, so the
/// hook can't wake a session with text.
enum NextStepHooks {
    static let marker = "# ClangNotch next step"

    /// Ends quietly when the notch lets it go, when it times out, or when ClangNotch isn't running.
    static func command(port: UInt16, maxTime: Int) -> String {
        "curl -s --connect-timeout 0.2 --max-time \(maxTime) -X POST http://127.0.0.1:\(port)/next-step-hook -H 'Content-Type: application/json' --data-binary @- >/dev/null 2>&1; exit 0 \(marker)"
    }

    /// Adds the hook, or with `enabled` false takes it out. Everything else in the file
    /// stays as it was.
    static func sync(in file: URL, port: UInt16, maxTime: Int, enabled: Bool) throws {
        try AgentSettingsFile.update(file, backup: "clangnotch-nextstep-bak") { settings in
            var hooks = try AgentSettingsFile.hooks(in: settings)
            let before = try AgentSettingsFile.groups("Stop", in: hooks)
            // Without ours, and without a group ours leaves empty.
            var groups = before.compactMap { group -> [String: Any]? in
                let handlers = group["hooks"] as? [[String: Any]] ?? []
                let others = handlers.filter { ($0["command"] as? String)?.hasSuffix(marker) != true }
                guard others.count != handlers.count else { return group }
                var group = group
                group["hooks"] = others
                return others.isEmpty ? nil : group
            }
            if enabled {
                groups.append(["hooks": [[
                    "type": "command", "command": command(port: port, maxTime: maxTime),
                    "asyncRewake": true, "timeout": maxTime + 5,
                ] as [String: Any]]])
            }
            guard !NSArray(array: groups).isEqual(to: before) else { return }
            hooks["Stop"] = groups.isEmpty ? nil : groups
            settings["hooks"] = hooks.isEmpty ? nil : hooks
        }
    }
}
