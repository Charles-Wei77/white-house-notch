import Foundation

/// A scheduled task as the Claude desktop app's scheduler has it.
struct ScheduledTask: Equatable {
    let id: String
    /// What the app calls the task, and so the sessions it starts.
    let name: String?
    /// The `description:` line of its SKILL.md.
    let description: String
    /// Its schedule as the scheduler keeps it: minute, hour, day of month, month, day of week.
    let cron: String
    let created: Date?

    /// The brief's standing orders: what the scheduler still runs, again and again. Deleting a
    /// task leaves its `~/.claude/scheduled-tasks` folder behind, so a folder says nothing; a
    /// task that is switched off or runs once is never late either.
    /// `store` holds one `scheduled-tasks.json` per account and workspace, two folders down.
    static func standing(in store: URL) -> [ScheduledTask] {
        let fm = FileManager.default
        func folders(_ url: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        }
        var found: [String: ScheduledTask] = [:]
        for workspace in folders(store).flatMap(folders) {
            guard let data = try? Data(contentsOf: workspace.appendingPathComponent("scheduled-tasks.json")),
                  let registry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let records = registry["scheduledTasks"] as? [[String: Any]] else { continue }
            for record in records {
                guard let id = record["id"] as? String,
                      record["enabled"] as? Bool == true,
                      let cron = record["cronExpression"] as? String, !cron.isEmpty else { continue }
                let skill = (record["filePath"] as? String).flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
                let description = skill?.prefix(2000).split(separator: "\n")
                    .first { $0.hasPrefix("description:") }
                    .map { $0.dropFirst("description:".count).trimmingCharacters(in: .whitespaces) } ?? ""
                let created = (record["createdAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
                found[id] = ScheduledTask(id: id, name: record["displayName"] as? String,
                                          description: description, cron: cron, created: created)
            }
        }
        return found.values.sorted { $0.id < $1.id }
    }

    /// How long the task may go after a run before it reads as late: the longest stretch of days
    /// its schedule skips, and two hours. A day and two hours for a daily task, three days for
    /// one that rests over a weekend, a week and six hours for a weekly one. Read from the
    /// schedule's days of the week, not from the description: a task for "交易日" rests over the
    /// weekend the same as one for "工作日".
    var lateAfter: TimeInterval {
        let days = Self.weekdays(of: cron).sorted()
        guard let first = days.first else { return 26 * 3600 }
        var gap = first + 7 - days[days.count - 1]
        for (day, next) in zip(days, days.dropFirst()) { gap = max(gap, next - day) }
        return TimeInterval(gap * 24 + (gap >= 7 ? 6 : 2)) * 3600
    }

    /// The days of the week a cron expression runs on, 0 for Sunday: every day when the field
    /// is `*` or can't be read.
    static func weekdays(of cron: String) -> Set<Int> {
        let fields = cron.split(separator: " ")
        guard fields.count == 5 else { return Set(0...6) }
        var days = Set<Int>()
        for part in fields[4].split(separator: ",") {
            let pieces = part.split(separator: "/", maxSplits: 1)
            let step = pieces.count == 2 ? Int(pieces[1]) : 1
            guard let step, step > 0, let span = pieces.first else { return Set(0...6) }
            let ends = span.split(separator: "-", maxSplits: 1).map { Int($0) }
            let range: ClosedRange<Int>
            if span == "*" {
                range = 0...6
            } else if ends.count == 2, let from = ends[0], let to = ends[1], from <= to, to <= 7 {
                range = from...to
            } else if ends.count == 1, let day = ends[0], (0...7).contains(day) {
                range = day...(pieces.count == 2 ? max(6, day) : day)
            } else {
                return Set(0...6)
            }
            for day in stride(from: range.lowerBound, through: range.upperBound, by: step) { days.insert(day % 7) }
        }
        return days.isEmpty ? Set(0...6) : days
    }

    /// With no run in the ledger: whether the task is old enough for that to mean something.
    func shouldHaveRun(by now: Date, within window: TimeInterval) -> Bool {
        guard let created else { return true }
        return now.timeIntervalSince(created) > window
    }
}

/// How a scheduled task's latest run came out, read from the run and from what it left rather
/// than from its having started: a run that stopped on a question, said 没收尾, or wrote
/// nothing to its shelf used to read 办结 all the same.
enum RoutineOutcome: Equatable {
    case underway
    /// Stopped on a question or a permission.
    case waiting
    /// Its last reply ends on 没收尾: the line.
    case unfinished(String)
    /// It has a shelf (`ReadingShelf`) and left nothing there.
    case nothingWritten
    case done

    /// Where the run's start isn't known: a run seldom lasts three hours, so an issue written
    /// that long before its last word is taken as the run's.
    static let writingWindow: TimeInterval = 3 * 3600

    /// An issue written since the run started is the run's. Its last word is no measure: a
    /// reply to it days later moves that (the weekly GitHub report read 没见产出 for a run
    /// answered the next morning, 2026-12-13).
    /// `shelfWritten`: nil for a task with no shelf, `.some(nil)` for a shelf with no issue yet.
    static func judge(working: Bool, waiting: Bool, leftOpen: String?, startedAt: Date?, endedAt: Date,
                      shelfWritten: Date??) -> RoutineOutcome {
        if working { return .underway }
        if waiting { return .waiting }
        if let leftOpen { return .unfinished(leftOpen) }
        let since = startedAt ?? endedAt.addingTimeInterval(-writingWindow)
        if let shelfWritten, (shelfWritten ?? .distantPast) < since { return .nothingWritten }
        return .done
    }

    var delivered: Bool { self == .done || self == .underway }
}
