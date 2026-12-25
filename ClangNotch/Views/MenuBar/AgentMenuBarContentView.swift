import SwiftUI

/// What the menu bar icon and the popover header summarise. Both read this so they agree.
enum MenuBarActivity: Equatable {
    case idle
    /// The agents at work, in `AgentKind`'s order, and how many sessions.
    case working([AgentKind], count: Int)
    case needsPermission(Int)
    case awaitingAnswer(Int)

    @MainActor static var current: MenuBarActivity {
        // Switched off, Claude is still followed; the other two have no sessions then.
        let claudeShown = AppSettings.shared.showSourceClaudeCode
        let permissions = (claudeShown ? ClaudeCodeManager.shared.sessionsNeedingPermission.count : 0)
            + CodexManager.shared.sessionsNeedingPermission.count
        let waiting = (claudeShown ? ClaudeCodeManager.shared.sessionsWaitingOnYou.count : 0)
            + CodexManager.shared.sessionsWaitingOnYou.count + GeminiManager.shared.sessionsWaitingOnYou.count
        if waiting > permissions { return .awaitingAnswer(waiting - permissions) }
        if permissions > 0 { return .needsPermission(permissions) }
        let claude = claudeShown ? ClaudeCodeManager.shared.sessionStates.values.filter(\.isActive).count : 0
        let codex = CodexManager.shared.sessionStates.values.filter(\.isActive).count
        let gemini = GeminiManager.shared.workingCount
        let count = claude + codex + gemini
        let agents = [(AgentKind.claude, claude), (.codex, codex), (.gemini, gemini)].filter { $0.1 > 0 }.map(\.0)
        return count > 0 ? .working(agents, count: count) : .idle
    }

    var label: String {
        switch self {
        case .idle: return L("대기 중", "Idle", "空闲")
        case .working(_, let count): return L("작업 중 · \(count)", "Working · \(count)", "工作中 · \(count)")
        case .needsPermission(let count): return L("권한 승인 대기 · \(count)", "Waiting for permission · \(count)", "等待授权 · \(count)")
        case .awaitingAnswer(let count): return L("답변 대기 · \(count)", "Waiting for your answer · \(count)", "等你回答 · \(count)")
        }
    }

    var symbolName: String {
        if case .needsPermission = self { return "hand.raised.fill" }
        if case .awaitingAnswer = self { return "bubble.left.and.bubble.right" }
        return "wand.and.stars"
    }

    /// Claude is orange, Codex blue, Antigravity green, several at once a blend; waiting is red.
    var tints: [Color] {
        switch self {
        case .idle: return [.secondary]
        case .working(let agents, _):
            let pairs: [[Color]] = agents.map { agent in
                switch agent {
                case .claude: [.orange, .pink]
                case .codex: [.blue, .cyan]
                case .gemini: [NotchPalette.antigravity, NotchPalette.antigravityBright]
                }
            }
            return pairs.count == 1 ? pairs[0] : pairs.map { $0[0] }
        case .needsPermission, .awaitingAnswer: return [.red]
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: tints, startPoint: .leading, endPoint: .trailing)
    }
}

/// The menu bar is the one surface that survives full-screen apps hiding the notch, so it
/// carries what you would otherwise open the notch for: agent state and the usage gauges.
struct AgentMenuBarContentView: View {
    @ObservedObject private var claudeCodeManager = ClaudeCodeManager.shared
    @ObservedObject private var codexManager = CodexManager.shared
    @ObservedObject private var geminiManager = GeminiManager.shared
    @ObservedObject private var tworld = TWorldSession.shared
    @ObservedObject private var network = NetworkInfoManager.shared
    @StateObject private var settings = AppSettings.shared
    @StateObject private var keyboardLockManager = KeyboardLockManager.shared

    var body: some View {
        let activity = MenuBarActivity.current
        VStack(spacing: 12) {
            MenuSection {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(activity.gradient.opacity(0.15))
                        Image(systemName: activity.symbolName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(activity.gradient)
                    }
                    .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("白宫刘海")
                            .font(.system(size: 13, weight: .semibold))
                        Text(activity.label)
                            .font(.system(size: 10))
                            .foregroundStyle(activity.gradient)
                            .lineLimit(1)
                    }

                    Spacer()

                    Text([settings.showSourceClaudeCode ? "Claude \(claudeCodeManager.availableSessions.count)" : nil,
                          settings.showSourceCodex ? "Codex \(codexManager.availableSessions.count)" : nil,
                          settings.showSourceGemini ? "Antigravity \(geminiManager.availableSessions.count)" : nil]
                        .compactMap(\.self).joined(separator: " · "))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }

            if (settings.enableKeyboardLock || keyboardLockManager.isLocked) && keyboardLockManager.hasAccessibilityPermission {
                MenuSection {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill((keyboardLockManager.isLocked ? Color.green : Color.secondary).opacity(0.15))
                            Image(systemName: keyboardLockManager.isLocked ? "lock.fill" : "lock.open.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(keyboardLockManager.isLocked ? .green : .secondary)
                        }
                        .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("키보드 잠금", "Keyboard Lock", "键盘锁"))
                                .font(.system(size: 13, weight: .semibold))
                            Text(keyboardLockManager.isLocked ? L("모든 입력 차단 중", "Blocking all input", "正在屏蔽所有输入") : L("차단 안 함", "Not blocking", "未屏蔽"))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                        }

                        Spacer()

                        Toggle("", isOn: Binding(
                            get: { keyboardLockManager.isLocked },
                            set: { _ in keyboardLockManager.toggle() }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                    }
                }
            }

            // 白宫刘海：额度功能关掉时整块不显示，不再提示"去设置里打开"
            if settings.showSourceClaudeCode && settings.enableClaudeUsage {
                MenuSection {
                    ClaudeUsageNotchSection()
                }
            }

            if settings.showSourceCodex && settings.showCodexUsage {
                MenuSection {
                    if codexManager.rateLimits.hasData {
                        ClangNotchContentView.CodexUsageNotchSection(rateLimits: codexManager.rateLimits)
                    } else {
                        hint("Codex", L("Codex 세션에서 한도 정보가 수신되면 표시됩니다.", "Appears once a Codex session reports its limits.", "Codex 会话报告额度后就会显示。"))
                    }
                }
            }

            // Same gate as the Speed tab: only while on the configured iPhone hotspot.
            if settings.enableTWorld, !settings.tworldHotspotSSID.isEmpty, network.ssid == settings.tworldHotspotSSID,
               !tworld.requiresLogin || tworld.balance != nil {
                TWorldUsageView()
            }

            MenuSection {
                Button {
                    PresidentsBriefWindowController.shared.show()
                } label: {
                    HStack(spacing: 8) {
                        WhiteHouseSeal(size: 16)
                        Text("白宫 · 总统每日简报")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(WhiteHouse.lightGold)
                        Spacer()
                        Image(systemName: "macwindow")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.45))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            MenuSection {
                HStack {
                    Button {
                        openSettings()
                    } label: {
                        Label(L("설정…", "Settings…", "设置…"), systemImage: "gearshape")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Label(L("종료", "Quit", "退出"), systemImage: "power")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.red)
                }
            }
        }
        .padding(12)
        .id(settings.settingsLanguage)
        .frame(width: 300)
        // Solid, like the notch. NSPopover's own backing is light and its vibrancy fades
        // further when the popover loses key, which washed out the white-on-dark cards.
        .background(Color(white: 0.11))
        // `requiresLogin` starts true until the Keychain has been read; without this the
        // T world card never appears unless the Speed tab was opened first.
        .task {
            network.refresh()
            await tworld.prepare()
        }
    }

    private func hint(_ title: String, _ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.55))
            Text(message)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow")), to: NSApp.delegate, from: nil)
    }
}

private struct MenuSection<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(0.1))
        )
    }
}

#Preview {
    AgentMenuBarContentView()
}
