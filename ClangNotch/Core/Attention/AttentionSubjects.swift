import AppKit
import Combine
import SQLite3

extension AttentionGate {
    static let shared = AttentionGate { await ConversationsOnScreen.shared.ids(of: $0) }

    /// The conversation a session is, by the id `ConversationsOnScreen` knows it under, for the two
    /// apps whose window says which conversation it shows: a Claude desktop-app session
    /// (`local_…`) and a Codex thread open in the ChatGPT app. nil for the rest (a terminal, an
    /// editor, an SSH host).
    static func conversation(for agent: AgentKind, sessionId: String?) -> String? {
        guard !DemoMode.isActive, let sessionId else { return nil }
        switch agent {
        case .claude: return ClaudeCodeManager.shared.desktopAppSession(for: sessionId)
        case .codex: return CodexManager.shared.sessionAppDestinations[sessionId] == .codex ? sessionId : nil
        case .gemini: return nil
        }
    }
}

/// The conversations on the user's screen.
private actor ConversationsOnScreen {
    static let shared = ConversationsOnScreen()
    private static let apps = [ComposerSender.claudeBundle: true, "com.openai.codex": false]

    /// The session each side chat asked about was opened from, itself for any other. Reading that
    /// takes the session's whole record, some 400 KB, and it only changes when a side chat is made
    /// a session of its own.
    private var parents: [String: (at: Date, id: String)] = [:]
    private static let askAgainAfter: TimeInterval = 10

    /// Those of `asked` that are on screen.
    func ids(of asked: Set<String>) async -> Set<String> {
        guard !asked.isEmpty, let front = await FrontConversation.shown(in: Self.apps) else { return [] }
        guard front.app == ComposerSender.claudeBundle else {
            return AttentionRule.threads(called: front.labels, await MainActor.run { CodexManager.shared.threadNames })
                .intersection(asked)
        }
        let shown = AttentionRule.conversations(at: front.labels)
        guard !shown.isEmpty else { return [] }
        // A side chat shows beside the session it was opened from, and the page has that one's address.
        return asked.filter { shown.contains($0) || shown.contains(parent(of: $0)) }
    }

    private func parent(of session: String) -> String {
        if let known = parents[session], Date().timeIntervalSince(known.at) < Self.askAgainAfter { return known.id }
        let id = SessionAppResolver.claudeSideChatParent(session: session) ?? session
        parents[session] = (Date(), id)
        return id
    }
}

// MARK: - 没看

extension UnseenFinishes {
    static let shared: UnseenFinishes = {
        let defaults = UserDefaults.standard
        let key = "unseenFinishes"
        // The first time there is nothing to go by for what finished before.
        var record = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }
            ?? Record(since: Date())
        if DemoMode.isActive { record = Record(since: .distantPast) }
        // The Mac was shut down since: the list was cleared with it.
        let cleared = SessionRetention.clearedAt
        record.unseen = record.unseen.filter { $0.value.at > cleared }
        return UnseenFinishes(record, sessions: listed, witness: evidence, tellBrief: { sessions in
            Overnight.shared.markSeen(sessions.map { SessionWhereabouts.briefId($0.agent, $0.row) }, at: Date())
        }) { record in
            // Another copy running beside the app marks its own list and leaves the app's record alone.
            guard HookInstall.allowed, let data = try? JSONEncoder().encode(record) else { return }
            defaults.set(data, forKey: key)
        }
    }()

    /// Before anything lists the sessions: the unseen ones stay listed whatever their age.
    func start() {
        follow(ClaudeCodeManager.shared.objectWillChange
            .merge(with: CodexManager.shared.objectWillChange, GeminiManager.shared.objectWillChange)
            .eraseToAnyPublisher())
    }

    private static func listed() -> [FinishedSession] {
        let settings = AppSettings.shared
        var sessions: [FinishedSession] = []
        if settings.showSourceClaudeCode {
            let claude = ClaudeCodeManager.shared
            for session in claude.availableSessions {
                guard let state = claude.sessionStates[session.id] else { continue }
                sessions.append(FinishedSession(
                    id: session.terminalSessionId ?? session.id, row: session.id, agent: .claude, ended: state.ended,
                    standing: { state.standing }, lastUpdate: session.remoteHost == nil ? state.lastUpdateTime : nil,
                    isProgram: state.origin?.kind == .program, isAutomated: state.origin?.isAutomated == true,
                    transcript: claude.transcript(of: session.id)))
            }
        }
        if settings.showSourceCodex {
            let codex = CodexManager.shared
            for session in codex.availableSessions {
                guard let state = codex.sessionStates[session.id] else { continue }
                sessions.append(FinishedSession(
                    id: session.id, row: session.id, agent: .codex, ended: state.ended,
                    standing: { state.standing }, lastUpdate: state.lastUpdateTime, isProgram: session.isProgram,
                    // Once the user has written in an automation's thread, its turns are theirs.
                    isAutomated: codex.isAutomation(session.id) && state.lastUserPrompt?.hasPrefix("Automation:") != false))
            }
        }
        if settings.showSourceGemini {
            let gemini = GeminiManager.shared
            for session in gemini.availableSessions {
                guard let state = gemini.sessionStates[session.id] else { continue }
                sessions.append(FinishedSession(id: session.id, row: session.id, agent: .gemini, ended: state.ended,
                                                standing: { state.standing }, isProgram: state.isProgram))
            }
        }
        return sessions
    }

    private static func evidence(_ sessions: [FinishedSession]) async -> [String: FinishEvidence] {
        // A demo's sessions are in no app, so nobody has seen how they ended.
        guard !DemoMode.isActive, !sessions.isEmpty else { return [:] }
        var found: [String: FinishEvidence] = [:]
        var conversations: [String: String] = [:]
        for session in sessions {
            found[session.id] = FinishEvidence(appInFront: SessionWhereabouts.isAppInFront(session.agent, session.row))
            switch session.agent {
            case .claude: conversations[session.id] = await FinishNotes.shared.desktopSession(of: session)
            case .codex:
                if SessionWhereabouts.destination(.codex, session.row) == .codex { conversations[session.id] = session.id }
            case .gemini: break
            }
        }
        // Without Accessibility which conversation shows can't be told, only which app.
        let onScreen = AXIsProcessTrusted() ? await ConversationsOnScreen.shared.ids(of: Set(conversations.values)) : nil
        for (id, conversation) in conversations { found[id]?.onScreen = onScreen?.contains(conversation) }
        await FinishNotes.shared.fill(&found, sessions, conversations)
        return found
    }
}

/// What the agents' apps and transcripts note of a finish: read off the main thread, and a
/// transcript only again once it was written to.
private actor FinishNotes {
    static let shared = FinishNotes()
    private let launchedAt = Date()
    private var desktopSessions: [String: String] = [:]
    private var ownMessages: [URL: (modified: Date, last: OwnMessage?)] = [:]

    func desktopSession(of session: FinishedSession) async -> String? {
        if let known = desktopSessions[session.id] { return known }
        let found = await ClaudeCodeManager.shared.findDesktopAppSession(for: session.row)
        desktopSessions[session.id] = found
        return found
    }

    func fill(_ found: inout [String: FinishEvidence], _ sessions: [FinishedSession], _ conversations: [String: String]) {
        for session in sessions {
            if let transcript = session.transcript { found[session.id]?.wrote = lastOwnMessage(in: transcript) }
            if session.agent == .gemini, let note = GeminiAnnotation.read(session.id) {
                found[session.id]?.opened = note.viewed
                found[session.id]?.gone = note.archived
            }
            guard session.agent == .claude, let conversation = conversations[session.id],
                  let record = SessionAppResolver.claudeDesktopRecord(session: conversation) else { continue }
            found[session.id]?.opened = record.lastFocused
            found[session.id]?.gone = record.hasLeft(session.id)
        }
        // The Codex app's own marks say a thread is read, not since when, and it may have shown the
        // thread behind other windows: they count while it is in front, and for what ended before this launch.
        let threads = sessions.filter {
            $0.agent == .codex && conversations[$0.id] != nil
                && (found[$0.id]?.appInFront == true || $0.ended.map { $0.at < launchedAt } == true)
        }
        let read = Self.turnsRead(in: threads.map(\.id))
        for session in threads {
            if let turn = session.ended?.turn, let last = read[session.id] { found[session.id]?.read = last >= turn }
        }
    }

    private func lastOwnMessage(in transcript: URL) -> OwnMessage? {
        let modified = (try? FileManager.default.attributesOfItem(atPath: transcript.path)[.modificationDate]) as? Date ?? .distantPast
        if let known = ownMessages[transcript], known.modified == modified { return known.last }
        let last = OwnMessage.last(in: transcript)
        ownMessages[transcript] = (modified, last)
        return last
    }

    /// The last turn of each of these threads the Codex app has as read (`first_unread_turn` is
    /// empty then). Turn ids sort by time.
    private static func turnsRead(in threads: [String]) -> [String: String] {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/state_5.sqlite")
        guard !threads.isEmpty, let database = ReadOnlyDatabase.open(file) else { return [:] }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT thread_id, last_published_turn FROM thread_read_receipts WHERE first_unread_turn IS NULL AND thread_id IN ("
            + threads.map { _ in "?" }.joined(separator: ",") + ")"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in threads.enumerated() { sqlite3_bind_text(statement, Int32(index + 1), id, -1, transient) }
        var read: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            if let id = sqlite3_column_text(statement, 0), let turn = sqlite3_column_text(statement, 1) {
                read[String(cString: id)] = String(cString: turn)
            }
        }
        return read
    }
}
