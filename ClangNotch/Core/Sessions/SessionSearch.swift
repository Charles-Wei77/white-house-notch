import Foundation
import SQLite3

/// 搜索会话 (the user, 2026-12-14: 万一有遗漏，我凭借话题或者关键词能找到): every Claude
/// conversation and Codex thread on this Mac, by its name, its folder and its words — what the
/// user asked and what the agent answered, not what tools printed. The transcripts here come to
/// 11 GB and their words to 0.5% of that (measured 2026-12-14), so the words are kept in an index
/// in Caches, and a search reads only what was written since. Codex packs threads older than a
/// week or so as `.jsonl.zst`; those aren't read, as the session list doesn't read them either.
actor SessionSearchIndex {
    static let shared = SessionSearchIndex()

    enum Agent: String, Codable, Sendable { case claude, codex }

    /// One conversation's words and what names it, as read so far.
    struct Entry: Codable, Sendable {
        var agent: Agent
        /// The Claude transcript's name, or the Codex thread id.
        var id: String
        /// Bytes of the file taken in: up to the end of its last whole line.
        var read: Int = 0
        var modified: Date = .distantPast
        var cwd = ""
        var title: String?
        var hubRule: String?
        var prompt: String?
        var last: Date = .distantPast
        /// What was said, a message a line.
        var words = ""
        /// A thread Codex runs for itself (a command reviewer, a subagent): not searched.
        var hidden = false

        init(agent: Agent, id: String) {
            self.agent = agent
            self.id = id
        }
    }

    struct Hit: Identifiable, Equatable, Sendable {
        let agent: Agent
        let id: String
        let name: String?
        let cwd: String
        let last: Date
        /// Where the words matched, cut down to a line.
        let snippet: String?
    }

    // Off the shared threads: the first search reads every transcript, for a while.
    private let queue = DispatchSerialQueue(label: "com.charles.whitehousenotch.session-search", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var dirty = false
    /// Files are looked at again only this long after the last look: not on every key.
    private var refreshedAt: Date?
    /// The agents that look read.
    private var refreshedFor: Set<Agent> = []
    /// Codex's own names for its threads, read with the files: a thread is searched by it too.
    private var codexNames: [String: String] = [:]

    private let store: URL
    private let claudeProjects: URL
    private let codexSessions: URL
    private let codexState: URL

    /// The folders are this Mac's own; a check passes its own.
    init(store: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.charles.whitehousenotch", isDirectory: true)
            .appendingPathComponent("SessionSearch.jsonl"),
         claudeProjects: URL = StartingSession.claudeProjects,
         codex: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")) {
        self.store = store
        self.claudeProjects = claudeProjects
        codexSessions = codex.appendingPathComponent("sessions")
        codexState = codex.appendingPathComponent("state_5.sqlite")
    }

    /// A conversation's words past this are not kept: one went to megabytes of the same report.
    private static let wordsLimit = 4 << 20

    /// No index yet: the first search reads every transcript, which takes a while.
    nonisolated func isFirstBuild() -> Bool { !FileManager.default.fileExists(atPath: store.path) }

    /// The conversations of `agents` with every word of `query` in their name, folder or words:
    /// the ones whose name or folder has them first, then the rest, newest first, `limit` in all.
    /// Letters match in either case. An agent turned off in Settings is not searched: the app
    /// reads its sessions only while it is on (2026-12-14).
    func search(_ query: String, agents: Set<Agent> = [.claude, .codex], limit: Int = 40) -> [Hit] {
        let terms = query.split(whereSeparator: \.isWhitespace).map { Self.folded(String($0)) }
        guard !terms.isEmpty, !agents.isEmpty else { return [] }
        if !loaded { load() }
        if refreshedAt.map({ -$0.timeIntervalSinceNow > 60 }) ?? true || agents != refreshedFor {
            refresh(agents)
            refreshedAt = Date()
            refreshedFor = agents
            let threads = Set(entries.values.lazy.filter { $0.agent == .codex && !$0.hidden }.map(\.id))
            codexNames = agents.contains(.codex) ? Self.codexNames(Array(threads), in: codexState) : [:]
        }
        var named: [Entry] = []
        var said: [Entry] = []
        var seen = Set<String>()
        for entry in entries.values.sorted(by: { $0.last > $1.last }) where !entry.hidden && agents.contains(entry.agent) {
            // A Codex thread picked up again can have two files.
            guard !seen.contains(entry.id) else { continue }
            let name = entry.agent == .codex ? codexNames[entry.id] : nil
            let head = [name, entry.title, entry.hubRule, entry.prompt, entry.cwd].compactMap { $0 }.joined(separator: "\n")
            if terms.allSatisfy({ Self.offset(of: $0, in: head) != nil }) {
                named.append(entry)
                seen.insert(entry.id)
            } else if named.count + said.count < limit,
                      terms.allSatisfy({ Self.offset(of: $0, in: head) != nil || Self.offset(of: $0, in: entry.words) != nil }) {
                said.append(entry)
                seen.insert(entry.id)
            }
        }
        let found = (named + said).prefix(limit)
        return found.map { entry in
            let name: String? = switch entry.agent {
            case .claude: [entry.title, entry.hubRule, entry.prompt].compactMap { $0 }
                .first { !$0.isEmpty && $0 != "New session" }
            case .codex: codexNames[entry.id] ?? entry.prompt
            }
            let snippet = terms.lazy.compactMap { Self.snippet(of: $0, in: entry.words) }.first
            return Hit(agent: entry.agent, id: entry.id, name: name, cwd: entry.cwd,
                       last: entry.last == .distantPast ? entry.modified : entry.last, snippet: snippet)
        }
    }

    /// Saves what was read and lets it go: the field closed. The next search loads it again.
    func release() {
        save()
        entries = [:]
        codexNames = [:]
        loaded = false
        refreshedAt = nil
    }

    // MARK: - Reading

    /// Takes in what `agents` wrote since the last look. What an agent turned off wrote is
    /// neither read nor kept.
    private func refresh(_ agents: Set<Agent>) {
        var seen = Set<String>()
        if agents.contains(.claude) {
            for transcript in ClaudeCodeManager.projectFolders(in: claudeProjects).flatMap(\.transcripts) {
                seen.insert(transcript.url.path)
                update(transcript.url.path, agent: .claude, id: transcript.id)
            }
        }
        if agents.contains(.codex) {
            let rollouts = FileManager.default.enumerator(at: codexSessions, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles])
            while let file = rollouts?.nextObject() as? URL {
                let name = file.lastPathComponent
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
                seen.insert(file.path)
                // "rollout-<time>-<thread id>.jsonl"; the first line says it again.
                update(file.path, agent: .codex, id: String(name.dropLast(6).suffix(36)))
            }
        }
        let gone = entries.keys.filter { !seen.contains($0) }
        for path in gone { entries[path] = nil }
        if !gone.isEmpty { dirty = true }
        // The first build is long: kept at once, not only when the field closes.
        if dirty, isFirstBuild() { save() }
    }

    private func update(_ path: String, agent: Agent, id: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        let size = Int(info.st_size)
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                            + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
        var entry = entries[path] ?? Entry(agent: agent, id: id)
        guard entry.read != size || entry.modified != modified else { return }
        // Shorter than what was read: written anew.
        if size < entry.read { entry = Entry(agent: agent, id: id) }
        // Each file's mapping and parsed lines go when it's done, not when the build is.
        autoreleasepool {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return }
            let read = entry.read
            entry.read = Self.eachLine(of: data, from: read) { line, start in
                switch agent {
                case .claude: takeClaude(line, into: &entry)
                case .codex: takeCodex(line, first: start == 0, into: &entry)
                }
            }
        }
        entry.modified = modified
        entries[path] = entry
        dirty = true
    }

    /// Every whole line from `start` on, with where it begins. Returns where the last one ends.
    private static func eachLine(of data: Data, from start: Int = 0, _ take: (UnsafeRawBufferPointer, Int) -> Void) -> Int {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return start }
            var start = start
            while start < bytes.count, let newline = memchr(base + start, 0x0A, bytes.count - start) {
                let end = UnsafeRawPointer(newline) - base
                take(UnsafeRawBufferPointer(start: base + start, count: end - start), start)
                start = end + 1
            }
            return start
        }
    }

    private static let customTitle = Array(#"{"type":"custom-title""#.utf8)
    private static let aiTitle = Array(#"{"type":"ai-title""#.utf8)
    private static let relocated = Array(#"{"type":"relocated""#.utf8)
    private static let userMark = Array(#""type":"user""#.utf8)
    private static let assistantMark = Array(#""type":"assistant""#.utf8)
    private static let textMark = Array(#""type":"text""#.utf8)
    private static let toolResultMark = Array(#""type":"tool_result""#.utf8)

    /// Most lines are tools at work: only names, prompts and replies with text are parsed.
    private func takeClaude(_ line: UnsafeRawBufferPointer, into entry: inout Entry) {
        let named = Self.starts(line, with: Self.customTitle) || Self.starts(line, with: Self.aiTitle)
        let moved = Self.starts(line, with: Self.relocated)
        guard named || moved
                || (Self.has(line, Self.userMark) && !Self.has(line, Self.toolResultMark))
                || (Self.has(line, Self.assistantMark) && Self.has(line, Self.textMark)),
              let json = JSONLine.object(Data(line)) else { return }
        let type = json["type"] as? String
        if type == "custom-title" || type == "ai-title" {
            if let title = json["customTitle"] as? String ?? json["aiTitle"] as? String { entry.title = title }
            return
        }
        if let folder = ClaudeCodeManager.movedTo(json) { entry.cwd = folder }
        guard type == "user" || type == "assistant" else { return }
        if entry.cwd.isEmpty, let cwd = json["cwd"] as? String { entry.cwd = cwd }
        // The summary a compacted conversation goes on from was said by nobody: eighty of them had
        // filled the longest one's `wordsLimit`, and none of what was said there since was found.
        guard json["isMeta"] as? Bool != true, json["isCompactSummary"] as? Bool != true,
              let message = json["message"] as? [String: Any] else { return }
        if let stamp = json["timestamp"] as? String, let date = JSONLDate.parse(stamp) { entry.last = max(entry.last, date) }
        var text: String
        if let string = message["content"] as? String {
            text = string
        } else if let blocks = message["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        } else {
            return
        }
        if type == "user" {
            while let open = text.range(of: "<system-reminder>"),
                  let close = text.range(of: "</system-reminder>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            }
            if entry.prompt == nil, let first = ClaudeOrigin.firstLine(of: text) {
                entry.prompt = first
                entry.hubRule = ClaudeOrigin.hubRule(in: text)
            }
        }
        keep(text, in: &entry)
    }

    private static let metaMark = Array(#""session_meta""#.utf8)
    /// What was said: `user_message` and `agent_message` events, which Codex Desktop now writes as
    /// completed `UserMessage` and `AgentMessage` items instead (43 of 44 threads here, 2026-12-14).
    /// Not its `response_item` messages: the user's carry the AGENTS.md and context put before them.
    private static let saidMarks = [#""user_message""#, #""agent_message""#, #""UserMessage""#, #""AgentMessage""#]
        .map { Array($0.utf8) }

    private func takeCodex(_ line: UnsafeRawBufferPointer, first: Bool, into entry: inout Entry) {
        let isMeta = first && Self.has(line, Self.metaMark)
        guard isMeta || Self.saidMarks.contains(where: { Self.has(line, $0) }),
              let json = JSONLine.object(Data(line)),
              let payload = json["payload"] as? [String: Any] else { return }
        if json["type"] as? String == "session_meta" {
            if let id = payload["id"] as? String { entry.id = id }
            entry.cwd = payload["cwd"] as? String ?? ""
            let source = payload["source"] as? [String: Any]
            entry.hidden = CodexSession.isAutomaticReview(payload) || source?["subagent"] != nil
            return
        }
        guard json["type"] as? String == "event_msg" else { return }
        let said: String?
        let asked: Bool
        switch payload["type"] as? String {
        case "user_message", "agent_message":
            said = payload["message"] as? String
            asked = payload["type"] as? String == "user_message"
        case "item_completed":
            let item = payload["item"] as? [String: Any]
            let kind = item?["type"] as? String
            guard kind == "UserMessage" || kind == "AgentMessage" else { return }
            said = (item?["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
            asked = kind == "UserMessage"
        default:
            return
        }
        guard let message = said else { return }
        if let stamp = json["timestamp"] as? String, let date = JSONLDate.parse(stamp) { entry.last = max(entry.last, date) }
        if asked, entry.prompt == nil {
            entry.prompt = ClaudeOrigin.firstLine(of: message)
        }
        keep(message, in: &entry)
    }

    private func keep(_ text: String, in entry: inout Entry) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, entry.words.utf8.count < Self.wordsLimit else { return }
        entry.words += text.replacingOccurrences(of: "\n", with: " ") + "\n"
    }

    private static func has(_ line: UnsafeRawBufferPointer, _ mark: [UInt8]) -> Bool {
        guard let base = line.baseAddress else { return false }
        return mark.withUnsafeBytes { memmem(base, line.count, $0.baseAddress, mark.count) != nil }
    }

    private static func starts(_ line: UnsafeRawBufferPointer, with mark: [UInt8]) -> Bool {
        line.count >= mark.count && zip(line, mark).allSatisfy { $0 == $1 }
    }

    // MARK: - Matching

    /// The term's bytes with its letters lowered, as `offset(of:in:)` takes them.
    static func folded(_ term: String) -> [UInt8] {
        term.utf8.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }
    }

    /// Where a `folded` term first is in `text`, in bytes; letters match in either case.
    static func offset(of term: [UInt8], in text: String) -> Int? {
        var text = text
        return text.withUTF8 { offset(of: term, in: UnsafeRawBufferPointer($0)) }
    }

    static func offset(of term: [UInt8], in bytes: UnsafeRawBufferPointer) -> Int? {
        guard let first = term.first else { return 0 }
        guard bytes.count >= term.count, let base = bytes.baseAddress else { return nil }
        let other = (0x61...0x7A).contains(first) ? first - 0x20 : first
        let last = bytes.count - term.count
        var at = 0
        while at <= last {
            if first == other {
                // Not a letter (Chinese, digits): the C library finds the candidates.
                guard let hit = memchr(base + at, Int32(first), last - at + 1) else { return nil }
                at = UnsafeRawPointer(hit) - base
            } else {
                let byte = bytes[at]
                guard byte == first || byte == other else { at += 1; continue }
            }
            var index = 1
            while index < term.count {
                var byte = bytes[at + index]
                if (0x41...0x5A).contains(byte) { byte |= 0x20 }
                guard byte == term[index] else { break }
                index += 1
            }
            if index == term.count { return at }
            at += 1
        }
        return nil
    }

    /// The line where the term is, cut to some words either side.
    static func snippet(of term: [UInt8], in words: String) -> String? {
        var words = words
        return words.withUTF8 { utf8 -> String? in
            let bytes = UnsafeRawBufferPointer(utf8)
            guard let at = offset(of: term, in: bytes) else { return nil }
            var start = at
            while start > 0, at - start < 48, bytes[start - 1] != 0x0A { start -= 1 }
            let cutBefore = start > 0 && bytes[start - 1] != 0x0A
            var end = at + term.count
            while end < bytes.count, end - at < 160, bytes[end] != 0x0A { end += 1 }
            let cutAfter = end < bytes.count && bytes[end] != 0x0A
            // Whole characters only.
            while start < at, (bytes[start] & 0xC0) == 0x80 { start += 1 }
            while end > at + term.count, end < bytes.count, (bytes[end] & 0xC0) == 0x80 { end -= 1 }
            let text = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[start..<end]), as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            return (cutBefore ? "…" : "") + text + (cutAfter ? "…" : "")
        }
    }

    /// The names the Codex app shows for these threads (`threads.name`, else its title).
    private static func codexNames(_ ids: [String], in db: URL) -> [String: String] {
        guard !ids.isEmpty, let handle = ReadOnlyDatabase.open(db) else { return [:] }
        defer { sqlite3_close(handle) }
        let sql = "SELECT id, name, title FROM threads WHERE id IN (\(Array(repeating: "?", count: ids.count).joined(separator: ",")))"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in ids.enumerated() { sqlite3_bind_text(statement, Int32(index + 1), id, -1, transient) }
        var names: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0).map({ String(cString: $0) }) else { continue }
            let name = sqlite3_column_text(statement, 1).map { String(cString: $0) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !name.isEmpty {
                names[id] = name
            } else if let title = sqlite3_column_text(statement, 2).map({ String(cString: $0) }),
                      let made = CodexManager.threadName(fromTitle: title) {
                names[id] = made
            }
        }
        return names
    }

    // MARK: - Keeping

    /// A conversation to a line. As one property list the whole index went through a single buffer
    /// grown step by step, which the system doesn't get back once it is freed: 83 MB more after
    /// every search (macOS 27.2.1, measured 2026-12-25).
    private struct Saved: Codable {
        let path: String
        let entry: Entry
    }

    private func load() {
        loaded = true
        // The index as it was kept until then, the summaries in it.
        try? FileManager.default.removeItem(at: store.deletingPathExtension().appendingPathExtension("plist"))
        guard let data = try? Data(contentsOf: store, options: .alwaysMapped) else { return }
        let decoder = JSONDecoder()
        _ = Self.eachLine(of: data) { line, _ in
            autoreleasepool {
                guard let saved = try? decoder.decode(Saved.self, from: Data(line)) else { return }
                entries[saved.path] = saved.entry
                // Swift's own text, so matching walks the bytes without converting them.
                entries[saved.path]?.words.makeContiguousUTF8()
            }
        }
    }

    private func save() {
        guard dirty else { return }
        let part = store.appendingPathExtension("part")
        try? FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: part.path, contents: nil),
              let file = try? FileHandle(forWritingTo: part) else { return }
        let encoder = JSONEncoder()
        do {
            for (path, entry) in entries {
                try autoreleasepool {
                    try file.write(contentsOf: encoder.encode(Saved(path: path, entry: entry)))
                    try file.write(contentsOf: Data([0x0A]))
                }
            }
            try file.close()
            if rename(part.path, store.path) == 0 { dirty = false }
        } catch {
            // No room on the disk: the index stays as it was.
            try? file.close()
            try? FileManager.default.removeItem(at: part)
        }
    }
}
