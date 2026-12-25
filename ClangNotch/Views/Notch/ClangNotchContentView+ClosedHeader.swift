import SwiftUI
import AppKit

/// The closed notch: the two wings beside the camera housing. Which agent each wing speaks
/// for, what it shows (the agents' icons and their hats, the running tool's name and time, the
/// working counts, Done, Answer, Needs OK, the keyboard lock, tethering, the message box of what
/// waits or finished unseen, the low-battery badge and what plays), how wide each wing gets, and
/// the hand-over from one tool name to the next.
extension ClangNotchContentView {
    /// Widest a wing's tool name may get. Both wings take the wider one's width, so a long name
    /// comes back twice: 124 made a bar across the menu bar with a long command running (user,
    /// 2026-11-12). Longer text ends in "…".
    private static let wingLabelCap: CGFloat = 96

    /// A closed wing's Claude icons. With 설정 › 실험 기능 › "Claude 아이콘에 모자 씌우기" on,
    /// each wears its session's hat (아이콘 모자).
    private func claudeWingIcons(count: Int, spreadsLeading: Bool, glowColor: Color) -> some View {
        ClosedAgentIconStack(agent: .claude, count: count, hats: claudeWingHats,
                             spreadsLeading: spreadsLeading, glowColor: glowColor)
            // A turn that only thinks writes nothing for minutes, so nothing would redraw
            // the wing when it reaches the hard hat: sleep until then, once.
            .task(id: claudeHardhatDue) {
                guard let due = claudeHardhatDue else { return }
                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                if !Task.isCancelled { hatClock &+= 1 }
            }
    }

    /// The icons of the agent in the right wing's place, Claude's or Antigravity's.
    @ViewBuilder
    private func trailWingIcons(_ agent: AgentKind, count: Int, spreadsLeading: Bool, glowColor: Color) -> some View {
        if agent == .claude {
            claudeWingIcons(count: count, spreadsLeading: spreadsLeading, glowColor: glowColor)
                // The same id in both wings: when another agent joins, Claude's icon glides
                // across the notch instead of popping.
                .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
        } else {
            ClosedAgentIconStack(agent: agent, count: count, spreadsLeading: spreadsLeading, glowColor: glowColor)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
        }
    }

    /// All three agents at work: Antigravity's mark on Claude's wing.
    private static let besideIconSize: CGFloat = 10
    private var besideIcon: some View {
        Image("GeminiIcon")
            .resizable()
            .frame(width: Self.besideIconSize, height: Self.besideIconSize)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
    }

    /// A wing's tool, whichever agent runs it.
    private struct WingTool {
        let name: String
        let isRunning: Bool
        let duration: String
    }

    /// The hat of every working Claude session, in the order the wing draws its icons. The
    /// front icon is the selected session while it works (the wing names its tool first);
    /// the others keep their places by turn start, so a hat doesn't hop between icons as
    /// sessions report in.
    private var claudeWingHats: [ClaudeIconHat?] {
        guard settings.experimentalClaudeIconHats else { return [] }
        _ = hatClock
        let now = Date()
        let selected = claudeCodeManager.selectedSession?.id
        return claudeCodeManager.availableSessions
            .compactMap { session in claudeCodeManager.sessionStates[session.id].map { (id: session.id, state: $0) } }
            .filter { $0.state.isActive }
            .sorted { a, b in
                if (a.id == selected) != (b.id == selected) { return a.id == selected }
                let (x, y) = (a.state.turnStartTime ?? .distantPast, b.state.turnStartTime ?? .distantPast)
                return x != y ? x < y : a.id < b.id
            }
            .prefix(ClosedAgentIconStack.maxIcons)
            .map { ClaudeIconHat.wearing($0.state, now: now) }
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return claudeCodeManager.sessionStates.values
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    // What the full wings say in words; the compact ones leave it to the message box.
    private var isClaudeQuestionWait: Bool {
        !settings.compactWings && settings.showSourceClaudeCode && !claudeCodeManager.pendingInputRequests.isEmpty
    }

    private var isCodexQuestionWait: Bool {
        !settings.compactWings && settings.showSourceCodex && !codexManager.pendingInputRequests.isEmpty
    }

    private var hasPermissionNeeded: Bool {
        !settings.compactWings && settings.showPermissionIndicator
            && ((settings.showSourceClaudeCode && !claudeCodeManager.sessionsNeedingPermission.isEmpty)
                || !codexManager.sessionsNeedingPermission.isEmpty || !codexManager.pendingInputRequests.isEmpty)
    }

    /// A finished turn takes both wings for a moment, and a click on the notch goes to it, but
    /// never over something that waits on the user (Locked, Answer, Needs OK).
    var showsDone: Bool {
        doneFlash != nil && !keyboardLockManager.isLocked && !isClaudeQuestionWait && !isCodexQuestionWait && !hasPermissionNeeded
    }

    @ViewBuilder
    var closedHeader: some View {
        // Claude Code active tool (from JSONL parsing) - check all sessions
        let isClaudeActive = claudeHasActivity
        let claudeActiveTool = !settings.showSourceClaudeCode ? nil : claudeCodeManager.state.activeTools.first
            ?? claudeCodeManager.sessionStates.values.compactMap { $0.activeTools.first }.first
            // A session that only waits on its subagents shows what one of them is running.
            ?? claudeCodeManager.sessionStates.values.compactMap { $0.subagents.compactMap(\.tool).first }.first
        // Recent completed Claude tool (within last 5 seconds).
        // Only while the session is still active — once activity ends, notchActive goes
        // false (clear background), so drawing wings here would ghost over the desktop.
        let recentClaudeTool: ClaudeToolExecution? = {
            // Back to thinking: the model line beats a finished tool's time.
            guard isClaudeActive,
                  !claudeCodeManager.state.isThinking,
                  let recent = claudeCodeManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()

        // Codex active tool (from JSONL parsing)
        let codexActiveTool: CodexToolExecution? = settings.showSourceCodex
            ? (codexManager.state.activeTools.first
                ?? codexManager.sessionStates.values.compactMap { $0.activeTools.first }.first)
            : nil
        // Recent completed Codex tool (within last 5 seconds) — same activity gate as above.
        let recentCodexTool: CodexToolExecution? = {
            guard settings.showSourceCodex,
                  codexManager.hasAnySessionActivity,
                  !codexManager.state.isThinking,
                  let recent = codexManager.state.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        // 紧凑侧翼 (설정 › 노치): one icon on the left, the working count (or a ✓, lock) on the
        // right; no tool name, "Done" or elapsed time. Both agents at once: each wing its own icon
        // with its count beside it. What waits on the user is the message box's alone, at the
        // right edge; the full wings say it in words too.
        let compact = settings.compactWings
        // Each wing has a place: the left one is Codex's, the right one Claude's while both
        // work. Antigravity takes whichever is free: the left beside Claude or alone, the
        // right beside Codex. With all three it is a small icon on Claude's wing.
        let codexHere = (settings.showSourceCodex && codexManager.hasAnySessionActivity) || isCodexQuestionWait
        let codexReal = codexHasRealActivity || isCodexQuestionWait
        let claudeReal = claudeHasRealActivity || isClaudeQuestionWait
        let geminiLeads = settings.showSourceGemini && geminiManager.hasAnySessionActivity && !codexHere
        let geminiTrails = geminiHasRealActivity && codexReal && !claudeReal
        let geminiBeside = geminiHasRealActivity && codexReal && claudeReal
        let leadAgent: AgentKind = geminiLeads ? .gemini : .codex
        let trailAgent: AgentKind = geminiTrails ? .gemini : .claude
        let isLeadActive = geminiLeads || (settings.showSourceCodex && codexManager.hasAnySessionActivity)
        let isTrailActive = geminiTrails || isClaudeActive
        let isSimultaneous = (claudeReal || geminiTrails) && (codexReal || (geminiLeads && geminiHasRealActivity))

        // A system-wide keyboard block has to stay visible without opening anything.
        let isKeyboardLocked = keyboardLockManager.isLocked

        // Determine what tool to show (the left place first, then the right one)
        let geminiTool = geminiManager.wingState?.activeTool.map {
            WingTool(name: $0.displayName, isRunning: $0.isRunning, duration: $0.formattedDuration)
        }
        let trailTool: WingTool? = geminiTrails ? geminiTool : (claudeActiveTool ?? recentClaudeTool).map {
            WingTool(name: $0.displayName, isRunning: $0.isRunning, duration: $0.formattedDuration)
        }
        let leadTool: WingTool? = geminiLeads ? geminiTool : (codexActiveTool ?? recentCodexTool).map {
            WingTool(name: $0.toolName, isRunning: $0.isRunning, duration: $0.formattedDuration)
        }
        let isThinking = (isTrailActive && trailTool == nil) || (isLeadActive && leadTool == nil)

        // Get current tool name (the left place if active, otherwise the right one)
        let currentToolName: String? = {
            if let leadTool, isLeadActive || codexActiveTool != nil {
                return leadTool.name
            }
            return trailTool?.name
        }()
        let hasCurrentTool = currentToolName != nil

        // A lone question waiting on an answer is announced by the right wing's
        // "Answer". Its tool name on the left would say nothing new and blow the bar up:
        // "AskUserQuestion" alone claims 120pt, and since both wings must claim the same
        // width to stay centred, that is 240pt of empty black bar. The left wing shows a
        // short "Waiting" with the 날개 알약 line stopped instead.
        let isQuestionWait = isClaudeQuestionWait || isCodexQuestionWait
        // Keep Codex on the left and working Claude on the right, as when both work.
        let showsCodexQuestionOnLeft = isCodexQuestionWait && isSimultaneous
        let showsClaudeQuestionOnRight = isClaudeQuestionWait && isSimultaneous
        let showsQuestionOnRight = showsClaudeQuestionOnRight || (isQuestionWait && !isSimultaneous)
        let showsQuestionWaitOnLeft = isQuestionWait && !isSimultaneous

        // When fully idle (no tool/thinking), the closed notch shows nothing.
        let showLeftWing = showsDone
            || ((hasCurrentTool || isThinking) && (!isQuestionWait || isSimultaneous))
            || showsCodexQuestionOnLeft
            || showsQuestionWaitOnLeft

        let measuredTextWidth: (String, CGFloat, NSFont.Weight) -> CGFloat = { text, size, weight in
            ceil((text as NSString).size(withAttributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight)
            ]).width)
        }
        // Durations draw in the monospaced design, which is wider than the proportional font
        // above; a wing sized to the narrower font wrapped "1.1s" as "1." over "1s".
        let measuredMonoTextWidth: (String, CGFloat) -> CGFloat = { text, size in
            ceil((text as NSString).size(withAttributes: [
                .font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            ]).width)
        }

        // The closed panel follows the content instead of reserving a full tool row.
        // Long commands still stop at the previous compact cap and truncate there.
        // With two agents running, each wing takes one (see the places above); the glow
        // sweep starts with the left one's colour.
        let sourceLabel = showsQuestionWaitOnLeft ? L("Waiting", "Waiting", "等待中")
            : isSimultaneous
            ? (leadTool?.name ?? L("Thinking", "Thinking", "思考中"))
            : (currentToolName ?? L("Thinking", "Thinking", "思考中"))
        let closedLabel = closedDisplayedLabel.isEmpty ? sourceLabel : closedDisplayedLabel
        let labelCapsuleWidth = min(Self.wingLabelCap, measuredTextWidth(closedLabel, 10, .medium) + 12)
        let showsTrailIcon = (hasCurrentTool || isThinking) && isTrailActive && !isLeadActive
        let showsLeadIcon = (hasCurrentTool || isThinking) && isLeadActive
        // Working sessions per agent, counted like the 요약 줄's "작업 중 N"; the wing icon
        // gets one zigzag copy behind it per extra session.
        let trailWorkingCount = geminiTrails ? geminiManager.workingCount : claudeCodeManager.workingCount
        let leadWorkingCount = geminiLeads ? geminiManager.workingCount : codexManager.workingCount
        // The closed wing's GPT icon glow keeps the original Codex blue.
        let leadColor = geminiLeads ? NotchPalette.antigravity : codexIndicatorColor
        let trailColor = glow(of: trailAgent).glow
        let leftIconWidth: CGFloat = showsLeadIcon ? ClosedAgentIconStack.width(for: leadWorkingCount)
            : showsTrailIcon ? ClosedAgentIconStack.width(for: trailWorkingCount)
            : 8
        // 紧凑侧翼's numbers. None for an agent whose every turn stands still for the user; in
        // the second after the last one ended (`hasAnySessionActivity`) it stays 1.
        let trailNumber: Int? = trailWorkingCount > 0 ? trailWorkingCount
            : trailAgent == .claude && claudeCodeManager.sessionStates.values.contains { $0.standing == .blocked } ? nil : 1
        let leadNumber: Int? = leadWorkingCount > 0 ? leadWorkingCount
            : leadAgent == .codex && !codexManager.pendingInputRequests.isEmpty ? nil : 1
        let compactIcon = ClosedAgentIconStack.iconSize
        let numberWidth: (Int?) -> CGFloat = { $0.map(Self.wingCountWidth) ?? 0 }
        let besideNumber: (Int?) -> CGFloat = { $0 == nil ? 0 : 6 + numberWidth($0) }
        let answerWidth = measuredTextWidth(L("Answer", "Answer", "回答"), 9, .medium)
        let leftWingWidth: CGFloat = compact
            ? (!showLeftWing ? 0
               : !showsDone && isSimultaneous && showsLeadIcon ? compactIcon + besideNumber(leadNumber)
               : compactIcon)
            : showsDone ? 12 + 6 + measuredTextWidth(L("Done", "Done", "完成"), 10, .medium)
            : showsCodexQuestionOnLeft ? answerWidth
            : showsQuestionWaitOnLeft ? 12 + 6 + labelCapsuleWidth
            : (showLeftWing ? leftIconWidth + 6 + labelCapsuleWidth : 0)
        let trailLabel = trailTool?.name ?? L("Thinking", "Thinking", "思考中")
        let showsTrailWing = isSimultaneous && !isClaudeQuestionWait
            && (isCodexQuestionWait || !hasPermissionNeeded) && !showsDone

        // A locked keyboard owns the right wing — while input is blocked, nothing else
        // there is worth reading.
        // "Answer" is all the full right wing carries while a question waits, so it claims
        // only that much rather than a tool row's full 120.
        // 경과 시간: the turn the wing speaks for is the shown session's, else the working
        // session's that started last.
        let trailTurnStart = geminiTrails ? geminiManager.wingState?.turnStartTime
            : claudeCodeManager.state.turnStartTime
                ?? claudeCodeManager.sessionStates.values.compactMap(\.turnStartTime).max()
        let leadTurnStart = geminiLeads ? geminiManager.wingState?.turnStartTime
            : codexManager.state.turnStartTime
                ?? codexManager.sessionStates.values.compactMap(\.turnStartTime).max()
        let thinkingTurnStart = isLeadActive ? leadTurnStart : trailTurnStart
        // The spinner alone, or the time, a gap and the spinner.
        let runningWidth: (Date?) -> CGFloat = { $0 == nil ? 8 : ClosedElapsedLabel.width + 4 + 8 }
        let leadToolShown = leadTool != nil && (isLeadActive || codexActiveTool != nil)
        let wingNumber = leadToolShown || isLeadActive ? leadNumber : trailNumber
        let besideWidth: CGFloat = geminiBeside ? Self.besideIconSize + 6 : 0
        let agentRightWingWidth: CGFloat = {
            if compact {
                if isKeyboardLocked { return 14 }
                if showsDone { return DoneCheckmarkView.size }
                if showsTrailWing { return compactIcon + besideNumber(trailNumber) + besideWidth }
                if leadToolShown || trailTool != nil || isThinking { return numberWidth(wingNumber) }
                return 0
            }
            if isKeyboardLocked {
                return measuredTextWidth(L("Locked", "Locked", "已锁定"), 10, .semibold) + 18
            }
            if showsDone { return DoneCheckmarkView.size }
            if showsTrailWing {
                return min(Self.wingLabelCap, measuredTextWidth(trailLabel, 10, .medium) + 12) + 6
                    + ClosedAgentIconStack.width(for: trailWorkingCount) + besideWidth
            }
            if showsQuestionOnRight { return answerWidth }
            if hasPermissionNeeded { return measuredTextWidth(L("Needs OK", "Needs OK", "待确认"), 9, .medium) }
            if let leadTool, isLeadActive || codexActiveTool != nil {
                if leadTool.isRunning { return runningWidth(leadTurnStart) }
                return measuredMonoTextWidth(leadTool.duration, 9)
            }
            if let trailTool {
                if trailTool.isRunning { return runningWidth(trailTurnStart) }
                return measuredMonoTextWidth(trailTool.duration, 9)
            }
            if isThinking { return runningWidth(thinkingTurnStart) }
            return 0
        }()
        // Tethering at a saved place: with the agents quiet it takes both wings ("테더링" and
        // "집 · 12분"); while they work it shrinks to a red hotspot icon at the right edge.
        let tetherPlace = tetherMonitor.activePlaceName
        let showsTetherWings = tetherPlace != nil && !showLeftWing && agentRightWingWidth == 0
        let tetherRightLabel = tetherPlace.map { "\($0) · \(tetherMonitor.connectedLabel)" } ?? ""
        let tetherLeftWidth = 14 + 6 + measuredTextWidth(L("테더링", "Tethering", "网络共享"), 10, .semibold)
        let baseRightWingWidth = showsTetherWings ? measuredTextWidth(tetherRightLabel, 10, .medium) : agentRightWingWidth
        let showsTetherIcon = tetherPlace != nil && !showsTetherWings
        let tetherIconWidth: CGFloat = showsTetherIcon ? 14 + (baseRightWingWidth > 0 ? 6 : 0) : 0

        // 지금 재생 표시: with the agents quiet and no tethering it takes both wings (the artwork
        // on the left, bars on the right, as in the Dynamic Island); otherwise it shrinks to a
        // few bars at the right edge, like the tethering icon.
        let showsMediaWings = nowPlayingMonitor.isShowing && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil
        let showsMediaMini = nowPlayingMonitor.isShowing && !showsMediaWings && settings.nowPlayingMiniWhileWorking
        let mediaArtSize: CGFloat = 20
        let mediaWingWidth: CGFloat = showsMediaWings ? MediaWaveform.Style.wing.width : 0
        let mediaMiniWidth: CGFloat = showsMediaMini
            ? MediaWaveform.Style.mini.width + (baseRightWingWidth > 0 || showsTetherIcon ? 6 : 0) : 0

        // What the sessions have for the user stands at the right edge whatever the wings show.
        let tally = closedTally
        let signWidth: CGFloat = tally.isEmpty ? 0
            : Self.signWidth(tally) + (baseRightWingWidth > 0 || showsTetherIcon || showsMediaMini || showsMediaWings ? 6 : 0)

        // A low priority battery rides at the outer edge of the right wing and stays there
        // whatever else the wing is showing, until it recovers or is switched off. With nothing
        // else on the wings it takes both: the device on the left, its battery on the right.
        let lowBattery = batteryManager.closedNotchLowBattery
        let showsBatteryWings = lowBattery != nil && !showLeftWing && agentRightWingWidth == 0
            && tetherPlace == nil && !nowPlayingMonitor.isShowing && tally.isEmpty
        let batteryBadgeWidth: CGFloat = lowBattery == nil ? 0
            : ClosedLowBatteryBadge.width(showsIcon: !showsBatteryWings)
                + (baseRightWingWidth > 0 || showsTetherIcon || showsMediaMini || showsMediaWings || !tally.isEmpty ? 6 : 0)
        let hasOuterBadge = lowBattery != nil || !tally.isEmpty
        let rightWingWidth = baseRightWingWidth + mediaWingWidth + tetherIconWidth + mediaMiniWidth
            + signWidth + batteryBadgeWidth

        // Both wings have to claim the same width, otherwise this centred row slides
        // sideways by half the difference and the shorter side's content ends up under
        // the physical notch. The slots include each wing's edge padding.
        let hasLeftWing = showLeftWing || showsTetherWings || showsMediaWings || showsBatteryWings
        let leftContentWidth = showsTetherWings ? tetherLeftWidth : showsMediaWings ? mediaArtSize
            : showsBatteryWings ? ClosedLowBatteryBadge.wingIconWidth : leftWingWidth
        // Music alone on the wings sits as far from the surface's sides as from its top and
        // bottom, as in the Dynamic Island (user's photo, 2026-11-15): the 앨범 그림 6 pt in, the
        // 음파 막대 7. The header's own 14 pt and the usual 8 left the picture 16 pt in, adrift
        // of the side while 6 pt from the top. (The side is 6 pt inside the frame.)
        // The other wings follow the same rule (2026-11-16): an agent's 12 pt icon sits 10 pt
        // from the top and bottom, so 10 pt from the side, where the old 8 left it 16 pt in.
        let wingEdgePadding: CGFloat = 2
        let leftEdgePadding: CGFloat = showsMediaWings ? -2 : wingEdgePadding
        let rightEdgePadding: CGFloat = showsMediaWings && !hasOuterBadge ? -1 : wingEdgePadding
        let leftSlot: CGFloat = hasLeftWing ? leftContentWidth + leftEdgePadding : 0
        let rightSlot: CGFloat = rightWingWidth > 0 ? rightWingWidth + rightEdgePadding : 0
        let wingWidth = max(leftSlot, rightSlot)

        // If nothing to show, just return the notch width
        let hasAnyContent = hasLeftWing || rightWingWidth > 0
        // Each wing occupies exactly `wingWidth`; the physical notch stays fixed between them.
        let totalWidth = notchVM.closedNotchSize.width + wingWidth * 2

        if !hasAnyContent {
            // Empty state - just the notch, no wings
            Spacer()
                .frame(width: notchVM.closedNotchSize.width)
                // The surface can stay drawn with nothing in it (the tethering glow), so give
                // back the width the wings last claimed instead of leaving an empty wide bar.
                .onAppear {
                    notchVM.updateClosedPresentationWidth(notchVM.closedNotchSize.width)
                    // Forget the last tool name so the next entrance sizes to its own label
                    // instead of the old one, then resizing and wiping again.
                    closedLabelTransitionTask?.cancel()
                    closedLabelTransitionTask = nil
                    pendingClosedLabel = nil
                    closedDisplayedLabel = ""
                }
        } else {
            HStack(spacing: 0) {
                // Left wing
                if hasLeftWing {
                    HStack(spacing: 6) {
                        if showsMediaWings, let playing = nowPlayingMonitor.nowPlaying {
                            MediaArtwork(playing: playing, size: mediaArtSize)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if showsBatteryWings, let lowBattery {
                            Image(systemName: lowBattery.compactSymbol)
                                .font(.system(size: 15))
                                .foregroundColor(NotchPalette.ink.opacity(0.92))
                                .frame(width: ClosedLowBatteryBadge.wingIconWidth)
                                .transition(.scale(scale: 0.5).combined(with: .opacity))
                        } else if showsTetherWings {
                            Image(systemName: "personalhotspot")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 14)
                            Text(L("테더링", "Tethering", "网络共享"))
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize()
                        } else if showsCodexQuestionOnLeft {
                            wingWord(L("Answer", "Answer", "回答"), .blue)
                        } else if showsQuestionWaitOnLeft {
                            let waitColor = isCodexQuestionWait ? codexIndicatorColor : claudeGlowColor
                            Group {
                                if isCodexQuestionWait {
                                    Image("ChatGPTIcon")
                                        .resizable()
                                        .foregroundColor(NotchPalette.ink)
                                } else {
                                    Image("ClaudeIcon")
                                        .resizable()
                                }
                            }
                            .frame(width: 12, height: 12)
                            ClosedToolTransitionLabel(
                                label: closedLabel,
                                foregroundOpacity: 0.7,
                                glowColor: waitColor,
                                isPaused: true
                            )
                        } else if showsDone, let doneFlash {
                            switch doneFlash.source {
                            case .claude:
                                Image("ClaudeIcon")
                                    .resizable()
                                    .frame(width: 12, height: 12)
                                    .overlay {
                                        if settings.experimentalClaudeIconHats { ClaudeIconHatView(hat: .crown) }
                                    }
                            case .codex:
                                Image("ChatGPTIcon")
                                    .resizable()
                                    .foregroundColor(NotchPalette.ink)
                                    .frame(width: 12, height: 12)
                            case .gemini:
                                Image("GeminiIcon")
                                    .resizable()
                                    .frame(width: 12, height: 12)
                            }
                            if !compact {
                                Text(L("Done", "Done", "完成"))
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(doneBlue)
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                        } else if hasCurrentTool || isThinking {
                            // Source-specific indicator color
                            let indicatorColor = isLeadActive ? leadColor : trailColor
                            let isActive = isLeadActive || isTrailActive
                            if showsTrailIcon {
                                trailWingIcons(trailAgent, count: compact ? 1 : trailWorkingCount, spreadsLeading: true, glowColor: indicatorColor)
                            } else if showsLeadIcon {
                                ClosedAgentIconStack(agent: leadAgent, count: compact ? 1 : leadWorkingCount,
                                                     spreadsLeading: true, glowColor: indicatorColor)
                                    // Taking the left wing from Claude, it pops in there.
                                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                            } else {
                                Circle()
                                    .fill(indicatorColor)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: indicatorColor.opacity(isActive ? 0.6 : 0.3), radius: isActive ? 3 : 1)
                            }

                            if compact {
                                // Two agents at once: the left one's count beside its icon here.
                                if isSimultaneous, showsLeadIcon, let leadNumber {
                                    wingCount(leadNumber, color: indicatorColor)
                                }
                            } else if hasCurrentTool || isThinking {
                                // Single Text so content changes crossfade instead of popping.
                                ClosedToolTransitionLabel(
                                    label: closedLabel,
                                    foregroundOpacity: currentToolName != nil ? 0.85 : 0.7,
                                    glowColor: indicatorColor
                                )
                            }
                        }
                    }
                    // The activity label anchors to the outer-left edge of its wing;
                    // only the right-side stats hug the physical notch.
                    .foregroundColor(showsTetherWings ? errorBrightColor : nil)
                    .frame(width: leftContentWidth, alignment: .leading)
                    .padding(.leading, leftEdgePadding)
                }

                // Unused width belongs between the outer-aligned content and the
                // physical notch, not before the content.
                if leftSlot < wingWidth {
                    Spacer().frame(width: wingWidth - leftSlot)
                }

                Spacer().frame(width: notchVM.closedNotchSize.width)

                if rightSlot < wingWidth {
                    Spacer().frame(width: wingWidth - rightSlot)
                }

                // Right wing - tool info or status
                if baseRightWingWidth > 0 {
                    Group {
                        if compact && !showsTetherWings {
                            if isKeyboardLocked {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(lockedTint)
                            } else if showsDone, let doneFlash {
                                DoneCheckmarkView(color: doneBlue)
                                    .id(doneFlash.id)
                            } else if showsTrailWing {
                                HStack(spacing: 6) {
                                    if geminiBeside { besideIcon }
                                    if let trailNumber { wingCount(trailNumber, color: trailColor) }
                                    trailWingIcons(trailAgent, count: 1, spreadsLeading: false, glowColor: trailColor)
                                }
                            } else if let wingNumber {
                                wingCount(wingNumber, color: leadToolShown || isLeadActive ? leadColor : trailColor)
                            }
                        } else if isKeyboardLocked {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(L("Locked", "Locked", "已锁定"))
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            .foregroundColor(lockedTint)
                        } else if showsDone, let doneFlash {
                            DoneCheckmarkView(color: doneBlue)
                                .id(doneFlash.id)
                        } else if showsQuestionOnRight {
                            wingWord(L("Answer", "Answer", "回答"),
                                     showsClaudeQuestionOnRight || !isCodexQuestionWait ? .orange : .blue)
                        } else if showsTrailWing {
                            // Mirror of the left wing: label, then the dot at the outer edge.
                            HStack(spacing: 6) {
                                if geminiBeside { besideIcon }
                                ClosedToolTransitionLabel(
                                    label: trailLabel,
                                    foregroundOpacity: trailTool != nil ? 0.85 : 0.7,
                                    glowColor: trailColor
                                )
                                trailWingIcons(trailAgent, count: trailWorkingCount, spreadsLeading: false, glowColor: trailColor)
                            }
                        } else if hasPermissionNeeded {
                            wingWord(L("Needs OK", "Needs OK", "待确认"), .orange)
                        } else if let leadTool, isLeadActive || codexActiveTool != nil {
                            // Left place's tool info
                            HStack(spacing: 4) {
                                if leadTool.isRunning {
                                    if let leadTurnStart { ClosedElapsedLabel(since: leadTurnStart) }
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                } else {
                                    Text(leadTool.duration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if let trailTool {
                            // Right place's tool info
                            HStack(spacing: 4) {
                                if trailTool.isRunning {
                                    if let trailTurnStart { ClosedElapsedLabel(since: trailTurnStart) }
                                    ProgressView()
                                        .scaleEffect(0.3)
                                        .frame(width: 8, height: 8)
                                } else {
                                    Text(trailTool.duration)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                        } else if isThinking {
                            HStack(spacing: 4) {
                                if let thinkingTurnStart { ClosedElapsedLabel(since: thinkingTurnStart) }
                                ProgressView()
                                    .scaleEffect(0.3)
                                    .frame(width: 8, height: 8)
                            }
                        } else if showsTetherWings {
                            Text(tetherRightLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(NotchPalette.ink.opacity(0.75))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                    .frame(width: baseRightWingWidth, alignment: .trailing)
                    .padding(.trailing, !hasOuterBadge && !showsTetherIcon && !showsMediaMini ? wingEdgePadding : 6)
                }
                if showsMediaWings {
                    MediaWaveform(style: .wing, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: mediaWingWidth, height: MediaWaveform.Style.wing.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, hasOuterBadge ? 6 : rightEdgePadding)
                        .transition(.opacity)
                }
                if showsTetherIcon {
                    Image(systemName: "personalhotspot")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(errorBrightColor)
                        .frame(width: 14)
                        .padding(.trailing, !hasOuterBadge && !showsMediaMini ? wingEdgePadding : 6)
                }
                if showsMediaMini {
                    MediaWaveform(style: .mini, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                                  color: nowPlayingMonitor.nowPlaying?.accent)
                        .frame(width: MediaWaveform.Style.mini.width, height: MediaWaveform.Style.mini.height)
                        .opacity(rightWingLayerOpacity)
                        .animation(WingFade.animation, value: rightWingLayerOpacity)
                        .padding(.trailing, hasOuterBadge ? 6 : wingEdgePadding)
                        .transition(.opacity.combined(with: .scale(scale: 0.5, anchor: .trailing)))
                }
                if !tally.isEmpty {
                    HStack(spacing: 3) {
                        AttentionSign(tally: tally, place: .closedNotch)
                        if tally.count > 1 { wingCount(tally.count, color: tally.tint) }
                    }
                    .frame(width: Self.signWidth(tally), alignment: .trailing)
                    .padding(.trailing, lowBattery == nil ? wingEdgePadding : 6)
                    .transition(.opacity)
                }
                if let lowBattery {
                    ClosedLowBatteryBadge(device: lowBattery, showsIcon: !showsBatteryWings)
                        .frame(width: ClosedLowBatteryBadge.width(showsIcon: !showsBatteryWings), alignment: .trailing)
                        .padding(.trailing, wingEdgePadding)
                }
            }
            .frame(width: totalWidth)
            .onChange(of: totalWidth, initial: true) { _, width in
                notchVM.updateClosedPresentationWidth(
                    width + cornerRadiusInsets.closed.bottom * 2
                )
            }
            .onAppear {
                if closedDisplayedLabel.isEmpty {
                    closedDisplayedLabel = sourceLabel
                } else if closedDisplayedLabel != sourceLabel {
                    scheduleClosedLabelTransition(to: sourceLabel)
                }
            }
            .onChange(of: sourceLabel) { _, label in
                scheduleClosedLabelTransition(to: label)
            }
            .opacity(closedJellyContentOpacity)
            .animation(.easeInOut(duration: 0.18), value: closedDisplayedLabel)
            // Same curve as the surface, so the content moves with the black edge.
            .animation(closedWingResizeAnimation, value: totalWidth)
            // Another agent joining or leaving moves Claude between the wings; animate it even if
            // the wings keep their width.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.72),
                       value: isSimultaneous)
            // The bars coming and going often leave the width as it is (the wings match the
            // wider side, the tool name while an agent works), and only a width change was
            // animated: music stopping dropped them in one frame (user, 2026-11-13).
            .animation(.easeOut(duration: 0.28), value: showsMediaMini)
            .animation(.easeOut(duration: 0.28), value: showsMediaWings)
            .animation(.easeOut(duration: 0.28), value: showsBatteryWings)
            .animation(.easeOut(duration: 0.28), value: tally)
        }
    }

    /// 紧凑侧翼's number: how many sessions of an agent are at work, in the agent's colour.
    private func wingCount(_ count: Int, color: Color) -> some View {
        Text("\(max(count, 1))")
            .font(.system(size: 10, weight: .semibold))
            .monospacedDigit()
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize()
    }

    /// The width `wingCount` draws at, with a point to spare.
    private static func wingCountWidth(_ count: Int) -> CGFloat {
        ceil(("\(max(count, 1))" as NSString).size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        ]).width) + 1
    }

    /// The message box, and how many from two on.
    private static func signWidth(_ tally: AttentionTally) -> CGFloat {
        AttentionSign.Place.closedNotch.width + (tally.count > 1 ? 3 + wingCountWidth(tally.count) : 0)
    }

    /// Answer and Needs OK in the full wings.
    private func wingWord(_ word: String, _ color: Color) -> some View {
        Text(word)
            .font(.system(size: 9, weight: .medium))
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize()
    }

    /// Let each wipe finish. Events arriving during it are coalesced to the newest
    /// label so rapid tool bursts stay current without making the effect invisible.
    private func scheduleClosedLabelTransition(to label: String) {
        if closedLabelTransitionTask != nil {
            pendingClosedLabel = label
            return
        }

        guard label != closedDisplayedLabel else { return }

        closedLabelTransitionTask = Task { @MainActor in
            var nextLabel = label

            while !Task.isCancelled {
                closedDisplayedLabel = nextLabel
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }

                guard let pending = pendingClosedLabel,
                      pending != closedDisplayedLabel else {
                    pendingClosedLabel = nil
                    break
                }

                pendingClosedLabel = nil
                nextLabel = pending
            }

            closedLabelTransitionTask = nil
        }
    }
}
