import SwiftUI

/// The agent's logo at wing size: Claude and Antigravity in their own colours, Codex tinted white.
private struct AgentIcon: View {
    let agent: AgentKind

    var body: some View {
        Group {
            switch agent {
            case .claude: Image("ClaudeIcon").resizable()
            case .codex: Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
            case .gemini: Image("GeminiIcon").resizable()
            }
        }
        .frame(width: 13, height: 13)
    }
}

struct DropdownButton: View {
    let title: String
    let tint: Color
    var filled = false
    /// The enlarged 질문 드롭다운 draws everything this much bigger.
    var scale: CGFloat = 1
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundColor(filled ? .black : tint)
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 5 * scale)
                .background(Capsule().fill(filled ? tint.opacity(hovering ? 1 : 0.9) : NotchPalette.ink.opacity(hovering ? 0.16 : 0.09)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// 닫기 알약: a dropdown's X. The first click closes nothing; it opens leftward into a
/// capsule with two choices. 창만 닫기 lands where the X was, so clicking twice in place
/// still just folds the dropdown. Moving the cursor off the capsule folds it back into the X.
/// The X takes the caller's foreground colour.
struct DismissPill: View {
    @Binding var expanded: Bool
    /// The enlarged 질문 드롭다운 draws everything this much bigger.
    var scale: CGFloat = 1
    /// 창만 닫기: folds the dropdown, the notice stays.
    let onCollapse: () -> Void
    /// 알림도 지우기: drops the notice as well.
    let onClear: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .trailing) {
            if expanded {
                HStack(spacing: 0) {
                    DismissPillOption(title: L("알림도 지우기", "Clear notice too", "连通知一起清除"), scale: scale, action: onClear)
                        .help(L("알림도 지웁니다 — 다시 뜨지 않습니다", "Clears the notice too — it won't come back", "连通知一起清除 — 不会再出现"))
                    Rectangle()
                        .fill(NotchPalette.ink.opacity(0.14))
                        .frame(width: 1, height: 12 * scale)
                    DismissPillOption(title: L("창만 닫기", "Close only", "只关闭"), scale: scale, action: onCollapse)
                        .help(L("알림 접기 — 질문 대기는 유지됩니다", "Collapse — the question stays pending", "收起 — 问题仍在等待"))
                }
                .background(NotchPalette.ink.opacity(0.09))
                .clipShape(Capsule())
                // Leaving the capsule without choosing puts the X back.
                .onHover { inside in
                    guard !inside else { return }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { expanded = false }
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { expanded = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10 * scale))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("닫기", "Dismiss", "忽略"))
                .transition(.opacity)
            }
        }
    }
}

/// One half of the open 닫기 알약. At the usual size it is as tall as the X's frame, so
/// the header keeps its height.
private struct DismissPillOption: View {
    let title: String
    let scale: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .fixedSize()
                .padding(.horizontal, 9 * scale)
                .frame(height: 22 * scale)
                .background(NotchPalette.ink.opacity(hovering ? 0.08 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Where the bottom of the 권한 드롭다운's opened text sits in its scroll box.
private struct PermissionEndKey: PreferenceKey {
    static let space = "permissionText"
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

/// 권한 드롭다운: one tool approval at a time, oldest first, with the time left before the
/// request goes back to the agent's own dialog.
struct PermissionDropdownView: View {
    let item: PermissionRequestItem
    let position: Int
    let total: Int
    let accent: Color
    /// Where the agent's own prompt shows: its terminal, or a GUI app.
    var inTerminal = true
    /// 전체 보기 was pressed: the whole text shows, and 허용 works once it is read to the end.
    var expanded = false
    var onExpand: () -> Void = {}
    let onClose: () -> Void
    let onDecide: (PermissionRequestCenter.Decision) -> Void
    @State private var timeLeft: CGFloat = 1
    @State private var seenEnd = false
    /// 설정 -> 보안 can let a flagged or unread command through for someone who knows the risk.
    @ObservedObject private var settings = AppSettings.shared

    /// Shorter under the risk banner, so the dropdown stays under `maximumPeekHeight`.
    private var expandedHeight: CGFloat { item.risks.isEmpty ? 150 : 90 }
    private var text: PermissionText { item.text }
    private var blockedByRisk: Bool { !item.risks.isEmpty && !settings.permissionAllowFlagged }
    private var action: PermissionText.Action {
        if item.isAskedByTheApp { return .handBack }
        return text.action(blockedByRisk: blockedByRisk, allowUnread: settings.permissionAllowUnread,
                           expanded: expanded, seenEnd: seenEnd)
    }
    private var handBackTitle: String {
        inTerminal ? L("터미널에서", "In terminal", "在终端处理") : L("앱에서", "In app", "在应用中处理")
    }
    private static let warning = Color(red: 1, green: 0.42, blue: 0.36)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: item.agent)
                Text(L("Permission", "Permission", "权限请求"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(item.projectName)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if total > 1 {
                    Text("\(position)/\(total)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .frame(width: 26, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("닫기", "Close", "关闭"))
                .help(L("원래 앱에서 결정", "Close without deciding. Review in the original app.", "关闭，交回原应用处理，不允许也不拒绝"))
                .layoutPriority(1)
            }
            .popIn()

            if !item.risks.isEmpty { riskBanner }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.isAskedByTheApp ? L("화면 조작", "Control the screen", "操控屏幕") : item.toolName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(accent)
                    Spacer(minLength: 0)
                    // Why it asks: the session's permission mode, when the hook says.
                    if let mode = item.mode {
                        Text(PermissionModeName.label(mode))
                            .font(.system(size: 10))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                if !text.full.isEmpty { detailText }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchPalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .popIn(delay: 0.035)

            HStack(spacing: 8) {
                if action != .handBack {
                    Button { onDecide(.terminal) } label: {
                        Label(handBackTitle, systemImage: inTerminal ? "terminal" : "macwindow")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(0.7))
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                if !item.isAskedByTheApp {
                    DropdownButton(title: L("거부", "Deny", "拒绝"), tint: NotchPalette.ink.opacity(0.85)) { onDecide(.deny) }
                }
                switch action {
                case .review:
                    DropdownButton(title: L("전체 보기", "Show all", "查看全文"), tint: accent, filled: true, action: onExpand)
                case .scroll:
                    Text(L("끝까지 읽기 ↓", "Read to end ↓", "请滑到底部 ↓"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                case .handBack:
                    DropdownButton(title: handBackTitle, tint: accent, filled: true) { onDecide(.terminal) }
                case .allow:
                    DropdownButton(title: L("허용", "Allow", "允许"), tint: accent, filled: true) {
                        if action == .allow { onDecide(.allow) }
                    }
                    // Lights up as the card starts to take clicks (`clickAfterALook`).
                    .newHighlight(cornerRadius: 12, delay: 0.7)
                }
            }
            .popIn(delay: 0.07)

            // Drains over the wait; empty means the agent asks in its own prompt instead.
            Capsule()
                .fill(accent.opacity(0.55))
                .frame(height: 2)
                .scaleEffect(x: timeLeft, anchor: .leading)
                .onAppear {
                    let remaining = max(0, PermissionRequestCenter.waitLimit - Date().timeIntervalSince(item.receivedAt))
                    timeLeft = remaining / PermissionRequestCenter.waitLimit
                    withAnimation(.linear(duration: remaining)) { timeLeft = 0 }
                }
        }
        .padding(.top, 10)
    }

    /// Why this one can't be allowed here, in plain words.
    private var riskBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(item.risks, id: \.self) { risk in
                Label(risk.reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Self.warning)
            }
            if !settings.permissionAllowFlagged {
                Text(L("원래 앱에서 확인해 주세요.", "Review this request in the original app.", "这条请求需要在原应用中确认。"))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .popIn(delay: 0.02)
    }

    @ViewBuilder
    private var detailText: some View {
        let font = Font.system(size: 11, design: .monospaced)
        let ink = NotchPalette.ink.opacity(0.88)
        if text.isWhole {
            // No line limit: wrapping grows the box instead of hiding anything.
            Text(text.lines.joined(separator: "\n"))
                .font(font)
                .foregroundColor(ink)
                .fixedSize(horizontal: false, vertical: true)
        } else if expanded && !text.isTooLong {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(text.lines.enumerated()), id: \.offset) { number, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(number + 1)")
                                .foregroundColor(NotchPalette.ink.opacity(0.35))
                                .frame(width: 24, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .foregroundColor(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(font)
                    }
                    // Its bottom inside the box means the last line has been seen.
                    Color.clear.frame(height: 1)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: PermissionEndKey.self,
                                                   value: proxy.frame(in: .named(PermissionEndKey.space)).maxY)
                        })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Clear of the scroller, which lay over the last letters of a full line.
                .padding(.trailing, 12)
            }
            .scrollIndicators(.visible)
            .coordinateSpace(name: PermissionEndKey.space)
            .frame(height: expandedHeight)
            .onPreferenceChange(PermissionEndKey.self) { bottom in
                if bottom <= expandedHeight + 1 { seenEnd = true }
            }
        } else {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(text.preview.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(font)
                        .foregroundColor(ink)
                        .lineLimit(1)
                }
                if text.isTooLong {
                    Text(L("… 너무 길어 원래 앱에서 확인해 주세요", "… Too long to allow here · review it in the original app", "… 内容过长，请在原应用中确认"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .padding(.top, 2)
                } else if action == .review {
                    Text(L("… 전체를 읽은 뒤 허용", "… Read the full request before allowing", "… 看完全文后可允许"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                } else {
                    Button(action: onExpand) {
                        Text(L("… \(text.lines.count > 1 ? "\(text.lines.count)줄" : "\(text.full.count)자") · 전체 보기",
                               "… \(text.lines.count > 1 ? "\(text.lines.count) lines" : "\(text.full.count) chars") · Show all", "… \(text.lines.count > 1 ? "\(text.lines.count) 行" : "\(text.full.count) 字") · 显示全部"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(accent)
                            .padding(.top, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// The buttons of a next-step box, wherever it shows: side by side, or one to a line when they
/// say what each leads to. Plain labels until `onPick` is set, when the notch can answer the box.
struct NextStepOptions: View {
    let options: [AgentInputOption]
    let accent: Color
    let onPick: ((AgentInputOption) -> Void)?
    /// The answer on its way to Claude: its button is filled, and none takes a click.
    var sending: String? = nil

    static func standInRows(_ options: [AgentInputOption]) -> Bool { options.contains { !$0.description.isEmpty } }

    var body: some View {
        if Self.standInRows(options) {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    button(option, shape: RoundedRectangle(cornerRadius: 8, style: .continuous)) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            label(option)
                            Text(option.description)
                                .font(.system(size: 10.5))
                                .foregroundColor(NotchPalette.ink.opacity(0.7))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        } else {
            BriefFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    button(option, shape: Capsule()) { label(option) }
                }
            }
        }
    }

    private func label(_ option: AgentInputOption) -> some View {
        Text(option.label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(onPick == nil ? NotchPalette.ink.opacity(0.7) : accent)
            .lineLimit(1)
            .fixedSize()
    }

    private func button(_ option: AgentInputOption, shape: some InsettableShape, @ViewBuilder face: () -> some View) -> some View {
        let picked = sending == option.message
        return Button { onPick?(option) } label: {
            face()
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(shape.fill(onPick == nil ? .clear : accent.opacity(picked ? 0.34 : 0.14)))
                .overlay(shape.strokeBorder(onPick == nil ? NotchPalette.ink.opacity(0.18) : accent.opacity(picked ? 1 : 0.55)))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(onPick == nil)
        .allowsHitTesting(sending == nil)
        .opacity(sending == nil || picked ? 1 : 0.45)
    }
}

/// 다음 단계 드롭다운: the Claude desktop app's next-step box, drawn like the 권한 드롭다운.
/// Without `onPick` its buttons only show what can be answered in the app.
struct WrapUpDropdownView: View {
    let request: ClaudeInputRequest
    let projectName: String
    let accent: Color
    let openTitle: String
    let onOpen: () -> Void
    /// The 닫기 알약: whether it is open, its 창만 닫기 and its 알림도 지우기.
    @Binding var dismissOpen: Bool
    let onDismiss: () -> Void
    let onClear: () -> Void
    /// 撤案 inside its undo window: the box shows as a 撤销 strip.
    let withdrawn: Bool
    let onWithdraw: () -> Void
    let onUndoWithdraw: () -> Void
    /// Set while the session's next-step hook waits on the notch (설정 › 실험 기능): the
    /// buttons can be pressed, and the pick goes to Claude.
    var onPick: ((AgentInputOption) -> Void)? = nil
    /// Set together with `onPick`: a line of the user's own goes to Claude instead of a button.
    var onReply: ((String) -> Void)? = nil
    /// The answer on its way to Claude (`PermissionRequestCenter.nextStepsOnTheWay`).
    var sending: String? = nil
    /// Why the last one didn't go in.
    var note: String? = nil

    private var question: AgentInputQuestion? { request.questions.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentIcon(agent: .claude)
                Text(L("Next step", "Next step", "下一步"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(projectName)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 0)
                DismissPill(expanded: $dismissOpen, onCollapse: onDismiss, onClear: onClear)
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
            }
            .popIn()

            if withdrawn {
                WithdrawnStrip(title: question?.question ?? "", onUndo: onUndoWithdraw)
                    .transition(.blurFade(radius: 4).combined(with: .opacity))
            } else {
                boxBody
                    .transition(.opacity)
            }
        }
        .animation(notchOpenSpring, value: withdrawn)
        .padding(.top, 10)
    }

    private var boxBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if let recap = request.recap, !recap.isEmpty {
                    Text(recap)
                        .font(.system(size: 11))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                        .lineLimit(3)
                }
                Text(question?.question ?? "")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.92))
                    .lineLimit(3)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NotchPalette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .popIn(delay: 0.035)

            let options = question?.options ?? []
            let inRows = NextStepOptions.standInRows(options)
            if inRows {
                NextStepOptions(options: options, accent: accent, onPick: onPick, sending: sending)
                    .popIn(delay: 0.07)
            }
            HStack(alignment: inRows ? .center : .top, spacing: 6) {
                if inRows {
                    Spacer(minLength: 0)
                } else {
                    NextStepOptions(options: options, accent: accent, onPick: onPick, sending: sending)
                }
                // Always there: it needs no hook, unlike the buttons beside it.
                WithdrawChip(help: L("철회 — 더 이상 진행하지 않음, Claude에는 아무것도 보내지 않습니다 (6초 안에 되돌리기)",
                                     "Withdraw — no longer needed; nothing is sent to Claude (undo within 6 s)",
                                     "撤案 — 不再跟进，不会给 Claude 发消息（6 秒内可撤销）"),
                             action: onWithdraw)
                // Filled as in the 완료 드롭다운, unless the buttons beside it are the ones to press.
                DropdownButton(title: openTitle, tint: accent, filled: onPick == nil, action: onOpen)
                    .newHighlight(cornerRadius: 12, delay: 0.25)
            }
            .popIn(delay: 0.07)

            if let onReply {
                NextStepReplyField(requestId: request.id, sending: sending != nil, onSend: onReply)
                    .popIn(delay: 0.1)
            }
            // Last, so the buttons stay where they are for another press.
            if let note { DeliveryNoteLine(note: note) }
        }
    }
}

/// `PermissionRequestCenter.deliveryNote` on show: gone once it has been there for a few seconds.
struct DeliveryNoteLine: View {
    let note: String

    var body: some View {
        Label(note, systemImage: "info.circle")
            .font(.system(size: 10.5))
            .foregroundStyle(WhiteHouse.gold)
            .fixedSize(horizontal: false, vertical: true)
            .task(id: note) {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled { PermissionRequestCenter.shared.noteWasSeen(note) }
            }
    }
}

/// What was begun on a card in the notch and hasn't gone out, by the card's id. The view that holds it
/// goes when a permission request comes down over the card or the notch folds.
@MainActor enum Unsent {
    static var lines: [String: String] = [:]
    static var picks: [String: [Int: Set<Int>]] = [:]
}

/// 回复…: a line of the user's own for an answerable next-step box, sent like a button's pick
/// (Return or 发送). Drawn like the 待签法案's 批示 field; a click into it makes the panel key
/// (`NotchPanel.acceptsTextInput`). What is typed stays with its box: the dropdown folds when the
/// user opens the box's conversation, and the words are in the open panel's card then.
struct NextStepReplyField: View {
    private let requestId: String
    /// The answer, this line or a button's, is on its way to Claude.
    private let sending: Bool
    private let onSend: (String) -> Void
    @State private var draft: String

    init(requestId: String, sending: Bool, onSend: @escaping (String) -> Void) {
        self.requestId = requestId
        self.sending = sending
        self.onSend = onSend
        _draft = State(initialValue: Unsent.lines[requestId] ?? "")
    }

    private var isEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            TextField("", text: $draft, prompt: Text(sending ? "正在送到 Claude…" : "回复…")
                .foregroundColor(WhiteHouse.ivory.opacity(sending ? 0.7 : 0.35)))
                .textFieldStyle(.plain)
                .font(.system(size: 11))
                .foregroundColor(WhiteHouse.ivory)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(NotchPalette.ink.opacity(0.07), in: Capsule())
                .overlay(Capsule().strokeBorder(WhiteHouse.gold.opacity(0.3), lineWidth: 1))
                .onSubmit(send)
            DropdownButton(title: "发送", tint: WhiteHouse.lightGold, action: send)
                .opacity(isEmpty ? 0.45 : 1)
        }
        .allowsHitTesting(!sending)
        // A set height, as for the 批示 row: measured off screen the field comes out shorter
        // than it draws.
        .frame(height: 26)
        .onChange(of: draft) { Unsent.lines[requestId] = draft.isEmpty ? nil : draft }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !NSApp.isComposing else { return }
        onSend(text)
        draft = ""
    }
}

/// 완료 드롭다운: what a turn that is over leaves to the user (没收尾, a closing question), and the
/// way back to its terminal or app. A turn that is simply done never comes down (`AttentionRule`).
struct DoneDropdownView: View {
    let agent: AgentKind
    let projectName: String
    let turn: CompletedTurn
    let accent: Color
    var openTitle = L("터미널 열기", "Open terminal", "打开终端")
    let onOpen: () -> Void

    private var elapsedText: String? {
        guard let elapsed = turn.elapsed, elapsed >= 1 else { return nil }
        let seconds = Int(elapsed.rounded())
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                // The closed notch's message box, drawn large: it stays there once this folds.
                AttentionSign(tally: AttentionTally(waiting: 1), place: .card)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(L("응답 대기", "Waiting for you", "等你回应"))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(NotchPalette.ink)
                        AgentIcon(agent: agent)
                        Text(projectName)
                            .font(.system(size: 11))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let elapsedText {
                            Text(elapsedText)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundColor(NotchPalette.ink.opacity(0.55))
                        }
                    }
                    Text(turn.leftOpen ?? "")
                        .font(.system(size: 12))
                        .foregroundColor(NotchPalette.ink.opacity(0.88))
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .popIn()

            HStack {
                Spacer(minLength: 0)
                DropdownButton(title: openTitle, tint: accent, filled: true, action: onOpen)
                    .newHighlight(cornerRadius: 12, delay: 0.25)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(turn.id)
    }
}

// MARK: - 待签法案 (agent-autoloop cards)

/// One autoloop card: the bill's title and text, then what can be done with it — 签署 one of
/// its options (the recommended one filled in gold), 批示 with a line of your own, or 已阅 for
/// a notice. Used by the 待签法案 dropdown and by the Agents tab's autoloop section.
struct BillCardContent: View {
    let card: AutoloopCard
    var receipt: AutoloopManager.Receipt?
    /// The dropdown shows more of the text; the Agents tab keeps rows short.
    var textLines = 5
    let onSign: (Int) -> Void
    let onAnnotate: (String) -> Void
    let onAcknowledge: () -> Void
    /// 撤案 inside its undo window: the card shows as a 撤销 strip.
    var withdrawal: AutoloopManager.PendingWithdrawal? = nil
    /// 撤案 / 撤销; nil hides the control.
    var onWithdraw: (() -> Void)? = nil
    var onUndoWithdraw: (() -> Void)? = nil
    /// A decision on record that bears on this card: its 定过 line.
    var precedent: DecisionRecord.Precedent? = nil
    /// A plan's steps are opened out (看计划); the summary alone shows otherwise.
    var planOpen = false
    var onTogglePlan: (() -> Void)? = nil
    /// 以后都这样, offered right after an option is signed; nil when the choice can't be kept.
    var onRemember: (() -> Void)? = nil
    @State private var draft = ""

    private var sending: Bool { receipt == .sending }
    private var draftKey: String { "bill-\(card.id)" }

    var body: some View {
        Group {
            if withdrawal != nil {
                WithdrawnStrip(title: card.title, onUndo: onUndoWithdraw)
                    .transition(.blurFade(radius: 4).combined(with: .opacity))
            } else {
                cardBody
                    .transition(.opacity)
            }
        }
        .animation(notchOpenSpring, value: withdrawal)
        .onAppear { draft = Unsent.lines[draftKey] ?? "" }
        .onChange(of: draft) { Unsent.lines[draftKey] = draft.isEmpty ? nil : draft }
        // It stays in the field until the hub has it: one that failed is there to send again.
        .onChange(of: receipt) { _, receipt in
            switch receipt {
            case .done, .signed: draft = ""
            case .sending, .failed, nil: break
            }
        }
    }

    /// The quiet 撤案 control at the start of the action row; 暂缓 (the dropdown's X) is apart.
    @ViewBuilder
    private var withdrawButton: some View {
        if let onWithdraw {
            WithdrawChip(action: onWithdraw)
        }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.title)
                    .font(WhiteHouse.serif(13))
                    .foregroundColor(WhiteHouse.ivory)
                    .fixedSize(horizontal: false, vertical: true)
                if let plan = card.plan {
                    planView(plan)
                        .padding(.top, 2)
                } else if !card.body.isEmpty {
                    Text(card.body)
                        .font(.system(size: 11))
                        .foregroundColor(WhiteHouse.ivory.opacity(0.78))
                        .lineLimit(textLines)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let precedent {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("定过")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(WhiteHouse.ivory.opacity(0.5))
                        Text(precedent.text)
                            .font(.system(size: 11))
                            .foregroundColor(WhiteHouse.ivory.opacity(0.9))
                            .lineLimit(2)
                        Spacer(minLength: 6)
                        if let date = precedent.date {
                            Text(date)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundColor(WhiteHouse.ivory.opacity(0.45))
                        }
                    }
                    .padding(.top, 3)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WhiteHouse.navy.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(WhiteHouse.gold.opacity(0.35), lineWidth: 1))
            .popIn(delay: 0.035)

            if case .done(let message) = receipt {
                Label(message, systemImage: "checkmark.seal.fill")
                    .font(WhiteHouse.serif(12))
                    .foregroundColor(WhiteHouse.lightGold)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .transition(.blurFade(radius: 4).combined(with: .scale(scale: 0.9, anchor: .trailing)))
            } else if case .signed(let choice, let remembered) = receipt {
                // Signed: what was chosen and, for a few seconds, the way to keep it for next time.
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Label(remembered ? "已记下，以后都这样" : "已签署：\(choice)", systemImage: "checkmark.seal.fill")
                        .font(WhiteHouse.serif(12))
                        .foregroundColor(WhiteHouse.lightGold)
                        .lineLimit(1)
                    if !remembered, let onRemember {
                        // It comes where 签署 was.
                        DropdownButton(title: "以后都这样", tint: WhiteHouse.lightGold, action: onRemember)
                            .clicksAfterALook(card.id)
                    }
                }
                .frame(height: 26)
                .transition(.blurFade(radius: 4).combined(with: .opacity))
            } else {
                actions
                    .opacity(sending ? 0.45 : 1)
                    .allowsHitTesting(!sending)
                    .popIn(delay: 0.07)
                if case .failed(let message) = receipt {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(WhiteHouse.brightRed)
                        .lineLimit(2)
                }
            }
        }
        .animation(notchOpenSpring, value: receipt)
    }

    @ViewBuilder
    private var actions: some View {
        if card.isAsk {
            VStack(alignment: .trailing, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        optionButtons
                    }
                    VStack(alignment: .trailing, spacing: 5) { optionButtons }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                HStack(spacing: 6) {
                    withdrawButton
                    TextField("", text: $draft, prompt: Text(card.plan == nil ? "写一句批示…" : "改一改…").foregroundColor(WhiteHouse.ivory.opacity(0.35)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundColor(WhiteHouse.ivory)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(NotchPalette.ink.opacity(0.07), in: Capsule())
                        .overlay(Capsule().strokeBorder(WhiteHouse.gold.opacity(0.3), lineWidth: 1))
                        .onSubmit(submitDraft)
                    DropdownButton(title: "批示", tint: WhiteHouse.lightGold, action: submitDraft)
                        .opacity(draft.trimmingCharacters(in: .whitespaces).isEmpty ? 0.45 : 1)
                }
                // A set height: measured off screen (`peekHeight`), the text field came out
                // shorter than it draws and the dropdown cut the row off.
                .frame(height: 26)
            }
        } else if card.isNotice {
            HStack {
                withdrawButton
                Spacer(minLength: 0)
                DropdownButton(title: "已阅", tint: WhiteHouse.gold, filled: true, action: onAcknowledge)
            }
        }
    }

    @ViewBuilder
    private var optionButtons: some View {
        ForEach(Array(card.choices.enumerated()), id: \.offset) { index, option in
            if card.plan != nil {
                // A plan is the agent's own: its go-ahead is the main button, with no 推荐 on it.
                DropdownButton(title: option, tint: index == 0 ? WhiteHouse.gold : WhiteHouse.lightGold,
                               filled: index == 0) { onSign(index + 1) }
            } else {
                let recommended = card.recommends(index)
                DropdownButton(title: "签署：\(option)" + (recommended ? " ★" : ""),
                               tint: recommended ? WhiteHouse.gold : WhiteHouse.lightGold,
                               filled: recommended) { onSign(index + 1) }
                    .help(recommended ? "推荐" : "")
                    .newHighlight(cornerRadius: 12, delay: 0.25, active: recommended)
            }
        }
    }

    /// The notch is narrow: a plan shows as its one-line summary, and 看计划 opens the steps.
    private func planView(_ plan: PlanCard) -> some View {
        let numbers: CGFloat = plan.steps.count > 9 ? 16 : 10
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(plan.summary)
                    .font(.system(size: 11))
                    .foregroundColor(WhiteHouse.ivory.opacity(0.78))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if let onTogglePlan {
                    Button(action: onTogglePlan) {
                        HStack(spacing: 3) {
                            Text(planOpen ? "收起" : "看计划")
                            Image(systemName: planOpen ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold))
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(WhiteHouse.lightGold.opacity(0.85))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            if planOpen {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(index + 1)")
                                .font(WhiteHouse.serif(11, weight: .bold))
                                .foregroundColor(WhiteHouse.lightGold)
                                .frame(width: numbers, alignment: .leading)
                            Text(step.what)
                                .font(.system(size: 11))
                                .foregroundColor(WhiteHouse.ivory.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            if let place = step.place {
                                Text(place)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(WhiteHouse.ivory.opacity(0.45))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    if !plan.untouched.isEmpty {
                        Text("不动：" + plan.untouched.joined(separator: "、"))
                            .font(.system(size: 10.5))
                            .foregroundColor(WhiteHouse.ivory.opacity(0.55))
                            .padding(.leading, numbers + 6)
                    }
                }
            }
        }
    }

    private func submitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !NSApp.isComposing else { return }
        onAnnotate(text)
    }
}

/// 已撤案「标题」 · 撤销, in the place of what was withdrawn until the undo window passes.
struct WithdrawnStrip: View {
    let title: String
    let onUndo: (() -> Void)?

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "xmark.seal")
                .font(.system(size: 12))
                .foregroundColor(WhiteHouse.lightGold.opacity(0.8))
            Text(L("철회됨「\(title)」", "Withdrawn「\(title)」", "已撤案「\(title)」"))
                .font(WhiteHouse.serif(12, weight: .medium))
                .foregroundColor(WhiteHouse.ivory.opacity(0.8))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let onUndo {
                DropdownButton(title: L("되돌리기", "Undo", "撤销"), tint: WhiteHouse.lightGold, action: onUndo)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WhiteHouse.navy.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(WhiteHouse.gold.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
    }
}

/// 撤案 in the notch: a small muted capsule, red on hover; 撤销 stays possible for the undo
/// window. On a bill it withdraws with the default result (已撤案：不再跟进).
struct WithdrawChip: View {
    var help = L("철회 — 더 이상 진행하지 않음, 카드를 종결합니다 (6초 안에 되돌리기)",
                 "Withdraw — no longer needed; closes the card (undo within 6 s)",
                 "撤案 — 不再跟进，结案这张卡片（6 秒内可撤销）")
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                Text(L("철회", "Withdraw", "撤案"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundColor(hovering ? WhiteHouse.brightRed : WhiteHouse.ivory.opacity(0.5))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(NotchPalette.ink.opacity(hovering ? 0.12 : 0.05)))
            .overlay(Capsule().strokeBorder(hovering ? WhiteHouse.red.opacity(0.8) : WhiteHouse.ivory.opacity(0.15), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .fixedSize()
    }
}

/// 打开对话 on a bill: shows the conversation that sent it in the Claude app. The bill stays
/// up, to be signed after reading. It takes no height of its own: it can come in after the
/// dropdown was measured.
struct OpenOriginChip: View {
    let link: URL
    @State private var hovering = false

    var body: some View {
        Button { SessionAppLauncher.open(.claude, at: link) } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 9, weight: .semibold))
                Text(L("대화 열기", "Open chat", "打开对话"))
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundColor(WhiteHouse.lightGold.opacity(hovering ? 1 : 0.8))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(NotchPalette.ink.opacity(hovering ? 0.16 : 0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .fixedSize()
        .padding(.vertical, -5)
    }
}

/// 待签法案 dropdown: an ask card from agent-autoloop drops the notch the way a Claude
/// permission request does. 暂缓 (the X) folds it; the card stays in the Agents tab.
struct BillDropdownView: View {
    let card: AutoloopCard
    let position: Int
    let total: Int
    var receipt: AutoloopManager.Receipt?
    var withdrawal: AutoloopManager.PendingWithdrawal? = nil
    var origin: URL? = nil
    let onSign: (Int) -> Void
    let onAnnotate: (String) -> Void
    let onDefer: () -> Void
    var onWithdraw: (() -> Void)? = nil
    var onUndoWithdraw: (() -> Void)? = nil
    var precedent: DecisionRecord.Precedent? = nil
    var planOpen = false
    var onTogglePlan: (() -> Void)? = nil
    var onRemember: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                WhiteHouseSeal(size: 15, urgent: true)
                Text(card.plan == nil ? "待签法案" : "计划")
                    .font(WhiteHouse.serif(13, weight: .bold))
                    .foregroundColor(WhiteHouse.lightGold)
                if let rule = card.rule, !rule.isEmpty {
                    Text(rule)
                        .font(.system(size: 11))
                        .foregroundColor(WhiteHouse.ivory.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let origin { OpenOriginChip(link: origin) }
                if total > 1 {
                    Text("\(position)/\(total)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(WhiteHouse.ivory.opacity(0.55))
                }
                Button(action: onDefer) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(WhiteHouse.ivory.opacity(0.6))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("보류 — 접기, 법안은 Agents 탭에 남습니다 (철회와 다름)",
                        "Defer — folds it; the bill stays in the Agents tab (not a withdrawal)",
                        "暂缓 — 收起，法案留在 Agent 页（不是撤案）"))
                .padding(.vertical, -5)
            }
            .popIn()

            BillCardContent(card: card, receipt: receipt, textLines: 6,
                            onSign: onSign, onAnnotate: onAnnotate, onAcknowledge: {},
                            withdrawal: withdrawal, onWithdraw: onWithdraw, onUndoWithdraw: onUndoWithdraw,
                            precedent: precedent, planOpen: planOpen, onTogglePlan: onTogglePlan, onRemember: onRemember)
        }
        .padding(.top, 10)
        .id(card.id)
    }
}
