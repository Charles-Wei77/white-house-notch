import Foundation

/// Which quiet sessions stay in the Sessions 카드 (설정 › 에이전트 › "세션이 목록에 남는 시간"), as the
/// user set it on 2026-12-14 and 2026-12-19: a row stays until it is closed by hand (× or
/// right-click), until the keep time (12 hours unless set) has passed since its last activity, or
/// until the Mac is shut down; a restart takes nothing off. Nor does looking at a conversation:
/// looked at is not done with. A finished session a schedule or a script started leaves after 30
/// minutes, as every row did before, unless a schedule's stopped short. Working and blocked
/// sessions stay whatever this says; pinned ones stay whatever the time and across a shutdown,
/// unseen ones whatever the time. Read straight from UserDefaults, under the keys `AppSettings`
/// stores them with, so the managers' scans compile without the settings object
/// (`tests/run_activity_checks.py`).
enum SessionRetention {
    static let hoursKey = "sessionKeepHours"
    static let pinnedKey = "pinnedSessionIDs"
    static let closedKey = "closedSessions"
    static let broughtBackKey = "broughtBackSessions"
    static let clearedKey = "sessionsClearedAt"
    static let defaultHours = 12
    /// Every listed session is watched and has its history loaded, so the time is bounded; the
    /// brief's cabinet looks back as far.
    static let hoursRange = 1...72
    /// How long a finished session a schedule or a script started stays.
    static let automatedKeepSeconds: TimeInterval = 30 * 60

    /// Seconds a session stays listed after its last activity.
    static var keepSeconds: TimeInterval {
        let hours = UserDefaults.standard.object(forKey: hoursKey) as? Int ?? defaultHours
        return TimeInterval(min(max(hours, hoursRange.lowerBound), hoursRange.upperBound) * 3600)
    }

    /// Activity at or before this happened before the Mac was last shut down: its rows are gone.
    static var clearedAt: Date {
        let seconds = UserDefaults.standard.double(forKey: clearedKey)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : .distantPast
    }

    /// The last activity a quiet row must be later than to stay listed. `automated`: a finished
    /// session a schedule or a script started.
    static func listedAfter(automated: Bool = false, now: Date = Date()) -> Date {
        let keep = automated ? min(automatedKeepSeconds, keepSeconds) : keepSeconds
        return max(now.addingTimeInterval(-keep), clearedAt)
    }

    /// Session ids of every agent, as the 세션 줄 has them.
    static var pinned: Set<String> {
        Set((UserDefaults.standard.string(forKey: pinnedKey) ?? "").split(separator: "\n").map(String.init))
    }

    /// The conversations that finished and weren't looked at since, by their own ids (a Claude
    /// transcript's, a Codex thread's): `UnseenFinishes` keeps them and sets this.
    static var unseen: Set<String> = []
    /// When the user last went to a conversation, by the same ids and set by the same.
    static var seen: [String: Date] = [:]

    /// What stays listed whatever its last activity: the pinned, the unseen, and those the user went
    /// to within the keep time, which starts over then. Only its green dot kept a row that finished
    /// long ago, so it was gone, and the page showing it empty, seconds after it was clicked (2026-12-24).
    static func kept(now: Date = Date()) -> Set<String> {
        let after = listedAfter(now: now)
        return pinned.union(unseen).union(seen.filter { $0.value > after }.keys)
    }

    /// Sessions closed by hand (세션 줄의 ×, 우클릭 › 세션 닫기) and when. One stays off the list,
    /// keep time and pin or not, until it has activity later than that; while it works or waits
    /// on the user the managers list it whatever this says.
    static var closed: [String: Date] { marks(closedKey) }

    /// Whether a conversation's row was closed by hand after `last`, its last activity. By its own
    /// id, as the brief has it: a Claude row's id ends in "#" and that.
    static func isClosed(_ conversation: String, since last: Date) -> Bool {
        closed.contains { ($0.key == conversation || $0.key.hasSuffix("#" + conversation)) && last <= $0.value }
    }

    /// Marks older than the longest keep time go: a session quiet that long is off the list anyway.
    static func close(_ ids: [String], at now: Date = Date()) {
        var marks = closed.filter { $0.value > now.addingTimeInterval(-longestKeep) }
        for id in ids { marks[id] = now }
        save(marks, closedKey)
    }

    static func reopen(_ id: String) {
        var marks = closed
        guard marks.removeValue(forKey: id) != nil else { return }
        save(marks, closedKey)
    }

    /// Conversations found again in 搜索会话, by conversation id (a Claude transcript's or a Codex
    /// thread's), and when. One is listed as if it had been active then, and stays its keep time.
    static var broughtBack: [String: Date] { marks(broughtBackKey) }

    static func bringBack(_ conversation: String, at now: Date = Date()) {
        var marks = broughtBack.filter { $0.value > now.addingTimeInterval(-longestKeep) }
        marks[conversation] = now
        save(marks, broughtBackKey)
    }

    static var longestKeep: TimeInterval { TimeInterval(hoursRange.upperBound * 3600) }

    private static func marks(_ key: String) -> [String: Date] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
    }

    private static func save(_ marks: [String: Date], _ key: String) {
        UserDefaults.standard.set(marks.mapValues(\.timeIntervalSince1970), forKey: key)
    }

    // MARK: - 关机清一次

    /// The app quits. The system says why it asks for that, when it is the one asking: at a shutdown
    /// every row as it stands is taken off (the user, 2026-12-14: 关机就是没有要做的了; 2026-12-19:
    /// however short). It can't be called off any more then: an app without a Dock icon is asked once
    /// all the others have quit (the system's log, 2026-12-17). A restart and a logout take nothing
    /// off. Nor does a shutdown the app isn't told of (a crash, a forced power-off, the app not
    /// running): the rows then go by the keep time.
    static func noteQuit(_ event: NSAppleEventDescriptor?, at now: Date = Date()) {
        guard event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.typeCodeValue == OSType(kAEShutDown) else { return }
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: clearedKey)
    }
}
