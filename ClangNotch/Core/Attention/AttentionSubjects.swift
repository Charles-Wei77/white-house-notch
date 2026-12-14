import Foundation

extension AttentionGate {
    /// The way to ask whether a session's conversation is on screen, for the two apps whose
    /// window says which conversation it shows: a Claude desktop-app session's page is titled
    /// with the session's name, the ChatGPT app's window with the Codex thread's. nil for the
    /// rest (a terminal, an editor, an SSH host). A name another conversation shares answers
    /// "not looking": the window couldn't say which of them it shows.
    static func watcher(for agent: AgentKind, sessionId: String?) -> (@Sendable () async -> Bool)? {
        guard !DemoMode.isActive, let sessionId else { return nil }
        let bundle: String, pages: Bool
        let title: SessionTitle
        switch agent {
        case .claude:
            guard let desktop = ClaudeCodeManager.shared.desktopAppSession(for: sessionId) else { return nil }
            // Read from the app's session store on first use, off the main thread.
            (bundle, pages, title) = (ComposerSender.claudeBundle, true, SessionTitle { SessionAppResolver.claudeDesktopTitle(session: desktop) })
        case .codex:
            let names = CodexManager.shared.threadNames
            guard CodexManager.shared.sessionAppDestinations[sessionId] == .codex,
                  let name = names[sessionId], !name.isEmpty,
                  names.values.filter({ $0 == name }).count == 1 else { return nil }
            (bundle, pages, title) = ("com.openai.codex", false, SessionTitle { name })
        case .gemini:
            return nil
        }
        return {
            let idle = FrontConversation.idleSeconds()
            guard idle < AttentionRule.idleLimit, let title = title.value else { return false }
            return AttentionRule.isWatching(idleSeconds: idle, shown: await FrontConversation.shown(inApp: bundle, pages: pages),
                                            title: title, pages: pages)
        }
    }
}

/// A session's name, found once.
private final class SessionTitle: @unchecked Sendable {
    private let lock = NSLock()
    private let find: @Sendable () -> String?
    private var found: String??

    init(_ find: @escaping @Sendable () -> String?) { self.find = find }

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        if let found { return found }
        let title = find()
        found = .some(title)
        return title
    }
}
