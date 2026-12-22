import Foundation

/// The agents the notch follows. One type everywhere, switched over in full, so a new agent
/// doesn't compile until every place says what it does with it.
enum AgentKind: Sendable {
    case claude, codex
    /// Antigravity (`GeminiManager`).
    case gemini

    var name: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Antigravity"
        }
    }

    /// The brief's mark beside a session; Antigravity's is the one its app button has.
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .gemini: "atom"
        }
    }
}

struct AgentInputOption: Equatable {
    let label: String
    let description: String
}

struct AgentInputQuestion: Equatable {
    let header: String
    let question: String
    let options: [AgentInputOption]
    var multiSelect = false
}

/// 等你 / 在办 / 已收尾: how a session stands, read in one place. The notch's count, the list's
/// order and wording, the reminder, the scan's pace, what holds an update back and the brief's
/// 待签 all go by it, so none of them can read the same session differently.
enum SessionStanding: Equatable {
    /// 等你, stopped mid-turn: a permission or a question it can't go on without.
    case blocked
    /// 等你, turn over: it finished and left a next step to choose.
    case asked
    /// 在办.
    case working
    /// 已收尾: finished, nothing asked.
    case done

    var waitsOnYou: Bool { self == .blocked || self == .asked }
    /// Its turn isn't over: it works, or it stopped in the middle for the user. What rings
    /// again, can't be closed by hand, keeps the scan fast and holds an update back.
    var isUnderway: Bool { self == .blocked || self == .working }

    /// How a reply closes. The agents here end a task's reply with a status line (the user's
    /// `~/.claude/CLAUDE.md`): 收尾了 when it is all done and checked, 没收尾：… with what is left
    /// and who it waits for when it isn't.
    enum Ending: Equatable {
        /// 收尾了, also when it goes on to ask about something further: 收尾的不弹出 (the user, 2026-12-21).
        case finished
        /// 没收尾：…, or a last line that asks something: the turn is over but the matter isn't.
        case open(String)
        /// Neither: an answer, an explanation.
        case plain
    }

    static func withoutTrailingCitations(_ reply: String) -> String {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("</oai-mem-citation>"),
              let block = text.range(of: "<oai-mem-citation>", options: .backwards) else { return text }
        return text[..<block.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func ending(of reply: String?) -> Ending {
        guard let reply else { return .plain }
        let text = withoutTrailingCitations(reply)
        let start = text.lastIndex(where: \.isNewline).map { text.index(after: $0) } ?? text.startIndex
        let line = text[start...].trimmingCharacters(in: CharacterSet(charactersIn: "#*>-`_ \t"))
        if line.hasPrefix("收尾了") { return .finished }
        return line.hasPrefix("没收尾") || asks(line) ? .open(line) : .plain
    }

    /// Whether a closing line asks the user something, anywhere in it: four closing questions in
    /// ten go on with how to answer (「要上线吗？回「上线」或「先不上线」。」; 450 of 1093 in three
    /// weeks, 2026-12-21). A question that is only quoted, a link's title or address isn't one.
    private static func asks(_ line: String) -> Bool {
        guard line.contains("？") || line.contains("?") else { return false }
        return line.replacing(quotationOrLink, with: "").contains(questionMark)
    }

    private static let quotationOrLink = #/\[[^\]]*\]\([^)]*\)|「[^」]*」|『[^』]*』|“[^”]*”|"[^"]*"/#
    private static let questionMark = #/？|\?(?![A-Za-z0-9=&%/_-])/#

    /// A reply's first line that has words in it, with Markdown markers stripped and a link
    /// down to its words.
    static func headline(of text: String) -> String? {
        for line in withoutTrailingCitations(text).split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*>-`_ \t"))
            if !text.isEmpty {
                return text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                    .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            }
        }
        return nil
    }
}

/// How a session's last turn ended. Its state has none while a turn runs, nor after one the user
/// stopped. Read from the transcript, so it is there after a relaunch too (`UnseenFinishes`).
struct TurnEnd: Codable, Equatable, Sendable {
    /// Its last line's own time.
    let at: Date
    /// An error stopped it.
    var failed = false
    /// Codex's id for the turn, which its own read marks go by.
    var turn: String?

    /// The Claude message that ends its turn: the reply, out in full. Claude Code's own "No
    /// response requested." ends none: nothing was answered.
    static func claude(_ message: [String: Any], at date: Date) -> TurnEnd? {
        guard let stop = message["stop_reason"] as? String, ["end_turn", "max_tokens"].contains(stop),
              message["model"] as? String != "<synthetic>",
              (message["content"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "text" }) == true
        else { return nil }
        return TurnEnd(at: date)
    }

    /// A Codex turn's last event; none for one the user stopped (`turn_aborted`).
    static func codex(_ event: [String: Any], at date: Date) -> TurnEnd? {
        guard event["type"] as? String == "task_complete" else { return nil }
        return TurnEnd(at: date, failed: event["error"].map { !($0 is NSNull) } ?? false, turn: event["turn_id"] as? String)
    }
}

/// A turn that just finished normally: the 완료 드롭다운 shows it when it leaves something to the
/// user, else the wing's tick, whose click opens its session.
struct CompletedTurn: Equatable {
    let id = UUID()
    let sessionId: String
    /// The final answer text as written.
    let answer: String
    let elapsed: TimeInterval?

    /// What the dropdown says: the answer's 没收尾：…, or the question it closes on.
    var leftOpen: String? {
        guard case .open(let line) = SessionStanding.ending(of: answer) else { return nil }
        return SessionStanding.headline(of: line)
    }
}

/// What an editing tool changed, for the 세션 화면's diff: the removed and added lines,
/// taken from the tool's own input (no file is read), capped so history stays small.
struct ToolChange: Equatable {
    enum Kind { case removed, added }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    let file: String
    let lines: [Line]

    static let maxLines = 60
    private static let maxLineLength = 200

    /// Claude's Edit, MultiEdit and Write.
    static func claude(toolName: String, input: Any?) -> ToolChange? {
        guard let input = input as? [String: Any], let path = input["file_path"] as? String else { return nil }
        var lines: [Line] = []
        switch toolName {
        case "Edit":
            lines = edit(input["old_string"] as? String, input["new_string"] as? String)
        case "MultiEdit":
            for edit in input["edits"] as? [[String: Any]] ?? [] {
                lines += self.edit(edit["old_string"] as? String, edit["new_string"] as? String)
            }
        case "Write":
            lines = split(input["content"] as? String, .added)
        default:
            return nil
        }
        return make(file: path, lines: lines)
    }

    /// Codex's patch: `*** Update File:` headers and +/- lines. Newer Codex calls it from
    /// inside an `exec` script (`tools.apply_patch("*** Begin Patch\\n…")`), escaped as a
    /// string literal, so the patch is cut out and unescaped first.
    static func patch(_ text: String) -> ToolChange? {
        guard let start = text.range(of: "*** Begin Patch") else { return nil }
        var body = String(text[start.lowerBound...])
        if let end = body.range(of: "*** End Patch") { body = String(body[..<end.upperBound]) }
        if !body.contains("\n") {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        var file = ""
        var lines: [Line] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                if file.isEmpty { file = String(line.dropFirst(prefix.count)) }
            }
            if line.hasPrefix("+"), !line.hasPrefix("+++") {
                lines.append(Line(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                lines.append(Line(kind: .removed, text: String(line.dropFirst())))
            }
        }
        return make(file: file, lines: lines)
    }

    private static func edit(_ old: String?, _ new: String?) -> [Line] {
        split(old, .removed) + split(new, .added)
    }

    private static func split(_ text: String?, _ kind: Kind) -> [Line] {
        guard let text, !text.isEmpty else { return [] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map {
            Line(kind: kind, text: String($0.prefix(maxLineLength)))
        }
    }

    private static func make(file: String, lines: [Line]) -> ToolChange? {
        guard !lines.isEmpty else { return nil }
        return ToolChange(file: file, lines: Array(lines.prefix(maxLines)))
    }
}

/// How long a tool ran, as its row and the closed wing print it: "850ms", "12.3s", "2m 5s".
/// One wording for Claude's, Codex's and Antigravity's tools.
enum ToolDuration {
    static func text(milliseconds ms: Int) -> String {
        if ms < 1000 { return "\(ms)ms" }
        if ms < 60000 { return String(format: "%.1fs", Double(ms) / 1000.0) }
        return "\(ms / 60000)m \(ms / 1000 % 60)s"
    }
}

/// The editor a name points to: Claude's `ideName`, a Codex thread's `originator` or `source`.
/// `SessionAppDestination` opens it; a Codex thread one started is the user's, not a program's
/// (`CodexSession.isProgram`).
enum EditorName: Equatable, Sendable {
    case antigravity, cursor, windsurf, zed, vscode

    init?(_ name: String) {
        let name = name.lowercased()
        if name.contains("antigravity") {
            self = .antigravity
        } else if name.contains("cursor") {
            self = .cursor
        } else if name.contains("windsurf") {
            self = .windsurf
        } else if name.contains("zed") {
            self = .zed
        } else if name.contains("vscode") || name.contains("visual studio code") || name == "code" {
            self = .vscode
        } else {
            return nil
        }
    }
}
