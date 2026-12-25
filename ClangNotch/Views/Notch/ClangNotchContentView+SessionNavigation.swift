import SwiftUI
import AppKit

/// Going from the notch to a session (`SessionWhereabouts`): what the dropdowns call it, its 세션
/// 화면, the title of the button that goes there, and the jump itself (or, for a session on an SSH
/// host, the acknowledgement that stands in for it).
extension ClangNotchContentView {
    /// "세션 이름 · 폴더", as its row has them; one of the two when the other is missing.
    func sessionLabel(_ source: AgentKind, _ sessionId: String) -> String {
        let folder = SessionWhereabouts.folder(source, sessionId)
        guard let name = SessionWhereabouts.name(source, sessionId) else { return folder.label }
        return folder == .none ? name : "\(name) · \(folder.label)"
    }

    /// The 세션 화면 of `target`, with what the notch can answer there.
    func sessionPage(_ target: SessionDetailTarget) -> some View {
        let leadsToApp = !acknowledgesOnly(target.agent, target.sessionId)
        let unseen = sessionsForYou.finished.filter { $0 != target }
        return SessionDetailView(
            target: target, manager: claudeCodeManager, codexManager: codexManager,
            onBack: { showSessionDetail(nil) },
            openTitle: openTitle(target.agent, target.sessionId),
            onOpen: {
                // 확인 on an SSH host's session: back to the list.
                guard leadsToApp else { return showSessionDetail(nil) }
                jump(to: target)
            },
            leadsToApp: leadsToApp,
            onLink: { follow($0, from: target) },
            question: question(of: target),
            nextStep: nextStep(of: target),
            note: permissionCenter.deliveryNote,
            unseenCount: unseen.count,
            onNextUnseen: { if let next = unseen.first { showSessionDetail(next) } }
        )
        .id(target.sessionId)
        // Its question or next step is on show here.
        .onChange(of: [question(of: target)?.id, nextStep(of: target)?.request.id], initial: true) { _, shown in
            shown.compactMap(\.self).forEach(attention.putAway)
        }
    }

    private func question(of target: SessionDetailTarget) -> SessionDetailQuestion? {
        switch target.agent {
        case .claude:
            claudeCodeManager.sessionStates[target.sessionId]?.pendingInputRequests.first { !$0.isWrapUp }.map {
                SessionDetailQuestion(id: $0.id, questions: $0.questions, onSubmit: claudeQuestionAnswer(for: $0), isAnswered: isAnswered($0))
            }
        case .codex:
            codexManager.sessionStates[target.sessionId]?.pendingInputRequest.map {
                SessionDetailQuestion(id: $0.id, questions: $0.questions, onSubmit: codexQuestionAnswer(for: $0), isAnswered: isAnswered($0))
            }
        case .gemini: nil
        }
    }

    private func nextStep(of target: SessionDetailTarget) -> SessionDetailNextStep? {
        guard target.agent == .claude, let request = claudeCodeManager.sessionStates[target.sessionId]?.nextStep else { return nil }
        return SessionDetailNextStep(request: request, onPick: nextStepAnswer(for: request, sessionId: target.sessionId),
                                     onReply: nextStepReply(for: request, sessionId: target.sessionId),
                                     sending: permissionCenter.nextStepsOnTheWay[target.sessionId],
                                     onDismiss: { claudeCodeManager.withdrawInputRequest(id: request.id) })
    }

    /// A link in a session's reply: a page in the browser, another conversation in its app, a file
    /// in Finder (shown, never run). What only the session's own app can show opens there.
    private func follow(_ url: URL, from target: SessionDetailTarget) {
        let folders = [SessionWhereabouts.path(target.agent, target.sessionId),
                       claudeCodeManager.sessionStates[target.sessionId]?.cwd ?? ""].filter { !$0.isEmpty }
        // On an SSH host its files are not this Mac's, and there is no app to go to.
        let elsewhere = acknowledgesOnly(target.agent, target.sessionId)
        switch ReplyLink(url, folders: folders) {
        case .page(let page): NSWorkspace.shared.open(page)
        case .conversation(let id): SessionAppLauncher.open(.claude, at: SessionAppLauncher.claudeLink(session: id))
        case .file where elsewhere, .inApp where elsewhere: return
        case .file(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
        case .inApp: focusSession(target.agent, target.sessionId)
        }
        closeNotch()
    }

    /// "터미널 열기" or "GUI 열기", by where the session runs; "확인" for one on an SSH host.
    func openTitle(_ source: AgentKind, _ sessionId: String) -> String {
        (SessionWhereabouts.destination(source, sessionId) ?? .terminal).openTitle
    }

    /// 확인 on an SSH host's question: the question goes, and so does the approval mark Claude
    /// Code raises alongside it (a `permission_prompt` notification), which otherwise stayed in
    /// the wing as Needs OK.
    func acknowledgeClaude(_ requestId: String, sessionId: String) {
        claudeCodeManager.dismissInputRequest(id: requestId)
        claudeCodeManager.dismissPermission(sessionId: sessionId)
        unseen.see([sessionId], "acknowledged")
    }

    func acknowledgeCodex(_ requestId: String, sessionId: String) {
        codexManager.dismissInputRequest(id: requestId)
        unseen.see([sessionId], "acknowledged")
    }

    /// The session runs on an SSH host: its button has nowhere to go and only clears the notice.
    func acknowledgesOnly(_ source: AgentKind, _ sessionId: String) -> Bool {
        SessionWhereabouts.destination(source, sessionId)?.acknowledgesOnly == true
    }

    /// Goes to the session, wherever it runs.
    func focusSession(_ source: AgentKind, _ sessionId: String) {
        dropWaitingFinish(of: sessionId)
        Task { await SessionWhereabouts.open(source, sessionId) }
    }

    /// The user goes to the session: the card of its last finish, if it waits its turn, has nothing
    /// left to tell.
    func dropWaitingFinish(of sessionId: String) {
        pendingDoneNotices.removeAll { $0.turn.sessionId == sessionId }
    }

    /// From the open panel to the session, and the panel folds behind it.
    func jump(to session: SessionDetailTarget) {
        focusSession(session.agent, session.sessionId)
        closeNotch()
    }

    // MARK: - 等你 and 没看

    /// Whom the message box (`AttentionSign`) speaks for. Red: those that wait on the user, then
    /// those an error stopped while they looked elsewhere. The green dot: the rest of 没看
    /// (`UnseenFinishes`), the latest first.
    var sessionsForYou: (waiting: [SessionDetailTarget], finished: [SessionDetailTarget]) {
        let waiting = waitingOnYou
        let asking = Set(waiting.map(\.sessionId))
        let ended = unseen.rows.filter { !asking.contains($0.key) }.sorted { $0.value.end.at > $1.value.end.at }
        func targets(failed: Bool) -> [SessionDetailTarget] {
            ended.filter { $0.value.end.failed == failed }.map { SessionDetailTarget(agent: $0.value.agent, sessionId: $0.key) }
        }
        return (waiting + targets(failed: true), targets(failed: false))
    }

    /// On the closed notch. With 显示权限提示 off a permission alone isn't told there.
    var closedTally: AttentionTally {
        let (waiting, finished) = sessionsForYou
        let told = settings.showPermissionIndicator ? waiting : waiting.filter { session in
            switch session.agent {
            case .claude: claudeCodeManager.sessionStates[session.sessionId].map { !$0.needsPermission || $0.asksMidTurn } ?? true
            case .codex: codexManager.sessionStates[session.sessionId]?.needsPermission != true
            case .gemini: true
            }
        }
        return AttentionTally(waiting: told.count, finished: finished.count)
    }

    /// The message box's click. What waits on the user is theirs to do where the session lives:
    /// its one session opens there. News is read here, in its 세션 화면, and is no news any more
    /// (the user, 2026-12-24); a click on the reply there goes to the app. Several light up in the
    /// list to pick from, and so does one that is nowhere to open any more.
    func go(to sessions: [SessionDetailTarget], news: Bool) {
        guard sessions.count == 1, let session = sessions.first else { return pointOut(sessions) }
        guard !news else { return showSessionDetail(session) }
        Task {
            if await SessionWhereabouts.open(session.agent, session.sessionId, onlyIfFound: true) {
                dropWaitingFinish(of: session.sessionId)
                // Not a card that came down once the pointer had left the panel.
                if notchVM.notchState == .open { closeNotch() }
            } else {
                pointOut(sessions)
            }
        }
    }

    private func pointOut(_ sessions: [SessionDetailTarget]) {
        SessionSearchModel.shared.isOpen = false
        SessionSearchModel.shared.leftWords = nil
        if activeMode != .ai {
            withAnimation(modeSwitchAnimation) { expandedMode = .ai }
        } else {
            showSessionDetail(nil)
        }
        let shown = PointedOutRows(rows: Set(sessions.map(\.sessionId)))
        pointedOut = shown
        Task {
            // Long enough for the list to come in and the rows to light up; the next opening of
            // the notch mustn't do it again.
            try? await Task.sleep(for: .seconds(2))
            if pointedOut == shown { pointedOut = nil }
        }
    }

    /// The session as the list has it, for the message box's help.
    func shortName(_ session: SessionDetailTarget) -> String {
        Self.shortened(SessionWhereabouts.name(session.agent, session.sessionId)
                       ?? SessionWhereabouts.folder(session.agent, session.sessionId).label, to: 24)
    }

    /// What the message box counts it for: what it waits for, else how it ended.
    func news(of session: SessionDetailTarget) -> String {
        let end = unseen.rows[session.sessionId]?.end
        guard end?.failed != true else { return L("오류로 멈춤", "stopped on an error", "出错停下了") }
        let answer = L("답변 대기", "waiting for your answer", "等你回答")
        let permission = L("권한 승인 대기", "waiting for your permission", "等你批准权限")
        var standing = SessionStanding.done
        var left: String?
        switch session.agent {
        case .claude:
            guard let state = claudeCodeManager.sessionStates[session.sessionId] else { break }
            if state.needsPermission { return permission }
            if state.asksMidTurn { return answer }
            if state.isAwaitingInput { return L("다음 단계 선택 대기", "waiting for your next step", "等你选下一步") }
            (standing, left) = (state.standing, state.ending.line)
        case .codex:
            guard let state = codexManager.sessionStates[session.sessionId] else { break }
            if state.needsPermission { return permission }
            if state.pendingInputRequest != nil { return answer }
            (standing, left) = (state.standing, state.ending.line)
        case .gemini:
            guard let state = geminiManager.sessionStates[session.sessionId] else { break }
            (standing, left) = (state.standing, state.ending.line)
        }
        if end?.brokeOff == true, !standing.waitsOnYou { return L("도중에 끊김", "broke off", "中断了") }
        return left.map { Self.shortened($0, to: 40) } ?? L("완료, 아직 안 봄", "finished, not seen yet", "完成了，没看")
    }

    private static func shortened(_ text: String, to limit: Int) -> String {
        text.count > limit ? text.prefix(limit) + "…" : text
    }
}
