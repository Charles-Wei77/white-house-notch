import SwiftUI

/// Views the open panel is built from, nested in the notch's view: the Codex usage card (also
/// shown from the menu bar), the card every section of the Agents tab sits in, and the open
/// header's buttons. None of them reads the notch's own state.
extension ClangNotchContentView {
    struct CodexUsageNotchSection: View {
        let rateLimits: CodexRateLimits
        @ObservedObject private var codexManager = CodexManager.shared
        @AppStorage("usagePaceEnabled") private var paceEnabled = true
        @AppStorage("showCodexPlan") private var showPlan = true

        var body: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Codex")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.8)
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                    // "plus", "pro"… as Codex reports it with the limits.
                    if showPlan, let plan = rateLimits.planType, !plan.isEmpty {
                        PlanBadge(text: plan.prefix(1).uppercased() + plan.dropFirst(),
                                  tint: Color(red: 0.2, green: 0.5, blue: 1.0))
                    }
                    if rateLimits.limitReached {
                        // A window can sit well under 100% while a different one
                        // is what's actually blocking, so say so outright.
                        Text(L("한도 도달", "Limit reached", "已达上限"))
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.red)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.red.opacity(0.18), in: Capsule())
                    }
                    Spacer()
                    if codexManager.isRefreshingRateLimits {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                            Text(L("갱신 중", "Refreshing", "正在刷新"))
                        }
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    } else if let nextRefreshAt = codexManager.nextRateLimitRefreshAt {
                        // A spent weekly window pauses polling for days; "138:54:03" reads as
                        // nonsense, so use the same day/hour wording as the Claude card.
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let remaining = max(0, nextRefreshAt.timeIntervalSince(context.date))
                            HStack(spacing: 3) {
                                Image(systemName: "timer")
                                Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon", "马上"))
                            }
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                        }
                    }
                    Button(action: codexManager.refresh) {
                        // One symbol name, as in the Claude card: a swap under the repeatForever
                        // below loops its replace transition forever, even in the closed popover.
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                            .rotationEffect(.degrees(codexManager.isRefreshingRateLimits ? 360 : 0))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                            .animation(
                                codexManager.isRefreshingRateLimits
                                    ? .linear(duration: 1).repeatForever(autoreverses: false)
                                    : .default,
                                value: codexManager.isRefreshingRateLimits
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(codexManager.isRefreshingRateLimits)
                }
                if let primary = rateLimits.primary {
                    rateLimitRow(primary)
                }
                if let secondary = rateLimits.secondary {
                    rateLimitRow(secondary)
                }
            }
        }

        private func rateLimitRow(_ window: CodexRateLimitWindow) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: window.windowMinutes >= 1_440 ? "calendar" : "clock")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Text(windowLabel(window.windowMinutes))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Text("\(Int(window.usedPercent.rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(levelColor(window.usedPercent))
                        .contentTransition(.numericText(value: window.usedPercent))
                        .animation(.smooth, value: window.usedPercent)
                    if let resetsAt = window.resetsAt {
                        Text("• \(relativeResetText(resetsAt)) · \(resetsAt, format: .dateTime.hour().minute())")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                let length = TimeInterval(window.windowMinutes * 60)
                UsageBar(percent: window.usedPercent, color: levelColor(window.usedPercent),
                         projectedFraction: paceEnabled
                            ? UsagePace.projectedFraction(percent: window.usedPercent, resetsAt: window.resetsAt, window: length) : nil)
                if paceEnabled {
                    UsagePaceLine(percent: window.usedPercent, resetsAt: window.resetsAt, window: length)
                }
            }
        }

        private func relativeResetText(_ date: Date) -> String {
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.day, .hour, .minute]
            formatter.unitsStyle = .abbreviated
            formatter.maximumUnitCount = 2
            var calendar = Calendar.current
            calendar.locale = Locale(identifier: L("ko_KR", "en_US", "zh_CN"))
            formatter.calendar = calendar
            return formatter.string(from: max(0, date.timeIntervalSinceNow)) ?? L("0분", "0m", "0分")
        }

        private func windowLabel(_ minutes: Int) -> String {
            if minutes % 1_440 == 0 { return L("\(minutes / 1_440)일", "\(minutes / 1_440)d", "\(minutes / 1_440)天") }
            if minutes % 60 == 0 { return L("\(minutes / 60)시간", "\(minutes / 60)h", "\(minutes / 60)小时") }
            return L("\(minutes)분", "\(minutes)m", "\(minutes)分")
        }

        private func levelColor(_ percentage: Double) -> Color {
            if percentage >= 80 { return .red }
            if percentage >= 50 { return .orange }
            return .green
        }
    }

    struct NotchSection<Content: View>: View {
        let title: String?
        var rail: Color? = nil
        var onDismiss: (() -> Void)? = nil
        /// A click on the card, outside its own buttons and fields, opens what it sums up.
        var onOpen: (() -> Void)? = nil
        /// A button at the end of the title line (会话's 搜索会话).
        var accessory: AnyView? = nil
        let content: Content
        @State private var hovering = false

        init(title: String? = nil, rail: Color? = nil, onDismiss: (() -> Void)? = nil,
             onOpen: (() -> Void)? = nil, accessory: AnyView? = nil, @ViewBuilder content: () -> Content) {
            self.title = title
            self.rail = rail
            self.onDismiss = onDismiss
            self.onOpen = onOpen
            self.accessory = accessory
            self.content = content()
        }

        var body: some View {
            if let onOpen {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                card
                    .overlay(shape.strokeBorder(WhiteHouse.gold.opacity(hovering ? 0.45 : 0), lineWidth: 1))
                    .contentShape(shape)
                    // The buttons and the text field inside take their own clicks first.
                    .onTapGesture(perform: onOpen)
                    .onHover { hovering = $0 }
                    .accessibilityAction(named: Text("打开白宫"), onOpen)
            } else {
                card
            }
        }

        private var card: some View {
            VStack(alignment: .leading, spacing: 8) {
                if let title {
                    HStack(spacing: 0) {
                        // Small tracked label, the way cyclop/Sapphire head their cards.
                        // White House: section heads in serif small caps, in gold.
                        Text(title)
                            .font(WhiteHouse.serif(10.5, weight: .semibold))
                            .tracking(0.8)
                            .foregroundColor(WhiteHouse.gold.opacity(0.9))
                            .lineLimit(1)
                        if let accessory {
                            Spacer(minLength: 0)
                            accessory
                        }
                        if let onDismiss {
                            Spacer(minLength: 0)
                            Button(action: onDismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10))
                                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(L("닫기", "Dismiss", "忽略"))
                            .padding(.vertical, -5)
                        }
                    }
                }

                content
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .notchCard(rail: rail)
        }
    }

    /// The gold seal and 白宫, beside the header's round buttons.
    struct WhiteHouseBriefButton: View {
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                HStack(spacing: 4) {
                    WhiteHouseSeal(size: 13)
                    Text("白宫")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(WhiteHouse.lightGold)
                }
                .padding(.leading, 3)
                .padding(.trailing, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(NotchPalette.ink.opacity(hovering ? 0.16 : 0.08)))
                .overlay(Capsule().strokeBorder(WhiteHouse.gold.opacity(hovering ? 0.7 : 0.35), lineWidth: 0.75))
                .contentShape(Capsule())
            }
            .buttonStyle(NotchPressButtonStyle())
            .onHover { hovering = $0 }
            .fixedSize()
        }
    }

    struct NotchControlButton: View {
        let systemName: String
        var tint: Color? = nil
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            // Padding and circle live inside the label so the whole circle is clickable.
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tint ?? NotchPalette.ink.opacity(0.75))
                    .padding(6)
                    .background(Circle().fill(NotchPalette.ink.opacity(hovering ? 0.16 : 0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(NotchPressButtonStyle())
            .onHover { hovering = $0 }
        }
    }
}
