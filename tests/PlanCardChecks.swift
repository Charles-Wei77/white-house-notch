import Foundation

/// A plan reads as steps, places and what stays; anything else is an ordinary card.
@main
struct PlanCardChecks {
    static func main() {
        let plan = PlanCard.parse("""
            计划
            1. 给报表加「退款」一列 | reports/refunds.py
            2、周报模板多一行退款｜report/weekly.md.j2

            3) 拿上周的数据重出一遍周报核对
            不动：历史数据、已发布的周报，线上的看板
            概括：改 2 个文件，重出一遍上周周报核对
            """)
        precondition(plan?.steps == [.init(what: "给报表加「退款」一列", place: "reports/refunds.py"),
                                     .init(what: "周报模板多一行退款", place: "report/weekly.md.j2"),
                                     .init(what: "拿上周的数据重出一遍周报核对", place: nil)],
                     "Steps keep their order; the place after the bar is optional")
        precondition(plan?.untouched == ["历史数据", "已发布的周报", "线上的看板"], "What stays is a list")
        precondition(plan?.summary == "改 2 个文件，重出一遍上周周报核对", "The sender's own summary is used")

        let bare = PlanCard.parse("计划：\n1. 只改一处")
        precondition(bare?.summary == "只改一处" && bare?.untouched == [], "One step is its own summary")
        precondition(PlanCard.parse("计划\n1. 第一步\n2. 第二步\n3. 第三步")?.summary == "第一步 等 3 步", "Without one, the summary is made of the steps")
        precondition(PlanCard.parse("计划\n1. 用 a|b 这种写法 | parser.swift")?.steps.first == .init(what: "用 a|b 这种写法", place: "parser.swift"),
                     "The spaced bar is the one that divides a step from its place")

        precondition(PlanCard.parse("发布检查发现冷启动连续三个版本变快。\n1. 写进说明\n2. 不写") == nil,
                     "A card that merely has numbered lines is not a plan")
        precondition(PlanCard.parse("计划\n还没想好步骤") == nil, "A plan without steps shows as text")
        precondition(PlanCard.parse("计划书已经写好，要不要发？") == nil && PlanCard.parse(nil) == nil && PlanCard.parse("") == nil,
                     "The word alone on the first line is what marks a plan")
        print("PlanCardChecks: all passed")
    }
}
