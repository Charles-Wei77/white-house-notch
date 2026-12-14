#if DEBUG
import AppKit
import SwiftUI

/// The notch's bill in each of its states, drawn by the real `BillDropdownView`, to look at
/// without waiting for a card that happens to be in that state: `--bill-samples` puts them
/// in one window that stays behind everything; nothing else of the app starts.
enum BillSamples {
    private static var window: NSWindow?

    @MainActor
    static func showIfAsked() -> Bool {
        guard CommandLine.arguments.contains("--bill-samples") else { return false }
        let host = NSHostingView(rootView: BillSampleSheet())
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.title = "bill-samples"
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: 40, y: 40))
        window.orderBack(nil)
        self.window = window
        return true
    }

    static func card(_ json: String) -> AutoloopCard {
        try! JSONDecoder().decode(AutoloopCard.self, from: Data(json.utf8))
    }

    static let ask = card(#"{"id":26,"kind":"ask","title":"发布检查：这次的结论要不要写进发布说明？","text":"发布检查发现 orbit-api 的冷启动连续三个版本变快，和你上周的判断一致。是否把这条写进本次发布说明的「性能」一节？","options":["写进说明","只记在检查里","先别动"],"recommend":0,"rule":"orbit-api 发布检查"}"#)
    static let related = card(#"{"id":27,"kind":"ask","title":"发布说明：次版本的发布说明也自动生成吗？","text":"这次发的是次版本。之前定的那条只说了补丁版本。","options":["照样生成","先手写"],"recommend":0,"rule":"quill-docs 发布说明"}"#)
    /// One hand-off in each standing, made the way the ledger makes them.
    static var handoffLines: [HandoffLine] {
        func handoff(_ id: String, _ to: String, _ verb: String, _ what: String, _ stages: [(String, String)],
                     found: [String: Int] = [:]) -> Handoff? {
            let events = stages.enumerated().map { index, stage -> [String: Any] in
                ["at": "2026-11-30T14:\(String(format: "%02d", 30 + index)):00-05:00", "stage": stage.0, "note": stage.1,
                 "counts": stage.0 == "returned" ? found : [:]]
            }
            let json: [String: Any] = ["id": id, "to": to, "verb": verb, "what": what, "conversation": "sample", "events": events]
            return (try? JSONSerialization.data(withJSONObject: json)).flatMap(HandoffLedger.parse)
        }
        let all = [
            handoff("a", "gemini", "出方案", "orbit-api 限流改造", [("sent", "")]),
            handoff("b", "codex", "写", "atlas-cli 加 --dry-run 开关", [("sent", ""), ("returned", "改了 2 个文件")]),
            handoff("c", "codex", "写", "周报模板多一行退款", [("sent", ""), ("returned", "改了 1 个文件"), ("rejected", "少了单位")]),
            handoff("c2", "codex", "写", "周报模板多一行退款", [("sent", "")]),
            handoff("d", "codex", "审", "prism-web 登录页的改动", [("sent", ""), ("returned", "审完"), ("accepted", "没有必须改的")]),
            handoff("g", "codex", "写", "ledger 换新的汇率源", [("sent", ""), ("returned", "改了 4 个文件"), ("dropped", "另一个会话先上线了")]),
            handoff("e", "codex", "审", "orbit-api 的鉴权中间件", [("sent", ""), ("returned", "审完")], found: ["must": 3, "advice": 2]),
            handoff("f", "verify", "验收", "orbit-api", [("sent", ""), ("failed", "AuthChecks")]),
        ].compactMap { $0 }
        let now = ISO8601DateFormatter().date(from: "2026-11-30T15:00:00-05:00") ?? Date()
        return HandoffLedger.lines(all, now: now) { _ in .none }["sample"] ?? []
    }

    static let plan = card(#"{"id":28,"kind":"ask","title":"把退款数据接进周报","text":"计划\n1. 给报表加「退款」一列 | reports/refunds.py\n2. 周报模板多一行退款 | report/weekly.md.j2\n3. 拿上周的数据重出一遍周报核对 | 只读，不发布\n不动：历史数据、已发布的周报\n概括：改 2 个文件，重出一遍上周周报核对","options":["批准","驳回"],"recommend":0,"rule":"ledger-reports 财务周报"}"#)
}

private struct BillSampleSheet: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                sample("平常的样子", BillSamples.ask)
                sample("签完的那几秒", BillSamples.ask, receipt: .signed(choice: "写进说明", remembered: false))
            }
            HStack(alignment: .top, spacing: 18) {
                sample("点了「以后都这样」", BillSamples.ask, receipt: .signed(choice: "写进说明", remembered: true))
                sample("有一条相关的旧决定", BillSamples.related,
                       precedent: DecisionRecord.Precedent(text: "补丁版本的发布说明一律自动生成", date: "11-27"))
            }
            HStack(alignment: .top, spacing: 18) {
                sample("动手前的计划", BillSamples.plan)
                sample("点开「看计划」", BillSamples.plan, planOpen: true)
            }
            // What a session handed to Codex and Gemini, as the session list hangs it under the session.
            VStack(alignment: .leading, spacing: 6) {
                Text("会话下面的交接")
                    .font(.system(size: 11.5))
                    .foregroundColor(.white.opacity(0.6))
                // The list shows three and counts the rest: once as it is, once with the rest.
                HStack(alignment: .top, spacing: 18) {
                    ForEach([BillSamples.handoffLines, Array(BillSamples.handoffLines.dropFirst(3))], id: \.first?.id) { lines in
                        HandoffRows(lines: lines)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .frame(width: 480, alignment: .topLeading)
                            .background(Color.black)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .environment(\.colorScheme, .dark)
                    }
                }
            }
        }
        .padding(24)
        .background(Color(white: 0.2))
    }

    private func sample(_ caption: String, _ card: AutoloopCard, receipt: AutoloopManager.Receipt? = nil,
                        precedent: DecisionRecord.Precedent? = nil, planOpen: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caption)
                .font(.system(size: 11.5))
                .foregroundColor(.white.opacity(0.6))
            BillDropdownView(card: card, position: 1, total: 1, receipt: receipt, origin: URL(string: "claude://code"),
                             onSign: { _ in }, onAnnotate: { _ in }, onDefer: {}, onWithdraw: {}, onUndoWithdraw: {},
                             precedent: precedent, planOpen: planOpen, onTogglePlan: {}, onRemember: {})
                .padding(.horizontal, 16)
                .padding(.top, 30)
                .padding(.bottom, 14)
                .frame(width: 480, alignment: .topLeading)
                .background(Color.black)
                .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 22, bottomTrailingRadius: 22, style: .continuous))
                .environment(\.colorScheme, .dark)
        }
    }
}
#endif
