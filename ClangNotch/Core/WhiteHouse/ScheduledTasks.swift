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

    /// Whether it missed its time, going by its latest run. One with dates of its own (`10:00 on
    /// 27-31 May`) goes by the last of them, two hours after it: by the gap between runs it
    /// read as late from the day after its last date, for good.
    func isLate(lastRun run: Date?, by now: Date, within window: TimeInterval) -> Bool {
        guard hasDates else {
            return run.map { now.timeIntervalSince($0) > lateAfter } ?? shouldHaveRun(by: now, within: window)
        }
        // A time the ledger no longer reaches back to says nothing: its run would not be there either.
        guard let due = lastTime(before: now.addingTimeInterval(-2 * 3600), within: window),
              due > max(created ?? .distantPast, now.addingTimeInterval(-window)) else { return false }
        return run.map { $0 < due } ?? true
    }

    /// It runs on days of the month or in months of its own, not every week.
    var hasDates: Bool {
        let fields = cron.split(separator: " ")
        return fields.count == 5 && (fields[2] != "*" || fields[3] != "*")
    }

    /// The last time its schedule names before `now`; nil when none is within `window`, or a field
    /// can't be read. Days of the month and of the week given both: either will do, as cron has it.
    private func lastTime(before now: Date, within window: TimeInterval) -> Date? {
        let fields = cron.split(separator: " "), calendar = Calendar.current
        guard fields.count == 5, let minutes = Self.values(of: fields[0], in: 0...59), let hours = Self.values(of: fields[1], in: 0...23),
              let dates = Self.values(of: fields[2], in: 1...31), let months = Self.values(of: fields[3], in: 1...12) else { return nil }
        let weekdays = Self.weekdays(of: cron)
        let times = hours.sorted(by: >).flatMap { hour in minutes.sorted(by: >).map { (hour, $0) } }
        for back in 0...Int(window / 86_400) {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
            let parts = calendar.dateComponents([.month, .day, .weekday], from: day)
            guard let month = parts.month, let date = parts.day, let weekday = parts.weekday, months.contains(month) else { continue }
            let onDate = dates.contains(date), onWeekday = weekdays.contains(weekday - 1)
            guard fields[2] != "*" && fields[4] != "*" ? onDate || onWeekday : onDate && onWeekday else { continue }
            for (hour, minute) in times {
                if let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day), time <= now { return time }
            }
        }
        return nil
    }

    /// The numbers a field names, `limit` the largest it may name; nil when it can't be read.
    private static func values(of field: Substring, in all: ClosedRange<Int>, limit: Int? = nil) -> Set<Int>? {
        var found = Set<Int>()
        let allowed = all.lowerBound...(limit ?? all.upperBound)
        for part in field.split(separator: ",") {
            let pieces = part.split(separator: "/", maxSplits: 1)
            guard let step = pieces.count == 2 ? Int(pieces[1]) : 1, step > 0, let span = pieces.first else { return nil }
            let ends = span.split(separator: "-", maxSplits: 1).map { Int($0) }
            let range: ClosedRange<Int>
            if span == "*" {
                range = all
            } else if ends.count == 2, let from = ends[0], let to = ends[1], from <= to, allowed.contains(from), allowed.contains(to) {
                range = from...to
            } else if ends.count == 1, let one = ends[0], allowed.contains(one) {
                range = one...(pieces.count == 2 ? max(all.upperBound, one) : one)
            } else {
                return nil
            }
            found.formUnion(stride(from: range.lowerBound, through: range.upperBound, by: step))
        }
        return found.isEmpty ? nil : found
    }

    /// "每天 19:45" from "每天 19:45 整理一页…": the description up to its time, and to the end of the
    /// bracket that stands in. nil when it names none.
    var timeSaid: String? {
        guard let said = description.prefixMatch(of: #/[^，,。]*?\d{1,2}:\d{2}(?:\s*/\s*[^\d]*\d{1,2}:\d{2})?\)?/#) else { return nil }
        var end = said.range.upperBound
        if let open = description[..<end].lastIndex(where: "（(".contains), !description[open..<end].contains(where: "）)".contains) {
            end = description[end...].firstIndex(where: "）)".contains).map(description.index(after:)) ?? open
        }
        return description[..<end].trimmingCharacters(in: .whitespaces)
    }

    /// The days of the week a cron expression runs on, 0 for Sunday: every day when the field
    /// is `*` or can't be read.
    static func weekdays(of cron: String) -> Set<Int> {
        let fields = cron.split(separator: " ")
        guard fields.count == 5 else { return Set(0...6) }
        return Set((values(of: fields[4], in: 0...6, limit: 7) ?? Set(0...6)).map { $0 % 7 })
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
    /// Its last reply ends on 没收尾 and needs the user: the line. Or it stopped short of an end: how.
    case unfinished(String)
    /// 没收尾, with the rest the agent's own.
    case goesOn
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
    static func judge(working: Bool, waiting: Bool, ending: SessionStanding.Ending, ended: TurnEnd?, startedAt: Date?,
                      lastAt: Date, shelfWritten: Date??) -> RoutineOutcome {
        if working { return .underway }
        // Its own word for what is missing says more than that it waits.
        if case .open(let line) = ending, line.hasPrefix("没收尾") { return .unfinished(line) }
        if waiting { return .waiting }
        if let ended, ended.stoppedShort { return .unfinished(ended.failed ? "出错停下了" : "半路中断了，没有跑完") }
        if case .goesOn = ending { return .goesOn }
        let since = startedAt ?? lastAt.addingTimeInterval(-writingWindow)
        if let shelfWritten, (shelfWritten ?? .distantPast) < since { return .nothingWritten }
        return .done
    }

    var delivered: Bool { self == .done || self == .underway || self == .goesOn }
}
