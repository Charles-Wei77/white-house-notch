import Foundation

/// The folder line of a 세션 줄: which folder the conversation works in (the user, 2026-12-14:
/// 在哪个文件夹下，对话名字叫什么，我一看就明白；没在文件夹工作的就写无文件夹).
enum SessionFolder: Equatable {
    /// One of the user's folders, by its name.
    case project(String)
    /// A worktree of one (Claude's `<project>/.claude/worktrees/…`, Codex's `~/.codex/worktrees/<x>/<project>`).
    case copy(of: String)
    /// No folder of the user's: the desktop app's scratch folders, a session's scratchpad, a
    /// schedule's own folder, the folder Codex makes for each thread, the home folder, a temporary one.
    case none

    init(path: String, home: String = NSHomeDirectory()) {
        var path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        // `/tmp` and `/var` lead into `/private`: resolved paths have it, the transcripts don't.
        if path == "/private/tmp" || path.hasPrefix("/private/tmp/") || path.hasPrefix("/private/var/") {
            path.removeFirst("/private".count)
        }
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        if let worktrees = path.range(of: "/.claude/worktrees/") {
            let project = URL(fileURLWithPath: String(path[..<worktrees.lowerBound])).lastPathComponent
            self = project.isEmpty ? .none : .copy(of: project)
            return
        }
        let codexWorktrees = home + "/.codex/worktrees/"
        if path.hasPrefix(codexWorktrees) {
            let parts = path.dropFirst(codexWorktrees.count).split(separator: "/")
            self = parts.count >= 2 ? .copy(of: String(parts[1])) : .none
            return
        }
        let scratch = [home + "/Library/Application Support/Claude/scratch-workspaces/",
                       home + "/.claude/scheduled-tasks/", home + "/Documents/Codex/",
                       home + "/.local/state/codex-dispatch/", "/tmp/", "/var/folders/"]
        let name = URL(fileURLWithPath: path).lastPathComponent
        if path.isEmpty || path == "/" || path == "/tmp" || path == home || name.isEmpty
            || scratch.contains(where: path.hasPrefix) {
            self = .none
        } else {
            self = .project(name)
        }
    }

    var label: String {
        switch self {
        case .project(let name): name
        case .copy(let name): L("\(name) (사본)", "\(name) (copy)", "\(name)（副本）")
        case .none: Self.noFolder
        }
    }

    static var noFolder: String { L("폴더 없음", "No folder", "无文件夹") }
}

extension ClaudeOrigin {
    /// What the folder line says of who started the session; nothing for the user's own.
    var label: String? {
        switch kind {
        case .user: nil
        case .scheduled: L("예약 작업", "Scheduled", "定时任务")
        case .hub: L("자동화 허브가 보냄", "Sent by the hub", "中台派来")
        case .session, .program: StartingSession.label(startedBy: startedBy, program: kind == .program)
        }
    }
}

/// The session that started another (`ClaudeOrigin.Kind.session`, `.program`, a `codex exec`):
/// the Claude transcript with a line, dated in the ten minutes before the other began, holding
/// what only its starter wrote there — the scratch folder the run works in, the title it was
/// started under, its first words (2026-12-14: two rows named "scratchpad" were another
/// session's `claude -p` checks, and nothing said whose). Read off the main thread, once per
/// session; on a miss the row says only that a session or a program started it.
enum StartingSession {
    static func label(startedBy: String?, program: Bool) -> String {
        if let startedBy { return L("「\(startedBy)」에서 시작", "Started by “\(startedBy)”", "由「\(startedBy)」发起") }
        return program ? L("백그라운드 실행", "Run in the background", "后台运行")
            : L("다른 세션에서 시작", "Started by another session", "由其他会话发起")
    }

    /// "/s/<id>/scratchpad": a session's own scratch folder, where its `claude -p` or `codex exec` runs.
    static func scratchpad(in cwd: String) -> String? {
        guard cwd.hasPrefix("/tmp/claude-") || cwd.hasPrefix("/private/tmp/claude-"),
              let s = cwd.range(of: "/s/"),
              let pad = cwd.range(of: "/scratchpad", range: s.upperBound..<cwd.endIndex) else { return nil }
        let id = cwd[s.upperBound..<pad.lowerBound]
        guard !id.isEmpty, !id.contains("/") else { return nil }
        return "/s/\(id)/scratchpad"
    }

    /// What to look for, as the starter's transcript would hold it: in its JSON, a title is a
    /// `"title":` field and the first words sit inside a quoted string.
    static func marks(cwd: String, title: String?, prompt: String?) -> [Data] {
        var marks: [String] = []
        if let pad = scratchpad(in: cwd) { marks.append(pad) }
        if let title, !title.isEmpty, let quoted = json(title) { marks.append("\"title\":" + quoted) }
        if var words = prompt {
            if words.hasSuffix("…") { words.removeLast() }
            words = String(words.prefix(40))
            if words.count >= 6, let quoted = json(words) { marks.append(String(quoted.dropFirst().dropLast())) }
        }
        return marks.map { Data($0.utf8) }
    }

    private static func json(_ text: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]),
              let array = String(data: data, encoding: .utf8) else { return nil }
        return String(array.dropFirst().dropLast())
    }

    /// Of `files` (newest first), the first but `own` with a line holding a mark and dated from
    /// ten minutes before `born` to a minute after: a later mention (a session looking into
    /// this one) doesn't count.
    static func find(marks: [Data], born: Date, in files: [URL], own: URL?) -> URL? {
        guard !marks.isEmpty else { return nil }
        let window = born.addingTimeInterval(-600)...born.addingTimeInterval(60)
        for file in files where file.standardizedFileURL != own?.standardizedFileURL {
            guard let data = try? Data(contentsOf: file, options: .alwaysMapped) else { continue }
            if hasLine(in: data, holding: marks, within: window) { return file }
        }
        return nil
    }

    static func hasLine(in data: Data, holding marks: [Data], within window: ClosedRange<Date>) -> Bool {
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
            guard let base = bytes.baseAddress else { return false }
            for mark in marks where !mark.isEmpty {
                var offset = 0
                while offset < bytes.count {
                    let hit = mark.withUnsafeBytes { needle in
                        memmem(base + offset, bytes.count - offset, needle.baseAddress!, needle.count)
                    }
                    guard let hit else { break }
                    let at = base.distance(to: UnsafeRawPointer(hit))
                    var start = at
                    while start > 0, bytes[start - 1] != 0x0A { start -= 1 }
                    var end = at
                    while end < bytes.count, bytes[end] != 0x0A { end += 1 }
                    if let date = timestamp(in: UnsafeRawBufferPointer(rebasing: bytes[start..<end])),
                       window.contains(date) { return true }
                    offset = end + 1
                }
            }
            return false
        }
    }

    /// A transcript line's own date: its last `"timestamp":"…"` (the line's, after its message).
    private static func timestamp(in line: UnsafeRawBufferPointer) -> Date? {
        let key = Array(#""timestamp":""#.utf8)
        guard line.count > key.count, let base = line.baseAddress else { return nil }
        var found: Int?
        var offset = 0
        while offset < line.count,
              let hit = key.withUnsafeBytes({ memmem(base + offset, line.count - offset, $0.baseAddress!, key.count) }) {
            let at = base.distance(to: UnsafeRawPointer(hit))
            found = at + key.count
            offset = at + 1
        }
        guard let start = found else { return nil }
        var end = start
        while end < line.count, line[end] != UInt8(ascii: "\"") { end += 1 }
        guard let text = String(bytes: line[start..<end], encoding: .utf8) else { return nil }
        return fractional.date(from: text) ?? plain.date(from: text)
    }

    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plain = ISO8601DateFormatter()

    /// What the row calls the starter: its name, else the first line it was asked, else its folder.
    static func name(of transcript: URL) -> String? {
        if let title = ClaudeCodeManager.latestTitle(in: transcript), !title.isEmpty, title != "New session" {
            return title
        }
        if let prompt = ClaudeOrigin.read(file: transcript)?.prompt { return prompt }
        return nil
    }

    /// Claude's transcripts, under the user's own home (as `ClaudeCodeManager` reads them).
    static var claudeProjects: URL {
        let home = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".claude/projects")
    }

    /// The Claude transcripts written since `since`, newest first: where a starter can be.
    static func transcripts(in projectsDir: URL, since: Date) -> [URL] {
        ClaudeCodeManager.projectFolders(in: projectsDir)
            .flatMap(\.transcripts)
            .filter { $0.modified >= since }
            .sorted { $0.modified > $1.modified }
            .map(\.url)
    }
}
