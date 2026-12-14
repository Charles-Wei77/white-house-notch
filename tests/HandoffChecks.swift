import Foundation

/// A matter handed to another agent shows under the session that handed it over, as one line
/// that says whose move it is.
@main
struct HandoffChecks {
    static func main() throws {
        func record(_ id: String, to: String = "codex", verb: String = "写", what: String = "内阁里藏起后台跑的会话",
                    conversation: String = "conv-1", place: String = "", _ events: [(String, String, String)]) -> Data {
            let json: [String: Any] = [
                "id": id, "to": to, "verb": verb, "what": what, "session": "local_x", "conversation": conversation, "cwd": "/repo",
                "where": place, "events": events.map { ["at": "2026-11-30T\($0.0):00-05:00", "stage": $0.1, "note": $0.2] },
            ]
            return try! JSONSerialization.data(withJSONObject: json)
        }
        func handoff(_ id: String, to: String = "codex", verb: String = "写", what: String = "内阁里藏起后台跑的会话",
                     conversation: String = "conv-1", place: String = "", _ events: [(String, String, String)]) -> Handoff {
            HandoffLedger.parse(record(id, to: to, verb: verb, what: what, conversation: conversation, place: place, events))!
        }
        let now = ISO8601DateFormatter().date(from: "2026-11-30T15:00:00-05:00")!
        func lines(_ handoffs: [Handoff], answer: GeminiAnswer = .none) -> [String: [HandoffLine]] {
            HandoffLedger.lines(handoffs, now: now) { _ in answer }
        }
        func only(_ handoffs: [Handoff], answer: GeminiAnswer = .none) -> HandoffLine {
            let all = lines(handoffs, answer: answer)["conv-1"] ?? []
            precondition(all.count == 1, "One matter, one line (\(all.count))")
            return all[0]
        }

        // Reading a record.
        let sent = handoff("a", [("14:33", "sent", "")])
        precondition(sent.to == .codex && sent.verb == "写" && sent.conversation == "conv-1" && sent.stage == .sent)
        precondition(HandoffLedger.parse(Data("{}".utf8)) == nil
                     && HandoffLedger.parse(record("b", to: "someone", [("14:33", "sent", "")])) == nil
                     && HandoffLedger.parse(record("c", conversation: "", [("14:33", "sent", "")])) == nil
                     && HandoffLedger.parse(record("d", [("14:33", "returned", "")])) == nil,
                     "A record without an agent the notch knows, a session to hang it under, or its sending isn't a hand-off")

        // Whose move it is.
        precondition(only([sent]).label == "在做" && only([sent]).tone == .going, "Given out: Codex is at it")
        let back = handoff("a", [("14:33", "sent", ""), ("14:41", "returned", "改了 2 个文件")])
        precondition(only([back]).label == "验收中" && only([back]).tone == .agent, "Handed back: Claude is checking it, not the user")
        let done = handoff("a", [("14:33", "sent", ""), ("14:41", "returned", "改了 2 个文件"), ("14:44", "accepted", "16 项检查通过")])
        precondition(only([done]).label == "办结" && only([done]).tone == .done)
        precondition(only([handoff("a", [("14:33", "sent", ""), ("14:35", "failed", "退出码 1")])]).label == "没干完")

        let paste = handoff("g", to: "gemini", verb: "出方案", what: "白宫刘海智能化升级", [("08:47", "sent", "")])
        precondition(only([paste]).label == "等你粘贴" && only([paste]).tone == .you, "Nothing written yet: only the user can paste it in")
        precondition(only([paste], answer: .writing).label == "在写" && only([paste], answer: .writing).tone == .going)
        precondition(only([paste], answer: .finished).label == "待核实" && only([paste], answer: .finished).tone == .agent,
                     "Gemini is done when its file says so, before any script hears of it")
        let merged = handoff("g", to: "gemini", verb: "出方案", what: "白宫刘海智能化升级",
                             [("08:47", "sent", ""), ("09:00", "returned", ""), ("09:20", "accepted", "")])
        precondition(only([merged]).label == "已合并" && only([merged]).tone == .done)
        for line in [only([sent]), only([back]), only([done]), only([paste], answer: .writing), only([merged])] {
            precondition(line.tone != .you, "Red is only for what waits on the user: \(line.label)")
        }

        // Sent back and given out again: one line with its rounds.
        let first = handoff("r1", what: "周报模板多一行退款", [("19:06", "sent", ""), ("19:12", "returned", "改了 1 个文件"), ("19:14", "rejected", "少了单位")])
        precondition(only([first]).label == "退回重做" && only([first]).tone == .agent)
        let second = handoff("r2", what: "周报模板多一行退款", [("19:15", "sent", "")])
        let rounds = only([second, first])
        precondition(rounds.label == "在做，第 2 轮" && rounds.id == "r2", "The latest try is the one that stands, and says which round it is")
        precondition(rounds.steps.map(\.text) == ["派给 Codex 写：周报模板多一行退款", "交回，改了 1 个文件", "退回重做，少了单位", "派给 Codex 写：周报模板多一行退款"],
                     "The timeline keeps every round, oldest first")
        precondition(rounds.steps.map(\.who) == ["Claude", "Codex", "Claude", "Claude"])
        precondition(rounds.steps.last?.tone == .going && rounds.steps.dropLast().allSatisfy { $0.tone == .done },
                     "Only the last step carries the colour")
        // Fine but not used (the same thing went in another way): settled, nothing to redo.
        let dropped = only([handoff("x", what: "开盘预测换成 v5b", [("08:17", "sent", ""), ("08:33", "returned", "改了 17 个文件"),
                                                                       ("08:40", "dropped", "main 上已有另一版")])])
        precondition(dropped.label == "不采用" && dropped.tone == .done, "Not used is settled, not sent back")
        precondition(dropped.steps.last?.text == "不采用，main 上已有另一版" && dropped.steps.last?.who == "Claude")

        // The timeline's words.
        let review = handoff("v", verb: "审", what: "第一步止噪的改动", [("08:31", "sent", ""), ("08:39", "returned", "审完")])
        precondition(only([review]).steps.map(\.text) == ["派给 Codex 审：第一步止噪的改动", "审完"])
        precondition(only([paste]).steps.map(\.text) == ["请 Gemini 出方案：白宫刘海智能化升级", "还没粘贴进 Antigravity"]
                     && only([paste]).steps.last?.who == "你" && only([paste]).steps.last?.at == nil)
        precondition(only([done]).steps.last?.text == "验收通过，16 项检查通过")

        // A read-only review comes back as findings for Claude to check.
        func at(_ time: String, _ stage: String, _ note: String = "", _ counts: [String: Int] = [:]) -> [String: Any] {
            ["at": "2026-11-30T\(time):00-05:00", "stage": stage, "note": note, "counts": counts]
        }
        func audit(_ id: String, _ events: [[String: Any]]) -> Handoff {
            HandoffLedger.parse(try! JSONSerialization.data(withJSONObject: [
                "id": id, "to": "codex", "verb": "审", "what": "交接账本的读和写", "conversation": "conv-1", "events": events]))!
        }
        precondition(only([audit("v", [at("11:02", "sent")])]).label == "在审")
        let found = only([audit("v", [at("11:02", "sent"), at("11:06", "returned", "审完", ["must": 3, "advice": 2])])])
        precondition(found.label == "必须改 3 条" && found.tone == .agent, "Findings are Claude's to check, however many: never the user's")
        precondition(found.steps.last?.text == "审完，必须改 3 条、建议 2 条")
        precondition(only([audit("v", [at("11:02", "sent"), at("11:06", "returned", "审完", ["must": 0, "advice": 1])])]).label == "没有必须改的")
        precondition(only([audit("v", [at("11:02", "sent"), at("11:06", "returned", "审完")])]).label == "审完",
                     "A review that came back without a tally still reads as back")
        let checked = only([audit("v", [at("11:02", "sent"), at("11:06", "returned", "审完", ["must": 3, "advice": 2]),
                                        at("11:12", "accepted", "换标题另起一行记进待办", ["fixed": 2, "later": 1, "false": 0])])])
        precondition(checked.label == "办结" && checked.steps.last?.text == "核对完，改了 2 条、留待办 1 条、不属实 0 条，换标题另起一行记进待办",
                     "Where each must-fix went is on the timeline")
        precondition(only([back]).steps.last?.text == "交回，改了 2 个文件" && only([done]).steps.last?.text == "验收通过，16 项检查通过",
                     "Written work still comes back to be accepted")

        // The project's own verification hangs under the session like a hand-off.
        func verified(_ events: [(String, String, String)]) -> HandoffLine {
            only([handoff("y", to: "verify", verb: "验收", what: "白宫刘海", place: "/tmp/verify-y", events)])
        }
        let running = verified([("11:30", "sent", "")])
        precondition(running.title == "验收" && running.label == "在跑" && running.tone == .going && running.place == "/tmp/verify-y")
        let passed = verified([("11:30", "sent", ""), ("11:38", "accepted", "7 组检查、编译、4 张截图")])
        precondition(passed.label == "通过" && passed.tone == .done
                     && passed.steps.map(\.text) == ["开始验收 白宫刘海", "通过，7 组检查、编译、4 张截图"] && passed.steps.allSatisfy { $0.who == "Claude" })
        let broke = verified([("11:30", "sent", ""), ("11:38", "failed", "独立检查")])
        precondition(broke.label == "没过" && broke.tone == .agent && broke.steps.last?.text == "没过，独立检查",
                     "A verification that failed is Claude's to fix, not the user's")
        precondition(only([sent]).title == "Codex 写" && only([paste]).title == "Gemini 出方案")

        // Which session, and for how long.
        let elsewhere = handoff("e", what: "别的事", conversation: "conv-2", [("10:00", "sent", "")])
        let both = lines([sent, elsewhere, paste])
        precondition(both["conv-1"]?.map(\.id) == ["g", "a"] && both["conv-2"]?.map(\.id) == ["e"],
                     "Each session has its own, in the order they were given out")
        let old = HandoffLedger.parse(try JSONSerialization.data(withJSONObject: [
            "id": "o", "to": "codex", "verb": "写", "what": "前天的事", "conversation": "conv-1",
            "events": [["at": "2026-11-28T10:00:00-05:00", "stage": "sent", "note": ""],
                       ["at": "2026-11-28T10:30:00-05:00", "stage": "accepted", "note": ""]]]))!
        let stale = HandoffLedger.parse(try JSONSerialization.data(withJSONObject: [
            "id": "s", "to": "codex", "verb": "写", "what": "前天没验收的", "conversation": "conv-1",
            "events": [["at": "2026-11-28T10:00:00-05:00", "stage": "sent", "note": ""],
                       ["at": "2026-11-28T10:30:00-05:00", "stage": "returned", "note": ""]]]))!
        precondition(lines([old, stale])["conv-1"]?.map(\.id) == ["s"],
                     "A settled matter leaves after a day; one still waiting on someone stays")

        // The user's first, the settled last.
        let ordered = lines([done, handoff("w", what: "另一件在做的", [("14:50", "sent", "")]), paste])["conv-1"] ?? []
        precondition(ordered.map(\.label) == ["等你粘贴", "在做", "办结"],
                     "What waits on the user leads, what is settled trails, whenever each was given out")
        let later = handoff("l", what: "后派的一件", [("15:10", "sent", "")])
        precondition(lines([sent, later])["conv-1"]?.map(\.id) == ["l", "a"],
                     "Among the same standing, the last given out goes on top")

        // The files.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("handoffs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try record("a", [("14:33", "sent", "")]).write(to: folder.appendingPathComponent("a.json"))
        try Data("not json".utf8).write(to: folder.appendingPathComponent("broken.json"))
        try record("half", [("14:40", "sent", "")]).write(to: folder.appendingPathComponent("half.json.tmp"))
        precondition(HandoffLedger.read(in: folder).map(\.id) == ["a"], "Only whole records are read")
        precondition(HandoffLedger.read(in: folder.appendingPathComponent("none")).isEmpty, "No ledger yet, nothing to show")
        precondition(HandoffLedger.read(in: folder, now: Date().addingTimeInterval(9 * 86_400)).isEmpty,
                     "A record nobody touched for over a week is not read")

        let task = folder.appendingPathComponent("task")
        try FileManager.default.createDirectory(at: task, withIntermediateDirectories: true)
        let gemini = handoff("g", to: "gemini", verb: "出方案", what: "x", place: task.path, [("08:47", "sent", "")])
        // What the user pastes into Antigravity, as `task.sh` words it.
        let pasted = "请直接读取“\(task.path)/任务.md”，按要求完成，并把回答写进“\(task.path)/回答.md”。路径已经写全，不要查找目录或运行命令。"
        let others = ["打开发布页，核对 100 条更新记录", "请直接读取“\(task.path)-第二轮/任务.md”，按要求完成"]
        precondition(HandoffLedger.answer(of: gemini, prompts: others) == .none, "No answer file, and what was pasted names other tasks: not started")
        precondition(HandoffLedger.answer(of: gemini, prompts: others + [pasted]) == .writing,
                     "Pasted, nothing written yet: Gemini has it, and the user is not asked to paste it again")
        try Data("  \n".utf8).write(to: task.appendingPathComponent("回答.md"))
        precondition(HandoffLedger.answer(of: gemini, prompts: []) == .none, "An empty one is not an answer")
        try Data("# 方案\n写到一半".utf8).write(to: task.appendingPathComponent("回答.md"))
        precondition(HandoffLedger.answer(of: gemini, prompts: []) == .writing)
        try Data("# 方案\n写完了\n\n【回答完】\n\n".utf8).write(to: task.appendingPathComponent("回答.md"))
        precondition(HandoffLedger.answer(of: gemini, prompts: [pasted]) == .finished, "The closing line, whatever blank lines follow it")
        precondition(HandoffLedger.answer(of: sent, prompts: [pasted]) == .none, "A Codex dispatch has no answer file")

        // What is watched for changes: the ledger, and where an answer is still to be written.
        let handedBack = handoff("gb", to: "gemini", verb: "出方案", what: "y", place: task.path + "-交回的",
                           [("08:47", "sent", ""), ("09:10", "returned", "")])
        precondition(HandoffLedger.watched([sent, gemini, gemini, handedBack], ledger: folder) == [folder.path, task.path],
                     "The ledger and each Gemini task still out, once; not a dispatch's record, not a task already back")

        // What the scripts write is what the notch reads: the real helper, into a ledger of its own.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let ledger = folder.appendingPathComponent("ledger")
        func helper(_ arguments: String...) -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [root.appendingPathComponent("tools/handoff.sh").path] + arguments
            var environment = ProcessInfo.processInfo.environment
            environment["HANDOFF_DIR"] = ledger.path
            environment["CLAUDE_CODE_SESSION_ID"] = "conv-script"
            environment["CLAUDE_CODE_HOST_SESSION_ID"] = "local_script"
            process.environment = environment
            let out = Pipe()
            process.standardOutput = out
            process.standardError = Pipe()
            try! process.run()
            process.waitUntilExit()
            return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let id = helper("open", "codex", "写", "  内阁里藏起\n后台跑的会话 ", "--where", "/tmp/run", "--id", "20261130-1-白宫刘海-write")
        precondition(id == "20261130-1-白宫刘海-write", "The helper says which record it made")
        _ = helper("mark", id, "returned", "改了 2 个文件")
        _ = helper("mark", id, "accepted", "16 项检查通过")
        _ = helper("mark", "no-such-record", "returned")
        _ = helper("mark", id, "celebrated")
        // The answer checked once more after it was merged, and the merge noted twice.
        _ = helper("mark", id, "returned")
        _ = helper("mark", id, "accepted")
        let kept = try JSONSerialization.jsonObject(with: Data(contentsOf: ledger.appendingPathComponent("\(id).json"))) as? [String: Any]
        precondition((kept?["events"] as? [Any])?.count == 3, "A step the notch has no name for is not written down, nor one that only repeats where the matter already stands")
        let written = HandoffLedger.read(in: ledger)
        precondition(written.count == 1 && written[0].conversation == "conv-script" && written[0].session == "local_script"
                     && written[0].what == "内阁里藏起 后台跑的会话" && written[0].place == "/tmp/run"
                     && written[0].events.map(\.stage) == [.sent, .returned, .accepted] && written[0].events.last?.note == "16 项检查通过",
                     "The helper's record reads back whole: who handed it over, what, where, and each step in order")
        _ = helper("mark", id, "accepted", "16 项检查通过，截图也看了")
        let corrected = HandoffLedger.read(in: ledger)
        precondition(corrected[0].events.count == 3 && corrected[0].events.last?.note == "16 项检查通过，截图也看了"
                     && corrected[0].events.last?.at == written[0].events.last?.at, "The same step said again with something to say corrects it, at its own time")
        // A review's tally, where each must-fix went, how many rounds a matter has had, and the week's count.
        let reviewID = helper("open", "codex", "审", "第四步的改动")
        _ = helper("mark", reviewID, "returned", "审完", "--must", "3", "--advice", "2")
        _ = helper("mark", reviewID, "accepted", "核对完")
        _ = helper("mark", reviewID, "accepted", "核对完", "--fixed", "2", "--later", "2", "--false", "0")
        precondition(HandoffLedger.read(in: ledger).first { $0.id == reviewID }?.stage == .returned,
                     "A review with must-fix findings is not settled until each one is accounted for")
        _ = helper("mark", reviewID, "accepted", "改了两处", "--fixed", "2", "--later", "1", "--false", "0")
        let reviewed = HandoffLedger.read(in: ledger).first { $0.id == reviewID }
        precondition(reviewed?.stage == .accepted && reviewed?.events.last?.counts == ["fixed": 2, "later": 1, "false": 0]
                     && reviewed?.events[1].counts == ["must": 3, "advice": 2], "The helper's counts read back")
        precondition(helper("rounds", "codex", "审", " 第四步的改动 ") == "1" && helper("rounds", "codex", "审", "别的事") == "0"
                     && helper("rounds", "codex", "写", "第四步的改动") == "0", "Rounds are of the same matter, to the same agent, from this session")
        let droppedID = helper("open", "codex", "写", "别处先上线了的一件")
        _ = helper("mark", droppedID, "returned", "改了 3 个文件")
        _ = helper("mark", droppedID, "dropped", "另一个会话先上线了")
        precondition(HandoffLedger.read(in: ledger).first { $0.id == droppedID }?.events.map(\.stage) == [.sent, .returned, .dropped],
                     "The helper writes not used down, and it reads back")
        let verifyID = helper("open", "verify", "验收", "白宫刘海", "--where", "/tmp/shots")
        _ = helper("mark", verifyID, "accepted", "7 组检查、编译、4 张截图")
        let verification = HandoffLedger.read(in: ledger).first { $0.id == verifyID }
        precondition(verification?.to == .verify && verification?.stage == .accepted && verification?.place == "/tmp/shots")
        precondition(helper("reviews").hasPrefix("近 7 天 Codex 审完 1 次：必须改 3 条（改了 2，留待办 1，不属实 0），建议 2 条。"),
                     "The week's reviews add up from the same records")
        // Nothing to fix means nothing fixed; a review that gave no tally gets one when it is checked; one still out is not a review done.
        let cleanID = helper("open", "codex", "审", "没有问题的改动")
        _ = helper("mark", cleanID, "returned", "审完", "--must", "0", "--advice", "1")
        _ = helper("mark", cleanID, "accepted", "核对完", "--fixed", "1")
        precondition(HandoffLedger.read(in: ledger).first { $0.id == cleanID }?.stage == .returned, "No must-fix findings, none fixed")
        _ = helper("mark", cleanID, "accepted", "采纳了那条建议")
        let silentID = helper("open", "codex", "审", "没写统计的一次")
        _ = helper("mark", silentID, "returned", "审完")
        _ = helper("mark", silentID, "accepted", "核对完", "--fixed", "1", "--false", "1")
        precondition(HandoffLedger.read(in: ledger).first { $0.id == silentID }?.stage == .returned, "Without a tally there is nothing for the counts to add up to")
        _ = helper("mark", silentID, "accepted", "核对完", "--must", "2", "--advice", "0", "--fixed", "1", "--later", "0", "--false", "1")
        _ = helper("mark", reviewID, "accepted", "改了两处", "--must", "5", "--fixed", "2", "--later", "1", "--false", "0")
        precondition(HandoffLedger.read(in: ledger).first { $0.id == reviewID }?.events.last?.counts == ["fixed": 2, "later": 1, "false": 0],
                     "The tally a review came back with is not rewritten when it is checked")
        // Saying a step again with only a note keeps the counts it had.
        _ = helper("mark", silentID, "accepted", "核对完，不属实的那条写进了汇报")
        let kept2 = HandoffLedger.read(in: ledger).first { $0.id == silentID }?.events.last
        precondition(kept2?.note == "核对完，不属实的那条写进了汇报" && kept2?.counts == ["must": 2, "advice": 0, "fixed": 1, "later": 0, "false": 1],
                     "A correction replaces what it says and keeps the rest")
        // A review whose return never got written down, checked from its answer all the same.
        let lostID = helper("open", "codex", "审", "交回没记上的一次")
        _ = helper("mark", lostID, "accepted", "照回稿核对", "--must", "1", "--advice", "2", "--fixed", "1")
        _ = helper("open", "codex", "审", "还在审的一次")
        let week = helper("reviews")
        precondition(week.hasPrefix("近 7 天 Codex 审完 4 次：必须改 6 条（改了 4，留待办 1，不属实 1），建议 5 条。") && week.contains("还在审 1 次。"),
                     "Reviews done, their findings and where those went; one still out is counted apart: \(week)")

        // The copy the two skills run is this one.
        let installed = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/skills/codex/scripts/handoff.sh")
        if let theirs = try? Data(contentsOf: installed) {
            precondition(theirs == (try? Data(contentsOf: root.appendingPathComponent("tools/handoff.sh"))),
                         "~/.claude/skills/codex/scripts/handoff.sh differs from tools/handoff.sh. Copy tools/handoff.sh over it "
                         + "(or bring its change back here), so the scripts keep writing what the notch reads")
        }
        print("HandoffChecks: all passed")
    }
}
