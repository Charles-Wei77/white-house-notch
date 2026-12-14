import Foundation

/// 以后都这样 has to end up where the tasks read it, once, under the right task, and a card has
/// to find the decision that bears on it.
@main
struct DecisionRecordChecks {
    static func main() throws {
        precondition(DecisionRecord.parse("- 2026-12-13 → 保留") == nil)
        typealias Entry = DecisionRecord.Entry
        let first = Entry(date: "2026-11-30", question: "这次的结论要不要写进发布说明？", choice: "写进说明", card: 26)

        // A line and back.
        precondition(DecisionRecord.line(first) == "- 2026-11-30 这次的结论要不要写进发布说明？ → 写进说明（卡片 #26）")
        precondition(DecisionRecord.parse(DecisionRecord.line(first)) == first, "A line reads back as the decision it was")
        let byHand = DecisionRecord.parse("- 2026-12-01 次版本的发布说明也自动生成吗？ → 照样生成")
        precondition(byHand == Entry(date: "2026-12-01", question: "次版本的发布说明也自动生成吗？", choice: "照样生成", card: nil),
                     "A line the user wrote, without a card, counts")
        precondition(DecisionRecord.parse("- 用 A → B 的写法吗？ → 用") == nil && DecisionRecord.parse("随手写的一行") == nil
                     && DecisionRecord.parse("- 2026-11-30 只有问题") == nil, "Anything else in the file is left alone, not read as a decision")
        let arrows = Entry(date: "2026-11-30", question: "A → B 这样写吗？", choice: "这样写", card: nil)
        precondition(DecisionRecord.parse(DecisionRecord.line(arrows)) == arrows, "An arrow in the question doesn't cut it short")
        let twoLines = Entry(date: "2026-11-30", question: "第一行\n第二行", choice: "选\n这个", card: 3)
        precondition(!DecisionRecord.line(twoLines).contains("\n") && DecisionRecord.parse(DecisionRecord.line(twoLines))?.question == "第一行 第二行",
                     "A decision is one line, whatever the card's text had in it")

        // The file.
        let empty = DecisionRecord.adding(first, under: "orbit-api · 发布检查", to: "")
        precondition(empty.hasPrefix(DecisionRecord.heading + "\n\n" + DecisionRecord.preface + "\n\n## orbit-api · 发布检查\n\n- 2026-11-30"),
                     "The first decision brings the heading, what the file is for, and its task's section")
        precondition(DecisionRecord.entries(under: "orbit-api · 发布检查", in: empty) == [first])

        let second = Entry(date: "2026-12-01", question: "废弃的接口还留在文档里吗？", choice: "留着", card: 31)
        let two = DecisionRecord.adding(second, under: "orbit-api · 发布检查", to: empty)
        precondition(DecisionRecord.entries(under: "orbit-api · 发布检查", in: two) == [second, first], "The newest decision goes first")

        let other = Entry(date: "2026-12-02", question: "次版本的发布说明也自动生成吗？", choice: "照样生成", card: 40)
        let three = DecisionRecord.adding(other, under: "quill-docs · 发布说明", to: two)
        precondition(DecisionRecord.entries(under: "quill-docs · 发布说明", in: three) == [other]
                     && DecisionRecord.entries(under: "orbit-api · 发布检查", in: three) == [second, first],
                     "Each task has its own section, and another task's decisions aren't its")
        precondition(DecisionRecord.entries(under: "orbit-api", in: three).isEmpty, "A task is matched by its whole name")

        let changed = Entry(date: "2026-12-05", question: first.question, choice: "只记在检查里", card: 52)
        let four = DecisionRecord.adding(changed, under: "orbit-api · 发布检查", to: three)
        precondition(DecisionRecord.entries(under: "orbit-api · 发布检查", in: four) == [changed, second],
                     "A changed mind replaces the earlier line instead of leaving two answers")
        precondition(DecisionRecord.entries(under: "quill-docs · 发布说明", in: four) == [other], "...and leaves the other sections as they were")
        precondition(four.components(separatedBy: DecisionRecord.heading).count == 2 && !four.contains("\n\n\n"),
                     "One heading, no piling blank lines")

        let noted = four.replacingOccurrences(of: "- 2026-12-01 废弃", with: "这一条是我手写的备注。\n- 2026-12-01 废弃")
        let kept = DecisionRecord.adding(Entry(date: "2026-12-06", question: "新问题？", choice: "好", card: nil), under: "orbit-api · 发布检查", to: noted)
        precondition(kept.contains("这一条是我手写的备注。"), "What the user wrote in the file by hand stays")

        // What a card shows.
        let rule = "quill-docs · 发布说明"
        precondition(DecisionRecord.precedent(title: other.question, about: nil, rule: rule, in: four)
                     == DecisionRecord.Precedent(text: "照样生成", date: "12-02"), "The same question asked again shows what was decided")
        precondition(DecisionRecord.precedent(title: "下一版要不要自动生成？", about: "背景……\n\(DecisionRecord.marker)照样生成\n其余", rule: rule, in: four)
                     == DecisionRecord.Precedent(text: "照样生成", date: "12-02"), "A decision the sender names is shown with its date")
        precondition(DecisionRecord.precedent(title: "下一版？", about: "\(DecisionRecord.marker)记录里已经删掉的一条", rule: rule, in: four)
                     == DecisionRecord.Precedent(text: "记录里已经删掉的一条", date: nil), "One the file no longer has is shown without a date")
        precondition(DecisionRecord.precedent(title: other.question, about: nil, rule: "orbit-api · 发布检查", in: four) == nil
                     && DecisionRecord.precedent(title: "没定过的事", about: "没有那一行", rule: rule, in: four) == nil
                     && DecisionRecord.precedent(title: other.question, about: nil, rule: nil, in: four) == nil,
                     "Another task's decision, or none at all, shows nothing")

        // Writing it.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("decisions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("nested/决定记录.md")
        precondition(DecisionRecord.record(first, under: "orbit-api · 发布检查", in: file) && DecisionRecord.record(other, under: rule, in: file))
        let written = try String(contentsOf: file, encoding: .utf8)
        precondition(DecisionRecord.entries(under: rule, in: written) == [other]
                     && DecisionRecord.entries(under: "orbit-api · 发布检查", in: written) == [first], "Both are in the file, each under its task")
        precondition(DecisionRecord.today(Date(timeIntervalSince1970: 1_796_000_000)).count == 10)

        DispatchQueue.concurrentPerform(iterations: 12) { i in
            let answer = Entry(date: first.date, question: "问题 \(i)", choice: "好", card: i)
            precondition(DecisionRecord.record(answer, under: "并发", in: file))
        }
        let merged = try String(contentsOf: file, encoding: .utf8)
        precondition(DecisionRecord.entries(under: "并发", in: merged).count == 12)

        let bad = Data([0xe4, 0xb8])
        try bad.write(to: file)
        precondition(!DecisionRecord.record(first, under: rule, in: file), "Never overwrite unreadable decisions")
        let unchanged = try Data(contentsOf: file)
        precondition(unchanged == bad)

        print("DecisionRecordChecks: all passed")
    }
}
