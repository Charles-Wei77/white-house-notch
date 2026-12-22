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
    /// What Claude Code writes in the user's name when a turn is stopped with Esc. There and at
    /// the start of the text only: the words were looked for in replies and in tools' output too,
    /// and a session reading a file or a log that has them was taken for one that was stopped
    /// (40 such lines in 1016 transcripts, 2026-12-21; all 88 real ones read as above).
    nonisolated private static let interruptionMark = "[Request interrupted by user"
    private let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    /// How recently a transcript must have been written for a question found during history
    /// load to count as still waiting (seconds).
    private let questionWaitStaleAfter: TimeInterval = 300
    /// A message line older than this is history, not activity. Claude Code re-appends old
    /// lines (resume/sync) with their original timestamps; treating those as "thinking now"
    /// produced ghost sessions that revived every time the file was touched (2026-09-22).
    private let staleLineAfter: TimeInterval = 120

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
    /// The end_turn message last announced per session; its lines all repeat the stop reason.
    private var completedTurnMessageIDs: [String: String] = [:]
    /// A finished turn not announced yet, because the session's subagents were still running.
    private var heldCompletions: [String: CompletedTurn] = [:]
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

    /// Conversation ids seen held by a running process in Claude Code's session registry.
    private var seenLiveConversationIds: Set<String> = []
    /// Real `cwd` read from each transcript's head (it never changes for a file).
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
        let pinned = SessionRetention.pinned
        let closed = SessionRetention.closed
        let broughtBack = SessionRetention.broughtBack
        let unseen = SessionRetention.unseen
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
                        || pinned.contains(session.id) || unseen.contains(sessionId)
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
        // activity, or since 搜索会话 brought them back (`SessionRetention`, 12 hours unless set).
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
            if pinned.contains(session.id) || unseen.contains(session.terminalSessionId ?? session.id) { return true }
            // Finished, one a schedule, the 中台 or a program started goes after half an hour.
            // One not read yet stays until it is: it may still wait on the user. So does one an
            // error stopped, except a program's, which hears of it itself.
            if let gone = automatedGone[session.id], last <= gone { return false }
            if let state, state.standing == .done, state.origin?.isAutomated == true, last <= automatedAfter,
               state.origin?.kind == .program || state.erroredAt == nil && state.ended?.failed != true {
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
            let held = heldCompletions[sessionId]
            if !running.isEmpty || held != nil {
                // The registry can't be read this moment, or the session has written since the
                // look began, which may have been the end of the turn held: the next one says.
                guard let live = reading.live, reading.begun >= state.lastUpdateTime ?? .distantPast else { continue }
                let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if live[conversation].map({ !$0.isIdle }) != true {
                    running = []
                    // The process has stopped after all: the turn held back was the end.
                    if let held {
                        heldCompletions[sessionId] = nil
                        lastCompletedTurn = held
                    }
                }
            }
            guard running != shown else { continue }
            sessionStates[sessionId]?.subagents = running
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
        ClaudeSubagents.unfinished(
            in: URL(fileURLWithPath: path).deletingPathExtension().appendingPathComponent("subagents"),
            quietLimit: subagentQuietLimit
        )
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
    func focusIDE(for session: ClaudeSession? = nil, onlyIfFound: Bool = false) -> Bool {
        guard let targetSession = session ?? selectedSession else {
            debugLog("[ClaudeCode] No session to focus")
            return false
        }
        if let place = place(of: targetSession) {
            guard !onlyIfFound || SessionAppLauncher.finds(place) else { return false }
            return SessionAppLauncher.open(place.destination, in: place.terminal, at: place.link)
        }
        // Preserve support for unrecognised IDEs with a known application PID.
        guard let app = NSRunningApplication(processIdentifier: pid_t(targetSession.pid)) else { return false }
        return app.activate(options: [.activateIgnoringOtherApps])
    }

    /// nil for an IDE this app doesn't know.
    private func place(of session: ClaudeSession) -> SessionPlace? {
        let conversation = conversationId(for: session)
        let live = conversation.flatMap { Self.liveSessionRecords(in: registryDir)?[$0] }
        // The process holding the conversation outranks its lines: a session forked or resumed
        // in another app still ends in the first app's lines until its next turn there.
        let entrypoint = live?.entrypoint ?? sessionStates[session.id]?.entrypoint ?? .unknown
        guard var destination = SessionAppDestination.claude(entrypoint: entrypoint, ideName: session.ideName) else { return nil }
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

    /// Puts the next-step `Stop` hook in `~/.claude/settings.json` while its 실험 기능 switch
    /// is on, and takes it out otherwise.
    func syncNextStepHook() {
        guard let port = HookInstall.port else { return }
        let settings = AppSettings.shared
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
        if AppSettings.shared.showSourceClaudeCode, let port = HookInstall.port {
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
        syncNextStepHook()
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
        return {
            var reading = Reading()
            reading.folders = Self.projectFolders(in: claudeDir.appendingPathComponent("projects"), keeping: known, except: changed)
            reading.ideSessions = Self.ideSessions(in: claudeDir.appendingPathComponent("ide"))
            reading.live = Self.liveSessionRecords(in: claudeDir.appendingPathComponent("sessions"))
            for path in followed { reading.subagents[path] = Self.unfinishedSubagents(at: path) }
            for folder in reading.folders {
                for transcript in folder.transcripts.prefix(while: { $0.modified > listedAfter })
                where entries[transcript.url.path] != transcript.modified {
                    reading.entries[transcript.url.path] = (transcript.modified, Self.newestLineTimestamp(in: transcript.url) ?? .distantPast)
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
            seenLiveConversationIds.formUnion(live.keys)
            clearEndedSessions(live)
            followPermissionPrompts(live)
            settleErrors(live)
        }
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

    /// Claude Code's own session UUID (the tailed JSONL's file name), as used by `claude --resume`.
    /// The watched session a hook's `transcript_path` belongs to.
    func sessionId(forTranscript path: String) -> String? {
        sessionJSONLPaths.first(where: { $0.value == path })?.key
    }

    /// The session of a conversation on an SSH host, once one of its hook events has made it.
    func remoteSessionId(conversation: String) -> String? {
        remoteSessions[conversation]?.id
    }

    /// The transcript a listed session is read from; nil for one on an SSH host.
    func transcript(of sessionId: String) -> URL? {
        sessionJSONLPaths[sessionId].map { URL(fileURLWithPath: $0, isDirectory: false) }
    }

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
        sessionStates[session.id] = sessionState

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            sessionJSONLPaths[session.id] = jsonlFile.path
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id)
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
        heldCompletions.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        sessionsNeedingPermission.removeAll { $0.id == sessionId }
    }

    private func loadRecentHistoryForSession(from file: URL, sessionId: String) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = sessionReadPositions[sessionId] ?? handle.seekToEndOfFile()
        // The last 50 KB hold the latest turns. A session a program ran can end with a prompt
        // snapshot of about 160 KB on one line after its last reply: then read back up to 1 MB,
        // or its 没收尾 and its summary go unread and the list lets it go after half an hour
        // (3 of 7 such sessions in three days, 2026-12-14).
        func holdsTurn(_ data: Data) -> Bool {
            // Whole lines only: the first one read is cut, and is dropped below.
            guard let newline = data.firstIndex(of: 0x0A) else { return false }
            let lines = data[(newline + 1)...]
            return lines.range(of: Data(#""role":"assistant""#.utf8)) != nil || lines.range(of: Data(#""role":"user""#.utf8)) != nil
        }
        var startPosition = fileSize
        var data = Data()
        for window: UInt64 in [50 * 1024, 1024 * 1024] {
            startPosition = fileSize > window ? fileSize - window : 0
            handle.seek(toFileOffset: startPosition)
            guard let read = try? handle.read(upToCount: Int(fileSize - startPosition)) else { return }
            data = read
            if startPosition == 0 || holdsTurn(data) { break }
        }
        if startPosition > 0, let newline = data.firstIndex(of: 0x0A) {
            data.removeSubrange(...newline)
        }
        var buffer = JSONLLineBuffer()
        let lines = buffer.append(data)
        // The last 50 up to the last message, and what the app wrote after it: up to 101 lines of
        // its own records (2026-12-21).
        let last = lines.lastIndex { $0.contains(#""role":"assistant""#) || $0.contains(#""role":"user""#) }
        let linesToProcess = lines[max(0, (last.map { $0 + 1 } ?? lines.count) - 50)...]
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        // Restore the latest state only while the transcript is recent.
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let lastActivity = sessionStates[sessionId]?.lastUpdateTime
        let isLive = modified.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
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

    /// The newest title line, read backwards from the end. Claude appends it again every
    /// few turns, so it is usually within the last few lines; gives up after 4 MB.
    nonisolated static func latestTitle(in file: URL) -> String? {
        JSONLTail.newest(in: file, holding: [#""type":"custom-title""#, #""type":"ai-title""#],
                         limit: 4 * 1024 * 1024, sessionTitle(in:))
    }

    private func parseJSONLLineForSession(_ line: String, sessionId: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        // Not a transcript event: the whole outgoing prompt, earlier tool_use blocks included,
        // with no timestamp. Parsing it re-added finished tools as running after the turn ended.
        guard json["type"] as? String != "api-request-blob" else { return }
        // Compaction replays a summary and metadata under the user role, not a reply.
        if json["type"] as? String == "user",
           json["isCompactSummary"] as? Bool == true || json["isMeta"] as? Bool == true,
           (json["message"] as? [String: Any])?["content"] is String { return }
        // The conversation went on in another process and transcript (a session sent to the
        // background). This one is over whatever its last line said, and the process that
        // parked it stays `busy` in the registry for good, so nothing else would end it.
        if json["type"] as? String == "continued-in" {
            endContinuedSession(sessionId)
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
                captureConversation(from: message, into: &sessionState)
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
            sessionState.inputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionState.recap = nil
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
            parseMessageForSession(message, sessionId: sessionId, lineDate: lineDate,
                                   isMeta: json["isMeta"] as? Bool == true)
        }
    }

    /// Capture conversation text (user prompts + assistant responses) into session state.
    private func captureConversation(from message: [String: Any], into sessionState: inout ClaudeCodeState) {
        let role = message["role"] as? String

        // User prompt: `content` is a plain String. Tool-result feedback arrives as an
        // array instead, so this naturally skips it.
        if role == "user", let text = message["content"] as? String {
            if let prompt = displayableUserPrompt(text) {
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
        if t.hasPrefix("<") { return nil }          // system-reminder / command tags
        if t.hasPrefix("Caveat:") { return nil }
        if t.hasPrefix(Self.interruptionMark) { return nil }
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

    private func parseMessageForSession(_ message: [String: Any], sessionId: String, lineDate: Date? = nil,
                                        isMeta: Bool = false) {
        guard var sessionState = sessionStates[sessionId] else { return }

        if let model = message["model"] as? String {
            sessionState.model = model
        }

        if let role = message["role"] as? String {
            if role == "user" || role == "assistant" {
                sessionState.inputRequests.removeAll { ClaudeInputRequest.isNotification($0.id) }
                // Activity is dated by the line itself, so a replayed old line can't extend
                // the idle timeout, and it never starts a turn.
                sessionState.lastUpdateTime = lineDate ?? Date()
                sessionState.isThinking = true
                if sessionState.turnStartTime == nil { sessionState.turnStartTime = lineDate ?? Date() }
            }
        }

        if let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String {
                    switch type {
                    case "thinking":
                        sessionState.isThinking = true

                    case "text":
                        // Text and thinking can both continue after a tool result.
                        if message["role"] as? String == "user", let text = item["text"] as? String,
                           text.hasPrefix(Self.interruptionMark) {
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
                                applyTodoTool(toolName, toolId: toolId, input: input, to: &sessionState)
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
        }

        // Parse usage for token tracking
        if let usage = message["usage"] as? [String: Any] {
            sessionState.tokenUsage.inputTokens = usage["input_tokens"] as? Int ?? sessionState.tokenUsage.inputTokens
            sessionState.tokenUsage.cacheReadInputTokens = usage["cache_read_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheReadInputTokens
            sessionState.tokenUsage.cacheCreationInputTokens = usage["cache_creation_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheCreationInputTokens
        }

        // The user wrote (or pressed a box button, which sends its message): the box is answered.
        if message["role"] as? String == "user", !isMeta,
           message["content"] is String
            || (message["content"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "text" }) == true {
            sessionState.inputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionState.recap = nil
        }

        if let role = message["role"] as? String, role == "user",
           let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String, type == "tool_result",
                   let toolUseId = item["tool_use_id"] as? String {
                    sessionState.inputRequests.removeAll { $0.id == toolUseId && !$0.isWrapUp }

                    // Move tool to recentTools instead of just removing
                    if let index = sessionState.activeTools.firstIndex(where: { $0.id == toolUseId }) {
                        var tool = sessionState.activeTools.remove(at: index)
                        tool.endTime = max(lineDate ?? Date(), tool.startTime)
                        debugLog("[ClaudeCode] Tool completed: \(tool.toolName) (id: \(toolUseId.prefix(8))...)")
                        sessionState.recentTools.insert(tool, at: 0)
                        if sessionState.recentTools.count > 10 {
                            sessionState.recentTools.removeLast()
                        }
                    }

                    sessionState.isThinking = true
                }
            }
        }

        // The final message is written as several lines (thinking, server tools, text), each
        // already carrying end_turn, seconds or minutes apart; its text line is the end. Ending
        // the turn on the thinking line folded the wings, and the text line's Done then threw
        // the surface back up at full size, untimed (user, 2026-11-13: 7 s apart in a trace).
        let content = message["content"] as? [[String: Any]] ?? []
        let hasAnswerText = content.contains { $0["type"] as? String == "text" }

        // Terminal stop reasons clear thinking + the turn marker authoritatively,
        // overriding any re-activation from the role/content branches above.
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
                                         elapsed: turnStart.map { Date().timeIntervalSince($0) })
                // With subagents still at work this is not the end: the session stays working
                // and the turn that follows their results says Done. The turn is held, not
                // dropped, in case the process turns out to have stopped (a subagent that
                // was interrupted looks unfinished too); `refreshSubagents` settles it.
                sessionState.subagents = sessionJSONLPaths[sessionId]
                    .map { subagents(inTranscriptAt: $0, waitingOn: sessionState.activeTools) } ?? []
                if sessionState.subagents.isEmpty {
                    heldCompletions[sessionId] = nil
                    lastCompletedTurn = turn
                } else {
                    heldCompletions[sessionId] = turn
                }
            }
        }

        // Capture conversation text (user prompts + assistant responses)
        captureConversation(from: message, into: &sessionState)

        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)

        objectWillChange.send()
    }

    /// The Current Tasks 카드's list. Claude Code used to rewrite it whole with TodoWrite; it now
    /// makes one task per TaskCreate and moves it with TaskUpdate (status, or "deleted").
    private func applyTodoTool(_ toolName: String, toolId: String, input: [String: Any],
                               to sessionState: inout ClaudeCodeState) {
        switch toolName {
        case "TodoWrite":
            guard let todos = input["todos"] as? [[String: Any]] else { return }
            sessionState.todos = todos.compactMap { todo in
                guard let content = todo["content"] as? String else { return nil }
                return ClaudeTodoItem(content: content,
                                      status: ClaudeTodoItem.TodoStatus(rawValue: todo["status"] as? String ?? "") ?? .pending)
            }
        case "TaskCreate":
            guard let subject = input["subject"] as? String,
                  !sessionState.todos.contains(where: { $0.createdBy == toolId }) else { return }
            sessionState.todos.append(ClaudeTodoItem(content: subject, status: .pending, createdBy: toolId))
        case "TaskUpdate":
            guard let taskId = input["taskId"] as? String,
                  let index = sessionState.todos.firstIndex(where: { $0.taskId == taskId }) else { return }
            if input["status"] as? String == "deleted" {
                sessionState.todos.remove(at: index)
                return
            }
            if let status = (input["status"] as? String).flatMap(ClaudeTodoItem.TodoStatus.init(rawValue:)) {
                sessionState.todos[index].status = status
            }
            if let subject = input["subject"] as? String {
                sessionState.todos[index].content = subject
            }
        case "mcp__ccd_turn__update_plan":
            // The Claude app's plan (its sessions use neither of the above, 2026-11-11): "items"
            // rewrites it like TodoWrite; "done" and "start" are step numbers from 1; "advance"
            // finishes the step under way and starts the next.
            if let items = input["items"] as? [[String: Any]] {
                sessionState.todos = items.compactMap { item in
                    guard let content = item["content"] as? String else { return nil }
                    return ClaudeTodoItem(content: content,
                                          status: ClaudeTodoItem.TodoStatus(rawValue: item["status"] as? String ?? "") ?? .pending)
                }
                return
            }
            if input["advance"] as? Bool == true {
                if let current = sessionState.todos.firstIndex(where: { $0.status == .inProgress }) {
                    sessionState.todos[current].status = .completed
                }
                if let next = sessionState.todos.firstIndex(where: { $0.status == .pending }) {
                    sessionState.todos[next].status = .inProgress
                }
                return
            }
            for step in input["done"] as? [Int] ?? [] where sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .completed
            }
            if let step = input["start"] as? Int, sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .inProgress
            }
        default:
            break
        }
    }

    /// 等待授权 follows Claude Code's own word: on while the session has a permission prompt open,
    /// until someone answers it, there or anywhere. The card is gone after 30 seconds, and the
    /// request can wait for hours behind it with nothing else to say so (2026-12-21).
    private func followPermissionPrompts(_ live: [String: LiveSessionRecord]) {
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard var state = sessionStates[sessionId] else { continue }
            let record = live[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]
            let waits = record?.waitsForApproval == true
                && record?.statusChangedAt ?? .distantPast > dismissedPermissions[sessionId] ?? .distantPast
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
    func keepsAskingPermission(sessionId: String) async -> Bool {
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

        // A first question may beat the scan for a brand-new session.
        if !sessionJSONLPaths.values.contains(transcriptPath) { listFolder(of: transcriptPath) }
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key else { return }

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
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key,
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
        let candidates = sessionStates.compactMap { id, state -> (id: String, conversationId: String)? in
            guard state.standing != .done,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace,
                  let path = sessionJSONLPaths[id] else { return nil }
            return (id, URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        }
        var changed = false
        for candidate in candidates {
            guard var state = sessionStates[candidate.id] else { continue }
            let lastActivity = state.lastUpdateTime ?? .distantPast
            if let record = live[candidate.conversationId] {
                // Busy (running or retrying) and waiting (a permission prompt or question is
                // open) are real; only an idle state entered after our last activity ends it.
                guard record.isIdle, let changedAt = record.statusChangedAt,
                      changedAt >= lastActivity.addingTimeInterval(-1) else { continue }
                // The turn is over, even if its last message had no text to mark the end.
                if state.stagedWrapUp != nil {
                    state.showStagedWrapUp()
                    state.ended = TurnEnd(at: lastActivity)
                    sessionStates[candidate.id] = state
                    syncStateIfSelected(candidate.id)
                    changed = true
                }
                // Idle is exactly how a session waits on its next-step box: nothing to clear.
                if !state.isActive, !state.needsPermission,
                   state.inputRequests.allSatisfy(\.isWrapUp) { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... reports idle; clearing its working state")
            } else {
                // A missing record only proves an exit for a session known to register: one seen
                // live before (this also covers /clear and /resume moving the process to a new
                // id) or a CLI session. Other hosts might not register at all.
                guard now.timeIntervalSince(lastActivity) > endedSessionGrace,
                      seenLiveConversationIds.contains(candidate.conversationId) || state.entrypoint == .terminal
                else { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... has no live process; clearing its working state")
            }
            state.activeTools.removeAll()
            // An idle or exited process runs no subagent.
            state.subagents.removeAll()
            // A next-step box outlives idle; only an exit drops it.
            let exited = live[candidate.conversationId] == nil
            state.inputRequests.removeAll { exited || !$0.isWrapUp }
            if exited { state.stagedWrapUp = nil }
            state.isThinking = false
            state.turnStartTime = nil
            state.needsPermission = false
            sessionStates[candidate.id] = state
            syncStateIfSelected(candidate.id)
            changed = true
        }
        if changed { updateSessionsNeedingPermission() }
    }

    /// A turn whose last word is an error has ended with it once the session stands still: idle
    /// since, or its process gone. No line says so, and most go on by themselves, half of them
    /// within seconds (61 of 73 in 45 days, 2026-12-21).
    private func settleErrors(_ live: [String: LiveSessionRecord]) {
        for (id, state) in sessionStates {
            guard let erroredAt = state.erroredAt, let path = sessionJSONLPaths[id] else { continue }
            let quiet = Date().timeIntervalSince(erroredAt)
            if let record = live[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent] {
                guard quiet > idleStatusGrace, record.isIdle, let changedAt = record.statusChangedAt,
                      changedAt >= erroredAt.addingTimeInterval(-1) else { continue }
            } else {
                guard quiet > endedSessionGrace else { continue }
            }
            sessionStates[id]?.erroredAt = nil
            sessionStates[id]?.ended = TurnEnd(at: erroredAt, failed: true)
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
        sessionStates[sessionId] = state
        heldCompletions[sessionId] = nil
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
            let key = Self.baseModel(model)
            if Self.windowByModel[key] != contextWindowSize {
                var known = Self.windowByModel
                known[key] = contextWindowSize
                UserDefaults.standard.set(known, forKey: Self.windowByModelKey)
            }
        }
        guard contextWindowSizes[sessionId] != contextWindowSize else { return }
        contextWindowSizes[sessionId] = contextWindowSize
    }

    /// The context window to measure a session against: its own status line's, else the last
    /// one a status line reported for its model (kept across launches; the Claude app runs no
    /// status line, and a relaunch forgot every session's), else 200k until usage passes it.
    /// The guess alone read most sessions wrong (user, 2026-11-13).
    func contextWindow(for sessionId: String, used: Int) -> Int {
        if let size = contextWindowSizes[sessionId] { return size }
        if let model = sessionStates[sessionId]?.model, !model.isEmpty,
           let size = Self.windowByModel[Self.baseModel(model)], size >= used { return size }
        return used > 200_000 ? 1_000_000 : 200_000
    }

    /// How much of its window the session's last message used (the context bar's numbers).
    func contextUse(for sessionId: String) -> (used: Int, limit: Int)? {
        guard let usage = sessionStates[sessionId]?.tokenUsage else { return nil }
        // Same input-only sum Claude Code's own used_percentage uses.
        let used = usage.inputTokens + usage.cacheCreationInputTokens + usage.cacheReadInputTokens
        guard used > 0 else { return nil }
        return (used, contextWindow(for: sessionId, used: used))
    }

    private static let windowByModelKey = "claudeContextWindowByModel"
    private static var windowByModel: [String: Int] {
        UserDefaults.standard.dictionary(forKey: windowByModelKey) as? [String: Int] ?? [:]
    }

    /// "claude-opus-5-5[1m]" and the transcript's "claude-opus-5-5" are the same model here.
    private static func baseModel(_ id: String) -> String {
        String(id.prefix { $0 != "[" }).lowercased()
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
            if let index = sessionState.activeTools.firstIndex(where: { toolId != nil ? $0.id == toolId : $0.toolName == toolName }) {
                var tool = sessionState.activeTools.remove(at: index)
                sessionState.inputRequests.removeAll { $0.id == tool.id }
                tool.endTime = now
                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 { sessionState.recentTools.removeLast() }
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
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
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
                if texts.contains(where: { $0.hasPrefix(Self.interruptionMark) }) {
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

    /// Read the real working directory from a session JSONL's top-level `cwd` field.
    /// Reads only a bounded prefix — `cwd` appears on the first message line. Returns
    /// nil if not found (e.g. the file starts with a summary-only line and is short).
    private func extractCwd(from jsonlFile: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: jsonlFile) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 32_768)
        // Decode leniently: the 32 KB cut can split a multi-byte character, and a strict
        // decode would then fail and lose the path.
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\"cwd\":\"") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let path = String(rest[..<end])
        return path.isEmpty ? nil : path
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
            json["isCompactSummary"] as? Bool == true || json["isMeta"] as? Bool == true ? nil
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
