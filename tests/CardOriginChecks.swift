import Foundation

/// 打开对话 has to land on the conversation that sent the card, or not show at all. The hub
/// doesn't say which one it was, so it's read from the transcripts.
@main
struct CardOriginChecks {
    /// The one desktop session the stand-in resolver says the app still has.
    static let openSession = "local_11099098-0a31-4bce-8325-5e64ef479826"

    static func main() throws {
        // A card that says where it came from is taken at its word, and only at that.
        let archived = "local_22222222-0a31-4bce-8325-5e64ef479826"
        precondition(CardOrigin.session(inAbout: "背景：本周有两项依赖更新。\n\(CardOrigin.marker)\(openSession)\n选第一项就升级。") == openSession,
                     "The sender's line is found among the rest of the note")
        precondition(CardOrigin.session(inAbout: "  \(CardOrigin.marker) \(openSession)  ") == openSession, "Spaces around it don't matter")
        for bad in ["local_abc", "local_", "../../etc", "\(openSession)&x=1", "https://example.com", "remote_\(openSession.dropFirst(6))"] {
            precondition(CardOrigin.session(inAbout: "\(CardOrigin.marker)\(bad)") == nil,
                         "Only the app's own kind of id becomes a link, not \(bad)")
        }
        precondition(CardOrigin.session(inAbout: nil) == nil && CardOrigin.session(inAbout: "没有这一行") == nil, "No line, no session")
        precondition(CardOrigin.link(title: "任意", createdAt: nil, about: "\(CardOrigin.marker)\(openSession)")?.absoluteString
                     == "claude://code/continue?session=\(openSession)", "The card opens the very session it names")
        precondition(CardOrigin.link(title: "任意", createdAt: nil, about: "\(CardOrigin.marker)\(archived)") == nil,
                     "A session the app no longer has shows no button")
        precondition(CardOrigin.link(title: "任意", createdAt: nil, about: "没有这一行") == nil,
                     "Without the line it is looked for in the transcripts, as before")

        let projects = FileManager.default.temporaryDirectory.appendingPathComponent("card-origin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: projects) }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let created = Date()

        func write(_ path: String, _ conversation: String, secondsBefore: TimeInterval, command: String,
                   type: String = "assistant") throws {
            let record: [String: Any] = [
                "type": type, "sessionId": conversation,
                "timestamp": iso.string(from: created.addingTimeInterval(-secondsBefore)),
                "message": ["content": [["type": "tool_use", "name": "Bash", "input": ["command": command]]]],
            ]
            let file = projects.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var text = #"{"type":"user","message":{"content":"before"}}"# + "\n"
            text += String(decoding: try JSONSerialization.data(withJSONObject: record), as: UTF8.self) + "\n"
            text += #"{"type":"user","message":{"content":"agent-autoloop ask 本周先升哪个依赖？"}}"#
            try Data(text.utf8).write(to: file)
        }
        func ask(_ title: String) -> String {
            "~/.local/bin/agent-autoloop ask --task '依赖更新' <<'JSON'\n{\"title\":\"\(title)\"}\nJSON"
        }
        func origins(_ title: String) -> [String] {
            CardOrigin.conversations(title: title, created: created, in: projects)
        }

        try write("a/sender.jsonl", "sender", secondsBefore: 0.3, command: ask("本周先升哪个依赖？"))
        try write("a/status.jsonl", "status", secondsBefore: 0.2,
                  command: "agent-autoloop status --json | grep '本周先升哪个依赖？'")
        precondition(origins("本周先升哪个依赖？") == ["sender"],
                     "Only the command that sends the card counts, not one that reads it or text that quotes it")

        // Cards #13 and #15: a hub round's card during another conversation's long command.
        try write("b/waiting.jsonl", "waiting", secondsBefore: 80, command: ask("试跑 2：按建议入库吗") + "\nsleep 90")
        precondition(origins("试跑 2 的笔记还没入库").isEmpty,
                     "A card sent while another conversation's ask runs isn't that conversation's: match the title, not just the time")
        precondition(origins("试跑 2：按建议入库吗") == ["waiting"], "One command may take a while to send its card")

        try write("c/old.jsonl", "old", secondsBefore: 3600, command: ask("每周都问的事"))
        try write("c/later.jsonl", "later", secondsBefore: -60, command: ask("每周都问的事"))
        precondition(origins("每周都问的事").isEmpty, "Last week's ask, or one repeated after the card, didn't send this card")

        try write("d/quoted.jsonl", "quoted", secondsBefore: 1, command: ask(#"选 \"甲\" 还是 '\''乙'\''"#))
        precondition(origins(#"选 "甲" 还是 '乙'"#) == ["quoted"], "Quoting in the shell or in JSON doesn't hide the title")

        try write("e/parent/subagents/agent-1.jsonl", "parent", secondsBefore: 1, command: ask("子任务问的"))
        precondition(origins("子任务问的") == ["parent"], "A subagent's card opens the conversation it works for")

        precondition(origins("").isEmpty && origins("没人发过").isEmpty, "No sender, no conversation")
        print("CardOriginChecks: all passed")
    }
}
