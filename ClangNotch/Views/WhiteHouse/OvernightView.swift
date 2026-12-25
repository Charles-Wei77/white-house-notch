import SwiftUI

/// 夜里处理的事项: the night's items, the newest first. Each one is marked 已阅 on its own and
/// goes down among the read ones, so what is left to read stays on top.
struct OvernightList: View {
    let digest: OvernightDigest
    /// 去签署: to the bill's card on the desk below.
    let onSign: (String) -> Void
    @EnvironmentObject private var model: PresidentsBriefModel
    @State private var showRead = false

    var body: some View {
        let unread = digest.items.filter { !$0.seen }
        let read = digest.items.filter(\.seen)
        VStack(spacing: 0) {
            ForEach(unread) { row($0, first: $0.id == unread.first?.id) }
            if !read.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showRead.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Text(unread.isEmpty ? "夜里 \(read.count) 件都看过了" : "已阅 \(read.count) 件")
                            .font(.system(size: 12.5, weight: .medium))
                        Image(systemName: showRead ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(BriefPalette.muted)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showRead { ForEach(read) { row($0) } }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: digest.items.map(\.id))
        .animation(.spring(response: 0.4, dampingFraction: 0.86), value: unread.map(\.id))
        .onBriefClosed { showRead = false }
    }

    static func span(_ night: AwaySpan) -> String {
        let format = isLong(night) ? "M月d日 HH:mm" : "HH:mm"
        return "\(clock(night.start, format)) – \(clock(night.end, format))"
    }

    /// More than a day away, the hours alone read as one evening: 25 hours would be 「20:00 – 21:00」.
    private static func isLong(_ night: AwaySpan) -> Bool { night.length > 86_400 }

    private static func clock(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    // MARK: Row

    private func row(_ item: OvernightItem, first: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Text(Self.clock(item.when, Self.isLong(digest.night) ? "M月d日\nHH:mm" : "HH:mm"))
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(BriefPalette.muted)
                .frame(width: Self.isLong(digest.night) ? 60 : 42, alignment: .leading)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(kicker(item))
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(item.pressing ? BriefPalette.red : BriefPalette.goldInk)
                    .lineLimit(1)
                Text(title(item))
                    .font(BriefFont.serif(15, .semibold))
                    .foregroundStyle(BriefPalette.ink)
                    .lineLimit(2)
                if let summary = summary(item), !summary.isEmpty {
                    Text(summary)
                        .font(.system(size: 12.5))
                        .foregroundStyle(failed(item) ? BriefPalette.red : BriefPalette.body)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            HStack(spacing: 8) {
                action(item)
                if item.seen {
                    Label("已阅", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BriefPalette.muted)
                        .padding(.horizontal, 6)
                } else {
                    Button { markSeen(item) } label: { Label("已阅", systemImage: "checkmark") }
                        .buttonStyle(BriefButtonStyle(kind: .sign, compact: true))
                        .help("看过了：它移到下面的已阅里")
                }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 14)
        .opacity(item.seen ? 0.6 : 1)
        .overlay(alignment: .top) {
            if !first { Rectangle().fill(BriefPalette.ruleSoft).frame(height: 1) }
        }
        .transition(.opacity)
    }

    /// Read here is read in the notch too, as it stood in the night.
    private func markSeen(_ item: OvernightItem) {
        Overnight.shared.markSeen([item.id], at: item.when)
        switch item.kind {
        case .session(let session), .routine(let session, _):
            UnseenFinishes.shared.see([session.conversationId], "marked read in the brief", inBrief: true,
                                      until: max(item.when, session.ended?.at ?? .distantPast))
        default: break
        }
    }

    @ViewBuilder
    private func action(_ item: OvernightItem) -> some View {
        switch item.kind {
        case .bill(let bill):
            Button("去签署") { onSign(bill.id) }
                .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
        case .routine(let session, let shelf?):
            Button {
                markSeen(item)
                model.reading = ReadingRequest(shelf: shelf, title: session.title)
            } label: {
                Label("阅读", systemImage: "book")
            }
            .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
        case .session(let session):
            Button(session.jumpTitle) {
                markSeen(item)
                model.jump(to: session)
            }
            .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
        default:
            EmptyView()
        }
    }

    // MARK: Words

    private func kicker(_ item: OvernightItem) -> String {
        switch item.kind {
        case .bill(let bill):
            return "待签 · \(bill.sourceLabel)"
        case .card(let card):
            let kind = card.kind == "ask" ? "法案" : card.kind == "notice" ? "简报" : "备忘"
            let outcome: String
            if let choice = card.choice {
                outcome = "已签署：\(choice)"
            } else if card.answer != nil {
                outcome = "已批示"
            } else if card.result.hasPrefix("已撤案") {
                outcome = "已撤案"
            } else {
                outcome = "已结案"
            }
            return "AUTOLOOP · \(kind) #\(abs(card.id)) · \(outcome)"
        case .run(let run):
            // The hub's own words for how a round ended (`agent-autoloop runs`).
            let ended = ["done": "做完了", "nothing": "没事可做", "cancelled": "停了", "unknown": "不确定"][run.state] ?? run.state
            return "AUTOLOOP · 第 \(abs(run.id)) 轮 · \(run.error.isEmpty ? ended : "出错")"
        case .routine(let session, _):
            return ["例行公事", session.cutShort].compactMap(\.self).joined(separator: " · ")
        case .session(let session):
            return [session.source.name.uppercased(), session.folder, session.cutShort].compactMap(\.self).joined(separator: " · ")
        }
    }

    private func title(_ item: OvernightItem) -> String {
        switch item.kind {
        case .bill(let bill):
            switch bill.kind {
            case .autoloop(let card): return card.title
            case .session(let session, _): return session.title
            }
        case .card(let card): return card.title
        case .run(let run): return run.rule
        case .routine(let session, _), .session(let session): return session.title
        }
    }

    private func summary(_ item: OvernightItem) -> String? {
        switch item.kind {
        case .bill(let bill):
            if case .autoloop(let card) = bill.kind, let plan = card.plan { return plan.summary }
            return bill.quote
        case .card(let card): return card.result.isEmpty ? card.text : card.result
        case .run(let run): return run.error.isEmpty ? run.summary : run.error
        case .routine(let session, _), .session(let session): return session.summary
        }
    }

    private func failed(_ item: OvernightItem) -> Bool {
        if case .run(let run) = item.kind { return run.failed }
        return false
    }
}
