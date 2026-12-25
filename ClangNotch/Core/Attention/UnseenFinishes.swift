import AppKit
import Combine

/// A listed session, as far as 没看 asks about it.
struct FinishedSession {
    /// The conversation's own id: a row's changes when its transcript moves.
    let id: String
    let row: String
    let agent: AgentKind
    var ended: TurnEnd?
    /// Asked for only where it decides: it reads how the last reply closes.
    var standing: () -> SessionStanding = { .done }
    var lastUpdate: Date?
    /// A program runs it and reads what it says (`claude -p`, `codex exec`).
    var isProgram = false
    /// A schedule or a rule of the 中台 starts its turns.
    var isAutomated = false
    /// Where the user's own messages are read; nil for one whose every turn is theirs (Codex,
    /// Antigravity, an SSH host's).
    var transcript: URL?
}

/// What tells whether the user knows how a session's last turn ended.
struct FinishEvidence: Equatable, Sendable {
    /// Its app, or its terminal, is the one in front.
    var appInFront = false
    /// The conversation itself is on screen; nil where only its app can be told.
    var onScreen: Bool?
    /// When it was last brought up, where its app notes that.
    var opened: Date?
    /// Its app has the turn as read.
    var read = false
    /// Nothing is left to open: archived, or taken back to an earlier message, from which it goes
    /// on as another conversation.
    var gone = false
    var wrote: OwnMessage?
}

/// The user's own last message in a Claude conversation: typed, a button pressed, sent from the
/// phone, or queued while a turn ran. A schedule's or another session's isn't marked `human`.
struct OwnMessage: Equatable, Sendable {
    let at: Date
    /// A queued one doesn't say where it came from: then as the one before it.
    let onPhone: Bool

    /// nil when they never wrote in it.
    static func last(in transcript: URL) -> OwnMessage? {
        func isTheirs(_ part: [String: Any]?) -> Bool { (part?["origin"] as? [String: Any])?["kind"] as? String == "human" }
        var queued: Date?
        let sent: OwnMessage? = JSONLTail.newest(in: transcript, holding: [#""kind":"human""#]) { line in
            guard let at = (line["timestamp"] as? String).flatMap(JSONLDate.parse) else { return nil }
            if line["type"] as? String == "user", isTheirs(line) {
                let platform = line["clientPlatform"] as? String
                return OwnMessage(at: queued ?? at, onPhone: platform == "ios" || platform == "android")
            }
            if isTheirs(line["attachment"] as? [String: Any]) { queued = queued ?? at }
            return nil
        }
        return sent ?? queued.map { OwnMessage(at: $0, onPhone: false) }
    }
}

/// When a finished session counts as 没看, as the user settled it on 2026-12-21: the number to
/// match is the Claude app's own of unread conversations. Looked at or written to, it is read.
/// What a schedule ran doesn't count unless an error stopped it or it broke off.
enum UnseenRule {
    /// Why a finish is no news to the user; nil when it is.
    static func whySeen(_ session: FinishedSession, _ end: TurnEnd, _ found: FinishEvidence) -> String? {
        if session.isProgram { return "a program's" }
        if session.isAutomated, !end.stoppedShort, found.wrote == nil { return "a schedule's" }
        if found.gone { return "archived or taken back" }
        if let why = whyLookedAt(end, found) { return why }
        guard let wrote = found.wrote else { return nil }
        if wrote.at > end.knownFrom { return "answered" }
        // Read there: the Claude app never has these as unread either (19 of 19, 2026-12-21). One
        // that broke off sent the phone nothing to read.
        return !end.brokeOff && wrote.onPhone && found.opened ?? .distantPast < wrote.at ? "sent from the phone" : nil
    }

    static func whyLookedAt(_ end: TurnEnd, _ found: FinishEvidence) -> String? {
        if found.read || found.opened ?? .distantPast > end.knownFrom { return "opened since" }
        return found.onScreen ?? found.appInFront ? "on screen" : nil
    }
}

/// 没看: the conversations that finished while the user looked elsewhere, each counted once however
/// often it finishes, until they open it, write to it or mark it 已阅. One at work again isn't
/// counted until it stands still. Kept over a relaunch; a finish while the app was off is judged at
/// the next launch by what the agents' apps noted.
@MainActor
final class UnseenFinishes: ObservableObject {
    struct Record: Codable, Equatable {
        /// Up to when every conversation's finishes are settled, one way or the other.
        var since: Date
        /// The last finish settled of each that finished later. One date for all of them would
        /// drop what ended just before another conversation's finish and wasn't judged yet.
        var settled: [String: Date] = [:]
        /// The finish each unseen conversation waits on, by its id.
        var unseen: [String: TurnEnd] = [:]
        /// When the user last went to each: its row stays from then on (`SessionRetention.kept`).
        /// A record from before 2026-12-24 has none.
        var seen: [String: Date]?

        func isNew(_ id: String, _ end: TurnEnd) -> Bool { end.at > settled[id] ?? since }

        /// One that finished longer ago than any session stays listed needs no date of its own.
        mutating func settle(_ id: String, _ end: TurnEnd) {
            settled[id] = end.at
            since = max(since, end.at.addingTimeInterval(-SessionRetention.longestKeep))
            settled = settled.filter { $0.value > since }
        }
    }

    struct Row: Equatable {
        let agent: AgentKind
        let end: TurnEnd
    }

    /// The unseen ones that stand still, those that ask something among them, by their rows.
    @Published private(set) var rows: [String: Row] = [:]

    private(set) var record: Record
    private var judging: [String: TurnEnd] = [:]
    /// The last line each was read again for.
    private var readUpTo: [String: Date] = [:]
    private var looking: Task<Void, Never>?
    private var looksLeft = 0
    private var follows: Set<AnyCancellable> = []

    private let sessions: @MainActor () -> [FinishedSession]
    private let witness: @MainActor ([FinishedSession]) async -> [String: FinishEvidence]
    private let save: @MainActor (Record) -> Void
    private let tellBrief: @MainActor ([FinishedSession]) -> Void
    private let lookEvery: Duration

    /// `tellBrief`: the user has seen how these stand, for the brief's 夜里处理的事项.
    init(_ record: Record, lookEvery: Duration = .seconds(1), sessions: @escaping @MainActor () -> [FinishedSession],
         witness: @escaping @MainActor ([FinishedSession]) async -> [String: FinishEvidence],
         tellBrief: @escaping @MainActor ([FinishedSession]) -> Void = { _ in },
         save: @escaping @MainActor (Record) -> Void) {
        self.record = record
        self.lookEvery = lookEvery
        self.sessions = sessions
        self.witness = witness
        self.tellBrief = tellBrief
        self.save = save
        tellTheList()
    }

    private func tellTheList() {
        SessionRetention.unseen = Set(record.unseen.keys)
        SessionRetention.seen = record.seen ?? [:]
    }

    /// From now on every change of a session, and every app that comes to the front.
    func follow(_ changes: AnyPublisher<Void, Never>) {
        changes.throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            // They are told before they change: read once they have.
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.review() }
            .store(in: &follows)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.look() }
            .store(in: &follows)
        save(record)
        review()
    }

    /// The user went to these sessions, closed them or put their question away; by their rows or
    /// their own ids. `inBrief`: marked read in the brief, which has its own by then. `until`: what
    /// they read was as it stood then. One that has finished again since is news still.
    func see(_ ids: [String], _ why: String, inBrief: Bool = false, until: Date = .distantFuture) {
        let seen = sessions().filter { ids.contains($0.row) || ids.contains($0.id) }
        forget(seen.map(\.id), endsOf: seen, why, until: until)
        if !inBrief { tellBrief(seen) }
    }

    /// 全部已阅: also a finish being judged just now, and marks of conversations not listed just then.
    func seeAll() {
        let atRest = sessions().filter { !$0.standing().isUnderway }
        forget(Array(record.unseen.keys), endsOf: atRest, "all marked read")
        tellBrief(atRest)
    }

    func review() {
        let listed = sessions()
        var left: [FinishedSession] = []
        for session in listed {
            let mark = record.unseen[session.id]
            let new = session.ended.flatMap { record.isNew(session.id, $0) ? $0 : nil }
            guard new != nil || mark != nil else { continue }
            if session.standing().isUnderway {
                // Whoever starts a turn there has seen the last one. A Codex turn that broke off reads
                // as under way again after a relaunch, by the same last line, until nothing is found
                // to run it.
                if session.transcript == nil, let mark, session.lastUpdate.map({ $0 > mark.at }) ?? true {
                    forget([session.id], "answered", looked: false)
                }
            } else if let new {
                guard judging[session.id] != new else { continue }
                judging[session.id] = new
                Task { await judge(session, new) }
            } else if let mark, session.ended == nil, let last = session.lastUpdate, last > mark.at,
                      readUpTo[session.id] != last {
                // The turn since was stopped by the user, or was one Claude had started by itself.
                readUpTo[session.id] = last
                if session.transcript == nil {
                    forget([session.id], "answered", looked: false)
                } else {
                    left.append(session)
                }
            }
        }
        if !left.isEmpty { Task { await check(left) } }
        show(listed)
    }

    private func judge(_ session: FinishedSession, _ end: TurnEnd) async {
        let found = await witness([session])[session.id] ?? FinishEvidence()
        if judging[session.id] == end { judging[session.id] = nil }
        // It went on meanwhile, and is judged once it stands still; or the user was just there.
        guard let now = sessions().first(where: { $0.id == session.id }), now.ended == end,
              !now.standing().isUnderway, record.isNew(session.id, end) else { return }
        let why = UnseenRule.whySeen(session, end, found)
        AttentionLog.write("finish: \(session.id.suffix(8)) \(why.map { "seen, " + $0 } ?? "unseen")")
        record.settle(session.id, end)
        record.unseen[session.id] = why == nil ? end : nil
        changed()
    }

    /// Looks every second while an app of theirs is in front, and three times more once it has
    /// left: the Claude app notes what was brought up a second later.
    private func look() {
        looksLeft = 3
        guard looking == nil, !record.unseen.isEmpty else { return }
        looking = Task { [weak self] in
            while let self, self.looksLeft > 0, !self.record.unseen.isEmpty {
                self.looksLeft -= 1
                if await self.check(self.sessions().filter { self.record.unseen[$0.id] != nil }) { self.looksLeft = 3 }
                try? await Task.sleep(for: self.lookEvery)
            }
            self?.looking = nil
        }
    }

    /// Takes off those of `marked` the user has seen by now. Whether an app of theirs is in front.
    @discardableResult
    private func check(_ marked: [FinishedSession]) async -> Bool {
        let ends = record.unseen
        let running = Set(marked.filter { $0.standing().isUnderway }.map(\.id))
        let found = await witness(marked.map { session in
            // Its transcript grows by the second, and its last message may be what set it going.
            var session = session
            if running.contains(session.id) { session.transcript = nil }
            return session
        })
        for session in marked {
            // Finished again meanwhile: what was found says nothing of that.
            guard let end = ends[session.id], record.unseen[session.id] == end, let evidence = found[session.id] else { continue }
            let why = running.contains(session.id) ? UnseenRule.whyLookedAt(end, evidence)
                : UnseenRule.whySeen(session, end, evidence)
            if let why { forget([session.id], why, looked: !evidence.gone) }
        }
        return found.values.contains(where: \.appInFront)
    }

    /// Takes the marks off `ids`. `endsOf`: how these stand is settled too, judged yet or not.
    /// `looked`: the user went to them, so their rows stay for the keep time from now.
    private func forget(_ ids: [String], endsOf sessions: [FinishedSession] = [], _ why: String, looked: Bool = true,
                        until: Date = .distantFuture) {
        let before = record
        for session in sessions {
            if let end = session.ended, end.at <= until, record.isNew(session.id, end) { record.settle(session.id, end) }
        }
        for id in ids {
            guard let end = record.unseen[id], end.at <= until else { continue }
            record.unseen[id] = nil
            AttentionLog.write("seen: \(id.suffix(8)), \(why)")
        }
        if looked, !ids.isEmpty {
            let now = Date()
            record.seen = (record.seen ?? [:]).filter { $0.value > now.addingTimeInterval(-SessionRetention.longestKeep) }
                .merging(ids.map { ($0, now) }) { $1 }
        }
        if record != before { changed() }
    }

    private func changed() {
        tellTheList()
        save(record)
        show(sessions())
    }

    private func show(_ listed: [FinishedSession]) {
        var now: [String: Row] = [:]
        for session in listed {
            guard let end = record.unseen[session.id], !session.standing().isUnderway else { continue }
            now[session.row] = Row(agent: session.agent, end: end)
        }
        guard rows != now else { return }
        // Also one unseen since before a relaunch, listed again only by now.
        let news = now.contains { rows[$0.key] != $0.value }
        rows = now
        if news { look() }
    }
}
