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
    /// What a press on it sends in the Claude app: its label, with its line under it.
    var message: String { [label, description].filter { !$0.isEmpty }.joined(separator: "\n") }
}

struct AgentInputQuestion: Equatable {
    let header: String
    let question: String
    let options: [AgentInputOption]
    var multiSelect = false
}

/// 等你 / 在办 / 已收尾: how a session stands, read in one place. The notch's count, the list's
/// order and wording, the reminder, the scan's pace, what holds an update back and the brief's
/// 待签 all go by it, so none of them can read the same session differently. Red is for 等你 alone,
/// what the user has to act on; everything else is the ordinary message box (the user, 2026-12-24).
enum SessionStanding: Equatable {
    /// 等你, stopped mid-turn: a permission or a question it can't go on without.
    case blocked
    /// 等你, turn over: it finished and left the user something to decide or to do.
    case asked
    /// 在办.
    case working
    /// Its turn is over and nothing of it is the user's to do: finished, answered, or 没收尾 with
    /// the rest the agent's own.
    case done

    var waitsOnYou: Bool { self == .blocked || self == .asked }
    /// Its turn isn't over: it works, or it stopped in the middle for the user. What rings
    /// again, can't be closed by hand, keeps the scan fast and holds an update back.
    var isUnderway: Bool { self == .blocked || self == .working }

    /// How a reply closes. The agents here end a task's reply with a status line (the user's
    /// `~/.claude/CLAUDE.md`): 收尾了 when it is all done and checked, 没收尾：… with what is left
    /// and who it waits for when it isn't. Its lines are what a row, a card and the brief say, in words
    /// without Markdown.
    enum Ending: Equatable {
        /// 收尾了, also when it goes on to ask about something further: 收尾的不弹出 (the user, 2026-12-21).
        case finished
        /// 没收尾：… and the list under it, with the rest the agent's own: it goes on by itself, or
        /// waits for another agent, a run, a set time.
        case goesOn(String)
        /// 没收尾：… that needs the user, or a last line that asks something.
        case open(String)
        /// Neither: an answer, an explanation, a chat.
        case plain

        /// The closing line of a turn that is over while the matter isn't.
        var line: String? {
            switch self {
            case .goesOn(let line), .open(let line): line
            case .finished, .plain: nil
            }
        }
    }

    /// Whether what a turn left open is still the user's to do or to answer: not once they put it
    /// away after it was said (撤案, `BillWithdrawals`).
    static func stillAsks(_ ending: Ending, saidAt: Date?, putAwayAt: Date?) -> Bool {
        guard case .open = ending else { return false }
        return putAwayAt.map { (saidAt ?? .distantPast) > $0 } ?? true
    }

    static func withoutTrailingCitations(_ reply: String) -> String {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("</oai-mem-citation>"),
              let block = text.range(of: "<oai-mem-citation>", options: .backwards) else { return text }
        return text[..<block.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// By its status line, wherever that stands: the Claude app has the next-step box's question
    /// written out once more under it (83 of 533 finished turns in 45 days stood red for that), and
    /// what is left often is a list under 没收尾 (2026-12-24). Without one, by a question on the last line.
    ///
    /// In a chat, a conversation that has used no tool (`isChat`), a closing question is only talk:
    /// nothing is being done that waits for the answer. One that ended on a remark with a question
    /// mark stood red as if it were to be answered (the user, 2026-12-24).
    static func ending(of reply: String?, inChat: Bool = false) -> Ending {
        guard let reply else { return .plain }
        let lines = lines(of: reply), last = lines.last.map(bare) ?? ""
        if let status = lines.indices.last(where: { word(of: lines[$0]) != nil && !isInCode($0, of: lines) }) {
            if word(of: lines[status]) == "收尾了" { return .finished }
            // A question under it is what the user has to answer.
            if status < lines.count - 1, asks(last) { return .open(words(last)) }
            let left = lines[status...].map(bare).filter { !$0.isEmpty }.reduce("") { said, line in
                said + (said.last.map("：:。；;，,！!？?".contains) == false ? "；" : "") + line
            }
            return goesOn(left) ? .goesOn(words(left)) : .open(words(left))
        }
        return !inChat && asks(last) ? .open(words(last)) : .plain
    }

    /// 收尾了 or 没收尾, where a line says it as its status; not a sentence that only begins that way
    /// (没收尾的也算), nor one in a list, a quotation or a code block (`isInCode`), where the word is an example.
    private static func word(of line: Substring) -> Substring? {
        guard !["- ", "* ", "+ ", ">"].contains(where: line.drop(while: \.isWhitespace).hasPrefix) else { return nil }
        let line = line.drop(while: marks.contains), word = line.prefix(3)
        guard word == "收尾了" || word == "没收尾", line.dropFirst(3).first?.isLetter != true else { return nil }
        return word
    }

    private static func isInCode(_ place: Int, of lines: [Substring]) -> Bool {
        !lines[..<place].filter { $0.drop(while: \.isWhitespace).hasPrefix("```") }.count.isMultiple(of: 2)
    }

    /// Whether a conversation has used no tool so far. Its transcript is read from the start, up to
    /// the first call: 1,103 of them in 0.27 s, 24 without one (2026-12-24). A call is looked for as
    /// its agent writes it; one that a message only quotes has its quotation marks escaped there.
    static func isChat(_ transcript: URL, of agent: AgentKind) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return false }
        defer { try? handle.close() }
        let call = switch agent {
        case .claude: Data(#""type":"tool_use""#.utf8)
        case .codex: Data(#"_call""#.utf8)
        case .gemini: Data(#""tool_calls":[{"#.utf8)
        }
        var read = Data()
        while let chunk = autoreleasepool(invoking: { try? handle.read(upToCount: 256 * 1024) }), !chunk.isEmpty {
            // With the end of the last piece: a call can lie across two.
            read = read.suffix(call.count - 1) + chunk
            if read.range(of: call) != nil { return false }
        }
        return true
    }

    /// Whether 没收尾：… leaves the rest to the agent: it says that the work goes on, and puts
    /// nothing to the user. A line that does neither, or both, is the user's: one that needs them
    /// must never pass for news. Of the user's 329 such replies in 45 days, 128 go on by themselves
    /// (2026-12-24); all of them were red until then.
    private static func goesOn(_ line: String) -> Bool {
        let said = line.replacing(quotationOrLink, with: "")
        guard !said.contains(questionMark), !line.contains(sayOrPress) else { return false }
        let rest = said.replacing(userSpared, with: "")
        return !rest.replacing(userNamed, with: "").contains(userNeeded) && (rest != said || rest.contains(underway))
    }

    /// 不用你操作, 不用等你: named only to be left out of it. Not 你不用改代码，把线插上就行.
    private static let userSpared = #/(?:[不无](?:用|必|需要?)?(?:等|要)?(?:你|您|用户|本人)|[你您](?:现在|暂时)?(?:不用|不需要|无需))(?=操作|操心|管|做|动|处理|决定|确认|等|再|[，。；、\s]|$)|(?:不用|不必|不需要?|无需)(?:手动|人工|亲自|亲手)/#
    /// 把结果给你, 发到你邮箱, 帮你改, 你的主页: named with nothing to do. 再请你定, and 给你看，你定了再印:
    /// not before the rest is done. And 我再手动核对: the agent's own hands.
    private static let userNamed = #/(?:(?:^|[^留交])给|再[^，。；]{0,10}交给|[发传送]到|告诉|通知|[帮替]|再请|再让|再一起请)[你您](?:手机|邮箱|看|过目)?(?:[，、]\s*[你您][^，。；]{1,8}[了完过后]再)?|(?:^|[^等要靠得差缺看由])[你您]的|我(?:会|再|来|先|自己)?(?:手动|人工|亲自|亲手)/#
    /// 回「继续」我接着做, 点「允许」后自动继续.
    private static let sayOrPress = #/(?:点|按|选|回|回复|说|输入)(?:一下|一句|个)?「[^」]{1,12}」[，,]?\s*(?:我|就|后|之后|再|即可)/#
    private static let userNeeded = try! Regex([
        "[你您]", "(?:等待?|要|剩|靠|由|得|的是|麻烦)(?:用户|本人)", #"[：。；]\s*请"#, "发我|告诉我|说一声",
        // 选一版, 定了用哪版; what only a person can press, plug in or read off.
        "[选挑](?:一|哪|定|好)|[定用][^，。；]{0,3}哪", "点一下|点开就|系统设置(?!页)|[把拿用]手机|在\\s*(?:手机|iPhone)\\s*上(?:点|开|装|选|按|激活)",
        "重启[^，。；]{0,4}电脑|电脑[^，。；]{0,4}重启|(?:等|输|填|收到|要)[^，。；]{0,8}验证码",
        // What can't go on.
        "(?:没有?|不再?|无法|不能|未能?)(?:继续|接着|自动)", "手动|人工|亲自|亲手",
        // 没登录, 要在 Chrome 里授权, 登录后继续. An agent confirms and answers as well (等 Codex 确认): no
        // name may stand before those.
        "\(waits)(?:[A-Za-z][A-Za-z0-9 .]*[^：，。；A-Za-z]{0,6})?(?:\(humanAct))", "\(waits)(?:\(sharedAct))",
        "(?:\(humanAct)|\(sharedAct))(?:之?后|完|了|过|好)",
    ].joined(separator: "|"))
    private static let waits = "(?:等待?|需要?|还差|要|待|卡在|未|没有?)[^：，。；A-Za-z]{0,6}"
    private static let humanAct = "登录(?!页)|扫码|签字|签署|付款|支付|充值|授权|允许|批准|审批|拍板|点头|激活"
    private static let sharedAct = "签名|确认|同意|放行|答复|回答|回复"
    private static let underway = #/接着|继续|自动|还在|正在|在做|在后台|在跑|(?:[：，。；、在还先需要只仍]|建议)\s*等|(?:完|过了)(?:就|再|我|，我)|回来后/#

    /// Whether a closing line asks the user something, anywhere in it: four closing questions in
    /// ten go on with how to answer (「要上线吗？回「上线」或「先不上线」。」; 450 of 1093 in three
    /// weeks, 2026-12-21). A question that is only quoted, a link's title or address isn't one.
    private static func asks(_ line: String) -> Bool {
        guard line.contains("？") || line.contains("?") else { return false }
        return line.replacing(quotationOrLink, with: "").contains(questionMark)
    }

    private static let quotationOrLink = #/\[[^\]]*\]\([^)]*\)|「[^」]*」|『[^』]*』|“[^”]*”|"[^"]*"/#
    private static let questionMark = #/？|\?(?![A-Za-z0-9=&%/_-])/#

    /// A reply's first line that has words in it.
    static func headline(of text: String) -> String? {
        lines(of: text).lazy.map(bare).first { !$0.isEmpty }.map(words)
    }

    /// By bytes: going through the characters takes twice as long, over 4,951 replies.
    private static func lines(of reply: String) -> [Substring] {
        withoutTrailingCitations(reply).utf8.split { $0 == 10 || $0 == 13 }.map(Substring.init)
    }

    /// What Markdown puts around a line.
    private static let marks: Set<Character> = ["#", "*", ">", "-", "`", "_", " ", "\t"]
    private static func bare(_ line: Substring) -> String {
        String(line.drop(while: marks.contains).reversed().drop(while: marks.contains).reversed())
    }

    /// A line without the Markdown in it, a link down to its words.
    private static func words(_ line: String) -> String {
        line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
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
    /// Nothing ended it: what ran it went away in the middle of it, by then at the latest. Told as
    /// a finish is, never in red (the user, 2026-12-24). A record from before has none.
    var brokeOffAt: Date?

    /// A turn that broke off. Silence never says so, nor that the user stopped one: only that
    /// nothing is left that could go on with it.
    static func brokenOff(at last: Date, by gone: Date? = nil) -> TurnEnd {
        TurnEnd(at: last, brokeOffAt: max(last, gone ?? last))
    }
    /// How long a broken-off turn waits to be told. The apps go on with most by themselves: the
    /// Claude app 5 to 23 s after it is back, ChatGPT 64 to 67 s after the Mac's restart cut it
    /// (all 8 since 2026-12-03).
    static let takenUpWithin: TimeInterval = 120

    var brokeOff: Bool { brokeOffAt != nil }
    /// From when on it can be known how it ended: a look before that saw it at work.
    var knownFrom: Date { brokeOffAt ?? at }
    /// Its work isn't done: told of a schedule's turn too, whose finish is no news.
    var stoppedShort: Bool { failed || brokeOff }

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
    var inChat = false

    var ending: SessionStanding.Ending { SessionStanding.ending(of: answer, inChat: inChat) }
    /// What the dropdown says: the 没收尾：… that needs the user, or the question it closes on.
    var leftOpen: String? {
        guard case .open(let line) = ending else { return nil }
        return line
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
    /// How many more there were.
    var left = 0

    /// Of each kind: a long replacement shows what went and what came.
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
            if line.hasPrefix("+") {
                lines.append(Line(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-") {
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
        // A file ends in a line break, which begins no line of its own.
        return (text.hasSuffix("\n") ? text.dropLast() : text[...]).split(separator: "\n", omittingEmptySubsequences: false).map {
            Line(kind: kind, text: String($0.prefix(maxLineLength)))
        }
    }

    private static func make(file: String, lines: [Line]) -> ToolChange? {
        guard !lines.isEmpty else { return nil }
        var room: [Kind: Int] = [:]
        let shown = lines.filter { line in
            room[line.kind, default: maxLines] -= 1
            return room[line.kind, default: 0] >= 0
        }
        return ToolChange(file: file, lines: shown, left: lines.count - shown.count)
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
