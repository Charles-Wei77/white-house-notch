import Foundation

/// agent-autoloop counts `recommend` from 0 and `answer` from 1. The notch once counted both
/// from 1: a card recommending its second option starred the first.
extension ISO8601DateFormatter {
    static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}

@main
struct AutoloopCardChecks {
    static func main() {
        func card(recommend: String) -> AutoloopCard {
            let status = #"{"cards":[{"id":7,"kind":"ask","title":"标题","text":"正文","options":["甲","乙","丙"],"recommend":\#(recommend),"rule":"field-notes 每晚整理","about":"背景"}]}"#
            return AutoloopManager.parseStatus(status)!.cards[0]
        }
        func starred(_ card: AutoloopCard) -> [String] {
            card.choices.enumerated().filter { card.recommends($0.offset) }.map(\.element)
        }
        precondition(starred(card(recommend: "0")) == ["甲"], "recommend 0 is the first option: compare it with the offset, not offset + 1")
        precondition(starred(card(recommend: "1")) == ["乙"], "recommend 1 is the second option")
        precondition(starred(card(recommend: "2")) == ["丙"], "The last option can be the recommended one")
        precondition(starred(card(recommend: "null")).isEmpty, "Nothing is starred when nothing is recommended")

        // A plan is a card whose text says so; the rest read as before.
        func asking(_ text: String, kind: String = "ask") -> AutoloopCard {
            let body = String(decoding: try! JSONSerialization.data(withJSONObject: text, options: .fragmentsAllowed), as: UTF8.self)
            let status = #"{"cards":[{"id":8,"kind":"\#(kind)","title":"把退款数据接进周报","text":\#(body),"options":["批准","驳回"],"rule":"ledger-reports 财务周报"}]}"#
            return AutoloopManager.parseStatus(status)!.cards[0]
        }
        let plan = asking("计划\n1. 给报表加「退款」一列 | reports/refunds.py\n不动：历史数据")
        precondition(plan.plan?.steps.count == 1 && plan.plan?.untouched == ["历史数据"], "A card that sends a plan is read as one")
        precondition(asking("要不要把退款数据接进周报？").plan == nil, "An ordinary question is not a plan")
        precondition(asking("计划\n1. 只是通知里的一行", kind: "notice").plan == nil, "Only a card that asks can be a plan to approve")
        // 夜里处理的事项: a status lists only the last 20 closed cards; what each read lists is kept.
        func closed(_ id: Int, created: String, closed: String?) -> String {
            #"{"id":\#(id),"kind":"ask","state":"done","title":"卡 \#(id)","text":"","options":["甲","乙"],"choice":1,"by":"本人","result":"","createdAt":"\#(created)","decidedAt":null,"closedAt":\#(closed.map { "\"\($0)\"" } ?? "null")}"#
        }
        let first = #"{"recentCards":[\#(closed(28, created: "2026-12-07T01:14:47.834Z", closed: "2026-12-07T05:56:36.587Z"))]}"#
        let past = AutoloopManager.parseLinesAndRuns(first).pastCards
        precondition(past.first?.closedAt == ISO8601DateFormatter.fractional.date(from: "2026-12-07T05:56:36.587Z"),
                     "A closed card says when it left the desk")
        precondition(past.first?.choice == "乙" && past.first?.decidedAt == nil, "The option signed; no answer time when there is none")
        let iso = ISO8601DateFormatter.fractional
        let t0 = iso.date(from: "2026-12-07T00:00:00.000Z")!
        func cards(_ ids: ClosedRange<Int>) -> [AutoloopPastCard] {
            ids.map { id in
                let at = iso.string(from: t0.addingTimeInterval(Double(id) * 1800))
                return AutoloopManager.parseLinesAndRuns(#"{"recentCards":[\#(closed(id, created: at, closed: at))]}"#).pastCards[0]
            }
        }
        let cutoff = t0.addingTimeInterval(-86_400)
        // 21 closed in a night, read as the hub lists them: the last 20, then the last 20 again.
        var kept = AutoloopManager.history([], cards(1...20).reversed(), since: cutoff) { $0.closedAt ?? $0.createdAt }
        kept = AutoloopManager.history(kept, cards(2...21).reversed(), since: cutoff) { $0.closedAt ?? $0.createdAt }
        precondition(kept.map(\.id) == Array((1...21).reversed()), "21 cards closed in a night are all kept, newest first")
        kept = AutoloopManager.history(kept, [], since: t0.addingTimeInterval(10 * 1800)) { $0.closedAt ?? $0.createdAt }
        precondition(kept.map(\.id) == Array((11...21).reversed()), "What is older than the window goes")
        print("AutoloopCardChecks: all passed")
    }
}
