import AppKit
import Combine
import UserNotifications

/// A tool approval waiting on the 권한 드롭다운.
struct PermissionRequestItem: Identifiable, Equatable {
    let id = UUID()
    let agent: AgentKind
    /// The watched session's id in its manager, when the transcript is one we watch.
    let sessionId: String?
    let projectName: String
    let toolName: String
    /// The command, file or URL being asked about, as the 권한 드롭다운 shows it.
    let text: PermissionText
    /// Signs of danger; any of them keeps 허용 off in the notch.
    let risks: [PermissionRisk]
    let receivedAt: Date
    /// The session's permission mode as the hook gave it ("default", "acceptEdits", "plan", …):
    /// why this one is being asked at all. nil when the hook didn't say.
    var mode: String? = nil
    var turnID: String? = nil
    var toolID: String? = nil

    /// The Claude app's request for the screen: only the app takes an answer to it, and the notch
    /// can no more than tell of it and lead there.
    var isAskedByTheApp: Bool { ClaudeToolExecution.screenRequests.contains(toolName) }
}

/// Holds `PermissionRequest` hooks from Claude Code and Codex until the notch answers.
///
/// Measured 2026-10-22 (Claude Code 2.1.308, Codex 0.163): Claude shows its own terminal
/// dialog while the hook waits and keeps the hook running after the user answers there,
/// so a Claude request also ends when its tool lands in the transcript. Codex shows
/// nothing until the hook returns, so every request answers "no decision" after
/// `waitLimit` and Codex falls back to its own dialog.
@MainActor
final class PermissionRequestCenter: ObservableObject {
    static let shared = PermissionRequestCenter()

    enum Decision { case allow, deny, terminal }

    static let waitLimit: TimeInterval = 30
    private static let maxQueued = 6
    private static let questionTool = "AskUserQuestion"
    /// Plan approval has its own choices; it stays in the agent's own prompt.
    private static let passThroughTools: Set<String> = ["ExitPlanMode"]
    /// Under the Claude hook's 600s curl limit.
    private static let questionWaitLimit: TimeInterval = 590

    @Published private(set) var queue: [PermissionRequestItem] = [] {
        didSet { CodexManager.shared.followPermissions(Set(queue.filter { $0.agent == .codex }.compactMap(\.sessionId))) }
    }
    private var replies: [UUID: HookReply] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private var transcriptWatch: AnyCancellable?

    /// Claude sessions whose AskUserQuestion the 질문 드롭다운 can answer right now.
    @Published private(set) var answerableQuestionSessions: Set<String> = []
    private struct HeldQuestion {
        let toolID: String?
        let questions: [AgentInputQuestion]
        let input: [String: Any]
        let reply: HookReply
        let timeout: Task<Void, Never>
        /// Set once the question shows in the session; its disappearing then means answered.
        var seenPending = false

        func matches(_ request: ClaudeInputRequest) -> Bool {
            !request.isWrapUp && (toolID == nil || toolID == request.id) && questions == request.questions
        }
    }
    private var heldQuestions: [String: HeldQuestion] = [:]
    /// Questions answered here whose answer isn't in the conversation yet, some 30 ms on: their
    /// cards stay as picked. Without its buttons one read 「在 Claude 里回答」 for a blink on its way
    /// out, as if the pick hadn't gone in (2026-12-25).
    @Published private(set) var answeredQuestions: Set<String> = []

    /// Claude sessions whose next-step box the 다음 단계 드롭다운 can answer right now.
    @Published private(set) var answerableNextStepSessions: Set<String> = []
    private struct HeldNextStep {
        let requestID: String
        let reply: HookReply
        let timeout: Task<Void, Never>
    }
    private var heldNextSteps: [String: HeldNextStep] = [:]
    /// Under the next-step hook's 600s curl limit.
    private static let nextStepWaitLimit: TimeInterval = 590
    /// The answers being typed into the Claude app, by session: a second click doesn't send one
    /// twice, and its box stays as it was picked for the second or two it takes.
    @Published private(set) var nextStepsOnTheWay: [String: String] = [:]
    /// The sessions whose box shows its buttons.
    var openNextSteps: Set<String> { answerableNextStepSessions.union(nextStepsOnTheWay.keys) }
    /// A short line when an answer couldn't be sent (a next-step box's, a Codex question's);
    /// the notch and the White House window show it, for a few seconds from when it can be seen.
    @Published private(set) var deliveryNote: String?
    /// The next-step box it is about: its card shows the line as well.
    private(set) var noteBox: String?
    /// Whether the box or question the line is about still waits; answered after all, it takes the line along.
    private var noteHolds: (() -> Bool)?

    private init() {}

    func receive(_ body: Data, reply: HookReply) {
        guard let json = JSONLine.object(body),
              let toolName = json["tool_name"] as? String else {
            reply.send(nil)
            return
        }
        let transcript = json["transcript_path"] as? String ?? ""
        let agent: AgentKind = transcript.contains("/.codex/") ? .codex : .claude
        /// Back to the agent's own prompt, with the reason in the log.
        func pass(_ why: String) {
            AttentionLog.write("passed: \(agent.name) \(toolName)\(toolName == Self.questionTool ? "" : " permission"), \(why)")
            reply.send(nil)
        }
        if Self.passThroughTools.contains(toolName) { return pass("a plan is approved in its own window") }
        if let noRoom { return pass(noRoom) }
        guard agent == .claude ? AppSettings.shared.showSourceClaudeCode : AppSettings.shared.showSourceCodex else {
            return pass("\(agent.name) hidden")
        }
        if toolName == Self.questionTool {
            let toolID = json["tool_use_id"] as? String
            // A question on an SSH host, held by the hook script there (`RemoteClaudeManager`).
            // Its session is made by the PreToolUse event, which is posted in the background
            // and can land a moment later.
            if let conversation = json["session_id"] as? String, json["clangnotch_host"] is String {
                let input = json["tool_input"] as? [String: Any] ?? [:]
                Task { [weak self] in
                    for _ in 0..<8 {
                        guard UICoordinator.shared.isVisible else { reply.send(nil); return }
                        if let sessionId = ClaudeCodeManager.shared.remoteSessionId(conversation: conversation) {
                            self?.holdQuestion(sessionId: sessionId, toolID: toolID, input: input, reply: reply)
                            return
                        }
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                    reply.send(nil)
                }
                return
            }
            // Claude asks its questions through here too; the answer goes back as the input.
            if agent == .claude, let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) {
                holdQuestion(sessionId: sessionId, toolID: toolID, input: json["tool_input"] as? [String: Any] ?? [:], reply: reply)
            } else {
                pass("session unknown")
            }
            return
        }
        let sessionId: String? = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionId(forTranscript: transcript)
        case .codex: CodexManager.shared.availableSessions.first { $0.jsonlFile.path == transcript }?.id
        // Antigravity asks nothing through a hook.
        case .gemini: nil
        }
        // Unknown tasks, and Codex where it reviews by itself, go straight back to the agent.
        // In particular, do not hold an automatic review for the 30-second timer.
        let mode = json["permission_mode"] as? String ?? ""
        let asksEachTime = ["default", "acceptEdits", "plan"].contains(mode)
        guard let sessionId, asksEachTime || agent == .claude && !mode.isEmpty,
              json["hook_event_name"] as? String == "PermissionRequest",
              agent != .codex || json["session_id"] as? String == sessionId else {
            return pass(sessionId == nil ? "session unknown" : "mode \(json["permission_mode"] as? String ?? "not given")")
        }
        let cwd = json["cwd"] as? String ?? ""
        let input = json["tool_input"] as? [String: Any] ?? [:]
        // For patches, detail() can shorten a large command to a few filenames.
        if toolName == "apply_patch", let command = input["command"] as? String,
           command.utf8.count > PermissionText.maxCharacters {
            return pass("too long to read here")
        }
        let detail = Self.detail(of: input, toolName: toolName)
        let item = PermissionRequestItem(
            agent: agent,
            sessionId: sessionId,
            projectName: cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            toolName: toolName,
            text: PermissionText(detail),
            risks: PermissionRisk.found(in: detail, toolName: toolName),
            receivedAt: Date(),
            mode: mode, turnID: json["turn_id"] as? String, toolID: json["tool_use_id"] as? String
        )
        guard !asksEachTime || item.isAskedByTheApp else { return offer(item, reply: reply) }
        // In its automatic modes Claude asks the user only now and then: for one of its app's
        // tools, or under an `ask` rule. The rest its app answers by itself within a second, or
        // nobody is asked at all (a removal that Claude Code's own check stops waits for this hook
        // alone). All of them went back until 2026-12-21, and five that waited on the user for 4
        // to 44 minutes came by unseen.
        Task { [weak self] in
            if await ClaudeCodeManager.shared.keepsAskingPermission(sessionId: sessionId, toolName: toolName) {
                self?.offer(item, reply: reply)
            } else {
                pass("mode \(mode), not waiting on the user")
            }
        }
    }

    /// Why no card can go up now, whatever it asks; nil when one can.
    private var noRoom: String? {
        // In full screen or Mission Control nobody would see the dropdown.
        if !UICoordinator.shared.isVisible { return "the notch is hidden" }
        return queue.count < Self.maxQueued ? nil : "\(Self.maxQueued) cards wait already"
    }

    private func offer(_ item: PermissionRequestItem, reply: HookReply) {
        if let why = presentBlock(item) {
            AttentionLog.write("passed: \(item.agent.name) \(item.toolName) permission, \(why)")
            // It waits on the user all the same, and no card comes down to say so. (Codex's may be
            // answered by its own reviewer.)
            if item.agent == .claude, reasonForItsOwnPrompt(item) != nil { NotchSounds.playAttention(for: item.sessionId) }
            reply.send(nil)
            return
        }
        // The session's own prompt is in front of the user (Claude's shows while the hook
        // waits) or will be the moment the hook ends (Codex's): it is answered there.
        if let conversation = AttentionGate.conversation(for: item.agent, sessionId: item.sessionId) {
            Task { [weak self] in
                if await AttentionGate.shared.isOnScreen(conversation) {
                    AttentionLog.write("passed: \(item.agent.name) \(item.toolName) permission, its conversation is on screen")
                    NotchSounds.playAttention(for: item.sessionId)
                    reply.send(nil)
                } else {
                    self?.enqueue(item, in: conversation, reply: reply)
                }
            }
            return
        }
        enqueue(item, in: nil, reply: reply)
    }

    /// Why the notch can't take this one (it goes back to the agent's own prompt), in the
    /// attention log's words; nil when it can.
    private func presentBlock(_ item: PermissionRequestItem) -> String? {
        guard let sessionId = item.sessionId else { return "session unknown" }
        if let why = reasonForItsOwnPrompt(item) { return why }
        if Date().timeIntervalSince(item.receivedAt) >= Self.waitLimit { return "waited too long" }
        switch item.agent {
        case .codex:
            guard AppSettings.shared.showSourceCodex else { return "Codex hidden" }
            guard let state = CodexManager.shared.sessionStates[sessionId] else { return "session not read yet" }
            if state.canReviewPermission(turnID: item.turnID) { return nil }
            if !state.isTurnInProgress { return "turn over" }
            return item.turnID == state.permissionTurnID ? "reviewed automatically" : "turn not read yet"
        case .claude:
            guard AppSettings.shared.showSourceClaudeCode else { return "Claude hidden" }
            guard let state = ClaudeCodeManager.shared.sessionStates[sessionId] else { return "session not read yet" }
            let landed = state.recentTools.contains {
                guard $0.toolName == item.toolName, let end = $0.endTime else { return false }
                if let id = item.toolID, !id.isEmpty { return $0.id == id }
                return end >= item.receivedAt
            }
            return landed ? "already answered" : nil
        case .gemini: return "Antigravity asks in its own window"
        }
    }

    /// Why no card may allow it, whatever its session does; nil when one may.
    private func reasonForItsOwnPrompt(_ item: PermissionRequestItem) -> String? {
        if item.text.isTooLong { return "too long to read here" }
        return !item.risks.isEmpty && !AppSettings.shared.permissionAllowFlagged ? "flagged" : nil
    }

    private func enqueue(_ item: PermissionRequestItem, in conversation: String?, reply: HookReply) {
        // Checking the frontmost conversation can suspend. Re-check before publishing.
        if let why = noRoom ?? (reply.isOpen ? presentBlock(item) : "its hook has ended") {
            AttentionLog.write("passed: \(item.agent.name) \(item.toolName) permission, \(why)")
            reply.send(nil)
            return
        }
        AttentionLog.write("queued: \(item.agent.name) \(item.toolName) permission, mode \(item.mode ?? "not given")")
        replies[item.id] = reply
        queue.append(item)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.decide(item.id, .terminal, because: "its hook has ended") }
        }
        let remaining = max(0, Self.waitLimit - Date().timeIntervalSince(item.receivedAt))
        timeouts[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.decide(item.id, .terminal, because: "unanswered for \(Int(Self.waitLimit)) s")
        }
        if let conversation {
            AttentionGate.shared.watch(item.id.uuidString, in: conversation) { [weak self] in
                self?.decide(item.id, .terminal, because: "its conversation was opened")
            }
        }
        watchTranscripts()
    }

    /// `why`: how a card came to go back unanswered, for the log. It tells how every card ended, so
    /// that nothing is allowed without a line saying so.
    @discardableResult
    func decide(_ id: UUID, _ decision: Decision, because why: String = "left to its app") -> Bool {
        guard let item = queue.first(where: { $0.id == id }) else { return false }
        let block = decision == .terminal ? why : presentBlock(item)
        let current = decision == .terminal || block == nil
        let body: String? = switch current ? decision : .terminal {
        case .allow: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        case .deny: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from 白宫刘海"}}}"#
        case .terminal: nil
        }
        let sent = replies[id]?.send(body.map { Data($0.utf8) }) == true
        let name = "\(item.agent.name) \(item.toolName) permission"
        if let block {
            AttentionLog.write("taken back: \(name), \(block)")
        } else {
            AttentionLog.write("\(decision == .allow ? "allowed" : "denied"): \(name)\(sent ? "" : ", but its hook had ended")")
        }
        remove(id)
        if decision != .terminal { seen(item) }
        return current && sent
    }

    /// × on the card: the request stays with the agent's own prompt, and the session's 等待授权
    /// goes with the card. Left alone until its time is up, the card goes and the mark stays.
    func close(_ item: PermissionRequestItem) {
        decide(item.id, .terminal, because: "closed in the notch")
        seen(item)
    }

    /// Not while the session has another card up: the mark is for that one as well.
    private func seen(_ item: PermissionRequestItem) {
        guard item.agent == .claude, let sessionId = item.sessionId,
              !queue.contains(where: { $0.agent == .claude && $0.sessionId == sessionId }) else { return }
        ClaudeCodeManager.shared.dismissPermission(sessionId: sessionId)
    }

    private func remove(_ id: UUID) {
        AttentionGate.shared.unwatch(id.uuidString)
        timeouts.removeValue(forKey: id)?.cancel()
        replies.removeValue(forKey: id)
        queue.removeAll { $0.id == id }
        stopWatchingIfIdle()
    }

    // MARK: Questions

    private func holdQuestion(sessionId: String, toolID: String?, input: [String: Any], reply: HookReply) {
        releaseQuestion(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.questionWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseQuestion(sessionId)
        }
        let questions = ClaudeInputRequest(id: toolID ?? "", input: input).questions
        var held = HeldQuestion(toolID: toolID, questions: questions, input: input, reply: reply, timeout: timeout)
        held.seenPending = ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.contains(where: held.matches) == true
        heldQuestions[sessionId] = held
        answerableQuestionSessions.insert(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropQuestion(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// `answers` maps each question's text to its option label, or to a list of labels
    /// for a multi-select question — Claude Code takes them as the tool's own input.
    @discardableResult
    func answerQuestion(sessionId: String, request: ClaudeInputRequest, answers: [String: Any]) -> Bool {
        if DemoMode.isActive {
            answerableQuestionSessions.remove(sessionId)
            DemoDriver.shared.answer(sessionId: sessionId)
            return true
        }
        guard let held = heldQuestions[sessionId], held.matches(request),
              ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.contains(request) == true else { return false }
        var input = held.input
        input["answers"] = answers
        let body: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PermissionRequest",
            "decision": ["behavior": "allow", "updatedInput": input],
        ]]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
        let sent = held.reply.send(data)
        if sent {
            answeredQuestions.insert(request.id)
            Task { [weak self] in
                // Still asked by then, it wasn't taken: the card says where to answer.
                try? await Task.sleep(for: .seconds(2))
                self?.answeredQuestions.remove(request.id)
            }
        }
        dropQuestion(sessionId, ifReply: held.reply)
        return sent
    }

    /// Hands the question back to Claude's own picker without an answer.
    private func releaseQuestion(_ sessionId: String) {
        guard let held = heldQuestions[sessionId] else { return }
        held.reply.send(nil)
        dropQuestion(sessionId, ifReply: held.reply)
    }

    private func dropQuestion(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldQuestions[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldQuestions.removeValue(forKey: sessionId)
        answerableQuestionSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    // MARK: Next steps

    /// A `Stop` hook that stays behind after the turn (`NextStepHooks`). It is held only
    /// while the session shows a next-step box with buttons, and that is when the notch can
    /// answer it; the answer itself is typed into the app (`realSend`).
    func receiveNextStep(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers,
              let json = JSONLine.object(body),
              let transcript = json["transcript_path"] as? String,
              let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) else {
            reply.send(nil)
            return
        }
        Task { [weak self] in
            // The box is written before the turn's last message, but the transcript watcher
            // can be a beat behind the hook. The box was waiting for this hook to show, and shows
            // once that message is in: it says whether the box asks or only offers (收尾了).
            for look in 1...10 {
                if look == 10 || ClaudeCodeManager.shared.sessionStates[sessionId]?.ended != nil {
                    ClaudeCodeManager.shared.showStagedWrapUp(for: sessionId)
                }
                if let box = Self.nextStepBox(in: sessionId) {
                    self?.holdNextStep(sessionId: sessionId, requestID: box.id, reply: reply)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            reply.send(nil)
        }
    }

    private static func nextStepBox(in sessionId: String) -> ClaudeInputRequest? {
        ClaudeCodeManager.shared.sessionStates[sessionId]?.nextStep.flatMap {
            $0.questions.first?.options.isEmpty == false ? $0 : nil
        }
    }

    private func holdNextStep(sessionId: String, requestID: String, reply: HookReply) {
        releaseNextStep(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.nextStepWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseNextStep(sessionId)
        }
        heldNextSteps[sessionId] = HeldNextStep(requestID: requestID, reply: reply, timeout: timeout)
        lightNextStep(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropNextStep(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// The buttons light up only for a box whose answer can reach its conversation. Asked here,
    /// before a pick, so a pick is not the first to find out (2026-12-06 and 12-09: both picks that
    /// week that didn't go in were "no target"). The box then says to answer in Claude.
    private func lightNextStep(_ sessionId: String) {
        guard heldNextSteps[sessionId] != nil, !openNextSteps.contains(sessionId) else { return }
        if Self.claudeTarget(of: sessionId) != nil {
            answerableNextStepSessions.insert(sessionId)
        } else {
            RealSendLog.write("not offered: \(sessionId) is no session of the Claude app's")
        }
    }

    private static func claudeTarget(of sessionId: String) -> ComposerSender.Target? {
        ClaudeCodeManager.shared.desktopAppSession(for: sessionId).flatMap(ComposerSender.claudeTarget)
    }

    /// The pick goes to Claude as a message typed in the app (`ComposerSender`), the only way
    /// it counts as the user's own: what a press there sends. Whether it is on its way.
    @discardableResult
    func answerNextStep(sessionId: String, requestId: String, option: AgentInputOption, onSent: (() -> Void)? = nil) -> Bool {
        sendNextStep(sessionId: sessionId, requestId: requestId, text: option.message, onSent: onSent)
    }

    /// The 回复… field: a typed line goes in the same way a button's pick does.
    @discardableResult
    func replyNextStep(sessionId: String, requestId: String, text: String, onSent: (() -> Void)? = nil) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return sendNextStep(sessionId: sessionId, requestId: requestId, text: text, onSent: onSent)
    }

    /// The one way every next-step answer goes, from the notch and from the White House window.
    private func sendNextStep(sessionId: String, requestId: String, text: String, onSent: (() -> Void)?) -> Bool {
        // `--demo`: no hook is held; the script takes the pick and drops its box.
        if DemoMode.isActive {
            answerableNextStepSessions.remove(sessionId)
            DemoDriver.shared.answerNextStep(sessionId: sessionId)
            onSent?()
            return false
        }
        guard nextStepsOnTheWay[sessionId] == nil else {
            RealSendLog.write("skip: already sending (session \(sessionId))")
            return false
        }
        guard let held = heldNextSteps[sessionId], held.reply.isOpen, held.requestID == requestId,
              Self.nextStepBox(in: sessionId)?.id == requestId else {
            RealSendLog.write("not sent: no held hook (session \(sessionId))")
            notSent(text, why: Self.noLongerAsked)
            return false
        }
        let target = Self.claudeTarget(of: sessionId)
        RealSendLog.write("answer for \(sessionId): desktopSession=\(target?.session ?? "nil")")
        guard let target else {
            RealSendLog.write("not sent: not recognised as a Claude desktop-app session")
            notSent(text, why: "认不出它是 Claude App 里的哪个会话", about: (sessionId, requestId))
            return false
        }
        guard ComposerSender.ensureTrusted() else {
            RealSendLog.write("not sent: accessibility not trusted")
            notSent(text, why: "要先在 \(MacPermission.path) 里允许 白宫刘海", about: (sessionId, requestId))
            return false
        }
        // Why the last try didn't go in is no longer news, and is told anew should this one fail as well.
        if noteBox == requestId, let deliveryNote { noteWasSeen(deliveryNote) }
        realSend(text, to: target, sessionId: sessionId, requestId: requestId, held: held.reply, onSent: onSent)
        return true
    }

    /// The answer didn't go in. The hook, while still held, keeps the box answerable here, and
    /// the answer is on the clipboard for the Claude app.
    private func notSent(_ text: String, why: String, about box: (session: String, request: String)? = nil, inComposer: Bool? = false) {
        let holds = box.map { box in { Self.nextStepBox(in: box.session)?.id == box.request } }
        if inComposer == true {
            note("没送到：\(why)。到那场对话里看一眼，没发出就按回车", about: box?.request, while: holds)
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        let next = inComposer == nil ? "到那场对话里看一眼，输入框里没有就按 ⌘V，回答已复制" : "回答已复制，到 Claude 里按 ⌘V 发送"
        note("没送到：\(why)。\(next)", about: box?.request, while: holds)
    }

    /// The hook is let go (empty, so nothing wakes the session) only once the app shows the
    /// session and its empty composer; until then the box stays answerable from the notch.
    private func realSend(_ text: String, to target: ComposerSender.Target, sessionId: String, requestId: String,
                          held reply: HookReply, onSent: (() -> Void)?) {
        nextStepsOnTheWay[sessionId] = text
        // The keyboard is the app's meanwhile (`NotchPanel.acceptsTextInput`); the hook stays held.
        answerableNextStepSessions.remove(sessionId)
        let lineBefore = Self.lastOwnLine(in: sessionId)
        Task { [weak self] in
            var outcome = await ComposerSender.send(text, to: target) { [weak self] in
                guard let self, self.heldNextSteps[sessionId]?.reply === reply,
                      Self.nextStepBox(in: sessionId)?.id == requestId else { return false }
                return self.releaseNextStep(sessionId)
            }
            guard let self else { return }
            if case .unsure(let why) = outcome {
                for _ in 0..<20 where !Self.hasWritten(in: sessionId, since: lineBefore) {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                outcome = Self.hasWritten(in: sessionId, since: lineBefore) ? .sent
                    : .failed(note: why, inComposer: Self.nextStepBox(in: sessionId)?.id == requestId ? true : nil)
            }
            self.nextStepsOnTheWay[sessionId] = nil
            switch outcome {
            case .cancelled:
                RealSendLog.write("not sent: the hook ended or the box changed (session \(sessionId))")
                self.notSent(text, why: Self.noLongerAsked)
                self.lightNextStep(sessionId)
            case .sent:
                debugLog("[RealSend] Sent into the Claude app session \(sessionId)")
                RealSendLog.write("sent into \(sessionId)")
                // The message lands in the transcript and ends the box; this is only sooner.
                ClaudeCodeManager.shared.dismissInputRequest(id: requestId)
                onSent?()
            case .notVerified(let log, let why):
                debugLog("[RealSend] Not sent: \(log)")
                RealSendLog.write("not sent after opening: \(log)")
                // Still held: the buttons light up again for another try once it's sorted out.
                if self.heldNextSteps[sessionId]?.reply === reply {
                    self.answerableNextStepSessions.insert(sessionId)
                }
                self.notSent(text, why: why, about: (sessionId, requestId))
            case .failed(let why, let inComposer):
                debugLog("[RealSend] Failed after release: \(why)")
                RealSendLog.write("failed after release: \(why)")
                self.notSent(text, why: why, about: (sessionId, requestId), inComposer: inComposer)
            case .unsure: break   // Settled above.
            }
        }
    }

    /// Whether the user has a new line in the conversation. That its box has gone says nothing of an
    /// answer: Claude quitting, another turn or its row closed takes that as well.
    private static func hasWritten(in sessionId: String, since line: UUID?) -> Bool {
        lastOwnLine(in: sessionId).map { $0 != line } ?? false
    }

    private static func lastOwnLine(in sessionId: String) -> UUID? {
        ClaudeCodeManager.shared.sessionStates[sessionId]?.recentMessages.last { $0.role == .user }?.id
    }

    private static let noLongerAsked = "Claude 那边已经不在等这个回答了"

    /// A line the notch and the White House window show, and a notification: for an answer that
    /// couldn't be delivered, whoever it was for. The notch folds as an answer is picked, so it waits
    /// for the next time it is open (`noteWasSeen`), as long as it is news: not once `holds` is no
    /// longer so, the answer having gone in on a second try or been given in the app.
    func note(_ text: String, about box: String? = nil, while holds: (() -> Bool)? = nil) {
        noteBox = box
        deliveryNote = text
        noteHolds = holds?() == true ? holds : nil
        if noteHolds != nil { watchTranscripts() }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            self?.noteWasSeen(text)
        }
        // The panel may be closed by now: the same line as a notification, where allowed.
        guard HookInstall.allowed else { return }
        let content = UNMutableNotificationContent()
        content.title = "白宫刘海"
        content.body = text
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "real-send-note", content: content, trigger: nil))
    }

    func noteWasSeen(_ text: String) {
        guard deliveryNote == text else { return }
        deliveryNote = nil
        noteBox = nil
        noteHolds = nil
        stopWatchingIfIdle()
    }

    /// Lets the hook end without waking the session.
    @discardableResult
    private func releaseNextStep(_ sessionId: String) -> Bool {
        guard let held = heldNextSteps[sessionId] else { return false }
        let released = held.reply.send(nil)
        dropNextStep(sessionId, ifReply: held.reply)
        return released
    }

    private func dropNextStep(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldNextSteps[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldNextSteps.removeValue(forKey: sessionId)
        answerableNextStepSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    private func stopWatchingIfIdle() {
        if queue.isEmpty && heldQuestions.isEmpty && heldNextSteps.isEmpty && noteHolds == nil {
            transcriptWatch = nil
        }
    }

    /// Claude can leave its hook open after a tool result. Codex can end or change
    /// the reviewing turn before the hook disconnects.
    private func watchTranscripts() {
        guard transcriptWatch == nil else { return }
        transcriptWatch = ClaudeCodeManager.shared.objectWillChange
            .merge(with: CodexManager.shared.objectWillChange)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.dropAnsweredInTerminal() }
            }
    }

    private func dropAnsweredInTerminal() {
        let states = ClaudeCodeManager.shared.sessionStates
        // A question answered in Claude's own picker leaves the session's pending list. With Claude
        // switched off, no card can answer it.
        for (sessionId, held) in heldQuestions {
            let pending = AppSettings.shared.showSourceClaudeCode
                && states[sessionId]?.pendingInputRequests.contains(where: held.matches) == true
            if pending, !held.seenPending {
                heldQuestions[sessionId]?.seenPending = true
            } else if !pending, held.seenPending {
                releaseQuestion(sessionId)
            }
        }
        // A box answered in the app, or cleared, is gone from the session.
        for (sessionId, held) in heldNextSteps where Self.nextStepBox(in: sessionId)?.id != held.requestID {
            releaseNextStep(sessionId)
        }
        if let noteHolds, !noteHolds(), let deliveryNote { noteWasSeen(deliveryNote) }
        for item in queue {
            if let why = presentBlock(item) { decide(item.id, .terminal, because: why) }
        }
    }

    private static func detail(of input: [String: Any], toolName: String) -> String {
        // An MCP tool's fields mean whatever its server says: show them all (below).
        let builtIn = !toolName.hasPrefix("mcp__")
        if builtIn, let command = input["command"] as? String {
            // Codex sends apply_patch as the patch itself; its file lines say what changes.
            // Only for apply_patch: a Bash command carrying those lines in a heredoc would
            // otherwise show as a file name and hide what actually runs. Whole paths, and a
            // move's destination, so `config` can't stand for `~/.ssh/config`.
            var files: [String] = []
            if toolName == "apply_patch" {
                for line in command.split(separator: "\n") {
                    if line.hasPrefix("*** Move to: "), let last = files.popLast() {
                        files.append("\(last) -> \(line.dropFirst("*** Move to: ".count))")
                    }
                    for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                        files.append(String(line.dropFirst(prefix.count)))
                    }
                }
            }
            if !files.isEmpty { return files.joined(separator: "\n") }
            return command
        }
        if builtIn {
            for key in ["file_path", "notebook_path", "path", "url", "query", "pattern"] {
                if let value = input[key] as? String { return value }
            }
        }
        if ClaudeToolExecution.screenRequests.contains(toolName) {
            let apps = (input["apps"] as? [String] ?? []).joined(separator: "、")
            return [apps, input["reason"] as? String ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        // Any other tool: its one string, or the whole input, so no field goes unseen.
        if input.count == 1, let only = input.values.first as? String { return only }
        guard !input.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Demo

extension PermissionRequestCenter {
    /// `--demo`: the demo's Claude questions and next-step boxes can be answered from the notch,
    /// as if their hooks were held (the next-step one as with 실험 기능 on).
    func demoSetAnswerable(_ sessionIds: Set<String>, nextSteps: Set<String> = []) {
        if answerableQuestionSessions != sessionIds { answerableQuestionSessions = sessionIds }
        if answerableNextStepSessions != nextSteps { answerableNextStepSessions = nextSteps }
    }
}
