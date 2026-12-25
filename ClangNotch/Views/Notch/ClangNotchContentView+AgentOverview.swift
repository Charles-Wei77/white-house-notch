import SwiftUI

/// The 요약 줄 at the head of the open panel: whether the agents work and how many sessions
/// do, the sessions per agent, and the message box: how many wait on the user, else how many
/// finished unseen, and a click leads to them. A view of its own, handed the managers it counts
/// from and the glow the notch's border has.
extension ClangNotchContentView {
    private var overviewHasActivity: Bool {
        claudeHasRealActivity
            || codexHasRealActivity || geminiHasRealActivity
    }

    /// 요약 줄, at the head of the open notch so it shows on every tab.
    var agentOverview: some View {
        AgentOverview(settings: settings, claudeCodeManager: claudeCodeManager, codexManager: codexManager,
                      geminiManager: geminiManager, overviewHasActivity: overviewHasActivity,
                      overviewGlow: overviewGlow, attention: attentionBadge)
    }

    private var attentionBadge: AgentOverview.Badge? {
        let (waiting, finished) = sessionsForYou
        guard !waiting.isEmpty || !finished.isEmpty else { return nil }
        let help = (waiting + finished).map { "\(shortName($0))\(L(": ", ": ", "："))\(news(of: $0))" }
        return AgentOverview.Badge(tally: AttentionTally(waiting: waiting.count, finished: finished.count),
                                   help: help.joined(separator: "\n")) {
            go(to: waiting.isEmpty ? finished : waiting, news: waiting.isEmpty)
        }
    }

    /// The 요약 줄 as drawn.
    struct AgentOverview: View {
        @ObservedObject var settings: AppSettings
        @ObservedObject var claudeCodeManager: ClaudeCodeManager
        @ObservedObject var codexManager: CodexManager
        @ObservedObject var geminiManager: GeminiManager
        let overviewHasActivity: Bool
        let overviewGlow: GlowSweepText
        let attention: Badge?

        /// The message box: what it counts, who they are, and the way there.
        struct Badge {
            let tally: AttentionTally
            let help: String
            let open: () -> Void
        }

        var body: some View {
            HStack(spacing: 12) {
                counts
                    .accessibilityElement(children: .combine)
                if let attention {
                    button(attention)
                        .modifier(Breathing(active: attention.tally.waiting > 0))
                        .help(attention.help)
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        }

        private func button(_ badge: Badge) -> some View {
            Button(action: badge.open) {
                HStack(spacing: 5) {
                    AttentionSign(tally: badge.tally, place: .overview)
                    Text("\(badge.tally.count)")
                        .foregroundStyle(badge.tally.tint)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(badge.tally.waiting > 0 ? .red.opacity(0.18) : NotchPalette.ink.opacity(0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(NotchPressButtonStyle())
            .accessibilityLabel(badge.help)
        }

        private var counts: some View {
            HStack(spacing: 12) {
                // How many sessions are working right now.
                let working = (settings.showSourceClaudeCode ? claudeCodeManager.workingCount : 0)
                    + (settings.showSourceCodex ? codexManager.workingCount : 0)
                    + (settings.showSourceGemini ? geminiManager.workingCount : 0)
                let glow = overviewGlow
                HStack(spacing: 6) {
                    StatusDot(active: overviewHasActivity, color: glow.color, secondary: glow.secondary)
                    // Lit by the glow while working; the grey only reaches the text when idle.
                    SweptText(text: !overviewHasActivity ? L("대기 중", "Quiet", "空闲")
                              : working > 0 ? L("작업 중 \(working)", "Working \(working)", "工作中 \(working)") : L("작업 중", "Working", "工作中"),
                              glow: glow)
                        .foregroundStyle(NotchPalette.ink.opacity(0.55))
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Capsule().fill(NotchPalette.ink.opacity(0.08)))
                // Sessions per agent, by logo; an agent with none is left out.
                let claudeCount = settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.count : 0
                if claudeCount > 0 {
                    let count = claudeCount
                    overviewAgentCount(Image("ClaudeIcon").resizable(), count)
                        .help(L("Claude 세션 \(count)", "Claude sessions: \(count)", "Claude 会话：\(count)"))
                }
                let codexCount = settings.showSourceCodex ? codexManager.availableSessions.count : 0
                if codexCount > 0 {
                    let count = codexCount
                    overviewAgentCount(Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink), count)
                        .help(L("Codex 세션 \(count)", "Codex sessions: \(count)", "Codex 会话：\(count)"))
                }
                let geminiCount = settings.showSourceGemini ? geminiManager.availableSessions.count : 0
                if geminiCount > 0 {
                    let count = geminiCount
                    overviewAgentCount(Image("GeminiIcon").resizable(), count)
                        .help(L("Antigravity 세션 \(count)", "Antigravity sessions: \(count)", "Antigravity 会话：\(count)"))
                }
            }
        }

        private func overviewAgentCount(_ logo: some View, _ count: Int) -> some View {
            HStack(spacing: 4) {
                logo.frame(width: 12, height: 12)
                Text("\(count)")
            }
        }
    }

    /// "작업 중" lit in the working agent's colour like the glow; several working → it alternates between two.
    private var overviewGlow: GlowSweepText {
        if let sharedGlow {
            let (first, second) = (glow(of: sharedGlow.first), glow(of: sharedGlow.second))
            return GlowSweepText(active: true, color: first.glow, bright: first.bright,
                                 secondary: second.glow, secondaryBright: second.bright)
        }
        let (color, bright) = glow(of: glowAgent)
        return GlowSweepText(active: overviewHasActivity, color: color, bright: bright)
    }
}
