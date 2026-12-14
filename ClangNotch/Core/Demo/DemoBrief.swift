import Foundation

/// The President's Daily Brief of a made-up studio, for `--demo --demo-scene brief`: cards on
/// the desk, a night's work, a few days of quiet sessions and four standing orders. Like the
/// notch's scenes, nothing of it is read from this Mac or sent anywhere, so a recording shows
/// no real project, title or path. Add `--white-house` to open the window on it at launch.
///
/// The titles carry the words the departments file by when `brief.json` names none
/// (`BriefDepartment.defaults`), so the cabinet here is the one a new user's sessions land in.
enum DemoBrief {
    /// Every time below counts back from the launch, so a recording's 已候 and N 小时前 hold.
    static let began = Date()

    /// The night the brief reports on: nine hours away, back 25 minutes before the launch.
    static let night = AwaySpan(start: began.addingTimeInterval(-9 * 3600), end: began.addingTimeInterval(-25 * 60))

    private static func ago(_ hours: Double) -> Date { began.addingTimeInterval(-hours * 3600) }

    private static func stamp(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }

    private static func card(_ json: [String: Any]) -> AutoloopCard? {
        (try? JSONSerialization.data(withJSONObject: json)).flatMap { try? JSONDecoder().decode(AutoloopCard.self, from: $0) }
    }

    // MARK: The desk

    /// A plan to approve, from the night. Set aside (暂缓), so it waits in the brief without
    /// holding the notch's dropdown down from the first second.
    static let plan = card([
        "id": 40, "kind": "ask", "title": "把退款数据接进财务周报",
        "text": "计划\n1. 给报表加「退款」一列 | reports/refunds.py\n2. 周报模板多一行退款 | report/weekly.md.j2\n"
            + "3. 拿上周的数据重出一遍周报核对 | 只读，不发布\n不动：历史数据、已发布的周报\n概括：改 2 个文件，重出一遍上周周报核对",
        "options": ["批准", "驳回"], "recommend": 0, "rule": "ledger-reports · 财务周报", "about": "财务周报",
        "createdAt": stamp(ago(5.2)),
    ])

    static let notice = card([
        "id": 41, "kind": "notice", "title": "笔记整理：本周周记已归档",
        "text": "周记写入 2026 年的文件夹，索引已更新，6 条重复的笔记合并成了 2 条。",
        "rule": "field-notes · 每晚整理", "about": "笔记", "createdAt": stamp(ago(0.3)),
    ])

    /// Arrives ten seconds into the scene: the notch's 待签法案 comes down for it.
    static let ask = card([
        "id": 42, "kind": "ask", "title": "发布说明：次版本也自动生成吗？",
        "text": "这次发的是 2.4.0，一个次版本。之前定的那条只说了补丁版本的发布说明自动生成。",
        "options": ["照样生成", "这次先手写"], "recommend": 0, "rule": "quill-docs · 发布说明", "about": "发布说明",
        "createdAt": stamp(began.addingTimeInterval(DemoMode.startDelay + 10)),
    ])
    static let askArrives: TimeInterval = 10

    static let summary = AutoloopSummary(rounds: 14, tokens: 386_000, running: 1, queued: 0, attention: 1)

    static let lines = [
        AutoloopLine(id: "release-check", name: "orbit-api · 发布前检查", next: began.addingTimeInterval(21 * 3600), paused: false),
        AutoloopLine(id: "reconcile", name: "ledger-reports · 每日对账", next: began.addingTimeInterval(0.4 * 3600), paused: false),
        AutoloopLine(id: "tidy-notes", name: "field-notes · 每晚整理", next: began.addingTimeInterval(14 * 3600), paused: false),
    ]

    static let pastRuns = [
        AutoloopRun(id: 311, rule: "orbit-api · 发布前检查", state: "done", finishedAt: ago(2.1),
                    summary: "2.4.0 的候选版本通过了全部 212 项检查，冷启动比上一版快 8%。", error: "", link: nil),
        AutoloopRun(id: 308, rule: "ledger-reports · 每日对账", state: "failed", finishedAt: ago(3.6), summary: "",
                    error: "账单接口连着三次超时，对账没出；30 分钟后会再试一次。", link: nil),
    ]

    static let pastCards = [
        AutoloopPastCard(id: 38, kind: "fyi", title: "依赖升级：3 个补丁版本已合并", text: "都只动了锁文件，测试全过。",
                         choice: nil, answer: nil, by: nil, result: "", rule: "atlas-cli · 依赖升级",
                         createdAt: ago(6.4), decidedAt: nil, closedAt: ago(6.3)),
    ]

    // MARK: The standing orders

    static let tasks = [
        ScheduledTask(id: "release-digest", name: "每日发布检查", description: "每天 7:30 看一遍各仓库的发布状态，写一份摘要",
                      cron: "30 7 * * *", created: ago(40 * 24)),
        ScheduledTask(id: "industry-news", name: "每日行业资讯", description: "工作日 8:00 汇总开源模型和工具的新动态",
                      cron: "0 8 * * 1-5", created: ago(40 * 24)),
        ScheduledTask(id: "nightly-notes", name: "每晚笔记整理", description: "每天 23:00 把当天的笔记归档，合并重复的",
                      cron: "0 23 * * *", created: ago(40 * 24)),
        ScheduledTask(id: "weekly-finance", name: "每周财务周报", description: "每周一 9:00 出上周的收支和退款周报",
                      cron: "0 9 * * 1", created: ago(40 * 24)),
    ]

    // MARK: The ledger

    /// The sessions of the last days that have gone quiet: the standing orders' last runs, one
    /// that stopped on a question, and the rest of the cabinet.
    static let ledger: [LedgerEntry] = {
        func entry(_ agent: AgentKind, _ project: String, _ title: String, _ said: String, _ hours: Double) -> LedgerEntry {
            let when = ago(hours)
            return LedgerEntry(source: agent, id: "demo-\(title)", cwd: "/Users/demo/Projects/\(project)", originator: nil,
                               title: title, firstPrompt: title, lastText: said, lastRole: "assistant", lastStop: "end_turn",
                               codexState: nil, lastTimestamp: when, modified: when, started: when.addingTimeInterval(-9 * 60))
        }
        return [
            // The standing orders' last runs, titled as their tasks are.
            entry(.claude, "orbit-api", "每日发布检查", "三个仓库都在发布分支上，orbit-api 的 2.4.0 只差发布说明。", 1.4),
            entry(.claude, "field-notes", "每日行业资讯", "今天 5 条：两个开源模型更新，三个工具发了新版，都记进了资讯笔记。", 0.7),
            entry(.claude, "field-notes", "每晚笔记整理", "归档 11 条笔记，合并了 2 组重复的，索引已更新。", 8.2),
            entry(.claude, "ledger-reports", "每周财务周报", "上周收入环比多 6%，退款率 1.8%，周报已写好。", 51),
            // Stopped on a question: a bill.
            entry(.claude, "ledger-reports", "报销单据自动归类",
                  "规则写好了，上个月的 86 张单据里有 80 张能自动归类。\n\n要不要把 500 元以下的报销直接归进「日常」？", 0.9),
            // The rest of the cabinet.
            entry(.claude, "ledger-reports", "十一月财务报表：退款口径核对",
                  "三种取整办法对过了，差额全在跨月退款里，口径改成按退款日记账。", 4.5),
            entry(.gemini, "ledger-reports", "季度预算拆到各项目", "预算按人力、云资源、外包三项拆好了，各项目一页。", 27),
            entry(.claude, "field-notes", "后端工程师招聘：面试题补齐", "三道面试题按难度排好了，又补了一道线上故障排查的题。", 6.8),
            entry(.gemini, "field-notes", "简历初筛：本周 12 份", "12 份简历里 4 份进了下一轮，理由都写在各自的备注里。", 30),
            entry(.claude, "field-notes", "分布式系统课程：第 6 讲讲义", "第 6 讲的讲义整理完了，一致性那一节补了两张图。", 22),
            entry(.claude, "orbit-api", "客户反馈周汇总", "本周 31 条反馈，一半在问导出太慢，已按主题分好。", 19),
            entry(.gemini, "prism-web", "店铺首页改版方案", "出了两版首屏，第二版把搜索框放到了最上面。", 46),
            entry(.gemini, "field-notes", "竞品调研：三家同类产品的定价", "三家都改成了按用量计费，起步价在每月 20 到 30 美元之间。", 3.2),
            entry(.claude, "atlas-cli", "给编辑器写一个格式化插件", "插件能在保存时格式化了，配置项只留了缩进和行宽两个。", 25),
            entry(.claude, "prism-web", "官网主页改版：首屏文案", "首屏文案定成一句话加一个按钮，另两版放在备选里。", 7.5),
            entry(.gemini, "quill-docs", "博客：这一年我们删掉了多少代码", "初稿 1400 字，数字都对过提交记录。", 49),
            entry(.claude, "field-notes", "知识库整理：合并重复的笔记", "合并了 9 组重复的笔记，孤立的 14 条挂回了各自的主题下。", 28),
        ]
    }()

    // MARK: Setting it up

    /// The desk and the night as the scene opens.
    @MainActor
    static func open() {
        Overnight.shared.demoApply(night: night)
        AutoloopManager.shared.demoApply(cards: [plan, notice].compactMap { $0 }, setAside: [40], summary: summary,
                                         lines: lines, pastRuns: pastRuns, pastCards: pastCards)
    }

    /// The question arrives.
    @MainActor
    static func deliverAsk() {
        guard let ask else { return }
        AutoloopManager.shared.demoDeliver(ask)
    }
}
