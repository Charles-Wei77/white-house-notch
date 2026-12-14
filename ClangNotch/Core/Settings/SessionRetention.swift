import Foundation

/// Which quiet sessions stay in the Sessions 카드 (설정 › 에이전트 › "세션이 목록에 남는 시간"), as the
/// user set it on 2026-12-14: a row stays until it is closed by hand (× or right-click), until the
/// keep time (24 hours unless set) has passed since its last activity, or until the Mac has been
/// shut down for ten minutes or more. Looking at a conversation takes nothing off: looked at is not
/// done with. A finished session a schedule or a script started leaves after 30 minutes, as every
/// row did before. Working and blocked sessions stay whatever this says; pinned ones stay whatever
/// the time and across a shutdown. Read straight from UserDefaults, under the keys `AppSettings`
/// stores them with, so the managers' scans compile without the settings object
/// (`tests/run_activity_checks.py`).
enum SessionRetention {
    static let hoursKey = "sessionKeepHours"
    static let pinnedKey = "pinnedSessionIDs"
    static let closedKey = "closedSessions"
    static let broughtBackKey = "broughtBackSessions"
    static let clearedKey = "sessionsClearedAt"
    static let bootKey = "sessionsBootTime"
    static let defaultHours = 24
    /// Every listed session is watched and has its history loaded, so the time is bounded; the
    /// brief's cabinet looks back as far.
    static let hoursRange = 1...72
    /// How long a finished session a schedule or a script started stays.
    static let automatedKeepSeconds: TimeInterval = 30 * 60
    /// A shutdown counts once the Mac was off this long: a restart doesn't, nor a start after a
    /// crash (no shutdown is recorded then).
    static let shutdownAtLeast: TimeInterval = 10 * 60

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

    /// Sessions closed by hand (세션 줄의 ×, 우클릭 › 세션 닫기) and when. One stays off the list,
    /// keep time and pin or not, until it has activity later than that; while it works or waits
    /// on the user the managers list it whatever this says.
    static var closed: [String: Date] { marks(closedKey) }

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

    private static var longestKeep: TimeInterval { TimeInterval(hoursRange.upperBound * 3600) }

    private static func marks(_ key: String) -> [String: Date] {
        (UserDefaults.standard.dictionary(forKey: key) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
    }

    private static func save(_ marks: [String: Date], _ key: String) {
        UserDefaults.standard.set(marks.mapValues(\.timeIntervalSince1970), forKey: key)
    }

    // MARK: - 关机清一次

    /// At launch: when the Mac has started since the last launch, and was shut down for ten minutes
    /// or more in between, every row as it stood is taken off (the user, 2026-12-14: 关机就是没有要做的了).
    /// The app quitting or being replaced is not the Mac starting; a restart or a start after a crash
    /// isn't a shutdown. Only the installed copy writes this.
    static func noteBoot() {
        guard let boot = BootRecord.bootTime() else { return }
        let defaults = UserDefaults.standard
        let known = defaults.double(forKey: bootKey)
        defaults.set(boot.timeIntervalSince1970, forKey: bootKey)
        guard known > 0, boot.timeIntervalSince1970 > known + 1 else { return }
        let previousBoot = Date(timeIntervalSince1970: known)
        let records = BootRecord.records(after: previousBoot)
        if clears(previousBoot: previousBoot, boot: boot, shutdowns: records.shutdowns, boots: records.boots) {
            defaults.set(boot.timeIntervalSince1970, forKey: clearedKey)
        }
    }

    /// Whether a shutdown between `previousBoot` and `boot` kept the Mac off for `shutdownAtLeast`:
    /// until the start that followed it, `boot` itself when none is recorded in between. The app
    /// may not have run at every start (quit with ⏻), and a start after a crash has no shutdown.
    static func clears(previousBoot: Date, boot: Date, shutdowns: [Date], boots: [Date]) -> Bool {
        shutdowns.contains { shutdown in
            guard shutdown > previousBoot, shutdown < boot else { return false }
            let next = boots.filter { $0 > shutdown && $0 < boot }.min() ?? boot
            return next.timeIntervalSince(shutdown) >= shutdownAtLeast
        }
    }
}

/// When this Mac last started (`kern.boottime`) and when it was shut down, as the system's login
/// records have them (what `last reboot` lists).
enum BootRecord {
    static func bootTime() -> Date? {
        var time = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec))
    }

    /// Shutdowns and starts recorded after `date`.
    static func records(after date: Date) -> (shutdowns: [Date], boots: [Date]) {
        var shutdowns: [Date] = []
        var boots: [Date] = []
        setutxent_wtmp(0)
        defer { endutxent_wtmp() }
        while let entry = getutxent_wtmp() {
            let type = Int32(entry.pointee.ut_type)
            guard type == SHUTDOWN_TIME || type == BOOT_TIME else { continue }
            let time = Date(timeIntervalSince1970: TimeInterval(entry.pointee.ut_tv.tv_sec))
            guard time > date else { continue }
            if type == SHUTDOWN_TIME { shutdowns.append(time) } else { boots.append(time) }
        }
        return (shutdowns, boots)
    }
}
