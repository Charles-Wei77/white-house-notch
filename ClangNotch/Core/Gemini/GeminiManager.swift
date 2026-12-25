import AppKit
import Combine

/// Antigravity app and CLI (`agy`) conversations (`GeminiHost`), shown as "Antigravity":
/// turns from their hooks (`GeminiHooks`, read by `GeminiTurns`), the running tool, model,
/// plan and background tasks from the transcript (`GeminiTranscript`), names and folders from
/// `GeminiSummaries`. Antigravity IDE writes elsewhere and is left out. Nothing here ever
/// starts `agy`: upstream's usage card does, so it isn't part of this.
///
/// No hook comes for an Esc or a Ctrl+C, for agy or the app quitting or being killed, or during
/// one long model call or command, so a running turn is checked while it runs: each second whether
/// the process holding its presence lock (found once) is still there, every few seconds the logs
/// for a cancel; a turn whose process wasn't found, after a minute without a word, by the lock.
/// How such a turn ended is then read from the app's own record of it (`settleEnds`).
@MainActor
final class GeminiManager: ObservableObject {
    static let shared = GeminiManager()

    @Published private(set) var availableSessions: [GeminiSession] = []
    @Published private(set) var sessionStates: [String: GeminiState] = [:]
    @Published private(set) var lastCompletedTurn: CompletedTurn?

    private var turns = GeminiTurns() {
        didSet { if turns.states != sessionStates { sessionStates = turns.states } }
    }

    /// Keeps the wing up between one turn's `Stop` and the next `PreInvocation`.
    private let activityGracePeriod: TimeInterval = 1
    private var lastActivityTime = Date.distantPast
    /// The process running each conversation, from its presence lock.
    private var pids: [String: pid_t] = [:]
    /// Where each CLI conversation's `agy` runs, or the Antigravity app.
    private(set) var terminals: [String: TerminalLocation] = [:]
    private var terminalLooked: Set<String> = []
    private let launchedAt = Date()
    /// Quiet this long, a running turn whose process isn't known yet is looked for again.
    private let quietBeforeProcessCheck: TimeInterval = 60
    private var processCheckedAt: [String: Date] = [:]

    private var transcriptDates: [String: Date] = [:]
    /// The last transcript summary of each conversation: its tasks between transcript changes.
    private var transcripts: [String: GeminiTranscript.Summary] = [:]
    /// Each conversation's `messages/` folder date when its task ends were last read, and those ends.
    private var taskEnds: [String: (date: Date?, ends: [String: GeminiTranscript.TaskEnd])] = [:]
    /// Working folders the hooks named.
    private var cwds: [String: String] = [:]
    private var summaries: [GeminiHost: (stamp: [Date?], rows: [String: GeminiSummaries.Row])] = [:]
    private var pollTimer: Timer?
    private var pollTick = 0
    private var cancelWatch = GeminiCancelWatch()
    private var scanTimer: Timer?
    /// A scan waiting on its process lookup: the next one skips rather than run two at once.
    private var scanning = false
    private var graceRedraw: Task<Void, Never>?

    private init() {
        if AppSettings.shared.showSourceGemini { setTrackingEnabled(true) }
    }

    var hasAnySessionActivity: Bool {
        sessionStates.values.contains(where: \.isActive)
            || Date().timeIntervalSince(lastActivityTime) < activityGracePeriod
    }

    /// The working session the wing speaks for: the one whose turn started last.
    var wingState: GeminiState? {
        sessionStates.values.filter(\.isActive)
            .max { ($0.turnStartTime ?? .distantPast) < ($1.turnStartTime ?? .distantPast) }
    }

    var workingCount: Int { sessionStates.values.filter(\.isActive).count }

    /// 等你 (`SessionStanding.waitsOnYou`).
    var sessionsWaitingOnYou: [GeminiSession] {
        availableSessions.filter { sessionStates[$0.id]?.standing.waitsOnYou == true }
    }

    /// As `ClaudeCodeManager.setPutAway`.
    func setPutAway(_ conversation: String, at: Date?) { turns.update(conversation) { $0.putAwayAt = at } }

    /// The working session with a plan, for the Current Tasks 카드; the latest one.
    var planSession: (name: String, steps: [ClaudeTodoItem])? {
        availableSessions
            .filter { sessionStates[$0.id]?.isActive == true && sessionStates[$0.id]?.steps.isEmpty == false }
            .max { $0.timestamp < $1.timestamp }
            .map { ($0.displayName, sessionStates[$0.id]?.steps ?? []) }
    }

    func setTrackingEnabled(_ enabled: Bool) {
        guard !DemoMode.isActive else { return }
        if enabled {
            if let file = GeminiHooks.configFile, let port = HookInstall.port {
                do { try GeminiHooks.install(in: file, port: port) } catch {
                    debugLog("[Gemini] Could not install hooks: \(error.localizedDescription)")
                }
            }
            scanForSessions()
            if scanTimer == nil {
                scanTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.scanForSessions() }
                }
            }
        } else {
            if HookInstall.allowed, let file = GeminiHooks.configFile {
                do { try GeminiHooks.remove(from: file) } catch {
                    debugLog("[Gemini] Could not remove hooks: \(error.localizedDescription)")
                }
            }
            scanTimer?.invalidate()
            scanTimer = nil
            pollTimer?.invalidate()
            pollTimer = nil
            turns = GeminiTurns()
            availableSessions = []
            transcriptDates = [:]
            processCheckedAt = [:]
        }
    }

    // MARK: - Hooks

    func receiveHook(_ json: [String: Any]) {
        guard AppSettings.shared.showSourceGemini,
              let id = json["conversationId"] as? String, UUID(uuidString: id) != nil else { return }
        let transcript = (json["transcriptPath"] as? String).map { URL(fileURLWithPath: $0) }
            ?? Self.transcript(id, in: .app)
        guard let host = GeminiHost.of(transcript: transcript) else { return }

        let now = Date()
        let finishes = turns.receive(json, at: now) { _ in GeminiTranscript.parent(transcript) }
        guard !turns.subagents.contains(id) else {
            finish(finishes)
            return
        }
        if let cwd = json["cwd"] as? String, !cwd.isEmpty { cwds[id] = cwd }
        // The process known is gone, and a hook comes from one that runs: another went on with the
        // conversation. Taken for the old one's, its turn read as over a second after it began.
        if let pid = pids[id], kill(pid, 0) != 0, errno == ESRCH {
            pids[id] = nil
            terminalLooked.remove(id)
        }
        ensureSession(id: id, host: host, transcript: transcript, at: now)
        if turns.states[id]?.isTurnInProgress == true {
            refreshTranscript(id, force: true)
        }
        finish(finishes)
        updatePolling()
    }

    /// Turns that closed with an answer, read from the transcript now: whether it asks something
    /// decides how the conversation stands. A Done for those heard from their start.
    private func finish(_ finishes: [GeminiTurns.Finish]) {
        guard !finishes.isEmpty else { return }
        for finish in finishes {
            refreshTranscript(finish.id, force: true)
            updateTasks(finish.id)
            guard finish.elapsed != nil else { continue }
            lastActivityTime = Date()
            scheduleGraceRedraw()
            let state = turns.states[finish.id]
            lastCompletedTurn = CompletedTurn(sessionId: finish.id, answer: state?.lastAnswer ?? "",
                                              elapsed: finish.elapsed, inChat: state?.isChat == true)
        }
        updatePolling()
    }

    // MARK: - Background tasks

    /// The conversation's background tasks that still run: started in its transcript, with no
    /// end there or in its `messages/` folder, and its process still there (agy and the app take
    /// their tasks with them).
    private func updateTasks(_ id: String) {
        guard let session = availableSessions.first(where: { $0.id == id }) else { return }
        let started = (transcripts[id]?.backgroundTasks ?? []).filter { $0.id.hasPrefix(id + "/") }
        let previous = turns.states[id]?.backgroundShells ?? []
        guard !started.isEmpty || !previous.isEmpty else { return }
        let messages = session.transcript.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("messages")
        let date = Self.modified(messages)
        if taskEnds[id] == nil || taskEnds[id]?.date != date {
            taskEnds[id] = (date, GeminiTranscript.taskEnds(inMessages: messages))
        }
        let ends = (transcripts[id]?.endedTasks ?? [:]).merging(taskEnds[id]?.ends ?? [:]) { first, _ in first }
        let running = GeminiTasks.running(previous: previous, started: started, ends: ends, processAlive: pids[id] != nil) {
            GeminiShell(id: $0.id, title: $0.title, command: $0.command, startTime: $0.startTime)
        }
        if running != previous { turns.update(id) { $0.backgroundShells = running } }
    }

    private static func modified(_ url: URL) -> Date? {
        // A fresh URL: one kept around caches its resource values.
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func transcript(_ id: String, in host: GeminiHost) -> URL {
        host.brain.appendingPathComponent(id).appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
    }

    // MARK: - Names and folders

    private func summary(of id: String, host: GeminiHost) -> GeminiSummaries.Row? {
        summaries[host]?.rows[id]
    }

    /// Read again only when the database changed.
    private func refreshSummaries() {
        for host in GeminiHost.allCases {
            let stamp = GeminiSummaries.stamp(of: host.summaries)
            guard summaries[host]?.stamp != stamp, let rows = GeminiSummaries.read(host.summaries) else { continue }
            summaries[host] = (stamp, rows)
        }
    }

    private func makeSession(id: String, host: GeminiHost, transcript: URL, at date: Date) -> GeminiSession {
        let row = summary(of: id, host: host)
        return GeminiSession(id: id, host: host, cwd: cwds[id] ?? row?.folder ?? "",
                             transcript: transcript, timestamp: date, title: row?.title)
    }

    private func ensureSession(id: String, host: GeminiHost, transcript: URL, at date: Date) {
        if !terminalLooked.contains(id) {
            terminalLooked.insert(id)
            Task { _ = await findTerminal(id, host: host) }
        }
        refreshSummaries()
        let isProgram = summary(of: id, host: host)?.isProgram == true
        turns.update(id) { $0.isProgram = isProgram }
        let session = makeSession(id: id, host: host, transcript: transcript, at: date)
        if let index = availableSessions.firstIndex(where: { $0.id == id }) {
            if availableSessions[index] != session { availableSessions[index] = session }
        } else {
            availableSessions.insert(session, at: 0)
        }
    }

    // MARK: - Terminal or app

    /// Where clicking the session goes: the app's conversations to the Antigravity app, the CLI's
    /// to their terminal.
    func destination(for sessionId: String) -> SessionAppDestination {
        host(of: sessionId) == .app ? .antigravity : .terminal
    }

    private func host(of id: String) -> GeminiHost {
        availableSessions.first { $0.id == id }?.host ?? .app
    }

    /// `onlyIfRunning`: with its `agy` gone, the terminal known from then may be closed.
    private func findTerminal(_ id: String, host: GeminiHost, onlyIfRunning: Bool = false) async -> SessionPlace {
        let (pid, terminal) = await Task.detached(priority: .userInitiated) { () -> (pid_t?, TerminalLocation?) in
            let pid = SessionAppResolver.geminiProcess(conversationId: id, host: host)
            // `.antigravity` lists the IDE too, which isn't it.
            guard host == .cli else { return (pid, TerminalLocation(bundleIdentifier: GeminiHost.appBundleIdentifier)) }
            return (pid, pid.flatMap(SessionAppResolver.terminal(pid:)))
        }.value
        if let pid { pids[id] = pid }
        if let terminal { terminals[id] = terminal }
        let known = pid == nil && onlyIfRunning ? nil : terminals[id]
        return SessionPlace(destination: host == .app ? .antigravity : .terminal, terminal: terminal ?? known)
    }

    /// The terminal the conversation's `agy` runs in, or the Antigravity app; as
    /// `ClaudeCodeManager.focusIDE`.
    @discardableResult
    func focusApp(for sessionId: String, onlyIfFound: Bool = false) async -> Bool {
        let place = await findTerminal(sessionId, host: host(of: sessionId), onlyIfRunning: onlyIfFound)
        guard !onlyIfFound || SessionAppLauncher.finds(place) else { return false }
        return SessionAppLauncher.open(place.destination, in: place.terminal)
    }

    // MARK: - While a turn runs

    private func updatePolling() {
        let working = turns.states.values.contains { $0.isTurnInProgress || !$0.backgroundShells.isEmpty }
        if working, pollTimer == nil {
            cancelWatch.begin(logs: GeminiHost.allCases.map(\.logs))
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        } else if !working {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    /// Each second whether the turn's process is still there and the transcript when it changed;
    /// every third, what was added to the logs (`GeminiCancelWatch`), for an Esc, a Ctrl+C that
    /// only cancels, or a turn given up on an error; with no process known, after a quiet
    /// minute, once a minute, the presence lock.
    private func poll() {
        pollTick &+= 1
        let now = Date()
        var cancelled: Set<String> = []
        if pollTick % 3 == 0 {
            var running: [URL: Set<String>] = [:]
            for (id, state) in turns.states where state.isTurnInProgress {
                running[host(of: id).logs, default: []].insert(id)
            }
            cancelled = cancelWatch.newEnds(logs: GeminiHost.allCases.map(\.logs), running: running)
        }
        for (id, state) in turns.states where state.isTurnInProgress || !state.backgroundShells.isEmpty {
            // ESRCH: gone.
            if let pid = pids[id], kill(pid, 0) != 0, errno == ESRCH {
                pids[id] = nil
                turns.endTurn(id, at: now)
                updateTasks(id)
                continue
            }
            refreshTranscript(id)
            updateTasks(id)
            guard state.isTurnInProgress else { continue }
            if cancelled.contains(id) {
                turns.endTurn(id, at: now)
                continue
            }
            guard pids[id] == nil else { continue }
            let quiet = now.timeIntervalSince(turns.states[id]?.lastUpdateTime ?? now)
            if quiet > quietBeforeProcessCheck, now.timeIntervalSince(processCheckedAt[id] ?? .distantPast) > quietBeforeProcessCheck {
                processCheckedAt[id] = now
                let lockHost = host(of: id)
                Task {
                    let pid = await Task.detached(priority: .utility) {
                        SessionAppResolver.geminiProcess(conversationId: id, host: lockHost)
                    }.value
                    if let pid { pids[id] = pid } else { turns.endTurn(id, at: now); updatePolling() }
                }
            }
        }
        updatePolling()
    }

    private func refreshTranscript(_ id: String, force: Bool = false) {
        guard let session = availableSessions.first(where: { $0.id == id }),
              let modified = Self.modified(session.transcript) else { return }
        let changed = modified != transcriptDates[id]
        guard changed || force else { return }
        if changed || transcripts[id] == nil, let read = GeminiTranscript.read(session.transcript) {
            transcripts[id] = read
            transcriptDates[id] = modified
        }
        let summary = transcripts[id]
        turns.update(id) { state in
            Self.apply(summary, to: &state, refreshTool: state.isTurnInProgress)
            if changed { state.lastUpdateTime = max(state.lastUpdateTime ?? modified, modified) }
        }
    }

    private static func apply(_ summary: GeminiTranscript.Summary?, to state: inout GeminiState, refreshTool: Bool) {
        guard let summary else { return }
        if let model = summary.model { state.model = model }
        state.inputTokens = summary.inputTokens ?? state.inputTokens
        state.outputTokens = summary.outputTokens ?? state.outputTokens
        state.cacheReadTokens = summary.cacheReadTokens ?? state.cacheReadTokens
        if let prompt = summary.lastUserPrompt, !prompt.isEmpty { state.lastUserPrompt = prompt }
        state.isChat = summary.isChat
        state.lastAnswer = summary.lastAnswer
        if refreshTool { state.activeTool = summary.runningTool }
        if state.recentTools.isEmpty { state.recentTools = summary.finishedTools }
        if let steps = summary.steps { setSteps(steps, in: &state) }
    }

    /// The plan as Current Tasks lines; replaced only when a line changed, so its ids stay.
    private static func setSteps(_ steps: [GeminiTranscript.Step], in state: inout GeminiState) {
        let items = steps.map { step in
            let status: ClaudeTodoItem.TodoStatus = switch step.status {
            case "in_progress": .inProgress
            case "done", "completed": .completed
            default: .pending
            }
            return ClaudeTodoItem(content: step.title, status: status)
        }
        let same = items.count == state.steps.count
            && zip(items, state.steps).allSatisfy { $0.content == $1.content && $0.status == $1.status }
        if !same { state.steps = items }
    }

    /// The redraw that ends the grace after a turn ends.
    private func scheduleGraceRedraw() {
        graceRedraw?.cancel()
        graceRedraw = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
    }

    // MARK: - Scan

    private struct Candidate {
        let id: String
        let host: GeminiHost
        let transcript: URL
        let modified: Date
    }

    /// The listed conversations: those written within the keep time and since the Mac last
    /// started after a shutdown (`SessionRetention`), pinned and unseen ones and any with a turn running,
    /// after a relaunch too (2026-12-14). Only those a process still held used to
    /// come back, so a relaunch dropped the ones that had ended. Subagents are left out.
    func scanForSessions() {
        guard AppSettings.shared.showSourceGemini, !DemoMode.isActive, !scanning else { return }
        refreshSummaries()
        let listedAfter = SessionRetention.listedAfter()
        let automatedAfter = SessionRetention.listedAfter(automated: true)
        let kept = SessionRetention.kept()
        let closed = SessionRetention.closed
        let seen = Set(availableSessions.map(\.id))
        var candidates: [Candidate] = []
        for host in GeminiHost.allCases {
            guard let ids = try? FileManager.default.contentsOfDirectory(atPath: host.brain.path) else { continue }
            for id in ids where !turns.subagents.contains(id) {
                let transcript = Self.transcript(id, in: host)
                guard let modified = Self.modified(transcript) else { continue }
                let working = turns.states[id]?.isTurnInProgress == true
                guard working || kept.contains(id) || modified > listedAfter else { continue }
                // Closed by hand: off the list until it is written to again. So is one archived in the
                // app while it asks something: there is nothing left to open.
                if !working, let shut = closed[id], modified <= shut { continue }
                if turns.states[id]?.standing == .asked, GeminiAnnotation.read(id)?.archived == true {
                    SessionRetention.close([id])
                    continue
                }
                // One a program started (`agy -p`) goes half an hour after it finished, as Claude's and
                // Codex's do (28 in four days, 16 listed at once).
                if !working, !kept.contains(id), modified <= automatedAfter,
                   summary(of: id, host: host)?.isProgram == true { continue }
                candidates.append(Candidate(id: id, host: host, transcript: transcript, modified: modified))
            }
        }
        // One not listed yet is looked for among the running processes first: tasks left running
        // from before a relaunch go on under theirs (`updateTasks`). So is one whose `agy` may
        // have been killed (`settleEnds`).
        func known(_ candidate: Candidate) -> Bool {
            let id = candidate.id, state = turns.states[id]
            if candidate.host == .cli, pids[id] == nil, state?.unsettled != nil,
               summary(of: id, host: .cli)?.run == .going { return false }
            return seen.contains(id) || state?.isTurnInProgress == true
        }
        let hosts = Set(candidates.filter { !known($0) }.map(\.host))
        guard !hosts.isEmpty else {
            list(candidates)
            return
        }
        scanning = true
        Task {
            let live = await Task.detached(priority: .utility) {
                hosts.reduce(into: [String: pid_t]()) { live, host in
                    live.merge(SessionAppResolver.geminiLiveConversations(host: host)) { first, _ in first }
                }
            }.value
            scanning = false
            guard AppSettings.shared.showSourceGemini else { return }
            for (id, pid) in live { pids[id] = pid }
            list(candidates)
        }
    }

    private func list(_ candidates: [Candidate]) {
        var sessions: [GeminiSession] = []
        var added: [String] = []
        for candidate in candidates where !turns.subagents.contains(candidate.id) {
            let id = candidate.id
            if turns.states[id] == nil {
                if summary(of: id, host: candidate.host)?.parent != nil || GeminiTranscript.isSubagent(candidate.transcript) {
                    turns.markSubagent(id)
                    continue
                }
                var state = GeminiState()
                let summary = GeminiTranscript.read(candidate.transcript)
                if let summary { transcripts[id] = summary }
                Self.apply(summary, to: &state, refreshTool: false)
                state.ended = summary?.endedAt.map { TurnEnd(at: $0) }
                if state.ended == nil { state.unsettled = summary?.lastStepAt.map { .brokenOff(at: $0) } }
                state.isProgram = self.summary(of: id, host: candidate.host)?.isProgram == true
                state.lastUpdateTime = candidate.modified
                state.putAwayAt = BillWithdrawals.shared.putAwayAt("gemini:\(id)")
                turns.add(id, state)
                added.append(id)
            }
            sessions.append(makeSession(id: id, host: candidate.host, transcript: candidate.transcript, at: candidate.modified))
        }
        // A session heard from a hook but not found here keeps its row while it works.
        let found = Set(sessions.map(\.id))
        sessions += availableSessions.filter { !found.contains($0.id) && turns.states[$0.id]?.isActive == true }
        sessions.sort { $0.timestamp > $1.timestamp }
        if sessions != availableSessions { availableSessions = sessions }
        let ids = Set(sessions.map(\.id))
        turns.keep(ids)
        transcripts = transcripts.filter { ids.contains($0.key) }
        taskEnds = taskEnds.filter { ids.contains($0.key) }
        transcriptDates = transcriptDates.filter { ids.contains($0.key) }
        // Tasks left running from before a relaunch, under a process still there.
        for id in added { updateTasks(id) }
        if !added.isEmpty { updatePolling() }
        settleEnds()
    }

    /// How a turn ended that no answer ended, once Antigravity's own record of the run tells: given
    /// up on an error, or broken off and not taken up again. One stopped by the user stays unsaid.
    private func settleEnds() {
        let now = Date()
        for session in availableSessions {
            guard let end = turns.states[session.id]?.unsettled,
                  let run = summary(of: session.id, host: session.host)?.run else { continue }
            if run == .cut || run == .going {
                guard now.timeIntervalSince(max(end.knownFrom, launchedAt)) > TurnEnd.takenUpWithin,
                      run == .cut || !isHeld(session, since: end.at) else { continue }
            }
            refreshTranscript(session.id, force: true)
            let steps = transcripts[session.id]
            let last = steps?.lastStepAt ?? end.at
            let settled: TurnEnd? = switch run {
            // Its `Stop` was missed when there is an answer.
            case .over: steps?.endedAt.map { TurnEnd(at: $0) }
            // The steps say when each began: tried again for minutes, it was at work until then.
            case .failed: TurnEnd(at: max(last, end.knownFrom), failed: true)
            case .cut, .going: .brokenOff(at: last, by: max(end.knownFrom, SessionAppResolver.macStarted ?? .distantPast))
            }
            turns.update(session.id) {
                $0.unsettled = nil
                $0.ended = settled
            }
        }
    }

    /// Whether what ran the conversation at `date` is still there: its `agy`, or the app, whose lock
    /// is only on the conversation open in it.
    private func isHeld(_ session: GeminiSession, since date: Date) -> Bool {
        switch session.host {
        case .cli: pids[session.id].map { kill($0, 0) == 0 || errno != ESRCH } == true
        case .app: NSRunningApplication.runningApplications(withBundleIdentifier: GeminiHost.appBundleIdentifier)
            .contains { $0.launchDate.map { $0 < date } != false }
        }
    }

    // MARK: - Demo

    /// `--demo`: every session comes from `DemoDriver` instead of hooks and transcripts.
    func demoApply(sessions: [GeminiSession], states: [String: GeminiState]) {
        if availableSessions != sessions { availableSessions = sessions }
        if sessionStates != states { sessionStates = states }
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastActivityTime = Date()
        scheduleGraceRedraw()
        lastCompletedTurn = turn
    }
}
