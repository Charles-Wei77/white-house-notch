import SwiftUI
import AppKit

/// Going from the notch to a session (`SessionWhereabouts`): its name and folder as the dropdowns
/// print them, the title of the button that goes there, and the jump itself (or, for a session on
/// an SSH host, the acknowledgement that stands in for it).
extension ClangNotchContentView {
    /// "세션 이름 · 폴더", or just the folder while the session has no name.
    func sessionLabel(_ source: AgentKind, _ sessionId: String) -> String {
        [sessionTitle(source, sessionId), projectName(source, sessionId)].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func sessionTitle(_ source: AgentKind, _ sessionId: String) -> String? {
        switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.title
        case .codex: codexManager.threadNames[sessionId]
        case .gemini: geminiManager.availableSessions.first { $0.id == sessionId }?.title
        }
    }

    private func projectName(_ source: AgentKind, _ sessionId: String) -> String {
        let cwd: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.cwd
        case .codex: codexManager.availableSessions.first { $0.id == sessionId }?.cwd
        case .gemini: geminiManager.availableSessions.first { $0.id == sessionId }?.cwd
        }
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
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
        Task { await SessionWhereabouts.open(source, sessionId) }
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
            guard session.agent == .claude, let state = claudeCodeManager.sessionStates[session.sessionId] else { return true }
            return !state.needsPermission || state.asksMidTurn
        }
        return AttentionTally(waiting: told.count, finished: finished.count)
    }

    /// The message box's click. Its one session opens where it lives; several light up in the list
    /// for the user to pick, and so does one that is nowhere to open any more.
    func go(to sessions: [SessionDetailTarget]) {
        guard sessions.count == 1, let session = sessions.first else { return pointOut(sessions) }
        open(session) { pointOut(sessions) }
    }

    /// Opens the session itself, else `otherwise`.
    func open(_ session: SessionDetailTarget, otherwise: @escaping () -> Void) {
        Task {
            if await SessionWhereabouts.open(session.agent, session.sessionId, onlyIfFound: true) {
                notchVM.close()
            } else {
                otherwise()
            }
        }
    }

    private func pointOut(_ sessions: [SessionDetailTarget]) {
        SessionSearchModel.shared.isOpen = false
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
        let name = session.agent == .claude ? claudeCodeManager.sessionStates[session.sessionId]?.name
            : sessionTitle(session.agent, session.sessionId)
        return Self.shortened(name.flatMap { $0.isEmpty ? nil : $0 } ?? projectName(session.agent, session.sessionId), to: 24)
    }

    /// What the message box counts it for: what it waits for, else how it ended.
    func news(of session: SessionDetailTarget) -> String {
        let answer = L("답변 대기", "waiting for your answer", "等你回答")
        var left: String?
        switch session.agent {
        case .claude:
            guard let state = claudeCodeManager.sessionStates[session.sessionId] else { break }
            if state.needsPermission { return L("권한 승인 대기", "waiting for your permission", "等你批准权限") }
            if state.asksMidTurn { return answer }
            if state.isAwaitingInput { return L("다음 단계 선택 대기", "waiting for your next step", "等你选下一步") }
            if state.standing == .asked { left = state.result }
        case .codex:
            guard let state = codexManager.sessionStates[session.sessionId] else { break }
            if state.pendingInputRequest != nil { return answer }
            if state.standing == .asked { left = state.result }
        case .gemini: left = geminiManager.sessionStates[session.sessionId]?.leftOpen
        }
        if let left { return Self.shortened(left, to: 40) }
        return unseen.rows[session.sessionId]?.end.failed == true
            ? L("오류로 멈춤", "stopped on an error", "出错停下了")
            : L("완료, 아직 안 봄", "finished, not seen yet", "完成了，没看")
    }

    private static func shortened(_ text: String, to limit: Int) -> String {
        text.count > limit ? text.prefix(limit) + "…" : text
    }
}
