import SwiftUI
import AppKit

/// The 질문 드롭다운 and 다음 단계 드롭다운: a question Claude or Codex waits on, or the next
/// steps a finished Claude turn offers. Which waiting request the dropdown follows, the
/// closures that answer it from the notch, its header and option buttons (`QuestionOptionsView`,
/// which the NEEDS YOU cards of the Agents tab use too), its larger size, and going to the
/// asking session.
extension ClangNotchContentView {
    /// Set while the asking Claude session's hook waits on the notch, so picking an option
    /// answers the question from here.
    private var claudeQuestionAnswer: (([String: Any]) -> Void)? {
        claudeInputRequest.flatMap(claudeQuestionAnswer(for:))
    }

    /// The same for any Claude question: the 질문 드롭다운's and the NEEDS YOU 카드's, so a
    /// question still gets its answer after the notch was opened over the dropdown (user,
    /// 2026-11-12). The hook stays held while the notch is open.
    func claudeQuestionAnswer(for request: ClaudeInputRequest) -> (([String: Any]) -> Void)? {
        // A next-step box's buttons send a message in the app; the notch can't press them.
        guard !request.isWrapUp else { return nil }
        let center = permissionCenter
        if center.answeredQuestions.contains(request.id) { return { _ in } }
        guard let sessionId = claudeSessionId(asking: request),
              center.answerableQuestionSessions.contains(sessionId) else { return nil }
        return { answers in center.answerQuestion(sessionId: sessionId, request: request, answers: answers) }
    }

    /// Set when the notch can answer the Codex question itself (`canAnswerFromNotch`); the
    /// rest are answered where they were asked.
    private var codexQuestionAnswer: (([String: Any]) -> Void)? {
        codexInputRequest.flatMap(codexQuestionAnswer(for:))
    }

    func codexQuestionAnswer(for request: CodexInputRequest) -> (([String: Any]) -> Void)? {
        // 실험 기능: it rides Codex's internal sockets, which an update can change.
        // The demo shows it switched on without touching the saved setting.
        guard settings.experimentalCodexAppAnswers || DemoMode.isActive,
              let sessionId = codexManager.sessionStates.first(where: {
                  $0.value.pendingInputRequest?.id == request.id
              })?.key,
              codexManager.canAnswerFromNotch(request, sessionId: sessionId) else { return nil }
        let manager = codexManager
        return { answers in manager.answerInputRequest(request, sessionId: sessionId, answers: answers) }
    }

    private var questionNoticeColor: Color {
        codexInputRequest == nil ? .orange : codexGlowColor
    }

    /// Type size in the 질문 드롭다운: larger once it is enlarged, so the extra room reads.
    private var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }

    /// The question the dropdown is about.
    var questionDown: String? { claudeInputRequest?.id ?? codexInputRequest?.id }

    /// For a button of its card. The second of a double click can still reach a card on its way out,
    /// and would put away or open the next question unread.
    private func forThisQuestion(_ act: @escaping () -> Void) -> () -> Void {
        let shown = questionDown
        return { if shown == questionDown { act() } }
    }

    private var questionHeader: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(questionNoticeColor)
                .frame(width: 12 * questionScale, height: 12 * questionScale)
                .shadow(color: questionNoticeColor.opacity(0.6), radius: 4)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("Waiting for Your Answer", "Waiting for Your Answer", "等你回答"))
                    .font(.system(size: 13 * questionScale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)

                // Who asked and where from, as the 다음 단계 드롭다운 and 완료 드롭다운 say it:
                // the session's name and folder, behind the SSH mark and host for a remote one.
                HStack(spacing: 4) {
                    Text(codexInputRequest == nil ? L("Claude가 질문했습니다", "Claude asked a question", "Claude 提了一个问题") : L("Codex가 질문했습니다", "Codex asked a question", "Codex 提了一个问题"))
                    if let origin = askingSessionOrigin {
                        if let host = origin.host {
                            Text("·")
                            // `SessionAppDestination.ssh`'s mark.
                            Image(systemName: "network")
                                .font(.system(size: 10 * questionScale, weight: .semibold))
                            Text(host)
                        }
                        if !origin.label.isEmpty {
                            Text("·")
                            Text(origin.label)
                                .truncationMode(.middle)
                        }
                    }
                }
                .font(.system(size: 11 * questionScale))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .lineLimit(1)
            }

            Spacer()

            // The go button sits at the bottom, as in the 완료 드롭다운 (`QuestionOptionsView`).
            DismissPill(expanded: $questionDismissOpen, scale: questionScale,
                        onCollapse: forThisQuestion { putAwayQuestion() }, onClear: forThisQuestion { clearQuestionNotice() })
        }
    }

    /// Where the question in the 질문 드롭다운 comes from: the asking session's name and folder,
    /// and its SSH host when it runs on one.
    private var askingSessionOrigin: (label: String, host: String?)? {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (sessionLabel(.codex, session.id), session.remoteHost)
        }
        if let request = claudeInputRequest, let sessionId = claudeSessionId(asking: request) {
            return (sessionLabel(.claude, sessionId),
                    claudeCodeManager.availableSessions.first { $0.id == sessionId }?.remoteHost)
        }
        return nil
    }

    /// The session that holds a Claude question, by its request.
    private func claudeSessionId(asking request: ClaudeInputRequest) -> String? {
        claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
    }

    /// Set while the session's next-step hook waits on the notch (설정 › 실험 기능), so a
    /// button in the 다음 단계 드롭다운 answers the box from here.
    func nextStepAnswer(for request: ClaudeInputRequest, sessionId: String?) -> ((AgentInputOption) -> Void)? {
        guard let sessionId, permissionCenter.openNextSteps.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { center.answerNextStep(sessionId: sessionId, requestId: request.id, option: $0) }
    }

    /// The 回复… field under those buttons: the user's own line, answered the same way. With a line
    /// begun in it the field outlasts the hook: sending that line copies it for Claude.
    func nextStepReply(for request: ClaudeInputRequest, sessionId: String?) -> ((String) -> Void)? {
        guard let sessionId, permissionCenter.openNextSteps.contains(sessionId) || Unsent.lines[request.id] != nil else { return nil }
        let center = permissionCenter
        return { text in
            center.replyNextStep(sessionId: sessionId, requestId: request.id, text: text)
            typedLineSent()
        }
    }

    /// The same answer from the NEEDS YOU 카드, whose options come back as `[question: label]`.
    func nextStepSubmit(for request: ClaudeInputRequest, sessionId: String?) -> (([String: Any]) -> Void)? {
        guard let pick = nextStepAnswer(for: request, sessionId: sessionId),
              let question = request.questions.first else { return nil }
        return { answers in
            guard let label = answers[question.question] as? String,
                  let option = question.options.first(where: { $0.label == label }) else { return }
            pick(option)
        }
    }

    private func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View {
        let sessionId = claudeSessionId(asking: request)
        return WrapUpDropdownView(
            request: request,
            projectName: sessionId.map { sessionLabel(.claude, $0) } ?? "",
            accent: agentAccent(.claude),
            openTitle: askingSessionOpenTitle,
            onOpen: forThisQuestion { goToAskingSession() },
            dismissOpen: $questionDismissOpen,
            // Collapses only, like the 질문 드롭다운; Answer and the NEEDS YOU 카드 stay.
            onDismiss: forThisQuestion { putAwayQuestion() },
            onClear: forThisQuestion { clearQuestionNotice() },
            withdrawn: withdrawals.undoable[request.id] != nil,
            onWithdraw: { claudeCodeManager.withdrawInputRequest(id: request.id, undoable: true) },
            onUndoWithdraw: { withdrawals.undoRequest(request.id) },
            onPick: nextStepAnswer(for: request, sessionId: sessionId),
            onReply: nextStepReply(for: request, sessionId: sessionId),
            sending: sessionId.flatMap { permissionCenter.nextStepsOnTheWay[$0] },
            note: permissionCenter.noteBox == request.id ? permissionCenter.deliveryNote : nil
        )
    }

    var questionContent: some View {
        Group {
            if let request = claudeInputRequest, request.isWrapUp {
                wrapUpDropdown(request)
            } else {
                plainQuestionContent
            }
        }
        // A card of its own for each: a double click on an answer answered the next question too.
        .id(questionDown)
    }

    /// Its answer has gone out and isn't in the conversation yet.
    func isAnswered(_ request: ClaudeInputRequest) -> Bool { permissionCenter.answeredQuestions.contains(request.id) }
    func isAnswered(_ request: CodexInputRequest) -> Bool { codexManager.answeringInputRequestIDs.contains(request.id) }

    private var plainQuestionContent: some View {
        VStack(spacing: 8) {
            questionHeader

            if let request = codexInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(requestId: request.id, questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                        onSubmit: codexQuestionAnswer, isAnswered: isAnswered(request), goTitle: askingSessionOpenTitle,
                                        onGo: forThisQuestion { goToAskingSession() }, scale: questionScale)
                        .background(ThinScrollers())
                }
            } else if let request = claudeInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(requestId: request.id, questions: request.questions, sourceName: "Claude", accentColor: .orange,
                                        onSubmit: claudeQuestionAnswer, isAnswered: isAnswered(request), goTitle: askingSessionOpenTitle,
                                        onGo: forThisQuestion { goToAskingSession() }, scale: questionScale)
                        .background(ThinScrollers())
                }
            }
        }
        .padding(.top, 10)
    }

    /// The 질문 드롭다운's 크기 손잡이, for Claude and Codex questions alike. The 다음 단계
    /// 드롭다운 has none.
    var showsQuestionResizeHandle: Bool {
        notchVM.notchState == .peeking && showQuestionNotice && !showDecisionNotice
            && (codexInputRequest != nil || claudeInputRequest.map { !$0.isWrapUp } == true)
    }

    func toggleQuestionExpanded() {
        questionExpanded.toggle()
        if questionExpanded {
            notchVM.resizePeek(to: expandedQuestionSize())
        } else if let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if let request = codexInputRequest {
            triggerCodexInputNotice(request)
        }
    }

    struct QuestionOptionsView: View {
        let requestId: String
        let questions: [AgentInputQuestion]
        let sourceName: String
        let accentColor: Color
        /// Set while the agent's hook waits on the notch: options become buttons and the
        /// picks go back as `[question: label]` (a label list for multi-select).
        var onSubmit: (([String: Any]) -> Void)? = nil
        /// They have gone back: what was picked stays as it is.
        var isAnswered = false
        /// NEEDS YOU 카드: the footer becomes a button that goes to the session's GUI or
        /// terminal (it looked like one before and did nothing). `openTitle` names where.
        var openTitle: String? = nil
        var onOpen: (() -> Void)? = nil
        /// 질문 드롭다운: the 완료 드롭다운's go button (터미널 열기 / GUI 열기) at the bottom right.
        var goTitle: String? = nil
        var onGo: (() -> Void)? = nil
        /// The enlarged 질문 드롭다운 draws everything this much bigger.
        var scale: CGFloat = 1
        @State private var picks: [Int: Set<Int>] = [:]

        /// One single-choice question needs no Send: the tap is the answer.
        private var answersOnTap: Bool {
            questions.count == 1 && questions.first?.multiSelect == false
        }

        private var canSend: Bool {
            questions.indices.allSatisfy { picks[$0]?.isEmpty == false }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10 * scale) {
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    VStack(alignment: .leading, spacing: 5 * scale) {
                        Text(question.multiSelect ? L("\(question.header) · 복수 선택", "\(question.header) · multiple choice", "\(question.header) · 多选") : question.header)
                            .font(.system(size: 10 * scale, weight: .semibold))
                            .foregroundColor(accentColor)
                        Text(question.question)
                            .font(.system(size: 11 * scale, weight: .medium))
                            .foregroundColor(NotchPalette.ink)
                        ForEach(Array(question.options.enumerated()), id: \.offset) { optionIndex, option in
                            if onSubmit != nil {
                                optionButton(option, picked: picks[index]?.contains(optionIndex) == true,
                                             multiSelect: question.multiSelect) {
                                    pick(optionIndex, in: index, multiSelect: question.multiSelect)
                                }
                                .popIn(.rise, delay: Double(min(optionIndex, 6)) * 0.035)
                            } else {
                                HStack(alignment: .top, spacing: 5) {
                                    Circle()
                                        .fill(NotchPalette.ink.opacity(0.5))
                                        .frame(width: 4, height: 4)
                                        .padding(.top, 5)
                                    optionText(option)
                                }
                            }
                        }
                    }
                }

                if questions.isEmpty {
                    Text(L("질문 내용은 \(sourceName)에서 확인해 주세요.", "See \(sourceName) for the question.", "问题内容请到 \(sourceName) 查看。"))
                        .font(.system(size: 11 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                }
                HStack {
                    if let onOpen {
                        Button(action: onOpen) {
                            Label(openTitle ?? L("\(sourceName)에서 응답", "Answer in \(sourceName)", "在 \(sourceName) 里回答"),
                                  systemImage: "arrow.up.right.square")
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundColor(accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(NotchPalette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if onGo != nil {
                        // The go button beside it does the going; this only says where to answer.
                        Text(onSubmit == nil ? L("\(sourceName)에서 응답", "Answer in \(sourceName)", "在 \(sourceName) 里回答")
                                             : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)", "其他答案请到 \(sourceName)"))
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(0.55))
                    } else {
                        Label(onSubmit == nil ? L("\(sourceName)에서 응답", "Answer in \(sourceName)", "在 \(sourceName) 里回答")
                                              : L("다른 답은 \(sourceName)에서", "Other answers in \(sourceName)", "其他答案请到 \(sourceName)"),
                              systemImage: "arrow.up.right.square")
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundColor(accentColor.opacity(0.8))
                    }
                    Spacer(minLength: 0)
                    if onSubmit != nil, !answersOnTap {
                        Button(action: submit) {
                            Text(L("보내기", "Send", "发送"))
                                .font(.system(size: 11 * scale, weight: .semibold))
                                .foregroundColor(canSend ? .black : NotchPalette.ink.opacity(0.4))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(canSend ? accentColor : NotchPalette.ink.opacity(0.08)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                    }
                    if let onGo, let goTitle {
                        // Filled as in the 완료 드롭다운, unless 보내기 is the button to press.
                        DropdownButton(title: goTitle, tint: accentColor, filled: onSubmit == nil || answersOnTap,
                                       scale: scale, action: onGo)
                            .newHighlight(cornerRadius: 12 * scale, delay: 0.25)
                            .help(L("질문한 에이전트가 실행 중인 터미널이나 앱으로 이동", "Go to the terminal or app running the agent that asked", "前往提问的 Agent 所在的终端或 App"))
                            // Clear of the 크기 손잡이 in the corner.
                            .padding(.trailing, onSubmit != nil ? 18 : 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onAppear { picks = Unsent.picks[requestId] ?? [:] }
            .onChange(of: picks) { Unsent.picks[requestId] = picks }
        }

        private func optionText(_ option: AgentInputOption) -> some View {
            VStack(alignment: .leading, spacing: 2 * scale) {
                Text(option.label)
                    .font(.system(size: 10 * scale, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                if !option.description.isEmpty {
                    Text(option.description)
                        .font(.system(size: 10 * scale))
                        .foregroundColor(NotchPalette.ink.opacity(0.6))
                }
            }
        }

        private func optionButton(_ option: AgentInputOption, picked: Bool, multiSelect: Bool,
                                  action: @escaping () -> Void) -> some View {
            Button(action: action) {
                HStack(alignment: .top, spacing: 7 * scale) {
                    Image(systemName: multiSelect ? (picked ? "checkmark.square.fill" : "square")
                                                  : (picked ? "largecircle.fill.circle" : "circle"))
                        .font(.system(size: 11 * scale))
                        .foregroundColor(picked ? accentColor : NotchPalette.ink.opacity(0.45))
                        .padding(.top, 1)
                    optionText(option)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8 * scale)
                .padding(.vertical, 6 * scale)
                .background(RoundedRectangle(cornerRadius: 7 * scale, style: .continuous)
                    .fill(picked ? accentColor.opacity(0.16) : NotchPalette.ink.opacity(0.05)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        private func pick(_ option: Int, in question: Int, multiSelect: Bool) {
            guard !isAnswered else { return }
            if multiSelect {
                picks[question, default: []].formSymmetricDifference([option])
            } else {
                picks[question] = [option]
            }
            if answersOnTap { submit() }
        }

        private func submit() {
            guard canSend, let onSubmit else { return }
            var answers: [String: Any] = [:]
            for (index, question) in questions.enumerated() {
                let labels = (picks[index] ?? []).sorted().map { question.options[$0].label }
                answers[question.question] = question.multiSelect ? labels : labels.first
            }
            onSubmit(answers)
        }
    }

    /// The waiting questions whose dropdown may show: not the ones whose conversation was on
    /// screen when they came (`AttentionGate`). The open panel's NEEDS YOU cards list them all.
    var noticeClaudeRequests: [ClaudeInputRequest] {
        guard settings.showSourceClaudeCode else { return [] }
        let released = claudeCodeManager.pendingInputRequests.filter { attention.isReleased($0.id) }
        // A question holds its agent mid-turn; a next-step box's turn is over.
        return released.filter { !$0.isWrapUp } + released.filter(\.isWrapUp)
    }

    var noticeCodexRequests: [CodexInputRequest] {
        codexManager.pendingInputRequests.filter { attention.isReleased($0.id) }
    }

    /// The question to bring down next: the first whose conversation the user hasn't opened
    /// since it came. One they opened and left unanswered waits in the closed notch only.
    private var nextClaudeRequest: ClaudeInputRequest? {
        noticeClaudeRequests.first { !attention.seen.contains($0.id) }
    }

    private var nextCodexRequest: CodexInputRequest? {
        noticeCodexRequests.first { !attention.seen.contains($0.id) }
    }

    /// Everything of a conversation's that is down or waits to come down goes past the gate.
    func observeWaiting() {
        var pending: [AttentionGate.Pending] = []
        for (sessionId, state) in claudeCodeManager.sessionStates where settings.showSourceClaudeCode {
            for request in state.pendingInputRequests {
                // A next-step box's turn has rung its own end (`handleClaudeQuestions`).
                pending.append(.init(id: request.id, what: request.isWrapUp ? "next step" : "question",
                                     conversation: { AttentionGate.conversation(for: .claude, sessionId: sessionId) },
                                     ring: { if !request.isWrapUp { NotchSounds.playAttention(for: sessionId) } }))
            }
        }
        for (sessionId, state) in codexManager.sessionStates {
            if let request = state.pendingInputRequest {
                pending.append(.init(id: request.id, what: "question",
                                     conversation: { AttentionGate.conversation(for: .codex, sessionId: sessionId) },
                                     ring: { NotchSounds.playAttention(for: sessionId) }))
            }
        }
        for notice in [doneNotice].compactMap(\.self) + pendingDoneNotices {
            pending.append(.init(id: notice.id, what: "done",
                                 conversation: { AttentionGate.conversation(for: notice.source, sessionId: notice.turn.sessionId) }))
        }
        attention.observe(pending)
    }

    /// The user opened a conversation: its dropdown goes, as with 只关闭, and its finish gives up
    /// its turn.
    func handleOpenedConversation(_ seen: Set<String>) {
        pendingDoneNotices.removeAll { seen.contains($0.id) }
        // A card already folding away keeps what it shows until it is tucked in.
        if let doneNotice, seen.contains(doneNotice.id), !foldingPeek { dismissDoneNotice() }
        if showQuestionNotice, let questionDown, seen.contains(questionDown) {
            putAwayQuestion()
        }
    }

    /// The keyboard is in the field of the box that is down, and it still waits: another question
    /// rings and comes after it. It used to take the card away under the typing, and the keys went
    /// nowhere. A permission has a deadline, and a bill comes first anyway: those do come over it.
    private var cardIsTypedIn: Bool {
        notchVM.notchState == .peeking && showQuestionNotice && !showDecisionNotice && fieldTypedIn != nil
            && noticeClaudeRequests.contains { $0.id == questionDown }
    }

    /// The keyboard has left the notch: the question that came meanwhile has its turn. It has rung.
    func bringDownWhatWaited() {
        guard let agent = cameWhileTyping else { return }
        cameWhileTyping = nil
        if agent == .codex {
            handleCodexQuestions(old: noticeCodexRequests, noticeCodexRequests)
        } else {
            handleClaudeQuestions(old: noticeClaudeRequests, noticeClaudeRequests)
        }
    }

    func handleClaudeQuestions(old: [ClaudeInputRequest], _ requests: [ClaudeInputRequest]) {
        if let request = nextClaudeRequest {
            guard request != claudeInputRequest else { return }
            let waits = request.id != questionDown && cardIsTypedIn
            // `old == requests` is the launch pass: a question already waiting stays quiet.
            // A next-step box comes seconds before its turn's end, which rings;
            // chiming for the box too made every such turn ring twice.
            if old != requests, request.id != claudeInputRequest?.id, !request.isWrapUp,
               !waits || !old.contains(where: { $0.id == request.id }) {
                let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                NotchSounds.playAttention(for: sessionId)
            }
            guard !waits else {
                cameWhileTyping = .claude
                return
            }
            triggerClaudeInputNotice(request)
        } else if claudeInputRequest != nil {
            claudeInputRequest = nil
            if let request = nextCodexRequest {
                triggerCodexInputNotice(request)
            } else {
                dismissQuestionNotice()
            }
        }
    }

    func handleCodexQuestions(old: [CodexInputRequest], _ requests: [CodexInputRequest]) {
        if let request = nextCodexRequest {
            guard request != codexInputRequest else { return }
            let waits = cardIsTypedIn
            if old != requests, request.id != codexInputRequest?.id, !waits || !old.contains(where: { $0.id == request.id }) {
                let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                NotchSounds.playAttention(for: sessionId)
            }
            guard !waits else {
                cameWhileTyping = .codex
                return
            }
            triggerCodexInputNotice(request)
        } else if codexInputRequest != nil {
            codexInputRequest = nil
            if let request = nextClaudeRequest {
                triggerClaudeInputNotice(request)
            } else {
                dismissQuestionNotice()
            }
        }
    }

    func triggerCodexInputNotice(_ request: CodexInputRequest) {
        // A new question starts at the usual size.
        if request.id != codexInputRequest?.id { questionExpanded = false }
        // A dropdown that comes in, new or shown again, starts with the 닫기 알약 as a plain X.
        if request.id != codexInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        codexInputRequest = request
        claudeInputRequest = nil

        showInputNotice(requestId: request.id, questions: request.questions, sourceName: "Codex", accentColor: .blue)
    }

    /// The next-step box on screen got taller or shorter: fit the dropdown to it again.
    func refitNextStep() {
        if showQuestionNotice, !showDecisionNotice, let request = claudeInputRequest, request.isWrapUp,
           claudeCodeManager.pendingInputRequests.contains(where: { $0.id == request.id }) {
            triggerClaudeInputNotice(request)
        }
    }

    func triggerClaudeInputNotice(_ request: ClaudeInputRequest) {
        // A new question starts at the usual size.
        if request.id != claudeInputRequest?.id { questionExpanded = false }
        // ...and with the 닫기 알약 as a plain X, also when the same question is shown again.
        if request.id != claudeInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        claudeInputRequest = request
        codexInputRequest = nil

        if request.isWrapUp {
            showQuestionNotice = true
            guard !showDecisionNotice, !decisionWaits else { return }
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: wrapUpDropdown(request), width: permissionNotchWidth),
                         width: permissionNotchWidth, upTo: expandedQuestionSize().height)
            return
        }
        showInputNotice(requestId: request.id, questions: request.questions, sourceName: "Claude", accentColor: .orange)
    }

    private func showInputNotice(requestId: String, questions: [AgentInputQuestion], sourceName: String, accentColor: Color) {

        let content = VStack(spacing: 8) {
            questionHeader
            QuestionOptionsView(requestId: requestId, questions: questions, sourceName: sourceName, accentColor: accentColor,
                                onSubmit: sourceName == "Claude" ? claudeQuestionAnswer : codexQuestionAnswer,
                                goTitle: askingSessionOpenTitle, onGo: {})
        }
        .padding(.top, 10)
        .frame(width: openNotchSize.width - expandedNotchInset * 2)
        .fixedSize(horizontal: false, vertical: true)
        let additionalHeight = ceil(NSHostingView(rootView: content).fittingSize.height) + 12
        showQuestionNotice = true
        // The 권한 드롭다운 has a deadline; the question shows once it's gone.
        guard !showDecisionNotice, !decisionWaits else { return }
        resetClosedJellyReveal()
        // A re-fit (answer buttons arriving) keeps a dropdown the user made bigger.
        if questionExpanded, notchVM.notchState == .peeking {
            notchVM.resizePeek(to: expandedQuestionSize())
            return
        }
        notchVM.peek(duration: nil, additionalHeight: additionalHeight, width: openNotchSize.width)
    }

    /// The 질문 드롭다운's go button reads like the session's: 터미널 열기 or GUI 열기.
    private var askingSessionOpenTitle: String {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return openTitle(.codex, session.id)
        }
        if let request = claudeInputRequest,
           let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
               claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
           }) {
            return openTitle(.claude, session.id)
        }
        return L("이동", "Go", "前往")
    }

    /// Brings the asking session's own app or terminal forward — the same destination as
    /// 터미널 열기 / GUI 열기 on its 세션 화면 — since the answer has to be typed there. Falls
    /// back to expanding the AI tab only when the asking session can't be identified.
    private func goToAskingSession() {
        if let request = codexInputRequest,
           let session = codexManager.availableSessions.first(where: {
               codexManager.sessionStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            if acknowledgesOnly(.codex, session.id) {
                acknowledgeCodex(request.id, sessionId: session.id)
            } else {
                focusSession(.codex, session.id)
            }
            putAwayQuestion()
        } else if let request = claudeInputRequest,
                  let session = claudeCodeManager.sessionsAwaitingInput.first(where: {
                      claudeCodeManager.sessionStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
                  }) {
            if acknowledgesOnly(.claude, session.id) {
                acknowledgeClaude(request.id, sessionId: session.id)
            } else {
                focusSession(.claude, session.id)
            }
            putAwayQuestion()
        } else {
            expandedMode = .ai
            resetClosedJellyReveal()
            notchVM.open(size: openPanelSize(for: .ai))
        }
    }

    /// ×, Esc, its conversation opened, or seen in the open panel: the question goes for good, though
    /// it stays on its row and its page, and the next one that waits comes down. Until 2026-12-24 it
    /// stayed first in line and kept later ones away.
    func putAwayQuestion() {
        if showQuestionNotice, let questionDown { attention.putAway(questionDown) }
        if let request = nextClaudeRequest {
            triggerClaudeInputNotice(request)
        } else if let request = nextCodexRequest {
            triggerCodexInputNotice(request)
        } else {
            dismissQuestionNotice()
        }
    }

    /// Mirrors `dismissSpeedNotice()`: dropping the notice also has to collapse the peek it
    /// opened, otherwise the notch is left expanded with nothing in it.
    func dismissQuestionNotice() {
        showQuestionNotice = false
        questionExpanded = false
        restorePeek()
    }

    /// The 닫기 알약's 알림도 지우기: what the NEEDS YOU 카드's X does, then the dropdown folds.
    private func clearQuestionNotice() {
        if let request = codexInputRequest {
            codexManager.withdrawInputRequest(id: request.id)
        } else if let request = claudeInputRequest {
            claudeCodeManager.withdrawInputRequest(id: request.id)
        }
        dismissQuestionNotice()
    }
}
