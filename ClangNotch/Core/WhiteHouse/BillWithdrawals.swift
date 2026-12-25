import Foundation
import SwiftUI

/// 撤案: bills taken off the desk because they no longer need following up.
///
/// - An autoloop card is closed for real with `agent-autoloop resolve`, but only after the
///   undo window (`AutoloopManager.withdraw`); until then 撤销 puts it back.
/// - A Claude, Codex or Antigravity session waiting on the user is only hidden, in the notch and the brief
///   alike: nothing is sent to it, stopped or deleted. The hide is keyed by the session and
///   the request it is waiting on, or covers what its last words leave open up to then, so the
///   same session comes back on its own when it asks something new. Clearing a request in the
///   notch is the same record.
///
/// The record of both is kept in UserDefaults, so hidden sessions stay hidden across
/// launches and the brief can list today's 撤案 and restore the sessions among them.
@MainActor
final class BillWithdrawals: ObservableObject {
    static let shared = BillWithdrawals()

    struct Record: Codable, Identifiable, Equatable {
        enum Kind: String, Codable { case card, session }
        enum State: String, Codable {
            /// A card inside its undo window.
            case pending
            /// A card `resolve` closed.
            case resolved
            /// A card `resolve` turned down: it is back on the desk.
            case failed
            /// A session, hidden until it asks something else.
            case hidden
        }

        let id: String
        let kind: Kind
        /// The brief's bill id: `card-<n>` or `claude:<conversation>` / `codex:<thread>`.
        let billId: String
        /// What the session was waiting on (see `fingerprint(for:question:)`); empty for a card.
        let fingerprint: String
        let title: String
        let reason: String
        let at: Date
        var state: State

        var cardId: Int? { kind == .card ? Int(billId.dropFirst("card-".count)) : nil }

        /// The request a session was hidden on; nil for a permission, a text question, or a
        /// notification, whose id is temporary.
        var requestId: String? {
            guard kind == .session, fingerprint.hasPrefix("req:") else { return nil }
            let id = String(fingerprint.dropFirst("req:".count))
            return ClaudeInputRequest.isNotification(id) ? nil : id
        }
    }

    /// The undo banner: the latest 撤案, for `AutoloopManager.undoWindow` seconds.
    struct Banner: Equatable {
        let recordId: String
        let title: String
        let token = UUID()
    }

    @Published private(set) var records: [Record] = []
    @Published private(set) var banner: Banner?
    /// Requests inside their undo window, each with its window's own token. The brief has
    /// already let go of them; the notch shows 撤销 in their place and hides them after it,
    /// so a hook waiting on the answer is still there for 撤销.
    @Published private(set) var undoable: [String: UUID] = [:]

    private let defaults: UserDefaults
    private static let defaultsKey = "whiteHouse.withdrawnBills"
    /// A hidden session is kept this long: past it the brief no longer lists the session anyway.
    private static let keepSessions: TimeInterval = 14 * 24 * 3600
    private static let keepCards: TimeInterval = 3 * 24 * 3600

    #if DEBUG
    /// The brief's sample cards (negative ids) withdrawn in this run; they never reach the CLI.
    private var sampleTimers: [String: UUID] = [:]
    /// A copy started on the brief's samples, as the verify run's are, only looks: it shares the
    /// installed app's defaults, and its whole list written back would drop what that app
    /// withdrew since this copy read them.
    nonisolated static let looksOnly = CommandLine.arguments.contains("--white-house-sample")
    #else
    nonisolated static let looksOnly = false
    #endif
    /// Off: everything stays in memory, read once at the start.
    private let writes: Bool

    init(defaults: UserDefaults = .standard, writes: Bool = !looksOnly) {
        self.defaults = defaults
        self.writes = writes
        load()
    }

    // MARK: Queries

    /// Today's 撤案, newest first: what the brief's 已撤案 N lists.
    var today: [Record] {
        records.filter { Calendar.current.isDateInToday($0.at) }.sorted { $0.at > $1.at }
    }

    func hidesSession(_ billId: String, fingerprint: String) -> Bool {
        records.contains { $0.kind == .session && $0.state == .hidden && $0.billId == billId && $0.fingerprint == fingerprint }
    }

    /// Whether the notch leaves a request out: withdrawn, and past its undo window.
    func hidesRequest(_ id: String) -> Bool {
        undoable[id] == nil && records.contains { $0.state == .hidden && $0.requestId == id }
    }

    /// When the user last put away what a session asks, in the brief or the notch. A request's turn
    /// often ends on the same question in words, which would put the session back on the desk: what
    /// it said up to then is covered too. Not by a permission's, which goes by its own words.
    func putAwayAt(_ billId: String) -> Date? {
        records.filter { $0.state == .hidden && $0.billId == billId && !$0.fingerprint.hasPrefix("perm:") }.map(\.at).max()
    }

    func hidesText(_ billId: String, lastSaid: Date) -> Bool {
        putAwayAt(billId).map { lastSaid <= $0 } ?? false
    }

    /// A card on its way out (or out) through 撤案. Real cards are also kept off
    /// `AutoloopManager.cards`; this is what keeps the brief's DEBUG samples off the desk.
    func hidesCard(_ id: Int) -> Bool {
        records.contains { $0.kind == .card && $0.cardId == id && ($0.state == .pending || $0.state == .resolved) }
    }

    /// What a waiting session is waiting on: the request's own id when there is one, else the
    /// question's text (normalised, so the live state and the transcript ledger agree on it).
    static func fingerprint(for ask: SessionAsk, question: String?) -> String {
        switch ask {
        case .claudeQuestion(let request, _, _), .claudeNextStep(let request, _, _, _):
            return "req:\(request.id)"
        case .codexQuestion(let request, _, _):
            return "req:\(request.id)"
        case .permission(let item):
            return "perm:" + (item.map { "\($0.toolName):\(textHash($0.text.full))" } ?? textHash(question ?? ""))
        case .text:
            return "text:" + textHash(question ?? "")
        }
    }

    /// FNV-1a over the text without whitespace, first 160 characters: stable across launches.
    private static func textHash(_ text: String) -> String {
        let squeezed = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
            .map(Character.init).prefix(160))
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in squeezed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    // MARK: 撤案

    /// 撤案 for a waiting session: hides this question only. Nothing goes to the session.
    func withdraw(session: BriefSession, ask: SessionAsk) {
        let record = hide(billId: session.id, title: session.title, undoable: true,
                          fingerprint: Self.fingerprint(for: ask, question: session.question))
        show(Banner(recordId: record.id, title: session.title))
    }

    /// The same from the notch. `undoable` leaves 撤销 in its place for the undo window;
    /// without it the request is gone at once, and 恢复 in the brief brings it back.
    func withdraw(requestId: String, billId: String, title: String, undoable: Bool) {
        hide(billId: billId, title: title, undoable: undoable, fingerprint: "req:\(requestId)")
    }

    @discardableResult
    private func hide(billId: String, title: String, undoable canUndo: Bool, fingerprint: String) -> Record {
        let record = Record(id: "\(billId)#\(fingerprint)", kind: .session, billId: billId, fingerprint: fingerprint,
                            title: title, reason: "", at: Date(), state: .hidden)
        records.removeAll { $0.id == record.id }
        records.append(record)
        save()
        // "claude:<conversation>", as the brief names its sessions, listed in the notch or not.
        Overnight.shared.markSeen([billId], at: record.at)
        if let conversation = billId.split(separator: ":", maxSplits: 1).last {
            UnseenFinishes.shared.see([String(conversation)], "its question was put away", inBrief: true)
        }
        guard let requestId = record.requestId else {
            markText(of: billId)
            return record
        }
        guard canUndo else {
            undoable[requestId] = nil
            mark(requestId, withdrawn: true)
            markText(of: billId)
            return record
        }
        let token = UUID()
        undoable[requestId] = token
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(AutoloopManager.undoWindow))
            guard self.undoable[requestId] == token else { return }
            self.undoable[requestId] = nil
            self.mark(requestId, withdrawn: true)
            self.markText(of: billId)
        }
        return record
    }

    private func mark(_ requestId: String, withdrawn: Bool) {
        ClaudeCodeManager.shared.setInputRequest(id: requestId, withdrawn: withdrawn)
        CodexManager.shared.setInputRequest(id: requestId, withdrawn: withdrawn)
    }

    /// The same for what the session's last words leave open: the notch showed it red until its row
    /// was closed (2 of the 8 put away in two weeks, 2026-12-24).
    private func markText(of billId: String) {
        let parts = billId.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let at = putAwayAt(billId)
        switch parts[0] {
        case "claude": ClaudeCodeManager.shared.setPutAway(parts[1], at: at)
        case "codex": CodexManager.shared.setPutAway(parts[1], at: at)
        default: GeminiManager.shared.setPutAway(parts[1], at: at)
        }
    }

    /// 撤案 for an autoloop card: `resolve` with the reason, once the undo window passes.
    func withdraw(card: AutoloopCard, reason: String?) {
        let id = "card-\(card.id)"
        let trimmed = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let result = trimmed.isEmpty ? AutoloopManager.defaultWithdrawResult : "已撤案：\(trimmed)"
        records.removeAll { $0.id == id }
        records.append(Record(id: id, kind: .card, billId: id, fingerprint: "", title: card.title,
                              reason: result, at: Date(), state: .pending))
        save()
        show(Banner(recordId: id, title: card.title))
        #if DEBUG
        if card.id < 0 {
            // A sample: nothing to resolve. Marks it done after the window, like a real one.
            let token = UUID()
            sampleTimers[id] = token
            debugLog("[WhiteHouse] sample card \(card.id) withdrawn; no agent-autoloop call")
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.bannerHold))
                guard self.sampleTimers[id] == token else { return }
                self.sampleTimers[id] = nil
                self.setState(id, .resolved)
            }
            return
        }
        #endif
        guard card.id > 0 else { return }
        AutoloopManager.shared.withdraw(card, reason: reason) { [weak self] ok in
            self?.setState(id, ok ? .resolved : .failed)
        }
    }

    /// 撤销 from the banner: a card inside its window goes back on the desk, a session comes back.
    func undo(_ recordId: String) {
        guard let record = records.first(where: { $0.id == recordId }) else { return }
        // Whichever way it went, its banner has done its job (a sample's used to stay up).
        defer { if banner?.recordId == recordId { banner = nil } }
        switch record.kind {
        case .session:
            restore(record)
        case .card:
            guard record.state == .pending else { return }
            #if DEBUG
            if let cardId = record.cardId, cardId < 0 {
                sampleTimers[recordId] = nil
                remove(recordId)
                return
            }
            #endif
            if let cardId = record.cardId, AutoloopManager.shared.undoWithdrawal(cardId) {
                remove(recordId)
            }
        }
    }

    /// 恢复 from the 已撤案 list: a session bill comes back. A resolved card can't.
    func restore(_ record: Record) {
        guard record.kind == .session else { return }
        remove(record.id)
        if banner?.recordId == record.id { banner = nil }
        markText(of: record.billId)
        guard let requestId = record.requestId else { return }
        undoable[requestId] = nil
        mark(requestId, withdrawn: false)
        // Quiet for longer than the notch keeps a session: it has to be read again.
        if record.billId.hasPrefix("claude:") {
            ClaudeCodeManager.shared.relist(conversation: String(record.billId.dropFirst("claude:".count)))
        }
    }

    /// 撤销 from the notch, which knows the request and not the record.
    func undoRequest(_ requestId: String) {
        guard let record = records.first(where: { $0.requestId == requestId }) else { return }
        restore(record)
    }

    /// 撤销 for a card from the notch, which knows the card and not the record.
    func undoCard(_ cardId: Int) {
        undo("card-\(cardId)")
    }

    func dismissBanner() {
        banner = nil
    }

    // MARK: Private

    private func show(_ banner: Banner) {
        self.banner = banner
        let token = banner.token
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.bannerHold))
            if self.banner?.token == token { self.banner = nil }
        }
    }

    /// The undo window; `--white-house-withdraw-demo` holds a sample's banner longer, to look at it.
    private static var bannerHold: TimeInterval {
        #if DEBUG
        if CommandLine.arguments.contains("--white-house-withdraw-demo") { return 40 }
        #endif
        return AutoloopManager.undoWindow
    }

    private func setState(_ id: String, _ state: Record.State) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        records[index].state = state
        save()
        if state != .pending, banner?.recordId == id { banner = nil }
    }

    private func remove(_ id: String) {
        records.removeAll { $0.id == id }
        save()
    }

    private func load() {
        // `--demo` reads and writes nothing real.
        guard !DemoMode.isActive, let data = defaults.data(forKey: Self.defaultsKey),
              let decoded = try? JSONDecoder().decode([Record].self, from: data) else { return }
        let now = Date()
        records = decoded.compactMap { record in
            let age = now.timeIntervalSince(record.at)
            switch record.kind {
            case .session:
                return age < Self.keepSessions ? record : nil
            case .card:
                guard age < Self.keepCards else { return nil }
                // A window cut short by a quit: the quit ran (or tried) its resolve.
                var record = record
                if record.state == .pending { record.state = .resolved }
                // Samples belong to the run that made them.
                return (record.cardId ?? 0) > 0 ? record : nil
            }
        }
    }

    private func save() {
        guard !DemoMode.isActive, writes else { return }
        // DEBUG samples stay out of what is saved.
        let kept = records.filter { $0.kind == .session ? !$0.billId.hasPrefix("sample:") : ($0.cardId ?? 0) > 0 }
        if let data = try? JSONEncoder().encode(kept) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}
