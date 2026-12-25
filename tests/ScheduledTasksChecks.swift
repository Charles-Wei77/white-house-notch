import Foundation

@main
struct ScheduledTasksChecks {
    static func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clangnotch-scheduled-tasks-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }

        // Every task has its SKILL.md folder, as the scheduler leaves it, the deleted one too.
        func skill(_ id: String) throws -> String {
            let dir = root.appendingPathComponent("skills/\(id)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent("SKILL.md")
            try Data("---\nname: \(id)\ndescription: 每天 19:45 \(id)\n---\n".utf8).write(to: file)
            return file.path
        }
        _ = try skill("deleted")
        let now = Date()
        let day: TimeInterval = 86_400
        func millis(_ daysAgo: Double) -> Int { Int((now.timeIntervalSince1970 - daysAgo * day) * 1000) }

        let store = root.appendingPathComponent("store")
        func registry(_ workspace: String, _ records: [[String: Any]]) throws {
            let dir = store.appendingPathComponent(workspace)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["scheduledTasks": records])
                .write(to: dir.appendingPathComponent("scheduled-tasks.json"))
        }
        try registry("account/one", [
            ["id": "daily", "displayName": "每日任务", "cronExpression": "45 19 * * *", "enabled": true,
             "filePath": try skill("daily"), "createdAt": millis(30)],
            ["id": "paused", "cronExpression": "0 9 * * *", "enabled": false, "filePath": try skill("paused")],
            ["id": "once", "fireAt": "2026-12-01T10:00:00-05:00", "enabled": true, "filePath": try skill("once")],
        ])
        try registry("account/two", [
            ["id": "new", "cronExpression": "0 10 * * *", "enabled": true,
             "filePath": try skill("new"), "createdAt": millis(1)],
        ])
        try registry("other/empty", [])

        let tasks = ScheduledTask.standing(in: store)
        precondition(tasks.map(\.id) == ["daily", "new"],
                     "Standing orders come from the scheduler's registry: only enabled tasks with a cron, never a leftover SKILL.md folder. Got \(tasks.map(\.id))")
        precondition(tasks[0].name == "每日任务")
        precondition(tasks[0].description == "每天 19:45 daily")
        precondition(tasks[1].name == nil)

        precondition(tasks[0].shouldHaveRun(by: now, within: 8 * day))
        precondition(!tasks[1].shouldHaveRun(by: now, within: 8 * day),
                     "A task made less than the ledger's window ago has no missing runs to report")
        precondition(ScheduledTask.standing(in: root.appendingPathComponent("missing")).isEmpty)
        precondition(tasks[0].cron == "45 19 * * *")

        // Late after the longest stretch of days the schedule skips, whatever the description says.
        func hours(_ cron: String) -> Double {
            ScheduledTask(id: "t", name: nil, description: "交易日 10:10", cron: cron, created: nil).lateAfter / 3600
        }
        precondition(hours("45 19 * * *") == 26)
        precondition(hours("5 14,15 * * 0-4") == 74,
                     "A task that runs Sunday to Thursday is not late over the weekend it skips. Got \(hours("5 14,15 * * 0-4"))")
        precondition(hours("10 9,10 * * 1-5") == 74)
        precondition(hours("0 8 * * 0") == 174)
        precondition(hours("0 9 * * 7") == 174, "7 is Sunday too")
        precondition(hours("0 9 * * 7/1") == 174, "A step starting at Sunday 7 stays within the week")
        precondition(hours("0 9 * * 1,3,5") == 74)
        precondition(hours("0 9 * * */2") == 50)
        precondition(hours("0 9 * * 6,0") == 146)
        precondition(hours("0 9 * * MON-FRI") == 26, "A field it can't read counts as every day")
        precondition(hours("not a cron") == 26)
        // With dates of its own: by the last of them, not by the days since.
        func late(_ cron: String, run: Date?, _ now: Date, created: Date = at(2026, 5, 23, 11)) -> Bool {
            ScheduledTask(id: "t", name: nil, description: "", cron: cron, created: created).isLate(lastRun: run, by: now, within: 8 * day)
        }
        let monthEnd = "0 10 27-31 5 *"
        precondition(!late(monthEnd, run: nil, at(2026, 5, 26, 5)) && !late(monthEnd, run: nil, at(2026, 5, 27, 11)), "Its first date is not over yet")
        precondition(late(monthEnd, run: nil, at(2026, 5, 27, 13)) && late(monthEnd, run: at(2026, 5, 27, 10, 1), at(2026, 5, 28, 13)))
        for now in [at(2026, 6, 1, 13), at(2026, 6, 5, 5), at(2026, 6, 9, 5)] {
            precondition(!late(monthEnd, run: at(2026, 5, 31, 10, 1), now), "Its dates are over and it ran on the last one")
        }
        for now in [at(2026, 6, 8, 10, 1), at(2026, 6, 8, 14), at(2026, 7, 1, 5)] {
            precondition(!late(monthEnd, run: nil, now), "Out of the ledger's reach nothing can be said")
        }
        precondition(late(monthEnd, run: nil, at(2026, 6, 8, 9)))
        precondition(late("0 9 1 * *", run: nil, at(2026, 12, 2, 9), created: at(2026, 10, 1, 9)) && !late("0 9 1 * *", run: nil, at(2026, 12, 20, 9), created: at(2026, 10, 1, 9)))
        precondition(!late(monthEnd.replacingOccurrences(of: "27-31", with: "L"), run: nil, at(2026, 5, 31, 16)), "One it can't read is not late")
        precondition(late("45 19 * * *", run: at(2026, 12, 20, 19, 45), at(2026, 12, 21, 22)) && !late("45 19 * * *", run: at(2026, 12, 20, 19, 45), at(2026, 12, 21, 21)))
        // The time a description names, with the whole of the bracket it stands in.
        func said(_ description: String) -> String? { ScheduledTask(id: "t", name: nil, description: description, cron: "", created: nil).timeSaid }
        precondition(said("每天 19:45 整理一页笔记") == "每天 19:45")
        precondition(said("图书馆开馆日午间（12:10–13:20）列清单") == "图书馆开馆日午间（12:10–13:20）")
        precondition(said("每天伦敦清晨（冬令时约 6:20、夏令时约 5:20）查天气") == "每天伦敦清晨（冬令时约 6:20、夏令时约 5:20）")
        precondition(said("柏林工作日 15:10 备份照片（东京 22:10 / 23:10）") == "柏林工作日 15:10" && said("每天午间（12:10 开始") == "每天午间")
        precondition(said("早上 9 点多，查天气 10:00") == nil)
        // 办结 is read from the run, not from its having started.
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        func judge(working: Bool = false, waiting: Bool = false, open: String? = nil, ended: TurnEnd? = nil,
                   shelf: Date?? = nil) -> RoutineOutcome {
            RoutineOutcome.judge(working: working, waiting: waiting, ending: SessionStanding.ending(of: open), ended: ended,
                                 startedAt: nil, lastAt: end, shelfWritten: shelf)
        }
        let start = end.addingTimeInterval(-2 * 86400)
        precondition(RoutineOutcome.judge(working: false, waiting: false, ending: .plain, ended: nil, startedAt: start, lastAt: end,
                                          shelfWritten: .some(start.addingTimeInterval(840))) == .done,
                     "A run answered two days later still wrote its issue: counted from its start, not its last word")
        precondition(RoutineOutcome.judge(working: false, waiting: false, ending: .plain, ended: nil, startedAt: start, lastAt: end,
                                          shelfWritten: .some(start.addingTimeInterval(-86400))) == .nothingWritten)
        precondition(judge() == .done, "No shelf, nothing left open: done")
        precondition(judge(working: true, open: "没收尾：x") == .underway)
        precondition(judge(waiting: true) == .waiting && !judge(waiting: true).delivered, "A run stopped on a question is not done")
        precondition(judge(open: "没收尾：等你登录") == .unfinished("没收尾：等你登录")
                     && judge(waiting: true, open: "没收尾：等你登录") == .unfinished("没收尾：等你登录"), "On the desk (待签) as well, it says what is missing")
        precondition(judge(open: "没收尾：第二批还在跑，跑完我接着写。", shelf: .some(nil)) == .goesOn
                     && judge(open: "没收尾：第二批还在跑，跑完我接着写。").delivered, "One that goes on by itself is not late with anything yet")
        precondition(judge(shelf: .some(end.addingTimeInterval(-600))) == .done, "An issue written during the run")
        precondition(judge(shelf: .some(end.addingTimeInterval(900))) == .done, "Or just after its last word")
        precondition(judge(shelf: .some(end.addingTimeInterval(-26 * 3600))) == .nothingWritten, "Yesterday's issue is not today's run's")
        precondition(judge(shelf: .some(nil)) == .nothingWritten, "A shelf with nothing on it")
        precondition(judge(open: "没收尾：x", shelf: .some(end)) == .unfinished("没收尾：x"), "What it says itself comes first")
        // Cut or failed, a run read 办结 for having no question in it (until 2026-12-24).
        let failed = judge(ended: TurnEnd(at: end, failed: true)), cut = judge(ended: .brokenOff(at: end))
        precondition(failed == .unfinished("出错停下了") && cut == .unfinished("半路中断了，没有跑完") && !failed.delivered && !cut.delivered)
        precondition(judge(working: true, ended: .brokenOff(at: end)) == .underway && judge(ended: TurnEnd(at: end)) == .done)
        print("PASS: standing orders from the scheduler's registry")
    }
}
