import Foundation
import Combine

/// One open card from `agent-autoloop status --json` — a "bill" waiting on the desk.
struct AutoloopCard: Identifiable, Equatable, Decodable {
    let id: Int
    /// "ask" (needs a choice), "notice" (needs 已阅), "fyi" (display only).
    let kind: String
    let title: String
    let text: String?
    let options: [String]?
    /// 0-based index into `options`, when the agent recommends one, though `answer` counts
    /// from 1. Views ask `recommends(_:)`, so none of them does its own counting.
    private let recommend: Int?
    let rule: String?
    let createdAt: String?
    let link: String?
    /// What the card is about, as the agent put it; the brief files it under a department by it.
    var about: String? = nil

    var isAsk: Bool { kind == "ask" }
    var isNotice: Bool { kind == "notice" }
    var choices: [String] { options ?? [] }
    /// Whether the option at this place in `choices` is the one the agent recommends.
    func recommends(_ offset: Int) -> Bool { recommend == offset }
    var body: String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The plan this card asks a go-ahead for, when its text is one (`PlanCard`).
    var plan: PlanCard? { isAsk ? PlanCard.parse(text) : nil }
}

/// `spending.today` and `totals` from the same status call: the one-line 在办 summary.
struct AutoloopSummary: Equatable {
    var rounds = 0
    var tokens = 0
    var running = 0
    var queued = 0
    var attention = 0

    /// 今日 N 轮 · X 万 Token · 在跑 N
    var line: String {
        let wan = Double(tokens) / 10_000
        let tokenText = wan >= 100 ? String(format: "%.0f", wan) : String(format: "%.1f", wan)
        return "今日 \(rounds) 轮 · \(tokenText) 万 Token · 在跑 \(running)"
    }
}

/// One autoloop rule (`lines` in the status): a standing order with its next run.
struct AutoloopLine: Identifiable, Equatable {
    let id: String
    let name: String
    /// The next timed run; nil for a rule that only runs on events.
    let next: Date?
    let paused: Bool
}

/// A round that failed, is retrying, or ended in an unknown state: the 战情室's autoloop lines.
struct AutoloopRunAlert: Identifiable, Equatable {
    let id: Int
    let rule: String
    let message: String
}

/// A round that has ended, as the status lists it: 夜里处理的事项 shows the night's.
struct AutoloopRun: Identifiable, Equatable, Codable {
    let id: Int
    let rule: String
    /// done, nothing, failed, …
    let state: String
    let finishedAt: Date
    let summary: String
    let error: String
    /// The conversation it ran in.
    let link: String?

    var failed: Bool { state == "failed" || state == "unknown" || !error.isEmpty }
}

/// A card that is off the desk (`recentCards`): what became of it.
struct AutoloopPastCard: Identifiable, Equatable, Codable {
    let id: Int
    let kind: String
    let title: String
    let text: String
    /// The option signed, if one was.
    let choice: String?
    /// A line of the user's own (批示), if that was the answer.
    let answer: String?
    /// 本人 when the user answered it.
    let by: String?
    let result: String
    let rule: String?
    let createdAt: Date
    /// When it was answered, and when it left the desk (answered, 撤案 or closed by a round).
    let decidedAt: Date?
    let closedAt: Date?
}

/// Watches agent-autoloop (`~/.local/bin/agent-autoloop`) for open cards — the White House
/// notch's 待签法案 — and answers them. Polls `status --json` every 5s off the main thread;
/// every CLI call is a `Process` with an argument array, never a shell string.
@MainActor
final class AutoloopManager: ObservableObject {
    static let shared = AutoloopManager()

    /// Shown under a card while its answer runs, after it lands, or when it failed.
    enum Receipt: Equatable {
        case sending
        case done(String)
        /// An option was signed. The card stays a little longer than a plain confirmation and
        /// offers 以后都这样; `remembered` once that was taken.
        case signed(choice: String, remembered: Bool)
        case failed(String)
    }

    @Published private(set) var cards: [AutoloopCard] = []
    @Published private(set) var summary = AutoloopSummary()
    /// The CLI is installed and its last status call worked.
    @Published private(set) var isAvailable = false
    @Published private(set) var receipts: [Int: Receipt] = [:]
    /// The rules, for the President's Daily Brief's 例行公事.
    @Published private(set) var lines: [AutoloopLine] = []
    /// Recent rounds that went wrong, for its 战情室.
    @Published private(set) var runAlerts: [AutoloopRunAlert] = []
    /// Ended rounds and closed cards, newest first, for 夜里处理的事项: every status read's,
    /// kept for `historyWindow`. A read lists only the last 20 closed cards (and 60 rounds), and
    /// a night can close more (21 in 18 hours, 2026-11-29). Kept in the settings too, for a
    /// restart in the morning; any copy may write them, as they are the hub's own records.
    @Published private(set) var pastRuns: [AutoloopRun] = []
    @Published private(set) var pastCards: [AutoloopPastCard] = []
    static let historyWindow: TimeInterval = 8 * 86_400
    private static let historyKey = "autoloopHistory"
    private struct History: Codable {
        var runs: [AutoloopRun]
        var cards: [AutoloopPastCard]
    }
    /// Ask cards folded away with 暂缓: they stay in the Agents tab but don't drop the notch again.
    @Published private(set) var deferred: Set<Int> = []

    /// Open cards' way back to the conversation that sent them, for 打开对话. A card a hub
    /// round sent has none, and no button.
    @Published private(set) var origins: [Int: URL] = [:]

    /// The decision on record that bears on an open card (`DecisionRecord`), for its 定过 line.
    @Published private(set) var precedents: [Int: DecisionRecord.Precedent] = [:]

    /// Plan cards whose steps are opened out in the notch, where only the summary shows first.
    @Published private(set) var openPlans: Set<Int> = []

    /// 撤案 waiting out its undo window: the card is off every count and list but the notch,
    /// which keeps it on screen as a 撤销 strip. `resolve` runs only once the window passes.
    struct PendingWithdrawal: Equatable {
        let result: String
        let deadline: Date
    }
    @Published private(set) var withdrawing: [Int: PendingWithdrawal] = [:]

    /// Cards still open on the desk: not on their way out through 撤案.
    var openCards: [AutoloopCard] { cards.filter { withdrawing[$0.id] == nil } }

    /// Ask cards that should bring the 待签法案 dropdown down, oldest first. A card being
    /// withdrawn stays in it for its undo window, so the dropdown can show 撤销 in place.
    var billQueue: [AutoloopCard] {
        cards.filter { $0.isAsk && !deferred.contains($0.id) }
    }

    /// Anything on the desk that wants the user (ask or notice).
    var needsSignature: Bool { openCards.contains { $0.isAsk || $0.isNotice } }

    /// Without the folder's events (`events`), the status is read this often, as it always was.
    static let pollInterval: TimeInterval = 5
    /// With them, a read follows each write to the hub's database; this one is for what only
    /// time changes (a run past its hours) and for a write the events missed.
    static let quietInterval: TimeInterval = 60
    /// Where agent-autoloop keeps `hub.db`. Quiet for minutes when nothing runs, and a status
    /// read doesn't write to it (2026-12-13: untouched through 40 s of 5 s reads).
    private static let hubFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-autoloop").path
    private var events: FolderEvents?
    /// The database was written while a read was under way: read once more after it.
    private var changedWhilePolling = false
    /// Answered cards stay hidden for this long even if a status read still lists them.
    private static let answeredGrace: TimeInterval = 30

    private var timer: Timer?
    private var polling = false
    private var answeredAt: [Int: Date] = [:]
    /// How often each open card's origin was looked for. A few polls, in case the card shows
    /// up before its command is in the transcript; then it stops.
    private var originTries: [Int: Int] = [:]
    private static let maxOriginTries = 3
    private var findingOrigins = false
    /// When each answered card leaves the desk.
    private var leaving: [Int: Task<Void, Never>] = [:]
    /// How long a signed card stays, offering 以后都这样: as long as a 等你回应 card does
    /// (설정 › 노치 › 드롭다운 머무는 시간).
    /// Read from the defaults `AppSettings.foldSecondsDone` writes: this file also compiles
    /// alone, in the standalone checks.
    static var rememberWindow: TimeInterval {
        TimeInterval(UserDefaults.standard.object(forKey: "foldSecondsDone") as? Int ?? 5)
    }

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.historyKey),
           let history = try? JSONDecoder().decode(History.self, from: data) {
            pastRuns = history.runs
            pastCards = history.cards
        }
    }

    func start() {
        guard timer == nil else { return }
        guard Self.cliPath != nil else {
            debugLog("[Autoloop] agent-autoloop not found at ~/.local/bin; not polling")
            return
        }
        poll()
        events = FolderEvents(folders: [Self.hubFolder], latency: 0.3) { paths in
            guard paths.contains(where: { ($0 as NSString).lastPathComponent.hasPrefix("hub.db") }) else { return }
            Task { @MainActor in AutoloopManager.shared.poll() }
        }
        let timer = Timer(timeInterval: events == nil ? Self.pollInterval : Self.quietInterval, repeats: true) { _ in
            Task { @MainActor in AutoloopManager.shared.poll() }
        }
        timer.tolerance = events == nil ? 1 : 10
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        events?.stop()
        events = nil
    }

    func poll() {
        guard !DemoMode.isActive else { return }
        guard !polling else {
            changedWhilePolling = true
            return
        }
        polling = true
        Task.detached(priority: .utility) {
            let result = Self.run(["status", "--json"], timeout: 15)
            let parsed = result.flatMap { $0.status == 0 ? Self.parseStatus($0.stdout) : nil }
            let extras = parsed == nil ? nil : result.map { Self.parseLinesAndRuns($0.stdout) }
            await MainActor.run {
                let manager = AutoloopManager.shared
                manager.polling = false
                if manager.changedWhilePolling {
                    manager.changedWhilePolling = false
                    Task { @MainActor in manager.poll() }
                }
                guard let parsed else {
                    if manager.isAvailable { manager.isAvailable = false }
                    return
                }
                manager.apply(cards: parsed.cards, summary: parsed.summary)
                if let extras {
                    if extras.lines != manager.lines { manager.lines = extras.lines }
                    if extras.alerts != manager.runAlerts { manager.runAlerts = extras.alerts }
                    manager.remember(runs: extras.runs, cards: extras.pastCards)
                }
            }
        }
    }

    private func remember(runs: [AutoloopRun], cards: [AutoloopPastCard]) {
        let cutoff = Date().addingTimeInterval(-Self.historyWindow)
        let runs = Self.history(pastRuns, runs, since: cutoff) { $0.finishedAt }
        let cards = Self.history(pastCards, cards, since: cutoff) { $0.closedAt ?? $0.decidedAt ?? $0.createdAt }
        guard runs != pastRuns || cards != pastCards else { return }
        if runs != pastRuns { pastRuns = runs }
        if cards != pastCards { pastCards = cards }
        // Kept by the copy that keeps the record: another one's would write over it with what it
        // had read when it started.
        guard Overnight.recordsHere, let data = try? JSONEncoder().encode(History(runs: runs, cards: cards)) else { return }
        UserDefaults.standard.set(data, forKey: Self.historyKey)
    }

    /// `kept` with `read` over it (a later read of a card or round wins), what is newer than
    /// `cutoff`, newest first.
    nonisolated static func history<T: Identifiable>(_ kept: [T], _ read: [T], since cutoff: Date,
                                                     time: (T) -> Date) -> [T] where T.ID == Int {
        var byId = Dictionary(kept.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in read { byId[item.id] = item }
        return byId.values.filter { time($0) > cutoff }.sorted { $0.id > $1.id }
    }

    private func apply(cards incoming: [AutoloopCard], summary: AutoloopSummary) {
        let now = Date()
        answeredAt = answeredAt.filter { now.timeIntervalSince($0.value) < Self.answeredGrace }
        // A card just answered is closed for the hub, but stays on the desk until it leaves
        // (`leave`): its confirmation, and 以后都这样, are still being shown.
        let held = cards.filter { card in leaving[card.id] != nil && !incoming.contains { $0.id == card.id } }
        let visible = (incoming.filter { answeredAt[$0.id] == nil } + held).sorted { $0.id < $1.id }
        if !isAvailable { isAvailable = true }
        if visible != cards { cards = visible }
        if summary != self.summary { self.summary = summary }
        // Forget what was kept about cards that are gone. (A receipt goes with its card: `leave`.)
        let open = Set(visible.map(\.id))
        let keptDeferred = deferred.intersection(open)
        if keptDeferred != deferred { deferred = keptDeferred }
        let keptOrigins = origins.filter { open.contains($0.key) }
        if keptOrigins != origins { origins = keptOrigins }
        let keptPlans = openPlans.intersection(open)
        if keptPlans != openPlans { openPlans = keptPlans }
        originTries = originTries.filter { open.contains($0.key) }
        findOrigins()
        findPrecedents()
    }

    // MARK: - 定过

    private func setPrecedents(_ found: [Int: DecisionRecord.Precedent]) {
        var found = found
        #if DEBUG
        found.merge(samplePrecedents) { real, _ in real }
        #endif
        if precedents != found { precedents = found }
    }

    #if DEBUG
    /// The brief's sample cards never reach the hub: what they would show of a signed choice
    /// and of a decision on record is put here, to look at (`--white-house-sample`).
    private var samplePrecedents: [Int: DecisionRecord.Precedent] = [:]

    func showSamples(receipts: [Int: Receipt], precedents: [Int: DecisionRecord.Precedent]) {
        for (id, receipt) in receipts { self.receipts[id] = receipt }
        samplePrecedents = precedents
        setPrecedents(self.precedents)
    }
    #endif

    private func findPrecedents() {
        let asking = cards.filter(\.isAsk)
        guard !asking.isEmpty else {
            setPrecedents([:])
            return
        }
        Task.detached(priority: .utility) {
            let text = (try? String(contentsOf: DecisionRecord.file, encoding: .utf8)) ?? ""
            var found: [Int: DecisionRecord.Precedent] = [:]
            for card in asking {
                found[card.id] = DecisionRecord.precedent(title: card.title, about: card.about, rule: card.rule, in: text)
            }
            let precedents = found
            await MainActor.run {
                let manager = AutoloopManager.shared
                manager.setPrecedents(precedents)
            }
        }
    }

    /// The notch's 看计划 / 收起.
    func togglePlan(_ card: AutoloopCard) {
        if openPlans.contains(card.id) { openPlans.remove(card.id) } else { openPlans.insert(card.id) }
    }

    // MARK: - 打开对话

    private func findOrigins() {
        let wanted = cards.filter { origins[$0.id] == nil && originTries[$0.id, default: 0] < Self.maxOriginTries }
        guard !findingOrigins, !wanted.isEmpty else { return }
        findingOrigins = true
        for card in wanted { originTries[card.id, default: 0] += 1 }
        Task.detached(priority: .utility) {
            var found: [Int: URL] = [:]
            for card in wanted { found[card.id] = CardOrigin.link(title: card.title, createdAt: card.createdAt, about: card.about) }
            let links = found
            await MainActor.run {
                let manager = AutoloopManager.shared
                manager.findingOrigins = false
                let open = links.filter { link in manager.cards.contains { $0.id == link.key } }
                if !open.isEmpty { manager.origins.merge(open) { $1 } }
            }
        }
    }

    // MARK: - 撤案

    /// How long 撤销 stays possible; `resolve` runs after it.
    static let undoWindow: TimeInterval = 6
    static let defaultWithdrawResult = "已撤案：不再跟进"

    /// 撤案: takes the card off the desk now and runs `resolve <id> "<result>"` once the undo
    /// window passes (or the brief closes, or the app quits). `completion` gets the outcome.
    /// Only real cards (positive ids): the brief's DEBUG samples never come here.
    func withdraw(_ card: AutoloopCard, reason: String?, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard card.id > 0, withdrawing[card.id] == nil else { return }
        if case .sending = receipts[card.id] { return }
        let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let result = trimmed.isEmpty ? Self.defaultWithdrawResult : "已撤案：\(trimmed)"
        let pending = PendingWithdrawal(result: result, deadline: Date().addingTimeInterval(Self.undoWindow))
        withdrawing[card.id] = pending
        receipts[card.id] = nil
        if let completion { withdrawCompletions[card.id] = completion }
        let id = card.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.undoWindow))
            guard self.withdrawing[id] == pending else { return }
            self.commitWithdrawal(id)
        }
    }

    /// 撤销 inside the undo window: the card is back as it was. False once `resolve` has run.
    @discardableResult
    func undoWithdrawal(_ id: Int) -> Bool {
        guard withdrawing.removeValue(forKey: id) != nil else { return false }
        withdrawCompletions[id] = nil
        return true
    }

    /// Runs every pending 撤案 now: the brief window closed, so its 撤销 is gone.
    func commitAllWithdrawals() {
        for id in withdrawing.keys { commitWithdrawal(id) }
    }

    /// The app is quitting: runs the pending `resolve`s before it goes, waiting a little for each.
    func commitWithdrawalsBeforeQuit() {
        for (id, pending) in withdrawing {
            _ = Self.run(["resolve", String(id), pending.result], timeout: 6)
        }
        withdrawing.removeAll()
    }

    private var withdrawCompletions: [Int: @MainActor (Bool) -> Void] = [:]

    private func commitWithdrawal(_ id: Int) {
        guard let pending = withdrawing.removeValue(forKey: id) else { return }
        let completion = withdrawCompletions.removeValue(forKey: id)
        // Off the desk at once; the answered grace keeps a slow status read from bringing it back.
        answeredAt[id] = Date()
        cards.removeAll { $0.id == id }
        deferred.remove(id)
        if DemoMode.isActive {
            completion?(true)
            return
        }
        Task.detached(priority: .userInitiated) {
            let result = Self.run(["resolve", String(id), pending.result], timeout: 20)
            await MainActor.run {
                let manager = AutoloopManager.shared
                let ok = result?.status == 0
                if !ok {
                    let message = result.map { Self.firstLine($0.stderr) ?? Self.firstLine($0.stdout) ?? "退出码 \($0.status)" }
                        ?? "找不到 agent-autoloop"
                    debugLog("[Autoloop] resolve #\(id) failed: \(message)")
                    // Back on the desk, with the reason under it.
                    manager.answeredAt[id] = nil
                    manager.receipts[id] = .failed(L("철회 실패: \(message)", "Withdraw failed: \(message)", "没撤成：\(message)"))
                }
                completion?(ok)
                manager.poll()
            }
        }
    }

    // MARK: - Answering

    /// 签署：<option> — `answer <id> <n>` with the 1-based option number.
    func sign(_ card: AutoloopCard, option index: Int) {
        let label = card.choices.indices.contains(index - 1) ? card.choices[index - 1] : "\(index)"
        // A choice can be kept for next time; a go-ahead for one plan can't.
        let receipt: Receipt = canRemember(card) ? .signed(choice: label, remembered: false) : .done("已签署：\(label)")
        send(card, args: ["answer", String(card.id), String(index)], receipt: receipt)
    }

    /// 批示 — `answer <id> --text=<text>`, one argument: apart, words that start with -- read as a flag.
    func annotate(_ card: AutoloopCard, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        send(card, args: ["answer", String(card.id), "--text=" + trimmed], receipt: .done("已批示"))
    }

    /// 已阅 — `answer <id>` for a notice.
    func acknowledge(_ card: AutoloopCard) {
        send(card, args: ["answer", String(card.id)], receipt: .done("已阅"))
    }

    /// Whether signing an option of this card offers 以后都这样: it has a task to file the
    /// decision under, and it isn't a plan.
    func canRemember(_ card: AutoloopCard) -> Bool {
        card.isAsk && card.plan == nil && card.rule?.isEmpty == false
    }

    /// 以后都这样: the choice just signed goes into the decision record under the card's task,
    /// where the task reads it before it asks again.
    func remember(_ card: AutoloopCard) {
        guard case .signed(let choice, false) = receipts[card.id], let rule = card.rule, !rule.isEmpty else { return }
        // Stays until the record is written.
        leaving[card.id]?.cancel()
        let entry = DecisionRecord.Entry(date: DecisionRecord.today(), question: card.title, choice: choice, card: card.id)
        Task.detached(priority: .userInitiated) {
            let written = DemoMode.isActive || DecisionRecord.record(entry, under: rule)
            await MainActor.run {
                let manager = AutoloopManager.shared
                // The answer went in either way; only the record can have failed.
                manager.receipts[card.id] = written ? .signed(choice: choice, remembered: true)
                    : .done("已签署，但没记下：写不进决定记录")
                manager.leave(card.id, after: written ? 1.8 : 6)
            }
        }
    }

    /// The card leaves the desk once its confirmation has been seen.
    private func leave(_ id: Int, after seconds: TimeInterval) {
        leaving[id]?.cancel()
        leaving[id] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            let manager = AutoloopManager.shared
            manager.leaving[id] = nil
            manager.answeredAt[id] = Date()
            manager.cards.removeAll { $0.id == id }
            manager.receipts[id] = nil
            manager.deferred.remove(id)
            manager.poll()
        }
    }

    /// 暂缓: folds the dropdown; the card stays open in the Agents tab.
    func defer_(_ card: AutoloopCard) {
        deferred.insert(card.id)
    }

    private func send(_ card: AutoloopCard, args: [String], receipt: Receipt) {
        guard receipts[card.id] == nil || isFailure(receipts[card.id]) else { return }
        receipts[card.id] = .sending
        if DemoMode.isActive {
            // No hub to send to: the answer lands after the moment a real one takes.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                self.landed(card.id, receipt)
            }
            return
        }
        Task.detached(priority: .userInitiated) {
            let result = Self.run(args, timeout: 20)
            await MainActor.run {
                let manager = AutoloopManager.shared
                guard let result, result.status == 0 else {
                    let message = result.map { Self.firstLine($0.stderr) ?? Self.firstLine($0.stdout) ?? "退出码 \($0.status)" }
                        ?? "找不到 agent-autoloop"
                    manager.receipts[card.id] = .failed(L("전달 실패: \(message)", "Not sent: \(message)", "没送到：\(message)"))
                    return
                }
                // Closed or answered elsewhere a moment before: the CLI exits 0 and says so.
                let already = result.stdout.contains("已经处理过了")
                manager.landed(card.id, already ? .done("这张已经处理过了，这次没有改动") : receipt)
            }
        }
    }

    /// The answer went in. Its confirmation shows for a moment, then the card leaves the desk; a
    /// signed choice stays long enough to be kept for next time.
    private func landed(_ id: Int, _ receipt: Receipt) {
        receipts[id] = receipt
        if case .signed = receipt {
            leave(id, after: Self.rememberWindow)
        } else {
            leave(id, after: 1.4)
        }
    }

    private func isFailure(_ receipt: Receipt?) -> Bool {
        if case .failed = receipt { return true }
        return false
    }

    #if DEBUG
    /// `--bill-self-test`: signs the first option of an open card whose title starts with 自测
    /// and then takes 以后都这样, the way the buttons do, writing each step to attention.log.
    /// The whole path against the real hub, without a click.
    func selfTestIfAsked() {
        guard CommandLine.arguments.contains("--bill-self-test") else { return }
        Task { @MainActor in
            for _ in 0..<60 {
                guard let card = cards.first(where: { $0.isAsk && $0.title.hasPrefix("自测") }) else {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
                AttentionLog.write("self-test: signing card #\(card.id), can be remembered: \(canRemember(card))")
                sign(card, option: 1)
                for _ in 0..<60 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if case .sending = receipts[card.id] { continue }
                    break
                }
                AttentionLog.write("self-test: after signing: \(String(describing: receipts[card.id]))")
                // Past a status read: the card is closed for the hub and has to still be here.
                try? await Task.sleep(for: .seconds(6))
                AttentionLog.write("self-test: 6 s later on the desk: \(cards.contains { $0.id == card.id }), \(String(describing: receipts[card.id]))")
                remember(card)
                try? await Task.sleep(for: .seconds(1))
                AttentionLog.write("self-test: after 以后都这样: \(String(describing: receipts[card.id]))")
                try? await Task.sleep(for: .seconds(3))
                AttentionLog.write("self-test: 3 s later on the desk: \(cards.contains { $0.id == card.id })")
                return
            }
            AttentionLog.write("self-test: no card titled 自测 showed up")
        }
    }
    #endif

    // MARK: - Demo

    /// `--demo`: a made-up desk (`DemoBrief`), as a status read would have left it. `setAside`
    /// are the cards on 暂缓, which wait without bringing the dropdown down.
    func demoApply(cards: [AutoloopCard], setAside: Set<Int>, summary: AutoloopSummary, lines: [AutoloopLine],
                   pastRuns: [AutoloopRun], pastCards: [AutoloopPastCard]) {
        isAvailable = true
        self.cards = cards.sorted { $0.id < $1.id }
        deferred = setAside
        self.summary = summary
        self.lines = lines
        self.pastRuns = pastRuns
        self.pastCards = pastCards
    }

    /// One more card arrives on the made-up desk.
    func demoDeliver(_ card: AutoloopCard) {
        guard !cards.contains(where: { $0.id == card.id }) else { return }
        cards = (cards + [card]).sorted { $0.id < $1.id }
    }

    // MARK: - CLI

    /// `~/.local/bin/agent-autoloop` (a symlink to a `.ts` script run by node).
    nonisolated static var cliPath: String? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/agent-autoloop").path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    /// GUI apps don't get the shell's PATH, and the script's `#!/usr/bin/env -S node` needs
    /// node on it: run the script with node directly.
    nonisolated private static var nodePath: String? {
        ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    struct Output {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    nonisolated static func run(_ args: [String], timeout: TimeInterval) -> Output? {
        // A `--demo` copy's desk is made up (`demoApply`): the real hub hears nothing of it.
        guard !DemoMode.isActive, let cli = cliPath else { return nil }
        let process = Process()
        if let node = nodePath {
            process.executableURL = URL(fileURLWithPath: node)
            process.arguments = ["--disable-warning=ExperimentalWarning", cli] + args
        } else {
            process.executableURL = URL(fileURLWithPath: cli)
            process.arguments = args
        }
        var env = ProcessInfo.processInfo.environment
        let extra = ["/opt/homebrew/bin", "/usr/local/bin",
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        process.environment = env
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        // Read both pipes while it runs, so a large status never fills the pipe and stalls it.
        var outData = Data(), errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = out.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        do {
            try process.run()
        } catch {
            debugLog("[Autoloop] could not run agent-autoloop: \(error.localizedDescription)")
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            return nil
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            debugLog("[Autoloop] agent-autoloop \(args.first ?? "") timed out")
        }
        process.waitUntilExit()
        _ = group.wait(timeout: .now() + 2)
        return Output(status: process.terminationStatus,
                      stdout: String(decoding: outData, as: UTF8.self),
                      stderr: String(decoding: errData, as: UTF8.self))
    }

    nonisolated private static func firstLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    /// `lines` and the troubled `runs` of a status read.
    nonisolated static func parseLinesAndRuns(_ text: String)
        -> (lines: [AutoloopLine], alerts: [AutoloopRunAlert], runs: [AutoloopRun], pastCards: [AutoloopPastCard]) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], [], [], []) }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        func date(_ value: Any?) -> Date? {
            guard let text = value as? String, !text.isEmpty else { return nil }
            return iso.date(from: text) ?? plain.date(from: text)
        }
        let lines = (json["lines"] as? [[String: Any]] ?? []).compactMap { raw -> AutoloopLine? in
            guard let id = raw["id"] as? String else { return nil }
            let paused = raw["paused"].map { !($0 is NSNull) && ($0 as? Bool) != false } ?? false
            return AutoloopLine(id: id, name: raw["name"] as? String ?? id, next: date(raw["next"]), paused: paused)
        }
        let rounds = (json["runs"] as? [[String: Any]] ?? []).compactMap { raw in
            (raw["id"] as? NSNumber).map { (id: $0.intValue, rule: raw["rule"] as? String ?? "", raw: raw) }
        }
        /// Each rule's last round that went well: an earlier one that failed is told no more. The
        /// hub lists 60 rounds, months of them, and a failure stood in the 战情室 as long.
        let fine = rounds.reduce(into: [String: Int]()) { last, round in
            guard ["done", "nothing"].contains(round.raw["state"] as? String ?? ""),
                  (round.raw["error"] as? String ?? "").isEmpty else { return }
            last[round.rule] = max(last[round.rule] ?? 0, round.id)
        }
        let alerts = rounds.compactMap { id, rule, raw -> AutoloopRunAlert? in
            let state = raw["state"] as? String ?? ""
            let error = (raw["error"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard ["failed", "retrying", "unknown"].contains(state) || !error.isEmpty,
                  id > fine[rule] ?? 0,
                  Date().timeIntervalSince(date(raw["finishedAt"]) ?? Date()) < historyWindow else { return nil }
            return AutoloopRunAlert(id: id, rule: rule, message: error.isEmpty ? state : error)
        }
        func string(_ value: Any?) -> String { (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let runs = (json["runs"] as? [[String: Any]] ?? []).compactMap { raw -> AutoloopRun? in
            guard let id = (raw["id"] as? NSNumber)?.intValue, let finished = date(raw["finishedAt"]) else { return nil }
            return AutoloopRun(id: id, rule: string(raw["rule"]), state: string(raw["state"]), finishedAt: finished,
                               summary: string(raw["summary"]), error: string(raw["error"]),
                               link: (raw["link"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        let pastCards = (json["recentCards"] as? [[String: Any]] ?? []).compactMap { raw -> AutoloopPastCard? in
            guard let id = (raw["id"] as? NSNumber)?.intValue, let created = date(raw["createdAt"]) else { return nil }
            let options = raw["options"] as? [String] ?? []
            let choice = (raw["choice"] as? NSNumber).map(\.intValue).flatMap { options.indices.contains($0) ? options[$0] : nil }
            return AutoloopPastCard(id: id, kind: string(raw["kind"]), title: string(raw["title"]), text: string(raw["text"]),
                                    choice: choice, answer: (raw["answer"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                    by: raw["by"] as? String, result: string(raw["result"]),
                                    rule: raw["rule"] as? String, createdAt: created,
                                    decidedAt: date(raw["decidedAt"]), closedAt: date(raw["closedAt"]))
        }
        return (lines, alerts, runs, pastCards)
    }

    nonisolated static func parseStatus(_ text: String) -> (cards: [AutoloopCard], summary: AutoloopSummary)? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var cards: [AutoloopCard] = []
        for raw in json["cards"] as? [[String: Any]] ?? [] {
            guard let blob = try? JSONSerialization.data(withJSONObject: raw),
                  let card = try? JSONDecoder().decode(AutoloopCard.self, from: blob) else { continue }
            cards.append(card)
        }
        cards.sort { $0.id < $1.id }
        var summary = AutoloopSummary()
        if let today = (json["spending"] as? [String: Any])?["today"] as? [String: Any] {
            summary.rounds = (today["rounds"] as? NSNumber)?.intValue ?? 0
            summary.tokens = (today["tokens"] as? NSNumber)?.intValue ?? 0
        }
        if let totals = json["totals"] as? [String: Any] {
            summary.running = (totals["running"] as? NSNumber)?.intValue ?? 0
            summary.queued = (totals["queued"] as? NSNumber)?.intValue ?? 0
            summary.attention = (totals["attention"] as? NSNumber)?.intValue ?? 0
        }
        return (cards, summary)
    }
}
