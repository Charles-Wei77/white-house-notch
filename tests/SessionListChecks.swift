import Foundation

/// The session list as the user set it on 2026-12-14: what a row's folder line says
/// (`SessionFolder`), who started a session (`ClaudeOrigin`, `StartingSession`), how long a row
/// stays and when a shutdown clears the list (`SessionRetention`), and 搜索会话
/// (`SessionSearchIndex`) over transcripts written here.
@main
enum SessionListChecks {
    static func main() async throws {
        folders()
        origins()
        try starters()
        retention()
        matching()
        try await index()
        print("PASS: session folders, origins, starters, keep time, shutdown clear and session search")
    }

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: \(message)")
            exit(1)
        }
    }

    // MARK: - The folder line

    static func folders() {
        let home = "/Users/someone"
        func folder(_ path: String) -> SessionFolder { SessionFolder(path: path, home: home) }
        check(folder("/Users/someone/Desktop/白宫刘海") == .project("白宫刘海"), "A project folder is named by its last part")
        check(folder("/Users/someone/Desktop/白宫刘海/") == .project("白宫刘海"), "A trailing slash changes nothing")
        check(folder("/Users/someone/Desktop/白宫刘海/.claude/worktrees/search-a1") == .copy(of: "白宫刘海"),
              "Claude's worktree is a copy of its project")
        check(folder("/Users/someone/.codex/worktrees/5f2c/白宫刘海") == .copy(of: "白宫刘海"),
              "Codex's worktree is a copy of the project it names")
        for scratch in ["/Users/someone/Library/Application Support/Claude/scratch-workspaces/a/b/scratch-2026-12-14-x1",
                        "/private/tmp/claude-501/s/434132479166/scratchpad",
                        "/tmp/claude-501/s/434132479166/scratchpad/probe",
                        "/Users/someone/.claude/scheduled-tasks/field-notes-daily",
                        "/Users/someone/Documents/Codex/2026-12-14/fix-the-thing",
                        "/Users/someone/.local/state/codex-dispatch/night-selfcheck/run",
                        "/private/var/folders/b8/xyz/T/tmp.1", "/Users/someone", "/", "", "/tmp"] {
            check(folder(scratch) == .none, "No folder of the user's: \(scratch)")
        }
        check(folder("/Users/someone/Desktop/白宫刘海").label == "白宫刘海", "The label is the name")
        check(folder("/Users/someone/.codex/worktrees/5f2c/白宫刘海").label == "白宫刘海（副本）", "A copy says so")
        check(SessionFolder.none.label == "无文件夹", "No folder says 无文件夹")
    }

    // MARK: - Who started a session

    static func line(_ fields: String, _ content: String) -> Data {
        let quoted = String(data: try! JSONSerialization.data(withJSONObject: [content]), encoding: .utf8)!.dropFirst().dropLast()
        return Data(#"{"type":"user",\#(fields)"message":{"role":"user","content":\#(quoted)},"timestamp":"2026-12-14T09:58:00.000Z"}"#.utf8)
    }

    static func origins() {
        let typed = ClaudeOrigin.read(line: line(#""turnOrigin":"human","#, "帮我看看这个报错\n第二行"))
        check(typed?.kind == .user && typed?.prompt == "帮我看看这个报错" && typed?.label == nil,
              "Typed by the user: named by its first line, no origin label")
        let scheduled = ClaudeOrigin.read(line: line(#""turnOrigin":"scheduled","#,
                                                     "<scheduled-task name=\"field-notes-daily\">\n整理今天的 field-notes\n</scheduled-task>"))
        check(scheduled?.kind == .scheduled && scheduled?.prompt == "整理今天的 field-notes" && scheduled?.label == "定时任务",
              "A schedule's run: past the wrapper tag, labelled 定时任务")
        let hub = ClaudeOrigin.read(line: line(#""turnOrigin":"sdk","entrypoint":"sdk-cli","#,
                                               "Agent 自动化中台按规则「每天 8:30 · field-notes 摘要」把这件活派给你。\n先读规则。"))
        check(hub?.kind == .hub(rule: "每天 8:30 · field-notes 摘要") && hub?.label == "中台派来" && hub?.isAutomated == true,
              "The 中台's dispatch carries its rule")
        let probe = ClaudeOrigin.read(line: line(#""turnOrigin":"sdk","entrypoint":"sdk-cli","#, "只回复两个字：好的"))
        check(probe?.kind == .program && probe?.prompt == "只回复两个字：好的" && probe?.label == "后台运行",
              "Another session's claude -p: a program, until its starter is found")
        let older = ClaudeOrigin.read(line: line(#""entrypoint":"sdk-ts","#, "跑一下检查"))
        check(older?.kind == .program, "No turnOrigin, an SDK entrypoint: a program")
        let started = ClaudeOrigin.read(line: line(#""turnOrigin":"host_synthetic","#,
                                                   "Background (from the session that started this one): 用户要改会话列表。\n\n把搜索做出来"))
        check(started?.kind == .session && started?.prompt == "把搜索做出来" && started?.label == "由其他会话发起",
              "Started by another session: the brief's header is no name")
        var found = started!
        found.startedBy = "白宫刘海会话清理策略"
        check(found.label == "由「白宫刘海会话清理策略」发起", "Once found, the starter is named")
        let reminded = ClaudeOrigin.read(line: line("", "<system-reminder>\n今天是周一\n</system-reminder>\n真正的问题"))
        check(reminded?.prompt == "真正的问题", "The app's reminders are not the prompt")
        let long = ClaudeOrigin.read(line: line("", String(repeating: "长", count: 80)))
        check(long?.prompt == String(repeating: "长", count: 60) + "…", "A long first line is cut at 60 characters")
        check(ClaudeOrigin.read(line: Data(#"{"type":"user","message":{"content":[{"type":"tool_result","content":"x"}]}}"#.utf8)) == nil,
              "A tool's result is no prompt")
        check(ClaudeOrigin.read(line: Data(#"{"type":"user","isMeta":true,"message":{"content":"<command-name>"}}"#.utf8)) == nil,
              "A meta line is no prompt")

        var state = ClaudeCodeState()
        state.title = "New session"
        state.origin = hub
        check(state.name == "每天 8:30 · field-notes 摘要", "No name yet: the 中台's rule names the row")
        state.origin = probe
        check(state.name == "只回复两个字：好的", "Else the first line it was asked")
        state.title = "会话清理策略"
        check(state.name == "会话清理策略", "Its own name first")

        // A Codex thread: the user's when a Codex app or an editor's Codex started it.
        func thread(_ originator: String, _ source: String = "vscode") -> CodexSession {
            CodexSession(id: "t", cwd: "/x", timestamp: Date(), jsonlFile: URL(fileURLWithPath: "/x.jsonl"),
                         originator: originator, source: source)
        }
        check(!thread("Codex Desktop").isProgram && !thread("").isProgram, "Started in the Codex app")
        check(!thread("Antigravity").isProgram && !thread("Cursor").isProgram && !thread("codex_vscode").isProgram,
              "Started in an editor's Codex")
        check(thread("night-selfcheck").isProgram, "A program speaking to Codex under its own name")
        check(thread("codex_exec", "exec").isProgram, "codex exec")

        // A long thread Codex carries on in a new file is still that thread: closed, pinned and
        // brought back by its id (2026-12-14, a closed row came back on every scan).
        let id = "019e0000-0000-7000-8000-000000000011"
        check(CodexSession.rolloutStem("rollout-2026-12-14T02-13-38-\(id).jsonl").hasSuffix(id), "A rollout's thread")
        check(CodexSession.rolloutStem("rollout-2026-12-14T08-47-01-\(id)_019e0000-0000-7000-8000-000000000012.jsonl").hasSuffix(id),
              "The file a long thread is carried on in")
    }

    static func starters() throws {
        check(StartingSession.scratchpad(in: "/private/tmp/claude-501/s/434132479166/scratchpad") == "/s/434132479166/scratchpad",
              "A session's scratchpad marks its probes")
        check(StartingSession.scratchpad(in: "/tmp/claude-501/s/1/scratchpad/sub") == "/s/1/scratchpad", "Below it too")
        check(StartingSession.scratchpad(in: "/Users/someone/Desktop/白宫刘海") == nil, "A project is no scratchpad")
        let marks = StartingSession.marks(cwd: "/private/tmp/claude-501/s/77/scratchpad", title: "搜索 \"会话\"",
                                          prompt: "只回复两个字：好的")
        check(marks.map { String(decoding: $0, as: UTF8.self) } == ["/s/77/scratchpad", #""title":"搜索 \"会话\"""#, "只回复两个字：好的"],
              "The marks are as the starter's JSON holds them")

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("starters-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let born = Date(timeIntervalSince1970: 1_800_000_000)
        let stamp = ISO8601DateFormatter()
        func transcript(_ name: String, _ lines: [String]) throws -> URL {
            let file = folder.appendingPathComponent(name)
            try Data(lines.joined(separator: "\n").utf8).write(to: file)
            return file
        }
        let starter = try transcript("starter.jsonl", [
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","input":{"command":"cd /tmp/claude-501/s/77/scratchpad && claude -p hi"}}]},"timestamp":"\#(stamp.string(from: born.addingTimeInterval(-5)))"}"#])
        let later = try transcript("later.jsonl", [
            #"{"type":"assistant","message":{"content":"looked at /s/77/scratchpad"},"timestamp":"\#(stamp.string(from: born.addingTimeInterval(3600)))"}"#])
        let own = try transcript("own.jsonl", [
            #"{"type":"user","cwd":"/tmp/claude-501/s/77/scratchpad","timestamp":"\#(stamp.string(from: born))"}"#])
        let pad = [Data("/s/77/scratchpad".utf8)]
        check(StartingSession.find(marks: pad, born: born, in: [later, own, starter], own: own) == starter,
              "The starter is the one that wrote the mark just before, not the session itself nor a later look")
        check(StartingSession.find(marks: pad, born: born, in: [later, own], own: own) == nil, "A mention an hour later is no starter")
    }

    // MARK: - Keep time and shutdowns

    static func retention() {
        let defaults = UserDefaults.standard
        for key in [SessionRetention.hoursKey, SessionRetention.clearedKey, SessionRetention.closedKey,
                    SessionRetention.broughtBackKey] { defaults.removeObject(forKey: key) }
        defer {
            for key in [SessionRetention.hoursKey, SessionRetention.clearedKey, SessionRetention.closedKey,
                        SessionRetention.broughtBackKey] { defaults.removeObject(forKey: key) }
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        check(SessionRetention.listedAfter(now: now) == now.addingTimeInterval(-12 * 3600), "12 hours unless set")
        check(SessionRetention.listedAfter(automated: true, now: now) == now.addingTimeInterval(-30 * 60),
              "A finished schedule's or program's session: half an hour")
        defaults.set(0, forKey: SessionRetention.hoursKey)
        check(SessionRetention.keepSeconds == 3600, "At least an hour")
        defaults.set(500, forKey: SessionRetention.hoursKey)
        check(SessionRetention.keepSeconds == 72 * 3600, "At most three days")
        defaults.removeObject(forKey: SessionRetention.hoursKey)
        defaults.set(now.addingTimeInterval(-3600).timeIntervalSince1970, forKey: SessionRetention.clearedKey)
        check(SessionRetention.listedAfter(now: now) == now.addingTimeInterval(-3600), "Nothing from before the shutdown")
        check(SessionRetention.listedAfter(automated: true, now: now) == now.addingTimeInterval(-30 * 60),
              "The shorter time still holds after it")

        // What the user hasn't looked at, or went to within the keep time, stays whatever its age.
        SessionRetention.unseen = ["news"]
        SessionRetention.seen = ["lately": now.addingTimeInterval(-1800), "before the shutdown": now.addingTimeInterval(-7200)]
        check(SessionRetention.kept(now: now) == ["news", "lately"], "Looked at before the shutdown, it went with the rest")
        defaults.removeObject(forKey: SessionRetention.clearedKey)
        SessionRetention.seen["long ago"] = now.addingTimeInterval(-13 * 3600)
        check(SessionRetention.kept(now: now) == ["news", "lately", "before the shutdown"], "Looked at 13 hours ago: gone")
        (SessionRetention.unseen, SessionRetention.seen) = ([], [:])

        // A shutdown, by the reason the system's quit event gives.
        func quit(for reason: OSType?) -> NSAppleEventDescriptor {
            let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEQuitApplication),
                                               targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                               transactionID: AETransactionID(kAnyTransactionID))
            if let reason {
                event.setAttribute(NSAppleEventDescriptor(typeCode: reason), forKeyword: AEKeyword(kAEQuitReason))
            }
            return event
        }
        func cleared(by event: NSAppleEventDescriptor?) -> Date {
            defaults.removeObject(forKey: SessionRetention.clearedKey)
            SessionRetention.noteQuit(event, at: now)
            return SessionRetention.clearedAt
        }
        // Not up to the next start: the app may miss one, and what was said since stays listed (Codex, 2026-12-19).
        check(cleared(by: quit(for: kAEShutDown)) == now, "Shut down: every row as it stood then is off, and none after it")
        check(cleared(by: quit(for: kAERestart)) == .distantPast, "A restart takes nothing off")
        check(cleared(by: quit(for: kAEReallyLogOut)) == .distantPast, "Nor does a logout")
        check(cleared(by: quit(for: nil)) == .distantPast, "Nor does quitting the app")
        check(cleared(by: nil) == .distantPast, "Nor does an update, which sends no quit event")

        SessionRetention.close(["old"], at: now.addingTimeInterval(-73 * 3600))
        SessionRetention.close(["new"], at: now)
        check(Set(SessionRetention.closed.keys) == ["new"], "Close marks past three days go")
        SessionRetention.bringBack("found", at: now)
        check(SessionRetention.broughtBack["found"] == now, "A conversation found again is marked when")
    }

    // MARK: - 搜索会话

    static func matching() {
        func at(_ term: String, _ text: String) -> Int? { SessionSearchIndex.offset(of: SessionSearchIndex.folded(term), in: text) }
        check(at("webkit", "看一下WebKit的页") == 9, "Letters match in either case, counted in bytes")
        check(at("WEBKIT", "看一下WebKit的页") == 9, "Either way round")
        check(at("会话", "搜索会话") == 6, "Chinese matches as written")
        check(at("会话", "搜索对话") == nil, "And only as written")
        check(at("", "anything") == 0, "An empty term is everywhere")
        check(at("长词", "长") == nil, "A term longer than the text isn't in it")
        let words = String(repeating: "前文", count: 40) + "要找的关键词" + String(repeating: "后文", count: 60) + "\n下一条"
        let snippet = SessionSearchIndex.snippet(of: SessionSearchIndex.folded("关键词"), in: words)!
        check(snippet.hasPrefix("…") && snippet.hasSuffix("…") && snippet.contains("要找的关键词") && !snippet.contains("下一条"),
              "The snippet is cut either side, within its message. Got \(snippet)")
        check(!snippet.contains("\u{FFFD}"), "Cut between characters, not inside one")
        check(SessionSearchIndex.snippet(of: SessionSearchIndex.folded("下一条"), in: words) == "下一条", "A short message whole")
    }

    static func index() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects"), codex = root.appendingPathComponent("codex")
        let project = projects.appendingPathComponent("-Users-someone-Desktop-notch")
        let day = codex.appendingPathComponent("sessions/2026/12/14")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try fm.createDirectory(at: day, withIntermediateDirectories: true)
        func write(_ file: URL, _ lines: [String]) throws { try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file) }
        func user(_ text: String, _ time: String) -> String {
            #"{"type":"user","cwd":"/Users/someone/Desktop/notch","message":{"role":"user","content":"\#(text)"},"timestamp":"2026-12-14T\#(time).000Z"}"#
        }
        func reply(_ text: String, _ time: String) -> String {
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]},"timestamp":"2026-12-14T\#(time).000Z"}"#
        }
        let named = project.appendingPathComponent("aaaa.jsonl")
        try write(named, [#"{"type":"queue-operation","operation":"enqueue"}"#,
                          user("把搜索做出来", "08:00:00"),
                          #"{"type":"user","message":{"content":[{"type":"tool_result","content":"secret-tool-output"}]},"timestamp":"2026-12-14T08:01:00.000Z"}"#,
                          reply("搜索框放在会话标题旁边", "08:02:00"),
                          #"{"type":"ai-title","aiTitle":"会话搜索","sessionId":"aaaa"}"#])
        let said = project.appendingPathComponent("bbbb.jsonl")
        // Compacted since: the summary it goes on from is nobody's words, and no later than they are.
        try write(said, [user("看一下 Release 页", "09:00:00"), reply("页里说要做会话搜索", "09:05:00"),
                         #"{"type":"user","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued 压缩摘要"},"timestamp":"2026-12-14T23:00:00.000Z"}"#])
        let thread = "019e0000-0000-7000-8000-000000000001"
        try write(day.appendingPathComponent("rollout-2026-12-14T10-00-00-\(thread).jsonl"), [
            #"{"timestamp":"2026-12-14T10:00:00.000Z","type":"session_meta","payload":{"id":"\#(thread)","cwd":"/Users/someone/.codex/worktrees/5f2c/notch","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-12-14T10:00:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"Blender 星系再细一点"}}"#,
            #"{"timestamp":"2026-12-14T10:30:00.000Z","type":"event_msg","payload":{"type":"agent_message","message":"星系的尘埃带改好了"}}"#])
        // As Codex Desktop writes it now: what was said in completed items, the user's prompt behind
        // the AGENTS.md it is sent with.
        let current = "019e0000-0000-7000-8000-000000000003"
        try write(day.appendingPathComponent("rollout-2026-12-14T12-00-00-\(current).jsonl"), [
            #"{"timestamp":"2026-12-14T12:00:00.000Z","type":"session_meta","payload":{"id":"\#(current)","cwd":"/Users/someone/Desktop/jobs","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-12-14T12:00:01.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"AGENTS.md instructions 宋体排版"}]}}"#,
            #"{"timestamp":"2026-12-14T12:00:01.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"UserMessage","content":[{"type":"text","text":"怎么发 orbit-api 新版\n要附更新日志吗"}]}}}"#,
            #"{"timestamp":"2026-12-14T12:00:09.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"CommandExecution","command":"grep AgentMessage 发布记录"}}}"#,
            #"{"timestamp":"2026-12-14T12:01:00.000Z","type":"event_msg","payload":{"type":"item_completed","item":{"type":"AgentMessage","content":[{"type":"Text","text":"先看官网的发布入口"}],"phase":"final_answer"}}}"#])
        let reviewer = "019e0000-0000-7000-8000-000000000002"
        try write(day.appendingPathComponent("rollout-2026-12-14T11-00-00-\(reviewer).jsonl"), [
            #"{"timestamp":"2026-12-14T11:00:00.000Z","type":"session_meta","payload":{"id":"\#(reviewer)","cwd":"/x","source":{"subagent":{"other":"guardian"}}}}"#,
            #"{"timestamp":"2026-12-14T11:00:01.000Z","type":"event_msg","payload":{"type":"user_message","message":"Blender 审查命令"}}"#])

        let store = root.appendingPathComponent("cache/SessionSearch.jsonl")
        let before = store.deletingPathExtension().appendingPathExtension("plist")
        try fm.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("the index as it was kept before".utf8).write(to: before)
        let index = SessionSearchIndex(store: store, claudeProjects: projects, codex: codex)
        check(index.isFirstBuild(), "No index yet")
        let both = await index.search("会话 搜索")
        check(both.last?.last == JSONLDate.parse("2026-12-14T09:05:00.000Z"), "Dated by what was said last")
        check(both.map(\.id) == ["aaaa", "bbbb"], "Name matches first, then words; newest first within each. Got \(both.map(\.id))")
        check(both[0].name == "会话搜索" && both[0].cwd == "/Users/someone/Desktop/notch", "A hit says its name and folder")
        check(both[1].name == "看一下 Release 页" && both[1].snippet == "页里说要做会话搜索", "No title: the first prompt names it")
        check(!index.isFirstBuild(), "The first build is kept at once")
        check(!fm.fileExists(atPath: before.path), "The older index goes")
        check(await index.search("压缩摘要").isEmpty, "What a compacted conversation goes on from isn't searched")
        check(await index.search("secret-tool-output").isEmpty, "What tools printed isn't searched")
        let codexHits = await index.search("blender")
        check(codexHits.map(\.id) == [thread], "Codex threads too, but not its command reviewer. Got \(codexHits.map(\.id))")
        check(codexHits.first?.name == "Blender 星系再细一点" && codexHits.first?.snippet == "Blender 星系再细一点",
              "A thread with no name in Codex's own list: its first prompt")
        check(await index.search("尘埃带 星系").map(\.id) == [thread], "Every term must be there, from any message")
        check(await index.search("尘埃带 Release").isEmpty, "Not split across conversations")
        let currentHits = await index.search("发布入口 更新日志")
        check(currentHits.map(\.id) == [current] && currentHits.first?.name == "怎么发 orbit-api 新版",
              "What Codex Desktop writes now is searched, its first prompt naming it. Got \(currentHits.map(\.id))")
        check(await index.search("宋体排版").isEmpty, "Not the AGENTS.md sent before the prompt")
        check(await index.search("发布记录").isEmpty, "Nor what a command ran")

        // Written to since, with half a line still coming: read on from where it stopped.
        let handle = try FileHandle(forWritingTo: said)
        try handle.seekToEnd()
        let moved = #"{"type":"relocated","relocatedCwd":"/Users/someone/Desktop/reports","sessionId":"bbbb"}"#
        try handle.write(contentsOf: Data((reply("周五交报告", "09:10:00") + "\n" + moved + "\n" + #"{"type":"assistant","message":{"con"#).utf8))
        try handle.close()
        await index.release()
        check(await index.search("周五交报告").map(\.id) == ["bbbb"], "New words are found after the index is saved and loaded")
        check(await index.search("周五交报告").first?.cwd == "/Users/someone/Desktop/reports", "Moved to another folder, it is listed there")
        check(await index.search("Release").map(\.id) == ["bbbb"], "And the old ones kept")
        try fm.removeItem(at: named)
        await index.release()
        check(await index.search("会话 搜索").map(\.id) == ["bbbb"], "A transcript deleted is no longer found")
    }
}
