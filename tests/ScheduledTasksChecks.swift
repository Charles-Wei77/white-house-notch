import Foundation

@main
struct ScheduledTasksChecks {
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
            ScheduledTask(id: "t", name: nil, description: "交易日 09:25", cron: cron, created: nil).lateAfter / 3600
        }
        precondition(hours("45 19 * * *") == 26)
        precondition(hours("19 20,21 * * 0-4") == 74,
                     "A task that runs Sunday to Thursday is not late over the weekend it skips. Got \(hours("19 20,21 * * 0-4"))")
        precondition(hours("17 3,4 * * 1-5") == 74)
        precondition(hours("0 20 * * 0") == 174)
        precondition(hours("0 9 * * 7") == 174, "7 is Sunday too")
        precondition(hours("0 9 * * 7/1") == 174, "A step starting at Sunday 7 stays within the week")
        precondition(hours("0 9 * * 1,3,5") == 74)
        precondition(hours("0 9 * * */2") == 50)
        precondition(hours("0 9 * * 6,0") == 146)
        precondition(hours("0 9 * * MON-FRI") == 26, "A field it can't read counts as every day")
        precondition(hours("not a cron") == 26)
        // 办结 is read from the run, not from its having started.
        let end = Date(timeIntervalSince1970: 1_800_000_000)
        func judge(working: Bool = false, waiting: Bool = false, open: String? = nil, shelf: Date?? = nil) -> RoutineOutcome {
            RoutineOutcome.judge(working: working, waiting: waiting, leftOpen: open, startedAt: nil, endedAt: end, shelfWritten: shelf)
        }
        let start = end.addingTimeInterval(-2 * 86400)
        precondition(RoutineOutcome.judge(working: false, waiting: false, leftOpen: nil, startedAt: start, endedAt: end,
                                          shelfWritten: .some(start.addingTimeInterval(840))) == .done,
                     "A run answered two days later still wrote its issue: counted from its start, not its last word")
        precondition(RoutineOutcome.judge(working: false, waiting: false, leftOpen: nil, startedAt: start, endedAt: end,
                                          shelfWritten: .some(start.addingTimeInterval(-86400))) == .nothingWritten)
        precondition(judge() == .done, "No shelf, nothing left open: done")
        precondition(judge(working: true, open: "没收尾：x") == .underway)
        precondition(judge(waiting: true) == .waiting && !judge(waiting: true).delivered, "A run stopped on a question is not done")
        precondition(judge(open: "没收尾：等你登录") == .unfinished("没收尾：等你登录"))
        precondition(judge(shelf: .some(end.addingTimeInterval(-600))) == .done, "An issue written during the run")
        precondition(judge(shelf: .some(end.addingTimeInterval(900))) == .done, "Or just after its last word")
        precondition(judge(shelf: .some(end.addingTimeInterval(-26 * 3600))) == .nothingWritten, "Yesterday's issue is not today's run's")
        precondition(judge(shelf: .some(nil)) == .nothingWritten, "A shelf with nothing on it")
        precondition(judge(open: "没收尾：x", shelf: .some(end)) == .unfinished("没收尾：x"), "What it says itself comes first")
        print("PASS: standing orders from the scheduler's registry")
    }
}
