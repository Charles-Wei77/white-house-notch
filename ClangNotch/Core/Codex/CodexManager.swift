//
//  CodexManager.swift
//  ClangNotch
//
//  Created for OpenAI Codex CLI JSONL session integration
//

import Foundation
import Combine
import AppKit
import SQLite3

// MARK: - Debug Logging (uses shared debugLog from ClaudeCodeManager)
// Note: debugLog is defined in ClaudeCodeManager.swift and available app-wide

@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()

    // MARK: - Published Properties

    @Published private(set) var availableSessions: [CodexSession] = []
    @Published var selectedSession: CodexSession?
    @Published private(set) var state: CodexState = CodexState()
    @Published private(set) var rateLimits = CodexRateLimits() {
        didSet {
            // Show the real next poll instead of a 5-minute countdown that will be skipped.
            if let resetsAt = weeklyLimitResetsAt { nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60) }
        }
    }
    /// Set while the weekly window is spent: it cannot move before this instant.
    private var weeklyLimitResetsAt: Date? {
        guard let week = rateLimits.secondary, week.usedPercent >= 100,
              let resetsAt = week.resetsAt, resetsAt > Date() else { return nil }
        return resetsAt
    }
    @Published private(set) var isRefreshingRateLimits = false
    @Published private(set) var nextRateLimitRefreshAt: Date?
    private var primaryRateLimitUpdatedAt = Date.distantPast
    private var secondaryRateLimitUpdatedAt = Date.distantPast

    /// Per-session state tracking
    @Published private(set) var sessionStates: [String: CodexState] = [:] {
        didSet {
            // A question that just came in: see whether its answer has a way in before offering one.
            let asking = Set(sessionStates.values.compactMap { $0.pendingInputRequest?.id })
            guard asking != askingRequestIDs else { return }
            let isNew = !asking.subtracting(askingRequestIDs).isEmpty
            askingRequestIDs = asking
            if isNew { refreshAnswerRoutes() }
        }
    }

    /// The last turn any session finished normally (task_complete); drives the closed-notch Done and the 완료 드롭다운.
    @Published private(set) var lastCompletedTurn: CompletedTurn?

    var pendingInputRequests: [CodexInputRequest] {
        // In the sessions' order, the newest first: the notch shows the first one, and a
        // dictionary's own order changes from one launch to the next.
        let rank = Dictionary(availableSessions.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return sessionStates.filter { $0.value.pendingInputRequest != nil }
            .sorted { (rank[$0.key] ?? .max, $0.key) < (rank[$1.key] ?? .max, $1.key) }
            .compactMap(\.value.pendingInputRequest)
    }

    /// Requests `dismissInputRequest` dropped, so a history reload can't bring them back.
    private var dismissedInputRequestIDs: Set<String> = []

    /// As `ClaudeCodeManager.withdrawInputRequest`.
    func withdrawInputRequest(id: String) {
        guard let session = availableSessions.first(where: { sessionStates[$0.id]?.inputRequest?.id == id }) else {
            dismissInputRequest(id: id)
            return
        }
        BillWithdrawals.shared.withdraw(requestId: id, billId: "codex:\(session.id)",
                                        title: threadNames[session.id] ?? session.displayName, undoable: false)
    }

    /// `BillWithdrawals` marks a request withdrawn, or brings it back.
    func setInputRequest(id: String, withdrawn: Bool) {
        for (sessionId, var sessionState) in sessionStates
        where sessionState.inputRequest?.id == id && sessionState.inputRequest?.withdrawn != withdrawn {
            sessionState.inputRequest?.withdrawn = withdrawn
            sessionStates[sessionId] = sessionState
        }
    }

    /// As `ClaudeCodeManager.setPutAway`.
    func setPutAway(_ thread: String, at: Date?) { sessionStates[thread]?.putAwayAt = at }

    /// Drops a question that has been answered or only acknowledged (nothing is saved).
    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates where sessionState.inputRequest?.id == id {
            sessionState.inputRequest = nil
            sessionStates[sessionId] = sessionState
        }
    }

    /// Questions whose answer is on its way to the Codex app, so a second tap can't send a second message.
    @Published private(set) var answeringInputRequestIDs: Set<String> = []

    /// Whether the 질문 드롭다운 can answer this question itself: every question has options
    /// to pick from, and it is one of the two kinds with a way in. A Codex app question that
    /// outlives its turn (`request_user_input_async`) goes through the app; a terminal
    /// session's `request_user_input` (Plan mode) goes through the shared daemon. The app's own
    /// Plan mode questions have neither.
    func canAnswerFromNotch(_ request: CodexInputRequest, sessionId: String) -> Bool {
        CodexAnswerRoute.canAnswer(
            hasOptions: request.questions.allSatisfy { !$0.options.isEmpty },
            // A session on an SSH host: Codex's sockets there are out of reach.
            isRemote: isRemote(sessionId),
            isAsync: request.isAsync,
            // The TUI leaves this file for each of its threads; app and phone threads have none.
            hasTerminalThread: FileManager.default.fileExists(
                atPath: NSHomeDirectory() + "/.codex/tui-thread-reference-capabilities/" + sessionId),
            // The demo's questions have no Codex behind them; its script takes the pick.
            appListening: answerRoutes.app || DemoMode.isActive,
            daemonListening: answerRoutes.daemon || DemoMode.isActive)
    }

    /// Which of Codex's two sockets has someone behind it, as of the last look.
    struct AnswerRoutes: Equatable {
        var app = false
        var daemon = false
    }
    @Published private(set) var answerRoutes = AnswerRoutes()
    private var answerRoutesLogged = false
    private var askingRequestIDs: Set<String> = []

    /// Looks again at both sockets, off the main thread. Run when a question comes in and on
    /// the scan timer while one waits; with nothing asked there is nothing to offer.
    func refreshAnswerRoutes() {
        guard !DemoMode.isActive, AppSettings.shared.experimentalCodexAppAnswers else { return }
        Task.detached(priority: .utility) {
            let routes = AnswerRoutes(app: CodexAnswerRoute.isListening(CodexAnswerRoute.appSocket),
                                      daemon: CodexAnswerRoute.isListening(CodexAnswerRoute.daemonSocket))
            await MainActor.run {
                let manager = CodexManager.shared
                guard manager.answerRoutes != routes || !manager.answerRoutesLogged else { return }
                manager.answerRoutesLogged = true
                manager.answerRoutes = routes
                AttentionLog.write("codex answers: app socket \(routes.app ? "served" : "not served"), daemon socket \(routes.daemon ? "served" : "not served")")
            }
        }
    }

    /// What Codex's desktop app is called on this Mac ("ChatGPT" since it moved in there).
    static var appName: String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else { return "Codex" }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    /// The answer didn't go in: say so where the user is looking, leave it on the clipboard and
    /// bring the session forward, so it is one paste away instead of silently lost.
    private func answerNotDelivered(_ labels: [String], to request: String, sessionId: String, refused: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(labels.joined(separator: "；"), forType: .string)
        let app = availableSessions.first(where: { $0.id == sessionId }).flatMap { sessionAppDestinations[$0.id] } == .terminal
            ? "Codex" : Self.appName
        PermissionRequestCenter.shared.note(refused
            ? "没送到：\(app) 没接收刘海发的回答。回答已复制，到那场对话里按 ⌘V 发送"
            : "可能没送到：\(app) 没有回音。回答已复制，到那场对话里看一眼",
            while: { CodexManager.shared.sessionStates[sessionId]?.pendingInputRequest?.id == request })
        Task { await SessionWhereabouts.open(.codex, sessionId) }
    }

    /// The 질문 드롭다운's answer to a Codex question. `answers` maps each question's text to
    /// the picked label. If Codex can't take it, go to the session instead.
    @discardableResult
    func answerInputRequest(_ request: CodexInputRequest, sessionId: String, answers: [String: Any]) -> Bool {
        // `--demo`: the script takes the pick and drops its question, like a Claude one.
        if DemoMode.isActive {
            DemoDriver.shared.answer(sessionId: sessionId)
            return true
        }
        // Brief cards can lag the session. Never submit a stale or withdrawn question.
        guard sessionStates[sessionId]?.pendingInputRequest == request else { return false }
        let picked = request.questions.enumerated().compactMap { index, question in
            (answers[question.question] as? String).map { (index: index, question: question.question, answer: $0) }
        }
        guard picked.count == request.questions.count, !answeringInputRequestIDs.contains(request.id) else { return false }
        // The app takes the answer as the user's next message; the daemon as the tool's result.
        let send: @Sendable () -> CodexAppIPC.Outcome
        if request.isAsync {
            guard let text = CodexAppIPC.questionReply(callId: request.id, answers: picked) else { return false }
            send = { CodexAppIPC.sendMessage(threadId: sessionId, text: text) }
        } else {
            let labels = picked.map(\.answer)
            send = { CodexDaemonIPC.answerQuestion(threadId: sessionId, callId: request.id, labels: labels) }
        }
        answeringInputRequestIDs.insert(request.id)
        let labels = picked.map(\.answer)
        Task.detached(priority: .userInitiated) {
            let outcome = send()
            debugLog("[Codex] Question \(request.id.prefix(13)) answered from the notch: \(outcome)")
            await MainActor.run {
                let manager = CodexManager.shared
                switch outcome {
                case .accepted:
                    break
                case .refused:
                    // Nothing was started: the question can be picked again once there is a way in.
                    manager.answeringInputRequestIDs.remove(request.id)
                    manager.refreshAnswerRoutes()
                    manager.answerNotDelivered(labels, to: request.id, sessionId: sessionId, refused: true)
                case .unknown:
                    // It may have started a turn; a second send could answer twice.
                    manager.answerNotDelivered(labels, to: request.id, sessionId: sessionId, refused: false)
                }
            }
        }
        return true
    }

    /// Track when we last had activity (for grace period)
    private var lastActivityTime: Date = Date.distantPast
    private let activityGracePeriod: TimeInterval = 1.0

    /// 等你 (`SessionStanding.waitsOnYou`).
    var sessionsWaitingOnYou: [CodexSession] {
        availableSessions.filter { sessionStates[$0.id]?.standing.waitsOnYou == true }
    }

    var sessionsNeedingPermission: [CodexSession] {
        availableSessions.filter { sessionStates[$0.id]?.needsPermission == true }
    }

    /// `held`: the sessions whose permission the notch has a card for (`PermissionRequestCenter`).
    func followPermissions(_ held: Set<String>) {
        for (id, session) in sessionStates where session.needsPermission != held.contains(id) {
            sessionStates[id]?.needsPermission.toggle()
        }
    }

    /// 在办: how many are at work, those stopped for the user left out.
    var workingCount: Int {
        availableSessions.filter { sessionStates[$0.id]?.standing == .working }.count
    }

    /// True if any session has activity
    var hasAnySessionActivity: Bool {
        for sessionState in sessionStates.values {
            if sessionState.isActive {
                lastActivityTime = Date()
                return true
            }
        }
        if state.isActive {
            lastActivityTime = Date()
            return true
        }

        let timeSinceLastActivity = Date().timeIntervalSince(lastActivityTime)
        if timeSinceLastActivity < activityGracePeriod {
            return true
        }

        return false
    }

    // MARK: - Private Properties

    private let codexDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".codex")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }()

    private var sessionsDir: URL { codexDir.appendingPathComponent("sessions") }
    /// Session files mirrored from SSH hosts (`RemoteCodexManager`), scanned like `sessionsDir`.
    private var remoteSessionsDir: URL { CodexSession.remoteMirrorRoot }

    /// Thread names by session id, as the Codex app shows them (`loadThreadNames`).
    @Published private(set) var threadNames: [String: String] = [:]
    /// The Claude session that started a `codex exec` or a goal run, by thread id (`StartingSession`).
    @Published private(set) var startedBy: [String: String] = [:]
    private var starterLookups: Set<String> = []
    private var threadNamesReadAt: Date?
    private var indexThreadNames: [String: String] = [:]
    private var stateThreadNamesKey: String?
    private var stateThreadNames: [String: String] = [:]
    private var stateThreadTitles: [String: String] = [:]
    /// Threads a Codex automation ran (their title opens "Automation:"): finished, they leave
    /// after half an hour, as a schedule's Claude sessions do.
    private var automationThreads: Set<String> = []
    /// Those, and threads a program ran, that left so, with their last work then: their state
    /// goes with them, and the next scan would list them again (`ClaudeCodeManager.automatedGone`).
    private var automatedGone: [String: Date] = [:]

    /// What the last look at the folders found: what `scanForSessions` goes by.
    private var rollouts: [CodexRollout] = []
    private var isLooking = false
    private var looksAgain = false
    private var sessionScanTimer: Timer?
    private var sessionEvents: FolderEvents?
    private var ticksSinceScan = 0
    private var lastEventScan = Date.distantPast
    private var eventScanPending = false
    private static let eventScanGap: TimeInterval = 5
    private var rateLimitRefreshTimer: Timer?
    private var rateLimitProcess: Process?
    private var rateLimitOutputBuffer = Data()
    private var sessionWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var sessionFileHandles: [String: FileHandle] = [:]
    private var sessionReadPositions: [String: UInt64] = [:]
    private var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    private var isLoadingHistoryBySession: [String: Bool] = [:]
    private var externalImportSessions: Set<String> = []
    private var sessionActivityCache: [URL: (modifiedAt: Date, fileSize: UInt64, activity: Date?)] = [:]

    /// When each quiet working session was last checked for a live writer (`clearEndedSessions`).
    private var endedCheckTimes: [String: Date] = [:]
    private let launchedAt = Date()
    /// When ChatGPT was last seen to quit, and what sees it.
    private var chatGPTQuitAt: Date?
    private var quitObserver: NSObjectProtocol?

    /// Timer to detect idle state
    private var idleCheckTimer: Timer?
    private let idleCheckDelay: TimeInterval = 3.0
    private let staleLineAfter: TimeInterval = 120

    // MARK: - Initialization

    private init() {
        debugLog("[Codex] ========================================")
        debugLog("[Codex] CodexManager initializing...")
        debugLog("[Codex] Codex dir: \(codexDir.path)")
        debugLog("[Codex] Sessions dir: \(sessionsDir.path)")
        debugLog("[Codex] ========================================")
        if AppSettings.shared.showSourceCodex {
            startSessionScanning()
            startRateLimitRefreshing()
        }
    }

    /// The names Codex gives its threads, best first: the name the app shows (`threads.name`
    /// in `state_5.sqlite`, set when a thread is named or renamed), the name `session_index.jsonl`
    /// keeps (renaming appends a line there), then one made from the thread's `title`. The
    /// folder is the caller's last resort.
    private func loadThreadNames(for sessionIDs: [String]) {
        let file = codexDir.appendingPathComponent("session_index.jsonl")
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           modified != threadNamesReadAt,
           let text = try? String(contentsOf: file, encoding: .utf8) {
            threadNamesReadAt = modified
            var names: [String: String] = [:]
            for line in text.split(separator: "\n") {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = json["id"] as? String,
                      let name = json["thread_name"] as? String else { continue }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { names[id] = trimmed }
            }
            indexThreadNames = names
        }
        loadStateThreadNames(for: sessionIDs)
        let names = stateThreadTitles
            .merging(indexThreadNames) { _, index in index }
            .merging(stateThreadNames) { _, state in state }
        if names != threadNames { threadNames = names }
    }

    /// A thread's name made from its `title`: an automation run's title is its prompt, opening
    /// "Automation: <name>"; an untitled thread's is its whole first message, so its first line.
    nonisolated static func threadName(fromTitle title: String) -> String? {
        var line = title.split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if line.hasPrefix("Automation:") {
            line = line.dropFirst("Automation:".count).trimmingCharacters(in: .whitespaces)
        }
        guard !line.isEmpty else { return nil }
        let limit = 60
        return line.count > limit ? String(line.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    /// The Codex app keeps most thread names only in its database, not in `session_index.jsonl`.
    /// Re-read only when the database or the sessions on screen change; a read that failed (the
    /// app holding a lock) is tried again on the next scan instead of waiting for a new write.
    private func loadStateThreadNames(for sessionIDs: [String]) {
        let db = codexDir.appendingPathComponent("state_5.sqlite")
        let modified = [db, codexDir.appendingPathComponent("state_5.sqlite-wal")].map {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
                .timeIntervalSince1970 ?? 0
        }
        let ids = sessionIDs.sorted()
        let key = "\(modified)|\(ids)"
        guard key != stateThreadNamesKey else { return }
        guard !ids.isEmpty else {
            stateThreadNamesKey = key
            stateThreadNames = [:]
            stateThreadTitles = [:]
            return
        }

        guard let handle = ReadOnlyDatabase.open(db) else { return }
        defer { sqlite3_close(handle) }
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = "SELECT id, name, title FROM threads WHERE id IN (\(placeholders))"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in ids.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), id, -1, transient)
        }
        var names: [String: String] = [:]
        var titles: [String: String] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let idText = sqlite3_column_text(statement, 0) {
                let id = String(cString: idText)
                if let nameText = sqlite3_column_text(statement, 1) {
                    let name = String(cString: nameText).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty { names[id] = name }
                }
                if let titleText = sqlite3_column_text(statement, 2) {
                    let raw = String(cString: titleText)
                    if raw.hasPrefix("Automation:") { automationThreads.insert(id) }
                    if let title = Self.threadName(fromTitle: raw) { titles[id] = title }
                }
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { return }
        stateThreadNamesKey = key
        stateThreadNames = names
        stateThreadTitles = titles
    }

    // MARK: - Public Methods

    /// Lists the threads' files again, then decides which to show. Off the main thread: going
    /// through a thousand of them took it 5 ms, every minute and every five seconds while a
    /// subagent wrote (2026-12-25).
    func look() {
        guard !isLooking else {
            looksAgain = true
            return
        }
        isLooking = true
        let own = sessionsDir, mirrored = remoteSessionsDir
        Task {
            let found = await Task.detached(priority: .userInitiated) {
                // This Mac's own sessions, then the ones mirrored from SSH hosts.
                CodexRollout.all(in: own, isRemote: false) + CodexRollout.all(in: mirrored, isRemote: true)
            }.value
            isLooking = false
            // Codex was turned off meanwhile.
            guard sessionScanTimer != nil else { return }
            rollouts = found
            scanForSessions()
            if looksAgain {
                looksAgain = false
                look()
            }
        }
    }

    /// Which threads to show, by the last look at the folders and the state they are in now:
    /// pinning, closing or bringing back a row shows at once.
    func scanForSessions() {
        let fm = FileManager.default
        var sessions: [CodexSession] = []
        // Only read while no limits are known, and no window is longer than a week.
        let needsRateLimits = AppSettings.shared.showCodexUsage && !rateLimits.hasData
        let rateLimitThreshold = Date().addingTimeInterval(-7 * 86_400)
        var rateLimitFiles: [URL] = []

        debugLog("[Codex] Scanning for sessions...")

        guard fm.fileExists(atPath: sessionsDir.path) else {
            debugLog("[Codex] Sessions directory does not exist")
            availableSessions = []
            return
        }

        clearEndedSessions()
        settleEnds()

        // The recent ones (the keep time, 12 hours unless set), pinned ones and those 搜索会话
        // brought back (`SessionRetention`).
        let now = Date()
        let listedAfter = SessionRetention.listedAfter(now: now)
        let automatedAfter = SessionRetention.listedAfter(automated: true, now: now)
        let closed = SessionRetention.closed
        let broughtBack = SessionRetention.broughtBack
        // One that finished and wasn't looked at stays as a pinned one does.
        let kept = SessionRetention.kept(now: now)
        var listedRollouts: [String: (modDate: Date, isRemote: Bool)] = [:]
        let retainedFiles = Set(availableSessions.compactMap { session -> URL? in
            guard sessionStates[session.id]?.standing.isUnderway == true else { return nil }
            return session.jsonlFile
        })

        for rollout in rollouts {
            let fileURL = rollout.file, modDate = rollout.modified, isRemote = rollout.isRemote
            // A host's sessions may run under another account: its limits aren't this Mac's.
            if needsRateLimits, !isRemote, modDate > rateLimitThreshold { rateLimitFiles.append(fileURL) }

            // A quiet working session or unanswered question must not expire, nor a pinned
            // one: a rollout's name ends with its thread id, the page of a long thread's next
            // file left off, which finds it after a relaunch too. (Codex later packs old
            // rollouts as .jsonl.zst, which are not read, so a pin holds only until then.)
            let name = CodexSession.rolloutStem(fileURL.lastPathComponent)
            // Closed by hand: off the list until Codex works in it again.
            func isClosed() -> Bool {
                guard let shut = closed.first(where: { name.hasSuffix($0.key) })?.value else { return false }
                return modDate <= shut || (latestCodexActivityDate(in: fileURL, modifiedAt: modDate) ?? .distantPast) <= shut
            }
            // Its last work, or when 搜索会话 brought it back.
            let back = broughtBack.first(where: { name.hasSuffix($0.key) })?.value
            func lastWork() -> Date {
                max(latestCodexActivityDate(in: fileURL, modifiedAt: modDate) ?? .distantPast, back ?? .distantPast)
            }
            let working = retainedFiles.contains(fileURL)
            let isKept = kept.contains(where: { name.hasSuffix($0) })
            guard working
                // Brought back says enough: its last work may be 64 MB further up.
                || ((isKept || (back ?? .distantPast) > listedAfter || (modDate > listedAfter && lastWork() > listedAfter)) && !isClosed())
            else { continue }
            // Its first line, which is all that is read, never changes.
            guard let session = availableSessions.first(where: { $0.jsonlFile == fileURL }) ?? parseSessionFromFile(fileURL) else { continue }
            // One thread in two files: the same thread here and on a host (a synced home
            // folder), where this Mac's wins, or a long thread Codex carried on in a new
            // file, where the one written last is the thread now (seen 2026-12-14).
            if let earlier = listedRollouts[session.id] {
                guard !(isRemote && !earlier.isRemote), modDate > earlier.modDate else { continue }
                sessions.removeAll { $0.id == session.id }
            }
            // Finished, a thread a program or an automation started goes after half an hour.
            // One not read yet stays until it is: it may still wait on the user.
            if !working, !isKept {
                if let gone = automatedGone[session.id], lastWork() <= gone { continue }
                // So does an automation's that stopped short of an end, or may have: nothing else
                // would tell of it.
                let state = sessionStates[session.id]
                if session.isProgram || automationThreads.contains(session.id) && state?.unsettled == nil
                    && state?.leftOpenAt == nil && state?.ended?.stoppedShort != true,
                   state?.standing == .done, lastWork() <= automatedAfter {
                    automatedGone[session.id] = lastWork()
                    continue
                }
            }
            debugLog("[Codex] Found session: \(session.displayName) (id: \(session.id.prefix(8))...)")
            sessions.append(session)
            listedRollouts[session.id] = (modDate, isRemote)
        }
        // A listed rollout keeps its entry however old: one 搜索会话 brought back would otherwise
        // be read back to its start (up to `scanBudget`) on every scan.
        let listedFiles = Set(sessions.map(\.jsonlFile))
        sessionActivityCache = sessionActivityCache.filter { $0.value.modifiedAt > listedAfter || listedFiles.contains($0.key) }
        automatedGone = automatedGone.filter { $0.value > listedAfter }

        // File modification order is not a reliable account-usage order when
        // several Codex tasks are open. Each loader compares the JSONL event
        // timestamp, so every recent rollout can safely contribute its newest
        // matching window without stale sessions winning.
        for file in rateLimitFiles {
            loadLatestRateLimits(from: file)
        }

        loadThreadNames(for: sessions.map(\.id))
        findStarters(for: sessions.filter(\.isProgram))

        // Sort by timestamp (most recent first)
        sessions.sort { $0.timestamp > $1.timestamp }

        debugLog("[Codex] Total sessions found: \(sessions.count)")
        // A listed thread Codex carried on in a new file is followed there from now on.
        let moved = sessions.filter { session in
            availableSessions.contains { $0.id == session.id && $0.jsonlFile != session.jsonlFile }
        }
        for session in moved { stopWatchingSession(id: session.id) }
        // A rescan that found the same sessions must not publish and rebuild the notch.
        if availableSessions != sessions { availableSessions = sessions }

        // Auto-select first session if none selected
        if selectedSession == nil && sessions.count == 1 {
            selectSession(sessions[0])
        }

        // Clear selected session if no longer available
        if let selected = selectedSession,
           !sessions.contains(where: { $0.id == selected.id }) {
            selectedSession = nil
            state = CodexState()
        }

        // Watch all sessions
        let currentSessionIds = Set(sessions.map { $0.id })

        for session in sessions {
            if sessionWatchers[session.id] == nil {
                startWatchingSession(session)
            }
        }
        if let selected = selectedSession, let now = moved.first(where: { $0.id == selected.id }) {
            selectSession(now)
        }

        // Stop watching sessions that are no longer active
        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }
    }

    /// A thread a Codex automation ran.
    func isAutomation(_ id: String) -> Bool { automationThreads.contains(id) }

    /// 搜索会话 brought a thread back: listed again, closed by hand or not, for the keep time from now.
    func relist(thread: String) {
        SessionRetention.bringBack(thread)
        SessionRetention.reopen(thread)
        scanForSessions()
    }

    /// Which Claude session started each thread a program runs: looked for once per thread, off the
    /// main thread, in the Claude transcripts written around its start.
    private func findStarters(for sessions: [CodexSession]) {
        for session in sessions where session.remoteHost == nil && starterLookups.insert(session.id).inserted {
            let marks = StartingSession.marks(cwd: session.cwd, title: nil, prompt: threadNames[session.id])
            let born = session.timestamp
            let id = session.id
            Task { [weak self] in
                let name = await Task.detached(priority: .utility) { () -> String? in
                    let files = StartingSession.transcripts(in: StartingSession.claudeProjects,
                                                            since: born.addingTimeInterval(-600))
                    return StartingSession.find(marks: marks, born: born, in: files, own: nil)
                        .flatMap(StartingSession.name(of:))
                }.value
                if let name { self?.startedBy[id] = name }
            }
        }
    }

    /// Clears a turn left under way by a Codex process that has exited: it broke off there. A
    /// running tool or open question is exempt from the silence timeout and its output will never
    /// arrive, so it would otherwise read as working until the app restarts. lsof runs off the
    /// main actor, only after a minute of silence and at most once a minute per session.
    private func clearEndedSessions() {
        let now = Date()
        let quiet = availableSessions.compactMap { session -> (session: CodexSession, last: Date)? in
            let last = sessionStates[session.id]?.lastUpdateTime ?? .distantPast
            guard let state = sessionStates[session.id],
                  state.isActive || state.pendingInputRequest != nil
                      || state.leftOpenAt != nil && state.leftOpenAt == state.lastUpdateTime,
                  now.timeIntervalSince(last) > 60,
                  now.timeIntervalSince(endedCheckTimes[session.id] ?? .distantPast) > 60 else { return nil }
            return (session, last)
        }
        guard !quiet.isEmpty else { return }
        // One checked before in the same turn had its writer then, or it would have been cleared.
        let seenWriting = endedCheckTimes
        for (session, _) in quiet { endedCheckTimes[session.id] = now }
        // A mirrored file has no writer on this Mac: its host says whether Codex still runs there.
        let hostsWithCodex = Set(quiet.compactMap(\.session.remoteHost).filter(RemoteCodexManager.shared.codexRunning(on:)))

        Task {
            let ended = await Task.detached(priority: .utility) {
                quiet.filter { session, last in
                    if let host = session.remoteHost { return !hostsWithCodex.contains(host) }
                    return !SessionAppResolver.isOpenByCodex(session.jsonlFile, since: last)
                }.map(\.session)
            }.value
            for session in ended {
                // Skip a session that wrote again while lsof ran.
                guard var sessionState = sessionStates[session.id],
                      Date().timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast) > 60 else { continue }
                debugLog("[Codex] Session \(session.id.prefix(8))... has no live writer; clearing its working state")
                // A host's answer may only mean that its connection is gone.
                if session.remoteHost == nil, let last = sessionState.lastUpdateTime,
                   sessionState.isTurnOpen || sessionState.leftOpenAt == last {
                    sessionState.unsettled = .brokenOff(at: last, by: seenWriting[session.id] ?? SessionAppResolver.macStarted)
                }
                sessionState.leftOpenAt = nil
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.isTurnInProgress = false
                sessionState.turnStartTime = nil
                if sessionState.inputRequest?.isAsync != true {
                    sessionState.inputRequest = nil
                }
                sessionStates[session.id] = sessionState
                if selectedSession?.id == session.id { state = sessionState }
            }
        }
    }

    /// A turn that broke off is told once nobody has gone on with it.
    private func settleEnds() {
        let now = Date()
        for (id, sessionState) in sessionStates {
            if let stopped = sessionState.stoppedAt, now.timeIntervalSince(stopped) > 10 {
                sessionStates[id]?.stoppedAt = nil
                if availableSessions.contains(where: { $0.id == id && $0.isInChatGPT && $0.remoteHost == nil }),
                   SessionAppResolver.chatGPTQuit(at: stopped, seen: chatGPTQuitAt, since: launchedAt) {
                    sessionStates[id]?.unsettled = .brokenOff(at: stopped)
                }
            }
            guard let end = sessionState.unsettled,
                  now.timeIntervalSince(max(end.knownFrom, launchedAt)) > TurnEnd.takenUpWithin else { continue }
            sessionStates[id]?.unsettled = nil
            sessionStates[id]?.ended = end
            if selectedSession?.id == id, let settled = sessionStates[id] { state = settled }
        }
    }

    /// A session mirrored from an SSH host (`RemoteCodexManager`).
    private func isRemote(_ sessionId: String) -> Bool {
        availableSessions.first { $0.id == sessionId }?.remoteHost != nil
    }

    /// The host's connection ended: its sessions go at once, before their files are deleted.
    /// Left to the next scan, a watcher would hold a deleted file and the row would stay as it was.
    func removeRemoteSessions(host: String) {
        let dropped = availableSessions.filter { $0.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for session in dropped { stopWatchingSession(id: session.id) }
        availableSessions.removeAll { $0.remoteHost == host }
        if let selected = selectedSession, dropped.contains(selected) {
            selectedSession = nil
            state = CodexState()
        }
    }

    /// Select a session to monitor
    func selectSession(_ session: CodexSession) {
        guard session != selectedSession else { return }

        debugLog("[Codex] Selecting session: \(session.displayName)")
        selectedSession = session

        // Copy session state to main state
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = CodexState()
        }
    }

    @Published private(set) var sessionAppDestinations: [String: SessionAppDestination] = [:]
    private(set) var sessionTerminals: [String: TerminalLocation] = [:]

    func appDestination(for session: CodexSession) -> SessionAppDestination {
        if session.remoteHost != nil { return .ssh }
        return sessionAppDestinations[session.id] ?? .codex(originator: session.originator, source: session.source)
    }

    /// As `ClaudeCodeManager.focusIDE`.
    @discardableResult
    func focusApp(for session: CodexSession, onlyIfFound: Bool = false) async -> Bool {
        // Runs on an SSH host: which terminal holds that connection isn't known, so a terminal
        // that is open comes forward.
        if session.remoteHost != nil { return !onlyIfFound && SessionAppLauncher.open(.ssh) }
        let place = await findApp(for: session, onlyIfRunning: onlyIfFound)
        guard !onlyIfFound || SessionAppLauncher.finds(place) else { return false }
        return SessionAppLauncher.open(place.destination, in: place.terminal, at: place.link)
    }

    /// `onlyIfRunning`: with no Codex in its terminal any more, the tab known from then may be closed.
    private func findApp(for session: CodexSession, onlyIfRunning: Bool = false) async -> SessionPlace {
        let (destination, terminal) = await Task.detached(priority: .userInitiated) { () -> (SessionAppDestination, TerminalLocation?) in
            if let terminal = SessionAppResolver.codexTerminal(file: session.jsonlFile, sessionId: session.id, cwd: session.cwd) {
                return (.terminal, terminal)
            }
            return (SessionAppResolver.codexOwner(of: session.jsonlFile)
                ?? .codex(originator: session.originator, source: session.source), nil)
        }.value
        // The server's log drops old connections, so a later look can know less than the first.
        let known = terminal?.tab == nil && !(terminal == nil && onlyIfRunning)
            ? sessionTerminals[session.id] ?? terminal : terminal
        if sessionStates[session.id] != nil {
            sessionAppDestinations[session.id] = destination
            sessionTerminals[session.id] = known
        }
        return SessionPlace(destination: destination, terminal: known,
                            link: destination == .codex ? SessionAppLauncher.codexLink(thread: session.id) : nil)
    }

    /// Manually refresh state
    func refresh() {
        look()
        refreshRateLimitsNow()
    }

    /// Apply the JSONL tracking setting immediately.
    func setTrackingEnabled(_ enabled: Bool) {
        if enabled {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            stopWatching()
            availableSessions = []
            selectedSession = nil
            state = CodexState()
            sessionStates = [:]
            sessionActivityCache.removeAll()
            rollouts = []
            lastActivityTime = .distantPast
            rateLimits = CodexRateLimits()
            primaryRateLimitUpdatedAt = .distantPast
            secondaryRateLimitUpdatedAt = .distantPast
            nextRateLimitRefreshAt = nil
        }
    }

    // MARK: - Session Scanning

    private func startSessionScanning() {
        guard sessionScanTimer == nil, !DemoMode.isActive else { return }
        if let port = HookInstall.port {
            do {
                try PermissionHooks.install(in: codexDir.appendingPathComponent("hooks.json"), port: port, maxTime: 35)
            } catch {
                debugLog("[Codex] Could not install permission hook: \(error.localizedDescription)")
            }
        }
        // A look goes through every rollout there is (2,026 files on 2026-11-16). With the
        // folders' events it runs when one that isn't listed is made or written (a new thread, an
        // old one taken up again); the timer then only looks every sixth tick, for what time
        // alone changes (a quiet row past its keep time).
        sessionEvents = FolderEvents(folders: [sessionsDir.path, remoteSessionsDir.path], latency: 1) { [weak self] paths in
            Task { @MainActor in self?.rolloutsChanged(paths) }
        }
        quitObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] notice in
            let app = notice.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let id = app?.bundleIdentifier, SessionAppDestination.codex.bundleIdentifiers.contains(id) else { return }
            MainActor.assumeIsolated { self?.chatGPTQuitAt = Date() }
        }
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.ticksSinceScan += 1
                if self.sessionEvents == nil || self.ticksSinceScan >= 6 {
                    self.ticksSinceScan = 0
                    self.look()
                }
                if !self.askingRequestIDs.isEmpty { self.refreshAnswerRoutes() }
            }
        }
        look()
    }

    /// Listed sessions are followed by their own watchers; anything else that changed is for a
    /// scan to look at. At most one every `eventScanGap`: a rollout a scan never lists (an
    /// import, a settings-only thread) can be written to for minutes.
    private func rolloutsChanged(_ paths: [String]) {
        let listed = Set(availableSessions.map(\.jsonlFile.path))
        guard paths.contains(where: { path in
            path.hasSuffix(".jsonl") && (path as NSString).lastPathComponent.hasPrefix("rollout-") && !listed.contains(path)
        }) else { return }
        let wait = Self.eventScanGap - Date().timeIntervalSince(lastEventScan)
        guard wait > 0 else {
            lastEventScan = Date()
            look()
            return
        }
        guard !eventScanPending else { return }
        eventScanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.sessionScanTimer != nil else { return }
            self.eventScanPending = false
            self.lastEventScan = Date()
            self.look()
        }
    }

    // MARK: - Direct Account Usage

    /// JSONL is per-session telemetry and can lag behind account-wide limits.
    /// The local Codex App Server returns the same authenticated account bucket
    /// used by Codex Desktop, without spending any model usage.
    private func startRateLimitRefreshing() {
        guard rateLimitRefreshTimer == nil, !DemoMode.isActive else { return }
        if AppSettings.shared.showCodexUsage { refreshRateLimitsNow() }
        rateLimitRefreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRateLimitsIfDue()
            }
        }
    }

    /// Timer path only. A spent weekly window can't change before it resets, so the
    /// app-server round trip is skipped until then; `refresh()` (manual) still goes through.
    private func refreshRateLimitsIfDue() {
        // Only the Codex 사용량 카드 shows them.
        guard AppSettings.shared.showCodexUsage else { return }
        if let resetsAt = weeklyLimitResetsAt {
            nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60)
            return
        }
        refreshRateLimitsNow()
    }

    private func refreshRateLimitsNow() {
        refreshRateLimitsDirectly()
        nextRateLimitRefreshAt = Date().addingTimeInterval(300)
    }

    private func refreshRateLimitsDirectly() {
        guard rateLimitProcess == nil, let executableURL = codexExecutableURL() else { return }

        let process = Process()
        process.executableURL = executableURL
        process.arguments = ["app-server"]
        // Homebrew's is a script for the `node` beside it, which the PATH of an app started at login has not.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executableURL.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment

        let input = Pipe()
        // It may be gone when it is written to: an error then, not a signal that ends the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        rateLimitProcess = process
        isRefreshingRateLimits = true
        rateLimitOutputBuffer.removeAll()

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // End of output: let go of the handler, or it keeps firing on the closed pipe and holds
            // the pipes (and this closure) every five minutes.
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in
                self?.handleRateLimitOutput(data, input: input)
            }
        }
        process.terminationHandler = { [weak self] _ in
            output.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self?.rateLimitProcess = nil
                self?.isRefreshingRateLimits = false
            }
        }

        do {
            try process.run()
            sendAppServerMessage([
                "method": "initialize",
                "id": 1,
                "params": [
                    "clientInfo": [
                        "name": "ClangNotch",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                    ]
                ]
            ], to: input)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            rateLimitProcess = nil
            isRefreshingRateLimits = false
        }
    }

    private func codexExecutableURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func handleRateLimitOutput(_ data: Data, input: Pipe) {
        rateLimitOutputBuffer.append(data)
        let newline = Data([0x0A])

        while let range = rateLimitOutputBuffer.range(of: newline) {
            let line = rateLimitOutputBuffer.subdata(in: rateLimitOutputBuffer.startIndex..<range.lowerBound)
            rateLimitOutputBuffer.removeSubrange(rateLimitOutputBuffer.startIndex...range.lowerBound)

            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = message["id"] as? Int else { continue }

            if id == 1 {
                sendAppServerMessage(["method": "initialized", "params": [:]], to: input)
                sendAppServerMessage(["method": "account/rateLimits/read", "id": 2, "params": [:]], to: input)
            } else if id == 2 {
                if let result = message["result"] as? [String: Any] {
                    applyDirectRateLimits(result)
                }
                try? input.fileHandleForWriting.close()
                rateLimitProcess?.terminate()
            }
        }
    }

    private func sendAppServerMessage(_ message: [String: Any], to input: Pipe) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        // `write(_:)` raises when the process has gone, and AppKit swallows that with the main queue
        // stopped for good: the app stays there and does nothing any more (tried, 2026-12-24).
        try? input.fileHandleForWriting.write(contentsOf: data + Data([0x0A]))
    }

    private func applyDirectRateLimits(_ result: [String: Any]) {
        let byLimitId = result["rateLimitsByLimitId"] as? [String: Any]
        guard let raw = (byLimitId?["codex"] as? [String: Any])
            ?? (result["rateLimits"] as? [String: Any]),
            raw["limitId"] as? String == "codex" else { return }

        // Same reasoning as the JSONL path: classify by the rolling-window
        // length rather than trusting the primary/secondary key names.
        let windows = [
            parseDirectRateLimitWindow(raw["primary"] as? [String: Any]),
            parseDirectRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        let direct = CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["planType"] as? String,
            // The account-wide verdict, which no single window percentage carries.
            limitReached: result["ordinaryUsageAllowed"] as? Bool == false
                || raw["rateLimitReachedType"] as? String != nil
        )
        guard direct.hasData else { return }

        let now = Date()
        rateLimits = direct
        // A window absent from this authoritative read doesn't exist; stop older JSONL
        // snapshots from bringing it back.
        primaryRateLimitUpdatedAt = now
        secondaryRateLimitUpdatedAt = now
    }

    private func parseDirectRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["usedPercent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["windowDurationMins"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resetsAt"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    /// File writes from opening/settings/importing a conversation are not Codex work
    /// (`CodexActivityScan`; cached per file size and modification time).
    private func latestCodexActivityDate(in file: URL, modifiedAt: Date) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let fileSize = handle.seekToEndOfFile()
        if let cached = sessionActivityCache[file], cached.modifiedAt == modifiedAt, cached.fileSize == fileSize {
            return cached.activity
        }
        let recent = SessionRetention.listedAfter()
        let activity = CodexActivityScan.latestActivity(in: handle, fileSize: fileSize, recentAfter: recent)
        sessionActivityCache[file] = (modifiedAt, fileSize, activity)
        return activity
    }

    private func parseSessionFromFile(_ file: URL) -> CodexSession? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }

        // Codex Desktop includes base_instructions in session_meta, so the first
        // JSONL record can exceed the old fixed 10 KB read substantially.
        guard let lineData = readFirstJSONLRecord(from: handle),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = json["type"] as? String,
              type == "session_meta",
              let payload = json["payload"] as? [String: Any],
              let sessionId = payload["id"] as? String,
              let cwd = payload["cwd"] as? String else {
            return nil
        }
        // A thread Codex starts for itself (`source: {"subagent": …}`), such as the "guardian"
        // that reviews each command before it runs: not the user's conversation, and its
        // verdict (`{"risk_level":…}`) came up as a Done (seen 2026-11-12, phone → a remote host).
        if CodexSession.isAutomaticReview(payload) { return nil }
        if let source = payload["source"] as? [String: Any], source["subagent"] != nil { return nil }

        let timestamp = (json["timestamp"] as? String ?? payload["timestamp"] as? String).flatMap(JSONLDate.parse) ?? Date()

        return CodexSession(
            id: sessionId,
            // A Windows host's folder (C:\Users\…): slashes, so its last part reads as the name.
            cwd: CodexSession.remoteHost(of: file) == nil ? cwd : cwd.replacingOccurrences(of: "\\", with: "/"),
            timestamp: timestamp,
            jsonlFile: file,
            originator: payload["originator"] as? String ?? "",
            source: payload["source"] as? String ?? ""
        )
    }

    private func readFirstJSONLRecord(from handle: FileHandle) -> Data? {
        let chunkSize = 16 * 1024
        let maximumRecordSize = 1024 * 1024
        var data = Data()

        while data.count < maximumRecordSize {
            let chunk = handle.readData(ofLength: min(chunkSize, maximumRecordSize - data.count))
            guard !chunk.isEmpty else { break }
            data.append(chunk)

            if let newlineIndex = data.firstIndex(of: 0x0A) {
                return data.subdata(in: data.startIndex..<newlineIndex)
            }
        }

        return data.isEmpty ? nil : data
    }

    // MARK: - Session Watching

    private func startWatchingSession(_ session: CodexSession) {
        debugLog("[Codex] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[Codex]   - Already watching")
            return
        }

        let jsonlFile = session.jsonlFile

        // A long thread's later page ("…_<page>.jsonl") and a host's copy may lack its earlier calls.
        let isWhole = session.remoteHost == nil && !jsonlFile.lastPathComponent.contains("_")
        sessionStates[session.id] = CodexState(isProgram: session.isProgram,
                                               putAwayAt: BillWithdrawals.shared.putAwayAt("codex:\(session.id)"),
                                               isChat: isWhole && SessionStanding.isChat(jsonlFile, of: .codex))

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id)
        } catch {
            debugLog("[Codex] Error opening file: \(error)")
            return
        }

        let fd = open(jsonlFile.path, O_EVTONLY)
        guard fd >= 0 else {
            debugLog("[Codex] Failed to open file descriptor")
            return
        }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            self?.readNewSessionData(sessionId: session.id)
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        sessionWatchers[session.id] = source
        readNewSessionData(sessionId: session.id)
        if session.remoteHost == nil { Task { _ = await findApp(for: session) } }
    }

    private func stopWatchingSession(id sessionId: String) {
        sessionWatchers[sessionId]?.cancel()
        sessionWatchers.removeValue(forKey: sessionId)
        sessionFileHandles[sessionId]?.closeFile()
        sessionFileHandles.removeValue(forKey: sessionId)
        sessionReadPositions.removeValue(forKey: sessionId)
        sessionLineBuffers.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        sessionAppDestinations.removeValue(forKey: sessionId)
        sessionTerminals.removeValue(forKey: sessionId)
        endedCheckTimes.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        externalImportSessions.remove(sessionId)
    }

    private func loadRecentHistoryForSession(from file: URL, sessionId: String) {
        let maxBytesToRead: UInt64 = 50 * 1024

        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = sessionReadPositions[sessionId] ?? handle.seekToEndOfFile()
        let startPosition = fileSize > maxBytesToRead ? fileSize - maxBytesToRead : 0
        handle.seek(toFileOffset: startPosition)

        guard var data = try? handle.read(upToCount: Int(fileSize - startPosition)) else { return }
        if startPosition > 0, let newline = data.firstIndex(of: 0x0A) {
            data.removeSubrange(...newline)
        }
        var buffer = JSONLLineBuffer()
        let linesToProcess = buffer.append(data).suffix(100)
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLine(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if var sessionState = sessionStates[sessionId] {
            // Half of the turns are longer than 290 KB, and one tool's output can fill all that was read.
            let turn = CodexActivityScan.openTurn(in: file)
            sessionState.hasBegun = turn != nil
            // Begun further back than was read, it had no permission card for the rest of it, and a
            // question it still waited on was gone (2026-12-13, 214 KB into a turn).
            if let turn, sessionState.permissionTurnID == nil, !turn.id.isEmpty {
                sessionState.permissionTurnID = turn.id
                if let context = turn.context { sessionState.noteContext(context) }
            }
            if sessionState.hasBegun, sessionState.lastAgentMessage == nil {
                sessionState.isTurnInProgress = true
                // As following it had it, or a break seen before a relaunch would be news again.
                sessionState.lastUpdateTime = sessionState.lastUpdateTime
                    ?? modified.flatMap { latestCodexActivityDate(in: file, modifiedAt: $0) } ?? modified
            }
            let isLive = modified.map { Date().timeIntervalSince($0) < 300 } == true
                && sessionState.lastUpdateTime.map { Date().timeIntervalSince($0) < 300 } == true
            if !isLive {
                if sessionState.isTurnOpen { sessionState.leftOpenAt = sessionState.lastUpdateTime }
                sessionState.activeTools.removeAll()
                sessionState.isTurnInProgress = false
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
                sessionState.inputRequest = nil
            } else if turn != nil, sessionState.inputRequest == nil {
                var asked = CodexState()
                for item in CodexActivityScan.question(in: file) {
                    parseResponseItem(item, sessionState: &asked, sessionId: sessionId, eventTimestamp: .distantPast)
                }
                sessionState.inputRequest = asked.inputRequest
            }
            sessionStates[sessionId] = sessionState
            if selectedSession?.id == sessionId { state = sessionState }
        }
        resetIdleTimer()
    }

    private func readNewSessionData(sessionId: String) {
        guard let handle = sessionFileHandles[sessionId],
              let lastPosition = sessionReadPositions[sessionId] else { return }

        handle.seek(toFileOffset: lastPosition)
        let newData = handle.readDataToEndOfFile()
        sessionReadPositions[sessionId] = handle.offsetInFile

        guard !newData.isEmpty else { return }
        let lines = sessionLineBuffers[sessionId, default: JSONLLineBuffer()].append(newData)
        for line in lines {
            parseJSONLLine(line, sessionId: sessionId)
        }

        resetIdleTimer()
    }

    private func resetIdleTimer(after delay: TimeInterval? = nil) {
        idleCheckTimer?.invalidate()
        idleCheckTimer = Timer.scheduledTimer(withTimeInterval: delay ?? idleCheckDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.markAllSessionsIdle()
            }
        }
    }

    private func markAllSessionsIdle() {
        let now = Date()
        var nextCheck: TimeInterval?
        // With nothing at work any more, this look ends the grace period (`hasAnySessionActivity`).
        if !sessionStates.values.contains(where: \.isActive) { objectWillChange.send() }
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId], sessionState.isActive,
                  sessionState.activeTools.isEmpty, sessionState.pendingInputRequest == nil else { continue }
            let remaining = 300 - now.timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            if sessionState.isTurnOpen { sessionState.leftOpenAt = sessionState.lastUpdateTime }
            sessionState.isThinking = false
            sessionState.isTurnInProgress = false
            if !sessionState.isActive { sessionState.turnStartTime = nil }
            sessionStates[sessionId] = sessionState
        }
        if let id = selectedSession?.id, let sessionState = sessionStates[id] { state = sessionState }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    // MARK: - JSONL Parsing

    private func parseJSONLLine(_ line: String, sessionId: String) {
        let json: [String: Any]
        if line.utf8.count > CodexActivityScan.fullLineLimit {
            // A huge tool output (46 MB in #3) only needs its start: parsing it whole stalled the notch.
            guard let compact = CodexActivityScan.compactRecord(head: String(line.prefix(CodexActivityScan.headSize))) else { return }
            json = compact
        } else {
            guard let data = line.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            json = parsed
        }

        guard var sessionState = sessionStates[sessionId] else { return }

        let type = json["type"] as? String ?? ""
        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let eventTimestamp = (json["timestamp"] as? String).flatMap(JSONLDate.parse) ?? (isLoadingHistory ? .distantPast : Date())
        // Resume/sync may append old records to a file being watched already.
        let ignoreActivity = (!isLoadingHistory && Date().timeIntervalSince(eventTimestamp) > staleLineAfter)
            || eventTimestamp < (sessionState.lastUpdateTime ?? .distantPast)

        switch type {
        case "turn_context":
            if let payload = json["payload"] as? [String: Any] { sessionState.noteContext(payload) }

        case "event_msg":
            if let payload = json["payload"] as? [String: Any] {
                if ignoreActivity, let eventType = payload["type"] as? String,
                   ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) {
                    // A new one read late (the Mac slept just then) still says how its turn ended.
                    guard eventTimestamp >= sessionState.lastUpdateTime ?? .distantPast else { return }
                    sessionState.noteEnd(payload, at: eventTimestamp, bootedAt: SessionAppResolver.macStarted)
                } else {
                    parseEventMsg(
                        payload,
                        sessionState: &sessionState,
                        sessionId: sessionId,
                        rateLimitTimestamp: eventTimestamp
                    )
                }
            }

        case "response_item":
            guard !ignoreActivity else { return }
            if let payload = json["payload"] as? [String: Any] {
                parseResponseItem(payload, sessionState: &sessionState, sessionId: sessionId, eventTimestamp: eventTimestamp)
            }

        default:
            break
        }

        // When this run of work began, for the 세션 줄's tracing outline: kept while it works.
        if !sessionState.isActive {
            sessionState.turnStartTime = nil
        } else {
            if sessionState.turnStartTime == nil, eventTimestamp != .distantPast { sessionState.turnStartTime = eventTimestamp }
            if !ignoreActivity {
                sessionState.ended = nil
                sessionState.unsettled = nil
                sessionState.stoppedAt = nil
                sessionState.leftOpenAt = nil
            }
        }

        sessionStates[sessionId] = sessionState

        // Sync to main state if selected
        if selectedSession?.id == sessionId {
            state = sessionState
        }
    }

    private func parseEventMsg(
        _ payload: [String: Any],
        sessionState: inout CodexState,
        sessionId: String,
        rateLimitTimestamp: Date
    ) {
        guard let eventType = payload["type"] as? String else { return }

        // Imported Claude conversations use fresh write timestamps but synthetic turn ids.
        if let turnId = payload["turn_id"] as? String, turnId.hasPrefix("external-import-turn-") {
            if eventType == "task_started" {
                externalImportSessions.insert(sessionId)
            } else if eventType == "task_complete" || eventType == "turn_aborted" {
                externalImportSessions.remove(sessionId)
                // The bounded history read may start after the imported turn's start marker.
                if isLoadingHistoryBySession[sessionId] == true {
                    sessionState.isTurnInProgress = false
                    sessionState.isThinking = false
                    sessionState.activeTools.removeAll()
                    sessionState.inputRequest = nil
                }
            }
            return
        }

        if ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) {
            sessionState.lastUpdateTime = rateLimitTimestamp
        }
        switch eventType {
        case "task_started":
            externalImportSessions.remove(sessionId)
            sessionState.permissionTurnID = payload["turn_id"] as? String
            sessionState.userReviewsPermissions = false
            // Codex Desktop emits this at the beginning of a turn.
            sessionState.isThinking = true
            sessionState.isTurnInProgress = true
            sessionState.hasBegun = true
            sessionState.lastAgentMessage = nil

        case "task_complete", "turn_aborted":
            // A rejected turn reports usage_limit_exceeded here instead of
            // emitting a 100% token_count rate-limit snapshot.
            if let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded", !isRemote(sessionId) {
                markUsageLimitExceeded(at: rateLimitTimestamp)
            }
            sessionState.noteEnd(payload, at: rateLimitTimestamp, bootedAt: SessionAppResolver.macStarted)
            // Aborted or rejected turns aren't done; replayed history isn't news.
            if sessionState.ended?.failed == false,
               isLoadingHistoryBySession[sessionId] != true {
                let started = payload["started_at"] as? Double, completed = payload["completed_at"] as? Double
                lastCompletedTurn = CompletedTurn(sessionId: sessionId, answer: sessionState.lastAgentMessage ?? "",
                                                  elapsed: started.flatMap { start in completed.map { $0 - start } },
                                                  inChat: sessionState.isChat)
            }

        case "token_count":
            if let info = payload["info"] as? [String: Any], info["total_token_usage"] != nil {
                if let lastUsage = info["last_token_usage"] as? [String: Any] {
                    sessionState.tokenUsage.contextTokens = lastUsage["total_tokens"] as? Int ?? 0
                }
                if let contextWindow = info["model_context_window"] as? Int {
                    sessionState.tokenUsage.modelContextWindow = contextWindow
                }
            }

            if let rawRateLimits = payload["rate_limits"] as? [String: Any],
               rawRateLimits["limit_id"] as? String == "codex", !isRemote(sessionId) {
                let parsed = parseRateLimits(rawRateLimits)
                if parsed.hasData {
                    mergeRateLimits(parsed, at: rateLimitTimestamp)
                }
            }

        case "agent_reasoning":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true
            if let text = payload["text"] as? String {
                debugLog("[Codex] Reasoning: \(text.prefix(50))...")
            }

        case "item_completed":
            sessionState.noteRefusal(payload, at: rateLimitTimestamp)

        default:
            break
        }
    }

    private func markUsageLimitExceeded(at timestamp: Date) {
        guard timestamp >= primaryRateLimitUpdatedAt else { return }
        rateLimits.limitReached = true
        if let primary = rateLimits.primary {
            rateLimits.primary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: primary.windowMinutes,
                resetsAt: primary.resetsAt
            )
            primaryRateLimitUpdatedAt = timestamp
        } else if let secondary = rateLimits.secondary {
            rateLimits.secondary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: secondary.windowMinutes,
                resetsAt: secondary.resetsAt
            )
            secondaryRateLimitUpdatedAt = timestamp
        }
    }

    private func parseResponseItem(_ payload: [String: Any], sessionState: inout CodexState, sessionId: String, eventTimestamp: Date) {
        guard let itemType = payload["type"] as? String else { return }

        // Keep the last prompt as the session hint, including while importing history.
        if itemType == "message", payload["role"] as? String == "user" {
            var prompt = (payload["content"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }
                .joined()
            if var request = sessionState.inputRequest, request.isAsync,
               let start = prompt.range(of: "<send_user_message_question_reply>"),
               let end = prompt.range(of: "</send_user_message_question_reply>", range: start.upperBound..<prompt.endIndex),
               let data = String(prompt[start.upperBound..<end.lowerBound]).data(using: .utf8),
               let replies = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for reply in replies {
                    guard let itemId = reply["questionItemId"] as? String,
                          let itemData = itemId.data(using: .utf8),
                          let parts = try? JSONSerialization.jsonObject(with: itemData) as? [Any],
                          parts.count == 3, parts[0] as? String == "request_user_input_async",
                          parts[1] as? String == request.id, let index = parts[2] as? Int,
                          request.questions.indices.contains(index) else { continue }
                    request.answeredQuestionIndices.insert(index)
                }
                sessionState.inputRequest = request.questions.indices.allSatisfy(request.answeredQuestionIndices.contains)
                    ? nil : request
            }
            if let heading = prompt.range(of: "\n## My request") {
                prompt = String(prompt[heading.upperBound...].drop { $0 != "\n" })
            }
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty, !prompt.hasPrefix("<"), !prompt.hasPrefix("#") {
                sessionState.lastUserPrompt = prompt
                // A normal chat reply answers or supersedes the previous async question.
                if sessionState.inputRequest?.isAsync == true {
                    sessionState.inputRequest = nil
                }
            }
        }
        guard !externalImportSessions.contains(sessionId) else { return }

        if ["function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "reasoning", "message"].contains(itemType) {
            sessionState.lastUpdateTime = eventTimestamp
        }
        switch itemType {
        case "function_call", "custom_tool_call":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = false
            if sessionState.isChat { sessionState.isChat = false }

            guard let callId = payload["call_id"] as? String,
                  let name = payload["name"] as? String else { return }

            // CLI sessions use `arguments`; Codex Desktop uses `input`.
            let argumentsJson = payload["arguments"] as? String
                ?? payload["input"] as? String
                ?? ""
            var argument: String?
            var purpose: String?

            // Parse arguments JSON to extract useful info
            if let argsData = argumentsJson.data(using: .utf8),
               let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] {
                purpose = args[name == "send_message_to_user_async" ? "message" : "title"].flatMap { $0 as? String }
                    .map { $0.count > 200 ? $0.prefix(200) + "…" : $0 }
                if let command = args["command"] as? String {
                    argument = String(command.prefix(80))
                } else if let content = args["content"] as? String {
                    argument = String(content.prefix(80))
                } else if let path = args["path"] as? String {
                    argument = URL(fileURLWithPath: path).lastPathComponent
                }
            } else if !argumentsJson.isEmpty {
                // Codex Desktop custom tools may store plain-text input instead
                // of a JSON argument object.
                argument = String(argumentsJson.prefix(80))
            }

            var tool = CodexToolExecution(
                id: callId,
                toolName: name,
                argument: argument,
                startTime: eventTimestamp
            )
            // apply_patch arrives on its own or inside an `exec` script.
            tool.change = ToolChange.patch(argumentsJson)
            tool.purpose = purpose

            if !sessionState.activeTools.contains(where: { $0.id == callId }) {
                debugLog("[Codex] Tool started: \(name) (id: \(callId.prefix(8))...) arg: \(argument ?? "-")")
                sessionState.activeTools.append(tool)
            }

            if ["request_user_input", "request_user_input_async"].contains(name),
               !dismissedInputRequestIDs.contains(callId),
               var request = parseInputRequest(argumentsJson, callId: callId, isAsync: name == "request_user_input_async") {
                request.withdrawn = BillWithdrawals.shared.hidesRequest(callId)
                sessionState.inputRequest = request
            }

        case "function_call_output", "custom_tool_call_output":
            sessionState.noteRefusal(payload, at: eventTimestamp)
            guard let callId = payload["call_id"] as? String else { return }

            if sessionState.inputRequest?.id == callId {
                let output = (payload["output"] as? String)?.data(using: .utf8)
                let result = output.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if sessionState.inputRequest?.isAsync != true || result?["accepted"] as? Bool != true {
                    sessionState.inputRequest = nil
                }
            }

            if let index = sessionState.activeTools.firstIndex(where: { $0.id == callId }) {
                var tool = sessionState.activeTools.remove(at: index)
                tool.endTime = eventTimestamp

                // Parse output for exit code
                if let output = payload["output"] as? String {
                    if output.hasPrefix("Exit code: ") {
                        let codeStr = output.dropFirst("Exit code: ".count).prefix(while: { $0.isNumber })
                        tool.exitCode = Int(codeStr)
                    }
                }

                debugLog("[Codex] Tool completed: \(tool.toolName) (id: \(callId.prefix(8))...) duration: \(tool.formattedDuration)")

                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 {
                    sessionState.recentTools.removeLast()
                }
            }

            // After tool completes, model is likely thinking again
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "reasoning":
            // Current Codex Desktop records reasoning as a response item rather
            // than the legacy event_msg.agent_reasoning event.
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "message":
            if let role = payload["role"] as? String {
                if role == "user" {
                    // User message = start of turn
                    sessionState.isTurnInProgress = true
                    sessionState.isThinking = true
                    sessionState.lastAgentMessage = nil
                } else if role == "assistant" {
                    // Codex Desktop writes in-progress commentary as assistant
                    // output_text. It is not the final answer.
                    if payload["phase"] as? String == "commentary" {
                        sessionState.isTurnInProgress = true
                        sessionState.isThinking = true
                        return
                    }

                    // Assistant message with content
                    if let content = payload["content"] as? [[String: Any]] {
                        let text = content
                            .filter { ["output_text", "text"].contains($0["type"] as? String ?? "") }
                            .compactMap { $0["text"] as? String }
                            .joined()
                        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            sessionState.lastAgentMessage = text
                            if payload["phase"] as? String == "final_answer" {
                                sessionState.inputRequest = nil
                            }
                        }
                        for item in content {
                            if let type = item["type"] as? String {
                                if type == "output_text" || type == "text" {
                                    // Final text output - done thinking
                                    sessionState.isThinking = false
                                    sessionState.isTurnInProgress = false
                                    sessionState.activeTools.removeAll()
                                    if sessionState.inputRequest?.isAsync != true {
                                        sessionState.inputRequest = nil
                                    }
                                }
                            }
                        }
                    }
                }
            }

        default:
            break
        }
    }

    private func parseInputRequest(_ input: String, callId: String, isAsync: Bool = false) -> CodexInputRequest? {
        guard let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawQuestions = object["questions"] as? [[String: Any]] else { return nil }

        let questions = rawQuestions.compactMap { rawQuestion -> AgentInputQuestion? in
            guard let question = rawQuestion["question"] as? String ?? rawQuestion["title"] as? String else { return nil }
            let options = (rawQuestion["options"] as? [String])?.map {
                AgentInputOption(label: $0, description: "")
            } ?? (rawQuestion["options"] as? [[String: Any]] ?? []).compactMap { rawOption -> AgentInputOption? in
                guard let label = rawOption["label"] as? String else { return nil }
                return AgentInputOption(
                    label: label,
                    description: rawOption["description"] as? String ?? ""
                )
            }
            return AgentInputQuestion(
                header: rawQuestion["header"] as? String ?? L("Question", "Question", "问题"),
                question: question,
                options: options
            )
        }

        guard !questions.isEmpty else { return nil }
        return CodexInputRequest(id: callId, questions: questions, isAsync: isAsync)
    }

    private func parseRateLimits(_ raw: [String: Any]) -> CodexRateLimits {
        let windows = [
            parseRateLimitWindow(raw["primary"] as? [String: Any]),
            parseRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        // The primary/secondary keys are not stable meanings. Classify by the
        // actual rolling-window length instead (300m = 5h, 10080m = 7d).
        return CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["plan_type"] as? String
        )
    }

    private func parseRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["used_percent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["window_minutes"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resets_at"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    /// The same account-wide quota can be reported by several Codex sessions.
    /// JSONL's event timestamp—not file modification order or the percentage—is
    /// authoritative, because utilization may decrease after a rolling reset.
    private func mergeRateLimits(_ incoming: CodexRateLimits, at timestamp: Date) {
        var merged = rateLimits

        // Each snapshot is the whole account state, so a window missing from a newer one
        // no longer exists (e.g. Plus → Pro drops the 5h window) rather than being unknown.
        if timestamp >= primaryRateLimitUpdatedAt {
            merged.primary = incoming.primary
            primaryRateLimitUpdatedAt = timestamp
        }
        if timestamp >= secondaryRateLimitUpdatedAt {
            merged.secondary = incoming.secondary
            secondaryRateLimitUpdatedAt = timestamp
        }
        merged.planType = incoming.planType ?? merged.planType
        rateLimits = merged
    }

    private func loadLatestRateLimits(from file: URL) {
        let maximumBytes: UInt64 = 256 * 1024
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = handle.seekToEndOfFile()
        handle.seek(toFileOffset: fileSize > maximumBytes ? fileSize - maximumBytes : 0)
        guard let data = try? handle.readToEnd() else { return }
        let content = String(decoding: data, as: UTF8.self)

        for line in content.components(separatedBy: .newlines).reversed() {
            guard let lineData = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any] else { continue }
            let timestamp = (json["timestamp"] as? String).flatMap(JSONLDate.parse) ?? .distantPast

            if payload["type"] as? String == "task_complete",
               let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded" {
                markUsageLimitExceeded(at: timestamp)
                continue
            }

            guard payload["type"] as? String == "token_count",
                  let rawRateLimits = payload["rate_limits"] as? [String: Any],
                  rawRateLimits["limit_id"] as? String == "codex" else { continue }

            let parsed = parseRateLimits(rawRateLimits)
            if parsed.hasData {
                mergeRateLimits(parsed, at: timestamp)
            }
        }
    }

    // MARK: - Cleanup

    func stopWatching() {
        sessionScanTimer?.invalidate()
        sessionScanTimer = nil
        sessionEvents?.stop()
        sessionEvents = nil
        quitObserver.map(NSWorkspace.shared.notificationCenter.removeObserver)
        quitObserver = nil
        rateLimitRefreshTimer?.invalidate()
        rateLimitRefreshTimer = nil
        nextRateLimitRefreshAt = nil
        rateLimitProcess?.terminate()
        rateLimitProcess = nil
        isRefreshingRateLimits = false
        idleCheckTimer?.invalidate()
        idleCheckTimer = nil

        for sessionId in Array(sessionWatchers.keys) {
            stopWatchingSession(id: sessionId)
        }
    }
}

// MARK: - Demo

extension CodexManager {
    /// `--demo`: every session comes from `DemoDriver` instead of a rollout file.
    func demoApply(sessions: [CodexSession], states: [String: CodexState], rateLimits: CodexRateLimits) {
        availableSessions = sessions
        // Named as the Codex app names a thread: by what it was asked.
        let names = states.compactMapValues(\.lastUserPrompt)
        if names != threadNames { threadNames = names }
        // Rebuilt on every step, so what was withdrawn is marked again.
        sessionStates = states.mapValues { state in
            var state = state
            if let id = state.inputRequest?.id { state.inputRequest?.withdrawn = BillWithdrawals.shared.hidesRequest(id) }
            return state
        }
        selectedSession = sessions.first
        state = sessions.first.flatMap { sessionStates[$0.id] } ?? CodexState()
        self.rateLimits = rateLimits
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
