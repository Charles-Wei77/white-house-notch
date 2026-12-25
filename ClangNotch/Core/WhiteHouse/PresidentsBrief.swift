import AppKit
import Combine
import os
import SwiftUI

// MARK: - Departments

/// A cabinet department: sessions are filed under the first one whose keyword appears in
/// their folder or title.
struct BriefDepartment: Identifiable, Equatable {
    let id: String
    let english: String
    let chinese: String
    let keywords: [String]
    /// The card's top rule and badge.
    let hex: UInt32

    var color: Color { BriefPalette.departmentColor(hex) }

    /// The departments, each with the keywords it has when `brief.json` names none for it.
    /// A keyword is looked for as written, anywhere in the text: a short everyday word here
    /// would file unrelated sessions.
    static let defaults: [BriefDepartment] = [
        .init(id: "treasury", english: "Department of the Treasury", chinese: "财政部",
              keywords: ["finance", "Finance", "budget", "invoice", "财务", "预算", "报表", "账单", "报销"], hex: 0x2f6b4f),
        .init(id: "labor", english: "Department of Labor", chinese: "劳工部",
              keywords: ["hiring", "recruit", "interview", "Interview", "career", "Career", "招聘", "面试", "简历"], hex: 0x8a5a2b),
        .init(id: "education", english: "Department of Education", chinese: "教育部",
              keywords: ["courses", "coursework", "homework", "lecture", "syllabus", "课程", "作业", "论文", "讲义"], hex: 0x34548f),
        .init(id: "commerce", english: "Department of Commerce", chinese: "商务部",
              keywords: ["customer", "Customer", "ecommerce", "storefront", "Shopify", "订单", "电商", "客户", "店铺"], hex: 0x6b4f8a),
        .init(id: "dni", english: "Director of National Intelligence", chinese: "国家情报总监",
              keywords: ["research", "Research", "news", "News", "briefing", "调研", "新闻", "资讯", "情报"], hex: 0x1f3b5a),
        .init(id: "ostp", english: "Office of Science & Technology Policy", chinese: "科技政策办公室",
              keywords: ["skill", "Skill", "MCP", "plugin", "Plugin", "插件", ".claude", ".codex"], hex: 0x26727f),
        .init(id: "press", english: "Press Secretary", chinese: "新闻秘书",
              keywords: ["blog", "Blog", "website", "Website", "press release", "发布", "网站", "主页", "博客"], hex: 0x9b2335),
        .init(id: "archives", english: "National Archives", chinese: "国家档案馆",
              keywords: ["Obsidian", "obsidian", "notes", "Notes", "Vault", "vault", "笔记", "知识库"], hex: 0x6b6250),
    ]
    static let all = defaults.map { $0.with(keywords: BriefConfig.shared.departments[$0.id]) }
    static let unassigned = BriefDepartment(id: "unassigned", english: "Office of Administration", chinese: "白宫办公厅",
                                            keywords: [], hex: 0x8a8578)
    static let everyone = all + [unassigned]

    /// The department with `own` for its keywords; as it is when there are none of its own.
    func with(keywords own: [String]?) -> BriefDepartment {
        own.map { BriefDepartment(id: id, english: english, chinese: chinese, keywords: $0, hex: hex) } ?? self
    }

    /// Folders whose sessions are not shown: the workspaces `brief.json` lists as ended, and
    /// agent-autoloop's own, whose work shows in the autoloop section.
    static let closed = BriefConfig.shared.closedWorkspaces + [".agent-autoloop/"]

    /// Sessions agent-autoloop started itself: its work already shows in the autoloop section,
    /// so they stay out of the cabinet (2026-11-18, user: 藏起来).
    static func isAutoloopRun(title: String) -> Bool { title.hasPrefix("Agent 自动化中台按规则") }

    static func classify(_ texts: String?...) -> String {
        let parts = texts.compactMap { $0 }.filter { !$0.isEmpty }
        return BriefText.remembered(BriefTextKey(.department, parts)) {
            let blob = parts.joined(separator: " ")
            return all.first { dep in dep.keywords.contains { blob.contains($0) } }?.id ?? unassigned.id
        } ?? unassigned.id
    }

    /// A card goes where its rule or scheduled task belongs: what it's about may mention any
    /// other department's work. Only a rule that names none is filed by the card's words.
    static func classify(_ card: AutoloopCard) -> String {
        let byRule = classify(card.rule)
        return byRule == unassigned.id ? classify(card.title, card.about) : byRule
    }

    static func named(_ id: String) -> BriefDepartment { everyone.first { $0.id == id } ?? unassigned }
}

// MARK: - Text helpers

/// What `BriefText` remembers a result by: which treatment, and the texts as Foundation hashes
/// them (a long text's length and ends). Hashing every character of the session texts again on
/// each rebuild cost as much as cleaning them had.
struct BriefTextKey: Hashable {
    enum Treatment: Hashable { case short(Int), leftOpen, department, timeSaid }
    let treatment: Treatment
    let texts: [NSString]

    init(_ treatment: Treatment, _ texts: [String]) {
        self.treatment = treatment
        self.texts = texts.map { $0 as NSString }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(treatment)
        for text in texts { hasher.combine(text.hash) }
    }

    static func == (a: Self, b: Self) -> Bool {
        a.treatment == b.treatment && a.texts.count == b.texts.count
            && zip(a.texts, b.texts).allSatisfy { $0.isEqual($1) }
    }
}

enum BriefText {
    // Compiled once. A new NSRegularExpression for every text on every rebuild was a quarter of
    // the brief's main-thread time (2026-12-10).
    private static let markdownLink = regex("\\[([^\\]]*)\\]\\((?:<[^>\\n]*>|[^)]*)\\)")
    private static let address = regex("(https?|obsidian|file)://\\S+")
    private static let webAddress = regex("https?://\\S+|obsidian://\\S+")
    private static let marks = regex("[#*`>|_]+")
    /// A Codex automation's report (`<heartbeat>…<message>…</message></heartbeat>`): its message.
    private static let heartbeat = regex("(?s)<heartbeat>.*?<message>(.*?)</message>.*")
    /// A table's rule row and a list item's marker, which read as "------" and "- " once flat.
    private static let layout = regex("(?m)^[ \\t|:]*-{3,}[ \\t|:-]*$|^[ \\t]*[-+][ \\t]+")
    private static let spaces = regex("\\s+")

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static func replace(_ text: String, _ regex: NSRegularExpression, _ template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// Results by text: every rebuild cleans the same few hundred texts again. Emptied when it
    /// grows past a few thousand, which only happens over days of new sessions.
    private static let memo = OSAllocatedUnfairLock(initialState: [BriefTextKey: String?]())

    static func remembered(_ key: BriefTextKey, _ make: () -> String?) -> String? {
        if let hit = memo.withLock({ $0[key] }) { return hit }
        let value = make()
        memo.withLock { cache in
            if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
            cache[key] = value
        }
        return value
    }

    static func short(_ text: String?, _ limit: Int = 90) -> String {
        remembered(BriefTextKey(.short(limit), [text ?? ""])) {
            // Markdown links keep only their text; bare addresses go.
            var t = replace(SessionStanding.withoutTrailingCitations(ReplyBlock.namingFiles(text ?? "")), heartbeat, "$1")
            t = replace(t, layout, "")
            t = replace(t, markdownLink, "$1")
            t = replace(t, address, "")
            t = replace(t, marks, "")
            t = replace(t, spaces, " ").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.count <= limit ? t : String(t.prefix(limit - 1)) + "…"
        } ?? ""
    }

    /// What a session's last reply leaves to the user, as the notch counts it: its 没收尾：… or the
    /// question it closes on (`SessionStanding.ending`).
    static func leftOpen(_ text: String?, inChat: Bool = false) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return remembered(BriefTextKey(.leftOpen, [text, inChat ? "chat" : ""])) {
            guard case .open(let line) = SessionStanding.ending(of: text, inChat: inChat) else { return nil }
            return line.hasPrefix("没收尾") ? short(line, 110) : question(in: line)
        }
    }

    /// A closing line from its question on. One that goes on with how to answer counts from the
    /// question, else the last sentence is it.
    private static func question(in line: String) -> String {
        let line = replace(replace(line, markdownLink, "$1"), webAddress, "").trimmingCharacters(in: .whitespaces)
        let marks: Set<Character> = ["？", "?"], stops: Set<Character> = ["。", "！", "!", "；", ";"]
        let endsOnIt = line.last.map(marks.contains) == true
        let mark = endsOnIt ? line.endIndex : line.firstIndex(where: marks.contains) ?? line.endIndex
        let start = line[..<mark].lastIndex(where: stops.contains).map(line.index(after:)) ?? line.startIndex
        return short(String(line[start...]), 110)
    }

    /// 请求授权：Bash · git push.
    static func permission(_ tool: String, _ detail: String) -> String {
        (["请求授权"] + [[tool, short(detail, 90)].filter { !$0.isEmpty }.joined(separator: " · ")].filter { !$0.isEmpty })
            .joined(separator: "：")
    }

    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let d = max(0, now.timeIntervalSince(date))
        if d < 60 { return "刚刚" }
        if d < 3600 { return "\(Int(d / 60)) 分钟" }
        if d < 86_400 { return "\(Int(d / 3600)) 小时" }
        return "\(Int(d / 86_400)) 天"
    }

    /// 刚刚, or N 分钟前.
    static func since(_ date: Date, now: Date = Date()) -> String {
        let ago = ago(date, now: now)
        return ago == "刚刚" ? ago : ago + "前"
    }

    /// 已候 N 分钟.
    static func waited(_ date: Date, now: Date = Date()) -> String {
        let d = max(0, now.timeIntervalSince(date))
        if d < 60 { return "已候不足 1 分钟" }
        return "已候 \(ago(date, now: now))"
    }

    static func folder(of cwd: String) -> String {
        if cwd.contains("scratch-workspaces") { return "临时会话" }
        if cwd.contains("/Documents/Codex/") { return "Codex 临时目录" }
        // Not a file URL's: making one asks the disk whether the folder is there, for each session.
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty || name == "/" ? "—" : name
    }

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func tilde(_ path: String) -> String {
        path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: - Snapshot

enum BriefStatus: Int { case waiting = 0, working = 1, idle = 2
    var label: String {
        switch self {
        case .waiting: "待签"
        case .working: "在办"
        case .idle: "已汇报"
        }
    }
}

/// One Claude, Codex or Antigravity session as the brief shows it.
struct BriefSession: Identifiable, Equatable {
    let id: String
    let source: AgentKind
    let conversationId: String
    let title: String
    let folder: String
    let dept: String
    var status: BriefStatus
    let routine: Bool
    let question: String?
    let summary: String
    let ts: Date
    /// The manager's session while the notch follows it; nil for one only the ledger has.
    let liveClaude: ClaudeSession?
    let liveCodex: CodexSession?
    var liveGemini: GeminiSession? = nil
    /// How its last turn ended. nil for a standing order's run that the user has gone on with.
    var ended: TurnEnd? = nil
    /// Whether that turn has come to an end isn't settled yet: it still counts as under way.
    var isOpen = false
    /// When it was started, where the ledger knows.
    var started: Date? = nil

    /// What stopped its last turn short of an end; nil where nothing did.
    var cutShort: String? {
        guard status == .idle, let ended, ended.stoppedShort else { return nil }
        return ended.failed ? "出错停下了" : "中断了"
    }

    /// The same session with another status (撤案 turns a waiting one quiet).
    func with(status: BriefStatus) -> BriefSession {
        var session = self
        session.status = status
        return session
    }

    /// The same session as it stood when a night ended (`NightTurn`), for 夜里处理的事项.
    func asOf(_ turn: NightTurn) -> BriefSession {
        BriefSession(id: id, source: source, conversationId: conversationId, title: title, folder: folder, dept: dept,
                     status: .idle, routine: routine, question: nil, summary: BriefText.short(turn.text, 120),
                     ts: turn.when, liveClaude: liveClaude, liveCodex: liveCodex, liveGemini: liveGemini)
    }

    /// 打开 App for a desktop app's session, 前往会话 for a terminal or editor.
    @MainActor var jumpTitle: String {
        if let liveClaude {
            let state = ClaudeCodeManager.shared.sessionStates[liveClaude.id]
            let dest = SessionAppDestination.claude(entrypoint: state?.entrypoint ?? .unknown, ideName: liveClaude.ideName)
            return dest == .claude || dest == nil ? "打开 App" : "前往会话"
        }
        if let liveCodex {
            return CodexManager.shared.appDestination(for: liveCodex) == .codex ? "打开 App" : "前往会话"
        }
        if let liveGemini {
            return GeminiManager.shared.destination(for: liveGemini.id) == .antigravity ? "打开 App" : "前往会话"
        }
        return "打开 App"
    }
}

extension PermissionRequestItem {
    /// 准许 is for what the bill shows to its end (`BriefBill.quote`), by the rule of the notch's card.
    @MainActor var canApproveInBrief: Bool {
        text.action(blockedByRisk: !risks.isEmpty, allowUnread: AppSettings.shared.permissionAllowUnread,
                    expanded: false, seenEnd: false) == .allow
    }

    /// Why it can't be, in the bill's words.
    @MainActor var briefNote: String? {
        if canApproveInBrief { return nil }
        if !risks.isEmpty { return "有风险迹象，请回原会话确认" }
        return text.isTooLong ? "命令过长，请回原会话确认" : "这里显示不全，请在刘海的权限卡上看完再批"
    }
}

/// What a waiting session asks, and whether the brief can answer it in place.
enum SessionAsk: Equatable {
    /// AskUserQuestion; answerable while its hook waits on the app.
    case claudeQuestion(ClaudeInputRequest, sessionId: String, answerable: Bool)
    /// The desktop app's next-step box; answerable while its Stop hook waits (实验功能), `sending`
    /// for the seconds an answer is being typed there.
    case claudeNextStep(ClaudeInputRequest, sessionId: String, answerable: Bool, sending: Bool = false)
    case codexQuestion(CodexInputRequest, sessionId: String, answerable: Bool)
    /// A tool approval; `item` while the notch still holds it.
    case permission(PermissionRequestItem?)
    /// What its last message leaves open (`BriefText.leftOpen`): answered in the session itself.
    case text

    // Session rows persist across requests. Picks and typed replies belong to just one request.
    var requestID: String? {
        switch self {
        case .claudeQuestion(let request, _, _), .claudeNextStep(let request, _, _, _): request.id
        case .codexQuestion(let request, _, _): request.id
        case .permission(let item): item?.id.uuidString
        case .text: nil
        }
    }
}

struct BriefBill: Identifiable, Equatable {
    enum Kind: Equatable {
        case autoloop(AutoloopCard)
        case session(BriefSession, SessionAsk)
    }

    let id: String
    let since: Date
    let dept: String
    let kind: Kind
}

extension BriefBill {
    /// It and what it asks now: a session's bill keeps its id from one request to the next.
    var question: [String?] {
        if case .session(_, let ask) = kind { return [id, ask.requestID] }
        return [id]
    }

    /// What the card shows of it: the card's text, or what the session asks.
    var quote: String? {
        switch kind {
        case .autoloop(let card): return card.plan == nil ? card.body : nil
        case .session(let session, let ask):
            switch ask {
            case .claudeNextStep(let request, _, _, _):
                let recap = request.recap.map { BriefText.short($0, 220) }
                let q = request.questions.first?.question ?? session.question ?? ""
                return [recap, q].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            case .claudeQuestion(let request, _, _):
                return request.questions.count > 1 ? nil : (request.questions.first?.question ?? session.question)
            case .codexQuestion(let request, _, _):
                return request.questions.count > 1 ? nil : (request.questions.first?.question ?? session.question)
            case .permission(let item?) where item.text.isWhole:
                return "请求授权：\(item.toolName)\n" + item.text.lines.joined(separator: "\n")
            case .permission, .text:
                return session.question
            }
        }
    }

    /// Nothing of a permission is cut.
    var quoteLineLimit: Int? {
        if case .session(_, .permission) = kind { return nil }
        return 7
    }

    /// AUTOLOOP · 法案 #12, CLAUDE CODE · 下一步.
    var sourceLabel: String {
        switch kind {
        case .autoloop(let card):
            let kind = card.plan != nil ? "计划" : card.isAsk ? "法案" : card.isNotice ? "简报" : "备忘"
            return "AUTOLOOP · \(kind) #\(abs(card.id))"
        case .session(let session, let ask):
            let what: String = switch ask {
            case .permission: "请求授权"
            case .claudeNextStep: "下一步"
            case .claudeQuestion, .codexQuestion: "提问"
            case .text: "等你回话"
            }
            return "\(session.source.name.uppercased()) · \(what)"
        }
    }
}

struct BriefRoutine: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let isAutoloop: Bool
    let stale: Bool
    /// Its latest run came to its end and left what it is there to write.
    var isDone = false
    let state: String
    /// Where its writings are, for the ones that write something to read.
    var shelf: ReadingShelf? = nil
}

struct BriefAlert: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
}

struct BriefCabinetCard: Identifiable, Equatable {
    let department: BriefDepartment
    let sessions: [BriefSession]
    var id: String { department.id }
    var waiting: Int { sessions.filter { $0.status == .waiting }.count }
    var working: Int { sessions.filter { $0.status == .working }.count }
}

/// 夜里处理的事项: one thing from the night, listed for the user to read in the morning.
struct OvernightItem: Identifiable, Equatable {
    enum Kind: Equatable {
        /// Still on the desk, waiting for a signature.
        case bill(BriefBill)
        /// A card from the night that is off the desk now.
        case card(AutoloopPastCard)
        /// A round of the hub that ended in the night.
        case run(AutoloopRun)
        /// A standing order's run, with its writings when it has some.
        case routine(BriefSession, ReadingShelf?)
        /// Any other session that did something in the night.
        case session(BriefSession)
    }

    /// What `Overnight.seen` keeps.
    let id: String
    let when: Date
    let kind: Kind
    let seen: Bool

    /// Waits on the user, or went wrong: its label is red.
    var pressing: Bool {
        switch kind {
        case .bill: return true
        case .run(let run): return run.failed
        default: return false
        }
    }
}

struct OvernightDigest: Equatable {
    let night: AwaySpan
    let items: [OvernightItem]
    var unread: Int { items.filter { !$0.seen }.count }
}

struct BriefSnapshot: Equatable {
    var bills: [BriefBill] = []
    var cabinet: [BriefCabinetCard] = []
    var routines: [BriefRoutine] = []
    var alerts: [BriefAlert] = []
    var workingCount = 0
    var busyDepartments = 0
    var autoloopAvailable = false
    var autoloopSummary = AutoloopSummary()
    /// 已撤案 N at the end of the bills.
    var withdrawnToday = 0
    var ledgerLoaded = false
    var updatedAt = Date()
    /// The last night away, while it is fresh and something happened in it.
    var overnight: OvernightDigest?
    /// What the page shows that its data alone doesn't decide, as of `updatedAt`: the clock
    /// (更新于 HH:mm, 已候 N 分钟, N 分钟前), where each session opens (打开 App or 前往会话), and
    /// whether the notch answers next steps.
    var shownLive: [String] = []

    static let minute: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}

// MARK: - Model

/// The brief window's data: the notch's own managers for everything live (who works, who
/// asks, how to answer and where to go), agent-autoloop's status for the cards and rules, and
/// `BriefLedger` for the quiet sessions of the last days. Lives with the window, which closing
/// only hides; it follows all that only while the window shows (`start`, `stop`).
@MainActor
final class PresidentsBriefModel: ObservableObject {
    @Published private(set) var snapshot = BriefSnapshot()
    /// A short line after an action (已送出 / 没送成…).
    @Published var toast: String?
    /// The standing order whose writings are open over the brief.
    @Published var reading: ReadingRequest?

    /// The ledger's last reading, from this window or an earlier one: a brief opened again starts
    /// from it, instead of 查阅中… and the page growing under the reader a moment later. Cut to
    /// the window as of now, as a new reading is: what has since passed it is not a last run.
    private static var lastLedger: [LedgerEntry]?
    private var ledgerEntries = PresidentsBriefModel.lastLedger?
        .filter { $0.when > Date().addingTimeInterval(-BriefLedger.window) } ?? []
    /// This window has read the ledger itself. The last reading can miss a run made since the
    /// window before closed: 已逾期 and 未见记录 wait for this one.
    private var ledgerReadHere = false
    /// 夜里处理的事项: the sessions carried on since the night ended, as they stood when it did
    /// (`BriefLedger.read(night:)`); kept like the ledger's last reading.
    private static var lastNightTurns: [String: NightTurn] = [:]
    private var nightTurns = PresidentsBriefModel.lastNightTurns
    private var cancellables = Set<AnyCancellable>()
    /// Between `start` and `stop`: while the window shows.
    private var running = false
    /// Counts the openings, so what one of them set going doesn't land in a later one.
    private var opening = 0
    private var toastCount = 0
    /// The last line of `PermissionRequestCenter.deliveryNote` this window has shown.
    private var flashedNote: String?
    private var ledgerTimer: Timer?
    private var clockTimer: Timer?
    private var routineTitles: [String: String] = [:]   // task id → session title
    private var tasks: [ScheduledTask] = []
    private let shelves = ReadingShelf.shelves(from: BriefConfig.shared.shelves)
    #if DEBUG
    private let sample = CommandLine.arguments.contains("--white-house-sample")
    private var sampleAnswered = Set<String>()
    #endif

    static let cabinetWindow: TimeInterval = 72 * 3600
    static let workingWindow: TimeInterval = 180

    init() {
        #if DEBUG
        // The sample cards' own states: a decision on record for one, and with
        // `--white-house-sample-signed` the few seconds after another is signed.
        if sample {
            AutoloopManager.shared.showSamples(
                receipts: CommandLine.arguments.contains("--white-house-sample-signed")
                    ? [-12: .signed(choice: "写进说明", remembered: false)] : [:],
                precedents: [-15: DecisionRecord.Precedent(text: "补丁版本的发布说明一律自动生成", date: "11-27")])
        }
        #endif
        start()
        #if DEBUG
        // `--white-house-withdraw-demo` (with `--white-house-sample`): withdraws the sample ask
        // card a few seconds in, to look at the removal and the 撤销 banner. Samples only.
        if sample, CommandLine.arguments.contains("--white-house-withdraw-demo") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if let bill = self.snapshot.bills.first(where: { $0.id == "card--12" }) { self.withdraw(bill) }
            }
        }
        // `--white-house-read <task id>`: opens that standing order's writings, to look at them.
        // A shelf `brief.json` names for a task the scheduler doesn't have opens under its id.
        if let i = CommandLine.arguments.firstIndex(of: "--white-house-read"), i + 1 < CommandLine.arguments.count {
            let id = CommandLine.arguments[i + 1]
            if let routine = snapshot.routines.first(where: { $0.shelf?.taskId == id }), let shelf = routine.shelf {
                reading = ReadingRequest(shelf: shelf, title: routine.title)
            } else if let shelf = shelves[id] {
                reading = ReadingRequest(shelf: shelf, title: id)
            }
        }
        #endif
    }

    /// Follows the managers, the ledger and the clock while the window shows: when it opens, and
    /// again each time it opens after being closed. It starts from the ledger's last reading cut
    /// to now, as a new window's model did.
    func start() {
        running = true
        opening += 1
        ledgerEntries = Self.lastLedger?.filter { $0.when > Date().addingTimeInterval(-BriefLedger.window) } ?? []
        ledgerReadHere = false
        nightTurns = Self.lastNightTurns
        let claude = ClaudeCodeManager.shared, codex = CodexManager.shared
        Publishers.MergeMany(
            claude.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            codex.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            GeminiManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            AutoloopManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            PermissionRequestCenter.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            BillWithdrawals.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            Overnight.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher()
        )
        .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
        .sink { [weak self] in self?.rebuild() }
        .store(in: &cancellables)

        // A night just over: how the sessions stood when it ended.
        Overnight.shared.$state.map(\.night).removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.refreshLedger() }
            .store(in: &cancellables)

        // An answer that couldn't be sent says so here too: once, not at every opening while the notch keeps the line.
        let center = PermissionRequestCenter.shared
        center.$deliveryNote
            .dropFirst(center.deliveryNote == flashedNote ? 1 : 0)
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] text in
                self?.flashedNote = text
                self?.flash(text)
            }
            .store(in: &cancellables)

        // Reads the standing tasks, and the ledger in the background.
        refreshLedger()
        rebuild(ledgerLoaded: Self.lastLedger != nil)
        let ledgerTimer = Timer(timeInterval: 45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.refreshLedger()
            }
        }
        RunLoop.main.add(ledgerTimer, forMode: .common)
        self.ledgerTimer = ledgerTimer
        // Relative times (已候 N 分钟, N 小时前) move on without any new data.
        let clockTimer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.rebuild()
            }
        }
        RunLoop.main.add(clockTimer, forMode: .common)
        self.clockTimer = clockTimer
        AutoloopManager.shared.poll()
    }

    /// The window closed: nothing is followed until it opens again, and nothing it showed over
    /// the page stays for the next opening.
    func stop() {
        running = false
        toast = nil
        reading = nil
        // The window's 撤销 goes with it: pending 撤案 run now.
        AutoloopManager.shared.commitAllWithdrawals()
        ledgerTimer?.invalidate()
        clockTimer?.invalidate()
        ledgerTimer = nil
        clockTimer = nil
        cancellables.removeAll()
    }

    /// At launch, read the sessions of the last days in the background. The first opening
    /// then shows its cabinet at once, like every later opening, and doesn't lay the page
    /// out again once they arrive.
    static func preloadLedger() {
        let night = Overnight.shared.night
        Task(priority: .utility) {
            let reading = await read(night: night)
            // A brief opened meanwhile has read them itself, and made its window.
            guard lastLedger == nil else { return }
            lastLedger = reading.entries
            lastNightTurns = reading.night
            // Its window too, once the startup glow (3 s and its fade) is over: making it keeps
            // the main thread for 0.2 s, which the glow would show as a stop. Not in a `--demo`
            // copy, whose scenes are being recorded by then.
            guard !DemoMode.isActive else { return }
            try? await Task.sleep(for: .seconds(4))
            PresidentsBriefWindowController.shared.prepare()
        }
    }

    /// The ledger, and what the page shows of each session's last reply worked out with it, off
    /// the main thread (`BriefText` remembers them). The first rebuild used to clean a few
    /// hundred long replies itself: 110 ms of the first opening (2026-12-13).
    private nonisolated static func read(night: AwaySpan?) async -> (entries: [LedgerEntry], night: [String: NightTurn]) {
        // A `--demo` copy's brief is a made-up studio's: no transcript on this Mac is read.
        if DemoMode.isActive { return (DemoBrief.ledger, [:]) }
        let reading = await BriefLedger.shared.read(night: night)
        for entry in reading.entries {
            _ = BriefText.short(entry.summarized, 120)
            if entry.mayAsk { _ = BriefText.leftOpen(entry.closing, inChat: entry.isChat) }
        }
        return reading
    }

    private func refreshLedger() {
        loadTasks()
        let night = Overnight.shared.night
        let opening = self.opening
        Task {
            let reading = await Self.read(night: night)
            // Set going by an earlier opening: this one reads its own, newer, and only that one
            // counts as read here (a standing order not yet in the ledger isn't overdue).
            guard opening == self.opening else { return }
            Self.lastLedger = reading.entries
            Self.lastNightTurns = reading.night
            self.ledgerEntries = reading.entries
            self.nightTurns = reading.night
            self.ledgerReadHere = true
            // Read for the next opening only, once the window has closed.
            if self.running { self.rebuild(ledgerLoaded: true) }
        }
    }

    /// The scheduler's standing tasks, titled as `brief.json` titles them, else by their own name.
    private func loadTasks() {
        shelfDates = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
        tasks = DemoMode.isActive ? DemoBrief.tasks : ScheduledTask.standing(
            in: home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions"))
        // A task's runs are the sessions titled as `brief.json` titles it, or by its own name,
        // which is what the scheduler titles them without one.
        let configured = Dictionary(BriefConfig.shared.routineTitles.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let named = Dictionary(tasks.compactMap { task in task.name.map { (task.id, $0) } }, uniquingKeysWith: { first, _ in first })
        routineTitles = configured.merging(named) { configured, _ in configured }
    }

    // MARK: Building

    /// What a refresh asked again of every standing order, 3.5 ms of its 11 on the main thread
    /// (2026-12-25): how its last reply closes, by the text, and when its folder was last written.
    private var closings: [BriefTextKey: SessionStanding.Ending] = [:]
    private var shelfDates: [String: (word: Date, written: Date?)] = [:]

    /// Read again once the run has said more, and with the tasks (`loadTasks`).
    private func lastWritten(on shelf: ReadingShelf, after word: Date) -> Date? {
        if let known = shelfDates[shelf.taskId], known.word == word { return known.written }
        let written = shelf.lastWritten()
        shelfDates[shelf.taskId] = (word, written)
        return written
    }

    func rebuild(ledgerLoaded: Bool? = nil) {
        let now = Date()
        var snap = BriefSnapshot()
        snap.ledgerLoaded = ledgerLoaded ?? snapshot.ledgerLoaded
        snap.updatedAt = now
        let routineTitleSet = Set(routineTitles.values)

        var sessions: [BriefSession] = []
        var asks: [String: SessionAsk] = [:]
        // The last reply of each, for the standing orders: how one closes is worked out for their
        // latest runs only. For all 278 sessions it held the main thread 38 ms at each refresh.
        var replies: [String: (text: String?, inChat: Bool)] = [:]
        var liveIds = Set<String>()
        // One conversation's transcript can stand in two folders: it was moved, and the old one stayed.
        // The one written last is the one in use.
        let ledgerById = Dictionary(ledgerEntries.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            (a.when, a.modified) > (b.when, b.modified) ? a : b
        })

        // Claude, live.
        let claude = ClaudeCodeManager.shared
        let center = PermissionRequestCenter.shared
        for live in claude.availableSessions {
            let conversation = claude.conversationId(for: live) ?? live.id
            guard liveIds.insert(conversation).inserted else { continue }
            let state = claude.sessionStates[live.id]
            let entry = ledgerById[conversation]
            let cwd = state?.cwd.isEmpty == false ? state!.cwd : (live.workspacePath ?? entry?.cwd ?? "")
            let cwdT = BriefText.tilde(cwd)
            if BriefDepartment.closed.contains(where: cwdT.contains) { continue }
            let firstPrompt = state?.recentMessages.first { $0.role == .user }?.text ?? entry?.firstPrompt
            let title = nonEmpty(state?.title) ?? nonEmpty(entry?.title) ?? BriefText.short(firstPrompt ?? "未命名会话", 40)
            if BriefDepartment.isAutoloopRun(title: title) { continue }
            let lastAssistant = state?.recentMessages.last.flatMap { $0.role == .assistant ? $0.text : nil }
                ?? (entry?.lastRole == "assistant" ? nonEmpty(entry?.closing) : nil)
            let inChat = state?.isChat ?? entry?.isChat ?? false
            var status = BriefStatus.idle
            var question: String?
            var ask: SessionAsk?
            let permission = center.queue.first { $0.agent == .claude && $0.sessionId == live.id && !$0.isAskedByTheApp }
            if state?.isActive == true {
                status = .working
            }
            // Held by the notch, else at Claude's own prompt: too long or flagged, or its time here
            // ran out. Named by its tool: a 撤案 goes by these words, and must not cover the next one.
            // A background agent's prompt has none of the session's own: of theirs, the one that has
            // stood the longest.
            let held = state.flatMap { $0.needsPermission ? $0 : nil }
            let heldTool = held?.activeTools.first ?? held?.subagents.compactMap(\.tool).min { $0.startTime < $1.startTime }
            let asksFor = permission.map { ($0.toolName, $0.text.full) }
                ?? held.map { _ in (heldTool?.displayName ?? "", heldTool?.argument ?? "") }
            let permissionQuestion = asksFor.map(BriefText.permission)
            if let permission, permission.canApproveInBrief {
                status = .waiting
                ask = .permission(permission)
                question = permissionQuestion
            } else if let request = state?.pendingInputRequests.first(where: { !$0.isWrapUp || status != .working }) {
                status = .waiting
                question = request.questions.first?.question ?? "等你回答"
                ask = request.isWrapUp
                    ? .claudeNextStep(request, sessionId: live.id,
                                      answerable: center.openNextSteps.contains(live.id),
                                      sending: center.nextStepsOnTheWay[live.id] != nil)
                    : .claudeQuestion(request, sessionId: live.id,
                                      answerable: center.answerableQuestionSessions.contains(live.id)
                                          || center.answeredQuestions.contains(request.id))
            } else if let permissionQuestion {
                status = .waiting
                ask = .permission(permission)
                question = permissionQuestion
            } else if status != .working, state?.origin?.kind != .program, entry?.isProgram != true,
                      let q = BriefText.leftOpen(lastAssistant, inChat: inChat) {
                status = .waiting
                question = q
                ask = .text
            }
            var summary = BriefText.short(lastAssistant ?? entry?.lastText ?? "", 120)
            if status == .working, let tool = state?.activeTools.first {
                summary = "正在 \(tool.displayName)" + (tool.argument.map { "：\(BriefText.short($0, 80))" } ?? "")
            } else if summary.isEmpty, let firstPrompt {
                summary = BriefText.short(firstPrompt, 120)
            }
            let ts = state?.lastUpdateTime ?? entry?.when ?? now
            let session = BriefSession(
                id: "claude:\(conversation)", source: .claude, conversationId: conversation, title: title,
                folder: BriefText.folder(of: cwd), dept: BriefDepartment.classify(cwdT, title),
                status: status, routine: routineTitleSet.contains(title) || entry?.title.map(routineTitleSet.contains) == true,
                question: question, summary: summary, ts: ts, liveClaude: live, liveCodex: nil,
                ended: state?.ended, isOpen: state?.unsettled != nil, started: entry?.started)
            sessions.append(session)
            replies[session.id] = (lastAssistant, inChat)
            if let ask { asks[session.id] = ask }
        }

        // Codex, live.
        let codex = CodexManager.shared
        let codexAnswers = AppSettings.shared.experimentalCodexAppAnswers || DemoMode.isActive
        for live in codex.availableSessions {
            liveIds.insert(live.id)
            let state = codex.sessionStates[live.id]
            let entry = ledgerById[live.id]
            let cwdT = BriefText.tilde(live.cwd)
            if BriefDepartment.closed.contains(where: cwdT.contains) { continue }
            let lastText = state?.lastAgentMessage ?? entry?.lastText ?? ""
            let title = nonEmpty(codex.threadNames[live.id]) ?? nonEmpty(BriefText.short(lastText, 30)) ?? "Codex 会话"
            if BriefLedger.isProgramRun(originator: live.originator) { continue }
            var status = BriefStatus.idle
            var question: String?
            var ask: SessionAsk?
            if state?.isActive == true { status = .working }
            if let permission = center.queue.first(where: { $0.agent == .codex && $0.sessionId == live.id }) {
                status = .waiting
                question = BriefText.permission(permission.toolName, permission.text.full)
                ask = .permission(permission)
            } else if let request = state?.pendingInputRequest {
                status = .waiting
                question = request.questions.first?.question ?? "等你回答"
                ask = .codexQuestion(request, sessionId: live.id,
                                     answerable: codexAnswers && codex.canAnswerFromNotch(request, sessionId: live.id))
            } else if status != .working, state?.isProgram != true,
                      let q = BriefText.leftOpen(lastText, inChat: state?.isChat ?? entry?.isChat ?? false) {
                status = .waiting
                question = q
                ask = .text
            }
            var summary = BriefText.short(lastText, 120)
            if status == .working, let tool = state?.activeTools.first {
                summary = "正在 \(tool.toolName)" + ((tool.purpose ?? tool.argument).map { "：\(BriefText.short($0, 80))" } ?? "")
            } else if summary.isEmpty, let prompt = state?.lastUserPrompt {
                summary = BriefText.short(prompt, 120)
            }
            let session = BriefSession(
                id: "codex:\(live.id)", source: .codex, conversationId: live.id, title: title,
                folder: BriefText.folder(of: live.cwd),
                // Without a name it goes by its folder: its last words, its title here, are others with
                // each reply, and took it to another department.
                dept: BriefDepartment.classify(cwdT, codex.threadNames[live.id]),
                status: status, routine: false, question: question, summary: summary,
                ts: state?.lastUpdateTime ?? entry?.when ?? live.timestamp, liveClaude: nil, liveCodex: live,
                ended: state?.ended)
            sessions.append(session)
            if let ask { asks[session.id] = ask }
        }

        // Antigravity, live. It asks nothing through a hook, so only what its last answer leaves
        // open waits here.
        let gemini = GeminiManager.shared
        for live in gemini.availableSessions {
            liveIds.insert(live.id)
            let state = gemini.sessionStates[live.id]
            let entry = ledgerById[live.id]
            let cwd = live.cwd.isEmpty ? entry?.cwd ?? "" : live.cwd
            let cwdT = BriefText.tilde(cwd)
            if BriefDepartment.closed.contains(where: cwdT.contains) { continue }
            let prompt = state?.lastUserPrompt ?? entry?.firstPrompt
            let title = nonEmpty(live.title) ?? nonEmpty(BriefText.short(entry?.firstPrompt ?? prompt ?? "", 40)) ?? "Antigravity 会话"
            let answer = state?.lastAnswer ?? ""
            let working = state?.isActive == true
            let question = working || state?.isProgram == true ? nil : BriefText.leftOpen(answer, inChat: state?.isChat == true)
            var summary = BriefText.short(answer.isEmpty ? prompt ?? "" : answer, 120)
            if working, let tool = state?.activeTool {
                summary = "正在 \(tool.displayName)" + (tool.argument.map { "：\(BriefText.short($0, 80))" } ?? "")
            }
            let session = BriefSession(
                id: "gemini:\(live.id)", source: .gemini, conversationId: live.id, title: title,
                folder: BriefText.folder(of: cwd), dept: BriefDepartment.classify(cwdT, title),
                status: working ? .working : question != nil ? .waiting : .idle, routine: false,
                question: question, summary: summary, ts: state?.lastUpdateTime ?? live.timestamp,
                liveClaude: nil, liveCodex: nil, liveGemini: live, ended: state?.ended)
            sessions.append(session)
            if question != nil { asks[session.id] = .text }
        }

        // The quiet ones, from the ledger.
        var listed = liveIds
        for entry in ledgerEntries where ledgerById[entry.id] == entry && listed.insert(entry.id).inserted {
            let cwdT = BriefText.tilde(entry.cwd)
            if BriefDepartment.closed.contains(where: cwdT.contains) { continue }
            let isCodex = entry.source == .codex
            let title: String
            let key: String
            switch entry.source {
            case .claude:
                title = nonEmpty(entry.title) ?? BriefText.short(entry.firstPrompt ?? "未命名会话", 40)
                key = "claude"
            case .codex:
                title = nonEmpty(codex.threadNames[entry.id]) ?? nonEmpty(BriefText.short(entry.lastText, 30)) ?? "Codex 会话"
                key = "codex"
            case .gemini:
                title = nonEmpty(entry.title) ?? nonEmpty(BriefText.short(entry.firstPrompt ?? "", 40)) ?? "Antigravity 会话"
                key = "gemini"
            }
            if BriefDepartment.isAutoloopRun(title: title) { continue }
            if isCodex, BriefLedger.isProgramRun(originator: entry.originator) { continue }
            let recent = now.timeIntervalSince(entry.modified)
            let working = switch entry.source {
            case .claude: recent < Self.workingWindow && entry.lastStop != "end_turn"
            case .codex: entry.codexState == "started" && recent < 600
            case .gemini: recent < Self.workingWindow && entry.lastRole != "assistant"
            }
            // Its box still stands in the Claude app, as while its row was listed: not after 收尾了, nor
            // once the notch has seen its process go. One in seventy has a box: how all the others
            // close, worked out as well, held each refresh 34 ms (2026-12-25).
            let box = entry.box == nil || entry.isProgram || claude.sawExit(of: entry.id)
                || SessionStanding.ending(of: entry.closing, inChat: entry.isChat) == .finished ? nil : entry.box
            let q = box?.questions.first?.question
                ?? (entry.mayAsk ? BriefText.leftOpen(entry.closing, inChat: entry.isChat) : nil)
            let status: BriefStatus = working ? .working : (q != nil ? .waiting : .idle)
            let session = BriefSession(
                id: "\(key):\(entry.id)", source: entry.source,
                conversationId: entry.id, title: title, folder: BriefText.folder(of: entry.cwd),
                dept: BriefDepartment.classify(cwdT, isCodex ? codex.threadNames[entry.id] : title),
                status: status, routine: entry.source == .claude && routineTitleSet.contains(title), question: q,
                summary: BriefText.short(entry.summarized, 120),
                ts: entry.when, liveClaude: nil, liveCodex: nil,
                ended: entry.ended, started: entry.started)
            sessions.append(session)
            replies[session.id] = (isCodex || entry.lastRole == "assistant" ? entry.closing : nil, entry.isChat)
            if q != nil, !working { asks[session.id] = box.map { .claudeNextStep($0, sessionId: entry.id, answerable: false) } ?? .text }
        }

        for i in sessions.indices where sessions[i].routine && ledgerById[sessions[i].conversationId]?.goneOnWith == true {
            sessions[i].ended = nil
        }

        // 撤案: a waiting session withdrawn for what it waits on reads as quiet, in the bills and the
        // cabinet's 待签 counts alike, until it asks something else. What its last words leave open
        // goes by when they were said, as in the notch: the same words after another turn ask anew.
        // Closing its row by hand there puts all of it away too: two 没收尾 closed days before were
        // 待签 here (2026-12-24).
        let withdrawals = BillWithdrawals.shared
        var putAway = Set<String>()
        sessions = sessions.map { session in
            guard session.status == .waiting else { return session }
            let ask = asks[session.id] ?? .text
            let hidden = if case .text = ask {
                withdrawals.hidesText(session.id, lastSaid: session.ended?.at ?? session.ts)
            } else {
                withdrawals.hidesSession(session.id, fingerprint: BillWithdrawals.fingerprint(for: ask, question: session.question))
            }
            guard hidden || SessionRetention.isClosed(session.conversationId, since: session.ts) else { return session }
            asks[session.id] = nil
            putAway.insert(session.id)
            return session.with(status: .idle)
        }
        let recent = sessions.filter { now.timeIntervalSince($0.ts) < Self.cabinetWindow }

        // 待签法案: open cards and sessions that wait on the user, the newest first (`NewestFirst`).
        // A standing order's run too: its line there is the next run's once that starts, and what
        // it asked was then nowhere (3 of 467 runs asked; for 2 the next came first, 2026-12-24).
        // `openCards`: a card being withdrawn is already off the desk.
        let autoloop = AutoloopManager.shared
        var bills: [BriefBill] = autoloop.openCards.map { card in
            BriefBill(id: "card-\(card.id)", since: LedgerParse.date(card.createdAt) ?? now,
                      dept: BriefDepartment.classify(card), kind: .autoloop(card))
        }
        for session in recent where session.status == .waiting {
            bills.append(BriefBill(id: session.id, since: session.ts, dept: session.dept,
                                   kind: .session(session, asks[session.id] ?? .text)))
        }
        #if DEBUG
        if sample {
            bills += sampleBills(now: now).filter { bill in
                guard !sampleAnswered.contains(bill.id) else { return false }
                switch bill.kind {
                case .autoloop(let card): return !withdrawals.hidesCard(card.id)
                case .session(let session, let ask):
                    return !withdrawals.hidesSession(session.id, fingerprint: BillWithdrawals.fingerprint(for: ask, question: session.question))
                }
            }
        }
        #endif
        snap.bills = bills.sorted { NewestFirst.precedes($0.since, id: $0.id, $1.since, id: $1.id) }
        snap.withdrawnToday = withdrawals.today.count

        // 内阁. Standing orders have a section of their own.
        let atWork = recent.filter { !$0.routine }
        snap.cabinet = BriefDepartment.everyone.compactMap { dep in
            let items = atWork.filter { $0.dept == dep.id }
                .sorted { ($0.status.rawValue, -$0.ts.timeIntervalSince1970) < ($1.status.rawValue, -$1.ts.timeIntervalSince1970) }
            return items.isEmpty ? nil : BriefCabinetCard(department: dep, sessions: items)
        }
        snap.workingCount = atWork.filter { $0.status == .working }.count
        snap.busyDepartments = Set(atWork.filter { $0.status != .idle }.map(\.dept)).count

        // 例行公事: scheduled tasks, then autoloop's rules. The latest run is the one started last: a
        // reply in yesterday's, or one that ran long, has the last word but isn't it.
        var lastRun: [String: BriefSession] = [:]
        for session in sessions where session.source == .claude {
            if let known = lastRun[session.title], known.started ?? known.ts >= session.started ?? session.ts { continue }
            lastRun[session.title] = session
        }
        let onDesk = Set(recent.filter { $0.status == .waiting }.map(\.id)).union(putAway)
        var alerts: [BriefAlert] = autoloop.runAlerts.map {
            BriefAlert(id: "run-\($0.id)", title: "autoloop #\($0.id) · \($0.rule)", detail: $0.message)
        }
        var closingsNow: [BriefTextKey: SessionStanding.Ending] = [:]
        for task in tasks {
            let title = routineTitles[task.id] ?? task.name ?? task.id
            let latest = lastRun[title]
            let run = latest?.ts
            let late = ledgerReadHere && task.isLate(lastRun: latest.map { $0.started ?? $0.ts }, by: now, within: BriefLedger.window)
            // 办结 only for a run that came to its end and left what it is there to write. One that had
            // stopped short may have gone on since the last opening: it waits for this one's reading.
            let unsure = !ledgerReadHere && latest?.ended?.stoppedShort == true
            let outcome = unsure ? nil : latest.map { session in
                let reply = replies[session.id], inChat = reply?.inChat ?? false
                let key = BriefTextKey(.leftOpen, [reply?.text ?? "", inChat ? "chat" : ""])
                let ending = closings[key] ?? SessionStanding.ending(of: reply?.text, inChat: inChat)
                closingsNow[key] = ending
                return RoutineOutcome.judge(working: session.status == .working || session.isOpen, waiting: session.status == .waiting,
                                     ending: ending, ended: session.ended, startedAt: session.started,
                                     lastAt: session.ts, shelfWritten: shelves[task.id].map { lastWritten(on: $0, after: session.ts) })
            }
            let stale = late || outcome?.delivered == false
            let state: String
            if let run, let outcome {
                let ago = BriefText.since(run, now: now)
                switch outcome {
                case .underway: state = "正在办"
                case .waiting: state = "\(ago)停下 · 等你批示"
                case .unfinished: state = "\(ago)停下 · 没办完"
                case .goesOn: state = late ? "\(ago)停下 · 已逾期" : "\(ago)停下 · 还在接着办"
                case .nothingWritten: state = "\(ago)跑完 · 没见产出"
                case .done: state = late ? "\(ago)办结 · 已逾期" : "\(ago)办结"
                }
            } else {
                state = !ledgerReadHere ? "查阅中…" : late ? (task.hasDates ? "到点没见运行" : "8 天内未见记录")
                    : task.shouldHaveRun(by: now, within: BriefLedger.window) ? "还没到日子" : "还没办过"
            }
            snap.routines.append(BriefRoutine(id: "task-\(task.id)", title: title,
                                              detail: BriefText.remembered(BriefTextKey(.timeSaid, [task.description])) { task.timeSaid }
                                                  ?? BriefText.short(task.description, 18),
                                              isAutoloop: false, stale: stale, isDone: outcome == .done, state: state,
                                              shelf: shelves[task.id]))
            // What a run asks of the user is a bill, or was put away: here only a run that is missing.
            let asked = latest.map { onDesk.contains($0.id) } == true
            if stale, late || !asked {
                let detail: String
                switch asked ? nil : outcome {
                case .waiting: detail = latest?.question.map { "停在一个问题上：\(BriefText.short($0, 60))" } ?? "停下来等你批示"
                case .unfinished(let line): detail = BriefText.short(line, 80)
                case .nothingWritten: detail = "跑完了，但它的目录里没有这次的新文件"
                default: detail = task.hasDates ? "到了日子，没见运行记录" : run == nil ? "8 天内没有运行记录"
                    : "超过 \(Int(task.lateAfter / 3600)) 小时没有再运行"
                }
                alerts.append(BriefAlert(id: "stale-\(task.id)", title: title, detail: detail))
            }
        }
        closings = closingsNow
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        for line in autoloop.lines {
            let state = line.paused ? "已暂停" : (line.next.map { "下次 \(formatter.string(from: $0))" } ?? "有事件才办")
            snap.routines.append(BriefRoutine(id: "line-\(line.id)", title: line.name, detail: "autoloop",
                                              isAutoloop: true, stale: false, state: state))
        }
        snap.alerts = alerts
        snap.overnight = overnight(sessions: sessions, bills: snap.bills)
        #if DEBUG
        // `--white-house-empty`: the clear-desk states, to look at them.
        if CommandLine.arguments.contains("--white-house-empty") {
            snap.bills = []
            snap.cabinet = []
            snap.workingCount = 0
            snap.busyDepartments = 0
        }
        #endif
        snap.autoloopAvailable = autoloop.isAvailable
        snap.autoloopSummary = autoloop.summary
        var shownSessions = snap.cabinet.flatMap(\.sessions)
        for bill in snap.bills { if case .session(let session, _) = bill.kind { shownSessions.append(session) } }
        for item in snap.overnight?.items ?? [] {
            switch item.kind {
            case .routine(let session, _), .session(let session): shownSessions.append(session)
            default: break
            }
        }
        snap.shownLive = [BriefSnapshot.minute.string(from: now),
                          AppSettings.shared.experimentalClaudeNextStepAnswers ? "next-step answers" : ""]
            + snap.bills.map { BriefText.waited($0.since, now: now) }
            + snap.cabinet.flatMap { $0.sessions.map { BriefText.ago($0.ts, now: now) } }
            + shownSessions.map(\.jumpTitle)
        // Most refreshes find nothing the page would show differently (the managers change for
        // much the brief doesn't show): the page is left alone then, not drawn again.
        var unchanged = snap
        unchanged.updatedAt = snapshot.updatedAt
        guard unchanged != snapshot else { return }
        snapshot = snap
    }

    /// 夜里处理的事项: everything of the night, one item each, the newest first (`NewestFirst`);
    /// what waits on the user or went wrong says so in red. An item reads as read once marked
    /// 已阅 as it stands, with its latest news (`AwayLog.read`).
    private func overnight(sessions: [BriefSession], bills: [BriefBill]) -> OvernightDigest? {
        let watch = Overnight.shared
        guard let night = watch.night else { return nil }
        let autoloop = AutoloopManager.shared
        var items: [OvernightItem] = []
        func add(_ id: String, _ when: Date, _ kind: OvernightItem.Kind, read: Bool = false) {
            items.append(OvernightItem(id: id, when: when, kind: kind, seen: read || watch.isSeen(id, at: when)))
        }
        var waitingSessions = Set<String>()
        for bill in bills where night.contains(bill.since) {
            if case .session(let session, _) = bill.kind { waitingSessions.insert(session.id) }
            add(bill.id, bill.since, .bill(bill))
        }
        let open = Set(autoloop.cards.map(\.id))
        var pastCards = autoloop.pastCards
        var pastRuns = autoloop.pastRuns
        #if DEBUG
        if sample, CommandLine.arguments.contains("--white-house-overnight-sample") {
            pastCards += sampleNightCards(night)
            pastRuns += sampleNightRuns(night)
        }
        #endif
        for card in pastCards where !open.contains(card.id) {
            guard let when = night.time(created: card.createdAt, decided: card.decidedAt, closed: card.closedAt) else { continue }
            // Answered by the user: read, whatever its row says.
            add("card-\(card.id)", when, .card(card), read: card.by == "本人")
        }
        for run in pastRuns where night.contains(run.finishedAt) {
            add("run-\(run.id)", run.finishedAt, .run(run))
        }
        let taskByTitle = Dictionary(routineTitles.map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var nightSessions = sessions
        #if DEBUG
        if sample, CommandLine.arguments.contains("--white-house-overnight-sample") {
            nightSessions += sampleNightSessions(night)
        }
        #endif
        for live in nightSessions where !waitingSessions.contains(live.id) {
            // As it is, if it has done nothing since the night; carried on since, as it stood then.
            let session: BriefSession
            if night.contains(live.ts) {
                session = live
            } else if let turn = nightTurns[live.id], night.contains(turn.when) {
                session = live.asOf(turn)
            } else {
                continue
            }
            let kind: OvernightItem.Kind = session.routine
                ? .routine(session, taskByTitle[session.title].flatMap { shelves[$0] })
                : .session(session)
            add(session.id, session.ts, kind)
        }
        guard !items.isEmpty else { return nil }
        items.sort { NewestFirst.precedes($0.when, id: $0.id, $1.when, id: $1.id) }
        return OvernightDigest(night: night, items: items)
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    // MARK: Actions

    func sign(_ card: AutoloopCard, option: Int) {
        guard !isSample(card) else { return }
        AutoloopManager.shared.sign(card, option: option)
    }

    func annotate(_ card: AutoloopCard, text: String) {
        guard !isSample(card) else { return }
        AutoloopManager.shared.annotate(card, text: text)
    }

    func acknowledge(_ card: AutoloopCard) {
        guard !isSample(card) else { return }
        AutoloopManager.shared.acknowledge(card)
    }

    /// 以后都这样, right after signing.
    func remember(_ card: AutoloopCard) {
        AutoloopManager.shared.remember(card)
    }

    /// The request whose answer the toast tells of. Its card stays until the page follows, a quarter
    /// second on, and the second of a double click read 未处理 over 已准许.
    private var answered: String?

    private func justAnswered(_ request: String) -> Bool { toast != nil && answered == request }

    func answerClaude(sessionId: String, request: ClaudeInputRequest, answers: [String: Any]) {
        guard !justAnswered(request.id) else { return }
        let sent = PermissionRequestCenter.shared.answerQuestion(sessionId: sessionId, request: request, answers: answers)
        flash(sent ? "已签署，送回 Claude" : "未发送，请核对当前问题", answered: sent ? request.id : nil)
    }

    func answerNextStep(sessionId: String, request: ClaudeInputRequest, option: AgentInputOption) {
        let started = PermissionRequestCenter.shared.answerNextStep(sessionId: sessionId, requestId: request.id, option: option) { [weak self] in
            self?.flash("已签署：\(option.label)")
        }
        if started { flash("正在送回 Claude") }
    }

    func replyNextStep(sessionId: String, request: ClaudeInputRequest, text: String) {
        let started = PermissionRequestCenter.shared.replyNextStep(sessionId: sessionId, requestId: request.id, text: text) { [weak self] in
            self?.flash("已批示，送回 Claude")
        }
        if started { flash("正在送回 Claude") }
    }

    func answerCodex(_ request: CodexInputRequest, sessionId: String, answers: [String: Any]) {
        guard !justAnswered(request.id) else { return }
        let started = CodexManager.shared.answerInputRequest(request, sessionId: sessionId, answers: answers)
        flash(started ? "正在送回 Codex" : "未发送，请核对当前问题", answered: started ? request.id : nil)
    }

    func decide(_ item: PermissionRequestItem, allow: Bool) {
        guard !justAnswered(item.id.uuidString) else { return }
        guard !allow || item.canApproveInBrief,
              PermissionRequestCenter.shared.decide(item.id, allow ? .allow : .deny) else {
            flash("未处理，请回原会话确认")
            return
        }
        flash(allow ? "已准许" : "已驳回", answered: item.id.uuidString)
    }

    /// The same places the notch goes: the session's terminal or app, or for a quiet session
    /// the desktop app on it (Claude) or its thread (Codex).
    func jump(to session: BriefSession) {
        // A `--demo` copy's sessions are made up: there is nowhere to go.
        guard !DemoMode.isActive else { return }
        #if DEBUG
        if session.conversationId.hasPrefix("sample") { return }
        #endif
        if let live = session.liveClaude {
            Task { await SessionWhereabouts.open(.claude, live.id) }
        } else if let live = session.liveCodex {
            Task { await SessionWhereabouts.open(.codex, live.id) }
        } else if let live = session.liveGemini {
            Task { await SessionWhereabouts.open(.gemini, live.id) }
        } else {
            switch session.source {
            case .claude:
                // Reads the app's whole session store: off the main thread.
                let conversation = session.conversationId
                Task {
                    let link = await Task.detached(priority: .userInitiated) {
                        SessionAppResolver.claudeDesktopSession(conversationId: conversation)
                            .flatMap { SessionAppLauncher.claudeLink(session: $0) }
                    }.value
                    SessionAppLauncher.open(.claude, at: link)
                }
            case .codex:
                SessionAppLauncher.open(.codex, at: SessionAppLauncher.codexLink(thread: session.conversationId))
            case .gemini:
                // No known address for one conversation: the app comes forward as it was.
                SessionAppLauncher.open(.antigravity, in: TerminalLocation(bundleIdentifier: GeminiHost.appBundleIdentifier))
            }
        }
    }

    /// 撤案: a card closes with `resolve` after the undo window; a session is only hidden.
    func withdraw(_ bill: BriefBill, reason: String? = nil) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            switch bill.kind {
            case .autoloop(let card): BillWithdrawals.shared.withdraw(card: card, reason: reason)
            case .session(let session, let ask): BillWithdrawals.shared.withdraw(session: session, ask: ask)
            }
            rebuild()
        }
    }

    /// 撤销 from the banner.
    func undoWithdrawal(_ recordId: String) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            BillWithdrawals.shared.undo(recordId)
            rebuild()
        }
    }

    /// 恢复 from the 已撤案 list.
    func restore(_ record: BillWithdrawals.Record) {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.86)) {
            BillWithdrawals.shared.restore(record)
            rebuild()
        }
        flash(L("복원됨: \(record.title)", "Restored: \(record.title)", "已恢复「\(BriefText.short(record.title, 24))」"))
    }

    func jump(toCardLink link: String) {
        guard let url = URL(string: link) else { return }
        NSWorkspace.shared.open(url)
    }

    private func flash(_ text: String, answered request: String? = nil) {
        toast = text
        answered = request
        toastCount += 1
        let shown = toastCount
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            if self.toastCount == shown { self.toast = nil }
        }
    }

    private func isSample(_ card: AutoloopCard) -> Bool {
        #if DEBUG
        if card.id < 0 {
            withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                sampleAnswered.insert("card-\(card.id)")
                rebuild()
            }
            flash("已签署 #\(-card.id)（样例）")
            return true
        }
        #endif
        return false
    }

    #if DEBUG
    /// `--white-house-sample`: two cards on the desk, to look at the layout without a real one.
    private func sampleBills(now: Date) -> [BriefBill] {
        func card(_ json: String) -> AutoloopCard? {
            try? JSONDecoder().decode(AutoloopCard.self, from: Data(json.utf8))
        }
        var out: [BriefBill] = []
        if let ask = card(#"{"id":-12,"kind":"ask","title":"发布检查：这次的结论要不要写进发布说明？","text":"发布检查发现 orbit-api 的冷启动连续三个版本变快，和你上周的判断一致。是否把这条写进本次发布说明的「性能」一节？","options":["写进说明","只记在检查里","先别动"],"recommend":0,"rule":"orbit-api 发布检查","about":"orbit-api"}"#) {
            out.append(BriefBill(id: "card--12", since: now.addingTimeInterval(-47 * 60), dept: "press", kind: .autoloop(ask)))
        }
        if let notice = card(#"{"id":-13,"kind":"notice","title":"field-notes：本周周记已归档","text":"周记写入 2026 年的文件夹，索引已更新，已推送到 GitHub。","rule":"field-notes 周记","about":"field-notes"}"#) {
            out.append(BriefBill(id: "card--13", since: now.addingTimeInterval(-12 * 60), dept: "archives", kind: .autoloop(notice)))
        }
        // A plan to approve before the work, and a question a decision on record bears on.
        if let plan = card(#"{"id":-14,"kind":"ask","title":"把退款数据接进周报","text":"计划\n1. 给报表加「退款」一列 | reports/refunds.py\n2. 周报模板多一行退款 | report/weekly.md.j2\n3. 拿上周的数据重出一遍周报核对 | 只读，不发布\n不动：历史数据、已发布的周报\n概括：改 2 个文件，重出一遍上周周报核对","options":["批准","驳回"],"recommend":0,"rule":"ledger-reports 财务周报"}"#) {
            out.append(BriefBill(id: "card--14", since: now.addingTimeInterval(-52 * 60), dept: "treasury", kind: .autoloop(plan)))
        }
        if let related = card(#"{"id":-15,"kind":"ask","title":"发布说明：次版本的发布说明也自动生成吗？","text":"这次发的是次版本。之前定的那条只说了补丁版本。","options":["照样生成","先手写"],"recommend":0,"rule":"quill-docs 发布说明"}"#) {
            out.append(BriefBill(id: "card--15", since: now.addingTimeInterval(-9 * 60), dept: "press", kind: .autoloop(related)))
        }
        // A session waiting on a reply, for the session bill's 撤案 (hidden, nothing sent).
        let question = "后端岗的三道面试题已经按难度排好，要不要再补一道「线上故障排查」的题？"
        let session = BriefSession(id: "sample:claude-interview", source: .claude, conversationId: "sample-interview",
                                   title: "后端工程师招聘：面试题补齐", folder: "field-notes", dept: "labor",
                                   status: .waiting, routine: false, question: question,
                                   summary: question, ts: now.addingTimeInterval(-26 * 60), liveClaude: nil, liveCodex: nil)
        out.append(BriefBill(id: session.id, since: session.ts, dept: "labor", kind: .session(session, .text)))
        return out
    }

    /// `--white-house-overnight-sample`: what a night leaves besides the bills, to look at the list.
    private func sampleNightRuns(_ night: AwaySpan) -> [AutoloopRun] {
        [AutoloopRun(id: -41, rule: "orbit-api · 发布前检查", state: "done",
                     finishedAt: night.start.addingTimeInterval(70 * 60),
                     summary: "已在 docs/待定事项.md 记下你对「发布签收和备份分开」的决定，明天发布前照这个办。",
                     error: "", link: nil),
         AutoloopRun(id: -42, rule: "ledger-reports · 每日对账", state: "failed",
                     finishedAt: night.start.addingTimeInterval(380 * 60), summary: "",
                     error: "账单接口连着三次超时，对账没出；30 分钟后会再试一次。", link: nil)]
    }

    private func sampleNightCards(_ night: AwaySpan) -> [AutoloopPastCard] {
        [AutoloopPastCard(id: -43, kind: "fyi", title: "笔记整理：6 条笔记已归档", text: "4 条归入项目笔记，2 条重复的合并了。",
                          choice: nil, answer: nil, by: nil, result: "", rule: "field-notes · 每晚整理",
                          createdAt: night.start.addingTimeInterval(95 * 60), decidedAt: nil,
                          closedAt: night.start.addingTimeInterval(97 * 60))]
    }

    private func sampleNightSessions(_ night: AwaySpan) -> [BriefSession] {
        [BriefSession(id: "sample:tech-notes", source: .claude, conversationId: "sample-tech-notes",
                      title: "每日技术笔记（本地）", folder: "field-notes", dept: "archives", status: .idle,
                      routine: true, question: nil,
                      summary: "今天写的是 MCP 服务的权限边界：哪些工具该默认只读，怎么在配置里收紧。笔记写进 field-notes，索引已更新。",
                      ts: night.start.addingTimeInterval(22 * 60), liveClaude: nil, liveCodex: nil),
         BriefSession(id: "sample:reconcile", source: .claude, conversationId: "sample-reconcile",
                      title: "ledger-reports 报表口径核对", folder: "ledger-reports", dept: "treasury", status: .idle,
                      routine: false, question: nil,
                      summary: "对照检验做完了：三种取整办法 100 笔里只对得上 48–49 笔，差额全在跨月退款里。这一轮没改代码。",
                      ts: night.start.addingTimeInterval(185 * 60), liveClaude: nil, liveCodex: nil)]
    }
    #endif
}

/// Dates in agent-autoloop's ISO strings.
enum LedgerParse {
    static func date(_ text: String?) -> Date? { BriefLedger.date(text) }
}
