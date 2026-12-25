import AppKit

/// A listed session, whichever agent it is: what it is called, where it is, and the way there. The
/// notch's cards, its list, its badges and the brief all go by this one.
@MainActor
enum SessionWhereabouts {
    /// What its row calls it; nil while it has no name.
    static func name(_ agent: AgentKind, _ sessionId: String) -> String? {
        let name: String? = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionStates[sessionId]?.name
        case .codex: CodexManager.shared.threadNames[sessionId]
        case .gemini: GeminiManager.shared.availableSessions.first { $0.id == sessionId }?.title
        }
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The path it works in; empty when it has none.
    static func path(_ agent: AgentKind, _ sessionId: String) -> String {
        switch agent {
        case .claude: ClaudeCodeManager.shared.availableSessions.first { $0.id == sessionId }?.workspacePath ?? ""
        case .codex: CodexManager.shared.availableSessions.first { $0.id == sessionId }?.cwd ?? ""
        case .gemini: GeminiManager.shared.availableSessions.first { $0.id == sessionId }?.cwd ?? ""
        }
    }

    static func folder(_ agent: AgentKind, _ sessionId: String) -> SessionFolder {
        SessionFolder(path: path(agent, sessionId))
    }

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

    static func isListed(_ agent: AgentKind, _ sessionId: String) -> Bool {
        switch agent {
        case .claude: ClaudeCodeManager.shared.availableSessions.contains { $0.id == sessionId }
        case .codex: CodexManager.shared.availableSessions.contains { $0.id == sessionId }
        case .gemini: GeminiManager.shared.availableSessions.contains { $0.id == sessionId }
        }
    }

    static func isWorking(_ agent: AgentKind, _ sessionId: String) -> Bool {
        let standing = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionStates[sessionId]?.standing
        case .codex: CodexManager.shared.sessionStates[sessionId]?.standing
        case .gemini: GeminiManager.shared.sessionStates[sessionId]?.standing
        }
        return standing == .working
    }

    /// The session as the brief's items name it.
    static func briefId(_ agent: AgentKind, _ sessionId: String) -> String {
        switch agent {
        case .claude:
            "claude:" + (ClaudeCodeManager.shared.availableSessions.first { $0.id == sessionId }
                .flatMap(ClaudeCodeManager.shared.conversationId(for:)) ?? sessionId)
        case .codex: "codex:" + sessionId
        case .gemini: "gemini:" + sessionId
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
            opened = await ClaudeCodeManager.shared.focusIDE(for: session, onlyIfFound: onlyIfFound)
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
