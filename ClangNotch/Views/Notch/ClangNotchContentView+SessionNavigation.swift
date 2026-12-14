import SwiftUI
import AppKit

/// Going from the notch to a session: its name and folder as the dropdowns print them, the
/// app, terminal or SSH host it lives in, the title of the button that goes there, and the
/// jump itself (or, for a session on an SSH host, the acknowledgement that stands in for it).
extension ClangNotchContentView {
    /// "세션 이름 · 폴더", or just the folder while the session has no name.
    func sessionLabel(_ source: AgentKind, _ sessionId: String) -> String {
        let title: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.title
        case .codex: codexManager.threadNames[sessionId]
        case .gemini: geminiManager.availableSessions.first { $0.id == sessionId }?.title
        }
        return [title, projectName(source, sessionId)].compactMap { $0 }.filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func projectName(_ source: AgentKind, _ sessionId: String) -> String {
        let cwd: String? = switch source {
        case .claude: claudeCodeManager.sessionStates[sessionId]?.cwd
        case .codex: codexManager.availableSessions.first { $0.id == sessionId }?.cwd
        case .gemini: geminiManager.availableSessions.first { $0.id == sessionId }?.cwd
        }
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Where clicking the session in the list would go: its terminal, desktop app or editor.
    func sessionDestination(_ source: AgentKind, _ sessionId: String) -> SessionAppDestination? {
        switch source {
        case .claude:
            guard let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return SessionAppDestination.claude(
                entrypoint: claudeCodeManager.sessionStates[sessionId]?.entrypoint ?? .unknown,
                ideName: session.ideName)
        case .codex:
            guard let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) else { return nil }
            return codexManager.appDestination(for: session)
        case .gemini:
            return geminiManager.destination(for: sessionId)
        }
    }

    private func sessionTerminal(_ source: AgentKind, _ sessionId: String) -> TerminalLocation? {
        switch source {
        case .claude:
            return claudeCodeManager.availableSessions.first { $0.id == sessionId }
                .flatMap { claudeCodeManager.terminalLocation(for: $0) }
        case .codex:
            return codexManager.sessionTerminals[sessionId]
        case .gemini:
            return geminiManager.terminals[sessionId]
        }
    }

    /// "터미널 열기" or "GUI 열기", by where the session runs; "확인" for one on an SSH host.
    func openTitle(_ source: AgentKind, _ sessionId: String) -> String {
        (sessionDestination(source, sessionId) ?? .terminal).openTitle
    }

    /// 확인 on an SSH host's question: the question goes, and so does the approval mark Claude
    /// Code raises alongside it (a `permission_prompt` notification), which otherwise stayed in
    /// the wing as Needs OK.
    func acknowledgeClaude(_ requestId: String, sessionId: String) {
        claudeCodeManager.dismissInputRequest(id: requestId)
        claudeCodeManager.dismissPermission(sessionId: sessionId)
    }

    /// The session runs on an SSH host: its button has nowhere to go and only clears the notice.
    func acknowledgesOnly(_ source: AgentKind, _ sessionId: String) -> Bool {
        sessionDestination(source, sessionId)?.acknowledgesOnly == true
    }

    /// App-level: the session's terminal or editor is the frontmost app.
    func isSessionAppFrontmost(_ source: AgentKind, _ sessionId: String) -> Bool {
        // Demo sessions have no app of their own; whatever is in front isn't theirs.
        guard !DemoMode.isActive else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let destination = sessionDestination(source, sessionId) else { return false }
        if destination == .terminal, let terminal = sessionTerminal(source, sessionId)?.bundleIdentifier {
            return terminal == front
        }
        return destination.bundleIdentifiers.contains(front)
    }

    /// The same destination as clicking the session in the list.
    func focusSession(_ source: AgentKind, _ sessionId: String) {
        switch source {
        case .claude:
            if let session = claudeCodeManager.availableSessions.first(where: { $0.id == sessionId }) {
                claudeCodeManager.focusIDE(for: session)
            }
        case .codex:
            if let session = codexManager.availableSessions.first(where: { $0.id == sessionId }) {
                codexManager.focusApp(for: session)
            }
        case .gemini:
            geminiManager.focusApp(for: sessionId)
        }
    }
}
