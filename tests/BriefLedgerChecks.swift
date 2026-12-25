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
        let failedBefore = #"{"timestamp":"2026-11-26T18:11:20Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"x"}}}"#
        let aborted = try fixture("aborted", failedBefore + "\n" + earlier + "\n" + #"{"timestamp":"2026-11-26T18:11:24Z","type":"event_msg","payload":{"type":"turn_aborted"}}"#)
        let stopped = BriefLedger.readCodex(aborted, modified: modified)
        precondition(stopped?.codexState != "started" && stopped?.lastText == "", "An aborted turn is neither running nor asking the previous question")
        precondition(stopped?.ended == nil, "...nor broken off")
        let halfWay = try BriefLedger.readCodex(fixture("half", earlier), modified: modified)
        precondition(halfWay?.ended?.brokeOff == true && halfWay?.ended?.at == halfWay?.lastTimestamp, "Nothing ends it")
        let errs = try BriefLedger.readCodex(fixture("errs", earlier + "\n" + #"{"timestamp":"2026-11-26T18:11:24Z","type":"event_msg","payload":{"type":"task_complete","error":{"message":"x"}}}"#), modified: modified)
        precondition(errs?.ended?.failed == true, "An error ended it")
        let filler = #"{"timestamp":"2026-11-26T18:11:24Z","type":"world_state","payload":{"state":"\#(String(repeating: "x", count: 1_100_000))"}}"#
        let longTurn = try BriefLedger.readCodex(fixture("long-turn", [earlier, filler, filler,
            #"{"timestamp":"2026-11-26T18:20:00Z","type":"response_item","payload":{"type":"function_call","call_id":"c","name":"exec_command"}}"#].joined(separator: "\n")), modified: modified)
        precondition(longTurn?.ended?.brokeOff == true, "Its start is further back than what is read of it")
        let finished = try fixture("finished", earlier + "\n" + #"{"timestamp":"2026-11-26T18:11:24Z","type":"event_msg","payload":{"type":"task_complete","last_agent_message":"已处理"}}"#)
        precondition(BriefLedger.readCodex(finished, modified: modified)?.lastText == "已处理", "A completion can carry the final answer")
        precondition(BriefLedger.readCodex(finished, modified: modified)?.ended?.stoppedShort == false)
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
        precondition(exec?.isProgram == true && exec?.mayAsk == false, "It reports to the program that ran it")
        let printed = try BriefLedger.readClaude(fixture("printed", """
        {"type":"user","turnOrigin":"sdk","message":{"content":"Check the links"}}
        {"type":"assistant","message":{"content":[{"type":"text","text":"Fix them now?"}],"stop_reason":"end_turn"}}
        """), modified: modified)
        precondition(printed?.isProgram == true && printed?.mayAsk == false, "So does claude -p")

        // How a turn ended: also below a hundred lines of bookkeeping. `made`: when its file was.
        func read(_ last: [String], of origin: String, made: String, in project: String = "") throws -> LedgerEntry? {
            // Not written over: the URL would go on giving the dates of the file before.
            let file = try fixture(project + UUID().uuidString, ([
                #"{"type":"user","turnOrigin":"\#(origin)","message":{"role":"user","content":"每日巡检"},"timestamp":"2026-11-26T18:10:53.001Z"}"#,
                #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"先看昨天的。"}],"stop_reason":"tool_use"},"timestamp":"2026-11-26T18:10:55.000Z"}"#,
            ] + last + Array(repeating: #"{"type":"agent-name","agentName":"巡检"}"#, count: 100)).joined(separator: "\n"))
            try FileManager.default.setAttributes([.creationDate: BriefLedger.date(made)!], ofItemAtPath: file.path)
            return BriefLedger.readClaude(file, modified: modified)
        }
        func run(_ last: String..., of origin: String = "scheduled", made: String = "2026-11-26T18:10:53.900Z", in project: String = "") throws -> TurnEnd? {
            let entry = try read(last, of: origin, made: made, in: project)
            precondition(entry?.goneOnWith == false)
            return entry?.ended
        }
        let runs = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"Bash"}],"stop_reason":"tool_use"},"timestamp":"2026-11-26T18:11:00.000Z"}"#
        let reports = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"都正常。"}],"stop_reason":"end_turn"},"timestamp":"2026-11-26T18:11:00.000Z"}"#
        let fails = #"{"type":"assistant","isApiErrorMessage":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"API Error: 529"}],"stop_reason":"stop_sequence"},"timestamp":"2026-11-26T18:11:00.000Z"}"#
        let stops = #"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"timestamp":"2026-11-26T18:11:00.000Z"}"#
        let cut = try run(runs), reported = try run(reports), failed = try run(fails), stoppedByHand = try run(stops)
        precondition(cut?.brokeOff == true && failed?.failed == true, "Cut in the middle; stopped on an error")
        precondition(reported?.stoppedShort == false && stoppedByHand == nil, "Reported; stopped by the user")
        let own = try run(runs, of: "human"), copied = try run(runs, of: "human", made: "2026-11-26T19:00:00.000Z")
        precondition(own?.brokeOff == true && copied == nil, "The user's own too, but not the turn a side chat was opened in")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("ssh-1"), withIntermediateDirectories: true)
        let overThere = try run(runs, of: "human", in: "ssh-1/"), reportedThere = try run(reports, of: "human", in: "ssh-1/")
        precondition(overThere == nil && reportedThere?.stoppedShort == false, "A copy of one on an SSH host may be at work over there")
        let asksMore = #"{"type":"user","turnOrigin":"human","message":{"role":"user","content":"再查一项"},"timestamp":"2026-11-26T19:10:00.000Z"}"#
        let goneOn = try read([reports, asksMore, runs], of: "scheduled", made: "2026-11-26T18:10:53.900Z")
        precondition(goneOn?.goneOnWith == true && goneOn?.ended?.brokeOff == true, "What the user went on with in it doesn't tell how the run itself ended")
        let output = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\#(String(repeating: "x", count: 1_000_000))"}]},"timestamp":"2026-11-26T19:20:00.000Z"}"#
        let goneOnFar = try read([reports, asksMore, output, runs], of: "scheduled", made: "2026-11-26T18:10:53.900Z")
        precondition(goneOnFar?.goneOnWith == true && goneOnFar?.ended?.brokeOff == true, "Nor when their message lies a megabyte before its end")
        let toldToGoOn = try read([runs, asksMore, runs], of: "scheduled", made: "2026-11-26T18:10:53.900Z")
        precondition(toldToGoOn?.goneOnWith == false && toldToGoOn?.ended?.brokeOff == true, "Cut, told to go on and cut again, it has delivered nothing")
        // Behind the last message of a turn cut in the middle: what looks like one, by the dozen or by the megabyte.
        let sent = #"{"type":"api-request-blob","message":{"role":"user","content":"每日巡检"}}"#
        let record = #"{"type":"attachment","attachment":{"type":"prompt_snapshot","text":"\#(String(repeating: "x", count: 1_000_000))"}}"#
        for behind in [Array(repeating: sent, count: 12), [record, record], [record, sent, record, sent]] {
            let buried = try read([runs] + behind, of: "human", made: "2026-11-26T18:10:53.900Z")
            precondition(buried?.ended?.brokeOff == true && buried?.lastText == "先看昨天的。", "Read back to it")
        }
        // The app's own note stands before their words; cut before Claude's first, that is all there is of it.
        let noted = try BriefLedger.readClaude(fixture("noted", """
        {"type":"user","turnOrigin":"human","message":{"role":"user","content":[{"type":"text","text":"<system-reminder>x</system-reminder>"},{"type":"text","text":"看看这个文件夹"}]},"timestamp":"2026-11-26T18:11:00.000Z"}
        """), modified: modified)
        precondition(noted?.firstPrompt == "看看这个文件夹" && noted?.lastText == "", "Named by their words")
        let justNow = modified.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let silent = try BriefLedger.readClaude(fixture("silent", """
        {"type":"user","turnOrigin":"scheduled","message":{"role":"user","content":"<scheduled-task name=\\"x\\">每日巡检</scheduled-task>"},"timestamp":"\(justNow)"}
        {"type":"custom-title","customTitle":"每日巡检"}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"Bash"}],"stop_reason":"tool_use"},"timestamp":"\(justNow)"}
        """), modified: modified)
        precondition(silent?.title == "每日巡检" && silent?.lastText == "" && silent?.ended?.brokeOff == true,
                     "Cut before its first word, it is still that task's latest run")

        let claudeFile = try fixture("claude", """
        {"type":"user","cwd":"/example/claude","message":{"content":"Check the brief"},"timestamp":"2026-11-26T18:10:53.001Z"}
        {"type":"custom-title","customTitle":"Review the brief"}
        {"type":"assistant","message":{"content":[{"type":"text","text":"The brief is ready."}],"stop_reason":"end_turn"},"timestamp":"2026-11-26T18:11:21.000Z"}
        """)
        let claude = BriefLedger.readClaude(claudeFile, modified: modified)
        precondition(claude?.originator == nil)
        precondition(claude?.isProgram == false && claude?.mayAsk == true, "The user's own")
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
        // What stands behind a reply without answering it: it goes on waiting, as its row does.
        let waits = #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"没收尾：等你定颜色。"}],"stop_reason":"end_turn"},"timestamp":"2026-12-07T10:30:00.000Z"}"#
        let model = #"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"},"timestamp":"2026-12-07T10:40:00.000Z"}"#
        let taskNote = #"{"type":"user","queueTranscriptOnly":true,"message":{"role":"user","content":"<task-notification>x</task-notification>"},"timestamp":"2026-12-07T10:41:00.000Z"}"#
        let silence = #"{"type":"assistant","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"No response requested."}],"stop_reason":"stop_sequence"},"timestamp":"2026-12-07T10:42:00.000Z"}"#
        let theirs = #"{"type":"user","message":{"role":"user","content":"绿色"},"timestamp":"2026-12-07T10:43:00.000Z"}"#
        for behind in [[model], [taskNote, silence], [model, taskNote, silence]] {
            let still = try BriefLedger.readClaude(fixture("behind", ([waits] + behind).joined(separator: "\n")), modified: modified)
            precondition(still?.mayAsk == true && still?.lastStop == "end_turn" && still?.lastText == "没收尾：等你定颜色。", "Not at work, and still asking")
        }
        let told = try BriefLedger.readClaude(fixture("told", [waits, theirs, silence].joined(separator: "\n")), modified: modified)
        precondition(told?.mayAsk == false && told?.lastStop == "end_turn", "Answered by the user, whether or not Claude said anything to it")
        // The box its last turn ended with stands until the user says something, a picture alone too;
        // a Stop hook that sends Claude back to work says nothing for them.
        let closed = #"{"type":"assistant","message":{"role":"assistant","id":"a","content":[{"type":"text","text":"收尾了：都改好了。"}],"stop_reason":"end_turn"},"timestamp":"2026-12-07T10:30:00.000Z"}"#
        let offers = #"{"type":"assistant","message":{"role":"assistant","id":"b","content":[{"type":"tool_use","id":"box","name":"mcp__ccd_turn__wrap_up","input":{"ask":"先做哪个？","actions":[{"label":"甲","line":"做甲"},{"label":"乙","line":"做乙"}]}}],"stop_reason":"tool_use"},"timestamp":"2026-12-07T10:44:00.000Z"}"#
        func says(_ text: String, id: String) -> String {
            #"{"type":"assistant","message":{"role":"assistant","id":"\#(id)","content":[\#(text.isEmpty ? "" : #"{"type":"text","text":"\#(text)"}"#)],"stop_reason":"end_turn"},"timestamp":"2026-12-07T10:45:00.000Z"}"#
        }
        let picture = #"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{}}]},"timestamp":"2026-12-07T10:46:00.000Z"}"#
        let sentOn = #"{"type":"user","isMeta":true,"message":{"role":"user","content":"Stop hook feedback:\n[guard.py]: again"},"timestamp":"2026-12-07T10:46:00.000Z"}"#
        func boxed(_ lines: String...) throws -> LedgerEntry? {
            try BriefLedger.readClaude(fixture("boxed", lines.joined(separator: "\n")), modified: modified)
        }
        let wordless = try boxed(closed, theirs, offers, says("", id: "c"))
        precondition(wordless?.box?.id == "box" && wordless?.lastText == "收尾了：都改好了。" && wordless?.closing == "",
                     "收尾了 was said of the turn before: this one ended on a question, without a word")
        let worded = try boxed(theirs, offers, says("改好了。", id: "c"))
        precondition(worded?.box?.id == "box" && worded?.closing == "改好了。", "Its own words")
        let shown = try boxed(offers, says("改好了。", id: "c"), picture)
        precondition(shown?.box == nil, "Answered with a picture")
        let goal = #"{"type":"user","turnOrigin":"human","message":{"role":"user","content":"<command-name>/goal</command-name>\n<command-args>x</command-args>"},"timestamp":"2026-12-07T10:46:00.000Z"}"#
        let set = try boxed(offers, says("改好了。", id: "c"), goal)
        precondition(set?.box == nil && set?.lastRole == "user", "/goal with words begins a turn")
        let again = try boxed(offers, says("Done.", id: "c"), sentOn, says("改好了。", id: "d"))
        precondition(again?.box?.id == "box", "Sent on, it is the same turn")
        let woken = try boxed(offers, says("Done.", id: "c"), says("醒了一次。", id: "d"))
        precondition(woken?.box == nil, "Another turn passed it over")
        // A chat, no tool used, and the same reply after work: found from the start of a file whose middle isn't read.
        let asks = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Which one do you like?"}],"stop_reason":"end_turn"}}"#
        let ran = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash"}],"stop_reason":"tool_use"}}"#
        let long = Array(repeating: pad, count: 400)
        let chat = try BriefLedger.readClaude(fixture("chat", (long + [asks]).joined(separator: "\n")), modified: modified)
        let worked = try BriefLedger.readClaude(fixture("worked", (Array(long.prefix(80)) + [ran] + long + [asks]).joined(separator: "\n")), modified: modified)
        precondition(chat?.lastText == "Which one do you like?" && chat?.isChat == true, "A chat")
        precondition(worked?.lastText == "Which one do you like?" && worked?.isChat == false, "A call out of the parts that are read")
        precondition(claude?.isChat == false, "Not looked up for a reply without a question")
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
        let answer = #"{"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-30T12:45:00Z","content":"要继续吗？"}"#
        let note = #"{"source":"SYSTEM","type":"SYSTEM_MESSAGE","created_at":"2026-11-30T12:45:01Z","content":"note"}"#
        let done = try gemini("done", [prompt, call, answer, note].joined(separator: "\n"))
        precondition(done?.source == .gemini && done?.id == "done" && done?.firstPrompt == "出周报")
        precondition(done?.lastText == "要继续吗？" && done?.lastRole == "assistant", "A system note after the answer doesn't hide it")
        precondition(done?.isChat == false, "It ran a command")
        let talked = try gemini("chat", [prompt, answer].joined(separator: "\n"))
        precondition(talked?.isChat == true, "No tool called")
        let next = try gemini("next", [prompt, answer, prompt, call].joined(separator: "\n"))
        precondition(next?.lastRole == "tool" && next?.lastText == "", "An earlier turn's question isn't still waiting")
        let halfSaid = try gemini("half", [prompt, answer.replacingOccurrences(of: "DONE", with: "CANCELED")].joined(separator: "\n"))
        precondition(halfSaid?.lastText == "" && halfSaid?.mayAsk == false, "The words it had when it was stopped are no question")
        let sub = try gemini("sub", #"{"source":"SYSTEM","type":"SYSTEM_MESSAGE","content":"[Message] sender=d6f728dc-523d content=x"}"#)
        precondition(sub == nil, "A subagent's conversation is left out")
        let named = BriefLedger.named([done!, next!, claude!], [["done": .init(title: "自动周报", folder: "/a/b", parent: nil),
                                                                  "next": .init(title: "Sub", folder: nil, parent: "done")]])
        precondition(named.map(\.id) == ["done", "claude"], "One with a parent is a subagent's")
        precondition(named[0].title == "自动周报" && named[0].cwd == "/a/b" && named[1].title == "Review the brief")
        let printing = BriefLedger.named([done!], [["done": .init(title: "审一遍", folder: nil, parent: nil, isProgram: true)]])
        precondition(named[0].mayAsk && !printing[0].mayAsk, "agy -p reports to the program that ran it")
        func ended(_ entry: LedgerEntry?, _ run: GeminiSummaries.Run?) -> TurnEnd? {
            BriefLedger.named([entry!], [[entry!.id: .init(title: "x", folder: nil, parent: nil, run: run)]])[0].ended
        }
        precondition(ended(next, .cut)?.brokeOff == true && ended(next, .going)?.brokeOff == true && ended(next, .failed)?.failed == true,
                     "Cut, killed, stopped on an error, by its app's own record")
        precondition(ended(next, .over) == nil && ended(next, nil) == nil, "Stopped by the user; not known")
        precondition(ended(talked, .cut)?.stoppedShort == false && ended(done, .cut)?.brokeOff == true, "Answered; woken after its answer and cut")
        let twice = BriefLedger.named([next!], [["next": .init(title: "x")], ["next": .init(title: "x", run: .cut)]])
        precondition(twice[0].ended?.brokeOff == true, "Listed by agy as well, without a record: the app's own says")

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
        {"timestamp":"2026-12-08T05:00:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"夜里跑完了"}]}}
        {"timestamp":"2026-12-08T05:00:01.000Z","type":"event_msg","payload":{"type":"task_complete"}}
        {"timestamp":"2026-12-08T07:30:00.000Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"早上又改了"}]}}
        """)
        let codexNight = BriefLedger.nightTurn(nightCodex, .codex, until: dawn)
        precondition(codexNight?.key == "codex:codex-night", "Codex's session is named by its own id")
        precondition(codexNight?.turn == NightTurn(when: BriefLedger.date("2026-12-08T05:00:01.000Z")!, text: "夜里跑完了"))

        let geminiLogs = folder.appendingPathComponent("gem-night/.system_generated/logs")
        try FileManager.default.createDirectory(at: geminiLogs, withIntermediateDirectories: true)
        let geminiFile = geminiLogs.appendingPathComponent("transcript_full.jsonl")
        try Data(([
            #"{"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-12-08T02:00:00Z","content":"<USER_REQUEST>整理</USER_REQUEST>"}"#,
            #"{"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-08T02:10:00Z","content":"整理好了。"}"#,
            #"{"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-08T08:00:00Z","content":"又整理了一遍。"}"#,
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
