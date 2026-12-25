//
//  ClaudeCodeManager.swift
//  ClangNotch
//
//  Created for Claude Code JSONL session integration
//

import Foundation
import Combine
import AppKit

// MARK: - Debug Logging (disabled in Release builds)

/// Debug-only logging function - prints only in DEBUG builds to save CPU in production
@inline(__always)
func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())  // allow-print
    #endif
}

@MainActor
final class ClaudeCodeManager: ObservableObject {
    static let shared = ClaudeCodeManager()

    // MARK: - Published Properties

    @Published private(set) var availableSessions: [ClaudeSession] = []
    @Published var selectedSession: ClaudeSession?
    @Published private(set) var state: ClaudeCodeState = ClaudeCodeState()

    // MARK: - Multi-Session Permission Tracking

    /// Per-session state tracking for permission detection
    @Published private(set) var sessionStates: [String: ClaudeCodeState] = [:]

    /// Sessions currently waiting for user permission approval
    @Published private(set) var sessionsNeedingPermission: [ClaudeSession] = []

    /// The last turn any session finished normally (end_turn); drives the closed-notch Done and the 완료 드롭다운.
    @Published private(set) var lastCompletedTurn: CompletedTurn?

    var sessionsAwaitingInput: [ClaudeSession] {
        availableSessions.filter { sessionStates[$0.id]?.isAwaitingInput == true }
    }

    /// 等你 (`SessionStanding.waitsOnYou`), each session once.
    var sessionsWaitingOnYou: [ClaudeSession] {
        let permissions = Set(sessionsNeedingPermission.map(\.id))
        return availableSessions.filter { permissions.contains($0.id) || sessionStates[$0.id]?.standing.waitsOnYou == true }
    }

    var pendingInputRequests: [ClaudeInputRequest] {
        availableSessions.flatMap { sessionStates[$0.id]?.pendingInputRequests ?? [] }
    }

    /// Track when we last had activity (for grace period before notch collapses)
    private var lastActivityTime: Date = Date.distantPast
    /// Grace period to keep notch visible after activity stops (seconds)
    private let activityGracePeriod: TimeInterval = 1.0

    /// Working, or waiting on a person for a question or an approval: what holds back
    /// 받은 업데이트 자동으로 설치. A next-step box (`isWrapUp`) doesn't count: its turn is over,
    /// and it stays until the next message, so it kept the update from ever installing.
    var isWorkingOrAsking: Bool {
        !sessionsNeedingPermission.isEmpty || ([state] + Array(sessionStates.values)).contains { session in
            session.standing.isUnderway
        }
    }

    /// 在办: how many are at work, those stopped for the user left out.
    var workingCount: Int {
        availableSessions.filter { sessionStates[$0.id]?.standing == .working }.count
    }

    /// True while any session's turn goes on: thinking, running tools, or stopped for the user.
    /// One that ended and left a question isn't at work: until 2026-12-21 a 没收尾 kept the closed
    /// notch at "1 working", its glow going round, for as long as it stayed listed.
    var hasAnySessionActivity: Bool {
        for sessionState in sessionStates.values {
            if sessionState.standing.isUnderway {
                lastActivityTime = Date()
                return true
            }
        }
        if state.standing.isUnderway {
            lastActivityTime = Date()
            return true
        }
        if !sessionsNeedingPermission.isEmpty {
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

    private let claudeDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".claude")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }()
    private var registryDir: URL { claudeDir.appendingPathComponent("sessions") }
    private var projectsDir: URL { claudeDir.appendingPathComponent("projects") }

    private var sessionScanTimer: Timer?

    /// Quiet sessions kept at most, the newest first; working ones and pinned ones don't count.
    /// Five cut a longer keep time short (2026-11-15). Kept a day, the user's busiest two days
    /// came to 42 rows (2026-12-14): this only stops a runaway script.
    private let maxRetainedSessions = 60

    /// `~/.claude/sessions`: a Claude Code process starting (a resumed session too) or ending
    /// shows here first, so a scan follows at once instead of waiting for the next tick.
    private var registryDirWatcher: DispatchSourceFileSystemObject?
    /// Files written, made, renamed or removed in the project folders (FSEvents). The tick lists
    /// their folders again and keeps what it knows of the rest: listing all 156 folders and their
    /// 826 files every 3 s was most of what the app did while idle (sampled 2026-12-13). A new
    /// transcript is picked up at once. One stream covers every folder. A watcher on each as well
    /// took a file descriptor apiece: with 193 folders the app held 245 of the 256 it may have,
    /// and past that a transcript can't be opened nor an approval be received (2026-12-21).
    private var projectEvents: FolderEvents?
    private var changedProjectFolders = Set<String>()
    private var lastWholeListing = Date.distantPast
    /// Every folder is listed again this often, whatever the events said.
    private static let wholeListingInterval: TimeInterval = 60
    private var lastScan = Date.distantPast
    /// A process started or a transcript appeared: scan on the short tick until then. A new
    /// session's file is created empty and gets its prompt a moment later, and the quiet 15 s
    /// tick let a short first turn end before it was seen (user, 2026-11-13).
    private var fastScanUntil = Date.distantPast
    private static let fastScanWindow: TimeInterval = 60
    /// The scan's tick: 3 s while something works, 15 s when all is quiet (2026-11-12: the 3 s
    /// scan of every project folder was the largest steady cost when nothing ran).
    private static let busyScanInterval: TimeInterval = 3
    private static let quietScanInterval: TimeInterval = 15

    /// One look at Claude Code's folders: all of a scan that reads files. It takes up to 60 ms,
    /// every two or three seconds while something works, and on the main thread a card coming
    /// down or a tab switching meanwhile stood still for as long (measured 2026-12-21).
    private struct Reading: Sendable {
        let begun = Date()
        var folders: [ProjectFolder] = []
        /// Editors open with the Claude Code extension (`~/.claude/ide`).
        var ideSessions: [ClaudeSession] = []
        /// nil: Claude Code's registry can't be read this moment.
        var live: [String: LiveSessionRecord]?
        /// Unfinished subagents of the transcripts followed, by path.
        var subagents: [String: [ClaudeSubagent]] = [:]
        /// The newest entry of each recent transcript written since the look before, by path.
        var entries: [String: (modified: Date, entry: Date)] = [:]
        var compactWindow = ClaudeCompactWindow()
        /// The Claude app's session of each conversation of its that asks something at rest; nil for
        /// one it has no record of.
        var appSessions: [String: String?] = [:]
        /// Those of them with nothing left to open there.
        var left = Set<String>()
    }
    /// The last look: what `scanForSessions` goes by.
    private var reading = Reading()
    private var isReading = false
    /// Bumped when a folder is listed on the spot (`listFolder(of:)`), so a look that began
    /// before it isn't taken over it.
    private var folderGeneration = 0

    /// The only tool whose in-flight presence *is* a wait on the user. Everything else
    /// (Bash, Task, WebFetch, mcp__*) looks identical in the JSONL whether it's blocked on
    /// a permission prompt or merely slow, so those are left entirely to Claude Code's registry
    /// (see `followPermissionPrompts`) rather than guessed from timing.
    private let questionToolName = "AskUserQuestion"
    private let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    /// How recently a transcript must have been written for a question found during history
    /// load to count as still waiting (seconds).
    private let questionWaitStaleAfter: TimeInterval = 300
    /// A message line older than this is history, not activity. Claude Code re-appends old
    /// lines (resume/sync) with their original timestamps; treating those as "thinking now"
    /// produced ghost sessions that revived every time the file was touched (2026-09-22). Its own
    /// lines come late too: all of a message are written once it is finished, each with the time its
    /// part was done. A plan's step ahead of a long file came up to 374 s late, and at two minutes
    /// here it was passed over (88 in 71 of 1,150 conversations, 2026-12-25). No message takes half an hour.
    private let staleLineAfter: TimeInterval = 30 * 60

    // MARK: - Multi-Session Watching

    private var sessionWatchers: [String: DispatchSourceFileSystemObject] = [:]
    private var sessionFileHandles: [String: FileHandle] = [:]
    private var sessionReadPositions: [String: UInt64] = [:]
    private var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    /// Maps a watched session's id to the absolute path of the JSONL file it's tailing,
    /// so a Notification-hook payload (which carries `transcript_path`) can be matched
    /// back to the right session. See `handleNotificationHook`.
    private var sessionJSONLPaths: [String: String] = [:]
    /// Answer hooks can arrive before the matching JSONL tool_use is written.
    private var completedQuestionHookIDs: [String: Set<String>] = [:]
    /// Sessions whose plan was looked for in what was written before the notch read along (`findPlan`).
    private var planLooks: Set<String> = []
    /// The end_turn message last announced per session; its lines all repeat the stop reason.
    private var completedTurnMessageIDs: [String: String] = [:]
    /// Transcripts that ended with "continued-in" (the conversation went on in another
    /// process and file, as when a session is sent to the background), with the file's
    /// modification date then. They are listed as the session they continued in.
    private var continuedTranscripts: [String: Date] = [:]
    /// Requests `dismissInputRequest` dropped, so a history reload can't bring them back.
    private var dismissedInputRequestIDs: Set<String> = []
    /// When a session's permission prompt was last answered or closed from here.
    private var dismissedPermissions: [String: Date] = [:]
    private var isLoadingHistoryBySession: [String: Bool] = [:]

    /// Sessions running on SSH hosts, keyed by Claude's own session id. They have no JSONL
    /// here; `handleRemoteHook` creates and updates them from forwarded hook events.
    private var remoteSessions: [String: ClaudeSession] = [:]

    /// When each conversation was last seen held by a running process in Claude Code's session
    /// registry, in this run of the app.
    private var lastSeenLive: [String: Date] = [:]
    private let launchedAt = Date()
    /// Each transcript's folder: the one it was last moved to, else the `cwd` at its head.
    private var cwdByFile: [String: String] = [:]
    /// Transcripts whose head had no `cwd` yet, with their modification date then: the head is
    /// read again only once the file has changed, not on every scan.
    private var cwdMissByFile: [String: Date] = [:]
    /// Newest line timestamp per transcript, valid while the file's mtime is unchanged.
    private var lastEntryByFile: [String: (modified: Date, entry: Date, used: Date)] = [:]
    /// A session must be this quiet before a missing registry record ends it, so a new or
    /// /clear'd session isn't ended in the moment before its record is rewritten.
    private let endedSessionGrace: TimeInterval = 30
    /// A working session must be this quiet before its registry status is consulted; the
    /// record is rewritten within moments of a turn starting.
    private let idleStatusGrace: TimeInterval = 10

    /// Timer to detect idle state (for thinking)
    private var idleCheckTimer: Timer?
    /// Initial idle check; an active turn reschedules this once at its expiry.
    private let idleCheckDelay: TimeInterval = 1.0

    /// Silence limit since the latest meaningful activity, unless a tool/question is pending.
    private let turnSafetyTimeout: TimeInterval = 300.0

    /// A subagent whose transcript is this quiet no longer counts as running. One that was
    /// stopped never gets marked finished; a tool can run for ten minutes.
    nonisolated private static let subagentQuietLimit: TimeInterval = 660

    // MARK: - Initialization

    private init() {
        debugLog("[ClaudeCode] ========================================")
        debugLog("[ClaudeCode] ClaudeCodeManager initializing...")
        debugLog("[ClaudeCode] Claude dir: \(claudeDir.path)")
        debugLog("[ClaudeCode] Projects dir: \(projectsDir.path)")
        debugLog("[ClaudeCode] ========================================")
        startSessionScanning()
    }

    // MARK: - Public Methods

    /// Decides which sessions to list, by the last look at the disk and the state they are in
    /// now. Reads next to nothing, so pinning, closing or bringing back a row can call it.
    func scanForSessions() {
        // Open editors (the VS Code and Cursor extensions) first.
        var sessions = reading.ideSessions
        let now = Date()
        let listedAfter = SessionRetention.listedAfter(now: now)
        let automatedAfter = SessionRetention.listedAfter(automated: true, now: now)
        let kept = SessionRetention.kept(now: now)
        let closed = SessionRetention.closed
        let broughtBack = SessionRetention.broughtBack
        var listedFiles = Set<String>()
        var activity: [String: Date] = [:]

        // An editor's transcript is its project's newest one. Its project is skipped below, so
        // one session isn't shown twice, once as the editor's row and once as a terminal's.
        let ideProjectKeys = Set(sessions.compactMap { $0.projectKey })
        for session in sessions {
            guard let newest = reading.folders.first(where: { $0.dir.lastPathComponent == session.projectKey })?.transcripts.first else { continue }
            activity[session.id] = lastActivity(of: newest)
        }

        // One synthetic session per recent JSONL. Several Claude sessions often share
        // a folder; picking only the newest file hid the others — including one that
        // stopped writing because it waits on a permission prompt. Files that went
        // quiet are kept only while their session is still working or waiting.
        for folder in reading.folders {
            let folderName = folder.dir.lastPathComponent
            guard !ideProjectKeys.contains(folderName) else { continue }

            // Keep the lossy dir-name decoding for `workspaceFolders` so the
            // project-key round-trips back to the same directory for file lookup.
            let workspacePath = folderName.replacingOccurrences(of: "-", with: "/")

            for transcript in folder.transcripts {
                let jsonlFile = transcript.url
                let sessionId = transcript.id
                var session = ClaudeSession(
                    pid: 0,  // Terminal sessions don't have a single PID
                    workspaceFolders: ["\(workspacePath)#\(sessionId)"],
                    ideName: "Terminal"
                )
                let modified = transcript.modified
                // Continued elsewhere: its row is the session it continued in, unless
                // it has been written again since.
                if let ended = continuedTranscripts[jsonlFile.path] {
                    if modified <= ended { continue }
                    continuedTranscripts[jsonlFile.path] = nil
                }
                // A file created moments ago may have no dated line yet: watch it from the
                // start, so the first prompt is read live.
                guard (modified > listedAfter && lastEntryDate(of: jsonlFile, modified: modified) > listedAfter)
                        || transcript.born > now.addingTimeInterval(-60)
                        || sessionStates[session.id].map({ $0.standing != .done }) == true
                        || kept.contains(session.id) || kept.contains(sessionId)
                        || restoredConversations.contains(sessionId)
                        || broughtBack[sessionId].map({ $0 > listedAfter }) == true
                else { continue }

                // Real path from the JSONL `cwd` field (the dir-name encoding is
                // lossy: e.g. "-Users-clang-error" can't tell "_" from "/"). A new
                // file may not have its first `cwd` line yet, so only hits are cached.
                if let cwd = cwdByFile[jsonlFile.path] {
                    session.cwd = cwd
                } else if cwdMissByFile[jsonlFile.path] != modified {
                    if let cwd = extractCwd(from: jsonlFile) {
                        cwdByFile[jsonlFile.path] = cwd
                        cwdMissByFile[jsonlFile.path] = nil
                        session.cwd = cwd
                    } else {
                        cwdMissByFile[jsonlFile.path] = modified
                    }
                }
                listedFiles.insert(jsonlFile.path)
                activity[session.id] = lastActivity(of: transcript)
                sessions.append(session)
            }
        }

        sessions.append(contentsOf: remoteSessions.values)

        // The per-file caches only matter while something still asks (a recent file, a listed
        // session, a pinned old one); without this they kept every transcript the app ever looked at.
        let unusedSince = Date().addingTimeInterval(-3600)
        lastEntryByFile = lastEntryByFile.filter { $0.value.used > unusedSince }
        cwdByFile = cwdByFile.filter { listedFiles.contains($0.key) }
        cwdMissByFile = cwdMissByFile.filter { lastEntryByFile[$0.key] != nil || listedFiles.contains($0.key) }

        // Keep working sessions, pinned ones, and quiet ones for the keep time since their last
        // activity, or since 搜索会话 brought them back or the user went to them (`SessionRetention`,
        // 12 hours unless set).
        for session in sessions {
            let own = session.remoteHost == nil ? activity[session.id] : sessionStates[session.id]?.lastUpdateTime
            let back = session.terminalSessionId.flatMap { broughtBack[$0] } ?? .distantPast
            activity[session.id] = max(own ?? .distantPast, back)
        }
        let ranked = sessions.sorted { (activity[$0.id] ?? .distantPast) > (activity[$1.id] ?? .distantPast) }
        var retainedIdleCount = 0
        sessions = ranked.filter { session in
            let state = sessionStates[session.id]
            if state?.standing.isUnderway == true { return true }
            if let id = session.terminalSessionId, restoredConversations.contains(id) {
                SessionRetention.reopen(session.id)
                return true
            }
            // Closed by hand: off the list until it is written to again. A next-step box left
            // over from its last turn doesn't hold it, a question or a permission does (above).
            let last = activity[session.id] ?? .distantPast
            if let shut = closed[session.id], last <= shut { return false }
            if kept.contains(session.id) || session.terminalSessionId.map(kept.contains) == true { return true }
            // Finished, one a schedule, the 中台 or a program started goes after half an hour.
            // One not read yet stays until it is: it may still wait on the user. So does one that
            // stopped short of an end, except a program's, which hears of it itself.
            if let gone = automatedGone[session.id], last <= gone { return false }
            if let state, state.standing == .done, state.origin?.isAutomated == true, last <= automatedAfter,
               state.origin?.kind == .program || state.unsettled == nil && state.ended?.stoppedShort != true {
                automatedGone[session.id] = last
                return false
            }
            guard last > listedAfter, retainedIdleCount < maxRetainedSessions else { return false }
            retainedIdleCount += 1
            return true
        }
        automatedGone = automatedGone.filter { $0.value > listedAfter }

        let retainedIds = Set(sessions.map { $0.id })
        for (conversationId, remote) in remoteSessions where !retainedIds.contains(remote.id) {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: remote.id)
        }

        debugLog("[ClaudeCode] Total sessions found: \(sessions.count)")
        // A rescan that found the same sessions must not publish and rebuild the notch.
        if availableSessions != sessions { availableSessions = sessions }

        if let selected = selectedSession {
            if let current = sessions.first(where: { $0.id == selected.id }) {
                // Sessions are rebuilt each scan; keep the fresh copy, whose `cwd` may
                // only have become readable now.
                if current != selected { selectedSession = current }
            } else {
                selectedSession = nil
                state = ClaudeCodeState()
            }
        }

        // Watch ALL sessions for permission detection
        let currentSessionIds = Set(sessions.map { $0.id })

        for session in sessions where session.remoteHost == nil && sessionWatchers[session.id] == nil {
            startWatchingSession(session)
        }
        restoredConversations.removeAll()

        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }
        followActiveSession()
    }

    // MARK: - Subagents

    /// The 서브에이전트 줄 of every watched session, as each look at the disk found them. A
    /// background subagent outlives the turn that started it: the transcript says end_turn while
    /// the process stays `busy` in its registry record (measured 2026-11-10), so that record is
    /// what tells a running subagent from one that was stopped.
    private func refreshSubagents() {
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard let state = sessionStates[sessionId] else { continue }
            let shown = state.subagents
            // Followed since the look began: read here, the once.
            var running = Self.awaited(reading.subagents[path] ?? Self.unfinishedSubagents(at: path), by: state.activeTools)
            var ended: CompletedTurn?
            if !running.isEmpty || state.heldTurn != nil {
                // The registry can't be read this moment, or the session has written since the
                // look began, which may have been the end of the turn held: the next one says.
                guard let live = reading.live, reading.begun >= state.lastUpdateTime ?? .distantPast else { continue }
                let record = live[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]
                if record?.isIdle != false {
                    // A workflow goes on after the turn that started it, whatever its process says of itself.
                    running = record == nil ? [] : running.filter(\.inWorkflow)
                    // The process has stopped after all: the turn held back was the end. A workflow that
                    // is through this moment is about to start another.
                    if running.isEmpty, !shown.contains(where: \.inWorkflow) { ended = state.heldTurn }
                }
            }
            guard running != shown || ended != nil else { continue }
            sessionStates[sessionId]?.subagents = running
            if let ended {
                sessionStates[sessionId]?.heldTurn = nil
                lastCompletedTurn = ended
            }
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    /// Unfinished subagents of the conversation whose transcript is at `path`, as things are now.
    private func subagents(inTranscriptAt path: String, waitingOn activeTools: [ClaudeToolExecution]) -> [ClaudeSubagent] {
        Self.awaited(Self.unfinishedSubagents(at: path), by: activeTools)
    }

    nonisolated private static func unfinishedSubagents(at path: String) -> [ClaudeSubagent] {
        ClaudeSubagents.unfinished(of: URL(fileURLWithPath: path).deletingPathExtension(), quietLimit: subagentQuietLimit)
    }

    /// One the session waits on runs exactly as long as that Agent tool call (`activeTools`): an
    /// interrupted call leaves its subagent unfinished for good.
    private static func awaited(_ subagents: [ClaudeSubagent], by activeTools: [ClaudeToolExecution]) -> [ClaudeSubagent] {
        subagents.filter { subagent in
            subagent.awaitedToolUseId.map { id in activeTools.contains { $0.id == id } } ?? true
        }
    }

    /// The open notch's details (todos, context, tokens) show `selectedSession`. Keep the
    /// user's pick while it is working; otherwise follow the newest working session, so the
    /// details are neither blank nor stuck on a session that went quiet long ago.
    private func followActiveSession() {
        defer { if let selectedSession { findPlan(of: selectedSession.id) } }
        let isWorking = { (session: ClaudeSession) in
            self.sessionStates[session.id].map { $0.standing != .done } ?? false
        }
        if let selected = selectedSession, isWorking(selected) { return }
        if let working = availableSessions.first(where: isWorking) {
            selectSession(working)
        } else if selectedSession == nil, let newest = availableSessions.first {
            selectSession(newest)
        }
    }

    /// The plan the shown session works by, when it was made before the lines the notch began with: a
    /// relaunch in the middle of one left its card empty, and the steps ticked since changed nothing.
    /// Looked for once, off the main thread: it can lie 45 MB back.
    private func findPlan(of sessionId: String) {
        guard let state = sessionStates[sessionId], state.standing.isUnderway, state.todos.isEmpty,
              let path = sessionJSONLPaths[sessionId], let read = sessionReadPositions[sessionId],
              planLooks.insert(sessionId).inserted else { return }
        Task { [weak self] in
            let plan = await Task.detached(priority: .utility) { ClaudeTodoItem.plan(in: URL(fileURLWithPath: path), upTo: read) }.value
            guard let self, !plan.isEmpty, self.sessionStates[sessionId]?.todos.isEmpty == true else { return }
            // Read on since: a step ticked meanwhile isn't in it.
            guard self.sessionReadPositions[sessionId] == read else {
                self.planLooks.remove(sessionId)
                return self.findPlan(of: sessionId)
            }
            self.sessionStates[sessionId]?.todos = plan
            self.syncStateIfSelected(sessionId)
        }
    }

    /// Select a session to monitor
    func selectSession(_ session: ClaudeSession) {
        guard session != selectedSession else { return }

        debugLog("[ClaudeCode] Selecting session: \(session.displayName)")
        selectedSession = session
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = ClaudeCodeState()
            // `workspacePath`, not the raw folder: a terminal session's is "path#sessionId".
            state.cwd = session.workspacePath ?? ""
        }
    }

    /// Brings the session's app to the front, on its conversation or terminal tab where that can be
    /// done. `onlyIfFound`: nothing opens when that place isn't there any more (its terminal
    /// closed, its conversation archived). false when nothing came forward.
    @discardableResult
    func focusIDE(for session: ClaudeSession? = nil, onlyIfFound: Bool = false) async -> Bool {
        guard let targetSession = session ?? selectedSession else {
            debugLog("[ClaudeCode] No session to focus")
            return false
        }
        if let place = await place(of: targetSession) {
            guard !onlyIfFound || SessionAppLauncher.finds(place) else { return false }
            return SessionAppLauncher.open(place.destination, in: place.terminal, at: place.link)
        }
        // Preserve support for unrecognised IDEs with a known application PID.
        guard let app = NSRunningApplication(processIdentifier: pid_t(targetSession.pid)) else { return false }
        return app.activate(options: [.activateIgnoringOtherApps])
    }

    /// nil for an IDE this app doesn't know. Looked up off the main thread: a conversation whose
    /// process has ended is searched for in the Claude app's whole store, 50 to 190 ms.
    private func place(of session: ClaudeSession) async -> SessionPlace? {
        let conversation = conversationId(for: session), registryDir = registryDir
        let written = sessionStates[session.id]?.entrypoint ?? .unknown
        return await Task.detached(priority: .userInitiated) {
            let live = conversation.flatMap { Self.liveSessionRecords(in: registryDir)?[$0] }
            // The process holding the conversation outranks its lines: a session forked or resumed
            // in another app still ends in the first app's lines until its next turn there.
            guard var destination = SessionAppDestination.claude(entrypoint: live?.entrypoint ?? written, ideName: session.ideName) else { return nil }
            let terminal = destination == .terminal ? live.flatMap { SessionAppResolver.terminal(pid: pid_t($0.terminalPid)) } : nil
            var link: URL?
            // The desktop app's session: the id its process was started with, else its store.
            // The store also claims a "terminal" session that no process holds any more.
            if destination == .claude || (destination == .terminal && live == nil) {
                link = (live?.hostSessionId ?? conversation.flatMap { SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                    .flatMap { SessionAppLauncher.claudeLink(session: $0) }
                if link != nil { destination = .claude }
            }
            return SessionPlace(destination: destination, terminal: terminal, link: link)
        }.value
    }

    /// The Claude desktop app's own id (`local_…`) for a session that runs in that app, the
    /// way `focusIDE` finds it; nil for a session anywhere else (terminal, editor, SSH).
    func desktopAppSession(for sessionId: String) -> String? {
        guard let session = availableSessions.first(where: { $0.id == sessionId }),
              let conversation = conversationId(for: session) else { return nil }
        let live = Self.liveSessionRecords(in: registryDir)?[conversation]
        let entrypoint = live?.entrypoint ?? sessionStates[sessionId]?.entrypoint ?? .unknown
        guard SessionAppDestination.claude(entrypoint: entrypoint, ideName: session.ideName) == .claude else { return nil }
        return live?.hostSessionId ?? SessionAppResolver.claudeDesktopSession(conversationId: conversation)
    }

    /// The same for an archived one too, and off the main thread: the app's store of its sessions
    /// takes some 30 ms to go through.
    func findDesktopAppSession(for sessionId: String) async -> String? {
        guard let session = availableSessions.first(where: { $0.id == sessionId }),
              let conversation = conversationId(for: session) else { return nil }
        let entrypoint = sessionStates[sessionId]?.entrypoint ?? .unknown
        let registryDir = registryDir
        return await Task.detached(priority: .utility) {
            let live = Self.liveSessionRecords(in: registryDir)?[conversation]
            guard SessionAppDestination.claude(entrypoint: live?.entrypoint ?? entrypoint, ideName: session.ideName) == .claude else { return nil }
            return live?.hostSessionId ?? SessionAppResolver.claudeDesktopSession(conversationId: conversation, orArchived: true)
        }.value
    }

    /// The terminal a CLI session's process runs in; nil once that process has exited.
    func terminalLocation(for session: ClaudeSession) -> TerminalLocation? {
        guard let conversationId = conversationId(for: session),
              let pid = Self.liveSessionRecords(in: registryDir)?[conversationId]?.terminalPid else { return nil }
        return SessionAppResolver.terminal(pid: pid_t(pid))
    }

    /// With the notch answering next-step boxes (설정 › 실험 기능), a box waits for the
    /// session's `Stop` hook, which comes a moment after the closing message, so that its
    /// buttons are lit when it shows. `showStagedWrapUp(for:)` shows it when the hook is in,
    /// and this timer when none comes (a session from before the hook, a remote one).
    private func holdsWrapUpForStopHook(_ sessionId: String) -> Bool {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers else { return false }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.showStagedWrapUp(for: sessionId)
        }
        return true
    }

    func showStagedWrapUp(for sessionId: String) {
        guard var state = sessionStates[sessionId], state.stagedWrapUp != nil else { return }
        state.showStagedWrapUp()
        sessionStates[sessionId] = state
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    /// Puts the notch's hooks in `~/.claude/settings.json` once Claude Code is shown. Switched off,
    /// they stay and hold nothing up (`PermissionRequestCenter`), but for the next-step `Stop` hook:
    /// that one is in only while its 실험 기능 switch is on too. Its conversations are still followed
    /// then, for the brief, whose routines are read off the same list; the notch shows none of them.
    func syncHooks() {
        guard let port = HookInstall.port else { return }
        let settings = AppSettings.shared
        if settings.showSourceClaudeCode {
            do {
                try ClaudeQuestionHooks.install(in: claudeDir, port: port)
            } catch {
                debugLog("[ClaudeCode] Could not install question hooks: \(error.localizedDescription)")
            }
            do {
                try PermissionHooks.install(in: claudeDir.appendingPathComponent("settings.json"), port: port, maxTime: 600)
            } catch {
                debugLog("[ClaudeCode] Could not install permission hook: \(error.localizedDescription)")
            }
            do {
                try ClaudeNotificationHooks.install(in: claudeDir.appendingPathComponent("settings.json"), port: port,
                                                    types: Self.attentionNotificationTypes.sorted())
            } catch {
                debugLog("[ClaudeCode] Could not install notification hook: \(error.localizedDescription)")
            }
            do {
                try StatuslineBridge.install(in: claudeDir.appendingPathComponent("settings.json"), port: port)
            } catch {
                debugLog("[ClaudeCode] Could not wrap the status line: \(error.localizedDescription)")
            }
        }
        do {
            try NextStepHooks.sync(in: claudeDir.appendingPathComponent("settings.json"), port: port, maxTime: 600,
                                   enabled: settings.showSourceClaudeCode && settings.experimentalClaudeNextStepAnswers)
        } catch {
            debugLog("[ClaudeCode] Could not update the next-step hook: \(error.localizedDescription)")
        }
    }

    // MARK: - Session Scanning

    private func startSessionScanning() {
        // The demo never reads real transcripts or touches ~/.claude/settings.json.
        guard !DemoMode.isActive else { return }
        syncHooks()
        take(look(changed: [], whole: true)())
        // New transcripts and new processes call for a scan by themselves; the tick catches the
        // rest, such as a line added to an old conversation, often while work goes on.
        projectEvents = FolderEvents(folders: [projectsDir.path], latency: 0.3) { [weak self] paths in
            MainActor.assumeIsolated { self?.projectFilesChanged(paths) }
        }
        startWatchingRegistryDirectory()
        scheduleNextScan()
    }

    /// Looks at the disk off the main thread, then decides here, against the current state: a
    /// session that started working or was pinned meanwhile keeps its row.
    private func scan() async {
        // One look at a time: one asked for during this one comes right after it.
        guard !isReading else { return scan(within: 0.1) }
        isReading = true
        lastScan = Date()
        let whole = projectEvents == nil || lastScan.timeIntervalSince(lastWholeListing) >= Self.wholeListingInterval
        if whole { lastWholeListing = lastScan }
        let changed = changedProjectFolders
        changedProjectFolders = []
        let generation = folderGeneration
        let next = await Task.detached(priority: .utility, operation: look(changed: changed, whole: whole)).value
        isReading = false
        guard generation == folderGeneration else {
            changedProjectFolders.formUnion(changed)
            if whole { lastWholeListing = .distantPast }
            return scan(within: 0)
        }
        take(next)
        scheduleNextScan()
    }

    /// Everything a look needs from here, for it to run anywhere.
    private func look(changed: Set<String>, whole: Bool) -> @Sendable () -> Reading {
        let claudeDir = claudeDir
        let known = whole ? [] : reading.folders
        let followed = Array(sessionJSONLPaths.values)
        let entries = lastEntryByFile.mapValues(\.modified)
        let listedAfter = SessionRetention.listedAfter()
        let asking = availableSessions.filter { session in
            guard session.remoteHost == nil, let state = sessionStates[session.id], state.standing == .asked else { return false }
            return SessionAppDestination.claude(entrypoint: state.entrypoint, ideName: session.ideName) == .claude
        }.compactMap(conversationId(for:))
        let appSessions = reading.appSessions
        return {
            var reading = Reading()
            reading.folders = Self.projectFolders(in: claudeDir.appendingPathComponent("projects"), keeping: known, except: changed)
            reading.ideSessions = Self.ideSessions(in: claudeDir.appendingPathComponent("ide"))
            reading.live = Self.liveSessionRecords(in: claudeDir.appendingPathComponent("sessions"))
            reading.compactWindow = ClaudeCompactWindow(settings: claudeDir.appendingPathComponent("settings.json"))
            for path in followed { reading.subagents[path] = Self.unfinishedSubagents(at: path) }
            for folder in reading.folders {
                for transcript in folder.transcripts.prefix(while: { $0.modified > listedAfter })
                where entries[transcript.url.path] != transcript.modified {
                    reading.entries[transcript.url.path] = (transcript.modified, Self.newestLineTimestamp(in: transcript.url) ?? .distantPast)
                }
            }
            for conversation in asking {
                // Going through the app's whole store takes 0.1 s: once each, and only for one
                // whose process has gone.
                let session: String? = if let live = reading.live?[conversation]?.hostSessionId {
                    live
                } else if let known = appSessions[conversation] {
                    known
                } else {
                    SessionAppResolver.claudeDesktopSession(conversationId: conversation, orArchived: true)
                }
                reading.appSessions[conversation] = .some(session)
                if let session, SessionAppResolver.claudeDesktopRecord(session: session)?.hasLeft(conversation) == true {
                    reading.left.insert(conversation)
                }
            }
            return reading
        }
    }

    private func take(_ next: Reading) {
        reading = next
        for (path, entry) in next.entries { lastEntryByFile[path] = (entry.modified, entry.entry, Date()) }
        if let live = next.live {
            // Which sessions are live, so a later exit can be told apart from a host that never
            // registers.
            let now = Date()
            for conversation in live.keys { lastSeenLive[conversation] = now }
            clearEndedSessions(live)
            followPermissionPrompts(live)
            settleEnds(live)
        }
        // Archived in the Claude app while it asks: as if closed by hand, for the brief too. Two were
        // archived there on 2026-12-21 and would have stood red for 12 hours.
        let left = availableSessions.filter {
            sessionStates[$0.id]?.standing == .asked && conversationId(for: $0).map(next.left.contains) == true
        }
        if !left.isEmpty { SessionRetention.close(left.map(\.id)) }
        scanForSessions()
        refreshSubagents()
    }

    /// The next tick. A next-step box left by a finished turn doesn't keep it short: it can stay
    /// for hours, and a process starting brings the short tick back.
    private func scheduleNextScan() {
        scan(within: isWorkingOrAsking || Date() < fastScanUntil ? Self.busyScanInterval : Self.quietScanInterval)
    }

    /// One timer for the tick and for whatever calls for a scan sooner: the earlier one stands.
    private func scan(within delay: TimeInterval) {
        if let due = sessionScanTimer, due.isValid, due.fireDate.timeIntervalSinceNow <= delay { return }
        sessionScanTimer?.invalidate()
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in await self?.scan() }
        }
    }

    private func startWatchingRegistryDirectory() {
        guard registryDirWatcher == nil else { return }
        let fd = open(registryDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                               queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.registryChanged() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        registryDirWatcher = source
    }

    /// Something started or ended: closely for a while. At most one scan every 2 s from here,
    /// since records are rewritten often while a session works.
    private func registryChanged() {
        guard sessionScanTimer != nil else { return }
        fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
        scan(within: max(0.3, 2 - Date().timeIntervalSince(lastScan)))
    }

    /// Notes whose folder each changed file is in, for the next look. A path that isn't inside a
    /// project folder (the projects folder itself, when the system lost track and asks for a
    /// rescan, or its real path behind a link) has every folder listed again. A transcript not
    /// seen before is a new conversation: a scan at once, and closely for a while.
    private func projectFilesChanged(_ paths: [String]) {
        let root = projectsDir.path + "/"
        var isNew = false
        for path in paths {
            guard path.hasPrefix(root) else {
                lastWholeListing = .distantPast
                continue
            }
            let parts = path.dropFirst(root.count).split(separator: "/")
            guard let folder = parts.first else {
                lastWholeListing = .distantPast
                continue
            }
            changedProjectFolders.insert(String(folder))
            guard parts.count == 2, parts[1].hasSuffix(".jsonl"), !parts[1].hasPrefix("agent-"),
                  !sessionJSONLPaths.values.contains(path) else { continue }
            let known = reading.folders.first { $0.dir.lastPathComponent == folder }
            isNew = isNew || known?.transcripts.contains { $0.id == parts[1].dropLast(6) } != true
        }
        guard isNew, sessionScanTimer != nil else { return }
        fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
        scan(within: 0)
    }

    /// Lists one project folder on the spot: a hook speaks of a transcript no look has seen yet.
    /// The editors open are read again with it: one closed since would keep its folder's sessions.
    private func listFolder(of transcript: String) {
        let dir = URL(fileURLWithPath: transcript).deletingLastPathComponent()
        guard dir.deletingLastPathComponent().path == projectsDir.path else { return }
        folderGeneration += 1
        reading.folders.removeAll { $0.dir.lastPathComponent == dir.lastPathComponent }
        reading.folders.append(ProjectFolder(dir: dir, transcripts: Self.transcripts(in: dir)))
        reading.ideSessions = Self.ideSessions(in: claudeDir.appendingPathComponent("ide"))
        scanForSessions()
    }

    /// The sessions of open editors with the Claude Code extension, from their lock files.
    nonisolated private static func ideSessions(in dir: URL) -> [ClaudeSession] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "lock" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let session = try? JSONDecoder().decode(ClaudeSession.self, from: data),
                  isProcessRunning(pid: session.pid) else { return nil }
            return session
        }
    }

    nonisolated private static func isProcessRunning(pid: Int) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        return result == 0 && size > 0
    }

    // MARK: - Multi-Session Watching

    /// The session a hook speaks of, by its transcript. One that isn't listed is looked for on the
    /// spot, as a hook can beat the next scan: in a brand-new session, and in one closed by hand
    /// that goes on, whose permission got no card (2026-12-24).
    func sessionId(forTranscript path: String) -> String? {
        if sessionScanTimer != nil, !sessionJSONLPaths.values.contains(path) { listFolder(of: path) }
        return sessionJSONLPaths.first(where: { $0.value == path })?.key
    }

    /// The session of a conversation on an SSH host, once one of its hook events has made it.
    func remoteSessionId(conversation: String) -> String? {
        remoteSessions[conversation]?.id
    }

    /// The transcript a listed session is read from; nil for one on an SSH host.
    func transcript(of sessionId: String) -> URL? {
        sessionJSONLPaths[sessionId].map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

    /// Claude Code's own session UUID (the tailed JSONL's file name), as used by `claude --resume`.
    func conversationId(for session: ClaudeSession) -> String? {
        session.terminalSessionId ?? sessionJSONLPaths[session.id].map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
    }

    private func startWatchingSession(_ session: ClaudeSession) {
        debugLog("[ClaudeCode] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[ClaudeCode]   - Already watching")
            return
        }

        var jsonlFile: URL?

        if let projectKey = session.projectKey {
            debugLog("[ClaudeCode]   - Project key: \(projectKey)")
            let directPath = projectsDir.appendingPathComponent(projectKey)

            // For terminal sessions, use the specific session file
            if let terminalId = session.terminalSessionId {
                let specificFile = directPath.appendingPathComponent("\(terminalId).jsonl")
                if FileManager.default.fileExists(atPath: specificFile.path) {
                    jsonlFile = specificFile
                    debugLog("[ClaudeCode]   - Found terminal session file: \(terminalId).jsonl")
                }
            } else if let file = findActiveSessionFiles(in: directPath).first {
                jsonlFile = file
                debugLog("[ClaudeCode]   - Found via direct match: \(directPath.path)")
            }
        }

        guard let jsonlFile = jsonlFile else {
            debugLog("[ClaudeCode]   - No JSONL file found!")
            return
        }

        debugLog("[ClaudeCode]   - Found JSONL: \(jsonlFile.lastPathComponent)")

        var sessionState = ClaudeCodeState()
        sessionState.cwd = session.workspacePath ?? ""
        sessionState.origin = origin(of: jsonlFile)
        sessionState.isChat = SessionStanding.isChat(jsonlFile, of: .claude)
        sessionState.putAwayAt = BillWithdrawals.shared.putAwayAt("claude:\(jsonlFile.deletingPathExtension().lastPathComponent)")
        sessionStates[session.id] = sessionState

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            sessionJSONLPaths[session.id] = jsonlFile.path
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id,
                                        atWork: reading.live?[jsonlFile.deletingPathExtension().lastPathComponent]?.isIdle == false)
            if sessionStates[session.id]?.title == nil {
                sessionStates[session.id]?.title = Self.latestTitle(in: jsonlFile)
            }
            findStarter(of: jsonlFile)
        } catch {
            return
        }

        let fd = open(jsonlFile.path, O_EVTONLY)
        guard fd >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend],
            queue: .main
        )

        source.setEventHandler { [weak self] in
            self?.readNewSessionDataForSession(sessionId: session.id)
        }

        source.setCancelHandler {
            close(fd)
        }

        source.resume()
        sessionWatchers[session.id] = source
        readNewSessionDataForSession(sessionId: session.id)
    }

    private func stopWatchingSession(id sessionId: String) {
        debugLog("[ClaudeCode] [\(Date())] stopWatchingSession: \(sessionId.prefix(8))...")
        sessionWatchers[sessionId]?.cancel()
        sessionWatchers.removeValue(forKey: sessionId)
        sessionFileHandles[sessionId]?.closeFile()
        sessionFileHandles.removeValue(forKey: sessionId)
        sessionReadPositions.removeValue(forKey: sessionId)
        sessionLineBuffers.removeValue(forKey: sessionId)
        sessionJSONLPaths.removeValue(forKey: sessionId)
        completedQuestionHookIDs.removeValue(forKey: sessionId)
        completedTurnMessageIDs.removeValue(forKey: sessionId)
        planLooks.remove(sessionId)
        sessionStates.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        sessionsNeedingPermission.removeAll { $0.id == sessionId }
    }

    /// `atWork`: its process says it is in the middle of a turn, or waits on the user in one.
    private func loadRecentHistoryForSession(from file: URL, sessionId: String, atWork: Bool = false) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = sessionReadPositions[sessionId] ?? handle.seekToEndOfFile()
        // The last 50 KB hold the latest turns. A session a program ran can end with a prompt
        // snapshot of about 160 KB on one line after its last reply: then read back up to 1 MB,
        // or its 没收尾 and its summary go unread and the list lets it go after half an hour
        // (3 of 7 such sessions in three days, 2026-12-14). In the middle of a turn up to 5.7 MB of
        // its own records follow a message (1,115 transcripts, 2026-12-24).
        var buffer = JSONLLineBuffer()
        var lines: [String] = []
        var last: Int?
        for window: UInt64 in [50 * 1024, 1024 * 1024, 8 * 1024 * 1024] {
            let startPosition = fileSize > window ? fileSize - window : 0
            handle.seek(toFileOffset: startPosition)
            guard var data = try? handle.read(upToCount: Int(fileSize - startPosition)) else { return }
            if startPosition > 0, let newline = data.firstIndex(of: 0x0A) {
                data.removeSubrange(...newline)
            }
            buffer = JSONLLineBuffer()
            lines = buffer.append(data)
            last = lines.lastIndex { line in
                var line = line
                return line.withUTF8 { ClaudeCodeState.speaksOfTurn(UnsafeRawBufferPointer($0)) }
            }
            if startPosition == 0 || last != nil { break }
        }
        // The last 50 up to the last message, and what the app wrote after it: up to 101 lines of
        // its own records (2026-12-21).
        let linesToProcess = lines[max(0, (last.map { $0 + 1 } ?? lines.count) - 50)...]
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        // Restore the latest state while the transcript is recent, or its process still has it: a
        // question can stay open for hours, a command run for ten minutes.
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let lastActivity = sessionStates[sessionId]?.lastUpdateTime
        let isLive = atWork || modified.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
            && lastActivity.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
        if var sessionState = sessionStates[sessionId] {
            if !isLive {
                sessionState.activeTools.removeAll()
                // A next-step box waits for the user however long it takes.
                sessionState.inputRequests.removeAll { !$0.isWrapUp }
                sessionState.showStagedWrapUp()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            } else if sessionState.turnStartTime != nil {
                sessionState.turnStartTime = lastActivity
            }
            sessionStates[sessionId] = sessionState

            // Also sync to main state if this is the selected session
            if selectedSession?.id == sessionId {
                state = sessionState
            }
        }
        updateSessionsNeedingPermission()

        // Start idle timer to ensure UI updates
        resetIdleTimer()
    }

    private func readNewSessionDataForSession(sessionId: String) {
        guard let handle = sessionFileHandles[sessionId],
              let lastPosition = sessionReadPositions[sessionId] else { return }

        handle.seek(toFileOffset: lastPosition)
        let newData = handle.readDataToEndOfFile()
        sessionReadPositions[sessionId] = handle.offsetInFile

        guard !newData.isEmpty else { return }
        let lines = sessionLineBuffers[sessionId, default: JSONLLineBuffer()].append(newData)
        for line in lines {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        // Watched before its first prompt was written: who started it comes with the lines that
        // bring that prompt, or a program's finished session would be kept as long as the user's own (2026-12-14).
        if let path = sessionJSONLPaths[sessionId], sessionStates[sessionId]?.origin == nil,
           let origin = lines.lazy.compactMap({ ClaudeOrigin.read(line: Data($0.utf8)) }).first {
            originByFile[path] = origin
            sessionStates[sessionId]?.origin = origin
            findStarter(of: URL(fileURLWithPath: path))
            syncStateIfSelected(sessionId)
        }

        resetIdleTimer()
    }

    /// `state` mirrors `sessionStates[id]` for the selected session — always a full
    /// struct copy, never a field-by-field sync, so the two can't drift apart.
    private func syncStateIfSelected(_ sessionId: String) {
        guard selectedSession?.id == sessionId, let sessionState = sessionStates[sessionId] else { return }
        state = sessionState
    }

    private func resetIdleTimer(after delay: TimeInterval? = nil) {
        idleCheckTimer?.invalidate()
        idleCheckTimer = Timer.scheduledTimer(withTimeInterval: delay ?? idleCheckDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.markAllSessionsIdle()
            }
        }
    }

    /// Whether the process that has the session says it is at work: in a turn, or an agent of one still is.
    private func isAtWork(_ sessionId: String) -> Bool {
        guard let path = sessionJSONLPaths[sessionId] else { return false }
        return reading.live?[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]?.isIdle == false
    }

    private func markAllSessionsIdle() {
        let now = Date()
        var nextCheck: TimeInterval?
        // With nothing at work any more, this look ends the grace period (`hasAnySessionActivity`).
        if !sessionStates.values.contains(where: { $0.standing != .done }) { objectWillChange.send() }
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId] else { continue }
            // A remote session has no JSONL to reveal an Esc-interrupted turn (which sends
            // neither PostToolUse nor Stop), so its tools and prompts time out too.
            guard !sessionState.isAwaitingInput else { continue }
            let isRemote = sessionState.entrypoint == .ssh
            guard isRemote || (!sessionState.needsPermission && sessionState.activeTools.isEmpty),
                  sessionState.standing != .done else { continue }
            let lastActivity = sessionState.lastUpdateTime ?? sessionState.turnStartTime ?? .distantPast
            let remaining = turnSafetyTimeout - now.timeIntervalSince(lastActivity)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            // Thinking for longer than that, its process says it is at work: it read as finished
            // until its next line. The registry ends it (`clearEndedSessions`).
            if !isRemote, isAtWork(sessionId) {
                nextCheck = min(nextCheck ?? turnSafetyTimeout, turnSafetyTimeout)
                continue
            }
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
            sessionState.showStagedWrapUp()
            if isRemote {
                sessionState.activeTools.removeAll()
                sessionState.inputRequests.removeAll()
                sessionState.needsPermission = false
            }
            sessionStates[sessionId] = sessionState
        }
        updateSessionsNeedingPermission()
        if let selectedId = selectedSession?.id { syncStateIfSelected(selectedId) }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    nonisolated private static func sessionTitle(in json: [String: Any]) -> String? {
        switch json["type"] as? String {
        case "custom-title": json["customTitle"] as? String
        case "ai-title": json["aiTitle"] as? String
        default: nil
        }
    }

    /// The folder a conversation was moved to, from the line that says so.
    nonisolated static func movedTo(_ json: [String: Any]) -> String? {
        guard json["type"] as? String == "relocated", let folder = json["relocatedCwd"] as? String, !folder.isEmpty else { return nil }
        return folder
    }

    /// The newest title line, read backwards from the end. Claude appends it again every
    /// few turns, so it is usually within the last few lines; gives up after 4 MB.
    nonisolated static func latestTitle(in file: URL) -> String? {
        JSONLTail.newest(in: file, holding: [#""type":"custom-title""#, #""type":"ai-title""#],
                         limit: 4 * 1024 * 1024, sessionTitle(in:))
    }

    private func parseJSONLLineForSession(_ line: String, sessionId: String) {
        guard let json = JSONLine.object(Data(line.utf8)) else { return }
        // Not a transcript event: the whole outgoing prompt, earlier tool_use blocks included,
        // with no timestamp. Parsing it re-added finished tools as running after the turn ended.
        guard json["type"] as? String != "api-request-blob" else { return }
        // Compaction replays a summary and metadata under the user role, not a reply.
        if json["type"] as? String == "user",
           json["isCompactSummary"] as? Bool == true || json["isMeta"] as? Bool == true,
           (json["message"] as? [String: Any])?["content"] is String {
            takeNote(json, sessionId: sessionId)
            return
        }
        // The conversation went on in another process and transcript (a session sent to the
        // background). This one is over whatever its last line said, and the process that
        // parked it stays `busy` in the registry for good, so nothing else would end it.
        if json["type"] as? String == "continued-in" {
            endContinuedSession(sessionId)
            return
        }
        // Moved to another folder: said again every few lines, with no time of its own.
        if let folder = Self.movedTo(json) {
            if let file = sessionJSONLPaths[sessionId] { cwdByFile[file] = folder }
            sessionStates[sessionId]?.cwd = folder
            return
        }
        if let title = Self.sessionTitle(in: json) {
            if sessionStates[sessionId]?.title != title {
                sessionStates[sessionId]?.title = title
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let lineDate = (json["timestamp"] as? String).flatMap(JSONLDate.parse) ?? (isLoadingHistory ? .distantPast : Date())
        let isStale = (!isLoadingHistory && Date().timeIntervalSince(lineDate) > staleLineAfter)
            || lineDate < (sessionStates[sessionId]?.lastUpdateTime ?? .distantPast)
        if isStale {
            // Replayed history can update the preview, but must not change a live turn.
            if let message = json["message"] as? [String: Any], var sessionState = sessionStates[sessionId] {
                if !ClaudeCodeState.isPlaceholder(json) {
                    captureConversation(from: message, isMeta: json["isMeta"] as? Bool == true, into: &sessionState)
                }
                // Tools that ran side by side: the first result is written after a later line. Passed
                // over, its tool stayed on the row for the rest of the turn (12 in 45 days).
                for case let result in message["content"] as? [[String: Any]] ?? [] where result["type"] as? String == "tool_result" {
                    if let id = result["tool_use_id"] as? String { sessionState.finishTool(id, at: lineDate) }
                }
                // A new one read late (the Mac slept just then) still says how its turn ended.
                if lineDate >= sessionState.lastUpdateTime ?? .distantPast { sessionState.noteEnd(json, at: lineDate) }
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        // Compacted (auto or /compact): the context is what is left, until the next message's
        // usage says more. Before, the bar kept the old size until then, which after a manual
        // /compact meant until the user next wrote (user, 2026-11-13).
        if json["type"] as? String == "system", json["subtype"] as? String == "compact_boundary",
           let post = (json["compactMetadata"] as? [String: Any])?["postTokens"] as? Int,
           var sessionState = sessionStates[sessionId] {
            sessionState.tokenUsage.inputTokens = post
            sessionState.tokenUsage.cacheReadInputTokens = 0
            sessionState.tokenUsage.cacheCreationInputTokens = 0
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        if let entrypoint = json["entrypoint"] as? String, var sessionState = sessionStates[sessionId] {
            sessionState.entrypoint = ClaudeEntrypoint(raw: entrypoint)
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }

        // A message typed while the turn is still running lands as a queued_command
        // attachment, not a user line; it answers the box all the same.
        if json["type"] as? String == "attachment",
           let attachment = json["attachment"] as? [String: Any],
           attachment["type"] as? String == "queued_command",
           (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
           var sessionState = sessionStates[sessionId],
           sessionState.inputRequests.contains(where: \.isWrapUp) || sessionState.stagedWrapUp != nil {
            sessionState.leaveLastTurn()
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }

        // TaskCreate's result carries the id that later TaskUpdates refer to.
        if let task = (json["toolUseResult"] as? [String: Any])?["task"] as? [String: Any],
           let taskId = task["id"] as? String,
           let toolUseId = ((json["message"] as? [String: Any])?["content"] as? [[String: Any]])?
               .first(where: { $0["type"] as? String == "tool_result" })?["tool_use_id"] as? String,
           var sessionState = sessionStates[sessionId],
           let index = sessionState.todos.firstIndex(where: { $0.createdBy == toolUseId }) {
            sessionState.todos[index].taskId = taskId
            sessionStates[sessionId] = sessionState
        }

        if let message = json["message"] as? [String: Any] {
            sessionStates[sessionId]?.noteEnd(json, at: lineDate)
            let isTaskNote = json["queueTranscriptOnly"] as? Bool == true
            let isCommand = ClaudeCodeState.isCommand(json)
            if ClaudeCodeState.isPlaceholder(json), var state = sessionStates[sessionId] {
                // The turn before it is over, and nothing was said: the last reply is still the last.
                state.isThinking = false
                state.turnStartTime = nil
                state.lastUpdateTime = lineDate
                state.showStagedWrapUp()
                sessionStates[sessionId] = state
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            } else {
                parseMessageForSession(message, sessionId: sessionId, lineDate: lineDate,
                                       isMeta: json["isMeta"] as? Bool == true || isTaskNote, isCommand: isCommand)
            }
            if !isCommand { sessionStates[sessionId]?.endsOnTaskNote = isTaskNote }
        }
    }

    /// A note in the user's name says nothing of theirs, but Claude can be at work from it on, a
    /// minute before its first line: from another conversation's message, or sent back by a Stop hook
    /// to the turn that had just ended.
    private func takeNote(_ note: [String: Any], sessionId: String) {
        guard note["isCompactSummary"] as? Bool != true, var sessionState = sessionStates[sessionId] else { return }
        let isSentOn = ClaudeCodeState.isSentOn(note)
        if isSentOn { sessionState.closingMessage = nil }
        if isSentOn || note["turnOrigin"] != nil, let date = (note["timestamp"] as? String).flatMap(JSONLDate.parse),
           date >= sessionState.lastUpdateTime ?? .distantPast,
           isLoadingHistoryBySession[sessionId] == true || Date().timeIntervalSince(date) <= staleLineAfter {
            sessionState.isThinking = true
            sessionState.turnStartTime = sessionState.turnStartTime ?? date
            sessionState.lastUpdateTime = date
            sessionState.endsOnTaskNote = false
        }
        guard sessionState != sessionStates[sessionId] else { return }
        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    /// Capture conversation text (user prompts + assistant responses) into session state.
    private func captureConversation(from message: [String: Any], isMeta: Bool, into sessionState: inout ClaudeCodeState) {
        let role = message["role"] as? String

        // The user's own words: a plain string, or the text parts beside a picture, one in four of
        // them (2026-12-24). A tool's result comes in parts too, and so do Claude Code's own notes.
        if role == "user" {
            let parts = message["content"] as? [[String: Any]] ?? []
            guard !isMeta, !parts.contains(where: { $0["type"] as? String == "tool_result" }) else { return }
            let texts = parts.compactMap { $0["text"] as? String } + [message["content"] as? String].compactMap { $0 }
            var prompt = texts.compactMap(displayableUserPrompt).joined(separator: "\n")
            // A picture alone answers what was asked as well.
            if prompt.isEmpty, parts.contains(where: { $0["type"] as? String == "image" }) {
                prompt = L("(첨부)", "(attachment)", "（附件）")
            }
            if !prompt.isEmpty {
                appendConversationMessage(ClaudeMessage(role: .user, text: prompt), into: &sessionState)
            }
            return
        }

        // Assistant response: join all "text" content blocks into one message.
        if role == "assistant", let content = message["content"] as? [[String: Any]] {
            var parts: [String] = []
            for item in content {
                guard (item["type"] as? String) == "text",
                      let text = item["text"] as? String else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
            let joined = parts.joined(separator: "\n")
            if !joined.isEmpty {
                appendConversationMessage(ClaudeMessage(role: .assistant, text: joined), into: &sessionState)
            }
        }
    }

    /// Returns a cleaned user prompt, or nil for command/system wrappers that shouldn't show.
    private func displayableUserPrompt(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        // Opening with the part of a reply they answer ("<!-- reply 1 -->"), or with what they pasted.
        if t.hasPrefix("<!--") || t.hasPrefix("<pasted_content") { return ClaudeOrigin.firstLine(of: t) ?? t }
        if t.hasPrefix("<") { return nil }          // system-reminder / command tags
        if t.hasPrefix("Caveat:") { return nil }
        if t.hasPrefix(ClaudeCodeState.interruptionMark) { return nil }
        return t
    }

    private func appendConversationMessage(_ message: ClaudeMessage, into sessionState: inout ClaudeCodeState) {
        // Dedup consecutive identical entries (same role + text)
        if let last = sessionState.recentMessages.last,
           last.role == message.role, last.text == message.text {
            return
        }
        sessionState.recentMessages.append(message)
        let maxMessages = 30
        if sessionState.recentMessages.count > maxMessages {
            sessionState.recentMessages.removeFirst(sessionState.recentMessages.count - maxMessages)
        }
    }

    /// `isCommand`: typed at Claude Code itself, not at Claude (`ClaudeCodeState.isCommand`).
    private func parseMessageForSession(_ message: [String: Any], sessionId: String, lineDate: Date? = nil,
                                        isMeta: Bool = false, isCommand: Bool = false) {
        guard var sessionState = sessionStates[sessionId] else { return }
        let content = message["content"] as? [[String: Any]] ?? []
        // An error in place of a reply comes in Claude's name as well: of no model, with nothing used.
        let isClaudes = message["role"] as? String == "assistant" && message["model"] as? String != "<synthetic>"

        if isClaudes, let model = message["model"] as? String {
            sessionState.model = model
        }
        // Another turn has begun, whoever started it (another conversation, a task's note, the app by
        // itself): what the last one asked has been passed over, and the Claude app has put its own box
        // away (16 turns ended with an earlier one's box still up in 45 days, 2026-12-25). Sent back by
        // a Stop hook it goes on with the same turn (`takeNote`).
        if isClaudes, message["id"] as? String != sessionState.closingMessage {
            if sessionState.closingMessage != nil { sessionState.leaveLastTurn() }
            // Once it says or does something. One that stays silent leaves the finish held back the last word.
            if content.contains(where: { ["text", "tool_use"].contains($0["type"] as? String) }) { sessionState.heldTurn = nil }
        }

        if let role = message["role"] as? String {
            if role == "user" || role == "assistant" {
                sessionState.inputRequests.removeAll { ClaudeInputRequest.isNotification($0.id) }
                // /model or /effort begins no turn: typed after one, it read 工作中 for up to five
                // minutes (60 times in 45 days, 2026-12-25).
                if sessionState.turnStartTime != nil || !isCommand {
                    // Activity is dated by the line itself, so a replayed old line can't extend
                    // the idle timeout, and it never starts a turn.
                    sessionState.lastUpdateTime = lineDate ?? Date()
                    sessionState.isThinking = true
                    if sessionState.turnStartTime == nil { sessionState.turnStartTime = lineDate ?? Date() }
                }
            }
        }

        for item in content {
            if let type = item["type"] as? String {
                switch type {
                case "thinking":
                    sessionState.isThinking = true

                case "text":
                    // Text and thinking can both continue after a tool result.
                    if message["role"] as? String == "user", let text = item["text"] as? String,
                       text.hasPrefix(ClaudeCodeState.interruptionMark) {
                        debugLog("[ClaudeCode] Detected user interruption for session \(sessionId.prefix(8))...")
                        sessionState.isThinking = false
                        sessionState.activeTools.removeAll()
                        sessionState.inputRequests.removeAll()
                        sessionState.stagedWrapUp = nil
                        sessionState.turnStartTime = nil
                    }

                case "tool_use":
                    // Tool use means thinking is done, now acting
                    sessionState.isThinking = false
                    if sessionState.isChat { sessionState.isChat = false }

                    if let toolId = item["id"] as? String,
                       let toolName = item["name"] as? String {
                        if toolName == questionToolName,
                           completedQuestionHookIDs[sessionId]?.contains(toolId) == true { continue }

                        var toolDescription: String?

                        if let input = item["input"] as? [String: Any] {
                            toolDescription = input["description"] as? String
                        }

                        // TodoWrite sends the whole list; TaskCreate and TaskUpdate change one task.
                        if let input = item["input"] as? [String: Any] {
                            sessionState.todos.apply(toolName, toolId: toolId, input: input)
                        }

                        var tool = ClaudeToolExecution(
                            id: toolId,
                            toolName: toolName,
                            argument: ClaudeToolExecution.argument(from: item["input"]),
                            // The line's own time: a fast Bash's tool_use and result often land in one read.
                            startTime: lineDate ?? Date()
                        )
                        tool.description = toolDescription
                        tool.change = ToolChange.claude(toolName: toolName, input: item["input"])

                        // Shown from the turn's end until the user's next message, even
                        // when loaded from history.
                        if toolName == wrapUpToolName {
                            // A newer box, even one with no question, retires the older one.
                            sessionState.inputRequests.removeAll { $0.isWrapUp && $0.id != toolId }
                            sessionState.stagedWrapUp = nil
                            sessionState.recap = (item["input"] as? [String: Any])?["recap"] as? String
                            if !dismissedInputRequestIDs.contains(toolId),
                               !sessionState.inputRequests.contains(where: { $0.id == toolId }) {
                                sessionState.stagedWrapUp = ClaudeInputRequest.wrapUp(id: toolId, input: item["input"]).map(marked)
                            }
                        }

                        if !sessionState.activeTools.contains(where: { $0.id == toolId }) {
                            debugLog("[ClaudeCode] Tool started: \(toolName) (id: \(toolId.prefix(8))...) desc: \(toolDescription ?? "-")")
                            sessionState.activeTools.append(tool)
                            if toolName == questionToolName, !dismissedInputRequestIDs.contains(toolId) {
                                sessionState.inputRequests.append(marked(ClaudeInputRequest(id: toolId, input: item["input"])))
                            }
                        }
                    }
                default:
                    break
                }
            }
        }

        // Parse usage for token tracking
        if isClaudes, let usage = message["usage"] as? [String: Any] {
            sessionState.tokenUsage.inputTokens = usage["input_tokens"] as? Int ?? sessionState.tokenUsage.inputTokens
            sessionState.tokenUsage.cacheReadInputTokens = usage["cache_read_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheReadInputTokens
            sessionState.tokenUsage.cacheCreationInputTokens = usage["cache_creation_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheCreationInputTokens
        }

        // The user wrote (or pressed a box button, which sends its message): the box is answered. Not
        // with a command to Claude Code (/model), which says nothing to Claude; a skill does, and Claude's
        // first message then retires the box.
        if message["role"] as? String == "user", !isMeta, !isCommand, ClaudeCodeState.isSaid(message) {
            sessionState.leaveLastTurn()
            sessionState.heldTurn = nil
        }

        if message["role"] as? String == "user" {
            for item in content where item["type"] as? String == "tool_result" {
                guard let toolUseId = item["tool_use_id"] as? String else { continue }
                sessionState.finishTool(toolUseId, at: lineDate ?? Date())
                sessionState.isThinking = true
            }
        }

        // The final message is written as several lines (thinking, server tools, text), each
        // already carrying end_turn, seconds or minutes apart; its text line is the end. Ending
        // the turn on the thinking line folded the wings, and the text line's Done then threw
        // the surface back up at full size, untimed (user, 2026-11-13: 7 s apart in a trace).
        let hasAnswerText = content.contains { $0["type"] as? String == "text" }

        // Terminal stop reasons clear thinking + the turn marker authoritatively,
        // overriding any re-activation from the role/content branches above.
        if isClaudes, message["stop_reason"] as? String == "end_turn" { sessionState.closingMessage = message["id"] as? String }
        if let stopReason = message["stop_reason"] as? String,
           ["end_turn", "stop_sequence", "max_tokens"].contains(stopReason),
           stopReason != "end_turn" || hasAnswerText {
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            // The closing message is out: the app draws the next-step box now, and so does the
            // notch, unless it waits a moment for the hook that lights the box's buttons.
            if hasAnswerText, sessionState.stagedWrapUp != nil,
               isLoadingHistoryBySession[sessionId] == true || !holdsWrapUpForStopHook(sessionId) {
                sessionState.showStagedWrapUp()
            }
            if stopReason == "end_turn", TurnEnd.claude(message, at: Date()) != nil,
               isLoadingHistoryBySession[sessionId] != true,
               let messageId = message["id"] as? String,
               completedTurnMessageIDs[sessionId] != messageId {
                completedTurnMessageIDs[sessionId] = messageId
                let answer = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                let turn = CompletedTurn(sessionId: sessionId, answer: answer.joined(separator: "\n"),
                                         elapsed: turnStart.map { (lineDate ?? Date()).timeIntervalSince($0) },
                                         inChat: sessionState.isChat)
                // With subagents still at work this is not the end: the session stays working
                // and the turn that follows their results says Done. The turn is held, not
                // dropped, in case the process turns out to have stopped (a subagent that
                // was interrupted looks unfinished too); `refreshSubagents` settles it.
                sessionState.subagents = sessionJSONLPaths[sessionId]
                    .map { subagents(inTranscriptAt: $0, waitingOn: sessionState.activeTools) } ?? []
                if sessionState.subagents.isEmpty {
                    sessionState.heldTurn = nil
                    lastCompletedTurn = turn
                } else {
                    sessionState.heldTurn = turn
                }
            }
        }

        // Capture conversation text (user prompts + assistant responses)
        captureConversation(from: message, isMeta: isMeta, into: &sessionState)

        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)

        objectWillChange.send()
    }

    /// 等待授权 follows Claude Code's own word: on while the session has a permission prompt open,
    /// until someone answers it, there or anywhere. The card is gone after 30 seconds, and the
    /// request can wait for hours behind it with nothing else to say so (2026-12-21). The app's
    /// request for the screen isn't in that word, and goes by its tool (`screenRequests`).
    private func followPermissionPrompts(_ live: [String: LiveSessionRecord]) {
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard var state = sessionStates[sessionId] else { continue }
            let record = live[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]
            let asked = record.flatMap { record in
                record.waitsForApproval ? record.statusChangedAt : state.activeTools.lazy.compactMap(\.asksForScreenSince).first
            }
            let waits = asked ?? .distantPast > dismissedPermissions[sessionId] ?? .distantPast
            guard state.needsPermission != waits else { continue }
            state.needsPermission = waits
            sessionStates[sessionId] = state
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { updateSessionsNeedingPermission() }
    }

    /// Whether a permission hook's session has a prompt open that waits on the user, which takes
    /// two seconds to tell (`waitsForApproval`), counted from the hook: another prompt of the
    /// session may have been open for longer. The record has the prompt just before its hook
    /// arrives (2.1.352: 20 ms); where nobody is asked it goes on saying `busy`.
    func keepsAskingPermission(sessionId: String, toolName: String) async -> Bool {
        if ClaudeToolExecution.screenRequests.contains(toolName) {
            try? await Task.sleep(for: .seconds(2.2))
            return sessionStates[sessionId]?.activeTools.contains { $0.asksForScreenSince != nil } == true
        }
        guard let path = sessionJSONLPaths[sessionId] else { return false }
        let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let registryDir = registryDir
        return await Task.detached(priority: .userInitiated) {
            var wasAsking = false
            for look in 0..<20 {
                // nil: some record is being rewritten this moment, which says nothing of this one.
                if let live = Self.liveSessionRecords(in: registryDir) {
                    let asks = live[conversation]?.asksPermission == true
                    if !asks, wasAsking || look >= 3 { return false }
                    wasAsking = asks
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return wasAsking
        }.value
    }

    /// An answer or × on the 권한 드롭다운, the NEEDS YOU 카드's X: the mark goes, until the
    /// session opens another prompt.
    func dismissPermission(sessionId: String) {
        dismissedPermissions[sessionId] = Date()
        if var sessionState = sessionStates[sessionId], sessionState.needsPermission {
            sessionState.needsPermission = false
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }
        updateSessionsNeedingPermission()
    }

    /// Question hooks carry the body before Claude writes its delayed transcript.
    func handleLocalQuestionHook(json: [String: Any]) {
        guard sessionScanTimer != nil,
              json["tool_name"] as? String == questionToolName,
              let event = json["hook_event_name"] as? String,
              ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(event),
              let toolId = json["tool_use_id"] as? String,
              let transcriptPath = json["transcript_path"] as? String else { return }

        guard let sessionId = sessionId(forTranscript: transcriptPath) else { return }

        if event == "PreToolUse" {
            guard completedQuestionHookIDs[sessionId]?.contains(toolId) != true else { return }
            parseMessageForSession(["role": "assistant", "content": [[
                "type": "tool_use", "id": toolId, "name": questionToolName,
                "input": json["tool_input"] ?? [:]
            ]]], sessionId: sessionId)
        } else {
            completedQuestionHookIDs[sessionId, default: []].insert(toolId)
            parseMessageForSession(["role": "user", "content": [[
                "type": "tool_result", "tool_use_id": toolId
            ]]], sessionId: sessionId)
        }
        updateSessionsNeedingPermission()
        resetIdleTimer()
    }

    /// Handles a `Notification` hook event POSTed by Claude Code (`ClaudeNotificationHooks`
    /// puts the hook in `~/.claude/settings.json`) — a deterministic signal that Claude is waiting on the user, instead of
    /// the fragile fallback heuristic of inferring it from tool_use/tool_result timing.
    func handleNotificationHook(transcriptPath: String, notificationType: String) {
        debugLog("[ClaudeCode] [\(Date())] Notification hook received: \(notificationType) for \(transcriptPath)")
        // `idle_prompt` is deliberately NOT here: Claude Code emits it ("Claude is waiting
        // for your input") merely because the prompt sat idle past its threshold, so any
        // finished session the user hasn't replied to yet would falsely light up as a
        // permission request and pop the notch dropdown.
        guard Self.attentionNotificationTypes.contains(notificationType) else { return }
        guard let sessionId = sessionId(forTranscript: transcriptPath),
              var sessionState = sessionStates[sessionId] else {
            debugLog("[ClaudeCode] Notification hook: no matching watched session for \(transcriptPath)")
            return
        }

        guard !sessionState.isAwaitingInput else { return }

        // Only when to look: a delayed one must not bring back what was answered or closed
        // meanwhile. Whether a prompt is open is the registry's to say (`followPermissionPrompts`).
        guard notificationType != "permission_prompt" else { return scan(within: 0) }
        let id = sessionState.activeTools.first?.id ?? ClaudeInputRequest.notificationID
        guard !sessionState.inputRequests.contains(where: { $0.id == id }) else { return }
        sessionState.inputRequests.append(marked(ClaudeInputRequest(id: id, input: nil)))
        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    private static let attentionNotificationTypes: Set<String> = [
        "permission_prompt",       // tool permission dialog
        "elicitation_dialog",      // MCP elicitation ("Claude Code needs your input")
        "elicitation_url_dialog",
        "agent_needs_input"        // background agent blocked on input
    ]

    // MARK: - Ended Sessions

    /// Clears the working/waiting state of local sessions whose turn is over although the
    /// transcript never said so: Claude Code reports itself idle (a turn ended by an API
    /// error, e.g. while offline, writes no line), or its process has exited (a transcript
    /// closed mid-tool or mid-question never gets its tool_result). Tools and questions are
    /// exempt from the silence timeout, and a plain turn would otherwise read as working for
    /// the full five minutes of it.
    private func clearEndedSessions(_ live: [String: LiveSessionRecord]) {
        let now = Date()
        let candidates = sessionStates.compactMap { id, state -> (id: String, file: URL, conversationId: String)? in
            guard state.standing != .done || state.nextStep != nil,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace,
                  let file = sessionJSONLPaths[id].map(URL.init(fileURLWithPath:)) else { return nil }
            return (id, file, file.deletingPathExtension().lastPathComponent)
        }
        var changed = false
        for candidate in candidates {
            guard var state = sessionStates[candidate.id] else { continue }
            let lastActivity = state.lastUpdateTime ?? .distantPast
            let record = live[candidate.conversationId]
            if let record {
                // Busy (running or retrying) and waiting (a permission prompt or question is
                // open) are real; only an idle state entered after our last activity ends it.
                // Idle since before a background task's note, the note started no turn.
                guard record.isIdle, let changedAt = record.statusChangedAt,
                      state.endsOnTaskNote || changedAt >= lastActivity.addingTimeInterval(-1) else { continue }
            } else {
                guard now.timeIntervalSince(lastActivity) > endedSessionGrace,
                      registers(candidate.file, state) else { continue }
            }
            // A next-step box outlives idle; only an exit drops it. In the Claude app that is one the
            // notch saw: what was asked before it launched still waits for the user.
            let dropsBox = record == nil && (lastSeenLive[candidate.conversationId] != nil || state.entrypoint == .terminal)
            if !dropsBox {
                // The turn is over, even if its last message had no text to mark the end.
                if state.stagedWrapUp != nil {
                    state.showStagedWrapUp()
                    state.ended = TurnEnd(at: lastActivity)
                    state.unsettled = nil
                    sessionStates[candidate.id] = state
                    syncStateIfSelected(candidate.id)
                    changed = true
                }
                // This is exactly how a session waits on its next-step box: nothing to clear.
                if !state.isActive, !state.needsPermission,
                   state.inputRequests.allSatisfy(\.isWrapUp) { continue }
            }
            debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... \(record == nil ? "has no live process" : "reports idle"); clearing its working state")
            state.activeTools.removeAll()
            // An idle or exited process runs no subagent. A workflow's go on after its turn.
            state.subagents.removeAll { record == nil || !$0.inWorkflow }
            state.inputRequests.removeAll { dropsBox || !$0.isWrapUp }
            if dropsBox { state.stagedWrapUp = nil }
            state.isThinking = false
            state.turnStartTime = nil
            state.needsPermission = false
            guard state != sessionStates[candidate.id] else { continue }
            sessionStates[candidate.id] = state
            syncStateIfSelected(candidate.id)
            changed = true
        }
        if changed { updateSessionsNeedingPermission() }
    }

    /// Whether the notch saw the process of a conversation go and none has it now: the box it left is
    /// dropped (`clearEndedSessions`), here and in the brief.
    func sawExit(of conversation: String) -> Bool {
        lastSeenLive[conversation] != nil && reading.live.map { $0[conversation] == nil } == true
    }

    /// Whether a missing registry record proves that no process has the conversation: one seen live
    /// before (this also covers /clear and /resume moving the process to a new id), a CLI session
    /// or the desktop app's. Other hosts might not register at all.
    private func registers(_ file: URL, _ state: ClaudeCodeState) -> Bool {
        lastSeenLive[file.deletingPathExtension().lastPathComponent] != nil
            || [.terminal, .desktop].contains(state.entrypoint) && !ClaudeOrigin.isElsewhere(file)
    }

    /// How a turn ended that no line ended. An error was its last word once the session stands
    /// still: idle since, or its process gone; most go on by themselves, half of them within
    /// seconds (61 of 73 in 45 days, 2026-12-21). It broke off when the process that ran it is
    /// gone, none has the conversation now or only a later one, and nobody has taken it up since.
    /// All 12 in 45 days were cut by the Claude app going down: quit, updated, or with the Mac.
    /// Silence says nothing: 181 turns that ended well had been quiet for over 5 minutes (2026-12-24).
    private func settleEnds(_ live: [String: LiveSessionRecord]) {
        let now = Date()
        for (id, state) in sessionStates {
            guard let end = state.unsettled, let file = sessionJSONLPaths[id].map(URL.init(fileURLWithPath:)) else { continue }
            let conversation = file.deletingPathExtension().lastPathComponent
            var settled: TurnEnd? = end
            if let record = live[conversation] {
                guard now.timeIntervalSince(end.at) > idleStatusGrace, record.isIdle, let changedAt = record.statusChangedAt,
                      changedAt >= end.at.addingTimeInterval(-1) else { continue }
                if end.brokeOff {
                    if let started = record.startedAt, started > end.at {
                        guard now.timeIntervalSince(changedAt) > TurnEnd.takenUpWithin else { continue }
                        settled = .brokenOff(at: end.at, by: started)
                    } else {
                        // What ran it stands idle: over, only without a word.
                        settled = nil
                    }
                }
            } else if end.failed {
                guard now.timeIntervalSince(end.at) > endedSessionGrace else { continue }
            } else {
                let gone = lastSeenLive[conversation]
                guard now.timeIntervalSince(max(gone ?? launchedAt, end.at)) > TurnEnd.takenUpWithin else { continue }
                settled = registers(file, state) ? .brokenOff(at: end.at, by: gone ?? SessionAppResolver.macStarted) : nil
            }
            let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            if ClaudeOrigin.isCopied(end, from: state.origin, file: made) { settled = nil }
            sessionStates[id]?.unsettled = nil
            if let settled { sessionStates[id]?.ended = settled }
            syncStateIfSelected(id)
        }
    }

    /// Ends a session whose transcript closed with "continued-in" and keeps it off the list:
    /// its work now shows as the session it continued in.
    private func endContinuedSession(_ sessionId: String) {
        guard var state = sessionStates[sessionId] else { return }
        state.isThinking = false
        state.turnStartTime = nil
        state.activeTools.removeAll()
        state.subagents.removeAll()
        state.inputRequests.removeAll()
        state.stagedWrapUp = nil
        state.needsPermission = false
        state.unsettled = nil
        state.heldTurn = nil
        sessionStates[sessionId] = state
        if let path = sessionJSONLPaths[sessionId] {
            continuedTranscripts[path] = (try? URL(fileURLWithPath: path)
                .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        }
        syncStateIfSelected(sessionId)
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    /// A running Claude Code process as its registry record describes it.
    private struct LiveSessionRecord: Sendable {
        /// The process whose terminal shows the session: itself, or for a background job
        /// the terminal process that parked it and stays attached to it.
        var terminalPid: Int
        /// Not running a turn: `idle`, or `shell` (idle while the user's `!` command runs).
        /// The others are `busy` (running, including API retries) and `waiting` (a prompt is open).
        let isIdle: Bool
        /// `waiting`, on a permission prompt or a plan (not on a question).
        let asksPermission: Bool
        let statusChangedAt: Date?
        /// When this process took the conversation up.
        let startedAt: Date?
        /// The prompt has been open for two seconds: it waits on the user. The ones the Claude app
        /// answers by itself are gone within one.
        var waitsForApproval: Bool {
            asksPermission && Date().timeIntervalSince(statusChangedAt ?? .distantFuture) >= 2
        }
        /// Where the process runs, in a transcript line's `entrypoint` values; nil when unrecognised.
        let entrypoint: ClaudeEntrypoint?
        /// The Claude desktop app's id for the session, when that app started the process.
        let hostSessionId: String?
    }

    /// Conversation ids held by a running Claude Code process, from Claude Code's own registry
    /// (`~/.claude/sessions/<pid>.json`, rewritten on /clear and /resume and on every turn state
    /// change). nil when the registry doesn't exist or a live process's record can't be read;
    /// empty when no Claude Code process is running.
    nonisolated private static func liveSessionRecords(in registryDir: URL) -> [String: LiveSessionRecord]? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: registryDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        var live: [String: LiveSessionRecord] = [:]
        // A session sent to the background runs as a job (`jobId`) in a process without a
        // terminal; the terminal process it came from keeps `parkedJobId`.
        var jobs: [String: String] = [:]
        var parkedBy: [String: Int] = [:]
        for file in files where file.pathExtension == "json" {
            guard let filePid = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = record["pid"] as? Int else {
                // A live process's record caught mid-rewrite would read as a missing session:
                // judge on the next scan. A dead process's broken leftover never heals: skip it.
                if isProcessRunning(pid: filePid) { return nil }
                continue
            }
            guard let conversationId = record["sessionId"] as? String, isProcessRunning(pid: pid) else { continue }
            if let job = record["jobId"] as? String { jobs[conversationId] = job }
            if let job = record["parkedJobId"] as? String { parkedBy[job] = pid }
            let status = record["status"] as? String
            let entrypoint = (record["entrypoint"] as? String).map(ClaudeEntrypoint.init(raw:))
            live[conversationId] = LiveSessionRecord(
                terminalPid: pid,
                isIdle: status == "idle" || status == "shell",
                asksPermission: status == "waiting" && isApproval(record["waitingFor"] as? String ?? ""),
                statusChangedAt: (record["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
                startedAt: (record["startedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
                entrypoint: entrypoint == .unknown ? nil : entrypoint,
                hostSessionId: record["hostSessionId"] as? String
            )
        }
        for (conversationId, job) in jobs {
            if let terminal = parkedBy[job] { live[conversationId]?.terminalPid = terminal }
        }
        return live
    }

    /// `waitingFor` names an approval, or is "input needed" or "dialog open".
    nonisolated private static func isApproval(_ waitingFor: String) -> Bool {
        let words = waitingFor.lowercased()
        return words.contains("approv") || words.contains("permission") || words.contains("sandbox")
    }

    // MARK: - Remote (SSH) Sessions

    /// Each session's real context window, from its status line (`StatuslineBridge`).
    @Published private(set) var contextWindowSizes: [String: Int] = [:]

    func receiveStatusline(sessionId: String, contextWindowSize: Int, model: String?) {
        if let model {
            let key = ClaudeCompactWindow.base(model)
            if Self.windowByModel[key] != contextWindowSize {
                var known = Self.windowByModel
                known[key] = contextWindowSize
                UserDefaults.standard.set(known, forKey: Self.windowByModelKey)
            }
        }
        guard contextWindowSizes[sessionId] != contextWindowSize else { return }
        contextWindowSizes[sessionId] = contextWindowSize
    }

    /// The context window to measure a session against: what Claude Code compacts it by (its settings),
    /// or the model's whole window, whichever is less. That one its own status line says, else the
    /// last one that named the model (kept across launches; the Claude app runs no status line). 0
    /// when nothing says: guessed at 200k, sessions that compact at 400k were always about to.
    func contextWindow(for sessionId: String) -> Int {
        let model = sessionStates[sessionId]?.model ?? ""
        let whole = contextWindowSizes[sessionId] ?? Self.windowByModel[ClaudeCompactWindow.base(model)]
        return [whole, reading.compactWindow.tokens(for: model)].compactMap(\.self).min() ?? 0
    }

    /// How much of its window the session's last message used (the context bar's numbers). `limit` 0:
    /// not known.
    func contextUse(for sessionId: String) -> (used: Int, limit: Int)? {
        guard let usage = sessionStates[sessionId]?.tokenUsage else { return nil }
        // Same input-only sum Claude Code's own used_percentage uses.
        let used = usage.inputTokens + usage.cacheCreationInputTokens + usage.cacheReadInputTokens
        guard used > 0 else { return nil }
        return (used, contextWindow(for: sessionId))
    }

    private static let windowByModelKey = "claudeContextWindowByModel"
    private static var windowByModel: [String: Int] {
        UserDefaults.standard.dictionary(forKey: windowByModelKey) as? [String: Int] ?? [:]
    }

    /// 撤案 on the 다음 단계 드롭다운, 알림도 지우기 and the NEEDS YOU 카드's X: the request goes
    /// for good, across launches and in the brief too (`BillWithdrawals`).
    func withdrawInputRequest(id: String, undoable: Bool = false) {
        // A notification without a tool has no persistent id.
        guard !ClaudeInputRequest.isNotification(id),
              let session = availableSessions.first(where: {
                  sessionStates[$0.id]?.inputRequests.contains { $0.id == id } == true
              }) else {
            dismissInputRequest(id: id)
            return
        }
        BillWithdrawals.shared.withdraw(
            requestId: id, billId: "claude:\(conversationId(for: session) ?? session.id)",
            title: sessionStates[session.id]?.title ?? session.displayName, undoable: undoable)
    }

    /// `BillWithdrawals` marks a request withdrawn, or brings it back.
    func setInputRequest(id: String, withdrawn: Bool) {
        for (sessionId, var sessionState) in sessionStates {
            if sessionState.stagedWrapUp?.id == id { sessionState.stagedWrapUp?.withdrawn = withdrawn }
            for index in sessionState.inputRequests.indices where sessionState.inputRequests[index].id == id {
                sessionState.inputRequests[index].withdrawn = withdrawn
            }
            guard sessionState != sessionStates[sessionId] else { continue }
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }
    }

    /// `BillWithdrawals`: what a conversation asked up to `at` was put away; nil brings it back.
    func setPutAway(_ conversation: String, at: Date?) {
        for session in availableSessions where conversationId(for: session) == conversation {
            sessionStates[session.id]?.putAwayAt = at
            syncStateIfSelected(session.id)
        }
    }

    private func marked(_ request: ClaudeInputRequest) -> ClaudeInputRequest {
        var request = request
        request.withdrawn = BillWithdrawals.shared.hidesRequest(request.id)
        return request
    }

    /// Conversations 恢复 or 搜索会话 brought back: the next scan lists them however long they
    /// have been quiet, closed by hand or not, and they stay the keep time from then
    /// (`SessionRetention.broughtBack`).
    private var restoredConversations: Set<String> = []

    func relist(conversation: String) {
        SessionRetention.bringBack(conversation)
        restoredConversations.insert(conversation)
        scanForSessions()
    }

    /// Who started each transcript's conversation (`ClaudeOrigin`), read once: it never changes.
    private var originByFile: [String: ClaudeOrigin] = [:]
    /// Finished sessions a schedule, the 中台 or a program started that left after their half
    /// hour, with their last activity then. A session's state goes when it leaves the list, so
    /// the next scan took it for one not read yet and listed it again, the one after dropped it
    /// (a copy's count went 21, 35, 21, 2026-12-14). One comes back on new activity.
    private var automatedGone: [String: Date] = [:]
    /// Transcripts whose starter was looked for (`findStarter`), found or not.
    private var starterLookups: Set<String> = []

    private func origin(of file: URL) -> ClaudeOrigin? {
        if let known = originByFile[file.path] { return known }
        // A new transcript may not hold its first prompt yet: read again next time.
        let origin = ClaudeOrigin.read(file: file)
        if let origin { originByFile[file.path] = origin }
        return origin
    }

    /// Which session started this one, when another session or a program did: looked for off the
    /// main thread among the transcripts written since (`StartingSession`), once per transcript.
    private func findStarter(of file: URL) {
        guard let origin = originByFile[file.path], origin.hasStarter, origin.startedBy == nil,
              starterLookups.insert(file.path).inserted else { return }
        let sessionId = sessionJSONLPaths.first { $0.value == file.path }?.key
        let state = sessionId.flatMap { sessionStates[$0] }
        let marks = StartingSession.marks(cwd: state?.cwd ?? "", title: state?.title, prompt: origin.prompt)
        let born = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        let projectsDir = self.projectsDir
        Task { [weak self] in
            let name = await Task.detached(priority: .utility) { () -> String? in
                let files = StartingSession.transcripts(in: projectsDir, since: born.addingTimeInterval(-600))
                return StartingSession.find(marks: marks, born: born, in: files, own: file)
                    .flatMap(StartingSession.name(of:))
            }.value
            guard let self, let name else { return }
            self.originByFile[file.path]?.startedBy = name
            for (id, path) in self.sessionJSONLPaths where path == file.path {
                self.sessionStates[id]?.origin?.startedBy = name
                self.syncStateIfSelected(id)
            }
        }
    }

    /// Drops a request that has been answered or only acknowledged (nothing is saved). It can
    /// outlive its answer: the desktop app copies an SSH session's transcript here only when a
    /// turn ends, so the answer shows up minutes late.
    func dismissInputRequest(id: String) {
        if !ClaudeInputRequest.isNotification(id) { dismissedInputRequestIDs.insert(id) }
        for (sessionId, var sessionState) in sessionStates
        where sessionState.inputRequests.contains(where: { $0.id == id }) {
            sessionState.inputRequests.removeAll { $0.id == id }
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }
        objectWillChange.send()
    }

    /// Applies one Claude Code hook event forwarded from an SSH host by the hook script
    /// RemoteClaudeManager installs there. A remote session has no JSONL to tail, so its
    /// state is driven only by these events: prompt → tool start/end → stop.
    func handleRemoteHook(host: String, json: [String: Any]) {
        guard sessionScanTimer != nil,
              let conversationId = json["session_id"] as? String,
              let event = json["hook_event_name"] as? String else { return }
        debugLog("[ClaudeCode] Remote \(host) \(event) \(json["tool_name"] as? String ?? "") \(json["notification_type"] as? String ?? "") interrupt=\(json["is_interrupt"] as? Bool == true)")

        if event == "SessionEnd" {
            if let session = remoteSessions.removeValue(forKey: conversationId) {
                sessionStates.removeValue(forKey: session.id)
                scanForSessions()
                updateSessionsNeedingPermission()
            }
            return
        }

        // Keyed by conversation, so a `cd` inside the session doesn't fork a second row.
        let session = remoteSessions[conversationId] ?? ClaudeSession(
            pid: 0,
            workspaceFolders: ["\(json["cwd"] as? String ?? "")#\(conversationId)"],
            ideName: "SSH \(host)",
            remoteHost: host
        )
        var sessionState = sessionStates[session.id] ?? ClaudeCodeState()
        sessionState.cwd = json["cwd"] as? String ?? sessionState.cwd
        sessionState.entrypoint = .ssh

        let now = Date()
        // Any event after a prompt means the user answered it (a denied permission never
        // sends PostToolUse, so this can't wait for the tool's own end).
        if event != "Notification" {
            sessionState.inputRequests.removeAll { ClaudeInputRequest.isNotification($0.id) }
            sessionState.needsPermission = false
        }

        switch event {
        case "UserPromptSubmit":
            sessionState.activeTools.removeAll()
            sessionState.inputRequests.removeAll()
            sessionState.isThinking = true
            sessionState.turnStartTime = now
            sessionState.ended = nil
            if let prompt = json["prompt"] as? String, let text = displayableUserPrompt(prompt) {
                appendConversationMessage(ClaudeMessage(role: .user, text: text), into: &sessionState)
            }
        case "PreToolUse":
            let toolName = json["tool_name"] as? String ?? "Tool"
            var tool = ClaudeToolExecution(
                id: json["tool_use_id"] as? String ?? UUID().uuidString,
                toolName: toolName,
                argument: ClaudeToolExecution.argument(from: json["tool_input"]),
                startTime: now
            )
            tool.description = (json["tool_input"] as? [String: Any])?["description"] as? String
            tool.change = ToolChange.claude(toolName: toolName, input: json["tool_input"])
            sessionState.activeTools.append(tool)
            sessionState.isThinking = false
            if sessionState.turnStartTime == nil { sessionState.turnStartTime = now }
            sessionState.ended = nil
            if toolName == questionToolName, !dismissedInputRequestIDs.contains(tool.id) {
                sessionState.inputRequests.append(marked(ClaudeInputRequest(id: tool.id, input: json["tool_input"])))
            }
        case "PostToolUse", "PostToolUseFailure":
            let toolId = json["tool_use_id"] as? String
            let toolName = json["tool_name"] as? String
            if let tool = sessionState.activeTools.first(where: { toolId != nil ? $0.id == toolId : $0.toolName == toolName }) {
                sessionState.finishTool(tool.id, at: now)
            }
            // Not "thinking" yet: the wing keeps the finished tool for a few seconds as it does for
            // a local session, and the next tool takes its place. Saying thinking at once made a
            // run of Bash commands flicker Bash ↔ Thinking (user, 2026-11-12, a remote host). The turn
            // still counts as working (`turnStartTime`), and with no tool for 5 s the wing says
            // Thinking anyway.
            // Esc: the tool fails as interrupted and the turn ends there, with no Stop to say so.
            if event == "PostToolUseFailure", json["is_interrupt"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.inputRequests.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Resumed":
            // The host's registry record no longer says `waiting` (`handleRemoteRegistry`): the
            // question or approval was answered there, or cancelled with Esc, which no hook
            // reports. Straight to idle is the cancel: the turn is over too.
            sessionState.inputRequests.removeAll { !$0.isWrapUp }
            if json["idle"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Interrupted":
            // Esc, read from the host's transcript (`handleRemoteTranscript`); hooks have no
            // event for it.
            sessionState.activeTools.removeAll()
            sessionState.inputRequests.removeAll()
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
        case "Stop":
            sessionState.activeTools.removeAll()
            sessionState.inputRequests.removeAll()
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            // A turn rebuilt from a transcript's history (`handleRemoteTranscript`) ended before
            // this Mac was listening: no Done for it.
            if json["clangnotch_history"] as? Bool != true {
                sessionState.ended = TurnEnd(at: now)
                lastCompletedTurn = CompletedTurn(sessionId: session.id, answer: json["last_assistant_message"] as? String ?? "",
                                                  elapsed: turnStart.map { now.timeIntervalSince($0) })
            }
        case "Notification":
            guard let type = json["notification_type"] as? String,
                  Self.attentionNotificationTypes.contains(type) else { return }
            // An approval on the host can't be given from this Mac: no mark for it (user, 2026-12-12).
            if sessionState.isAwaitingInput || type == "permission_prompt" { break }
            let id = sessionState.activeTools.first?.id ?? ClaudeInputRequest.notificationID
            if sessionState.inputRequests.contains(where: { $0.id == id }) { break }
            sessionState.inputRequests.append(marked(ClaudeInputRequest(id: id, input: nil)))
        default:
            return
        }

        sessionState.lastUpdateTime = now
        remoteSessions[conversationId] = session
        sessionStates[session.id] = sessionState
        if !availableSessions.contains(session) { scanForSessions() }
        syncStateIfSelected(session.id)
        updateSessionsNeedingPermission()
        objectWillChange.send()
        resetIdleTimer()
    }

    /// The end_turn message last announced, and the tools already started, per conversation
    /// read from a host's transcript: its lines repeat both.
    private var remoteTranscriptTurns: [String: String] = [:]
    private var remoteTranscriptTools: [String: Set<String>] = [:]

    /// New lines of a Claude Code transcript on an SSH host that can't take the hooks (Windows:
    /// `RemoteClaudeManager.read`), as the hook events `handleRemoteHook` is driven by: a
    /// prompt, each tool's start and end, an interruption, the end of the turn. What only a
    /// hook says is missing: an approval prompt.
    /// `skew` is this Mac's clock minus the host's. Lines older than two minutes (a resumed
    /// conversation replayed, an old tail) are skipped. `history` lines, what the file held
    /// when the connection opened, only rebuild where the session stands: a turn that ended
    /// before this Mac was listening is not announced as Done (a relaunch or 다시 연결 within
    /// two minutes of a Done dropped it a second time).
    func handleRemoteTranscript(host: String, file: String, lines: Data, skew: TimeInterval, history: Bool) {
        let fileConversation = file.hasSuffix(".jsonl") ? String(file.dropLast(6)) : file
        for line in lines.split(separator: 0x0A) {
            guard let json = JSONLine.object(Data(line)),
                  json["isSidechain"] as? Bool != true,
                  let type = json["type"] as? String, type == "user" || type == "assistant",
                  let message = json["message"] as? [String: Any],
                  let stamp = (json["timestamp"] as? String).flatMap(JSONLDate.parse),
                  Date().timeIntervalSince(stamp.addingTimeInterval(skew)) < 120 else { continue }
            let conversation = json["sessionId"] as? String ?? fileConversation
            // A Windows folder (C:\Users\…): slashes, so its last part reads as the name.
            let cwd = (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
            func send(_ event: String, _ fields: [String: Any] = [:]) {
                var hook = fields
                hook["session_id"] = conversation
                hook["cwd"] = cwd
                hook["hook_event_name"] = event
                // Read back in `handleRemoteHook`'s Stop.
                if history { hook["clangnotch_history"] = true }
                handleRemoteHook(host: host, json: hook)
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                + [message["content"] as? String].compactMap { $0 }

            if type == "user" {
                guard json["isMeta"] as? Bool != true else { continue }
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                for result in results {
                    send("PostToolUse", ["tool_use_id": result["tool_use_id"] as? String ?? ""])
                }
                if texts.contains(where: { $0.hasPrefix(ClaudeCodeState.interruptionMark) }) {
                    send("Interrupted")
                } else if results.isEmpty, let prompt = texts.first(where: { displayableUserPrompt($0) != nil }) {
                    remoteTranscriptTools[conversation] = nil
                    send("UserPromptSubmit", ["prompt": prompt])
                }
            } else {
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String,
                          remoteTranscriptTools[conversation, default: []].insert(id).inserted else { continue }
                    send("PreToolUse", ["tool_name": block["name"] as? String ?? "Tool", "tool_use_id": id,
                                        "tool_input": block["input"] ?? [String: Any]()])
                }
                if message["stop_reason"] as? String == "end_turn", !texts.isEmpty,
                   let id = message["id"] as? String, remoteTranscriptTurns[conversation] != id {
                    // The final message comes as several lines that all say end_turn; its text
                    // line is the end.
                    remoteTranscriptTurns[conversation] = id
                    send("Stop", ["last_assistant_message": texts.joined(separator: "\n")])
                }
            }
        }
    }

    /// What each registry record of a read host last said: its conversation, and what it waited
    /// on (nil when it didn't). Keyed by host and file name.
    private var remoteRegistry: [String: (conversation: String, waiting: String?)] = [:]

    /// A registry record (`~/.claude/sessions/<pid>.json`) of an SSH host, sent whole whenever
    /// it changes, by the follower of a host that is read and by the tunnel of a hooked one; nil content means the record is gone, and its
    /// process with it. Claude Code writes a question (AskUserQuestion) or a tool waiting for
    /// approval into the transcript only once it is answered (seen on Windows, 2026-11-12: a
    /// question sat open for minutes with nothing after the prompt in the file), so the record's
    /// `status: waiting` is the only sign of it: `waitingFor` is "input needed", "dialog open",
    /// or names an approval. The question's own text is nowhere to read.
    func handleRemoteRegistry(host: String, file: String, content: Data?) {
        let key = host + "/" + file
        guard let content, let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              let conversation = json["sessionId"] as? String else {
            if content == nil, let last = remoteRegistry.removeValue(forKey: key) {
                handleRemoteHook(host: host, json: ["session_id": last.conversation, "hook_event_name": "SessionEnd"])
            }
            return
        }
        let waiting = json["status"] as? String == "waiting" ? json["waitingFor"] as? String ?? "" : nil
        let last = remoteRegistry[key]
        debugLog("[ClaudeCode] Remote registry \(key): \(json["status"] as? String ?? "?") waiting=\(waiting ?? "-") was=\(last?.waiting ?? "-")")
        remoteRegistry[key] = (conversation, waiting)
        guard last?.conversation != conversation || last?.waiting != waiting else { return }
        var hook: [String: Any] = [
            "session_id": conversation,
            "cwd": (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/"),
        ]
        if let waiting {
            hook["hook_event_name"] = "Notification"
            hook["notification_type"] = Self.isApproval(waiting) ? "permission_prompt" : "agent_needs_input"
        } else if last?.waiting != nil {
            hook["hook_event_name"] = "Resumed"
            // Waiting, then idle with no answer in between: the prompt was cancelled (Esc).
            hook["idle"] = json["status"] as? String == "idle"
        } else {
            return
        }
        handleRemoteHook(host: host, json: hook)
    }

    /// Drops every session of `host` — called when its tunnel closes, since no further
    /// events (not even Stop) can arrive and the rows would otherwise read as working forever.
    func removeRemoteSessions(host: String) {
        // A reconnect sends every registry record again: what they said starts over.
        remoteRegistry = remoteRegistry.filter { !$0.key.hasPrefix(host + "/") }
        let dropped = remoteSessions.filter { $0.value.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for (conversationId, session) in dropped {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: session.id)
            // A reconnect replays the transcript's tail: its running tools must show again.
            remoteTranscriptTools[conversationId] = nil
            remoteTranscriptTurns[conversationId] = nil
        }
        scanForSessions()
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private func updateSessionsNeedingPermission() {
        let needingPermission = availableSessions.filter { sessionStates[$0.id]?.needsPermission == true }
        if needingPermission != sessionsNeedingPermission { sessionsNeedingPermission = needingPermission }
    }

    /// The working directory a transcript's lines give (`cwd`): the first that has one. It can stand
    /// behind a long first prompt or a picture, 0.8 MB at most in 1,151 transcripts (2026-12-25).
    /// A conversation moved to another folder since says so near the end (within 34 KB in the 38 here).
    private func extractCwd(from jsonlFile: URL) -> String? {
        if let moved = JSONLTail.newest(in: jsonlFile, holding: [#""type":"relocated""#], limit: 256 * 1024, Self.movedTo) {
            return moved
        }
        guard let handle = try? FileHandle(forReadingFrom: jsonlFile) else { return nil }
        defer { try? handle.close() }
        let mark = Data(#""cwd":"#.utf8)
        var buffer = JSONLLineBuffer(), read = 0
        while read < 8 * 1024 * 1024, let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty {
            read += data.count
            for line in buffer.append(data).lazy.map({ Data($0.utf8) }) where line.range(of: mark) != nil {
                if let folder = JSONLine.object(line)?["cwd"] as? String, !folder.isEmpty { return folder }
            }
        }
        return nil
    }

    /// When a session was last active, for its place in the list and its keep time.
    private func lastActivity(of transcript: Transcript) -> Date {
        let entry = lastEntryDate(of: transcript.url, modified: transcript.modified)
        // Created a moment ago and not dated yet: as new as its creation.
        if entry == .distantPast, transcript.born > Date().addingTimeInterval(-60) { return transcript.born }
        return entry
    }

    /// When the transcript last had a real event: the newest line with a `timestamp`.
    /// The mtime alone lies — the desktop app appends untimed bookkeeping lines
    /// (`cost-state`, `last-prompt`, `bridge-session`, `tools-used`…) to sessions idle for
    /// days, several files at once, which listed them for five minutes (2026-11-06).
    private func lastEntryDate(of file: URL, modified: Date) -> Date {
        if let cached = lastEntryByFile[file.path], cached.modified == modified {
            lastEntryByFile[file.path]?.used = Date()
            return cached.entry
        }
        let entry = Self.newestLineTimestamp(in: file) ?? .distantPast
        lastEntryByFile[file.path] = (modified, entry, Date())
        return entry
    }

    /// Reads backwards like `latestTitle(in:)`; gives up after 4 MB.
    nonisolated private static func newestLineTimestamp(in file: URL) -> Date? {
        JSONLTail.newest(in: file, holding: [#""timestamp":""#], limit: 4 * 1024 * 1024) { json in
            json["isCompactSummary"] as? Bool == true || json["isMeta"] as? Bool == true
                || ClaudeCodeState.isCommand(json) ? nil
                : (json["timestamp"] as? String).flatMap(JSONLDate.parse)
        }
    }

    /// A transcript in a project folder with the two dates the scan needs.
    struct ProjectFolder: Sendable {
        let dir: URL
        let transcripts: [Transcript]
    }

    /// Every project folder with its transcripts: the file-system part of a scan, safe off the
    /// main thread. Listing 78 folders and reading the dates of their 447 files was most of
    /// each scan's main-thread time (20–50 ms, sampled 2026-11-18).
    ///
    /// `known` is an earlier listing and `changed` the names of the folders written in since:
    /// those, any folder `known` lacks and any reached through a link (whose files the events
    /// don't cover) are listed; the others are taken from `known` as they were.
    nonisolated static func projectFolders(in projectsDir: URL, keeping known: [ProjectFolder] = [],
                                           except changed: Set<String> = []) -> [ProjectFolder] {
        let fm = FileManager.default
        // Whether an entry is a folder comes with the listing; only a symbolic link
        // still needs its own look (a stat per folder, every scan, was pure overhead).
        guard let entries = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        let kept = Dictionary(known.map { ($0.dir.lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })
        return entries.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true {
                let name = url.lastPathComponent
                if let folder = kept[name], !changed.contains(name) { return folder }
                return ProjectFolder(dir: url, transcripts: transcripts(in: url))
            }
            guard values?.isSymbolicLink != false else { return nil }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return ProjectFolder(dir: url, transcripts: transcripts(in: url))
        }
    }

    struct Transcript: Sendable {
        let url: URL
        /// The file's name without ".jsonl": the conversation id.
        let id: String
        let modified: Date
        let born: Date
    }

    /// The folder's transcripts, newest first. The dates come with the listing and are read
    /// once per file: sorting by a date fetched inside the comparison, plus a creation date
    /// looked up per file afterwards, was most of a scan (77 folders, 438 files, every 3 s
    /// while something works; measured 2026-11-16).
    nonisolated private static func transcripts(in projectDir: URL) -> [Transcript] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let allFiles = try? FileManager.default.contentsOfDirectory(
            at: projectDir, includingPropertiesForKeys: Array(keys)) else { return [] }
        return allFiles
            .compactMap { url -> Transcript? in
                // "<id>.jsonl", not a subagent's "agent-…": read off the name once, since taking
                // a URL apart for each of 438 files showed in the scan too.
                let name = url.lastPathComponent
                guard name.count > 6, name.hasSuffix(".jsonl"), !name.hasPrefix("agent-") else { return nil }
                let values = try? url.resourceValues(forKeys: keys)
                return Transcript(url: url, id: String(name.dropLast(6)),
                                  modified: values?.contentModificationDate ?? .distantPast,
                                  born: values?.creationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }

    private func findActiveSessionFiles(in projectDir: URL) -> [URL] {
        Self.transcripts(in: projectDir).map(\.url)
    }
}

// MARK: - Demo

extension ClaudeCodeManager {
    /// `--demo`: every session comes from `DemoDriver` instead of a transcript.
    func demoApply(sessions: [ClaudeSession], states: [String: ClaudeCodeState]) {
        availableSessions = sessions
        // Rebuilt on every step, so what was withdrawn is marked again.
        sessionStates = states.mapValues { state in
            var state = state
            state.inputRequests = state.inputRequests.map(marked)
            return state
        }
        selectedSession = sessions.first
        state = sessions.first.flatMap { sessionStates[$0.id] } ?? ClaudeCodeState()
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
