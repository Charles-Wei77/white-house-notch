import SwiftUI
import Combine
import AppKit

enum NotchMode: String, CaseIterable, Identifiable {
    case ai, clipboard, volume, sidecar, keyboardLock, battery, speed

    var id: String { rawValue }

    /// The widest this tab opens; `ClangNotchContentView.openPanelSize` narrows it to its content.
    var expandedSize: CGSize { CGSize(width: openNotchMaxWidth, height: openNotchSize.height) }

    /// 탐색 메뉴와 설정에서 표시하는 이름.
    var label: String {
        switch self {
        case .ai:           return L("Agents", "Agents", "Agent")
        case .clipboard:    return L("Clipboard", "Clipboard", "剪贴板")
        case .volume:       return L("Volume", "Volume", "音量")
        case .sidecar:      return "Sidecar"
        case .keyboardLock: return L("Keyboard", "Keyboard", "键盘")
        case .battery:      return L("Battery", "Battery", "电量")
        case .speed:        return L("Speed", "Speed", "网速")
        }
    }

    /// 저장은 rawValue 쉼표 나열. 저장값에 없는 케이스(나중에 추가된 탭)는 뒤에 붙인다.
    static func order(from stored: String) -> [NotchMode] {
        let saved = stored.split(separator: ",").compactMap { NotchMode(rawValue: String($0)) }
        return saved + allCases.filter { !saved.contains($0) }
    }

}

/// The notch: closed (the wings beside the camera housing), peeking (a dropdown under it) or
/// open (the panel). This file has its state, `body` and the modifier chains that follow the
/// managers. The rest of the type is in the `ClangNotchContentView+….swift` files beside it:
/// ClosedHeader (the wings) and ClosedJelly (how they come and go), Dropdowns and Questions
/// (what comes down), AgentOverview, AgentsTab, Components and PanelSize (the open panel),
/// SessionNavigation (going to a session's app).
struct ClangNotchContentView: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @StateObject var notchVM = NotchViewModel()
    @StateObject var settings = AppSettings.shared
    @StateObject private var appearance = NotchAppearance.shared
    @StateObject var claudeCodeManager = ClaudeCodeManager.shared
    @StateObject var codexManager = CodexManager.shared
    @StateObject var geminiManager = GeminiManager.shared
    // Not observed: only the tabs they are handed to read what these publish, and a copy
    // or a change in the sounding apps would otherwise redraw the whole notch.
    private let clipboardManager = ClipboardManager.shared
    private let audioMixer = AudioMixerManager.shared
    private let sidecarManager = SidecarManager.shared
    @StateObject var keyboardLockManager = KeyboardLockManager.shared
    @StateObject var batteryManager = BatteryManager.shared
    @StateObject var tetherMonitor = TetherPlaceMonitor.shared
    @StateObject var nowPlayingMonitor = NowPlayingMonitor.shared
    @StateObject var speedTest = SpeedTestManager.shared
    /// Which closed wing the cursor rests on (`wingFade`).
    @ObservedObject var ui = UICoordinator.shared
    @State var expandedMode: NotchMode = .ai
    @State private var hoverTask: Task<Void, Never>?
    @State private var isMenuTracking = false
    @State private var showStartupGlow = false
    @State private var startupGlowTask: Task<Void, Never>?
    @State var showQuestionNotice = false
    /// The 질문 드롭다운 grown with its 확대 버튼 (Claude questions only).
    @State var questionExpanded = false
    /// The 닫기 알약 of the 질문 드롭다운 or 다음 단계 드롭다운 is open. Cleared as a dropdown
    /// comes in, not as one goes, so the one folding away keeps showing its capsule.
    @State var questionDismissOpen = false
    @State var codexInputRequest: CodexInputRequest?
    @State var claudeInputRequest: ClaudeInputRequest?
    /// The agent whose question came while a line was being typed on the card that is down
    /// (`cardIsTypedIn`): its turn is once the keyboard has left.
    @State var cameWhileTyping: AgentKind?
    /// The Claude question the open list has on top (`claudeCardOnTop`).
    @State var listedClaudeQuestion: String?
    /// A turn (any agent's) that just finished normally; the closed wings show Done for 3s.
    @State var doneFlash: DoneFlash?
    @State var doneFlashTask: Task<Void, Never>?
    /// Bumped when a working session reaches the hard hat (아이콘 모자), to redraw the wing.
    @State var hatClock = 0
    @StateObject var permissionCenter = PermissionRequestCenter.shared
    @StateObject var attention = AttentionGate.shared
    @StateObject var unseen = UnseenFinishes.shared
    /// The rows a badge of the 요약 줄 points out (`pointOut`).
    @State var pointedOut: PointedOutRows?
    @State var showPermissionNotice = false
    /// White House: agent-autoloop's open cards. An ask card drops the 待签法案 dropdown.
    @StateObject var autoloop = AutoloopManager.shared
    /// Only whether 搜索会话 is open: its typing lives in `SessionsCard`.
    @StateObject var sessionSearch = SessionSearchModel.shared
    @StateObject var withdrawals = BillWithdrawals.shared
    @State var showBillNotice = false
    /// The bill on screen, kept so the dropdown still shows it while folding away.
    @State var shownBill: AutoloopCard?
    /// A permission request or a 待签法案 holds the dropdown: both wait on a decision.
    var showDecisionNotice: Bool { showPermissionNotice || showBillNotice }
    /// A `foldPeek` whose clear hasn't run yet; the after-close look leaves the notch to it.
    @State var foldingPeek = false
    /// The request on screen, kept so the dropdown still shows it while folding away.
    @State var shownPermission: PermissionRequestItem?
    /// The request whose 전체 보기 was pressed.
    @State var expandedPermission: UUID?
    /// `cardDown`, once it has been down for `clickAfterALook`.
    @State private var cardLookedAt: String?
    /// The session the 세션 화면 shows, opened from a 세션 줄.
    @State var sessionDetail: SessionDetailTarget?
    /// The page that was open when the pointer left the panel: back within ten seconds, it is
    /// there again. Closed any other way, the panel opens on the list.
    @State private var leftPage: (page: SessionDetailTarget, at: Date)?
    @State private var launchedAt = Date()
    /// The open header's 요약 줄 as drawn (it is `fixedSize`), for `openPanelSize`.
    @State var overviewWidth: CGFloat = 230
    /// The Agents tab's scroll content as laid out (sections and their padding), for
    /// `openPanelSize`'s height. Nil until the tab has been on screen once.
    @State var aiContentHeight: CGFloat?
    /// The tab chips' row as drawn, for the same.
    @State var modeSwitcherHeight: CGFloat = 32
    @State var doneNotice: DoneNotice?
    /// The 미디어 드롭다운 attached to the notch (설정 -> 기능 -> 지금 재생 -> 노치에 붙음): the
    /// lowest dropdown, shown only into a closed notch, folding like the 완료 드롭다운.
    @State var mediaNotice: NowPlaying?
    @State var mediaNoticeTask: Task<Void, Never>?
    @State var mediaNoticeUntil: Date?
    /// The cursor is on the notch: the attached player's close button shows only then.
    @State var notchHovered = false
    /// A click into the 回复… or 批示 field made the panel key; typing goes to the notch.
    @State private var notchPanelKey = false
    /// While the cursor is on the attached player with 碰到展开: whether it rests on the camera
    /// itself, which opens the notch as it always does (the player's body holds it instead).
    @State var housingWatch: Task<Void, Never>?
    @State var doneNoticeTask: Task<Void, Never>?
    /// Until when the card has its set time, unless the user came to it with the pointer: one that was
    /// there when it came down and then left hasn't read it.
    @State var doneNoticeUntil: Date?
    /// Finishes that came while another dropdown held the notch, each session's latest, in the
    /// order they came. Each comes down in its turn; one that waited past `doneNoticeKeep`, or
    /// that nothing waits on by then, is skipped (its row still says what it came to).
    @State var pendingDoneNotices: [DoneNotice] = []
    static let doneNoticeKeep: TimeInterval = 600
    @State var showSpeedNotice = false
    @State var speedPeekTask: Task<Void, Never>?
    @State var speedDismissTask: Task<Void, Never>?
    @State var tetherPlaceName: String?
    @State var tetherNoticeTask: Task<Void, Never>?
    @State var closedJellyScaleX: CGFloat = 1
    @State var closedJellyScaleY: CGFloat = 1
    @State var closedJellyContentOpacity: Double = 1
    @State var showClosedJellyRipple = false
    @State var closedJellyTask: Task<Void, Never>?
    @State var showClosedJellyDismiss = false
    @State var closedJellyDismissTask: Task<Void, Never>?
    @State var closedDisplayedLabel = ""
    @State var pendingClosedLabel: String?
    @State var closedLabelTransitionTask: Task<Void, Never>?
    /// False while the surface resizes between states; the glow waits for it.
    @State private var isGlowSettled = true
    @State private var glowSettleTask: Task<Void, Never>?
    /// Whether the current resize started from the closed notch.
    @State private var glowExpandsFromClosed = false

    var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86)
    }
    /// How the notch changes size in place; coming out and folding away it moves in `NotchShell`.
    /// The open panel re-fitting itself, to another tab or to what its tab now shows, moves on
    /// the curve the content inside changes on. On the opening spring it was still swinging a
    /// point or two wider and narrower for 0.3 s after the content had landed, and every point
    /// re-wrapped the text in it (recorded 2026-12-13: the picture moved until 590 ms).
    private var resizeAnimation: Animation {
        // Closed, only the wings change it, and their content moves on this curve.
        if notchVM.notchState == .closed { return closedWingResizeAnimation }
        if reduceMotion { return .interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0) }
        return notchVM.notchState == .open ? modeSwitchAnimation : notchOpenSpring
    }

    private var modeContentTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .blurFade(radius: 6).combined(with: .scale(scale: 0.985, anchor: .top))
    }

    // White House: the startup sweep is gold trim.
    private let startupGlowColor = WhiteHouse.gold
    private let startupBrightColor = WhiteHouse.lightGold
    /// Anything waiting on a signature (permission, question, 待签法案) glows deep red with a
    /// gold sweep; working agents keep their own colours.
    private let signatureGlowColor = WhiteHouse.red
    private let signatureBrightColor = WhiteHouse.lightGold
    private let errorGlowColor = Color(red: 0.9, green: 0.2, blue: 0.2)
    let errorBrightColor = Color(red: 1.0, green: 0.3, blue: 0.3)
    let claudeGlowColor = Color(red: 0.9, green: 0.4, blue: 0.1)
    private let claudeBrightColor = Color(red: 1.0, green: 0.55, blue: 0.2)
    // Raised to Claude-level luminance: the darker blue left the sweeping border
    // looking grainy and sluggish against the black notch.
    let codexGlowColor = Color(red: 0.2, green: 0.5, blue: 1.0)
    private let codexBrightColor = Color(red: 0.5, green: 0.75, blue: 1.0)
    // The closed wing's GPT icon glow keeps the original Codex blue.
    let codexIndicatorColor = Color(red: 0.1, green: 0.3, blue: 0.7)
    // Apple Pay's confirmation blue (dark-mode system blue).
    let doneBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    struct DoneFlash: Equatable {
        let id = UUID()
        let source: AgentKind
        /// The finished turn; tapping the Done wing goes to its session.
        var turn: CompletedTurn?
    }

    struct DoneNotice: Equatable {
        let source: AgentKind
        let turn: CompletedTurn
        let projectName: String
        let at = Date()
        /// For the gate (`observeWaiting`).
        var id: String { turn.id.uuidString }
    }

    private var isExpanded: Bool {
        notchVM.notchState == .open || notchVM.notchState == .peeking
    }

    /// 설정 › 노치 › 노치 색, for the whole notch, closed wings included.
    var theme: NotchTheme { appearance.theme(settings) }

    private var notchScheme: ColorScheme { theme.scheme }

    private var topCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.top : cornerRadiusInsets.closed.top
    }

    private var bottomCornerRadius: CGFloat {
        isExpanded ? cornerRadiusInsets.opened.bottom : cornerRadiusInsets.closed.bottom
    }

    /// Determines if Claude Code has real activity (not just grace period)
    var claudeHasRealActivity: Bool {
        settings.showSourceClaudeCode && (claudeCodeManager.state.isActive
            || claudeCodeManager.sessionStates.values.contains { $0.isActive })
    }

    /// The grace period too. Switched off, Claude is still followed, unlike the other two.
    var claudeHasActivity: Bool {
        settings.showSourceClaudeCode && claudeCodeManager.hasAnySessionActivity
    }

    /// Determines if Codex has real activity (not just grace period)
    var codexHasRealActivity: Bool {
        settings.showSourceCodex && (codexManager.state.isActive
            || codexManager.sessionStates.values.contains { $0.isActive })
    }

    var geminiHasRealActivity: Bool {
        settings.showSourceGemini && geminiManager.workingCount > 0
    }

    func glow(of agent: AgentKind) -> (glow: Color, bright: Color) {
        switch agent {
        case .claude: (claudeGlowColor, claudeBrightColor)
        case .codex: (codexGlowColor, codexBrightColor)
        case .gemini: (NotchPalette.antigravity, NotchPalette.antigravityBright)
        }
    }

    /// The two agents whose colours share the glow while several work, left wing's first, as
    /// the wings draw them. All three: Codex and Claude; Antigravity shows as the small icon.
    var sharedGlow: (first: AgentKind, second: AgentKind)? {
        switch (claudeHasRealActivity, codexHasRealActivity, geminiHasRealActivity) {
        case (true, true, _): (.codex, .claude)
        case (true, false, true): (.gemini, .claude)
        case (false, true, true): (.codex, .gemini)
        default: nil
        }
    }

    /// The agent the glow speaks for on its own; its grace period counts once no other works.
    var glowAgent: AgentKind {
        if claudeHasRealActivity { return .claude }
        if codexHasRealActivity { return .codex }
        if geminiHasRealActivity { return .gemini }
        if claudeHasActivity { return .claude }
        if settings.showSourceCodex && codexManager.hasAnySessionActivity { return .codex }
        if settings.showSourceGemini && geminiManager.hasAnySessionActivity { return .gemini }
        return .claude
    }

    /// Any AI source currently active.
    private var anyAIActive: Bool {
        claudeHasActivity
            || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
            || (settings.showSourceGemini && geminiManager.hasAnySessionActivity)
    }

    /// Real work state used for the one-shot closed-notch entrance. Retained idle
    /// sessions do not retrigger it, and tool changes keep the current panel steady.
    private var hasLiveAgentActivity: Bool {
        claudeHasRealActivity || codexHasRealActivity || geminiHasRealActivity
    }

    private var hasClipboard: Bool {
        settings.enableClipboardHistory
    }

    private var hasVolume: Bool { settings.enableAudioMixer }

    private var hasSidecar: Bool { settings.enableSidecar }

    private var hasBattery: Bool { settings.enableBattery }

    private var hasSpeedTest: Bool { settings.enableSpeedTest }

    /// 열린 헤더는 요약 줄과 헤더 버튼이 물리 노치 아래에 한 줄 더 들어가야 한다.
    private var headerHeight: CGFloat {
        notchVM.notchState == .open ? notchVM.closedNotchSize.height + openHeaderHeight : notchVM.closedNotchSize.height
    }

    /// 설정에서 지정한 순서대로, 지금 쓸 수 있는 탭만. 탭이 보이는지는 설정 › 기능의 스위치
    /// 하나로만 정한다(2026-11-12: 노치 › 탭의 체크박스와 둘이서 엇갈려 없앰).
    var visibleModes: [NotchMode] {
        NotchMode.order(from: settings.notchModeOrder).filter(isAvailable)
    }

    /// 고른 탭이 숨겨지거나 사라졌으면 남은 첫 탭으로 넘어간다.
    var activeMode: NotchMode {
        visibleModes.contains(expandedMode) ? expandedMode : (visibleModes.first ?? .ai)
    }

    private func isAvailable(_ mode: NotchMode) -> Bool {
        switch mode {
        case .ai:           return true
        case .clipboard:    return hasClipboard
        case .volume:       return hasVolume
        case .sidecar:      return hasSidecar
        case .keyboardLock: return hasKeyboardLock
        case .battery:      return hasBattery
        case .speed:        return hasSpeedTest
        }
    }

    /// Also true while actually locked, even if the setting was turned off mid-lock —
    /// the unlock control must never disappear while the keyboard is still blocked.
    private var hasKeyboardLock: Bool { settings.enableKeyboardLock || keyboardLockManager.isLocked }

    /// A collapse from the panel keeps the surface black until it lands on the physical notch,
    /// then drops it in one frame — it already sits under the camera housing, so no exit effect.
    private var notchBackground: Color {
        notchActive || notchVM.isSettlingClosed ? theme.surface ?? .black : .clear
    }

    /// Whether to draw the notch chrome at all. When fully idle (no AI, not
    /// expanded) the notch is invisible — no black bar under the physical notch.
    private var baseNotchActive: Bool {
        notchVM.notchState != .closed || closedNotchShows
    }

    private var notchActive: Bool {
        baseNotchActive || showClosedJellyDismiss
    }

    /// `baseNotchActive` once the notch is closed: whether a collapse lands on anything.
    private var closedNotchShows: Bool {
        anyAIActive
            || keyboardLockManager.isLocked
            || tetherMonitor.activePlaceName != nil
            || batteryManager.closedNotchLowBattery != nil
            || doneFlash != nil
            || nowPlayingMonitor.isShowing
            || !closedTally.isEmpty
    }

    /// Activity-glow border condition (extracted to keep the body type-checkable).
    private var shouldShowActivityGlow: Bool {
        // Also traces the open panel's and the dropdown's outline while an agent works.
        guard doneFlash == nil else { return false }
        // A question or permission dropdown glows even though the asking session sits idle waiting.
        if notchVM.notchState == .peeking && (showQuestionNotice || showDecisionNotice) { return true }
        // The 완료 드롭다운 glows only for work still really going on: the finished session's
        // activity grace period lit it and then cut it off mid-dropdown.
        if notchVM.notchState == .peeking && doneNotice != nil {
            return hasLiveAgentActivity
        }
        return anyAIActive
    }

    /// Opening from closed, the tethering glow is the same closed-sweep view it already was,
    /// so it resizes with the surface and needs no hiding — the warning never blinks out.
    /// A startup or error glow drawn while closed means the tethering glow is new: hide it.
    private var tetherGlowGrowsWithSurface: Bool {
        glowExpandsFromClosed && notchVM.notchState != .closed
            && tetherMonitor.activePlaceName != nil
            && !showStartupGlow
    }

    /// Glow border overlay (extracted from the body modifier chain for type-check speed).
    @ViewBuilder
    private var glowOverlay: some View {
        ZStack {
            if showStartupGlow && notchVM.notchState == .closed {
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: startupGlowColor, brightColor: startupBrightColor, wingFade: wingFade)
            } else if tetherMonitor.activePlaceName != nil {
                // Tethering at a saved place: the glow sweeps red, agents working or not.
                // Opening from closed, it keeps the closed sweep until the surface settles.
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: errorGlowColor, brightColor: errorBrightColor,
                                tracesOutline: notchVM.notchState != .closed
                                    && (isGlowSettled || !glowExpandsFromClosed),
                                wingFade: wingFade)
            } else if shouldShowActivityGlow {
                let shared = (showQuestionNotice || showDecisionNotice) && notchVM.notchState == .peeking ? nil : sharedGlow
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                glowColor: shared.map { glow(of: $0.first).glow } ?? currentGlowColor,
                                brightColor: shared.map { glow(of: $0.first).bright } ?? currentBrightColor,
                                secondaryGlowColor: shared.map { glow(of: $0.second).glow },
                                secondaryBrightColor: shared.map { glow(of: $0.second).bright },
                                tracesOutline: notchVM.notchState != .closed,
                                wingFade: wingFade)
            }

            if showClosedJellyRipple && notchVM.notchState == .closed {
                ClosedNotchJellyRipple(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    // Music springing the wings out on a quiet notch ripples in the artwork's
                    // colour, not the agents' (it came out Claude orange, user 2026-11-12).
                    glowColor: !hasLiveAgentActivity && nowPlayingMonitor.isShowing
                        ? Color(nsColor: nowPlayingMonitor.nowPlaying?.accent ?? .white)
                        : currentBrightColor
                )
                // Past its edges too, where the ripple spreads.
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }

            if notchVM.notchState == .closed && !closedDisplayedLabel.isEmpty {
                ClosedNotchToolTransitionWipe(
                    trigger: closedDisplayedLabel,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    glowColor: sharedGlow.map { glow(of: $0.first).bright } ?? currentBrightColor,
                    secondaryGlowColor: sharedGlow.map { glow(of: $0.second).bright }
                )
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }
        }
    }

    /// Keyboard-lock indicator — amber, the app's "something is held" tone.
    let lockedTint = Color(red: 1.0, green: 0.78, blue: 0.3)

    /// Cursor enter(true)/exit(false) over the notch, from the coordinator's monitor.
    private var cursorHoverPublisher: AnyPublisher<Bool, Never> {
        let enter = NotificationCenter.default.publisher(for: .notchCursorEntered).map { _ in true }
        let exit = NotificationCenter.default.publisher(for: .notchCursorExited).map { _ in false }
        return enter.merge(with: exit).eraseToAnyPublisher()
    }

    /// Determines which glow color to use based on active source
    private var currentGlowColor: Color {
        if (showDecisionNotice || showQuestionNotice) && notchVM.notchState == .peeking {
            return signatureGlowColor
        }
        return glow(of: glowAgent).glow
    }

    /// Determines which bright color to use based on active source
    private var currentBrightColor: Color {
        if (showDecisionNotice || showQuestionNotice) && notchVM.notchState == .peeking {
            return signatureBrightColor
        }
        return glow(of: glowAgent).bright
    }

    /// Visible notch outline for the current state; the closed body is one header tall.
    private var notchSurfaceSize: CGSize {
        CGSize(width: notchVM.notchSize.width,
               height: isExpanded ? notchVM.notchSize.height : notchVM.closedNotchSize.height)
    }

    /// With no wings the closed surface is the bare notch, and `NotchShape` sets its sides
    /// `topCornerRadius` in from the frame — 4pt inside the camera housing, so the startup
    /// glow traced a line inside the notch. Widen the glow by both flares so its sides land
    /// just outside the housing. With wings the sides are out in the menu bar anyway.
    private var glowSurfaceWidth: CGFloat {
        guard notchVM.notchState == .closed,
              notchVM.notchSize.width <= notchVM.closedNotchSize.width + 0.5 else { return notchSurfaceSize.width }
        return notchVM.closedNotchSize.width + topCornerRadius * 2
    }

    private var notchVisual: some View {
        notchBody
            .padding(.horizontal, isExpanded ? expandedNotchInset : cornerRadiusInsets.closed.bottom)
            .padding(.bottom, isExpanded ? 12 : 0)
            // Keep one centred frame identity through closed, peek, and open states.
            // Conditional insertion here made the open header lay out from one side first.
            .frame(width: notchVM.notchSize.width,
                   height: isExpanded ? notchVM.notchSize.height : nil, alignment: .top)
            .overlay(alignment: .bottomTrailing) {
                if showsQuestionResizeHandle {
                    CornerResizeHandle(cornerRadius: cornerRadiusInsets.opened.bottom) { toggleQuestionExpanded() }
                        // In the surface's own corner: its sides sit the top corner radius in.
                        .padding(.trailing, cornerRadiusInsets.opened.top)
                        .help(questionExpanded ? L("작게", "Smaller", "缩小") : L("크게", "Larger", "放大"))
                        .transition(.opacity)
                }
            }
            .contentShape(
                NotchShape(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius
                )
            )
            // The window is click-through except over the notch, so the coordinator's
            // cursor monitor drives hover (SwiftUI's own .onHover can't fire reliably).
            .onReceive(cursorHoverPublisher) { hovering in
                handleHover(hovering)
            }
            .onTapGesture {
                // A click opens the notch; with 点击展开 (설정 › 노치 › 펼치는 방법) only a click
                // does. Don't close when tapping empty space while open — a near-miss on a button
                // shouldn't dismiss the notch (closing is handled by the cursor leaving the
                // notch region).
                if notchVM.notchState == .closed {
                    if showsDone, let doneFlash, let turn = doneFlash.turn {
                        // What has just finished, read here first, as from the message box.
                        showSessionDetail(SessionDetailTarget(agent: doneFlash.source, sessionId: turn.sessionId))
                        return
                    }
                    openSelectedMode()
                } else if notchVM.notchState == .peeking, !showDecisionNotice, !showQuestionNotice, !cardIsNew,
                          doneNotice != nil || !settings.notchOpensOnHover {
                    // Resting on the 완료 드롭다운 holds it to read it, a click opens the notch on
                    // its session's page, where the whole reply is. With 点击展开 a click opens the
                    // notch from the other dropdowns that wait for no answer too (正在播放, the speed
                    // test, the hotspot), which 碰到展开 opens by resting on them. The 완료 and
                    // 正在播放 ones go; the others stay, as they did when resting opened it.
                    let finished = doneNotice
                    doneNoticeTask?.cancel()
                    doneNotice = nil
                    mediaNoticeTask?.cancel()
                    mediaNotice = nil
                    if let finished {
                        showSessionDetail(SessionDetailTarget(agent: finished.source, sessionId: finished.turn.sessionId))
                    } else {
                        openSelectedMode()
                    }
                }
            }
            // The mask, glow and jelly scale sit on a fixed-width container, and only the
            // shapes inside them resize. With those effects on the resizing frame itself,
            // its content was drawn relative to the frame's moving left edge: opening slid
            // everything ~65pt sideways and the right side trailed in last.
            .frame(width: windowSize.width, alignment: .top)
            .background(alignment: .top) {
                // Both layers stay mounted so their frame animates in step with the mask.
                // Swapping views on close inserted the closed background at its final size
                // while the mask was still shrinking, and its square corners showed.
                ZStack {
                    notchBackground
                    // A chosen colour is flat everywhere; only the original dark look has
                    // the open notch's black-to-slate fade.
                    if theme.surface == nil {
                        // White House: black at the camera, easing into navy.
                        LinearGradient(colors: [.black, WhiteHouse.navy], startPoint: .top, endPoint: .bottom)
                            .opacity(notchVM.notchState == .open ? 1 : 0)
                    }
                    // Gold trim around the open panel and dropdowns (half of it is masked off,
                    // leaving a hairline just inside the edge).
                    NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius)
                        .stroke(WhiteHouse.gold.opacity(0.55), lineWidth: 1.6)
                        // While the CA outline moves (`NotchShell`), it draws the trim.
                        .opacity(isExpanded && !notchVM.shellActive ? 1 : 0)
                }
                .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            .mask(alignment: .top) {
                // The animation sits on the mask alone: on the whole notch it would also take over
                // a dropdown coming down while the cursor rests on a wing.
                WingFadeMask(fade: wingFade)
                    .animation(WingFade.animation, value: wingFade)
                    .clipShape(NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius))
                    .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            // With the surface it hangs from, so it takes the closed notch's jelly scale too.
            .overlay(alignment: .top) {
                if settings.wingOpenHint {
                    WingOpenHint(notchHeight: notchVM.closedNotchSize.height, shown: !wingFade.isSolid,
                                 surface: theme.surface ?? .black)
                }
            }
            .overlay(alignment: .top) {
                glowOverlay
                    .frame(width: glowSurfaceWidth, height: notchSurfaceSize.height)
                    // Switching state swaps the glow for a new view that appears at its
                    // final size, ahead of the still-resizing surface; fade it in after.
                    .opacity((isGlowSettled || tetherGlowGrowsWithSurface) && !notchVM.shellActive ? 1 : 0)
                    // Back once the CA outline (`NotchShell`) has settled, fading in as it did.
                    .animation(.easeIn(duration: 0.2), value: notchVM.shellActive)
            }
            .modifier(IdleLandingFade(height: notchSurfaceSize.height,
                                      closedHeight: notchVM.closedNotchSize.height,
                                      isLanding: notchVM.isSettlingClosed && !baseNotchActive))
            .onChange(of: notchVM.notchState) { oldState, newState in
                // Dropdown <-> open panel keeps the same outline-tracing glow, which resizes
                // with the surface; hiding it there only blinked it out for half a second.
                guard (oldState == .closed) != (newState == .closed) else { return }
                glowSettleTask?.cancel()
                var hide = Transaction(animation: nil)
                hide.disablesAnimations = true
                withTransaction(hide) {
                    isGlowSettled = false
                    glowExpandsFromClosed = oldState == .closed
                }
                // A collapse lands when its own curve ends; waiting the open spring's 450ms
                // there left the closed notch without its glow for a moment.
                let wait = newState == .closed ? notchVM.closeDuration : 0.45
                glowSettleTask = Task {
                    // The open spring is still settling at 300ms; a glow drawn then rides the bounce.
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeIn(duration: 0.2)) { isGlowSettled = true }
                }
            }
            // Presentation-only deformation: layout and the panel's click-through
            // region stay fixed while the closed surface grows out from the camera.
            .scaleEffect(
                x: closedJellyScaleX,
                y: closedJellyScaleY,
                anchor: .top
            )
    }

    private var notchChangesA: some View {
        notchVisual
                .onChange(of: notchVM.notchState) { _, newState in
                    if newState != .closed {
                        resetClosedJellyReveal()
                    }
                    // Opening goes back to the tabs' size (a 세션 화면 left it wider), unless it
                    // opened on such a page.
                    if newState == .open {
                        notchVM.resizeOpen(to: shownPanelSize)
                    }
                    updateInteractiveRegion()
                }
                .onChange(of: notchVM.notchSize) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.wingStepAside) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.showSourceCodex) { _, enabled in
                    codexManager.setTrackingEnabled(enabled)
                }
                .onChange(of: settings.showSourceGemini) { _, enabled in
                    geminiManager.setTrackingEnabled(enabled)
                }
    }

    private var layoutChanges: some View {
        notchChangesA
            // The mixer looks up audio processes often only while its tab is on screen.
            .onChange(of: notchVM.notchState == .open && activeMode == .volume, initial: true) { _, visible in
                audioMixer.setTabVisible(visible)
            }
            .onChange(of: activeMode) { _, mode in
                // The 세션 화면 is the Agents tab's, which may just have been turned to for it.
                let page = mode == .ai ? sessionDetail : nil
                sessionDetail = page
                notchVM.resizeOpen(to: page.map(sessionPageSize) ?? openPanelSize(for: mode))
            }
            .onChange(of: unseen.rows) { old, rows in
                let shown = isOpenOnScreen ? sessionDetail?.sessionId : nil
                // One an error stopped has no reply whose end could ring. Those from before this
                // launch come back with their marks and stay quiet.
                for (id, row) in rows where row.end.failed && id != shown && old[id]?.end != row.end && row.end.at > launchedAt {
                    NotchSounds.playAttention(for: id)
                }
                // Its turn ended with its 세션 화면 open right here.
                guard let shown, rows[shown] != nil else { return }
                unseen.see([shown], "its page is open in the notch")
            }
            // Sessions, titles, the 요약 줄 or a page's next step changed what the panel needs: re-fit
            // it, with the same spring as everything else the open notch resizes with.
            .onChange(of: shownPanelSize) { _, size in
                guard notchVM.notchState == .open else { return }
                notchVM.resizeOpen(to: size)
            }
            .onChange(of: permissionCenter.queue) { _, queue in
                handlePermissionQueue(queue)
            }
            .onChange(of: autoloop.billQueue) { _, queue in
                handleBillQueue(queue)
            }
            // A receipt (sending, failed) changes the bill's height: re-fit while it shows.
            .onChange(of: autoloop.receipts) { _, _ in
                if showBillNotice, !showPermissionNotice, !autoloop.billQueue.isEmpty {
                    handleBillQueue(autoloop.billQueue)
                }
            }
            // ...and so does 撤案, which turns the card into its short 撤销 strip and back.
            .onChange(of: autoloop.withdrawing) { _, _ in
                if showBillNotice, !showPermissionNotice, !autoloop.billQueue.isEmpty {
                    handleBillQueue(autoloop.billQueue)
                }
            }
            // ...and a plan opened out or folded, or a 定过 line found for the card.
            .onChange(of: autoloop.openPlans) { _, _ in refitBill() }
            .onChange(of: autoloop.precedents) { _, _ in refitBill() }
            .onChange(of: hasField, initial: true) { _, has in NotchPanel.acceptsTextInput = has }
            // Answer buttons and Send are taller than the read-only list: re-fit.
            .onChange(of: [permissionCenter.answerableQuestionSessions, permissionCenter.answeredQuestions]) { _, _ in
                if showQuestionNotice, !showDecisionNotice, let request = claudeInputRequest {
                    triggerClaudeInputNotice(request)
                }
            }
            // ...and a Codex question whose way in came up or went away.
            .onChange(of: codexManager.answerRoutes) { _, _ in
                if showQuestionNotice, !showDecisionNotice, let request = codexInputRequest {
                    triggerCodexInputNotice(request)
                }
            }
            // ...and so is a next-step box with its 回复… row, and one more line says why an answer
            // didn't go in.
            .onChange(of: permissionCenter.openNextSteps) { _, _ in refitNextStep() }
            .onChange(of: permissionCenter.deliveryNote) { _, _ in refitNextStep() }
            // ...and one whose 撤案 turns it into its short 撤销 strip and back.
            .onChange(of: withdrawals.undoable) { _, _ in refitNextStep() }
            .onChange(of: notchVM.notchState) { _, state in
                // A request that came while the panel was open, a question it had nowhere on show, or a
                // Done that waited its turn drops in once the notch closes. Waits out the close
                // animation, like the speed notice, so the two don't fight; a fold still under way
                // checks on its own.
                if state == .closed {
                    sessionDetail = nil
                    sessionSearch.leftWords = nil
                }
                guard state == .closed else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard notchVM.notchState == .closed, !foldingPeek,
                          !permissionCenter.queue.isEmpty || !autoloop.billQueue.isEmpty
                            || showQuestionNotice || !pendingDoneNotices.isEmpty else { return }
                    restorePeek()
                }
            }
    }

    private var decoratedNotch: some View {
        VStack(spacing: 0) {
            layoutChanges
                .onChange(of: hasLiveAgentActivity) { wasActive, isActive in
                    if !wasActive && isActive {
                        cancelClosedJellyDismiss()
                        triggerClosedJellyReveal()
                    } else if !isActive {
                        resetClosedJellyReveal()
                    }
                }
                // Music starting on a quiet notch springs out like the agents' wings do,
                // instead of the surface popping up at full size.
                .onChange(of: nowPlayingMonitor.isShowing) { wasShowing, isShowing in
                    guard !wasShowing, isShowing, !hasLiveAgentActivity, tetherMonitor.activePlaceName == nil else { return }
                    cancelClosedJellyDismiss()
                    triggerClosedJellyReveal()
                }
                .onChange(of: claudeCodeManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceClaudeCode else { return }
                    handleCompletedTurn(turn, .claude)
                }
                .onChange(of: codexManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceCodex else { return }
                    handleCompletedTurn(turn, .codex)
                }
                .onChange(of: geminiManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceGemini else { return }
                    handleCompletedTurn(turn, .gemini)
                }
                .onChange(of: baseNotchActive) { wasActive, isActive in
                    // A collapse from the panel lands on the notch and clears there instead.
                    if wasActive && !isActive && !notchVM.isSettlingClosed {
                        triggerClosedJellyDismiss()
                    } else if isActive {
                        cancelClosedJellyDismiss()
                    }
                }
                .onChange(of: notchVM.isSettlingClosed) { _, settling in
                    // A collapse that landed on an idle notch skipped the dismiss above, so its
                    // wide layout would make the next entrance grow the black surface behind
                    // an already-full-size glow. Reset it now, while the surface is clear.
                    guard !settling else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !baseNotchActive, notchVM.notchState == .closed {
                            notchVM.resetClosedPresentationAfterDismiss()
                        }
                    }
                }
                // Every waiting question goes past the gate first; the dropdown follows only the
                // ones it lets through (`noticeClaudeRequests`, `noticeCodexRequests`). A finish
                // that is down or waits its turn is watched there too.
                .onChange(of: claudeCodeManager.pendingInputRequests, initial: true) { _, _ in observeWaiting() }
                .onChange(of: settings.showSourceClaudeCode) { _, _ in observeWaiting() }
                .onChange(of: codexManager.pendingInputRequests, initial: true) { _, _ in observeWaiting() }
                .onChange(of: [doneNotice].compactMap(\.self) + pendingDoneNotices) { _, _ in observeWaiting() }
                .onChange(of: attention.seen) { _, seen in handleOpenedConversation(seen) }
                .onChange(of: noticeClaudeRequests, initial: true) { old, requests in
                    handleClaudeQuestions(old: old, requests)
                }
                .onChange(of: noticeCodexRequests, initial: true) { old, requests in
                    handleCodexQuestions(old: old, requests)
                }
                .onChange(of: notchVM.notchState) { _, newState in
                    handleSpeedNotchState(newState)
                    if newState != .peeking { dismissTetherNotice() }
                }
                .onChange(of: speedTest.phase) { _, newPhase in
                    handleSpeedPhase(newPhase)
                }
                .onChange(of: tetherMonitor.alert) { _, alert in
                    if let alert { triggerTetherNotice(alert.placeName) }
                }
                .shadow(
                    color: isExpanded ? .black.opacity(0.6) : .clear,
                    radius: 8
                )
                .animation(resizeAnimation, value: notchVM.notchSize)
        }
    }

    var body: some View {
        decoratedNotch
        .padding(.bottom, isExpanded ? 8 : closedNotchGlowPadding)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .overlay(alignment: .top) {
            ClipboardOrbView(surfaceWidth: notchVM.notchSize.width, surfaceHeight: notchVM.closedNotchSize.height,
                             fromSurface: (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0 || baseNotchActive,
                             enabled: notchVM.notchState == .closed && ui.isVisible,
                             showsCopies: settings.clipboardOrb && settings.enableClipboardHistory,
                             direction: settings.clipboardOrbDirection,
                             style: settings.clipboardOrbStyle,
                             holdSeconds: settings.foldSecondsCopy)
        }
        .compositingGroup()
        .environment(\.colorScheme, notchScheme)
        .preferredColorScheme(notchScheme)
        // ⌘1–⌘7 pick the nth visible tab, but only while open: the tap that supplies them
        // is created on open and torn down on close, so nothing is intercepted otherwise.
        .onChange(of: isOpenOnScreen) { _, open in NotchTabShortcuts.shared.setActive(open) }
        // Hidden, for a full-screen app or Mission Control: folded as when the pointer leaves, and the
        // keyboard back to the app in front. Left open unseen it took Esc and ⌘1–⌘7 from that app and
        // counted a session's page as read. With something typed it stays, for when it is back.
        .onChange(of: ui.isVisible) { _, visible in
            guard !visible else { return notchBackOnScreen() }
            let typed = notchFieldHasDraft
            NotchPanel.giveKeyboardBack()
            if notchVM.notchState == .open, !typed { foldBehindPointer() }
        }
        .onChange(of: notchVM.notchState) { _, state in
            AirPodsDropdown.shared.notchState = state
            AirPodsDropdown.media.notchState = state
            // 배경 따라: catches a wallpaper changed since the last look.
            if state != .closed { appearance.refreshWallpaper() }
            // Folded away while a 批示 or 回复… field had the keyboard: back to the app in front,
            // as Esc gives it, or the typing would go to a notch no one can see.
            if state == .closed { NotchPanel.giveKeyboardBack() }
        }
        // Esc closes what the notch shows, but only while the user is on it: the open panel, a
        // dropdown under the cursor, or a notch field typed in. Otherwise the tap isn't there
        // and Esc reaches the app in front (in Claude or Codex it stops the turn).
        .onChange(of: escapeArmed, initial: true) { _, armed in
            NotchTabShortcuts.shared.setEscapeActive(armed)
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchEscape)) { _ in handleEscape() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object is NotchPanel { notchPanelKey = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard let panel = note.object as? NotchPanel else { return }
            notchPanelKey = false
            // A click into another app in the middle of a line, not `giveKeyboardBack`: the words keep
            // (`Unsent`), and the panel they held open goes as when the pointer left. It stayed over
            // that app's window and took its Esc and ⌘1–⌘7.
            if panel.firstResponder is NSText, notchVM.notchState == .open, !UICoordinator.shared.cursorOverNotch {
                handleHover(false)
            }
        }
        .onChange(of: notchPanelKey) { _, key in
            if !key { bringDownWhatWaited() }
        }
        .onChange(of: settings.notchAppearance) { appearance.refreshWallpaper() }
        // The CA outline's surface colour (`NotchShell`), and whether a collapse lands on anything.
        .onChange(of: theme, initial: true) { _, theme in NotchShell.shared.theme = theme }
        .onChange(of: closedNotchShows, initial: true) { _, shows in notchVM.closedNotchShows = shows }
        // The 조절창 moves under the open notch instead of covering it.
        .onChange(of: notchVM.notchState == .open ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            SystemControlOSD.shared.openNotchDepth = depth
        }
        // The 에어팟 드롭다운 stays up under a dropdown that comes down meanwhile.
        .onChange(of: notchVM.notchState == .peeking ? notchVM.notchSize.height : 0, initial: true) { _, depth in
            AirPodsDropdown.shared.peekDepth = depth
            AirPodsDropdown.media.peekDepth = depth
        }
        .onChange(of: settings.notchWallpaperSource) { appearance.refreshWallpaper() }
        .onAppear { appearance.refreshWallpaper() }
        .onReceive(NotificationCenter.default.publisher(for: .notchOpenBattery)) { _ in
            guard visibleModes.contains(.battery) else { return }
            expandedMode = .battery
            leftPage = nil
            openSelectedMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchSelectTab)) { note in
            guard notchVM.notchState == .open, let index = note.userInfo?["index"] as? Int,
                  visibleModes.indices.contains(index) else { return }
            withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[index] }
        }
        // `--motion-bench`: opens and closes the panel whatever dropdown is down meanwhile, goes
        // to the next of the tabs it shows, and lets a made-up card down and folds it.
        .onReceive(NotificationCenter.default.publisher(for: .motionBenchNotch)) { note in
            if note.userInfo?["nextTab"] as? Bool == true {
                guard notchVM.notchState == .open, visibleModes.count > 1 else { return }
                let next = ((visibleModes.firstIndex(of: activeMode) ?? 0) + 1) % visibleModes.count
                withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[next] }
            } else if let shown = note.userInfo?["card"] as? Bool {
                if shown, let card = MotionBench.card { triggerClaudeInputNotice(card) } else { dismissQuestionNotice() }
            } else if note.userInfo?["open"] as? Bool == true {
                openSelectedMode()
            } else {
                closeNotch()
            }
        }
        // One more ring for what still waits after N minutes: the attention sound for the first
        // waiting session that isn't muted. Once, not every N minutes (2026-11-30): a second
        // reminder told nothing the first hadn't. Whatever joins or leaves the waiting starts
        // the count again. Next-step boxes don't count; they linger.
        .task(id: "\(waitingSessionIDs)-\(settings.attentionReminderMinutes)") {
            let minutes = settings.attentionReminderMinutes
            guard minutes > 0, !waitingSessionIDs.isEmpty else { return }
            try? await Task.sleep(for: .seconds(minutes * 60))
            guard !Task.isCancelled else { return }
            // Looking at the open notch already; no need to nag.
            if !isOpenOnScreen,
               let id = waitingSessionIDs.first(where: { !NotchSounds.isMuted($0) }) {
                NotchSounds.playAttention(for: id)
            }
        }
        // A context menu (세션 줄 right-click) draws outside the notch; leaving for it
        // mustn't close the notch under the menu. Re-check once the menu is gone.
        // Only while the notch is open: a Picker in the Settings window must not touch it.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard notchVM.notchState == .open else { return }
            isMenuTracking = true
            hoverTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard isMenuTracking else { return }
            isMenuTracking = false
            // The cursor monitor sat idle while the menu tracked; read the cursor fresh.
            UICoordinator.shared.refreshClickThrough()
            if !UICoordinator.shared.cursorOverNotch { handleHover(false) }
        }
        .onAppear {
            notchVM.pointerStays = { UICoordinator.shared.pointerStays(on: $0) }
            NowPlayingMonitor.showAttached = { playing in showMediaNotice(playing) }
            triggerStartupGlow()
            if hasLiveAgentActivity {
                triggerClosedJellyReveal()
            }
            updateInteractiveRegion()
            // Start Claude Usage quota tracking if enabled (warms the webview session;
            // surfaces the inline login if not authenticated yet).
            ClaudeUsageManager.shared.sync()
            NowPlayingMonitor.shared.sync()
            // Restores the T world session and starts its keep-alive without waiting for a card.
            Task { await TWorldSession.shared.prepare() }
            if settings.enableAudioMixer { audioMixer.start() }
            // 배터리 부족 알림은 탭을 열지 않아도 울려야 하므로 기동 시부터 감시한다.
            if settings.enableBattery { batteryManager.startMonitoring() }
            tetherMonitor.start()
        }
        .onDisappear {
            NotchTabShortcuts.shared.setActive(false)
            NotchTabShortcuts.shared.setEscapeActive(false)
            startupGlowTask?.cancel()
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            tetherNoticeTask?.cancel()
            closedJellyTask?.cancel()
            closedJellyDismissTask?.cancel()
            closedLabelTransitionTask?.cancel()
            glowSettleTask?.cancel()
            doneFlashTask?.cancel()
            doneNoticeTask?.cancel()
        }
    }

    @ViewBuilder
    private var notchBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header - always visible
            notchHeader
                .frame(height: headerHeight)

            // Expanded content
            if notchVM.notchState == .open {
                expandedContent
                    .frame(height: max(0, notchVM.notchSize.height - headerHeight - 12))
            } else if notchVM.notchState == .peeking {
                peekContent
                    .frame(height: max(0, notchVM.notchSize.height - notchVM.closedNotchSize.height - 12))
                    .allowsHitTesting(!cardIsNew)
                    .task(id: cardDown) {
                        cardLookedAt = nil
                        guard (try? await Task.sleep(for: clickAfterALook)) != nil else { return }
                        cardLookedAt = cardDown
                    }
            }
        }
    }

    /// The dropdown that waits for an answer or a look.
    private var cardDown: String? {
        if showPermissionNotice { return (permissionCenter.queue.first ?? shownPermission)?.id.uuidString }
        if showBillNotice { return (autoloop.billQueue.first ?? shownBill).map { String($0.id) } }
        if showQuestionNotice { return questionDown }
        return doneNotice?.id
    }

    /// It has only just come down, often where another one was: no click and no Esc acts on it yet
    /// (`clickAfterALook`).
    private var cardIsNew: Bool { cardDown != nil && cardDown != cardLookedAt }

    @ViewBuilder
    private var notchHeader: some View {
        if notchVM.notchState == .closed {
            closedHeader
        } else if notchVM.notchState == .peeking {
            peekHeader
        } else {
            openHeader
        }
    }

    private var openHeader: some View {
        VStack(spacing: 0) {
            // Keep all controls below the physical camera housing. Beside it, the 노치 띠 shows
            // what plays.
            ZStack {
                Color.clear
                if settings.enableNowPlaying {
                    NotchBandNowPlaying(housingWidth: notchVM.closedNotchSize.width) { playing in
                        closeNotch()
                        Task { @MainActor in
                            // Once the notch is back in place, so the card doesn't drop through it.
                            try? await Task.sleep(for: .seconds(notchCloseDuration))
                            let current = nowPlayingMonitor.nowPlaying ?? playing
                            if settings.mediaDropdownAttached {
                                _ = showMediaNotice(current)
                            } else {
                                AirPodsDropdown.media.showMedia(current)
                            }
                        }
                    }
                    // A little lower than the housing's middle, nearer the header under it
                    // (user, 2026-11-12: it floated too far above the settings buttons).
                    .offset(y: 5)
                }
            }
            .frame(height: notchVM.closedNotchSize.height)
            HStack(spacing: 10) {
                agentOverview
                    .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.width) }) { overviewWidth = $0 }
                // Takes the width left between the 요약 줄 and the buttons, and shrinks to fit it.
                HeaderStatusChips()
                    .frame(maxWidth: .infinity, alignment: .trailing)
                // 白宫 · 总统每日简报: the brief's own window.
                WhiteHouseBriefButton { PresidentsBriefWindowController.shared.show() }
                    .help("白宫 · 总统每日简报")
                // Apple's own mute look: the bell, struck through when the sounds are off.
                NotchControlButton(systemName: settings.notchSoundsEnabled ? "bell" : "bell.slash",
                                   tint: settings.notchSoundsEnabled ? nil : NotchPalette.ink.opacity(0.45)) {
                    settings.notchSoundsEnabled.toggle()
                }
                .help(settings.notchSoundsEnabled ? L("효과음 끄기", "Mute sounds", "静音") : L("효과음 켜기", "Turn sounds on", "打开声音"))
                NotchControlButton(systemName: "gearshape") { openSettings() }
                    .help(L("설정", "Settings", "设置"))
                NotchControlButton(systemName: "power", tint: NotchPalette.ink.opacity(0.5)) { confirmQuit() }
                    .help(L("白宫刘海 종료", "Quit 白宫刘海", "退出白宫刘海"))
            }
            .frame(height: openHeaderHeight)
        }
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if visibleModes.count > 1 {
                modeSwitcher
                    .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { modeSwitcherHeight = $0 }
            }
            selectedModeContent
                .id(activeMode)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(modeContentTransition)
        }
        .padding(.top, 8)
    }

    @ViewBuilder
    private var selectedModeContent: some View {
        if activeMode == .clipboard, settings.enableClipboardHistory {
            ClipboardHistoryView(manager: clipboardManager)
        } else if activeMode == .volume, hasVolume {
            AudioMixerView(manager: audioMixer)
        } else if activeMode == .sidecar, hasSidecar {
            SidecarView(manager: sidecarManager)
        } else if activeMode == .keyboardLock, hasKeyboardLock {
            ScrollView(.vertical) { KeyboardLockView(manager: keyboardLockManager) }
        } else if activeMode == .battery, hasBattery {
            BatteryView(manager: batteryManager)
        } else if activeMode == .speed, hasSpeedTest {
            ScrollView(.vertical) { SpeedTestView(manager: speedTest) }
        } else if let sessionDetail {
            sessionPage(sessionDetail)
                .transition(modeContentTransition)
        } else {
            aiExpandedContent
        }
    }

    /// Centred when the chips fit; scrolls sideways only when they don't.
    private var modeSwitcher: some View {
        ViewThatFits(in: .horizontal) {
            modeChips(matchID: "selectedChip-fit")
                .frame(maxWidth: .infinity)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    modeChips(matchID: "selectedChip-scroll")
                }
                .onAppear { proxy.scrollTo(activeMode, anchor: .center) }
                .onChange(of: activeMode) { _, mode in
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(mode, anchor: .center) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @Namespace private var chipNamespace
    /// Ties the left and right wings' Claude icons together so it moves between them.
    @Namespace var wingIconNamespace

    /// Each `ViewThatFits` branch gets its own capsule id, in case both get measured at once.
    private func modeChips(matchID: String) -> some View {
        HStack(spacing: 4) {
            ForEach(visibleModes) { mode in
                NotchNavigationButton(mode: mode, selected: activeMode == mode,
                                      namespace: chipNamespace, matchID: matchID) {
                    withAnimation(modeSwitchAnimation) {
                        expandedMode = mode
                    }
                }
                .id(mode)
            }
        }
    }

    /// 等你: sessions with a permission, a question, a next step, or a reply that leaves the user
    /// something (`SessionStanding`).
    var waitingOnYou: [SessionDetailTarget] {
        (settings.showSourceClaudeCode ? claudeCodeManager.sessionsWaitingOnYou.map { SessionDetailTarget(agent: .claude, sessionId: $0.id) } : [])
            + (settings.showSourceCodex ? codexManager.sessionsWaitingOnYou.map { SessionDetailTarget(agent: .codex, sessionId: $0.id) } : [])
            + (settings.showSourceGemini ? geminiManager.sessionsWaitingOnYou.map { SessionDetailTarget(agent: .gemini, sessionId: $0.id) } : [])
    }

    /// Sessions stopped mid-turn, on a permission or a question (`SessionStanding.blocked`): what
    /// rings once more. A finished turn's next step waits too, but rang when it finished; a Codex
    /// permission is on the notch for half a minute, and then in Codex.
    private var waitingSessionIDs: [String] {
        var ids: [String] = []
        if settings.showSourceClaudeCode {
            if settings.showPermissionIndicator {
                ids += claudeCodeManager.sessionsNeedingPermission.map(\.id)
            }
            ids += claudeCodeManager.availableSessions
                .filter { claudeCodeManager.sessionStates[$0.id]?.asksMidTurn == true }
                .map(\.id)
        }
        if settings.showSourceCodex {
            ids += codexManager.sessionStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted()
        }
        return ids
    }

    func handleHover(_ hovering: Bool) {
        hoverTask?.cancel()
        notchHovered = hovering

        if hovering {
            if notchVM.notchState == .peeking && (showQuestionNotice || showDecisionNotice) {
                return
            }
            // Reading the 완료 드롭다운 holds it; it doesn't turn into the full panel.
            if notchVM.notchState == .peeking && doneNotice != nil {
                doneNoticeTask?.cancel()
                doneNoticeUntil = nil
                return
            }
            if notchVM.notchState == .peeking && mediaNotice != nil {
                mediaNoticeTask?.cancel()
                mediaNoticeUntil = nil
                if settings.notchOpensOnHover { watchHousing() }
                return
            }
            // 点击展开 (설정 › 노치 › 펼치는 방법): resting opens nothing, a click does (the tap
            // gesture). Coming back onto it keeps it open (the cancel above).
            guard settings.notchOpensOnHover, notchVM.notchState != .open else { return }

            hoverTask = Task {
                try? await Task.sleep(for: .seconds(settings.notchOpenDelay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard notchVM.notchState != .open,
                          !(notchVM.notchState == .peeking && (showQuestionNotice || showDecisionNotice || doneNotice != nil || mediaNotice != nil)) else { return }
                    if settings.notchHapticsEnabled {
                        TrackpadHaptics.tap(strength: settings.notchHapticStrength)
                    }
                    openSelectedMode()
                }
            }
        } else {
            if notchVM.notchState == .peeking {
                // Leaving ends a hover hold even if another dropdown now covers it.
                let reading = showQuestionNotice || showDecisionNotice
                if doneNotice != nil, !reading || doneNoticeTask?.isCancelled == true {
                    scheduleDoneNoticeDismiss(after: max(1.5, doneNoticeUntil?.timeIntervalSinceNow ?? 0))
                }
                if mediaNotice != nil, (!reading && doneNotice == nil) || mediaNoticeTask?.isCancelled == true {
                    housingWatch?.cancel()
                    scheduleMediaNoticeDismiss(after: max(1.5, mediaNoticeUntil?.timeIntervalSinceNow ?? 0))
                }
                if reading || doneNotice != nil || mediaNotice != nil { return }
            }
            guard !isMenuTracking else { return }
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(0.15))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    // Something typed in a 批示 or 回复… field keeps the notch open: Esc, 批示 or
                    // 发送 ends it, not the pointer passing off the notch.
                    // Hidden while open, that is settled already (`ui.isVisible`).
                    guard !Task.isCancelled, !notchFieldHasDraft, notchVM.notchState != .open || ui.isVisible,
                          !(notchVM.notchState == .peeking && (showQuestionNotice || showDecisionNotice || doneNotice != nil || mediaNotice != nil)) else { return }
                    // .peeking too, not just .open: a peek whose own timer was cancelled
                    // (by an open() that has since gone away) has nothing else left to close
                    // it, and it would sit there as an expanded rectangle indefinitely.
                    if notchVM.notchState == .open || notchVM.notchState == .peeking { foldBehindPointer() }
                }
            }
        }
    }

    /// Coming back soon opens on the page it was left on.
    private func foldBehindPointer() {
        let page = notchVM.notchState == .open ? sessionDetail : nil
        closeNotch()
        leftPage = page.map { (page: $0, at: Date()) }
    }

    /// Open where the user can see it: the notch hides for a full-screen app and Mission Control.
    private var isOpenOnScreen: Bool { notchVM.notchState == .open && ui.isVisible }

    /// What moving away from the open notch does; Esc on the open panel and going to a session
    /// do the same.
    func closeNotch() {
        hoverTask?.cancel()
        leftPage = nil
        // Moving away closes the tethering dropdown too; left set, it took the
        // re-drop's turn ahead of a Done that was waiting behind it.
        tetherNoticeTask?.cancel()
        tetherPlaceName = nil
        notchVM.close()
        updateInteractiveRegion()
    }

    /// The 批示 field can take typing only while an ask card is on the desk, 搜索会话's while open, the
    /// 回复… field while a next-step box can be answered from here. A line begun outlasts that
    /// (`nextStepReply`): taken at the hook's end, the keyboard would put the rest of it in the app in
    /// front. Not while an answer goes in to Claude, which needs the keyboard itself.
    private var hasField: Bool {
        autoloop.cards.contains(where: \.isAsk) || sessionSearch.isOpen || !permissionCenter.answerableNextStepSessions.isEmpty
            || permissionCenter.nextStepsOnTheWay.isEmpty && !Unsent.lines.isEmpty
                && claudeCodeManager.sessionStates.values.contains { $0.nextStep.map { Unsent.lines[$0.id] != nil } == true }
    }

    /// The field of the notch the keyboard is in: 批示, 回复… or 搜索会话.
    var fieldTypedIn: NSText? { (NSApp.keyWindow as? NotchPanel)?.firstResponder as? NSText }

    /// ...with something typed in it.
    private var notchFieldHasDraft: Bool {
        fieldTypedIn?.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// A line typed in one of them has gone out: the keyboard goes back, and the panel its words kept
    /// open when the pointer left folds.
    func typedLineSent() {
        NotchPanel.giveKeyboardBack()
        if !UICoordinator.shared.cursorOverNotch { handleHover(false) }
    }

    /// When the tap takes Esc (`NotchTabShortcuts`).
    private var escapeArmed: Bool {
        if notchVM.notchState == .peeking && showPermissionNotice { return notchHovered }
        return isOpenOnScreen || (notchVM.notchState == .peeking && (notchHovered || notchPanelKey))
    }

    /// Esc: what the shown dropdown's X does; in the open panel one level back (搜索会话 or a
    /// session's page to the list), and from the list it folds the panel (the user, 2026-12-14).
    /// It never answers, allows, denies or signs anything.
    private func handleEscape() {
        guard escapeArmed, !(notchVM.notchState == .peeking && cardIsNew) else { return }
        if notchVM.notchState == .peeking && showPermissionNotice {
            if let item = shownPermission { closePermission(item) }
            return
        }
        // The search's words go with it: nothing to keep in its field.
        if notchVM.notchState == .open, SessionSearchModel.shared.isOpen, sessionDetail == nil {
            NotchPanel.giveKeyboardBack()
            SessionSearchModel.shared.isOpen = false
            return
        }
        // In the 回复… or 批示 field: Esc leaves it and gives the keyboard back to the app in
        // front. With something typed, that is all, so the text isn't lost with the dropdown.
        if NSApp.keyWindow is NotchPanel {
            let typed = notchFieldHasDraft
            NotchPanel.giveKeyboardBack()
            if typed { return }
        }
        if notchVM.notchState == .open {
            if sessionDetail != nil {
                showSessionDetail(nil)
            } else {
                closeNotch()
            }
            return
        }
        if showBillNotice, let card = autoloop.billQueue.first ?? shownBill {
            autoloop.defer_(card)                          // 暂缓
        } else if showQuestionNotice {
            putAwayQuestion()                              // 只关闭: the question stays pending
        } else if showSpeedNotice {
            dismissSpeedNotice()
        } else if tetherPlaceName != nil {
            dismissTetherNotice()
        } else if doneNotice != nil {
            dismissDoneNotice()
        } else if mediaNotice != nil {
            dismissMediaNotice()
        } else {
            notchVM.fold()
        }
    }

    /// Opens (or, with nil, leaves) the 세션 화면, widening the notch for it. A closed notch, or
    /// a dropdown, opens on it.
    func showSessionDetail(_ target: SessionDetailTarget?) {
        if let target {
            select(target)
            unseen.see([target.sessionId], "its page was opened in the notch")
            dropWaitingFinish(of: target.sessionId)
        }
        let opening = notchVM.notchState != .open
        withAnimation(opening ? nil : modeSwitchAnimation) {
            if target != nil { expandedMode = .ai }
            sessionDetail = target
        }
        if opening { resetClosedJellyReveal() }
        notchVM.open(size: shownPanelSize)
    }

    /// The todos, context and tokens the open notch shows are this session's from now on.
    private func select(_ session: SessionDetailTarget) {
        switch session.agent {
        case .claude: claudeCodeManager.availableSessions.first { $0.id == session.sessionId }.map(claudeCodeManager.selectSession)
        case .codex: codexManager.availableSessions.first { $0.id == session.sessionId }.map(codexManager.selectSession)
        case .gemini: break
        }
    }

    func openSelectedMode() {
        if let leftPage, Date().timeIntervalSince(leftPage.at) < 10, !keyboardLockManager.isLocked,
           SessionWhereabouts.isListed(leftPage.page.agent, leftPage.page.sessionId) {
            return showSessionDetail(leftPage.page)
        }
        expandedMode = keyboardLockManager.isLocked ? .keyboardLock : activeMode
        resetClosedJellyReveal()
        notchVM.open(size: openPanelSize)
    }

    /// Visible outer bounds own interaction; transparent hosting space passes through.
    private func updateInteractiveRegion() {
        let hasWings = notchVM.notchState == .closed
            && notchVM.notchSize.width > notchVM.closedNotchSize.width + 1
        UICoordinator.shared.setInteractiveSize(
            notchVM.notchSize,
            shape: isExpanded ? NotchShape(topCornerRadius: topCornerRadius,
                                          bottomCornerRadius: bottomCornerRadius) : nil,
            wingsBeyond: hasWings && settings.wingStepAside ? notchVM.closedNotchSize.width : nil
        )
    }

    /// The 음파 막대 are an NSView, which the surface's SwiftUI mask doesn't reach: they take
    /// the faded wing's opacity directly. They sit past the ramp, where it is flat anyway.
    var rightWingLayerOpacity: Double {
        1 - wingFade.right * (1 - WingFade.floor)
    }

    /// The closed wing under the cursor steps aside: surface, content and glow melt into the
    /// menu bar from the notch's edge outward, and clicks go through (`UICoordinator`).
    private var wingFade: WingFade {
        let wing = notchVM.notchState == .closed ? ui.hoveredWing : nil
        return WingFade(notchWidth: notchVM.closedNotchSize.width,
                        left: wing == .left ? 1 : 0, right: wing == .right ? 1 : 0,
                        hintWidth: settings.wingOpenHint ? WingOpenHint.tabWidth : 0)
    }

    private func triggerStartupGlow() {
        startupGlowTask?.cancel()
        showStartupGlow = true
        startupGlowTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) {
                    showStartupGlow = false
                }
            }
        }
    }

    private func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow")), to: NSApp.delegate, from: nil)
    }

    /// The power button sits right next to Settings, so a stray click must not quit outright.
    private func confirmQuit() {
        // The notch panel floats above alert level and its click-through poll pauses while
        // runModal spins, so collapse it and release the mouse before the alert appears.
        notchVM.close()
        updateInteractiveRegion()
        UICoordinator.shared.refreshClickThrough()
        let previousApp = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(notchCloseDuration))
            let alert = NSAlert()
            alert.messageText = L("白宫刘海를 종료할까요?", "Quit 白宫刘海?", "退出白宫刘海？")
            alert.addButton(withTitle: L("종료", "Quit", "退出"))
            alert.addButton(withTitle: L("취소", "Cancel", "取消"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                NSApp.terminate(nil)
            } else {
                previousApp?.activate(options: [])
            }
        }
    }

}

#Preview {
    ClangNotchContentView()
        .frame(width: 600, height: 300)
        .background(Color.gray.opacity(0.3))
}
