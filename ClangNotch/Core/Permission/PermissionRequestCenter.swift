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

    @Published private(set) var queue: [PermissionRequestItem] = []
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

    /// Claude sessions whose next-step box the 다음 단계 드롭다운 can answer right now.
    @Published private(set) var answerableNextStepSessions: Set<String> = []
    private struct HeldNextStep {
        let requestID: String
        let reply: HookReply
        let timeout: Task<Void, Never>
    }
    private var heldNextSteps: [String: HeldNextStep] = [:]
    /// Held boxes whose answer can't reach their conversation yet, and when that was last asked.
    private var unreachableNextSteps: Set<String> = []
    private var lastReachCheck = Date.distantPast
    /// Under the next-step hook's 600s curl limit.
    private static let nextStepWaitLimit: TimeInterval = 590
    /// Sessions whose answer is being typed into the Claude app, so a second click
    /// doesn't send it twice.
    private var realSending: Set<String> = []
    /// A short line when an answer couldn't be sent (a next-step box's, a Codex question's);
    /// the notch and the White House window show it for a few seconds.
    @Published private(set) var deliveryNote: String?

    private init() {}

    func receive(_ body: Data, reply: HookReply) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let toolName = json["tool_name"] as? String,
              !Self.passThroughTools.contains(toolName),
              // Hidden in full screen or Mission Control: nobody would see the dropdown.
              UICoordinator.shared.isVisible,
              queue.count < Self.maxQueued else {
            reply.send(nil)
            return
        }
        let transcript = json["transcript_path"] as? String ?? ""
        let agent: AgentKind = transcript.contains("/.codex/") ? .codex : .claude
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
                reply.send(nil)
            }
            return
        }
        guard agent == .claude ? AppSettings.shared.showSourceClaudeCode : AppSettings.shared.showSourceCodex else {
            reply.send(nil)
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
            let why = sessionId == nil ? "session unknown" : "mode \(json["permission_mode"] as? String ?? "not given")"
            AttentionLog.write("passed: \(agent.name) \(toolName) permission, \(why)")
            reply.send(nil)
            return
        }
        let cwd = json["cwd"] as? String ?? ""
        let input = json["tool_input"] as? [String: Any] ?? [:]
        // For patches, detail() can shorten a large command to a few filenames.
        if toolName == "apply_patch", let command = input["command"] as? String,
           command.utf8.count > PermissionText.maxCharacters {
            reply.send(nil)
            return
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
        guard !asksEachTime else { return offer(item, reply: reply) }
        // In its automatic modes Claude asks the user only now and then: for one of its app's
        // tools, or under an `ask` rule. The rest its app answers by itself within a second, or
        // nobody is asked at all (a removal that Claude Code's own check stops waits for this hook
        // alone). All of them went back until 2026-12-21, and five that waited on the user for 4
        // to 44 minutes came by unseen.
        Task { [weak self] in
            if await ClaudeCodeManager.shared.keepsAskingPermission(sessionId: sessionId) {
                self?.offer(item, reply: reply)
            } else {
                AttentionLog.write("passed: \(agent.name) \(toolName) permission, mode \(mode), not waiting on the user")
                reply.send(nil)
            }
        }
    }

    private func offer(_ item: PermissionRequestItem, reply: HookReply) {
        if let why = presentBlock(item) {
            AttentionLog.write("passed: \(item.agent.name) \(item.toolName) permission, \(why)")
            reply.send(nil)
            return
        }
        // The session's own prompt is in front of the user (Claude's shows while the hook
        // waits) or will be the moment the hook ends (Codex's): it is answered there.
        if let conversation = AttentionGate.conversation(for: item.agent, sessionId: item.sessionId) {
            Task { [weak self] in
                if await AttentionGate.shared.isOnScreen(conversation) {
                    AttentionLog.write("passed: \(item.toolName) permission, its conversation is on screen")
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

    private func canPresent(_ item: PermissionRequestItem) -> Bool { presentBlock(item) == nil }

    /// Why the notch can't take this one (it goes back to the agent's own prompt), in the
    /// attention log's words; nil when it can.
    private func presentBlock(_ item: PermissionRequestItem) -> String? {
        guard let sessionId = item.sessionId else { return "session unknown" }
        if item.text.isTooLong { return "too long to read here" }
        if Date().timeIntervalSince(item.receivedAt) >= Self.waitLimit { return "waited too long" }
        if !item.risks.isEmpty && !AppSettings.shared.permissionAllowFlagged { return "flagged" }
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

    private func enqueue(_ item: PermissionRequestItem, in conversation: String?, reply: HookReply) {
        // Checking the frontmost conversation can suspend. Re-check before publishing.
        guard UICoordinator.shared.isVisible, queue.count < Self.maxQueued, reply.isOpen, canPresent(item) else {
            reply.send(nil)
            return
        }
        AttentionLog.write("queued: \(item.toolName) permission, mode \(item.mode ?? "not given")")
        replies[item.id] = reply
        queue.append(item)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.remove(item.id) }
        }
        let remaining = max(0, Self.waitLimit - Date().timeIntervalSince(item.receivedAt))
        timeouts[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            self?.decide(item.id, .terminal)
        }
        if let conversation {
            AttentionGate.shared.watch(item.id.uuidString, in: conversation) { [weak self] in
                AttentionLog.write("taken back: \(item.toolName) permission, its conversation was opened")
                self?.decide(item.id, .terminal)
            }
        }
        watchTranscripts()
    }

    @discardableResult
    func decide(_ id: UUID, _ decision: Decision) -> Bool {
        guard let item = queue.first(where: { $0.id == id }) else { return false }
        let current = decision == .terminal || canPresent(item)
        let body: String? = switch current ? decision : .terminal {
        case .allow: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
        case .deny: #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from 白宫刘海"}}}"#
        case .terminal: nil
        }
        let sent = replies[id]?.send(body.map { Data($0.utf8) }) == true
        remove(id)
        if decision != .terminal { seen(item) }
        return current && sent
    }

    /// × on the card: the request stays with the agent's own prompt, and the session's 等待授权
    /// goes with the card. Left alone until its time is up, the card goes and the mark stays.
    func close(_ item: PermissionRequestItem) {
        decide(item.id, .terminal)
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
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let transcript = json["transcript_path"] as? String,
              let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) else {
            reply.send(nil)
            return
        }
        Task { [weak self] in
            // Known before the box shows, so it comes down with its buttons and at its full height.
            let reachable = await Self.reachesClaudeApp(sessionId)
            // The box is written before the turn's last message, but the transcript watcher
            // can be a beat behind the hook. The box was waiting for this hook to show.
            for _ in 0..<10 {
                ClaudeCodeManager.shared.showStagedWrapUp(for: sessionId)
                if let box = Self.nextStepBox(in: sessionId) {
                    self?.holdNextStep(sessionId: sessionId, requestID: box.id, reply: reply, reachable: reachable)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            reply.send(nil)
        }
    }

    private static func nextStepBox(in sessionId: String) -> ClaudeInputRequest? {
        ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.first {
            $0.isWrapUp && $0.questions.first?.options.isEmpty == false
        }
    }

    private func holdNextStep(sessionId: String, requestID: String, reply: HookReply, reachable: Bool) {
        releaseNextStep(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.nextStepWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseNextStep(sessionId)
        }
        heldNextSteps[sessionId] = HeldNextStep(requestID: requestID, reply: reply, timeout: timeout)
        lightNextStep(sessionId, reachable: reachable)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropNextStep(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// The buttons light up only for a box whose answer can reach its conversation: the Claude
    /// app's session is known, by a name no other open session has (`ComposerSender.claudeTarget`).
    /// Asked here, before a pick, so a pick is not the first to find out (2026-12-06 and 12-09:
    /// both picks that week that didn't go in were "no target"). The box then says to answer in
    /// Claude. A session named late, or whose namesake is archived, lights up on a later pass.
    private func lightNextStep(_ sessionId: String, reachable: Bool) {
        guard heldNextSteps[sessionId] != nil, !realSending.contains(sessionId),
              !answerableNextStepSessions.contains(sessionId) else { return }
        if reachable {
            answerableNextStepSessions.insert(sessionId)
            unreachableNextSteps.remove(sessionId)
        } else if unreachableNextSteps.insert(sessionId).inserted {
            RealSendLog.write("not offered: no target for \(sessionId) (not a desktop-app session, title missing or duplicated)")
        }
    }

    /// The same, looked up again for a box that already shows.
    private func lightNextStepIfReachable(_ sessionId: String) {
        guard let held = heldNextSteps[sessionId] else { return }
        Task { [weak self] in
            let reachable = await Self.reachesClaudeApp(sessionId)
            // Answered or let go meanwhile, it stays dark.
            guard let self, self.heldNextSteps[sessionId]?.reply === held.reply else { return }
            self.lightNextStep(sessionId, reachable: reachable)
        }
    }

    /// Reads the app's whole session store (some 900 records, 70 ms): off the main thread.
    private static func reachesClaudeApp(_ sessionId: String) async -> Bool {
        guard let desktop = ClaudeCodeManager.shared.desktopAppSession(for: sessionId) else { return false }
        return await Task.detached(priority: .userInitiated) {
            ComposerSender.claudeTarget(desktopSession: desktop) != nil
        }.value
    }

    /// The pick goes to Claude as a message typed in the app (`ComposerSender`), the only way
    /// it counts as the user's own. A button sends its own message, as in the app.
    func answerNextStep(sessionId: String, requestId: String, label: String, message: String,
                        onSent: (() -> Void)? = nil) {
        sendNextStep(sessionId: sessionId, requestId: requestId, text: message.isEmpty ? label : message, onSent: onSent)
    }

    /// The 回复… field: a typed line goes in the same way a button's pick does.
    func replyNextStep(sessionId: String, requestId: String, text: String, onSent: (() -> Void)? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sendNextStep(sessionId: sessionId, requestId: requestId, text: text, onSent: onSent)
    }

    /// The one way every next-step answer goes, from the notch and from the White House window.
    private func sendNextStep(sessionId: String, requestId: String, text: String, onSent: (() -> Void)?) {
        // `--demo`: no hook is held; the script takes the pick and drops its box.
        if DemoMode.isActive {
            answerableNextStepSessions.remove(sessionId)
            DemoDriver.shared.answerNextStep(sessionId: sessionId)
            onSent?()
            return
        }
        guard let held = heldNextSteps[sessionId], held.reply.isOpen, held.requestID == requestId,
              Self.nextStepBox(in: sessionId)?.id == requestId, !realSending.contains(sessionId) else {
            RealSendLog.write("skip: no held hook or already sending (session \(sessionId))")
            return
        }
        let desktop = ClaudeCodeManager.shared.desktopAppSession(for: sessionId)
        RealSendLog.write("answer for \(sessionId): desktopSession=\(desktop ?? "nil")")
        guard let desktop else {
            RealSendLog.write("not sent: not recognised as a Claude desktop-app session")
            notSent(text, why: "认不出它是 Claude App 里的哪个会话")
            return
        }
        guard ComposerSender.ensureTrusted() else {
            RealSendLog.write("not sent: accessibility not trusted")
            notSent(text, why: "要先在 系统设置 -> 隐私与安全性 -> 辅助功能 里允许 白宫刘海")
            return
        }
        guard let target = ComposerSender.claudeTarget(desktopSession: desktop) else {
            RealSendLog.write("not sent: no target (title missing or duplicated)")
            notSent(text, why: "这个会话没有标题，或和别的会话重名，分不清是哪个")
            return
        }
        RealSendLog.write("target: link=\(target.link.absoluteString) title=\(target.title)")
        realSend(text, to: target, sessionId: sessionId, requestId: requestId, held: held.reply, onSent: onSent)
    }

    /// The answer didn't go in. The hook, while still held, keeps the box answerable here, and
    /// the answer is on the clipboard for the Claude app.
    private func notSent(_ text: String, why: String, inComposer: Bool = false) {
        if inComposer {
            note("没送到：\(why)。到 Claude 里看一眼，没发出就按回车")
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
        note("没送到：\(why)。回答已复制，到 Claude 里按 ⌘V 发送")
    }

    /// The hook is let go (empty, so nothing wakes the session) only once the app shows the
    /// session and its empty composer; until then the box stays answerable from the notch.
    private func realSend(_ text: String, to target: ComposerSender.Target, sessionId: String, requestId: String,
                          held reply: HookReply, onSent: (() -> Void)?) {
        realSending.insert(sessionId)
        // The buttons go dark meanwhile; the hook stays held.
        answerableNextStepSessions.remove(sessionId)
        Task { [weak self] in
            let outcome = await ComposerSender.send(text, to: target) { [weak self] in
                guard let self, self.heldNextSteps[sessionId]?.reply === reply,
                      Self.nextStepBox(in: sessionId)?.id == requestId else { return false }
                return self.releaseNextStep(sessionId)
            }
            guard let self else { return }
            self.realSending.remove(sessionId)
            switch outcome {
            case .cancelled:
                self.lightNextStepIfReachable(sessionId)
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
                self.notSent(text, why: why)
            case .failed(let why, let inComposer):
                debugLog("[RealSend] Failed after release: \(why)")
                RealSendLog.write("failed after release: \(why)")
                self.notSent(text, why: why, inComposer: inComposer)
            }
        }
    }

    /// A line the notch and the White House window show for a few seconds, and a notification:
    /// for an answer that couldn't be delivered, whoever it was for.
    func note(_ text: String) {
        deliveryNote = text
        // The panel may be closed by now: the same line as a notification, where allowed.
        let content = UNMutableNotificationContent()
        content.title = "白宫刘海"
        content.body = text
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "real-send-note", content: content, trigger: nil))
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if self?.deliveryNote == text { self?.deliveryNote = nil }
        }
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
        unreachableNextSteps.remove(sessionId)
        stopWatchingIfIdle()
    }

    private func stopWatchingIfIdle() {
        if queue.isEmpty && heldQuestions.isEmpty && heldNextSteps.isEmpty {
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
        // A question answered in Claude's own picker leaves the session's pending list.
        for (sessionId, held) in heldQuestions {
            let pending = states[sessionId]?.pendingInputRequests.contains(where: held.matches) == true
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
        // The session store is hundreds of records: asked again at most every 5 seconds.
        if !unreachableNextSteps.isEmpty, Date().timeIntervalSince(lastReachCheck) >= 5 {
            lastReachCheck = Date()
            for sessionId in unreachableNextSteps { lightNextStepIfReachable(sessionId) }
        }
        for item in queue where !canPresent(item) {
            decide(item.id, .terminal)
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
