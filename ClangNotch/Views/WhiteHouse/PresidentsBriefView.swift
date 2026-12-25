import AppKit
import SwiftUI

/// 白宫 · 总统每日简报: the day's sessions, cards and standing tasks in one window.
struct PresidentsBriefView: View {
    @ObservedObject var model: PresidentsBriefModel
    @ObservedObject private var withdrawals = BillWithdrawals.shared
    /// The masthead has scrolled away: only its crossing changes this, not every scrolled point,
    /// so scrolling doesn't evaluate the whole page again frame after frame.
    @State private var mastheadGone = false

    static let titleBarHeight: CGFloat = 52
    private static let contentWidth: CGFloat = 1240
    private static let gutter: CGFloat = 40
    private let spring = Animation.spring(response: 0.45, dampingFraction: 0.86)

    var body: some View {
        let snap = model.snapshot
        ZStack(alignment: .top) {
            BriefPalette.paper.ignoresSafeArea()
            ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    Masthead(snapshot: snap)
                        .id("top")
                        .onGeometryChange(for: Bool.self, of: { -$0.frame(in: .named("brief")).minY > 176 }) {
                            mastheadGone = $0
                        }
                    VStack(alignment: .leading, spacing: 44) {
                        if let night = snap.overnight {
                            overnightSection(night, reader: reader)
                                .id("overnight")
                                .transition(.opacity)
                        }
                        billsSection(snap).id("bills")
                        if !snap.alerts.isEmpty {
                            situationSection(snap)
                                .id("situation")
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        cabinetSection(snap).id("cabinet")
                        routineSection(snap).id("routine")
                        colophon
                    }
                    .padding(.horizontal, Self.gutter)
                    .padding(.top, 36)
                    .padding(.bottom, 48)
                    .frame(maxWidth: Self.contentWidth)
                    .frame(maxWidth: .infinity)
                }
            }
            .coordinateSpace(name: "brief")
            .scrollIndicators(.automatic)
            .onBriefClosed { reader.scrollTo("top", anchor: .top) }
            // `--motion-bench`: the cabinet at the top, for its cards to be opened.
            .onReceive(NotificationCenter.default.publisher(for: .motionBenchShowCabinet)) { _ in
                reader.scrollTo("cabinet", anchor: .top)
            }
            #if DEBUG
            // `--white-house-section cabinet|routine|situation`: opens scrolled there, to look at it.
            .task {
                let args = CommandLine.arguments
                guard let i = args.firstIndex(of: "--white-house-section"), i + 1 < args.count else { return }
                try? await Task.sleep(for: .seconds(6))
                reader.scrollTo(args[i + 1], anchor: .top)
            }
            #endif
            }

            CompactBar(snapshot: snap, visible: mastheadGone)

            VStack(spacing: 10) {
                Spacer()
                if let toast = model.toast {
                    BriefToast(text: toast)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
                // 撤销 for the latest 撤案, while its window lasts.
                if let banner = withdrawals.banner {
                    WithdrawBanner(banner: banner,
                                   onUndo: { model.undoWithdrawal(banner.recordId) },
                                   onClose: { withdrawals.dismissBanner() })
                        .id(banner.token)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 28)
        }
        // Under the reading room the brief is out of reach: no hover, no keyboard (Tab and Space
        // allowed a permission the room covered), nothing read out.
        .allowsHitTesting(model.reading == nil)
        .disabled(model.reading != nil)
        .accessibilityHidden(model.reading != nil)
        .overlay {
            if let request = model.reading {
                // Its own native view: drawn straight over the brief, the room's 「简报」 lost its
                // clicks to the brief's scroll view beneath.
                IsolatedHost { ReadingRoom(request: request) { model.reading = nil }.ignoresSafeArea() }
                    .id(request.id)
                    .ignoresSafeArea()
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.reading)
        .ignoresSafeArea(edges: .top)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: model.toast)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: withdrawals.banner)
        .environmentObject(model)
        .frame(minWidth: 900, minHeight: 640)
    }

    // MARK: Sections

    /// 夜里处理的事项: on top, above the desk, while the night is fresh.
    private func overnightSection(_ digest: OvernightDigest, reader: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeader(numeral: "☾", title: "夜里处理的事项", english: "Overnight",
                          count: digest.unread, urgent: digest.items.contains { $0.pressing && !$0.seen },
                          trailing: OvernightList.span(digest.night))
            OvernightList(digest: digest) { id in
                // In the middle: at the top, the bar over the page hid the card's head.
                withAnimation(spring) { reader.scrollTo(BriefBill.deskAnchor(id), anchor: .center) }
            }
        }
    }

    private func billsSection(_ snap: BriefSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeader(numeral: "I", title: "待签法案", english: "Bills Awaiting Signature",
                          count: snap.bills.count, urgent: !snap.bills.isEmpty)
            if snap.bills.isEmpty {
                EmptyDesk(symbol: "checkmark.seal", title: "案头无待签法案",
                          subtitle: "The desk is clear, Mr. President.",
                          detail: "autoloop 的卡片和等你回话的会话会出现在这里。")
                    .transition(.opacity)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 380), spacing: 20, alignment: .top)],
                          alignment: .leading, spacing: 20) {
                    // Named for 去签署 to scroll to: by the grid itself, which knows a card it
                    // hasn't drawn yet by this name only (an `.id` on the card wasn't found).
                    ForEach(snap.bills, id: \.deskAnchor) { bill in
                        BillCard(bill: bill)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.94).combined(with: .opacity),
                                removal: .scale(scale: 0.9).combined(with: .opacity)))
                    }
                }
                // A bill answered makes room for the next one, or for the session's next question.
                .clicksAfterALook(snap.bills.map(\.question))
            }
            if snap.withdrawnToday > 0 {
                HStack {
                    Spacer(minLength: 0)
                    WithdrawnLink(count: snap.withdrawnToday)
                }
                .transition(.opacity)
            }
        }
        .animation(spring, value: snap.bills.map(\.id))
        .animation(spring, value: snap.withdrawnToday)
    }

    private func situationSection(_ snap: BriefSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            SectionHeader(numeral: "!", title: "战情室", english: "Situation Room", count: nil, urgent: true)
            SituationRoom(alerts: snap.alerts)
        }
    }

    private func cabinetSection(_ snap: BriefSnapshot) -> some View {
        let total = snap.cabinet.reduce(0) { $0 + $1.sessions.count }
        return VStack(alignment: .leading, spacing: 20) {
            SectionHeader(numeral: "II", title: "内阁", english: "The Cabinet", count: nil, urgent: false,
                          trailing: snap.cabinet.isEmpty ? nil : "\(snap.cabinet.count) 个部门 · \(total) 份公文 · 近 72 小时")
            if snap.cabinet.isEmpty {
                if snap.ledgerLoaded {
                    EmptyDesk(symbol: "building.columns", title: "内阁今日无事上报",
                              subtitle: "No department has reported in the last 72 hours.",
                              detail: "Claude Code、Codex 与 Antigravity 的会话会按工作目录和标题归入各部。")
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在调阅档案…")
                            .font(.system(size: 13))
                            .foregroundStyle(BriefPalette.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                }
            } else {
                CabinetGrid(cards: snap.cabinet)
            }
        }
        .animation(spring, value: snap.cabinet.map(\.id))
    }

    private func routineSection(_ snap: BriefSnapshot) -> some View {
        let late = snap.routines.filter(\.stale).count
        let done = snap.routines.allSatisfy { $0.isDone || $0.isAutoloop }
        return VStack(alignment: .leading, spacing: 20) {
            SectionHeader(numeral: "III", title: "例行公事", english: "Standing Orders", count: nil, urgent: false,
                          trailing: snap.routines.isEmpty ? nil
                              : (late > 0 ? "\(late) 项没办好" : done ? "全部办结" : "全部按时"))
            if snap.routines.isEmpty {
                EmptyDesk(symbol: "calendar.badge.clock", title: "暂无例行公事",
                          subtitle: "No standing orders on file.",
                          detail: "Claude 定时任务与 autoloop 规则会列在这里。")
            } else {
                StandingOrders(routines: snap.routines)
            }
        }
    }

    private var colophon: some View {
        VStack(spacing: 10) {
            Rectangle().fill(BriefPalette.rule).frame(height: 1)
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").font(.system(size: 10))
                Text("Prepared by the Chief of Staff")
                    .font(BriefFont.serif(13, .regular, italic: true))
                Text("·")
                Text("实时更新 · 只在本机运行，不对外发送")
                    .font(.system(size: 11.5))
            }
            .foregroundStyle(BriefPalette.faint)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
}


// MARK: - Masthead

private struct Masthead: View {
    let snapshot: BriefSnapshot
    /// The window's own appearance; the masthead's type is drawn as on dark either way.
    @Environment(\.colorScheme) private var scheme

    private var bandTop: Color { scheme == .dark ? Color(red: 0.027, green: 0.067, blue: 0.122) : Color(red: 0.055, green: 0.137, blue: 0.251) }
    private var bandBottom: Color { scheme == .dark ? Color(red: 0.02, green: 0.047, blue: 0.09) : Color(red: 0.039, green: 0.102, blue: 0.192) }

    var body: some View {
        VStack(spacing: 0) {
            // The title bar: traffic lights on the left, the classification centred.
            ZStack {
                WindowDragArea()
                Text("TOP SECRET  //  仅限总统阅  ·  FOR THE PRESIDENT ONLY")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(2.4)
                    .foregroundStyle(BriefPalette.lightGold.opacity(0.55))
                    .allowsHitTesting(false)
            }
            .frame(height: PresidentsBriefView.titleBarHeight)

            VStack(spacing: 0) {
                BriefSeal(size: 58)
                    .padding(.bottom, 14)
                Text("THE WHITE HOUSE  ·  白宫")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(4)
                    .foregroundStyle(BriefPalette.lightGold)
                Text("总统每日简报")
                    .font(BriefFont.serif(40, .bold))
                    .tracking(4)
                    .foregroundStyle(BriefPalette.ivory)
                    .padding(.top, 12)
                Text("The President's Daily Brief")
                    .font(BriefFont.serif(18, .regular, italic: true))
                    .foregroundStyle(BriefPalette.gold)
                    .padding(.top, 4)
                Text(dateLine)
                    .font(.system(size: 12, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(BriefPalette.ivory.opacity(0.55))
                    .padding(.top, 14)
                SummaryStrip(snapshot: snapshot)
                    .padding(.top, 24)
            }
            .padding(.horizontal, 40)
            .padding(.bottom, 30)

            // Gold double rule.
            VStack(spacing: 2) {
                Rectangle().fill(BriefPalette.gold).frame(height: 1.5)
                Rectangle().fill(BriefPalette.lightGold.opacity(0.45)).frame(height: 0.5)
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity)
        .background(
            ZStack {
                LinearGradient(colors: [bandTop, bandBottom], startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [BriefPalette.gold.opacity(scheme == .dark ? 0.12 : 0.2), .clear],
                               center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: 560)
            }
        )
    }

    private var dateLine: String {
        let now = snapshot.updatedAt
        let date = DateFormatter()
        date.locale = Locale(identifier: "zh_CN")
        date.dateFormat = "yyyy年M月d日 EEEE"
        let time = DateFormatter()
        time.dateFormat = "HH:mm"
        return "\(date.string(from: now))  ·  幕僚长呈阅  ·  更新于 \(time.string(from: now))"
    }
}

/// N 份法案待签 · N 个会话在办 · N 个部门有动静 · autoloop 今日 N 轮 · X 万 Token.
private struct SummaryStrip: View {
    let snapshot: BriefSnapshot

    var body: some View {
        HStack(spacing: 0) {
            stat("\(snapshot.bills.count)", "份法案待签", urgent: !snapshot.bills.isEmpty)
            divider
            stat("\(snapshot.workingCount)", "个会话在办")
            divider
            stat("\(snapshot.busyDepartments)", "个部门有动静")
            divider
            if snapshot.autoloopAvailable {
                stat("\(snapshot.autoloopSummary.rounds)", "autoloop 今日轮次")
                divider
                stat(tokens, "万 Token")
            } else {
                stat("—", "autoloop 未连上")
            }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BriefPalette.gold.opacity(0.35), lineWidth: 1)
        )
        .frame(maxWidth: 820)
        .accessibilityElement(children: .combine)
    }

    private var tokens: String {
        let wan = Double(snapshot.autoloopSummary.tokens) / 10_000
        return wan >= 100 ? String(format: "%.0f", wan) : String(format: "%.1f", wan)
    }

    private var divider: some View {
        Rectangle().fill(BriefPalette.gold.opacity(0.3)).frame(width: 1, height: 34)
    }

    private func stat(_ value: String, _ label: String, urgent: Bool = false) -> some View {
        VStack(spacing: 4) {
            RollingNumber(value)
                .font(BriefFont.serif(26, .semibold))
                .monospacedDigit()
                .foregroundStyle(urgent ? Color(red: 0.93, green: 0.42, blue: 0.47) : BriefPalette.ivory)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(BriefPalette.ivory.opacity(0.6))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: value)
    }
}

/// Slides in once the masthead has scrolled away: a frosted navy title bar.
private struct CompactBar: View {
    let snapshot: BriefSnapshot
    let visible: Bool

    var body: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 10) {
                Spacer().frame(width: 64)
                BriefSeal(size: 22)
                Text("总统每日简报")
                    .font(BriefFont.serif(15, .bold))
                    .foregroundStyle(BriefPalette.ivory)
                Text("The President's Daily Brief")
                    .font(BriefFont.serif(13, .regular, italic: true))
                    .foregroundStyle(BriefPalette.lightGold.opacity(0.8))
                Spacer()
                chip("\(snapshot.bills.count) 待签", color: snapshot.bills.isEmpty ? BriefPalette.ivory.opacity(0.7)
                                                                                 : Color(red: 0.95, green: 0.5, blue: 0.55))
                chip("\(snapshot.workingCount) 在办", color: Color(red: 0.45, green: 0.82, blue: 0.6))
            }
            .padding(.horizontal, 20)
            .allowsHitTesting(false)
        }
        .frame(height: PresidentsBriefView.titleBarHeight)
        .background(
            ZStack {
                Rectangle().fill(.regularMaterial)
                BriefPalette.band.opacity(0.82)
            }
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(BriefPalette.gold.opacity(0.6)).frame(height: 1)
        }
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(visible ? 0.18 : 0), radius: 10, y: 4)
        .opacity(visible ? 1 : 0)
        .offset(y: visible ? 0 : -8)
        .animation(.easeOut(duration: 0.2), value: visible)
        .allowsHitTesting(visible)
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.white.opacity(0.08)))
            .overlay(Capsule().strokeBorder(BriefPalette.gold.opacity(0.35), lineWidth: 0.5))
    }
}

// MARK: - Section header

private struct SectionHeader: View {
    let numeral: String
    let title: String
    let english: String
    let count: Int?
    let urgent: Bool
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(numeral)
                .font(BriefFont.serif(28, .semibold))
                .foregroundStyle(numeral == "!" ? BriefPalette.red : BriefPalette.gold)
                // III, the widest: the titles all start at one edge.
                .frame(minWidth: 30, alignment: .leading)
            Text(title)
                .font(BriefFont.serif(22, .bold))
                .foregroundStyle(numeral == "!" ? BriefPalette.red : BriefPalette.ink)
            Text(english)
                .font(BriefFont.serif(16, .regular, italic: true))
                .foregroundStyle(BriefPalette.muted)
            if let count, count > 0 {
                RollingNumber("\(count)")
                    .font(.system(size: 11.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(urgent ? BriefPalette.redFill : BriefPalette.navy))
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
            }
            GoldRule()
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 6 }
            if let trailing {
                Text(trailing)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(BriefPalette.muted)
                    .fixedSize()
            }
        }
    }
}

private struct EmptyDesk: View {
    let symbol: String
    let title: String
    let subtitle: String
    let detail: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(BriefPalette.gold)
                .padding(.bottom, 6)
            Text(title)
                .font(BriefFont.serif(18, .bold))
                .foregroundStyle(BriefPalette.ink.opacity(0.82))
            Text(subtitle)
                .font(BriefFont.serif(14, .regular, italic: true))
                .foregroundStyle(BriefPalette.muted)
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(BriefPalette.faint)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BriefPalette.well)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(BriefPalette.rule, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
    }
}

// MARK: - Card chrome

struct PaperCard: ViewModifier {
    var accent: Color? = nil
    var hovering = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .background(shape.fill(BriefPalette.card))
            .overlay(alignment: .leading) {
                if let accent {
                    LinearGradient(colors: [accent, accent.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                        .frame(width: 4)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(BriefPalette.rule, lineWidth: 1))
            .shadow(color: BriefPalette.shadow.opacity(hovering ? 0.13 : 0.07), radius: hovering ? 18 : 12, y: hovering ? 8 : 5)
            .shadow(color: BriefPalette.shadow.opacity(0.04), radius: 1, y: 1)
    }
}

extension View {
    func paperCard(accent: Color? = nil, hovering: Bool = false) -> some View {
        modifier(PaperCard(accent: accent, hovering: hovering))
    }
}

// MARK: - Bills

private struct BillCard: View {
    let bill: BriefBill
    @EnvironmentObject private var model: PresidentsBriefModel
    @ObservedObject private var autoloop = AutoloopManager.shared
    @State private var hovering = false
    @State private var askingReason = false
    @State private var instruction = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DepartmentBadge(department: BriefDepartment.named(bill.dept))
                Spacer(minLength: 8)
                Text(bill.sourceLabel)
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(BriefPalette.muted)
                    .lineLimit(1)
                withdrawControl
            }
            Text(title)
                .font(BriefFont.serif(17, .semibold))
                .foregroundStyle(BriefPalette.ink)
                .lineSpacing(2)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if let quote = bill.quote, !quote.isEmpty {
                HStack(alignment: .top, spacing: 12) {
                    Rectangle().fill(BriefPalette.lightGold).frame(width: 2)
                    Text(quote)
                        .font(.system(size: 13.5))
                        .foregroundStyle(BriefPalette.body)
                        .lineSpacing(3.5)
                        .lineLimit(bill.quoteLineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let plan { planView(plan) }
            if let precedent { precedentLine(precedent) }
            actions
            Spacer(minLength: 0)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BriefPalette.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
        .padding(.leading, 24)
        .padding(.trailing, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .paperCard(accent: accent, hovering: hovering)
        .overlay { receiptOverlay }
        .offset(y: hovering ? -1 : 0)
        .animation(.easeOut(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
        .onBriefClosed { hovering = false; askingReason = false }
    }

    // MARK: 撤案

    /// Shown on hover (and while its popover is up): quiet, next to the source label.
    private var showsWithdraw: Bool {
        #if DEBUG
        // `--white-house-show-withdraw`: always on, to look at it.
        if CommandLine.arguments.contains("--white-house-show-withdraw") { return true }
        #endif
        return hovering || askingReason
    }

    private var withdrawControl: some View {
        WithdrawButton {
            switch bill.kind {
            case .autoloop: askingReason = true
            case .session: model.withdraw(bill)
            }
        }
        .opacity(showsWithdraw ? 1 : 0)
        .allowsHitTesting(showsWithdraw)
        .animation(.easeOut(duration: 0.15), value: showsWithdraw)
        .help(withdrawHelp)
        .popover(isPresented: $askingReason, arrowEdge: .bottom) {
            WithdrawReasonPopover(title: title) { reason in
                askingReason = false
                model.withdraw(bill, reason: reason)
            } onCancel: {
                askingReason = false
            }
        }
    }

    private var withdrawHelp: String {
        switch bill.kind {
        case .autoloop:
            L("철회 — 카드를 종결합니다 (6초 안에 되돌릴 수 있음)",
              "Withdraw — closes the card (undo within 6 s)",
              "撤案 — 不再跟进，以一句结果结案（6 秒内可撤销）")
        case .session:
            L("철회 — 노치와 브리핑에서 숨깁니다. 세션에 답하거나 멈추지 않으며, 새 질문을 하면 다시 나타납니다",
              "Withdraw — hides it in the notch and the brief; the session isn't answered or stopped, and comes back when it asks something new",
              "撤案 — 从刘海和简报撤下，不回复、不停止会话；它提出新问题时会自动回来")
        }
    }

    // MARK: Content

    private var title: String {
        switch bill.kind {
        case .autoloop(let card): card.title
        case .session(let session, _): session.title
        }
    }

    /// The plan a card asks a go-ahead for: its steps are the card's body, laid out in full.
    private var plan: PlanCard? {
        if case .autoloop(let card) = bill.kind { return card.plan }
        return nil
    }

    /// A decision on record that bears on this card.
    private var precedent: DecisionRecord.Precedent? {
        if case .autoloop(let card) = bill.kind { return autoloop.precedents[card.id] }
        return nil
    }

    private func planView(_ plan: PlanCard) -> some View {
        let numbers: CGFloat = plan.steps.count > 9 ? 20 : 14
        return VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(BriefFont.serif(14, .bold))
                        .foregroundStyle(BriefPalette.goldInk)
                        .frame(width: numbers, alignment: .leading)
                    Text(step.what)
                        .font(.system(size: 13.5))
                        .foregroundStyle(BriefPalette.body)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let place = step.place {
                        Text(place)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(BriefPalette.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if !plan.untouched.isEmpty {
                Text("不动：" + plan.untouched.joined(separator: "、"))
                    .font(.system(size: 12.5))
                    .foregroundStyle(BriefPalette.muted)
                    .padding(.leading, numbers + 10)
            }
        }
        .textSelection(.enabled)
    }

    private func precedentLine(_ precedent: DecisionRecord.Precedent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("定过")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(BriefPalette.muted)
            Text(precedent.text)
                .font(.system(size: 12.5))
                .foregroundStyle(BriefPalette.ink)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let date = precedent.date {
                Text(date)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(BriefPalette.faint)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(BriefPalette.well))
    }

    private var accent: Color {
        switch bill.kind {
        case .autoloop(let card):
            return card.isNotice ? BriefPalette.blue : card.isAsk ? BriefPalette.gold : BriefPalette.faint
        case .session: return BriefPalette.red
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        switch bill.kind {
        case .autoloop(let card):
            if card.isAsk, case .signed(let choice, let remembered) = autoloop.receipts[card.id] {
                // Signed: what was chosen and, for a few seconds, the way to keep it for next time.
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(BriefPalette.green)
                    Text(remembered ? "已记下，以后都这样" : "已签署：\(choice)")
                        .font(BriefFont.serif(15, .bold))
                        .foregroundStyle(BriefPalette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if !remembered, autoloop.canRemember(card) {
                        Button { model.remember(card) } label: { Text("以后都这样") }
                            .buttonStyle(BriefButtonStyle(kind: .secondary))
                            .help("记进决定记录：这个任务以后遇到同类的事照此办，不再问")
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(BriefPalette.greenSoft))
                .transition(.opacity)
            } else if card.isAsk {
                VStack(alignment: .leading, spacing: 10) {
                    BriefFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(Array(card.choices.enumerated()), id: \.offset) { index, option in
                            if card.plan != nil {
                                // A plan is the agent's own: its go-ahead is the main button, with no 推荐 on it.
                                Button { model.sign(card, option: index + 1) } label: { Text(option).lineLimit(2) }
                                    .buttonStyle(BriefButtonStyle(kind: index == 0 ? .sign : .secondary))
                            } else {
                                let recommended = card.recommends(index)
                                Button { model.sign(card, option: index + 1) } label: {
                                    HStack(spacing: 5) {
                                        if recommended { Image(systemName: "star.fill").font(.system(size: 9)) }
                                        Text("签署：\(option)")
                                        if recommended {
                                            Text("推荐").font(.system(size: 10, weight: .bold)).opacity(0.85)
                                        }
                                    }
                                    .lineLimit(2)
                                }
                                .buttonStyle(BriefButtonStyle(kind: recommended ? .recommended : .sign))
                                .help(recommended ? "推荐的选项" : option)
                            }
                        }
                    }
                    InstructionField(placeholder: card.plan == nil ? "另有批示（写一句话交给它）" : "改一改（写一句话交给它）", action: "批示",
                                     draft: $instruction, failed: failure != nil) { text in
                        model.annotate(card, text: text)
                    }
                }
                .disabled(isSending(card))
            } else if card.isNotice {
                Button { model.acknowledge(card) } label: {
                    Label("已阅，结案", systemImage: "checkmark")
                }
                .buttonStyle(BriefButtonStyle(kind: .sign))
                .disabled(isSending(card))
            }
        case .session(let session, let ask):
            SessionAskActions(session: session, ask: ask)
                .id(ask.requestID)
        }
    }

    private var footer: some View {
        VStack(spacing: 12) {
            Rectangle()
                .fill(BriefPalette.rule)
                .frame(height: 1)
                .mask(LinearGradient(colors: [.black, .black.opacity(0.4)], startPoint: .leading, endPoint: .trailing))
            HStack(spacing: 10) {
                Label(BriefText.waited(bill.since), systemImage: "clock")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BriefPalette.red)
                    .labelStyle(.titleAndIcon)
                    .lineLimit(1)
                    .fixedSize()
                Text(footnote)
                    .font(.system(size: 12))
                    .foregroundStyle(BriefPalette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                footerButtons
            }
        }
    }

    private var footnote: String {
        switch bill.kind {
        case .autoloop(let card): card.rule.map { "规则：\($0)" } ?? ""
        case .session(let session, _): session.folder
        }
    }

    @ViewBuilder
    private var footerButtons: some View {
        switch bill.kind {
        case .autoloop(let card):
            if let origin = autoloop.origins[card.id] {
                Button { SessionAppLauncher.open(.claude, at: origin) } label: {
                    Label(L("대화 열기", "Open chat", "打开对话"), systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
            }
            if let link = card.link, !link.isEmpty {
                Button { model.jump(toCardLink: link) } label: {
                    Label("原始材料", systemImage: "arrow.up.right.square")
                }
                .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
            }
        case .session(let session, _):
            Button { model.jump(to: session) } label: {
                Label(session.jumpTitle, systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
        }
    }

    /// Why the last answer to the card, or its 撤案, didn't go through.
    private var failure: String? {
        guard case .autoloop(let card) = bill.kind, case .failed(let why) = autoloop.receipts[card.id] else { return nil }
        return why
    }

    private func isSending(_ card: AutoloopCard) -> Bool {
        if case .sending = autoloop.receipts[card.id] { return true }
        if case .done = autoloop.receipts[card.id] { return true }
        return false
    }

    @ViewBuilder
    private var receiptOverlay: some View {
        if case .autoloop(let card) = bill.kind, isSending(card), let receipt = autoloop.receipts[card.id] {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BriefPalette.card.opacity(0.78))
                switch receipt {
                case .sending:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("签署中…").font(BriefFont.serif(15, .semibold)).foregroundStyle(BriefPalette.ink)
                    }
                case .done(let text):
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill").font(.system(size: 22)).foregroundStyle(BriefPalette.green)
                        Text(text).font(BriefFont.serif(16, .bold)).foregroundStyle(BriefPalette.ink)
                    }
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                case .signed, .failed:
                    EmptyView()
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: receipt)
        }
    }
}

/// The answers a waiting Claude or Codex session can take from here: the same ones the
/// notch offers, and only while it can.
private struct SessionAskActions: View {
    let session: BriefSession
    let ask: SessionAsk
    @EnvironmentObject private var model: PresidentsBriefModel
    @State private var picks: [Int: Set<Int>] = [:]
    @State private var reply = ""

    var body: some View {
        actions.onBriefClosed { picks = [:] }
    }

    @ViewBuilder
    private var actions: some View {
        switch ask {
        case .claudeQuestion(let request, let sessionId, let answerable):
            questions(request.questions, answerable: answerable, agent: "Claude") { answers in
                model.answerClaude(sessionId: sessionId, request: request, answers: answers)
            }
        case .codexQuestion(let request, let sessionId, let answerable):
            questions(request.questions, answerable: answerable, agent: "Codex") { answers in
                model.answerCodex(request, sessionId: sessionId, answers: answers)
            }
        case .claudeNextStep(let request, let sessionId, let answerable, let sending):
            let options = request.questions.first?.options ?? []
            VStack(alignment: .leading, spacing: 10) {
                if !options.isEmpty {
                    let signs = ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Button { model.answerNextStep(sessionId: sessionId, request: request, option: option) } label: {
                                Text("签署：\(option.label)").lineLimit(2)
                            }
                            .buttonStyle(BriefButtonStyle(kind: index == 0 ? .recommended : .sign))
                            .disabled(!answerable || sending)
                            if !option.description.isEmpty {
                                Text(option.description)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(BriefPalette.ink.opacity(0.8))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    // One to a line when each says what it leads to.
                    if NextStepOptions.standInRows(options) {
                        VStack(alignment: .leading, spacing: 8) { signs }
                    } else {
                        BriefFlowLayout { signs }
                    }
                }
                // A line begun before the hook let go stays: sending it copies it for Claude.
                if !sending, answerable || !reply.isEmpty {
                    InstructionField(placeholder: "回复…（写一句话交给 Claude）", action: "批示", draft: $reply) { text in
                        model.replyNextStep(sessionId: sessionId, request: request, text: text)
                    }
                }
                if sending {
                    note("正在送回 Claude…")
                } else if answerable {
                    EmptyView()
                } else if AppSettings.shared.experimentalClaudeNextStepAnswers {
                    // On, but the Stop hook is no longer held (it lets go after 590 s).
                    note("请到 Claude 里作答，可点下方\(session.jumpTitle)")
                } else {
                    note("这一步要到 Claude 里作答（设置 -> 实验功能 可让刘海代答）")
                }
            }
        case .permission(let item):
            if let item {
                HStack(spacing: 8) {
                    Button { model.decide(item, allow: true) } label: { Label("准许", systemImage: "checkmark") }
                        .buttonStyle(BriefButtonStyle(kind: .sign))
                        .disabled(!item.canApproveInBrief)
                        .help(item.briefNote ?? "准许这一次")
                    Button { model.decide(item, allow: false) } label: { Label("驳回", systemImage: "xmark") }
                        .buttonStyle(BriefButtonStyle(kind: .secondary))
                    if let why = item.briefNote { note(why) }
                    if let mode = item.mode { note(PermissionModeName.label(mode)) }
                }
            } else {
                note("授权要到会话里处理")
            }
        case .text:
            EmptyView()
        }
    }

    @ViewBuilder
    private func questions(_ questions: [AgentInputQuestion], answerable: Bool, agent: String,
                           submit: @escaping ([String: Any]) -> Void) -> some View {
        let tapAnswers = questions.count == 1 && questions.first?.multiSelect == false
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(questions.enumerated()), id: \.offset) { qIndex, question in
                VStack(alignment: .leading, spacing: 7) {
                    if questions.count > 1 || question.multiSelect {
                        Text(question.multiSelect ? "\(question.header) · 多选" : question.header)
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(BriefPalette.goldInk)
                        Text(question.question)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(BriefPalette.ink)
                    }
                    BriefFlowLayout {
                        ForEach(Array(question.options.enumerated()), id: \.offset) { oIndex, option in
                            let picked = picks[qIndex]?.contains(oIndex) == true
                            Button {
                                if tapAnswers {
                                    submit([question.question: option.label])
                                } else {
                                    pick(oIndex, in: qIndex, multi: question.multiSelect)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    if !tapAnswers {
                                        Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 10))
                                    }
                                    Text(tapAnswers ? "签署：\(option.label)" : option.label).lineLimit(2)
                                }
                            }
                            .buttonStyle(BriefButtonStyle(kind: picked || (tapAnswers && oIndex == 0) ? .recommended : .sign))
                            .help(option.description)
                            .disabled(!answerable)
                        }
                    }
                }
            }
            if answerable, !tapAnswers {
                Button {
                    var answers: [String: Any] = [:]
                    for (index, question) in questions.enumerated() {
                        guard let selected = picks[index], !selected.isEmpty,
                              selected.allSatisfy(question.options.indices.contains) else { return }
                        let labels = selected.sorted().map { question.options[$0].label }
                        answers[question.question] = question.multiSelect ? labels : labels.first ?? ""
                    }
                    submit(answers)
                } label: { Label("签署", systemImage: "signature") }
                .buttonStyle(BriefButtonStyle(kind: .recommended))
                .disabled(!questions.indices.allSatisfy { picks[$0]?.isEmpty == false })
            }
            if !answerable {
                note("请到 \(agent) 里作答，可点下方\(session.jumpTitle)")
            }
        }
    }

    private func pick(_ option: Int, in question: Int, multi: Bool) {
        var set = picks[question] ?? []
        if multi {
            if set.contains(option) { set.remove(option) } else { set.insert(option) }
        } else {
            set = [option]
        }
        picks[question] = set
    }

    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.system(size: 11.5))
            .foregroundStyle(BriefPalette.muted)
    }
}

/// 批示: a line of the President's own, sent with Return or the button.
struct InstructionField: View {
    let placeholder: String
    let action: String
    @Binding var draft: String
    /// The line just sent didn't go in: it is put back, to send again.
    var failed = false
    let onSend: (String) -> Void
    @State private var sent = ""
    @FocusState private var focused: Bool

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "pencil.line")
                    .font(.system(size: 11))
                    .foregroundStyle(focused ? BriefPalette.goldInk : BriefPalette.faint)
                TextField("", text: $draft, prompt: Text(placeholder).foregroundColor(BriefPalette.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(BriefPalette.ink)
                    .focused($focused)
                    .onSubmit(send)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(BriefPalette.well))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(focused ? BriefPalette.gold : BriefPalette.rule, lineWidth: focused ? 1.5 : 1)
            )
            .animation(.easeOut(duration: 0.15), value: focused)
            Button(action: send) { Text(action) }
                .buttonStyle(BriefButtonStyle(kind: .secondary))
                .disabled(isEmpty)
        }
        .onBriefClosed { draft = ""; focused = false }
        .onChange(of: failed) { if failed, isEmpty { draft = sent } }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !NSApp.isComposing else { return }
        onSend(text)
        sent = text
        draft = ""
        focused = false
    }
}

// MARK: - Situation room

private struct SituationRoom: View {
    let alerts: [BriefAlert]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(alerts.enumerated()), id: \.element.id) { index, alert in
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(BriefPalette.red)
                    Text(alert.title)
                        .font(BriefFont.serif(14, .semibold))
                        .foregroundStyle(BriefPalette.red)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Text(alert.detail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(BriefPalette.body)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                if index < alerts.count - 1 {
                    Rectangle().fill(BriefPalette.redRule.opacity(0.7)).frame(height: 1).padding(.leading, 46)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(BriefPalette.redWell))
        .overlay(alignment: .leading) {
            BriefPalette.redFill.frame(width: 4)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(BriefPalette.redRule, lineWidth: 1))
    }
}

// MARK: - Cabinet

/// Department cards in columns that reflow with the window: each card goes to the column
/// that is shortest so far, so tall and short cards pack without gaps, and stays in it.
private struct CabinetGrid: View {
    let cards: [BriefCabinetCard]
    @State private var width: CGFloat = 1100
    /// The departments opened by 展开. Kept here: a card that moves to another column is a new view,
    /// and folded shut as a session came or went.
    @State private var expanded: Set<String> = []
    /// Where each card is while the window is open. Placed afresh as a session came or went, a card
    /// moved away under the pointer and shut its open timeline (19 of 225 changes in 5 days).
    private final class Places { var count = 0, column: [String: Int] = [:] }
    @State private var places = Places()

    private static let minColumn: CGFloat = 340
    private static let spacing: CGFloat = 20

    var body: some View {
        let count = max(1, min(4, Int((width + Self.spacing) / (Self.minColumn + Self.spacing))))
        let columns = distribute(into: count)
        HStack(alignment: .top, spacing: Self.spacing) {
            ForEach(0..<count, id: \.self) { column in
                VStack(spacing: Self.spacing) {
                    ForEach(columns[column]) { card in
                        DepartmentCard(card: card, expanded: Binding(
                            get: { expanded.contains(card.id) },
                            set: { if $0 { expanded.insert(card.id) } else { expanded.remove(card.id) } }))
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .animation(.spring(response: 0.4, dampingFraction: 0.88), value: count)
        .onBriefClosed { places.column = [:] }
    }

    private func distribute(into count: Int) -> [[BriefCabinetCard]] {
        var kept = places.count == count ? places.column.filter { id, _ in cards.contains { $0.id == id } } : [:]
        // A column whose last card went would stand empty beside full ones.
        if !kept.isEmpty, kept.count >= count, Set(kept.values).count < count { kept = [:] }
        var heights = Array(repeating: CGFloat(0), count: count)
        func add(_ card: BriefCabinetCard, to column: Int) {
            let rows = min(card.sessions.count, DepartmentCard.maxRows)
            heights[column] += 74 + CGFloat(rows) * 74 + (card.sessions.count > DepartmentCard.maxRows ? 34 : 0) + Self.spacing
        }
        for card in cards { if let column = kept[card.id] { add(card, to: column) } }
        for card in cards where kept[card.id] == nil {
            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            add(card, to: column)
            kept[card.id] = column
        }
        places.count = count
        places.column = kept
        return (0..<count).map { column in cards.filter { kept[$0.id] == column } }
    }
}

private struct DepartmentCard: View {
    let card: BriefCabinetCard
    static let maxRows = 6
    @Binding var expanded: Bool

    var body: some View {
        let dep = card.department
        let shown = expanded ? card.sessions : Array(card.sessions.prefix(Self.maxRows))
        VStack(spacing: 0) {
            Rectangle().fill(dep.color).frame(height: 3)
            HStack(spacing: 12) {
                MiniSeal(color: dep.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dep.chinese)
                        .font(BriefFont.serif(16, .bold))
                        .foregroundStyle(BriefPalette.ink)
                    Text(dep.english)
                        .font(BriefFont.serif(12.5, .regular, italic: true))
                        .foregroundStyle(BriefPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                HStack(spacing: 6) {
                    if card.waiting > 0 { countChip("\(card.waiting) 待签", BriefPalette.red, BriefPalette.redSoft) }
                    if card.working > 0 { countChip("\(card.working) 在办", BriefPalette.green, BriefPalette.greenSoft) }
                    if card.waiting == 0 && card.working == 0 {
                        Text("\(card.sessions.count) 份")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(BriefPalette.faint)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Rectangle().fill(BriefPalette.rule).frame(height: 1)
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, session in
                    CabinetRow(session: session)
                    if index < shown.count - 1 {
                        Rectangle().fill(BriefPalette.ruleSoft).frame(height: 1).padding(.leading, 38)
                    }
                }
            }
            if card.sessions.count > Self.maxRows {
                Rectangle().fill(BriefPalette.ruleSoft).frame(height: 1)
                Button(action: toggle) {
                    HStack(spacing: 5) {
                        Text(expanded ? "收起" : "另有 \(card.sessions.count - Self.maxRows) 份")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(BriefPalette.muted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .paperCard()
        // `--motion-bench` opens and closes it as the button does.
        .onReceive(NotificationCenter.default.publisher(for: .motionBenchCabinet)) { note in
            if note.userInfo?["id"] as? String == card.id { toggle() }
        }
        .onBriefClosed { expanded = false }
    }

    private func toggle() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) { expanded.toggle() }
    }

    private func countChip(_ text: String, _ color: Color, _ fill: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(fill))
    }
}

private struct MiniSeal: View {
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(BriefPalette.card)
            Circle().strokeBorder(color, lineWidth: 2)
            Circle().strokeBorder(BriefPalette.lightGold, lineWidth: 0.8).padding(4)
            Image(systemName: "star.fill")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
        }
        .frame(width: 30, height: 30)
    }
}

private struct CabinetRow: View {
    let session: BriefSession
    @EnvironmentObject private var model: PresidentsBriefModel
    @ObservedObject private var handoffs = HandoffManager.shared

    /// What this session has handed to Codex or Gemini.
    private var lines: [HandoffLine] {
        session.source == .claude ? handoffs.lines(for: session.conversationId) : []
    }

    var body: some View {
        let lines = lines
        VStack(alignment: .leading, spacing: 0) {
            Button { model.jump(to: session) } label: {
                HStack(alignment: .top, spacing: 10) {
                    BriefStatusDot(status: session.status)
                        .padding(.top, 3)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(session.title)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(BriefPalette.ink)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(session.cutShort ?? session.status.label) · \(BriefText.since(session.ts))")
                                .font(.system(size: 11, weight: session.status == .idle ? .medium : .bold))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        let line = session.question ?? session.summary
                        if !line.isEmpty {
                            Text(line)
                                .font(.system(size: 12))
                                .foregroundStyle(BriefPalette.body.opacity(0.85))
                                .lineSpacing(2)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 4) {
                            Image(systemName: session.source.symbol)
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("\(session.source.name) · \(session.folder)")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(BriefPalette.faint)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 11)
                .padding(.bottom, lines.isEmpty ? 11 : 5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RowButtonStyle())
            .help("\(session.jumpTitle)：\(session.title)")
            if !lines.isEmpty {
                // Each hand-off hangs under the session that made it; a click opens its timeline.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.prefix(Self.maxLines)) { line in
                        HandoffRow(line: line, session: session)
                    }
                    if lines.count > Self.maxLines {
                        Text("另有 \(lines.count - Self.maxLines) 件")
                            .font(.system(size: 11))
                            .foregroundStyle(BriefPalette.faint)
                            .padding(.leading, 15)
                            .padding(.vertical, 3)
                    }
                }
                .padding(.leading, 38)
                .padding(.trailing, 16)
                .padding(.bottom, 8)
            }
        }
    }

    private static let maxLines = 4

    private var statusColor: Color {
        switch session.status {
        case .waiting: BriefPalette.red
        case .working: BriefPalette.green
        case .idle: BriefPalette.faint
        }
    }
}

/// The brief's colour for whose move a hand-off is.
private func handoffColor(_ tone: HandoffTone) -> Color {
    switch tone {
    case .going: return BriefPalette.green
    case .agent: return BriefPalette.goldInk
    case .done: return BriefPalette.faint
    }
}

private func handoffSymbol(_ party: Handoff.Party) -> String {
    switch party {
    case .codex: return AgentKind.codex.symbol
    case .gemini: return AgentKind.gemini.symbol
    case .verify: return "checkmark.shield"
    }
}

/// └ Codex 写 内阁里藏起后台跑的会话 …… 验收中
private struct HandoffRow: View {
    let line: HandoffLine
    let session: BriefSession
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button { showing = true } label: {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                HandoffElbow()
                    .stroke(BriefPalette.faint, style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
                    .frame(width: 8, height: 7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                Image(systemName: handoffSymbol(line.to))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(BriefPalette.muted)
                Text(line.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BriefPalette.ink)
                    .fixedSize()
                Text(line.what)
                    .font(.system(size: 12))
                    .foregroundStyle(BriefPalette.body.opacity(0.85))
                    .lineLimit(1)
                Spacer(minLength: 6)
                HStack(spacing: 4) {
                    if line.tone == .done { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)) }
                    Text(line.label)
                }
                .font(.system(size: 11, weight: line.tone == .done ? .medium : .bold))
                .foregroundStyle(handoffColor(line.tone))
                .fixedSize()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(hovering || showing ? BriefPalette.hover : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onBriefClosed { hovering = false; showing = false }
        .help("看这件事的来回")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            HandoffTimeline(line: line, session: session) { showing = false }
        }
        .onAppear(perform: openIfAsked)
    }

    /// `--white-house-open-handoff <words>`: the timeline of the hand-off with those words in it
    /// is open at launch, to look at it.
    private func openIfAsked() {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--white-house-open-handoff"), index + 1 < arguments.count,
           line.what.contains(arguments[index + 1]) {
            showing = true
        }
        #endif
    }
}

/// The └ a hand-off hangs from.
private struct HandoffElbow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        return path
    }
}

/// Who did what and when, for one matter a session handed over: every round, oldest first.
private struct HandoffTimeline: View {
    let line: HandoffLine
    let session: BriefSession
    let onClose: () -> Void
    @EnvironmentObject private var model: PresidentsBriefModel

    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.dateFormat = "HH:mm"
        return format
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                DepartmentBadge(department: BriefDepartment.named(session.dept))
                Spacer(minLength: 8)
                Text(line.to == .verify ? "CLAUDE 验收" : "CLAUDE → \(line.to.name.uppercased())")
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(1.2)
                    .foregroundStyle(BriefPalette.muted)
                    .lineLimit(1)
            }
            Text(line.what)
                .font(BriefFont.serif(17, .semibold))
                .foregroundStyle(BriefPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(line.steps.enumerated()), id: \.offset) { index, step in
                    let last = index == line.steps.count - 1
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(Self.clock.string(from: step.at))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(BriefPalette.faint)
                            .frame(width: 36, alignment: .leading)
                        Circle()
                            .fill(last ? handoffColor(step.tone) : BriefPalette.rule)
                            .frame(width: 6, height: 6)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 2 }
                        Text(step.who)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(last ? BriefPalette.ink : BriefPalette.body)
                            .frame(width: 46, alignment: .leading)
                        Text(step.text)
                            .font(.system(size: 13))
                            .foregroundStyle(last ? BriefPalette.ink : BriefPalette.body)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            }
            VStack(spacing: 12) {
                Rectangle()
                    .fill(BriefPalette.rule)
                    .frame(height: 1)
                    .mask(LinearGradient(colors: [.black, .black.opacity(0.4)], startPoint: .leading, endPoint: .trailing))
                HStack(spacing: 10) {
                    Text(line.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(handoffColor(line.tone))
                        .fixedSize()
                    Text(session.title)
                        .font(.system(size: 12))
                        .foregroundStyle(BriefPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    // What it left behind: the reviewer's findings, the patch, the answer, the screenshots.
                    if FileManager.default.fileExists(atPath: line.place) {
                        Button {
                            onClose()
                            NSWorkspace.shared.open(URL(fileURLWithPath: line.place))
                        } label: {
                            Label("看记录", systemImage: "folder")
                        }
                        .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
                        .focusable(false)
                    }
                    Button {
                        onClose()
                        model.jump(to: session)
                    } label: {
                        Label(session.jumpTitle == "打开 App" ? "打开对话" : session.jumpTitle, systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
                    // The popover would ring a button as focused the moment it opens.
                    .focusable(false)
                }
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(width: 440, alignment: .topLeading)
        .background(BriefPalette.card)
    }
}

private struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowButtonBody(configuration: configuration)
    }
}

private struct RowButtonBody: View {
    let configuration: ButtonStyle.Configuration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .background(
                (configuration.isPressed ? BriefPalette.rule.opacity(0.7) : hovering ? BriefPalette.hover : Color.clear)
            )
            .overlay(alignment: .trailing) {
                Image(systemName: "arrow.up.forward")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(BriefPalette.goldInk)
                    .padding(.trailing, 6)
                    .opacity(hovering ? 1 : 0)
                    .offset(x: hovering ? 0 : -4)
            }
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.14), value: hovering)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .onHover { hovering = $0 }
            .onBriefClosed { hovering = false }
    }
}

// MARK: - Standing orders

private struct StandingOrders: View {
    let routines: [BriefRoutine]
    @EnvironmentObject private var model: PresidentsBriefModel

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 32, alignment: .top)], alignment: .leading, spacing: 0) {
            ForEach(routines) { routine in
                if let shelf = routine.shelf {
                    ReadableOrder {
                        model.reading = ReadingRequest(shelf: shelf, title: routine.title)
                    } label: { hovering in
                        row(routine, hovering: hovering)
                    }
                } else {
                    row(routine)
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paperCard()
    }

    private func row(_ routine: BriefRoutine, hovering: Bool = false) -> some View {
        HStack(spacing: 12) {
            icon(routine)
            VStack(alignment: .leading, spacing: 2) {
                Text(routine.title)
                    .font(BriefFont.serif(14, .semibold))
                    .foregroundStyle(BriefPalette.ink)
                    .lineLimit(1)
                Text(routine.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(BriefPalette.faint)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(routine.state)
                .font(.system(size: 12, weight: routine.stale ? .semibold : .regular))
                .foregroundStyle(routine.stale ? BriefPalette.red : BriefPalette.muted)
                .lineLimit(1)
                .fixedSize()
            // Every row keeps the book's place, so the states line up down the column.
            Image(systemName: "book")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? BriefPalette.goldInk : BriefPalette.faint)
                .opacity(routine.shelf == nil ? 0 : 1)
                .accessibilityHidden(routine.shelf == nil)
        }
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(BriefPalette.ruleSoft)
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private func icon(_ routine: BriefRoutine) -> some View {
        if routine.isAutoloop {
            Image(systemName: "diamond.fill")
                .font(.system(size: 11))
                .foregroundStyle(BriefPalette.gold)
                .frame(width: 20)
        } else if routine.stale {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(BriefPalette.red)
                .frame(width: 20)
        } else if routine.isDone {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(BriefPalette.green)
                .frame(width: 20)
        } else {
            Image(systemName: "clock")
                .font(.system(size: 14))
                .foregroundStyle(BriefPalette.faint)
                .frame(width: 20)
        }
    }
}

/// A standing order that writes something to read: the row opens its reading room, and its
/// book turns gold on hover.
private struct ReadableOrder<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label(hovering)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? BriefPalette.hover : .clear)
                        .padding(.horizontal, -10)
                        .padding(.vertical, 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onBriefClosed { hovering = false }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - 撤案

/// The bill's quiet 撤案 control: muted until hovered, then the seal's red.
private struct WithdrawButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                Text(L("철회", "Withdraw", "撤案"))
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(hovering ? BriefPalette.red : BriefPalette.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(hovering ? BriefPalette.redSoft : BriefPalette.well))
            .overlay(Capsule().strokeBorder(hovering ? BriefPalette.redRule : BriefPalette.rule, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onBriefClosed { hovering = false }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// 撤案 for an autoloop card: an optional reason, written onto the card by `resolve`.
private struct WithdrawReasonPopover: View {
    let title: String
    let onConfirm: (String) -> Void
    let onCancel: () -> Void
    @State private var reason = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("법안 철회", "Withdraw this bill", "撤案"))
                .font(BriefFont.serif(16, .bold))
                .foregroundStyle(BriefPalette.ink)
            Text(BriefText.short(title, 60))
                .font(.system(size: 12))
                .foregroundStyle(BriefPalette.body)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 7) {
                Image(systemName: "pencil.line")
                    .font(.system(size: 11))
                    .foregroundStyle(focused ? BriefPalette.goldInk : BriefPalette.faint)
                TextField("", text: $reason,
                          prompt: Text(L("사유 (선택) — 기본: 不再跟进", "Reason (optional) — default: 不再跟进", "理由（可不填，默认「不再跟进」）"))
                            .foregroundColor(BriefPalette.faint))
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundStyle(BriefPalette.ink)
                    .focused($focused)
                    .onSubmit(confirm)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(BriefPalette.well))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(focused ? BriefPalette.gold : BriefPalette.rule, lineWidth: focused ? 1.5 : 1))
            Text(L("agent-autoloop에 「已撤案：…」로 종결되며, 6초 안에 되돌릴 수 있습니다.",
                   "Closed in agent-autoloop as 「已撤案：…」; undo within 6 s.",
                   "会以「已撤案：…」在 agent-autoloop 结案，6 秒内可撤销。"))
                .font(.system(size: 11))
                .foregroundStyle(BriefPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L("취소", "Cancel", "取消"), action: onCancel)
                    .buttonStyle(BriefButtonStyle(kind: .quiet, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button(action: confirm) {
                    Label(L("철회", "Withdraw", "撤案"), systemImage: "xmark")
                }
                .buttonStyle(BriefButtonStyle(kind: .sign, compact: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
        .background(BriefPalette.card)
        .onAppear { focused = true }
    }

    private func confirm() {
        if !NSApp.isComposing { onConfirm(reason) }
    }
}

/// 已撤案「标题」 · 撤销: the latest 撤案's undo, at the foot of the window.
private struct WithdrawBanner: View {
    let banner: BillWithdrawals.Banner
    let onUndo: () -> Void
    let onClose: () -> Void
    @State private var drained = false
    @State private var hoveringUndo = false

    var body: some View {
        HStack(spacing: 10) {
            BriefSeal(size: 18)
            Text(L("철회됨「\(BriefText.short(banner.title, 28))」",
                   "Withdrawn「\(BriefText.short(banner.title, 28))」",
                   "已撤案「\(BriefText.short(banner.title, 28))」"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BriefPalette.ivory)
                .lineLimit(1)
            Text("·").foregroundStyle(BriefPalette.lightGold.opacity(0.7))
            Button(action: onUndo) {
                Text(L("되돌리기", "Undo", "撤销"))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(hoveringUndo ? BriefPalette.ivory : BriefPalette.lightGold)
                    .underline(hoveringUndo)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringUndo = $0 }
            .keyboardShortcut("z", modifiers: .command)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(BriefPalette.ivory.opacity(0.55))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("닫기", "Close", "关闭"))
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(Capsule().fill(BriefPalette.navy))
        // The undo window drains along the bottom edge.
        .overlay(alignment: .bottomLeading) {
            GeometryReader { geo in
                Capsule()
                    .fill(BriefPalette.gold)
                    .frame(width: drained ? 0 : max(geo.size.width - 40, 0), height: 2)
                    .offset(x: 20, y: geo.size.height - 3)
            }
            .allowsHitTesting(false)
        }
        .overlay(Capsule().strokeBorder(BriefPalette.gold, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
        .onAppear {
            withAnimation(.linear(duration: AutoloopManager.undoWindow)) { drained = true }
        }
    }
}

/// 已撤案 N: today's 撤案, with 恢复 for the sessions (and 撤销 for a card still in its window).
private struct WithdrawnLink: View {
    let count: Int
    @EnvironmentObject private var model: PresidentsBriefModel
    @ObservedObject private var store = BillWithdrawals.shared
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "tray.full")
                    .font(.system(size: 11))
                Text(L("철회됨 \(count)", "Withdrawn \(count)", "已撤案 \(count)"))
                    .underline(hovering)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(hovering ? BriefPalette.ink : BriefPalette.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onBriefClosed { hovering = false; showing = false }
        .popover(isPresented: $showing, arrowEdge: .bottom) { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("오늘 철회한 법안", "Withdrawn today", "今日已撤案"))
                .font(BriefFont.serif(15, .bold))
                .foregroundStyle(BriefPalette.ink)
                .padding(.bottom, 10)
            let records = store.today
            if records.isEmpty {
                Text(L("없음", "None", "暂无"))
                    .font(.system(size: 12))
                    .foregroundStyle(BriefPalette.muted)
            }
            ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                if index > 0 { Rectangle().fill(BriefPalette.ruleSoft).frame(height: 1) }
                row(record).padding(.vertical, 8)
            }
        }
        .padding(16)
        .frame(width: 360)
        .background(BriefPalette.card)
    }

    private func row(_ record: BillWithdrawals.Record) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(BriefPalette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail(record))
                    .font(.system(size: 11))
                    .foregroundStyle(record.state == .failed ? BriefPalette.red : BriefPalette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            switch record.kind {
            case .session:
                Button(L("복원", "Restore", "恢复")) { model.restore(record) }
                    .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
                    .help(L("법안 목록으로 되돌립니다", "Puts it back on the desk", "放回待签法案"))
            case .card:
                if record.state == .pending {
                    Button(L("되돌리기", "Undo", "撤销")) { model.undoWithdrawal(record.id) }
                        .buttonStyle(BriefButtonStyle(kind: .secondary, compact: true))
                }
            }
        }
    }

    private func detail(_ record: BillWithdrawals.Record) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let time = formatter.string(from: record.at)
        switch record.kind {
        case .session:
            return "\(time) · " + L("세션 · 노치와 브리핑에서 숨김", "Session · hidden in the notch and the brief", "会话 · 已从刘海和简报撤下")
        case .card:
            let state: String = switch record.state {
            case .pending: L("철회 중…", "Withdrawing…", "撤案中…")
            case .resolved: L("종결됨", "Closed", "已结案")
            case .failed: L("실패 — 다시 책상 위로", "Failed — back on the desk", "没撤成，已回到案头")
            case .hidden: ""
            }
            return "\(time) · autoloop · \(state)"
        }
    }
}

private struct BriefToast: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            BriefSeal(size: 18)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BriefPalette.ivory)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(BriefPalette.navy))
        .overlay(Capsule().strokeBorder(BriefPalette.gold, lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 14, y: 6)
    }
}

extension BriefBill {
    /// Its card on the desk, to scroll to: apart from its row in 夜里处理的事项, named by the bill.
    static func deskAnchor(_ id: String) -> String { "desk-\(id)" }
    var deskAnchor: String { Self.deskAnchor(id) }
}
