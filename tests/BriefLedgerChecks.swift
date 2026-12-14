import Foundation

@main
struct BriefLedgerChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("clangnotch-brief-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        func fixture(_ name: String, _ lines: String) throws -> URL {
            let file = folder.appendingPathComponent(name + ".jsonl")
            try Data((lines + "\n").utf8).write(to: file)
            return file
        }

        let modified = Date()
        let desktopFile = try fixture("desktop", """
        {"timestamp":"2026-11-26T18:10:52.412Z","type":"session_meta","payload":{"id":"desktop-session","cwd":"/example/desktop","originator":"Codex Desktop","source":"vscode"}}
        {"timestamp":"2026-11-26T18:10:53.001Z","type":"event_msg","payload":{"type":"task_started"}}
        {"timestamp":"2026-11-26T18:11:20.500Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"做完了"}]}}
        {"timestamp":"2026-11-26T18:11:21.000Z","type":"event_msg","payload":{"type":"task_complete"}}
        """)
        let desktop = BriefLedger.readCodex(desktopFile, modified: modified)
        precondition(desktop?.id == "desktop-session")
        precondition(desktop?.cwd == "/example/desktop")
        precondition(desktop?.originator == "Codex Desktop")
        precondition(desktop?.lastText == "做完了")
        precondition(desktop?.codexState == "complete")

        let multipart = try fixture("分段", """
        {"timestamp":"2026-11-26T18:11:20Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"没收尾："},{"type":"output_text","text":"等你登录。"}]}}
        {"timestamp":"2026-11-26T18:11:21Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":""}}
        """)
        let full = "没收尾：等你登录。"
        precondition(BriefLedger.readCodex(multipart, modified: modified)?.lastText == full,
                     "The ledger must read the entire final reply, not just its last block")
        precondition(BriefLedger.nightTurn(multipart, .codex, until: .distantFuture)?.turn.text == full,
                     "A night summary must also retain every text block")

        let earlier = """
        {"timestamp":"2026-11-26T18:11:22Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"继续吗？"}]}}
        {"timestamp":"2026-11-26T18:11:23Z","type":"event_msg","payload":{"type":"task_started"}}
        """
        let aborted = try fixture("aborted", earlier + "\n" + #"{"timestamp":"2026-11-26T18:11:24Z","type":"event_msg","payload":{"type":"turn_aborted"}}"#)
        let stopped = BriefLedger.readCodex(aborted, modified: modified)
        precondition(stopped?.codexState != "started" && stopped?.lastText == "", "An aborted turn is neither running nor asking the previous question")
        let finished = try fixture("finished", earlier + "\n" + #"{"timestamp":"2026-11-26T18:11:24Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"已处理"}}"#)
        precondition(BriefLedger.readCodex(finished, modified: modified)?.lastText == "已处理", "A completion can carry the final answer")
        precondition(BriefLedger.nightTurn(finished, .codex, until: .distantFuture)?.turn.text == "已处理", "Night reads the same final answer")

        for marker in [#"{"thread_source":"guardian_review"}"#, #"{"source":{"subagent":{"other":"guardian"}}}"#] {
            let review = try fixture("internal", """
            {"timestamp":"2026-11-26T18:10:52.412Z","type":"session_meta","payload":\(marker)}
            {"timestamp":"2026-11-26T18:10:53.001Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Approved?"}]}}
            """)
            precondition(BriefLedger.readCodex(review, modified: modified) == nil, "An automatic reviewer is not a task")
            precondition(BriefLedger.nightTurn(review, .codex, until: .distantFuture) == nil, "No overnight approval for a reviewer")
        }
        let real = try fixture("real", """
        {"timestamp":"2026-11-26T18:10:52.412Z","type":"session_meta","payload":{"id":"real","source":"vscode"}}
        {"timestamp":"2026-11-26T18:10:53.001Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Guardian review?"}]}}
        """)
        precondition(BriefLedger.readCodex(real, modified: modified)?.id == "real", "Do not filter real tasks by their text")

        let execFile = try fixture("exec", """
        {"timestamp":"2026-11-26T18:10:52.412Z","type":"session_meta","payload":{"id":"exec-session","cwd":"/example/exec","originator":"codex_exec","cli_version":"0.172.0","source":"exec","thread_source":"user"}}
        {"timestamp":"2026-11-26T18:10:53.001Z","type":"event_msg","payload":{"type":"task_started"}}
        """)
        let exec = BriefLedger.readCodex(execFile, modified: modified)
        precondition(exec?.originator == "codex_exec")
        precondition(BriefLedger.isProgramRun(originator: exec?.originator))
        precondition(exec?.codexState == "started")

        let claudeFile = try fixture("claude", """
        {"type":"user","cwd":"/example/claude","message":{"content":"Check the brief"},"timestamp":"2026-11-26T18:10:53.001Z"}
        {"type":"custom-title","customTitle":"Review the brief"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"The brief is ready."}],"stop_reason":"end_turn"},"timestamp":"2026-11-26T18:11:21.000Z"}
        """)
        let claude = BriefLedger.readClaude(claudeFile, modified: modified)
        precondition(claude?.originator == nil)
        precondition(claude?.title == "Review the brief")
        precondition(claude?.lastText == "The brief is ready.")

        // A large transcript is read at its start and its end only, and its end from the last
        // line back: the results are still those of reading it front to back.
        let pad = #"{"type":"system","content":"\#(String(repeating: "汉", count: 1000))"}"#
        let large = try fixture("large", ([
            #"{"type":"custom-title","customTitle":"Head title"}"#,
            #"{"type":"user","message":{"content":"<command-name>/clear</command-name>"}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]}}"#,
            #"{"type":"user","message":{"content":"Write the weekly report"}}"#,
        ] + Array(repeating: pad, count: 400) + [
            #"{"type":"ai-title","aiTitle":"Tail title"}"#,
            #"{"type":"user","cwd":"/tail/folder","message":{"content":"Go on"},"timestamp":"2026-12-07T10:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Report written."}],"stop_reason":"end_turn"},"timestamp":"2026-12-07T10:01:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}],"stop_reason":null},"timestamp":"not a date"}"#,
            #"{"type":"system","content":"turn done","timestamp":"2026-12-07T10:05:00.000Z"}"#,
        ]).joined(separator: "\n"))
        let largeSize = try large.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        precondition(largeSize > 1_000_000, "The fixture is a large file")
        let read = BriefLedger.readClaude(large, modified: modified)
        precondition(read?.title == "Head title", "A custom title, even only at the start, wins over an AI title")
        precondition(read?.cwd == "/tail/folder", "The folder from the end when the start has none")
        precondition(read?.firstPrompt == "Write the weekly report", "Neither a command nor a tool result is the request")
        precondition(read?.lastRole == "assistant" && read?.lastStop == "end_turn", "The last stop reason holds over a later line without one")
        precondition(read?.lastText == "Report written.", "A tool call has no text to take its place")
        precondition(read?.lastTimestamp == BriefLedger.date("2026-12-07T10:01:00.000Z"), "The last message's time that can be read")
        // The summary after a compaction is stamped with an earlier time than it was written at.
        let compacted = try fixture("compacted", """
        {"type":"user","cwd":"/example","message":{"content":"Keep going"},"timestamp":"2026-12-07T10:00:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Still going."}],"stop_reason":"end_turn"},"timestamp":"2026-12-07T10:30:00.000Z"}
        {"type":"system","subtype":"compact_boundary","timestamp":"2026-12-07T10:31:00.000Z"}
        {"type":"user","isCompactSummary":true,"isVisibleInTranscriptOnly":true,"message":{"content":"This session is being continued"},"timestamp":"2026-12-06T11:00:00.000Z"}
        {"type":"user","isMeta":true,"message":{"content":"[Image: original 2360x1640]"},"timestamp":"2026-12-06T11:05:00.000Z"}
        """)
        let compactedRead = BriefLedger.readClaude(compacted, modified: modified)
        precondition(compactedRead?.lastTimestamp == BriefLedger.date("2026-12-07T10:30:00.000Z"),
                     "A compaction's summary, or the notes after it, don't take the session back to an earlier time")
        precondition(compactedRead?.lastRole == "assistant" && compactedRead?.lastStop == "end_turn",
                     "Compacted while done, it is still done: the summary isn't a question to answer")
        let toolFile = try fixture("tool", """
        {"type":"user","cwd":"/example","message":{"content":"Run it"}}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Running it"}],"stop_reason":"tool_use"}}
        {"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}
        """)
        let tool = BriefLedger.readClaude(toolFile, modified: modified)
        precondition(tool?.lastRole == "tool" && tool?.lastStop == nil && tool?.lastText == "Running it", "A tool result after the answer")
        // Lines are found byte by byte, as splitting the decoded text found them.
        for sample in ["a\n\n汉字🙂\nlast", "\n\nx\n", "", "\n", "é\n\n\n🙂"] {
            precondition(BriefLedger.split(Data(sample.utf8)).map { String(decoding: $0, as: UTF8.self) }
                         == sample.split(separator: "\n").map(String.init), "split: \(sample.debugDescription)")
        }

        precondition(BriefLedger.isProgramRun(originator: "codex_exec"))
        precondition(BriefLedger.isProgramRun(originator: " CODEX_EXEC "))
        precondition(!BriefLedger.isProgramRun(originator: "Codex Desktop"))
        precondition(!BriefLedger.isProgramRun(originator: ""))
        precondition(!BriefLedger.isProgramRun(originator: nil))
        // Antigravity: the id is its folder's name; name and folder come from its database.
        func gemini(_ id: String, _ lines: String) throws -> LedgerEntry? {
            let logs = folder.appendingPathComponent("\(id)/.system_generated/logs")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let file = logs.appendingPathComponent("transcript_full.jsonl")
            try Data((lines + "\n").utf8).write(to: file)
            return BriefLedger.readGemini(file, modified: modified)
        }
        let prompt = #"{"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-11-30T12:44:10Z","content":"<USER_REQUEST>出周报</USER_REQUEST>"}"#
        let call = #"{"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-30T12:44:11Z","content":"","tool_calls":[{"name":"run_command"}]}"#
        let answer = #"{"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-11-30T12:45:00Z","content":"要继续吗？"}"#
        let note = #"{"source":"SYSTEM","type":"SYSTEM_MESSAGE","created_at":"2026-11-30T12:45:01Z","content":"note"}"#
        let done = try gemini("done", [prompt, call, answer, note].joined(separator: "\n"))
        precondition(done?.source == .gemini && done?.id == "done" && done?.firstPrompt == "出周报")
        precondition(done?.lastText == "要继续吗？" && done?.lastRole == "assistant", "A system note after the answer doesn't hide it")
        let next = try gemini("next", [prompt, answer, prompt, call].joined(separator: "\n"))
        precondition(next?.lastRole == "tool" && next?.lastText == "", "An earlier turn's question isn't still waiting")
        let sub = try gemini("sub", #"{"source":"SYSTEM","type":"SYSTEM_MESSAGE","content":"[Message] sender=d6f728dc-523d content=x"}"#)
        precondition(sub == nil, "A subagent's conversation is left out")
        let named = BriefLedger.named([done!, next!, claude!], [["done": .init(title: "自动周报", folder: "/a/b", parent: nil),
                                                                  "next": .init(title: "Sub", folder: nil, parent: "done")]])
        precondition(named.map(\.id) == ["done", "claude"], "One with a parent is a subagent's")
        precondition(named[0].title == "自动周报" && named[0].cwd == "/a/b" && named[1].title == "Review the brief")

        // 夜里处理的事项: a session carried on in the morning, as it stood when the night ended at 07:00.
        let dawn = BriefLedger.date("2026-12-08T07:00:00.000Z")!
        let nightClaude = try fixture("night-claude", """
        {"type":"user","cwd":"/example","message":{"content":"Run the night job"},"timestamp":"2026-12-08T00:50:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Night job done."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:58:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}],"stop_reason":"tool_use"},"timestamp":"2026-12-08T06:59:30.000Z"}
        {"type":"system","content":"turn done"}
        {"type":"user","message":{"content":"Carry on"},"timestamp":"2026-12-08T07:05:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Morning reply."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T07:06:00.000Z"}
        """)
        let claudeNight = BriefLedger.nightTurn(nightClaude, .claude, until: dawn)
        precondition(claudeNight?.key == "claude:night-claude", "Claude's session is named by its file")
        precondition(claudeNight?.turn == NightTurn(when: BriefLedger.date("2026-12-08T06:59:30.000Z")!, text: "Night job done."),
                     "The morning is passed over: the last line by then, and the last answer by then")
        let morningOnly = try fixture("morning-claude", """
        {"type":"user","cwd":"/example","message":{"content":"Good morning"},"timestamp":"2026-12-08T07:10:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Hi."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T07:11:00.000Z"}
        """)
        precondition(BriefLedger.nightTurn(morningOnly, .claude, until: dawn) == nil, "A session begun in the morning had no night")

        let nightCodex = try fixture("night-codex", """
        {"timestamp":"2026-12-08T01:00:00.000Z","type":"session_meta","payload":{"id":"codex-night","cwd":"/example","originator":"Codex Desktop"}}
        {"timestamp":"2026-12-08T05:00:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"夜里跑完了"}]}}
        {"timestamp":"2026-12-08T05:00:01.000Z","type":"event_msg","payload":{"type":"task_complete"}}
        {"timestamp":"2026-12-08T07:30:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"早上又改了"}]}}
        """)
        let codexNight = BriefLedger.nightTurn(nightCodex, .codex, until: dawn)
        precondition(codexNight?.key == "codex:codex-night", "Codex's session is named by its own id")
        precondition(codexNight?.turn == NightTurn(when: BriefLedger.date("2026-12-08T05:00:01.000Z")!, text: "夜里跑完了"))

        let geminiLogs = folder.appendingPathComponent("gem-night/.system_generated/logs")
        try FileManager.default.createDirectory(at: geminiLogs, withIntermediateDirectories: true)
        let geminiFile = geminiLogs.appendingPathComponent("transcript_full.jsonl")
        try Data(([
            #"{"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-12-08T02:00:00Z","content":"<USER_REQUEST>整理</USER_REQUEST>"}"#,
            #"{"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-08T02:10:00Z","content":"整理好了。"}"#,
            #"{"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-08T08:00:00Z","content":"又整理了一遍。"}"#,
        ].joined(separator: "\n") + "\n").utf8).write(to: geminiFile)
        let geminiNight = BriefLedger.nightTurn(geminiFile, .gemini, until: dawn)
        precondition(geminiNight?.key == "gemini:gem-night" && geminiNight?.turn.text == "整理好了。", "Antigravity's, by its folder")

        // A morning longer than the usual tail: read further back for the night.
        let busy = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"\#(String(repeating: "x", count: 1000))"}}],"stop_reason":"tool_use"},"timestamp":"2026-12-08T07:30:00.000Z"}"#
        let longMorning = try fixture("long-morning", ([
            #"{"type":"user","cwd":"/example","message":{"content":"Night work"},"timestamp":"2026-12-08T01:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done before dawn."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:00:00.000Z"}"#,
        ] + Array(repeating: busy, count: 1200)).joined(separator: "\n"))
        let longSize = try longMorning.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        precondition(longSize > 1_000_000, "The morning is longer than the head and tail read")
        precondition(BriefLedger.nightTurn(longMorning, .claude, until: dawn)?.turn.text == "Done before dawn.",
                     "The night is found behind a long morning")

        // A morning of more than 8 MB, as a morning's work wrote 92 MB after a night, with a line of
        // megabytes just before dawn and a last line still being written.
        let screenshot = #"{"type":"user","message":{"content":[{"type":"tool_result","content":"\#(String(repeating: "y", count: 3_000_000))"}]},"timestamp":"2026-12-08T06:30:00.000Z"}"#
        let heavy = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"\#(String(repeating: "x", count: 100_000))"}}],"stop_reason":"tool_use"},"timestamp":"2026-12-08T07:30:00.000Z"}"#
        let longerMorning = folder.appendingPathComponent("longer-morning.jsonl")
        try Data(([
            #"{"type":"user","cwd":"/example","message":{"content":"Night work"},"timestamp":"2026-12-08T01:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done before dawn."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:00:00.000Z"}"#,
            screenshot,
        ] + Array(repeating: heavy, count: 100) + [#"{"type":"user","message":{"content":"still writ"#]).joined(separator: "\n").utf8)
            .write(to: longerMorning)
        let longerSize = try longerMorning.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        precondition(longerSize > 12_000_000, "The morning is longer than 8 MB")
        precondition(BriefLedger.nightTurn(longerMorning, .claude, until: dawn)?.turn
                        == NightTurn(when: BriefLedger.date("2026-12-08T06:30:00.000Z")!, text: "Done before dawn."),
                     "The night is found behind a morning of any length")

        // Lines of megabytes on both sides of dawn: the halving stops inside the morning's first,
        // which still begins the morning.
        func toolResult(_ time: String) -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","content":"\#(String(repeating: "z", count: 3_000_000))"}]},"timestamp":"\#(time)"}"#
        }
        let heavyDawn = folder.appendingPathComponent("heavy-dawn.jsonl")
        try Data((([
            #"{"type":"user","cwd":"/example","message":{"content":"Night work"},"timestamp":"2026-12-08T01:00:00.000Z"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done before dawn."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:00:00.000Z"}"#,
            toolResult("2026-12-08T06:10:00.000Z"),
            toolResult("2026-12-08T06:20:00.000Z"),
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}],"stop_reason":"tool_use"},"timestamp":"2026-12-08T06:30:00.000Z"}"#,
            toolResult("2026-12-08T07:10:00.000Z"),
        ] + Array(repeating: heavy, count: 20)).joined(separator: "\n") + "\n").utf8).write(to: heavyDawn)
        precondition(BriefLedger.nightTurn(heavyDawn, .claude, until: dawn)?.turn
                        == NightTurn(when: BriefLedger.date("2026-12-08T06:30:00.000Z")!, text: "Done before dawn."),
                     "The morning begins where its first line does, megabytes long as it may be")

        // The last line written whole, its newline not yet, after a long line without a time.
        let noNewline = folder.appendingPathComponent("no-newline.jsonl")
        try Data([
            #"{"type":"user","cwd":"/example","message":{"content":"Night work"},"timestamp":"2026-12-08T01:00:00.000Z"}"#,
            #"{"type":"system","content":"\#(String(repeating: "s", count: 300_000))"}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Done before dawn."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:00:00.000Z"}"#,
        ].joined(separator: "\n").utf8).write(to: noNewline)
        precondition(BriefLedger.nightTurn(noNewline, .claude, until: dawn)?.turn
                        == NightTurn(when: BriefLedger.date("2026-12-08T06:00:00.000Z")!, text: "Done before dawn."),
                     "A last line with no newline after it counts")

        // Compacted first thing in the morning: the summary and the note after it, stamped before
        // the night ended, are not its last lines.
        let compactedMorning = try fixture("compacted-morning", """
        {"type":"user","cwd":"/example","message":{"content":"Night work"},"timestamp":"2026-12-08T01:00:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Done before dawn."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T06:00:00.000Z"}
        {"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]},"timestamp":"2026-12-08T06:30:00.000Z"}
        {"type":"system","subtype":"compact_boundary","timestamp":"2026-12-08T07:20:00.000Z"}
        {"type":"user","isCompactSummary":true,"message":{"content":"This session is being continued"},"timestamp":"2026-12-07T20:00:00.000Z"}
        {"type":"user","isMeta":true,"message":{"content":"[Image: original 2360x1640]"},"timestamp":"2026-12-07T20:05:00.000Z"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Morning reply."}],"stop_reason":"end_turn"},"timestamp":"2026-12-08T07:40:00.000Z"}
        """)
        precondition(BriefLedger.nightTurn(compactedMorning, .claude, until: dawn)?.turn
                        == NightTurn(when: BriefLedger.date("2026-12-08T06:30:00.000Z")!, text: "Done before dawn."),
                     "A summary, and a note after it, written in the morning with earlier times are passed over")

        print("PASS: brief ledger transcripts, large ones read at both ends, Antigravity's included, and Codex program-run detection")
        print("PASS: a session carried on in the morning, as it stood when the night ended, however long the morning, for Claude, Codex and Antigravity")
    }
}
