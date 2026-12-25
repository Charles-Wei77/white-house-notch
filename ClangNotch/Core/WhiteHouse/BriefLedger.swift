import Foundation

/// A transcript as the President's Daily Brief last read it: enough to file it under a
/// department, say how it stood and match it to a standing order.
struct LedgerEntry: Equatable, Sendable {
    let source: AgentKind
    /// Claude's conversation id (the file name), or Codex's or Antigravity's own.
    let id: String
    var cwd: String
    let originator: String?
    /// Claude's `custom-title` (what /rename and the scheduled tasks set), else its `ai-title`;
    /// Antigravity's from `GeminiSummaries`.
    var title: String?
    let firstPrompt: String?
    /// The last assistant text in the file.
    let lastText: String
    /// The user has spoken since `lastText`, for Claude: it closed an earlier turn.
    var isAnswered = false
    /// "assistant", "user" or "tool" (a tool result), for Claude and Antigravity.
    let lastRole: String?
    let lastStop: String?
    /// Codex: "started" or "complete", the last task event seen.
    let codexState: String?
    let lastTimestamp: Date?
    let modified: Date
    /// When its transcript was started (the file's creation), for Claude.
    var started: Date? = nil
    /// How its last turn ended, as far as its transcript or its app's record tells.
    var ended: TurnEnd? = nil
    /// A schedule's run that delivered, and in which the user has begun a turn since: how that one
    /// ends says nothing of the run.
    var goneOnWith = false
    /// `SessionStanding.isChat`, looked up only when its reply has a question in it: all it decides.
    var isChat = false
    /// The next-step box its last turn ended with, nothing said since.
    var box: ClaudeInputRequest? = nil
    /// A program ran it (`claude -p`, `codex exec`, `agy -p`): what its reply leaves open, it leaves to that program.
    var isProgram = false

    var when: Date { lastTimestamp ?? modified }
    /// What its last turn closed with, to be judged by: an earlier turn's 收尾了 took the box of a
    /// later one that ended without a word (2026-12-25).
    var closing: String { isAnswered ? "" : lastText }
    /// What the brief sums it up from: its last reply, or how it began when it has none yet.
    var summarized: String { lastText.isEmpty ? (firstPrompt ?? "") : lastText }
    /// Its last line can be a question to the user: Codex's always, the others' when the
    /// assistant spoke last.
    var mayAsk: Bool { !isProgram && (source == .codex || lastRole == "assistant") }
}

/// 夜里处理的事项: how a session stood when a night ended, for one carried on since.
struct NightTurn: Equatable, Sendable {
    /// Its last line by then.
    let when: Date
    /// Its last assistant text by then; empty if none was found.
    let text: String
}

/// Reads the last eight days of Claude Code, Codex and Antigravity transcripts for the brief. The notch's
/// managers keep only the last few minutes of sessions (设置 › 会话保留时间); the brief's 内阁
/// shows three days and its 例行公事 needs a week, so this fills in the quiet ones. Read-only,
/// off the main thread, only while the brief window is open, and each file is read again
/// only when it changed: the first and last part of it, never the whole of a large one.
actor BriefLedger {
    /// One for the app, so what it read outlasts the window: a reopened brief reads only the
    /// transcripts that changed since.
    static let shared = BriefLedger()
    /// Weekly standing orders need a week and a bit.
    static let window: TimeInterval = 8 * 86_400
    private static let headBytes = 192 * 1024
    private static let tailBytes = 768 * 1024

    private var cache: [String: LedgerEntry] = [:]

    /// `nightTurns`'s readings for the night that ended at `end`, by path. What was written by
    /// then doesn't change, so each transcript is read once a night.
    private struct NightReading {
        let end: Date
        var found: [String: (key: String, turn: NightTurn)] = [:]
        var done: Set<String> = []
    }
    private var night: NightReading?

    /// The last eight days' sessions; with a `night`, also how the ones carried on since it ended
    /// stood when it did, by the brief's session id ("claude:<id>").
    func read(night span: AwaySpan? = nil) -> (entries: [LedgerEntry], night: [String: NightTurn]) {
        let cutoff = Date().addingTimeInterval(-Self.window)
        let lists: [(AgentKind, [(URL, Date)])] = [(.claude, Self.claudeFiles(after: cutoff)),
                                                   (.codex, Self.codexFiles(after: cutoff)),
                                                   (.gemini, Self.geminiFiles(after: cutoff))]
        let files = lists.flatMap { agent, list in list.map { (agent: agent, url: $0.0, modified: $0.1) } }
        // The changed ones side by side: one after another, a first reading of 550 transcripts
        // took nine seconds (2026-12-08).
        let stale = files.filter { cache[$0.url.path]?.modified != $0.modified }
        var fresh = [LedgerEntry?](repeating: nil, count: stale.count)
        fresh.withUnsafeMutableBufferPointer { buffer in
            // Each reading writes its own slot, and nothing else.
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: stale.count) { i in
                let file = stale[i]
                // Each file's parsing let go of as soon as it is read: kept to the end of the
                // reading, it came to 1.3 GB.
                slots[i] = autoreleasepool {
                    switch file.agent {
                    case .claude: Self.readClaude(file.url, modified: file.modified)
                    case .codex: Self.readCodex(file.url, modified: file.modified)
                    case .gemini: Self.readGemini(file.url, modified: file.modified)
                    }
                }
            }
        }
        for (file, entry) in zip(stale, fresh) {
            if let entry { cache[file.url.path] = entry }
        }
        var out: [LedgerEntry] = []
        for file in files {
            // A file that could not be read this time is left out, as it was.
            if let entry = cache[file.url.path], entry.modified == file.modified { out.append(entry) }
        }
        let seen = Set(files.map(\.url.path))
        cache = cache.filter { seen.contains($0.key) }
        let entries = Self.named(out.filter { $0.when > cutoff },
                                 GeminiHost.allCases.compactMap { GeminiSummaries.read($0.summaries) })
        guard let span else { return (entries, [:]) }
        return (entries, nightTurns(files.filter { $0.modified > span.end }, span))
    }

    /// The transcripts written to since `span` ended, as they stood when it did: carried on in the
    /// morning, a session still says what it did in the night.
    private func nightTurns(_ later: [(agent: AgentKind, url: URL, modified: Date)], _ span: AwaySpan) -> [String: NightTurn] {
        if night?.end != span.end { night = NightReading(end: span.end) }
        let unread = later.filter { night?.done.contains($0.url.path) != true }
        var fresh = [(key: String, turn: NightTurn)?](repeating: nil, count: unread.count)
        fresh.withUnsafeMutableBufferPointer { buffer in
            // Each reading writes its own slot, and nothing else.
            nonisolated(unsafe) let slots = buffer
            DispatchQueue.concurrentPerform(iterations: unread.count) { i in
                slots[i] = autoreleasepool { Self.nightTurn(unread[i].url, unread[i].agent, until: span.end) }
            }
        }
        for (file, found) in zip(unread, fresh) {
            night?.done.insert(file.url.path)
            if let found { night?.found[file.url.path] = found }
        }
        var out: [String: NightTurn] = [:]
        for file in later {
            guard let found = night?.found[file.url.path], span.contains(found.turn.when) else { continue }
            if let other = out[found.key], other.when >= found.turn.when { continue }
            out[found.key] = found.turn
        }
        return out
    }

    /// Antigravity's names and folders change without its transcripts, and only its summaries say
    /// that a program ran it, so these are put on after the cache; its subagents are left out.
    static func named(_ entries: [LedgerEntry], _ summaries: [[String: GeminiSummaries.Row]]) -> [LedgerEntry] {
        entries.compactMap { entry in
            // `agy` lists some of the app's conversations too, without a record of how they stand.
            let rows = summaries.compactMap { $0[entry.id] }
            guard entry.source == .gemini, let row = rows.first(where: { $0.run != nil }) ?? rows.first else { return entry }
            guard row.parent == nil else { return nil }
            var entry = entry
            entry.title = row.title
            entry.cwd = row.folder ?? ""
            entry.isProgram = row.isProgram
            // Asked only of a run that no answer ended, as in the notch.
            if entry.ended == nil {
                entry.ended = switch row.run {
                case .cut, .going: .brokenOff(at: entry.when)
                case .failed: TurnEnd(at: entry.when, failed: true)
                case .over, nil: nil
                }
            }
            return entry
        }
    }

    // MARK: Files

    private static var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    private static func claudeFiles(after cutoff: Date) -> [(URL, Date)] {
        let projects = home.appendingPathComponent(".claude/projects")
        return ClaudeCodeManager.projectFolders(in: projects)
            .flatMap(\.transcripts)
            .filter { $0.modified > cutoff }
            .map { ($0.url, $0.modified) }
    }

    private static func codexFiles(after cutoff: Date) -> [(URL, Date)] {
        let root = home.appendingPathComponent(".codex/sessions")
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [(URL, Date)] = []
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  modified > cutoff else { continue }
            out.append((url, modified))
        }
        return out
    }

    private static func geminiFiles(after cutoff: Date) -> [(URL, Date)] {
        GeminiHost.allCases.flatMap { host -> [(URL, Date)] in
            let ids = (try? FileManager.default.contentsOfDirectory(atPath: host.brain.path)) ?? []
            return ids.compactMap { id in
                let url = host.brain.appendingPathComponent(id)
                    .appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
                guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      modified > cutoff else { return nil }
                return (url, modified)
            }
        }
    }

    /// The head and the tail of a file as lines; a small file is read once, whole, and its
    /// head and tail are the same lines (`whole`). A large one's head ends before the line cut at
    /// `headBytes`, and its tail starts after the line cut where it begins.
    private static func lines(of url: URL, tailBytes: Int = tailBytes) -> (head: [Data], tail: [Data], whole: Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = Int(handle.seekToEndOfFile())
        if size <= headBytes + tailBytes {
            handle.seek(toFileOffset: 0)
            let all = split(handle.readDataToEndOfFile())
            return (all, all, true)
        }
        handle.seek(toFileOffset: 0)
        let head = split(handle.readData(ofLength: headBytes)).dropLast()
        handle.seek(toFileOffset: UInt64(size - tailBytes))
        let tail = split(handle.readDataToEndOfFile()).dropFirst()
        return (Array(head), Array(tail), false)
    }

    /// The non-empty lines of `data`. Found byte by byte: splitting the decoded text by
    /// Character, as before, was half of a first reading. The lines are the same, since a
    /// newline byte is never part of another character; only a "\r\n" would differ, and the
    /// transcripts are JSON Lines, which have none.
    static func split(_ data: Data) -> [Data] {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Data] in
            guard let base = bytes.baseAddress else { return [] }
            var lines: [Data] = []
            var start = 0
            while start < bytes.count {
                let end = memchr(base + start, 0x0A, bytes.count - start)
                    .map { base.distance(to: UnsafeRawPointer($0)) } ?? bytes.count
                if end > start { lines.append(Data(bytes: base + start, count: end - start)) }
                start = end + 1
            }
            return lines
        }
    }

    private static func isChat(_ url: URL, of agent: AgentKind, asking text: String) -> Bool {
        text.contains(where: { "？?".contains($0) }) && SessionStanding.isChat(url, of: agent)
    }

    private static func json(_ line: Data) -> [String: Any]? {
        JSONLine.object(line)
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return JSONLDate.parse(text)
    }

    // MARK: Claude

    private static func texts(_ content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        return (content as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
    }

    /// Whether `line` has `word` in it, byte for byte. Claude Code writes its JSON unescaped, so
    /// a line of type "custom-title" has those letters in it, and one without can go unparsed.
    private static func has(_ line: Data, _ word: StaticString) -> Bool {
        line.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return false }
            return memmem(base, bytes.count, word.utf8Start, word.utf8CodeUnitCount) != nil
        }
    }

    private static func namesTitle(_ line: Data) -> Bool {
        has(line, "custom-title") || has(line, "ai-title") || has(line, "relocatedCwd")
    }

    /// A user line Claude Code stamps with an earlier time than it was written at: the summary
    /// after a compaction (one was 23 hours back, 2026-12-08) and its meta lines.
    private static func backdated(_ j: [String: Any]) -> Bool {
        j["isCompactSummary"] as? Bool == true || j["isMeta"] as? Bool == true
    }

    /// What it has to say about a transcript: its folder, first request and title from the
    /// start; its title again and how it stands from the end. Parsing every line of both was
    /// most of a first reading, so the start is parsed only until the folder and the request are
    /// found (then only a line naming a title), and the end from its last line back, until its
    /// standing is known. The results are as from reading every line front to back, the last
    /// title, user or assistant line seen winning.
    static func readClaude(_ url: URL, modified: Date) -> LedgerEntry? {
        func speaks(_ line: Data) -> Bool { line.withUnsafeBytes(ClaudeCodeState.speaksOfTurn) }
        guard var (head, tail, whole) = lines(of: url) else { return nil }
        // Cut in the middle of a turn, its last message can lie megabytes back, as in the notch.
        if !whole, !tail.contains(where: speaks), let more = lines(of: url, tailBytes: 8 * 1024 * 1024) {
            (head, tail, whole) = more
        }
        var cwd: String?
        var firstPrompt: String?
        var customTitle: String?
        var aiTitle: String?
        var origin: ClaudeOrigin?
        /// Its names, and the folder it was moved to.
        func title(_ j: [String: Any]) {
            if j["type"] as? String == "relocated", let folder = j["relocatedCwd"] as? String, !folder.isEmpty { cwd = folder }
            if j["type"] as? String == "custom-title" { customTitle = j["customTitle"] as? String ?? customTitle }
            if j["type"] as? String == "ai-title" { aiTitle = j["aiTitle"] as? String ?? aiTitle }
        }
        for line in head {
            guard cwd == nil || firstPrompt == nil || namesTitle(line), let j = json(line) else { continue }
            if cwd == nil, let c = j["cwd"] as? String, !c.isEmpty { cwd = c }
            title(j)
            if origin == nil { origin = ClaudeOrigin.read(line: line) }
            if firstPrompt == nil, j["type"] as? String == "user", let m = j["message"] as? [String: Any] {
                let content = m["content"]
                let isResult = (content as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } == true
                if !isResult { firstPrompt = texts(content).first { !$0.hasPrefix("<") } }
            }
        }
        // A small file's tail is its head, already read for these.
        if !whole {
            for line in tail where namesTitle(line) { json(line).map(title) }
            if cwd == nil {
                cwd = tail.lazy.filter { has($0, "cwd") }.compactMap { json($0)?["cwd"] as? String }.first { !$0.isEmpty }
            }
        }
        // From the end: the last user or assistant line's role; the stop reason of the last
        // assistant line that has one, unless a user line came after it; the last assistant
        // text; the last time stamp. A backdated line is none of these: compacted while idle,
        // a session is still done. Nor is a command to Claude Code (after /model it read 正在办 for
        // three minutes). A background task's note answers nothing, and Claude Code's own filler for
        // silence says only that the turn is over: as in the notch, the last reply stands after both.
        var lastRole: String?
        var lastStop: String?
        var lastText = ""
        var isAnswered = false
        var lastTimestamp: Date?
        var known = (role: false, stop: false, text: false, time: false)
        for line in tail.reversed() {
            if known.role, known.stop, known.text, known.time { break }
            guard let j = json(line) else { continue }
            let type = j["type"] as? String
            guard type == "user" || type == "assistant", !backdated(j) else { continue }
            let m = j["message"] as? [String: Any] ?? [:]
            guard !ClaudeCodeState.isCommand(j) else { continue }
            if ClaudeCodeState.isPlaceholder(j) {
                if !known.stop { (lastStop, known.stop) = ("end_turn", true) }
                continue
            }
            let content = m["content"]
            if !known.time, let time = date(j["timestamp"]) { (lastTimestamp, known.time) = (time, true) }
            if type == "user" {
                let isResult = (content as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } == true
                if j["queueTranscriptOnly"] as? Bool != true {
                    if !known.role { (lastRole, known.role) = (isResult ? "tool" : "user", true) }
                    if !known.text, !isResult { isAnswered = true }
                }
                known.stop = true
            } else {
                if !known.role { (lastRole, known.role) = ("assistant", true) }
                if !known.stop, let stop = m["stop_reason"] as? String { (lastStop, known.stop) = (stop, true) }
                if !known.text, case let lineTexts = texts(content), !lineTexts.isEmpty {
                    (lastText, known.text) = (lineTexts.joined(separator: "\n"), true)
                }
            }
        }
        // A schedule's run cut before its first word is still that task's latest.
        guard !lastText.isEmpty || firstPrompt != nil || origin?.kind == .scheduled else { return nil }
        // Among its last messages is one that says how it ended; bookkeeping can follow by the hundred.
        var turn = ClaudeCodeState()
        for line in Array(tail.reversed().lazy.filter(speaks).prefix(10)).reversed() {
            if let j = json(line), !backdated(j), let time = date(j["timestamp"]) { turn.noteEnd(j, at: time) }
        }
        let started = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        var ended = turn.unsettled ?? turn.ended
        if let end = ended, ClaudeOrigin.isCopied(end, from: origin, file: started) || end.brokeOff && ClaudeOrigin.isElsewhere(url) { ended = nil }
        // Asked where the end would be told, and of the whole file: their message can lie megabytes
        // before that end (5 of the 40 runs they went on with in 45 days, 2026-12-24).
        let goneOnWith = origin?.kind == .scheduled && ended?.stoppedShort != false && isAnsweredBeforeTheirs(url)
        return LedgerEntry(source: .claude, id: url.deletingPathExtension().lastPathComponent, cwd: cwd ?? "",
                           originator: nil, title: customTitle ?? aiTitle, firstPrompt: firstPrompt, lastText: lastText,
                           isAnswered: isAnswered, lastRole: lastRole, lastStop: lastStop, codexState: nil,
                           lastTimestamp: lastTimestamp, modified: modified,
                           started: started, ended: ended,
                           goneOnWith: goneOnWith,
                           isChat: isChat(url, of: .claude, asking: lastText), box: openBox(in: tail),
                           isProgram: origin?.kind == .program)
    }

    /// The next-step box its last turn ended with, as the notch keeps one: until the user says
    /// something, or Claude begins another turn.
    static func openBox(in tail: [Data]) -> ClaudeInputRequest? {
        var next: String?
        for line in tail.reversed() {
            if has(line, #""type":"queued_command""#) {
                let origin = (json(line)?["attachment"] as? [String: Any])?["origin"] as? [String: Any]
                if origin?["kind"] as? String == "human" { return nil }
            }
            guard has(line, #""role":"user""#) || has(line, #""role":"assistant""#), let j = json(line) else { continue }
            // Sent on by a Stop hook, what follows is the same turn's.
            if ClaudeCodeState.isSentOn(j) { next = nil }
            guard !backdated(j), let m = j["message"] as? [String: Any], m["model"] as? String != "<synthetic>" else { continue }
            guard m["role"] as? String == "assistant" else {
                if j["queueTranscriptOnly"] as? Bool != true, !ClaudeCodeState.isCommand(j), ClaudeCodeState.isSaid(m) { return nil }
                continue
            }
            let id = m["id"] as? String
            if m["stop_reason"] as? String == "end_turn", next != nil, next != id { return nil }
            if let box = (m["content"] as? [[String: Any]])?.last(where: { $0["name"] as? String == "mcp__ccd_turn__wrap_up" }) {
                return ClaudeInputRequest.wrapUp(id: box["id"] as? String ?? "", input: box["input"])
            }
            next = id
        }
        return nil
    }

    /// Whether a reply stands before the user's last message. A run they only had to tell to go on
    /// has delivered nothing yet.
    private static func isAnsweredBeforeTheirs(_ url: URL) -> Bool {
        var theyWrote = false
        return JSONLTail.newest(in: url, holding: [#""turnOrigin":"human""#, #""stop_reason":"end_turn""#]) { line in
            if line["turnOrigin"] as? String == "human" { theyWrote = true }
            guard theyWrote, let message = line["message"] as? [String: Any], TurnEnd.claude(message, at: .distantPast) != nil else { return nil }
            return true
        } == true
    }

    // MARK: Codex

    static func isProgramRun(originator: String?) -> Bool {
        originator?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "codex_exec"
    }

    private static func codexMetadata(_ head: [Data]) -> [String: Any] {
        head.prefix(5).lazy.compactMap(json).first { $0["type"] as? String == "session_meta" }?["payload"] as? [String: Any] ?? [:]
    }

    private static func completionText(_ payload: [String: Any]) -> String? {
        guard let text = payload["last_agent_message"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func codexMessageText(_ payload: [String: Any]) -> String? {
        let text = (payload["content"] as? [[String: Any]] ?? [])
            .filter { ["output_text", "text"].contains($0["type"] as? String ?? "") }
            .compactMap { $0["text"] as? String }.joined()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    static func readCodex(_ url: URL, modified: Date) -> LedgerEntry? {
        guard let (head, tail, _) = lines(of: url) else { return nil }
        let metadata = codexMetadata(head)
        guard !CodexSession.isAutomaticReview(metadata) else { return nil }
        let id = metadata["id"] as? String
        let cwd = metadata["cwd"] as? String
        let originator = metadata["originator"] as? String
        var state: String?
        var ended: TurnEnd?
        var lastText = ""
        var lastTimestamp: Date?
        for line in tail {
            guard let j = json(line) else { continue }
            let p = j["payload"] as? [String: Any] ?? [:]
            switch p["type"] as? String {
            case "task_started":
                state = "started"
                lastText = ""
            case "turn_aborted":
                state = nil
                ended = nil
                lastText = ""
            case "task_complete":
                state = "complete"
                ended = date(j["timestamp"]).flatMap { TurnEnd.codex(p, at: $0) }
                if let answer = completionText(p) { lastText = answer }
            case "message" where j["type"] as? String == "response_item" && p["role"] as? String == "assistant":
                if let text = codexMessageText(p) { lastText = text }
            default: break
            }
            lastTimestamp = CodexActivityScan.activityDate(json: j) ?? lastTimestamp
        }
        // A long turn's start can lie before what was read.
        if state == nil, CodexActivityScan.isTurnOpen(in: url) { state = "started" }
        if state == "started" { ended = lastTimestamp.map { .brokenOff(at: $0) } }
        return LedgerEntry(source: .codex, id: id ?? url.deletingPathExtension().lastPathComponent, cwd: cwd ?? "",
                           originator: originator, title: nil, firstPrompt: nil, lastText: lastText, lastRole: nil, lastStop: nil,
                           codexState: state, lastTimestamp: lastTimestamp, modified: modified, ended: ended,
                           // A long thread's later page ("…_<page>.jsonl") lacks its earlier calls.
                           isChat: !url.lastPathComponent.contains("_") && isChat(url, of: .codex, asking: lastText),
                           isProgram: CodexSession.isProgram(source: metadata["source"] as? String ?? "", originator: originator ?? ""))
    }

    // MARK: Antigravity

    /// `brain/<conversation id>/.system_generated/logs/transcript_full.jsonl` (`GeminiTranscript`
    /// has its format); nil for a subagent's. Its name and folder come from `named`.
    static func readGemini(_ url: URL, modified: Date) -> LedgerEntry? {
        guard !GeminiTranscript.isSubagent(url), let (head, tail, _) = lines(of: url) else { return nil }
        let firstPrompt = head.lazy.compactMap(json)
            .first { $0["type"] as? String == "USER_INPUT" }
            .flatMap { $0["content"] as? String }.map(GeminiTranscript.userRequest)
        var lastRole: String?
        var lastText = ""
        var lastTimestamp: Date?
        var ended: TurnEnd?
        for line in tail {
            guard let j = json(line), let type = j["type"] as? String else { continue }
            lastTimestamp = date(j["created_at"]) ?? lastTimestamp
            ended = nil
            let content = (j["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch type {
            case "USER_INPUT":
                lastRole = "user"
                lastText = ""
            case "PLANNER_RESPONSE":
                let answers = GeminiTranscript.isAnswer(j) && !content.isEmpty
                lastRole = answers ? "assistant" : "tool"
                if answers {
                    lastText = content
                    ended = lastTimestamp.map { TurnEnd(at: $0) }
                }
            default:
                if j["source"] as? String == "MODEL" { lastRole = "tool" }
            }
        }
        guard !lastText.isEmpty || firstPrompt != nil else { return nil }
        let id = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        return LedgerEntry(source: .gemini, id: id, cwd: "", originator: nil, title: nil, firstPrompt: firstPrompt,
                           lastText: lastText, lastRole: lastRole, lastStop: nil, codexState: nil,
                           lastTimestamp: lastTimestamp, modified: modified, ended: ended,
                           isChat: isChat(url, of: .gemini, asking: lastText))
    }

    // MARK: A night's end

    /// How a transcript stood at `until`: its last line by then, and its last assistant text,
    /// read back from where the lines after it begin (each agent's lines and times as the readers
    /// above take them), however much came after: a morning's work wrote 92 MB after one night
    /// (2026-12-08). An answer further back than 8 MB from there is left out. Nil when nothing
    /// in it was written by then.
    static func nightTurn(_ url: URL, _ agent: AgentKind, until: Date) -> (key: String, turn: NightTurn)? {
        if agent == .gemini, GeminiTranscript.isSubagent(url) { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        handle.seek(toFileOffset: 0)
        let first = split(handle.readData(ofLength: headBytes))
        // A line cut at the end of the read is left out.
        let head = size > UInt64(headBytes) ? Array(first.dropLast()) : first
        if agent == .codex, CodexSession.isAutomaticReview(codexMetadata(head)) { return nil }
        let end = nightEnd(handle, size: size, agent, until: until)
        for length: UInt64 in [UInt64(tailBytes), 8 * 1024 * 1024] {
            let start = end > length ? end - length : 0
            // From the byte before, to tell a line that begins there from one cut there, which
            // is left out.
            handle.seek(toFileOffset: start == 0 ? 0 : start - 1)
            let data = handle.readData(ofLength: Int(end - start) + (start == 0 ? 0 : 1))
            let lines = split(data).dropFirst(start > 0 && data.first != 0x0A ? 1 : 0)
            var when: Date?
            var text: String?
            for line in lines.reversed() {
                guard let j = json(line), let (time, said) = turnLine(j, agent), time <= until else { continue }
                if when == nil { when = time }
                if let said {
                    text = said
                    break
                }
            }
            // Found by then, with what it said, or read as far back as it goes.
            if let when, text != nil || start == 0 || length > tailBytes {
                return (key(url, agent, head), NightTurn(when: when, text: text ?? ""))
            }
            if start == 0 { return nil }
        }
        return nil
    }

    /// Where the lines written after `until` begin: at the first one with a later time, found by
    /// halving, since a transcript's times go up. In the last eight days' transcripts
    /// (2026-12-08) Codex's and Antigravity's never went back, and Claude's, its backdated lines
    /// passed over, went back 19 minutes at most: only a line written that soon after `until` can
    /// be taken for one before it.
    private static func nightEnd(_ handle: FileHandle, size: UInt64, _ agent: AgentKind, until: Date) -> UInt64 {
        // From `high` on, no timed line was written by `until`; `low` moves only to where one was.
        var low: UInt64 = 0
        var high = size
        while high - low > 64 * 1024 {
            let middle = low + (high - low) / 2
            if let first = firstTimed(handle, at: middle, size: size, agent), first.time <= until {
                low = middle
            } else {
                high = middle
            }
        }
        // Line by line from `low`: `high` can fall inside the morning's first line, of megabytes.
        return firstTimed(handle, at: low, size: size, agent, after: until)?.start ?? size
    }

    /// The first line with a time that starts at `offset` or after it (the rest of a line cut
    /// there passed over), with a later time than `after` if given: where it starts, and its
    /// time. The last line counts without a newline after it. Read a block at a time: a line
    /// with a screenshot in it runs to megabytes.
    private static func firstTimed(_ handle: FileHandle, at offset: UInt64, size: UInt64, _ agent: AgentKind,
                                   after: Date? = nil) -> (start: UInt64, time: Date)? {
        // A line starts at `offset` only right after a newline, so from the byte before it.
        var position = offset == 0 ? 0 : offset - 1
        handle.seek(toFileOffset: position)
        var start: UInt64? = offset == 0 ? 0 : nil
        var line = Data()
        func timed() -> Date? {
            guard let j = json(line), let (time, _) = turnLine(j, agent), after.map({ time > $0 }) ?? true else { return nil }
            return time
        }
        while position < size {
            let block = handle.readData(ofLength: 64 * 1024)
            if block.isEmpty { break }
            var from = block.startIndex
            while let newline = block[from...].firstIndex(of: 0x0A) {
                if let start {
                    line.append(block[from..<newline])
                    if let time = timed() { return (start, time) }
                    line.removeAll(keepingCapacity: true)
                }
                start = position + UInt64(newline - block.startIndex) + 1
                from = newline + 1
            }
            if start != nil { line.append(block[from...]) }
            position += UInt64(block.count)
        }
        if let start, let time = timed() { return (start, time) }
        return nil
    }

    /// A transcript line's time, and what the assistant said in it if it is an answer; nil for a
    /// line without a time (Claude's titles, its system lines) or with an earlier one
    /// (`backdated`).
    private static func turnLine(_ j: [String: Any], _ agent: AgentKind) -> (Date, String?)? {
        switch agent {
        case .claude:
            let type = j["type"] as? String
            let m = j["message"] as? [String: Any] ?? [:]
            guard type == "user" || type == "assistant", !backdated(j), !ClaudeCodeState.isCommand(j),
                  !ClaudeCodeState.isPlaceholder(j), let time = date(j["timestamp"]) else { return nil }
            guard type == "assistant" else { return (time, nil) }
            let said = texts(m["content"]).joined(separator: "\n")
            return (time, said.isEmpty ? nil : said)
        case .codex:
            guard let time = CodexActivityScan.activityDate(json: j) else { return nil }
            let p = j["payload"] as? [String: Any] ?? [:]
            if j["type"] as? String == "event_msg", p["type"] as? String == "task_complete" {
                return (time, completionText(p))
            }
            guard j["type"] as? String == "response_item", p["type"] as? String == "message",
                  p["role"] as? String == "assistant" else { return (time, nil) }
            return (time, codexMessageText(p))
        case .gemini:
            guard let time = date(j["created_at"]) else { return nil }
            let content = (j["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let answers = j["type"] as? String == "PLANNER_RESPONSE" && GeminiTranscript.isAnswer(j)
            return (time, answers && !content.isEmpty ? content : nil)
        }
    }

    /// The brief's id for a transcript's session, as the readers above name it.
    private static func key(_ url: URL, _ agent: AgentKind, _ head: [Data]) -> String {
        switch agent {
        case .claude:
            return "claude:" + url.deletingPathExtension().lastPathComponent
        case .codex:
            let id = codexMetadata(head)["id"] as? String
            return "codex:" + (id ?? url.deletingPathExtension().lastPathComponent)
        case .gemini:
            return "gemini:" + url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
        }
    }
}
