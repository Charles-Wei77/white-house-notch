import SwiftUI

/// The Agents tab of the open panel: what waits on the user (NEEDS YOU cards), the usage
/// cards, agent-autoloop's desk, the todo lists and the sessions. The usage cards and the
/// desk are views of their own, handed the managers they read.
extension ClangNotchContentView {
    @ViewBuilder
    var aiExpandedContent: some View {
        ScrollViewReader { proxy in
            agentsTab
                .task(id: pointedOut) {
                    guard pointedOut != nil else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(Self.sessionsCardID, anchor: .top) }
                }
        }
    }

    private static let sessionsCardID = "sessions"

    private var agentsTab: some View {
        ScrollView(.vertical) {
            VStack(spacing: 12) {
                if settings.showSourceCodex, let request = codexManager.pendingInputRequests.first {
                    let sessionId = codexManager.sessionStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                    NotchSection(title: L("NEEDS YOU · Codex", "NEEDS YOU · Codex", "等你处理 · Codex"), rail: codexGlowColor, onDismiss: { codexManager.withdrawInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: "Codex", accentColor: .blue,
                                            onSubmit: codexQuestionAnswer(for: request),
                                            openTitle: sessionId.map { openTitle(.codex, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.codex, id) {
                                                    acknowledgeCodex(request.id, sessionId: id)
                                                } else {
                                                    focusSession(.codex, id)
                                                    notchVM.close()
                                                }
                                            } })
                        .id(request.id)
                    }
                }
                if settings.showSourceClaudeCode && settings.showPermissionIndicator && !claudeCodeManager.sessionsNeedingPermission.isEmpty {
                    NotchSection(title: L("NEEDS YOU · Claude", "NEEDS YOU · Claude", "等你处理 · Claude"), rail: claudeGlowColor, onDismiss: {
                        if let session = claudeCodeManager.sessionsNeedingPermission.first {
                            claudeCodeManager.dismissPermission(sessionId: session.id)
                        }
                    }) {
                        let permissionSession = claudeCodeManager.sessionsNeedingPermission.first
                        Button {
                            if let permissionSession {
                                if acknowledgesOnly(.claude, permissionSession.id) {
                                    claudeCodeManager.dismissPermission(sessionId: permissionSession.id)
                                } else {
                                    focusSession(.claude, permissionSession.id)
                                    notchVM.close()
                                }
                            }
                        } label: {
                            Label(permissionSession.map { openTitle(.claude, $0.id) } ?? L("에디터에서 권한 확인", "Review permission in your editor", "请在编辑器里审核权限"),
                                  systemImage: permissionSession.map { acknowledgesOnly(.claude, $0.id) } == true ? "checkmark" : "arrow.up.forward.app")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.orange)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    }
                }
                // A next-step answer that couldn't be sent: why, for a few seconds.
                if let note = permissionCenter.deliveryNote {
                    Label(note, systemImage: "info.circle")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WhiteHouse.gold)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .transition(.opacity)
                }
                if settings.showSourceClaudeCode, let request = claudeCodeManager.pendingInputRequests.first {
                    let sessionId = claudeCodeManager.sessionStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
                    NotchSection(title: L("NEEDS YOU · Claude", "NEEDS YOU · Claude", "等你处理 · Claude"), rail: claudeGlowColor, onDismiss: { claudeCodeManager.withdrawInputRequest(id: request.id) }) {
                        QuestionOptionsView(questions: request.questions, sourceName: "Claude", accentColor: .orange,
                                            // A question or next-step box the notch can answer: its options are
                                            // buttons here too, as in the dropdown.
                                            onSubmit: request.isWrapUp ? nextStepSubmit(for: request, sessionId: sessionId)
                                                : claudeQuestionAnswer(for: request),
                                            openTitle: sessionId.map { openTitle(.claude, $0) },
                                            onOpen: sessionId.map { id in {
                                                if acknowledgesOnly(.claude, id) {
                                                    acknowledgeClaude(request.id, sessionId: id)
                                                } else {
                                                    focusSession(.claude, id)
                                                    notchVM.close()
                                                }
                                            } })
                            .id(request.id)
                        if request.isWrapUp, let reply = nextStepReply(for: request, sessionId: sessionId) {
                            NextStepReplyField(requestId: request.id, onSend: reply)
                                .id(request.id)
                        }
                    }
                }


                UsageOverview(settings: settings, codexManager: codexManager)

                // White House: agent-autoloop's desk — open cards and today's tally.
                // A click anywhere on it but its own buttons opens the brief, not only 白宫 above.
                if autoloop.isAvailable {
                    NotchSection(title: autoloop.needsSignature ? "AUTOLOOP · 待签法案" : "AUTOLOOP · 在办",
                                 rail: autoloop.needsSignature ? WhiteHouse.red : nil,
                                 onOpen: { PresidentsBriefWindowController.shared.show() }) {
                        AutoloopDesk(autoloop: autoloop, modeSwitchAnimation: modeSwitchAnimation)
                    }
                }

                // Show todo list if enabled and has items
                if settings.showSourceClaudeCode && settings.showTodoList && !claudeCodeManager.state.todos.isEmpty {
                    NotchSection(title: claudeCodeManager.selectedSession.map { L("Current Tasks · \($0.displayName)", "Current Tasks · \($0.displayName)", "当前任务 · \($0.displayName)") } ?? L("Current Tasks", "Current Tasks", "当前任务")) {
                        TodoListView(todos: claudeCodeManager.state.todos, maxItems: 4)
                    }
                }

                if settings.showSourceGemini, settings.showTodoList, let plan = geminiManager.planSession {
                    NotchSection(title: L("Current Tasks · \(plan.name)", "Current Tasks · \(plan.name)", "当前任务 · \(plan.name)")) {
                        TodoListView(todos: plan.steps, maxItems: 4)
                    }
                }

                // The outer AI scroll view owns scrolling, so the session list renders all rows.
                SessionsCard(manager: claudeCodeManager, codexManager: codexManager, pointedOut: pointedOut,
                             onOpen: { session in open(session) { showSessionDetail(session) } },
                             onSelect: { showSessionDetail($0) })
                    .id(Self.sessionsCardID)

            }
            .padding(.horizontal, 1)
            .padding(.top, 1)
            .padding(.bottom, 8)
            // Its natural height, whatever the scroll view's: the open panel hugs it.
            .onGeometryChange(for: CGFloat.self, of: { ceil($0.size.height) }) { height in
                if abs(height - (aiContentHeight ?? -1)) > 0.5 { aiContentHeight = height }
            }
        }
        .scrollIndicators(.visible)
    }

    /// The Agents tab's usage cards: Claude's and Codex's, each while its setting is on.
    struct UsageOverview: View {
        @ObservedObject var settings: AppSettings
        @ObservedObject var codexManager: CodexManager

        var body: some View {
            VStack(spacing: 12) {
                // The demo's Codex-only scene has no Claude card at all.
                // 白宫刘海：额度功能关掉时整块不显示，不再提示"去设置里打开"
                if settings.showSourceClaudeCode && settings.enableClaudeUsage && !(DemoMode.isActive && DemoMode.scene == .codex) {
                    NotchSection {
                        ClaudeUsageNotchSection()
                    }
                }
                // The demo's Claude-only scenes have no Codex card at all (it read "no usage data yet").
                if settings.showSourceCodex && settings.showCodexUsage,
                   !(DemoMode.isActive && (DemoMode.scene == .claude || DemoMode.scene == .ssh)) {
                    NotchSection {
                        if codexManager.rateLimits.hasData {
                            CodexUsageNotchSection(rateLimits: codexManager.rateLimits)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Codex")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(NotchPalette.ink.opacity(0.55))
                                Text(L("아직 사용량 데이터가 없습니다. Codex 세션에서 한도 정보가 수신되면 표시됩니다.", "No usage data yet. It appears once a Codex session reports its limits.", "还没有用量数据。Codex 会话报告额度后就会显示。"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The Agents tab's autoloop section: a one-line tally, then every open card with its
    /// actions (ask, notice) or as plain text (fyi).
    struct AutoloopDesk: View {
        @ObservedObject var autoloop: AutoloopManager
        let modeSwitchAnimation: Animation

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    WhiteHouseSeal(size: 14, urgent: autoloop.needsSignature)
                    Text(autoloop.summary.line)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(WhiteHouse.ivory.opacity(0.75))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    // 撤案 cards still on screen for their 撤销 don't count.
                    if !autoloop.openCards.isEmpty {
                        Text("\(autoloop.openCards.count) 件")
                            .font(WhiteHouse.serif(11))
                            .foregroundColor(autoloop.needsSignature ? WhiteHouse.brightRed : WhiteHouse.lightGold)
                    }
                }
                if autoloop.cards.isEmpty {
                    Text("案头无待签法案。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    // The newest first (`NewestFirst`): the hub numbers its cards as they come.
                    ForEach(autoloop.cards.reversed()) { card in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(card.isAsk ? "待签" : card.isNotice ? "通知" : "知悉")
                                    .font(WhiteHouse.serif(9.5, weight: .bold))
                                    .foregroundColor(card.isAsk ? WhiteHouse.brightRed : WhiteHouse.lightGold)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().strokeBorder(card.isAsk ? WhiteHouse.red : WhiteHouse.gold.opacity(0.6), lineWidth: 1))
                                if let rule = card.rule, !rule.isEmpty {
                                    Text(rule)
                                        .font(.system(size: 10))
                                        .foregroundColor(WhiteHouse.ivory.opacity(0.5))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if let origin = autoloop.origins[card.id] { OpenOriginChip(link: origin) }
                                Text("#\(card.id)")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(WhiteHouse.ivory.opacity(0.4))
                            }
                            BillCardContent(card: card, receipt: autoloop.receipts[card.id], textLines: 3,
                                            onSign: { autoloop.sign(card, option: $0) },
                                            onAnnotate: { text in
                                                autoloop.annotate(card, text: text)
                                                NotchPanel.giveKeyboardBack()
                                            },
                                            onAcknowledge: { autoloop.acknowledge(card) },
                                            withdrawal: autoloop.withdrawing[card.id],
                                            onWithdraw: card.isAsk || card.isNotice
                                                ? { BillWithdrawals.shared.withdraw(card: card, reason: nil) } : nil,
                                            onUndoWithdraw: { BillWithdrawals.shared.undoCard(card.id) },
                                            precedent: autoloop.precedents[card.id],
                                            planOpen: autoloop.openPlans.contains(card.id),
                                            onTogglePlan: { autoloop.togglePlan(card) },
                                            onRemember: autoloop.canRemember(card) ? { autoloop.remember(card) } : nil)
                        }
                        .transition(.blurFade(radius: 4).combined(with: .opacity))
                    }
                }
            }
            .animation(modeSwitchAnimation, value: autoloop.cards)
        }
    }
}
