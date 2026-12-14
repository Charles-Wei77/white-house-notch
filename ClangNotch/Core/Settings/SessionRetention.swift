import Foundation

/// How long a quiet session stays in the Sessions 카드, and which ones are pinned to stay
/// whatever the time (설정 › 에이전트 › "쉬는 세션이 목록에 남는 시간"; 세션 줄 우클릭 › 세션
/// 고정). Read straight from UserDefaults, under the keys `AppSettings` stores them with, so the
/// managers' scans compile without the settings object (`tests/run_activity_checks.py`).
enum SessionRetention {
    static let minutesKey = "sessionKeepMinutes"
    static let pinnedKey = "pinnedSessionIDs"
    static let defaultMinutes = 5
    /// Every listed session is watched and has its history loaded, so the time is bounded.
    static let minutesRange = 1...240

    /// Seconds a session stays listed after its last activity.
    static var keepSeconds: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: minutesKey) as? Int ?? defaultMinutes
        return TimeInterval(min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound) * 60)
    }

    /// Session ids of every agent, as the 세션 줄 has them.
    static var pinned: Set<String> {
        Set((UserDefaults.standard.string(forKey: pinnedKey) ?? "").split(separator: "\n").map(String.init))
    }

    static let closedKey = "closedSessions"

    /// Sessions closed by hand (세션 줄의 ×, 우클릭 › 세션 닫기) and when. One stays off the list,
    /// keep time and pin or not, until it has activity later than that; while it works or waits
    /// on the user the managers list it whatever this says.
    static var closed: [String: Date] {
        (UserDefaults.standard.dictionary(forKey: closedKey) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
    }

    /// Marks older than the longest keep time go: a session quiet that long is off the list anyway.
    static func close(_ ids: [String], at now: Date = Date()) {
        let oldest = now.addingTimeInterval(-TimeInterval(minutesRange.upperBound * 60))
        var marks = closed.filter { $0.value > oldest }
        for id in ids { marks[id] = now }
        UserDefaults.standard.set(marks.mapValues(\.timeIntervalSince1970), forKey: closedKey)
    }

    /// 看过就走: a row whose turn is over and asks nothing leaves once its conversation has been
    /// looked at, the way the × takes it off. Two looks in a row count as looked at, so a
    /// window passed on the way to another doesn't.
    struct Seen {
        private(set) var glimpsed: Set<String> = []

        /// `onScreen`: the rows at rest whose conversation is on screen now. The ones to take off.
        mutating func look(onScreen: Set<String>) -> Set<String> {
            let seen = glimpsed.intersection(onScreen)
            glimpsed = onScreen.subtracting(seen)
            return seen
        }
    }

    static func reopen(_ id: String) {
        var marks = closed
        guard marks.removeValue(forKey: id) != nil else { return }
        UserDefaults.standard.set(marks.mapValues(\.timeIntervalSince1970), forKey: closedKey)
    }
}
