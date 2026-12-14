import SwiftUI

/// The 요약 줄 at the head of the open panel: whether the agents work and how many sessions
/// do, the sessions per agent, and how many wait on the user. A view of its own, handed the
/// managers it counts from and the glow the notch's border has.
extension ClangNotchContentView {
    private var overviewHasActivity: Bool {
        (settings.showSourceClaudeCode && claudeHasRealActivity)
            || codexHasRealActivity || geminiHasRealActivity
    }

    /// 요약 줄, at the head of the open notch so it shows on every tab.
    var agentOverview: some View {
        AgentOverview(settings: settings, claudeCodeManager: claudeCodeManager, codexManager: codexManager,
                      geminiManager: geminiManager, overviewHasActivity: overviewHasActivity,
                      overviewGlow: overviewGlow, attentionCount: attentionCount)
    }

    /// The 요약 줄 as drawn.
    struct AgentOverview: View {
        @ObservedObject var settings: AppSettings
        @ObservedObject var claudeCodeManager: ClaudeCodeManager
        @ObservedObject var codexManager: CodexManager
        @ObservedObject var geminiManager: GeminiManager
        let overviewHasActivity: Bool
        let overviewGlow: GlowSweepText
        let attentionCount: Int

        var body: some View {
            HStack(spacing: 12) {
                // How many sessions are working right now.
                let working = (settings.showSourceClaudeCode
                               ? claudeCodeManager.availableSessions.filter { claudeCodeManager.sessionStates[$0.id]?.isActive == true }.count : 0)
                    + (settings.showSourceCodex
                       ? codexManager.availableSessions.filter { codexManager.sessionStates[$0.id]?.isActive == true }.count : 0)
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
                if attentionCount > 0 {
                    Label("\(attentionCount)", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                        .foregroundStyle(.red)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background(Capsule().fill(Color.red.opacity(0.18)))
                        .modifier(Breathing(active: true))
                        .help(L("답변·승인 대기", "Waiting for your response", "等你回应"))
                }
            }
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .accessibilityElement(children: .combine)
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
