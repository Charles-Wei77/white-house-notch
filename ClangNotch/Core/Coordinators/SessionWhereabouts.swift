import AppKit

/// Where a listed session is, whichever agent it is, and the way there: the notch's cards, its
/// list, its badges and the brief all go by this one.
@MainActor
enum SessionWhereabouts {
    /// Where opening the session goes: its terminal, desktop app or editor.
    static func destination(_ agent: AgentKind, _ sessionId: String) -> SessionAppDestination? {
        switch agent {
        case .claude:
            let manager = ClaudeCodeManager.shared
            guard let session = manager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return SessionAppDestination.claude(entrypoint: manager.sessionStates[sessionId]?.entrypoint ?? .unknown,
                                                ideName: session.ideName)
        case .codex:
            guard let session = CodexManager.shared.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return CodexManager.shared.appDestination(for: session)
        case .gemini:
            return GeminiManager.shared.destination(for: sessionId)
        }
    }

    private static func terminal(_ agent: AgentKind, _ sessionId: String) -> TerminalLocation? {
        switch agent {
        case .claude:
            let manager = ClaudeCodeManager.shared
            return manager.availableSessions.first { $0.id == sessionId }.flatMap { manager.terminalLocation(for: $0) }
        case .codex: return CodexManager.shared.sessionTerminals[sessionId]
        case .gemini: return GeminiManager.shared.terminals[sessionId]
        }
    }

    /// App-level: the session's terminal or editor is the frontmost app.
    static func isAppInFront(_ agent: AgentKind, _ sessionId: String) -> Bool {
        // Demo sessions have no app of their own; whatever is in front isn't theirs.
        guard !DemoMode.isActive else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let destination = destination(agent, sessionId) else { return false }
        if destination == .terminal, let terminal = terminal(agent, sessionId)?.bundleIdentifier {
            return terminal == front
        }
        return destination.bundleIdentifiers.contains(front)
    }

    /// Brings the session's app forward, on its own conversation or terminal tab where that can be
    /// done; its finish then counts as looked at. `onlyIfFound`: nothing opens unless it leads to
    /// the session itself. false when nothing came forward.
    @discardableResult
    static func open(_ agent: AgentKind, _ sessionId: String, onlyIfFound: Bool = false) async -> Bool {
        let opened: Bool
        switch agent {
        case .claude:
            guard let session = ClaudeCodeManager.shared.availableSessions.first(where: { $0.id == sessionId }) else { return false }
            opened = ClaudeCodeManager.shared.focusIDE(for: session, onlyIfFound: onlyIfFound)
        case .codex:
            guard let session = CodexManager.shared.availableSessions.first(where: { $0.id == sessionId }) else { return false }
            opened = await CodexManager.shared.focusApp(for: session, onlyIfFound: onlyIfFound)
        case .gemini:
            opened = await GeminiManager.shared.focusApp(for: sessionId, onlyIfFound: onlyIfFound)
        }
        if opened { UnseenFinishes.shared.see([sessionId], "opened from the notch") }
        return opened
    }
}
