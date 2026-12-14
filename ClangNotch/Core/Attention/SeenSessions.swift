import AppKit

/// 看过就走 (`SessionRetention.Seen`): while the Claude or ChatGPT app is in front, looks every
/// few seconds at which finished sessions' conversations are on screen, and takes the looked-at
/// ones off the Sessions 카드 until they are written to again. Only a session that says it is
/// done goes; a pinned row stays, and so does one that asks a next step or ended on 没收尾. A copy started to look at something never does this: the marks
/// are the installed app's.
@MainActor
final class SeenSessions {
    static let shared = SeenSessions()

    private var rule = SessionRetention.Seen()
    private var loop: Task<Void, Never>?
    /// Each asks its app's window, and finds the session's name once; made anew when an app comes to the front.
    private var watchers: [String: @Sendable () async -> Bool] = [:]
    private var observer: NSObjectProtocol?
    private static let apps: Set<String> = [ComposerSender.claudeBundle, "com.openai.codex"]
    private static let every: Duration = .seconds(4)

    func start() {
        guard observer == nil, Overnight.recordsHere, !DemoMode.isActive else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let bundle = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            Task { @MainActor in self?.frontChanged(to: bundle) }
        }
        frontChanged(to: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func frontChanged(to bundle: String?) {
        loop?.cancel()
        loop = nil
        rule = SessionRetention.Seen()
        watchers = [:]
        guard let bundle, Self.apps.contains(bundle) else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.every)
                guard !Task.isCancelled else { return }
                await self?.look()
            }
        }
    }

    /// The rows that say themselves they are done (收尾了, or a closing box that asks nothing),
    /// not pinned. One that ended on 没收尾 or a question waits on the user and stays (the user,
    /// 2026-12-13: a Codex thread waiting for a sign-in was taken off after one look).
    private func resting() -> [(id: String, agent: AgentKind)] {
        let pinned = SessionRetention.pinned
        let claude = ClaudeCodeManager.shared, codex = CodexManager.shared
        let rows = claude.availableSessions.filter { claude.sessionStates[$0.id]?.isSettled == true }.map { (id: $0.id, agent: AgentKind.claude) }
            + codex.availableSessions.filter { codex.sessionStates[$0.id]?.isSettled == true }.map { (id: $0.id, agent: AgentKind.codex) }
        return rows.filter { !pinned.contains($0.id) }
    }

    private func look() async {
        var onScreen: Set<String> = []
        for row in resting() {
            if watchers[row.id] == nil { watchers[row.id] = AttentionGate.watcher(for: row.agent, sessionId: row.id) }
            if let isWatched = watchers[row.id], await isWatched() { onScreen.insert(row.id) }
        }
        guard !Task.isCancelled else { return }
        // One that started again while its window was being asked is no longer at rest.
        let seen = rule.look(onScreen: onScreen).intersection(resting().map(\.id))
        guard !seen.isEmpty else { return }
        SessionRetention.close(Array(seen))
        for id in seen.sorted() { AttentionLog.write("left: session \(id.prefix(8)), finished and looked at") }
        ClaudeCodeManager.shared.scanForSessions()
        CodexManager.shared.scanForSessions()
    }
}
