import AppKit
import Combine
import CoreGraphics
import Foundation

/// A stretch away from the Mac: `start` is the last mouse or key input before it, `end` the
/// first one after.
struct AwaySpan: Codable, Equatable {
    var start: Date
    var end: Date

    var length: TimeInterval { end.timeIntervalSince(start) }
    func contains(_ date: Date) -> Bool { date >= start && date <= end }

    /// When a card that is off the desk now happened in it: its closing, or its answer, if that
    /// was in it, else its arrival if that was; nil if none was. A card that came before and was
    /// closed in it is the night's too (one waited 4 hours 42 minutes, 2026-12-07).
    func time(created: Date, decided: Date?, closed: Date?) -> Date? {
        [closed, decided].compactMap { $0 }.first(where: contains) ?? (contains(created) ? created : nil)
    }
}

/// When the user was away long enough to have slept. Pure, so the checks can drive it.
enum AwayLog {
    /// A gap this long between two inputs is time away.
    static let gap: TimeInterval = 30 * 60
    /// Back for less than this, and the next time away belongs to the same night (a look at
    /// the screen at three in the morning).
    static let rejoin: TimeInterval = 60 * 60
    /// Away this long in all, the times back in between not counted, is a night: two breaks of
    /// an evening with work between them are not.
    static let night: TimeInterval = 4 * 3600

    struct State: Codable, Equatable {
        /// The latest input seen.
        var lastInput: Date?
        /// The latest time away, joined with the ones before it that it rejoins: from the first
        /// one's start to the last one's end.
        var chain: AwaySpan?
        /// How long of `chain` was away.
        var chainAway: TimeInterval = 0
        /// The latest chain away long enough to be a night.
        var night: AwaySpan?
    }

    /// Whether a look at the idle clock finds input since the look before, both by the uptime. With
    /// the lid closed the Mac wakes for itself every quarter of an hour, and the idle time, which
    /// stands still while it sleeps like the uptime, made the last input come out later at each: a
    /// night began up to 40 minutes late (the four times it was closed in the days to 2026-12-25).
    static func isNew(_ input: TimeInterval, after last: TimeInterval?) -> Bool {
        last.map { input > $0 + 1 } ?? true
    }

    /// One look at the idle clock: `input` is when the latest mouse or key input was.
    static func step(_ state: State, input: Date) -> State {
        var next = state
        guard let last = state.lastInput else {
            next.lastInput = input
            return next
        }
        guard input > last else { return state }
        next.lastInput = input
        guard input.timeIntervalSince(last) >= gap else { return next }
        let away = AwaySpan(start: last, end: input)
        if let chain = state.chain, away.start.timeIntervalSince(chain.end) < rejoin {
            next.chain = AwaySpan(start: chain.start, end: away.end)
            next.chainAway = state.chainAway + away.length
        } else {
            next.chain = away
            next.chainAway = away.length
        }
        if let chain = next.chain, next.chainAway >= night { next.night = chain }
        return next
    }

    /// An item marked 已阅 as it stood at `markedAt`, its time then, reads as read until something
    /// newer happens to it: a session's next question, another turn, though it came before the
    /// click and showed only after it.
    static func read(_ markedAt: Date?, _ when: Date) -> Bool {
        markedAt.map { $0 >= when } ?? false
    }
}

/// 夜里处理的事项: the last night away from the Mac, and which of its items have been read.
/// The idle clock is read every 20 seconds, as the Mac goes to sleep and right after it wakes; a
/// night shows in the brief until 18 hours after the user came back.
@MainActor
final class Overnight: ObservableObject {
    static let shared = Overnight()

    static let shownFor: TimeInterval = 18 * 3600

    /// This copy keeps the record: started with no flags, as the installed app is. A copy started
    /// with any (the verify run's, one opened on a page or on samples) shares its settings and
    /// only reads them: a time away, a 已阅 or the desk's past cards of its own would overwrite
    /// the installed app's.
    nonisolated static func keepsRecord(_ arguments: [String]) -> Bool {
        !arguments.dropFirst().contains { $0.hasPrefix("--") }
    }
    nonisolated static let recordsHere = keepsRecord(CommandLine.arguments)

    @Published private(set) var state: AwayLog.State
    /// The night's items marked 已阅, each by its time then (`AwayLog.read`).
    @Published private(set) var seen: [String: Date]

    private let defaults = UserDefaults.standard
    private static let stateKey = "overnightAway"
    private static let seenKey = "overnightSeenAt"
    private static let seenNightKey = "overnightSeenNight"
    private var timer: Timer?
    private var sleepObservers: [NSObjectProtocol] = []
    /// When the latest input was, by the uptime.
    private var lastInput: TimeInterval?
    /// A night that didn't happen, to look at the list (the DEBUG flags below) or for a
    /// `--demo` copy's brief (`demoApply`).
    private var madeUp: AwaySpan?

    private init() {
        #if DEBUG
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--white-house-away"), i + 1 < args.count, let from = Double(args[i + 1]) {
            // `--white-house-away <hours ago> [<hours ago>]`: a night over real data, from the first
            // to the second (a minute ago without one).
            let now = Date()
            let to = i + 2 < args.count ? Double(args[i + 2]) : nil
            madeUp = AwaySpan(start: now.addingTimeInterval(-from * 3600),
                              end: to.map { now.addingTimeInterval(-$0 * 3600) } ?? now.addingTimeInterval(-60))
        } else if args.contains("--white-house-overnight-sample") {
            let now = Date()
            // The samples' older two bills fall in it, the newer ones after.
            madeUp = AwaySpan(start: now.addingTimeInterval(-9 * 3600), end: now.addingTimeInterval(-30 * 60))
        }
        #endif
        let stored = defaults.data(forKey: Self.stateKey)
            .flatMap { try? JSONDecoder().decode(AwayLog.State.self, from: $0) } ?? AwayLog.State()
        state = stored
        seen = [:]
        seen = stored.night.map(storedSeen) ?? [:]
        if madeUp != nil { seen = [:] }
    }

    /// `--demo`: the made-up night its brief reports on (`DemoBrief`).
    func demoApply(night: AwaySpan) {
        madeUp = night
        seen = [:]
    }

    /// The night to report on, while it is fresh.
    var night: AwaySpan? {
        if let madeUp { return madeUp }
        guard let night = state.night, Date().timeIntervalSince(night.end) < Self.shownFor else { return nil }
        return night
    }

    func isSeen(_ id: String, at when: Date) -> Bool {
        AwayLog.read(seen[id], when)
    }

    func start() {
        guard timer == nil else { return }
        sample()
        // Often enough that the night ends close to when the user came back.
        let timer = Timer(timeInterval: 20, repeats: true) { _ in
            Task { @MainActor in Overnight.shared.sample() }
        }
        timer.tolerance = 5
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        // As the lid closes too: what was typed since the last tick is the last of the day.
        sleepObservers = [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification].map {
            NSWorkspace.shared.notificationCenter.addObserver(forName: $0, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Overnight.shared.sample() }
            }
        }
    }

    private func sample() {
        // Any input: mouse, keys, trackpad.
        guard let any = CGEventType(rawValue: ~0) else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
        let input = ProcessInfo.processInfo.systemUptime - idle
        guard AwayLog.isNew(input, after: lastInput) else { return }
        lastInput = input
        let next = AwayLog.step(state, input: Date().addingTimeInterval(-idle))
        guard next != state else { return }
        if next.night?.start != state.night?.start { seen = [:] }
        state = next
        guard Self.recordsHere, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Self.stateKey)
    }

    /// 已阅 for these items as they showed, at `when`: news of one that comes in later stays unread.
    func markSeen(_ ids: [String], at when: Date) {
        guard let night, !ids.isEmpty else { return }
        let marks = Dictionary(ids.map { ($0, when) }) { $1 }
        seen.merge(marks) { $1 }
        write(night) { $0.merge(marks) { $1 } }
    }

    /// The marks stored for `night`; none for an earlier night's.
    private func storedSeen(_ night: AwaySpan) -> [String: Date] {
        guard defaults.object(forKey: Self.seenNightKey) as? Double == night.start.timeIntervalSince1970,
              let marks = defaults.dictionary(forKey: Self.seenKey) as? [String: Double] else { return [:] }
        return marks.mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// One mark changed in the stored ones, the others left as they are.
    private func write(_ night: AwaySpan, _ change: (inout [String: Date]) -> Void) {
        guard Self.recordsHere else { return }
        var marks = storedSeen(night)
        change(&marks)
        defaults.set(marks.mapValues(\.timeIntervalSince1970), forKey: Self.seenKey)
        defaults.set(night.start.timeIntervalSince1970, forKey: Self.seenNightKey)
    }
}
