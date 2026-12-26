import SwiftUI
import AppKit

/// The session a 세션 줄 opened in the 세션 화면.
struct SessionDetailTarget: Equatable {
    let agent: AgentKind
    let sessionId: String
}

/// A question the session stopped on, for its page.
struct SessionDetailQuestion {
    let id: String
    let questions: [AgentInputQuestion]
    /// Set while the notch can answer it.
    let onSubmit: (([String: Any]) -> Void)?
    /// Its answer is on its way.
    let isAnswered: Bool
}

/// The next-step box of the session's last turn, for its page.
struct SessionDetailNextStep {
    let request: ClaudeInputRequest
    /// Set while the notch can answer it.
    let onPick: ((AgentInputOption) -> Void)?
    let onReply: ((String) -> Void)?
    /// The answer on its way to Claude.
    let sending: String?
    let onDismiss: () -> Void
}

/// One tool call as the 세션 화면 lists it, from either agent's history.
private struct SessionStep: Identifiable, Equatable {
    let id: String
    let name: String
    /// What the agent says it is for.
    var purpose: String? = nil
    /// What it ran on: a command, a file, a search.
    let argument: String?
    var isCommand = false
    let isRunning: Bool
    let failed: Bool
    var change: ToolChange? = nil
}

/// 세션 화면: a session's recent steps on the left, and on the right its last reply, the question
/// it waits on, or what the picked step changed (removed/added lines) or ran; under them its
/// next-step box. Once its turn is over the reply has the page's whole width, and the steps fold
/// into the button they open from. A click on what the right side shows goes to the session in its
/// app (both the user, 2026-12-24). Built from what the JSONL watchers already keep.
struct SessionDetailView: View {
    let target: SessionDetailTarget
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject private var geminiManager = GeminiManager.shared
    let onBack: () -> Void
    let openTitle: String
    /// 打开 App or 打开终端; 好 for a session on an SSH host, which has nowhere to go to.
    let onOpen: () -> Void
    let leadsToApp: Bool
    let onLink: (URL) -> Void
    var question: SessionDetailQuestion? = nil
    var nextStep: SessionDetailNextStep? = nil
    /// Why an answer given here couldn't be sent, for a few seconds.
    var note: String? = nil
    /// The other sessions that finished unseen, and the way to the next of them.
    var unseenCount = 0
    var onNextUnseen: () -> Void = {}

    /// What the right side shows. Until one is picked: the question, else the reply, else the
    /// newest step that changed a file, else the newest.
    private enum Pane: Hashable { case question, reply, step(String) }
    @State private var picked: Pane?
    @State private var paneHovered = false
    /// What the button last said of the steps, until a turn begins or is over: `StepsFold`.
    @State private var stepsOpen: Bool?

    /// What the page shows of its session, whichever agent runs it.
    private struct Session {
        var standing = SessionStanding.done
        var isActive = false
        /// Its turn is over, and how is known: one that has only gone quiet may still be at work.
        var isOver = false
        var ended: TurnEnd?
        var ending = SessionStanding.Ending.plain
        /// What it said last, in the turn that runs or the one that ended.
        var reply: String?
        /// Oldest first, the running ones last: the order they happened in.
        var steps: [SessionStep] = []

        func pane(_ picked: Pane?, asks: Bool) -> Pane? {
            switch picked {
            case .question where asks, .reply where reply != nil: return picked
            case .step(let id) where steps.contains { $0.id == id }: return picked
            default: break
            }
            if asks { return .question }
            if reply != nil { return .reply }
            return (steps.last { $0.change != nil } ?? steps.last).map { .step($0.id) }
        }
    }

    private var session: Session {
        var session = Session()
        switch target.agent {
        case .claude:
            guard let state = manager.sessionStates[target.sessionId] else { return session }
            session = Session(standing: state.standing, isActive: state.isActive, isOver: !state.isActive && state.unsettled == nil,
                              ended: state.ended, ending: state.ending,
                              reply: state.recentMessages.last.flatMap { $0.role == .assistant ? $0.text : nil })
            session.steps = (state.recentTools.reversed() + state.activeTools).map {
                SessionStep(id: $0.id, name: $0.displayName, purpose: $0.description, argument: $0.argument,
                            isCommand: $0.toolName == "Bash", isRunning: $0.isRunning, failed: false, change: $0.change)
            }
            // What a remote session's history tells leaves out how its turn ended.
            if state.entrypoint == .ssh, session.ended == nil { session.ended = TurnEnd(at: .distantPast) }
        case .codex:
            guard let state = codexManager.sessionStates[target.sessionId] else { return session }
            // Its last words come a moment before the line that ends the turn, now and then a second or more.
            session = Session(standing: state.standing, isActive: state.isActive, isOver: !state.isActive && state.ended != nil,
                              ended: state.ended, ending: state.ending, reply: state.lastAgentMessage)
            session.steps = (state.recentTools.reversed() + state.activeTools).map {
                SessionStep(id: $0.id, name: $0.change != nil ? "apply_patch" : $0.toolName, purpose: $0.purpose, argument: $0.argument,
                            isCommand: true, isRunning: $0.isRunning, failed: ($0.exitCode ?? 0) != 0, change: $0.change)
            }
        case .gemini:
            guard let state = geminiManager.sessionStates[target.sessionId] else { return session }
            // Answered with a background task left, it goes on by itself once that is done (all 13
            // times so far, 2026-12-25).
            session = Session(standing: state.standing, isActive: state.isActive,
                              isOver: !state.isActive && state.unsettled == nil && state.backgroundShells.isEmpty,
                              ended: state.ended, ending: state.ending, reply: state.isActive ? nil : state.lastAnswer)
            // Its background tasks go last: they are what still runs.
            session.steps = (state.recentTools.reversed() + state.activeTools).map {
                SessionStep(id: $0.id, name: $0.displayName, argument: $0.argument, isCommand: $0.name == "run_command",
                            isRunning: $0.isRunning, failed: $0.failed)
            } + state.backgroundShells.map {
                SessionStep(id: $0.id, name: L("백그라운드 작업", "Background task", "后台任务"), purpose: $0.title,
                            argument: $0.command, isCommand: true, isRunning: true, failed: false)
            }
        }
        session.reply = session.reply.flatMap { $0.contains { !$0.isWhitespace } ? $0 : nil }
        return session
    }

    private var accent: Color {
        switch target.agent {
        case .claude: Color(red: 0.9, green: 0.4, blue: 0.1)
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: NotchPalette.antigravity
        }
    }

    var body: some View {
        let session = session
        let pane = session.pane(picked, asks: question != nil)
        let fold = StepsFold(isOver: session.isOver, hasReply: session.reply != nil, asks: question != nil,
                             showsReply: pane == .reply, chosen: stepsOpen)
        let wide = fold.isWide
        VStack(alignment: .leading, spacing: 10) {
            header(session)
            if AppSettings.shared.showContextProgress, let context {
                contextRow(used: context.used, limit: context.limit,
                           nearCompaction: ContextCompaction.isNear(target.agent == .claude ? .claude : .codex,
                                                                    used: context.used, limit: context.limit))
            }
            HStack(alignment: .top, spacing: 12) {
                if !wide {
                    stepList(session, pane, foldable: fold.canFold && !session.steps.isEmpty)
                        .frame(width: 190)
                }
                detailPane(session, pane, wide: wide)
            }
            // A question that comes takes the reply's place under the pointer; the steps and the
            // reply take each other's as a turn begins or ends.
            .clicksAfterALook([question?.id, fold.shape])
            .onChange(of: session.isOver) { stepsOpen = nil }
            // A question that comes takes the right side from what was looked at before: the page
            // counts it as shown (`sessionPage`), and its dropdown stays away.
            .onChange(of: question?.id) { if question != nil { picked = nil } }
            if let note { DeliveryNoteLine(note: note) }
            if let nextStep {
                NextStepStrip(step: nextStep, accent: accent)
                    .id(nextStep.request.id)
                    .clicksAfterALook(nextStep.request.id)
            }
        }
        .padding(.top, 4)
    }

    // MARK: Header

    private func header(_ session: Session) -> some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(NotchPalette.ink.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("세션 목록으로", "Back to sessions", "返回会话列表"))

            Group {
                switch target.agent {
                case .claude: Image("ClaudeIcon").resizable()
                case .codex: Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
                case .gemini: Image("GeminiIcon").resizable()
                }
            }
            .frame(width: 14, height: 14)

            // Called what its row calls it.
            VStack(alignment: .leading, spacing: 1) {
                let name = SessionWhereabouts.name(target.agent, target.sessionId)
                let folder = SessionWhereabouts.folder(target.agent, target.sessionId).label
                Text(name ?? folder)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(name == nil ? target.agent.name : "\(target.agent.name) · \(folder)")
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if session.standing.waitsOnYou || session.ended?.failed == true {
                pill(session.standing.waitsOnYou ? L("응답 대기", "Needs you", "等你处理") : L("오류로 멈춤", "Stopped on an error", "出错停下了"), .red)
            } else if session.isActive {
                pill(L("작업 중", "Working", "工作中"), accent)
            } else if session.ended?.brokeOff == true {
                pill(L("도중에 끊김", "Broke off", "中断了"), NotchPalette.ink.opacity(0.7))
            }
            Spacer(minLength: 0)
            if unseenCount > 0 {
                Button(action: onNextUnseen) {
                    HStack(spacing: 4) {
                        AttentionSign(tally: AttentionTally(finished: unseenCount))
                        Text("\(unseenCount)")
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(AttentionSign.quiet)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(NotchPalette.ink.opacity(0.08)))
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPressButtonStyle())
                .help(L("아직 안 본 다음 세션", "Next unseen session", "下一个没看的"))
                .fixedSize()
            }
            Button(action: onOpen) {
                Label(openTitle, systemImage: "arrow.up.forward.app")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(accent))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .popIn()
    }

    private func pill(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.15)))
            .fixedSize()
    }

    /// How full the session's context window is. `limit` 0: Claude's isn't known (`ClaudeCodeManager.contextWindow`).
    private var context: (used: Int, limit: Int)? {
        switch target.agent {
        case .claude:
            return manager.contextUse(for: target.sessionId)
        case .codex:
            guard let usage = codexManager.sessionStates[target.sessionId]?.tokenUsage,
                  usage.contextTokens > 0 else { return nil }
            return (usage.contextTokens, usage.modelContextWindow)
        case .gemini:
            // Its transcript names no context window size.
            return nil
        }
    }

    /// One thin line under the header.
    private func contextRow(used: Int, limit: Int, nearCompaction: Bool) -> some View {
        let progress = limit > 0 ? min(1, Double(used) / Double(limit)) : 0
        let color: Color = progress > 0.9 ? .red : progress > 0.7 ? .orange : progress > 0.5 ? .yellow : .green
        return HStack(spacing: 8) {
            Text(L("Context", "Context", "上下文"))
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
            if limit > 0 {
                Capsule()
                    .fill(NotchPalette.ink.opacity(0.1))
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule().fill(color.opacity(0.8)).frame(width: geo.size.width * progress)
                        }
                    }
                    .frame(height: 3)
            }
            Text(limit > 0 ? "\(Self.tokens(used)) / \(Self.tokens(limit))" : Self.tokens(used))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
            if nearCompaction {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .accessibilityHidden(true)
                    Text(L("곧 압축될 수 있음", "May compact soon", "可能很快压缩"))
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.orange)
                .fixedSize()
            }
        }
        .padding(.leading, 32)
    }

    private static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            let millions = Double(count) / 1_000_000
            return millions == millions.rounded() ? "\(Int(millions))M" : String(format: "%.1fM", millions)
        }
        return count >= 1000 ? String(format: "%.1fk", Double(count) / 1000) : "\(count)"
    }

    // MARK: Steps

    private static let endID = "end"

    private func stepList(_ session: Session, _ pane: Pane?, foldable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if foldable { stepsButton(session, open: true).padding(.leading, Self.wideMargin) }
            steps(session, pane)
                .padding([.horizontal, .bottom], 6)
                .padding(.top, foldable ? 0 : 6)
        }
        .background(NotchPalette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    /// Opens the steps and folds them away, in the same place both times: at the head of their list,
    /// and of the reply while it covers them. The notch keeps a session's last ten.
    private func stepsButton(_ session: Session, open: Bool) -> some View {
        let count = session.steps.count
        return Button {
            // A double click counts once: its second press finds the next button in the same place.
            if let press = NSApp.currentEvent, press.type == .leftMouseUp, press.clickCount > 1 { return }
            stepsOpen = !open
            picked = nil
        } label: {
            HStack(spacing: 4) {
                Text(L("최근 \(count)단계", count == 1 ? "Last step" : "Last \(count) steps", "最近 \(count) 步"))
                    .monospacedDigit()
                Image(systemName: open ? "chevron.up" : "chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(0.65))
            .padding(.horizontal, 8)
            .frame(height: 18)
            .background(Capsule().fill(NotchPalette.ink.opacity(0.08)))
            .frame(height: Self.headHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func steps(_ session: Session, _ pane: Pane?) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    if session.steps.isEmpty, session.reply == nil, question == nil {
                        Text(L("아직 기록된 도구가 없습니다.", "No tool calls yet.", "还没有工具调用。"))
                            .font(.system(size: 11))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .padding(8)
                    }
                    ForEach(Array(session.steps.enumerated()), id: \.element.id) { index, step in
                        stepRow(step, picked: pane == .step(step.id))
                            .popIn(.rise, delay: Double(min(index, 8)) * 0.035)
                    }
                    if session.reply != nil || !session.isActive && !session.steps.isEmpty {
                        replyRow(session, picked: pane == .reply)
                    }
                    if question != nil {
                        row(L("답변 대기", "Your answer", "等你回答"), detail: nil, picked: pane == .question, pick: .question) {
                            AttentionSign(tally: AttentionTally(waiting: 1))
                        }
                    }
                    Color.clear.frame(height: 0).id(Self.endID)
                }
            }
            .scrollIndicators(.never)
            .onAppear { proxy.scrollTo(Self.endID, anchor: .bottom) }
            // The newest stays in view until one is picked.
            .onChange(of: session.steps.last?.id) {
                if picked == nil { proxy.scrollTo(Self.endID, anchor: .bottom) }
            }
            .onChange(of: question?.id) {
                if question != nil { proxy.scrollTo(Self.endID, anchor: .bottom) }
            }
        }
    }

    /// What the session said last, a step like the others: while it works, or how its turn ended.
    private func replyRow(_ session: Session, picked: Bool) -> some View {
        let said = said(session)
        return row(said.title, detail: session.reply == nil ? nil : said.what, picked: picked,
                   pick: session.reply == nil ? nil : .reply) { sign(session, said.icon) }
    }

    /// Where it stands with its last words: how its turn ended, what they then are, and the sign for it.
    private func said(_ session: Session) -> (title: String, what: String?, icon: String?) {
        let final = L("최종 답변", "Final reply", "最终回复")
        let last = L("마지막 말", "What it said last", "最后说的")
        return if session.isActive {
            (L("방금 한 말", "Latest words", "最近说的"), nil, "text.bubble.fill")
        } else if session.ended?.failed == true {
            (L("오류로 멈춤", "Stopped on an error", "出错停下了"), last, "exclamationmark.circle.fill")
        } else if session.ended?.brokeOff == true {
            (L("도중에 끊김", "Broke off", "中断了"), last, "bolt.slash.circle.fill")
        } else if session.ended == nil, !session.standing.waitsOnYou {
            (L("멈춤", "Stopped", "停下了"), last, "stop.circle.fill")
        } else if session.standing.waitsOnYou {
            (L("응답 대기", "Waiting for you", "等你回应"), final, nil)
        } else if case .goesOn = session.ending {
            (L("이어서 진행 중", "Going on by itself", "它接着办"), final, "ellipsis.circle.fill")
        } else {
            (L("Done", "Done", "完成"), final, "checkmark.circle.fill")
        }
    }

    @ViewBuilder
    private func sign(_ session: Session, _ icon: String?) -> some View {
        if let icon {
            Image(systemName: icon)
                .foregroundColor(session.ended?.failed == true && !session.isActive ? .red.opacity(0.85)
                                 : session.reply == nil || session.ended?.brokeOff != false && !session.isActive
                                     ? NotchPalette.ink.opacity(0.35) : accent.opacity(0.85))
        } else {
            AttentionSign(tally: AttentionTally(waiting: 1))
        }
    }

    private func stepRow(_ step: SessionStep, picked: Bool) -> some View {
        row(step.name, detail: step.purpose ?? step.argument, picked: picked, pick: .step(step.id)) {
            if step.isRunning {
                ProgressView().controlSize(.mini)
            } else if step.failed {
                Image(systemName: "xmark.circle.fill").foregroundColor(.red.opacity(0.85))
            } else {
                Image(systemName: "checkmark.circle.fill").foregroundColor(.green.opacity(0.85))
            }
        }
    }

    /// `pick`: what a click shows on the right; nil when there is nothing to show.
    private func row(_ title: String, detail: String?, picked isPicked: Bool, pick: Pane?,
                     @ViewBuilder icon: () -> some View) -> some View {
        Button {
            picked = pick
        } label: {
            HStack(alignment: .top, spacing: 8) {
                icon()
                    .font(.system(size: 13))
                    .frame(width: 15, height: 15)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(pick == nil ? 0.4 : 0.85))
                        .lineLimit(1)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundColor(NotchPalette.ink.opacity(0.45))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isPicked ? accent.opacity(0.14) : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pick == nil)
    }

    // MARK: Right side

    private func detailPane(_ session: Session, _ pane: Pane?, wide: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        // The question's own buttons are what is clicked there.
        let opens = leadsToApp && pane != nil && pane != .question
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 0) {
                switch pane {
                case .question:
                    if let question { questionPane(question) }
                case .reply:
                    replyPane(session, opens: opens, wide: wide)
                case .step(let id):
                    if let step = session.steps.first(where: { $0.id == id }) { stepPane(step, opens: opens) }
                case nil:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(pane)
            .popIn(delay: 0.07)
        }
        .background(NotchPalette.inkInverse.opacity(0.35))
        .clipShape(shape)
        .overlay(shape.strokeBorder(opens && paneHovered ? accent.opacity(0.6) : NotchPalette.ink.opacity(0.06)))
        .contentShape(shape)
        // A link or a button inside takes its own click first.
        .gesture(TapGesture().onEnded(onOpen), including: opens ? .all : .subviews)
        .onHover { paneHovered = $0 }
        .accessibilityAction(named: Text(openTitle)) { if opens { onOpen() } }
    }

    private static let headHeight: CGFloat = 28
    /// Where the wide reply begins and ends, as the steps' icons do in their list.
    private static let wideMargin: CGFloat = 14

    private func paneHead(_ icon: String, _ title: String, opens: Bool, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        paneHead(title, opens: opens) {
            Image(systemName: icon)
                .font(.system(size: 10))
                .foregroundColor(accent)
        } trailing: {
            trailing()
        }
    }

    private func paneHead(_ title: String, _ detail: String? = nil, opens: Bool, @ViewBuilder leading: () -> some View,
                          @ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 6) {
            leading()
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if opens, paneHovered {
                Text(L("클릭하면 \(openTitle)", "Click: \(openTitle)", "点击\(openTitle)"))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .fixedSize()
            }
            trailing()
        }
        .frame(height: Self.headHeight)
        .padding(.horizontal, 10)
    }

    @ViewBuilder
    private func replyPane(_ session: Session, opens: Bool, wide: Bool) -> some View {
        let reply = session.reply ?? "", said = said(session)
        if wide {
            // What the row under the steps says of it, while they are folded away.
            paneHead(said.title, said.what, opens: opens) {
                if !session.steps.isEmpty { stepsButton(session, open: false).padding(.trailing, 3) }
                sign(session, said.icon)
                    .font(.system(size: 12))
                    .accessibilityHidden(true)
            } trailing: {
                CopyButton(text: reply)
            }
            .padding(.horizontal, Self.wideMargin - 10)
        } else {
            paneHead("text.bubble", said.what ?? said.title, opens: opens) { CopyButton(text: reply) }
        }
        ScrollView(.vertical) {
            ReplyText(text: reply, size: wide ? 13 : 12)
                .equatable()
                .padding(.horizontal, wide ? Self.wideMargin : 10)
                .padding(.bottom, 10)
        }
        // The next reply is read from its beginning, wherever this one was left.
        .id(reply)
        .scrollIndicators(.visible)
        .environment(\.openURL, OpenURLAction { url in
            onLink(url)
            return .handled
        })
    }

    @ViewBuilder
    private func questionPane(_ question: SessionDetailQuestion) -> some View {
        paneHead("questionmark.bubble", L("답변 대기", "Waiting for your answer", "等你回答"), opens: false)
        ScrollView(.vertical) {
            ClangNotchContentView.QuestionOptionsView(
                requestId: question.id, questions: question.questions, sourceName: target.agent == .codex ? "Codex" : "Claude", accentColor: accent,
                onSubmit: question.onSubmit, isAnswered: question.isAnswered, onOpen: leadsToApp ? onOpen : nil)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
        }
        .id(question.id)
        .scrollIndicators(.visible)
    }

    @ViewBuilder
    private func stepPane(_ step: SessionStep, opens: Bool) -> some View {
        if let change = step.change {
            let file = URL(fileURLWithPath: change.file)
            paneHead("doc.text", file.lastPathComponent, opens: opens) {
                Text(file.deletingLastPathComponent().lastPathComponent)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(NotchPalette.ink.opacity(0.35))
                    .lineLimit(1)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(change.lines.enumerated()), id: \.offset) { _, line in
                        diffLine(line)
                    }
                    if change.left > 0 {
                        Text(L("\(change.left)줄 더", "\(change.left) more lines", "还有 \(change.left) 行"))
                            .font(.system(size: 11))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                }
            }
            .scrollIndicators(.visible)
        } else {
            paneHead(step.isCommand ? "terminal" : "wrench.adjustable", step.name, opens: opens)
            VStack(alignment: .leading, spacing: 6) {
                if let purpose = step.purpose, !purpose.isEmpty {
                    Text(purpose)
                        .font(.system(size: 12))
                        .foregroundColor(NotchPalette.ink.opacity(0.85))
                }
                if let argument = step.argument, !argument.isEmpty {
                    Text(step.isCommand ? "$ \(argument)" : argument)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(step.purpose == nil ? 0.85 : 0.6))
                }
            }
            .padding(.horizontal, 10)
        }
    }

    private func diffLine(_ line: ToolChange.Line) -> some View {
        let removed = line.kind == .removed
        return HStack(alignment: .top, spacing: 6) {
            Text(removed ? "−" : "+")
                .foregroundColor(removed ? .red.opacity(0.8) : .green.opacity(0.8))
                .frame(width: 10)
            Text(line.text.isEmpty ? " " : line.text)
                .foregroundColor(NotchPalette.ink.opacity(removed ? 0.5 : 0.9))
                .strikethrough(removed, color: .red.opacity(0.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 8)
        .padding(.vertical, 1.5)
        // A shape of its own: a bare colour takes the pane's round corners, on every line.
        .background(Rectangle().fill(removed ? Color.red.opacity(0.13) : Color.green.opacity(0.11)))
        .overlay(alignment: .leading) {
            Rectangle().fill(removed ? Color.red.opacity(0.7) : Color.green.opacity(0.7)).frame(width: 2)
        }
    }
}

/// Whether the session page's steps stand beside the reply or are folded away behind their button.
struct StepsFold {
    /// Its turn is over. While one may go on, the steps are open unless the user folds them.
    var isOver: Bool
    var hasReply: Bool
    var asks: Bool
    /// The right side has the reply, not a step that was picked.
    var showsReply: Bool
    /// What the button was pressed for; nil until it is.
    var chosen: Bool?

    /// The button is there: at work as well, since a page without it couldn't be brought back to
    /// the large reply (the user, 2026-12-25).
    var canFold: Bool { hasReply && !asks }
    /// The reply has the page to itself. A step looked at as the turn ends keeps its place, and the
    /// list too, until the button or the list's last row is pressed.
    var isWide: Bool { canFold && showsReply && !(chosen ?? !isOver) }
    /// Changes when the page has changed by itself, not with a press of the button.
    var shape: String { "\(isOver) \(canFold && (!isOver || chosen == true || showsReply))" }
}

/// Copies a reply as written; a tick for a moment says it did.
private struct CopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = true
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(copied ? 0.9 : 0.55))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("답변 복사", "Copy reply", "复制回复"))
        .task(id: copied) {
            guard copied, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            copied = false
        }
        .padding(.trailing, -6)
    }
}

/// The next-step box on the 세션 화면, under its reply: the question, its buttons, and a line of
/// the user's own.
private struct NextStepStrip: View {
    let step: SessionDetailNextStep
    let accent: Color

    var body: some View {
        let question = step.request.questions.first
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Text(question?.question ?? "")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.92))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(action: step.onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("닫기", "Dismiss", "忽略"))
                .padding(.vertical, -4)
            }
            NextStepOptions(options: question?.options ?? [], accent: accent, onPick: step.onPick, sending: step.sending)
            if let onReply = step.onReply {
                NextStepReplyField(requestId: step.request.id, sending: step.sending != nil, onSend: onReply)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard(cornerRadius: 12)
        .popIn(delay: 0.1)
    }
}
