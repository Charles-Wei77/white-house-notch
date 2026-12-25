import SwiftUI
import AppKit

/// The dropdowns under the closed notch other than the question's, and the order they take
/// turns in: the permission request, the 待签法案, the speed test, the tethering warning, the
/// 완료 드롭다운 (with the wings' Done flash a finished turn also gets) and the attached player.
/// `peekHeader` and `peekContent` pick the one on screen; `foldPeek` and `restorePeek` hand the
/// notch from one to the next.
extension ClangNotchContentView {
    @ViewBuilder
    var peekHeader: some View {
        Group {
            if showDecisionNotice || showQuestionNotice {
                Color.clear
            } else if showSpeedNotice {
                SpeedPeekHeader(manager: speedTest)
            } else if let tetherPlaceName {
                TetherPeekHeader(placeName: tetherPlaceName)
            } else if doneNotice == nil, mediaNotice != nil {
                // The attached player's close button, in the free space right of the camera, on
                // the notch's own colour, while the cursor is on the notch (user, 2026-11-18).
                HStack {
                    Spacer()
                    Button { dismissMediaNotice() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(NotchPalette.ink.opacity(0.7))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(theme.surface ?? .black))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L("닫기", "Close", "关闭"))
                    .scaleEffect(notchHovered ? 1 : 0.4)
                    .opacity(notchHovered ? 1 : 0)
                    .allowsHitTesting(notchHovered)
                    .animation(.spring(response: 0.3, dampingFraction: 0.65), value: notchHovered)
                }
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    var peekContent: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                permissionDropdown(item)
            } else if showBillNotice, let card = autoloop.billQueue.first ?? shownBill {
                billDropdown(card)
            } else if showQuestionNotice {
                questionContent
            } else if showSpeedNotice {
                SpeedPeekContent(manager: speedTest)
            } else if let tetherPlaceName {
                TetherPeekContent(placeName: tetherPlaceName)
            } else if let doneNotice {
                doneDropdown(doneNotice)
            } else if let mediaNotice {
                mediaDropdown(nowPlayingMonitor.nowPlaying ?? mediaNotice)
            }
        }
    }

    /// 측정 중에 노치를 빠져나오면, 진행 상황을 닫힌 노치 아래 드롭다운으로 이어 보여준다.
    /// 펼친 상태에선 Speed 탭이 같은 내용을 이미 보여주므로 띄우지 않는다.
    func handleSpeedNotchState(_ state: NotchState) {
        switch state {
        case .open:
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            showSpeedNotice = false
        case .closed:
            guard speedTest.isRunning else {
                showSpeedNotice = false
                return
            }
            guard !showSpeedNotice else { return }
            showSpeedNotice = true
            // 닫히는 애니메이션이 끝난 뒤에 내려와야 크기가 튀지 않는다.
            speedPeekTask?.cancel()
            speedPeekTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard showSpeedNotice, notchVM.notchState == .closed else { return }
                    resetClosedJellyReveal()
                    // What came while the panel was open and still waits goes first.
                    restorePeek()
                }
            }
        case .peeking:
            break
        }
    }

    func handleSpeedPhase(_ phase: SpeedTestPhase) {
        guard showSpeedNotice else { return }
        switch phase {
        case .finished, .failed:
            scheduleSpeedNoticeDismiss()
        case .idle:
            // 사용자가 취소했다 — 결과가 없으니 곧장 접는다.
            dismissSpeedNotice()
        case .ping, .download, .upload:
            break
        }
    }

    /// 결과를 읽을 시간(설정 › 노치 › 드롭다운 머무는 시간)을 주고 드롭다운을 접는다.
    private func scheduleSpeedNoticeDismiss() {
        speedDismissTask?.cancel()
        speedDismissTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsSpeed)))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissSpeedNotice() }
        }
    }

    func dismissSpeedNotice() {
        speedPeekTask?.cancel()
        speedDismissTask?.cancel()
        showSpeedNotice = false
        if notchVM.notchState == .peeking {
            restorePeek()
        }
    }

    /// Only drops from a closed notch: an open panel or another notice already owns the
    /// space, and the monitor repeats the alert while tethering continues.
    func triggerTetherNotice(_ placeName: String) {
        guard notchVM.notchState == .closed, !showQuestionNotice, !showSpeedNotice,
              !showDecisionNotice, !decisionWaits, doneNotice == nil else { return }
        tetherPlaceName = placeName
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: 64)
        tetherNoticeTask?.cancel()
        tetherNoticeTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsTether) + Self.peekSettleTime))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { dismissTetherNotice() }
            }
        }
    }

    func dismissTetherNotice() {
        tetherNoticeTask?.cancel()
        let wasShowing = tetherPlaceName != nil
        tetherPlaceName = nil
        // A notice that dropped in on top owns the peek now; leave closing it to that notice.
        if wasShowing, notchVM.notchState == .peeking,
           !showQuestionNotice, !showSpeedNotice, !showDecisionNotice, doneNotice == nil {
            restorePeek()
        }
    }

    // MARK: - 권한 드롭다운 / 완료 드롭다운

    func agentAccent(_ agent: AgentKind) -> Color {
        glow(of: agent).glow
    }

    /// Close the displayed request only. Hand back the decision without changing focus.
    func closePermission(_ item: PermissionRequestItem) {
        guard permissionCenter.queue.first?.id == item.id else { return }
        permissionCenter.close(item)
    }

    func permissionDropdown(_ item: PermissionRequestItem, expanded: Bool? = nil) -> some View {
        PermissionDropdownView(
            item: item, position: 1, total: permissionCenter.queue.count, accent: agentAccent(item.agent),
            inTerminal: item.sessionId.flatMap { SessionWhereabouts.destination(item.agent, $0) }?.isTerminal ?? false,
            expanded: expanded ?? (expandedPermission == item.id),
            onExpand: {
                expandedPermission = item.id
                notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(item, expanded: true), width: permissionNotchWidth),
                             width: permissionNotchWidth)
            },
            onClose: { closePermission(item) }
        ) { decision in
            guard permissionCenter.queue.first?.id == item.id else { return }
            permissionCenter.decide(item.id, decision)
            // "In terminal" also brings that terminal forward, where the prompt will be.
            if decision == .terminal, let sessionId = item.sessionId {
                focusSession(item.agent, sessionId)
                // From its card in the open panel, which folds behind it.
                if notchVM.notchState == .open { closeNotch() }
            }
        }
        .id(item.id) // A new request must never inherit the previous scroll position or read state.
    }

    private func mediaDropdown(_ playing: NowPlaying) -> some View {
        MediaDropdownCardContent(playing: playing, visible: true, attached: true)
            .frame(height: 126)
    }

    /// Something started playing, with 노치에 붙음 chosen (`NowPlayingMonitor.showAttached`).
    /// It doesn't push out another dropdown: into a closed notch only, else it isn't shown. Up
    /// already, it follows the new track in place and its time doesn't start over.
    func showMediaNotice(_ playing: NowPlaying) -> Bool {
        if mediaNotice != nil, notchVM.notchState == .peeking {
            mediaNotice = playing
            return true
        }
        guard notchVM.notchState == .closed, !foldingPeek, !hasNoticeAfter(), !decisionWaits else { return false }
        mediaNotice = playing
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: peekHeight(for: mediaDropdown(playing), width: mediaNotchWidth),
                     width: mediaNotchWidth)
        startMediaClock(after: Double(settings.foldSecondsMedia) + Self.peekSettleTime)
        return true
    }

    /// As `startDoneClock`.
    private func startMediaClock(after seconds: Double) {
        mediaNoticeUntil = Date().addingTimeInterval(seconds)
        scheduleMediaNoticeDismiss(after: seconds)
        if notchHovered { mediaNoticeTask?.cancel() }
    }

    func scheduleMediaNoticeDismiss(after seconds: Double) {
        mediaNoticeTask?.cancel()
        mediaNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissMediaNotice() }
        }
    }

    /// The camera's own spot opens the notch even with the attached player down, as with the
    /// card (user, 2026-11-18): resting there for the usual open delay folds the player and opens.
    /// Only with 碰到展开; with 点击展开 a click on the player opens it (the tap gesture).
    func watchHousing() {
        housingWatch?.cancel()
        housingWatch = Task { @MainActor in
            var since: Date?
            while !Task.isCancelled, mediaNotice != nil, notchVM.notchState == .peeking {
                if let screen = NotchDetector.notchScreen {
                    let mouse = NSEvent.mouseLocation
                    let size = notchVM.closedNotchSize
                    let onHousing = abs(mouse.x - screen.frame.midX) <= size.width / 2 && mouse.y >= screen.frame.maxY - size.height
                    if onHousing {
                        let start = since ?? Date()
                        since = start
                        if Date().timeIntervalSince(start) >= settings.notchOpenDelay {
                            mediaNoticeTask?.cancel()
                            mediaNotice = nil
                            if settings.notchHapticsEnabled { TrackpadHaptics.tap(strength: settings.notchHapticStrength) }
                            openSelectedMode()
                            return
                        }
                    } else {
                        since = nil
                    }
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    func dismissMediaNotice() {
        housingWatch?.cancel()
        mediaNoticeTask?.cancel()
        guard let notice = mediaNotice else { return }
        if notchVM.notchState == .peeking, !hasNoticeAfter(media: true) {
            foldPeek { if mediaNotice == notice { mediaNotice = nil } }
            return
        }
        mediaNotice = nil
        restorePeek()
    }

    private func doneDropdown(_ notice: DoneNotice) -> some View {
        DoneDropdownView(
            agent: notice.source,
            projectName: notice.projectName, turn: notice.turn, accent: agentAccent(notice.source),
            openTitle: openTitle(notice.source, notice.turn.sessionId)
        ) {
            // Fold first, then switch apps: doing both at once cut the fold off mid-way.
            dismissDoneNotice()
            // 확인 on an SSH host's session: folding is all there is.
            guard !acknowledgesOnly(notice.source, notice.turn.sessionId) else {
                unseen.see([notice.turn.sessionId], "acknowledged")
                return
            }
            Task {
                try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                await MainActor.run { focusSession(notice.source, notice.turn.sessionId) }
            }
        }
    }

    /// Height a dropdown needs below the closed notch at the given dropdown width.
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat {
        let content = view
            .frame(width: width - expandedNotchInset * 2)
            .fixedSize(horizontal: false, vertical: true)
        return ceil(NSHostingView(rootView: content).fittingSize.height) + 12
    }

    /// Requests come and go on their own (answered, timed out, or answered in Claude's
    /// own prompt); the dropdown follows the oldest one still waiting.
    func handlePermissionQueue(_ queue: [PermissionRequestItem]) {
        if let first = queue.first {
            // Behind the open panel too, where its card is in the Agents tab.
            if first.id != shownPermission?.id { NotchSounds.playAttention(for: first.sessionId) }
            shownPermission = first
            guard notchVM.notchState != .open else { return }
            showPermissionNotice = true
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(first), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if showPermissionNotice {
            if notchVM.notchState == .peeking, !hasNoticeAfter(permission: true) {
                foldPeek {
                    // A request that arrived meanwhile owns the dropdown now.
                    guard permissionCenter.queue.isEmpty else { return }
                    showPermissionNotice = false
                    shownPermission = nil
                }
                return
            }
            showPermissionNotice = false
            shownPermission = nil
            // Closed too: a question that came behind it has no other way down.
            restorePeek()
        }
    }

    // MARK: - 待签法案 (agent-autoloop)

    private func billDropdown(_ card: AutoloopCard) -> some View {
        let queue = autoloop.billQueue
        return BillDropdownView(
            card: card,
            position: (queue.firstIndex(where: { $0.id == card.id }) ?? 0) + 1,
            total: max(queue.count, 1),
            receipt: autoloop.receipts[card.id],
            withdrawal: autoloop.withdrawing[card.id],
            origin: autoloop.origins[card.id],
            onSign: { autoloop.sign(card, option: $0) },
            onAnnotate: { text in
                autoloop.annotate(card, text: text)
                typedLineSent()
            },
            onDefer: { autoloop.defer_(card) },
            onWithdraw: { BillWithdrawals.shared.withdraw(card: card, reason: nil) },
            onUndoWithdraw: { BillWithdrawals.shared.undoCard(card.id) },
            precedent: autoloop.precedents[card.id],
            planOpen: autoloop.openPlans.contains(card.id),
            onTogglePlan: { autoloop.togglePlan(card) },
            onRemember: autoloop.canRemember(card) ? { autoloop.remember(card) } : nil
        )
        .id(card.id)
    }

    /// The bill on screen got taller or shorter: fit the dropdown to it again.
    func refitBill() {
        if showBillNotice, !showPermissionNotice, !autoloop.billQueue.isEmpty {
            handleBillQueue(autoloop.billQueue)
        }
    }

    /// A permission or a bill that waits, shown yet or not: one that came behind the open panel is
    /// first in line once the panel has folded (`restorePeek`), and what comes during the fold
    /// doesn't go ahead of it.
    var decisionWaits: Bool { !permissionCenter.queue.isEmpty || !autoloop.billQueue.isEmpty }

    /// Mirrors `handlePermissionQueue`: a new ask card drops the notch the way a Claude
    /// permission request does; a permission request keeps the dropdown first.
    func handleBillQueue(_ queue: [AutoloopCard]) {
        if let first = queue.first {
            guard !showPermissionNotice, permissionCenter.queue.isEmpty else { return }
            if first.id != shownBill?.id { NotchSounds.playAttention(for: nil) }
            shownBill = first
            guard notchVM.notchState != .open else { return }
            showBillNotice = true
            resetClosedJellyReveal()
            // A little spare under the 批示 row, which measures short off screen.
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: billDropdown(first), width: permissionNotchWidth) + 10,
                         width: permissionNotchWidth, upTo: expandedQuestionSize().height)
        } else if showBillNotice {
            if notchVM.notchState == .peeking, !hasNoticeAfter(bill: true) {
                foldPeek {
                    guard autoloop.billQueue.isEmpty else { return }
                    showBillNotice = false
                    shownBill = nil
                }
                return
            }
            showBillNotice = false
            shownBill = nil
            restorePeek()
        }
    }

    /// Whether anything still wants the dropdown once the given notice is gone.
    private func hasNoticeAfter(permission: Bool = false, bill: Bool = false, done: Bool = false, media: Bool = false) -> Bool {
        (!permission && showPermissionNotice) || (!bill && showBillNotice) || showQuestionNotice || showSpeedNotice
            || tetherPlaceName != nil || (!done && doneNotice != nil) || !pendingDoneNotices.isEmpty
            || (!media && mediaNotice != nil)
    }

    /// Folds the dropdown with its content still in it and clears that content once it's
    /// tucked away; clearing first left the dropdown empty for the whole close.
    /// The clear is followed by `restorePeek()`: a notice that came during the fold (or one
    /// the fold's notice was hiding) would otherwise never come down, and a dropdown re-dropped
    /// for the notice being cleared would be left empty (both found by a model of these
    /// handlers, 2026-11-17).
    private func foldPeek(then clear: @escaping () -> Void) {
        foldingPeek = true
        notchVM.fold()
        Task {
            try? await Task.sleep(for: .seconds(dropdownFoldDuration))
            await MainActor.run {
                clear()
                foldingPeek = false
                restorePeek()
            }
        }
    }

    /// Re-fits the dropdown to whichever notice still holds it, highest priority first,
    /// or closes it. Every notice that goes away comes through here, so none of them can
    /// close the notch out from under another (or leave it stuck open, empty).
    /// Not while the panel is open: what waits stays waiting, and the look 400 ms after the
    /// close brings it down. A fold that landed behind a panel opened mid-fold took the waiting
    /// Done, and it timed out unseen (Codex, 2026-12-10).
    func restorePeek() {
        guard notchVM.notchState != .open else { return }
        // The queue, not showPermissionNotice: a request that came while the panel was open was never shown.
        if !permissionCenter.queue.isEmpty {
            handlePermissionQueue(permissionCenter.queue)
        } else if !autoloop.billQueue.isEmpty {
            handleBillQueue(autoloop.billQueue)
        } else if showQuestionNotice, let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if showQuestionNotice, let request = codexInputRequest {
            triggerCodexInputNotice(request)
        } else if showSpeedNotice {
            // 측정이 끝나면 직접 접으므로, 여기 시간제한은 멈춘 측정용 안전장치다.
            notchVM.peek(duration: 90)
        } else if tetherPlaceName != nil {
            notchVM.peek(duration: nil, additionalHeight: 64)
        } else if let doneNotice {
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(doneNotice), width: permissionNotchWidth),
                         width: permissionNotchWidth)
            // Under the card that covered it its time ran on: it starts again.
            startDoneClock(after: Double(settings.foldSecondsDone))
        } else if !pendingDoneNotices.isEmpty, ui.isVisible {
            // Nor one answered, put away or closed by hand while it waited: nothing waits there now.
            let waiting = Set(waitingOnYou.map(\.sessionId))
            pendingDoneNotices.removeAll {
                Date().timeIntervalSince($0.at) >= Self.doneNoticeKeep || !waiting.contains($0.turn.sessionId)
            }
            if pendingDoneNotices.isEmpty {
                notchVM.fold()
            } else {
                showDoneNotice(pendingDoneNotices.removeFirst())
            }
        } else if let mediaNotice {
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: mediaDropdown(mediaNotice), width: mediaNotchWidth),
                         width: mediaNotchWidth)
        } else if notchVM.notchState == .peeking {
            notchVM.fold()
        }
    }

    /// Only a closed notch shows it: the open panel already lists the session, and a
    /// dropdown covers the wings. A second finish within 3s replays it and restarts the clock.
    private func showDoneFlash(_ source: AgentKind, turn: CompletedTurn? = nil) {
        guard notchVM.notchState == .closed else { return }
        doneFlash = DoneFlash(source: source, turn: turn)
        // The turn's end can drop the surface a pass before doneFlash holds it up.
        cancelClosedJellyDismiss()
        doneFlashTask?.cancel()
        doneFlashTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { doneFlash = nil }
            }
        }
    }

    /// A turn that ended: what it leaves to the user rings and comes down, one that is simply done
    /// gets the tick on the wing (`AttentionRule.finish`). In the open panel its row says it, and
    /// only what is left to the user still rings.
    func handleCompletedTurn(_ turn: CompletedTurn, _ source: AgentKind) {
        // The program that ran it reads its end itself.
        guard !isProgram(source, turn.sessionId) else { return }
        let conversation = AttentionGate.conversation(for: source, sessionId: turn.sessionId)
        Task {
            var onScreen: Bool?
            if let conversation { onScreen = await attention.isOnScreen(conversation) }
            let isOpen = notchVM.notchState == .open
            if isOpen, sessionDetail?.sessionId == turn.sessionId { onScreen = true }
            let finish = AttentionRule.finish(
                onScreen: onScreen, appInFront: SessionWhereabouts.isAppInFront(source, turn.sessionId),
                nextStepBox: source == .claude && claudeCodeManager.sessionStates[turn.sessionId]?.endsOnNextStep == true,
                ending: turn.ending)
            guard finish != .nothing else {
                AttentionLog.write("held: done \(turn.id.uuidString.suffix(8)), "
                                   + (onScreen == true ? "its conversation is on screen" : "it goes on by itself"))
                return
            }
            // A message the user had queued follows in the same moment: what this one asked is answered.
            guard turn.leftOpen == nil || !SessionWhereabouts.isWorking(source, turn.sessionId) else {
                AttentionLog.write("held: done \(turn.id.uuidString.suffix(8)), it is at work again")
                return
            }
            let leftToUser = finish != .wing || turn.leftOpen != nil
            guard leftToUser || !isOpen else { return }
            if leftToUser {
                NotchSounds.playAttention(for: turn.sessionId)
            } else {
                NotchSounds.playDone(for: turn.sessionId)
            }
            if settings.doneHapticsEnabled, !NotchSounds.isMuted(turn.sessionId) {
                TrackpadHaptics.tap(strength: settings.notchHapticStrength)
            }
            guard !isOpen else { return }
            switch finish {
            case .card: letDownDone(turn, source)
            case .wing: showDoneFlash(source, turn: turn)
            case .box, .nothing: break
            }
        }
    }

    private func isProgram(_ source: AgentKind, _ sessionId: String) -> Bool {
        switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.origin?.kind == .program
        case .codex: codexManager.sessionStates[sessionId]?.isProgram == true
        case .gemini: geminiManager.sessionStates[sessionId]?.isProgram == true
        }
    }

    /// The notch shows again after a full-screen app or Mission Control: a finish that came meanwhile
    /// comes down now, and one that was down starts its time again.
    func notchBackOnScreen() {
        guard !foldingPeek, doneNotice != nil || !pendingDoneNotices.isEmpty else { return }
        restorePeek()
    }

    /// Now, or in its turn when another dropdown holds the notch or nobody can see it.
    private func letDownDone(_ turn: CompletedTurn, _ source: AgentKind) {
        let notice = DoneNotice(source: source, turn: turn, projectName: sessionLabel(source, turn.sessionId))
        // Behind another session's finish too: it had only just come down.
        let behindAnotherFinish = doneNotice.map { $0.turn.sessionId != turn.sessionId } == true
        if showDecisionNotice || decisionWaits || showQuestionNotice || showSpeedNotice || tetherPlaceName != nil
            || behindAnotherFinish || !ui.isVisible {
            pendingDoneNotices.removeAll { $0.turn.sessionId == notice.turn.sessionId }
            pendingDoneNotices.append(notice)
        } else {
            showDoneNotice(notice)
        }
    }

    private func showDoneNotice(_ notice: DoneNotice) {
        doneFlashTask?.cancel()
        doneFlash = nil
        doneNotice = notice
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(notice), width: permissionNotchWidth),
                     width: permissionNotchWidth)
        // 설정 › 노치 › 드롭다운 머무는 시간, from when it is all the way down.
        startDoneClock(after: Double(settings.foldSecondsDone) + Self.peekSettleTime)
    }

    /// A pointer that is there already holds the card, as one that comes to it does.
    private func startDoneClock(after seconds: Double) {
        doneNoticeUntil = Date().addingTimeInterval(seconds)
        scheduleDoneNoticeDismiss(after: seconds)
        if notchHovered { doneNoticeTask?.cancel() }
    }

    /// How long a dropdown takes to come all the way down (`notchOpenSpring`); its time to stay
    /// is counted from there, as the AirPods card's is.
    private static let peekSettleTime: Double = 0.5

    func scheduleDoneNoticeDismiss(after seconds: Double) {
        doneNoticeTask?.cancel()
        doneNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { endDoneNotice() }
        }
    }

    /// Its time is up. With a permission, a bill or a question down over it, or the notch hidden for a
    /// full-screen app, it waits its turn again (`doneNoticeKeep`) instead of going unseen.
    private func endDoneNotice() {
        guard let notice = doneNotice, showDecisionNotice || showQuestionNotice || !ui.isVisible else { return dismissDoneNotice() }
        doneNotice = nil
        if !pendingDoneNotices.contains(where: { $0.turn.sessionId == notice.turn.sessionId }) {
            pendingDoneNotices.append(notice)
        }
        if !ui.isVisible { restorePeek() }
    }

    func dismissDoneNotice() {
        doneNoticeTask?.cancel()
        guard let notice = doneNotice else { return }
        if notchVM.notchState == .peeking, !hasNoticeAfter(done: true) {
            foldPeek { if doneNotice == notice { doneNotice = nil } }
            return
        }
        doneNotice = nil
        restorePeek()
    }
}
