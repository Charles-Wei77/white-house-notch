//
//  CodexModels.swift
//  ClangNotch
//
//  Created for OpenAI Codex CLI JSONL integration
//

import Foundation

// MARK: - Session Discovery

/// A thread's file as a look at the folders found it.
struct CodexRollout: Sendable {
    let file: URL
    let modified: Date
    /// Mirrored from an SSH host (`RemoteCodexManager`).
    let isRemote: Bool

    /// Codex keeps them as ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl.
    static func all(in root: URL, isRemote: Bool) -> [CodexRollout] {
        let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                   options: [.skipsHiddenFiles])
        var found: [CodexRollout] = []
        while let file = files?.nextObject() as? URL {
            // Read off the name once: this goes through every file there is.
            let name = file.lastPathComponent
            guard name.hasSuffix(".jsonl"), name.hasPrefix("rollout-") else { continue }
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            found.append(CodexRollout(file: file, modified: modified ?? .distantPast, isRemote: isRemote))
        }
        return found
    }
}

/// Represents an active Codex CLI session from ~/.codex/sessions/
struct CodexSession: Identifiable, Equatable {
    let id: String  // session_id from session_meta
    let cwd: String
    let timestamp: Date
    let jsonlFile: URL
    var originator: String = ""
    var source: String = ""

    /// A rollout's name without the page Codex 0.177 adds to the file it carries a long thread on
    /// in ("rollout-<time>-<thread>_<page>.jsonl", `history_base` in its first line): it ends with
    /// the thread id, as "rollout-<time>-<thread>.jsonl" does. Read on every scan without opening
    /// the file; its first line says `id` again.
    static func rolloutStem(_ fileName: String) -> Substring {
        var name = Substring(fileName)
        if name.hasSuffix(".jsonl") { name = name.dropLast(6) }
        if let page = name.firstIndex(of: "_") { name = name[..<page] }
        return name
    }

    // An internal review is never a user task, even if its report ends in a question.
    static func isAutomaticReview(_ metadata: [String: Any]) -> Bool {
        let source = metadata["source"] as? [String: Any]
        let subagent = source?["subagent"] as? [String: Any]
        return metadata["thread_source"] as? String == "guardian_review" || subagent?["other"] as? String == "guardian"
    }

    /// Display name for UI (last folder component of cwd)
    var displayName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Not a thread the user started in a Codex app or an editor's Codex: `codex exec`, or a
    /// program that speaks to Codex under its own name (a goal runner a Claude session started).
    /// Finished, it leaves the list after half an hour (`SessionRetention`).
    var isProgram: Bool { Self.isProgram(source: source, originator: originator) }

    static func isProgram(source: String, originator: String) -> Bool {
        source == "exec" || !(originator.isEmpty || appOriginators.contains(originator) || EditorName(originator) != nil)
    }

    /// ChatGPT runs it, for the user at this Mac or from their phone; no terminal, no editor.
    var isInChatGPT: Bool { ["Codex Desktop", "codex_chatgpt_ios_remote"].contains(originator) }

    /// What the Codex apps call themselves in a thread's `originator`.
    static let appOriginators: Set<String> = ["Codex Desktop", "codex_cli_rs", "codex_vscode", "codex_chatgpt_ios_remote"]

    /// Where `RemoteCodexManager` keeps the session files it mirrors from SSH hosts: one folder
    /// per host, emptied when the host's connection ends and at launch.
    static let remoteMirrorRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.charles.whitehousenotch", isDirectory: true)
        .appendingPathComponent("RemoteCodex", isDirectory: true)

    /// The SSH host a mirrored session file came from; nil for one of this Mac's own.
    static func remoteHost(of file: URL) -> String? {
        let root = remoteMirrorRoot.path + "/"
        guard file.path.hasPrefix(root) else { return nil }
        return file.path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    /// The SSH host this session runs on, when its file is a mirror.
    var remoteHost: String? { Self.remoteHost(of: jsonlFile) }
}

// MARK: - Token Usage

/// Token usage data from Codex token_count event
struct CodexTokenUsage: Equatable {
    /// What the last turn sent and got back (`last_token_usage`) — the part sitting in the
    /// context window. `total_token_usage` adds up every turn, so it outgrows the window.
    var contextTokens: Int = 0
    var modelContextWindow: Int = 200_000
}

// MARK: - Tool Execution

/// Represents a Codex function call in progress or completed
struct CodexToolExecution: Identifiable, Equatable {
    let id: String  // call_id from function_call
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // Additional info
    /// What it is for in Codex's own words: its browser tool's `title`, or the message it sends the
    /// user in the middle of its work.
    var purpose: String?
    /// apply_patch's removed and added lines, for the 세션 화면.
    var change: ToolChange?
    var exitCode: Int?

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        ToolDuration.text(milliseconds: durationMs ?? Int(Date().timeIntervalSince(startTime) * 1000))
    }
}

// MARK: - Interactive Input

struct CodexInputRequest: Identifiable, Equatable {
    let id: String  // call_id from the input request
    let questions: [AgentInputQuestion]
    var isAsync = false
    var answeredQuestionIndices: Set<Int> = []
    /// As `ClaudeInputRequest.withdrawn`.
    var withdrawn = false
}

// MARK: - Usage Limits

struct CodexRateLimitWindow: Equatable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date?
}

struct CodexRateLimits: Equatable {
    var primary: CodexRateLimitWindow?
    var secondary: CodexRateLimitWindow?
    var planType: String?
    /// Whether the account is out of ordinary quota right now. The window
    /// percentages alone don't say this: the 5h window can read well under
    /// 100% while the spent weekly window is what's actually blocking.
    var limitReached = false

    var hasData: Bool { primary != nil || secondary != nil }
}

// MARK: - Complete State

/// Complete Codex session state for display
struct CodexState: Equatable {
    /// `CodexSession.isProgram`: what its reply leaves open, it leaves to the program that ran it.
    var isProgram = false
    var model: String = ""

    var tokenUsage: CodexTokenUsage = CodexTokenUsage()

    var activeTools: [CodexToolExecution] = []
    var recentTools: [CodexToolExecution] = []

    var lastUpdateTime: Date?

    /// True when Codex is actively thinking/reasoning
    var isThinking: Bool = false

    /// A started turn remains active across gaps in JSONL output.
    var isTurnInProgress: Bool = false

    // The hook reports "default" even when the reviewer is automatic. Only the
    // matching turn context tells us whether the user is the reviewer.
    var permissionTurnID: String?
    var userReviewsPermissions = false

    /// A `turn_context`: the model, and for the turn under way who reviews its permissions.
    mutating func noteContext(_ payload: [String: Any]) {
        if let model = payload["model"] as? String { self.model = model }
        guard let turn = payload["turn_id"] as? String, turn == permissionTurnID else { return }
        let policy = payload["approval_policy"]
        let interactive = ["on-request", "untrusted", "on-failure"].contains(policy as? String ?? "")
            || (policy as? [String: Any])?["granular"] is [String: Any]
        userReviewsPermissions = interactive && payload["approvals_reviewer"] as? String == "user"
    }

    func canReviewPermission(turnID: String?) -> Bool {
        isTurnInProgress && userReviewsPermissions && turnID?.isEmpty == false && turnID == permissionTurnID
    }

    /// When this run of work began (the line that made it active); nil while idle. The 세션 줄's
    /// tracing outline counts its lap from here.
    var turnStartTime: Date?

    var ended: TurnEnd?
    /// As `ClaudeCodeState.unsettled`, for a turn that broke off.
    var unsettled: TurnEnd?
    /// The last line of a turn that was still open after too long a silence to show it at work.
    /// Silence ends none: only whether its writer is still there tells what became of it.
    var leftOpenAt: Date?
    /// A turn has begun and not ended. A copy of another thread opens with that one's work and a
    /// message to the model, and is no turn yet.
    var isTurnOpen: Bool { isActive && hasBegun }
    var hasBegun = false
    private(set) var refusedAt: Date?
    /// When a turn was stopped, until it shows whether ChatGPT was quitting just then.
    var stoppedAt: Date?

    /// What an event says of how the turn ended, and with an end that nothing of it runs or asks any
    /// more. An abort reads the same whoever stopped it (all 117 in 45 days, 2026-12-24), and it was
    /// the user but for three kinds, told by the moment: Codex itself right after its reviewer turned a
    /// call down (0.014 s; the user's own stop after such a refusal took 29 s), ChatGPT going down
    /// with the Mac (6 aborts, up to 73 s before it started again), and ChatGPT quitting by itself
    /// (`stoppedAt`). An abort with no `completed_at` heads a copy of another thread.
    mutating func noteEnd(_ event: [String: Any], at date: Date, bootedAt: Date?) {
        lastUpdateTime = date
        leftOpenAt = nil
        ended = TurnEnd.codex(event, at: date)
        let aborted = event["type"] as? String == "turn_aborted"
        if aborted || ended != nil {
            permissionTurnID = nil
            userReviewsPermissions = false
            isTurnInProgress = false
            isThinking = false
            hasBegun = false
            activeTools.removeAll()
            let answer = aborted ? nil : event["last_agent_message"] as? String
            let answered = answer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            if answered { lastAgentMessage = answer }
            // A final reply retires the notch prompt, including during history replay.
            if aborted || answered || inputRequest?.isAsync != true { inputRequest = nil }
        }
        let stopped = aborted && event["completed_at"] is NSNumber
        let cut = stopped && (refusedAt.map { (0...1).contains(date.timeIntervalSince($0)) } == true
            || bootedAt.map { (0...180).contains($0.timeIntervalSince(date)) } == true)
        unsettled = cut ? .brokenOff(at: date) : nil
        stoppedAt = stopped && !cut ? date : nil
    }

    /// Codex's reviewer turned down a tool's call, by what that call's result says at its start.
    mutating func noteRefusal(_ payload: [String: Any], at date: Date) {
        let item = payload["item"] as? [String: Any]
        let parts = [payload["output"], (item?["result"] as? [String: Any])?["content"]].flatMap { $0 as? [[String: Any]] ?? [] }
        let texts = [payload["output"], (item?["error"] as? [String: Any])?["message"]] + parts.map { $0["text"] }
        if texts.contains(where: { ($0 as? String)?.prefix(200).contains("This action was rejected due to unacceptable risk.") == true }) {
            refusedAt = date
        }
    }

    /// The unanswered question as the transcript has it, also when withdrawn.
    var inputRequest: CodexInputRequest?
    /// Interactive question waiting for an answer in Codex
    var pendingInputRequest: CodexInputRequest? { inputRequest.flatMap { $0.withdrawn ? nil : $0 } }
    /// The notch holds a permission it asks for (`PermissionRequestCenter.queue`). Codex says nowhere
    /// that its own prompt is open, so this goes with the card.
    var needsPermission = false
    var standing: SessionStanding {
        if needsPermission || pendingInputRequest != nil { return .blocked }
        if isActive { return .working }
        if !isProgram, SessionStanding.stillAsks(ending, saidAt: ended?.at ?? lastUpdateTime, putAwayAt: putAwayAt) { return .asked }
        return .done
    }
    /// As `ClaudeCodeState.putAwayAt`.
    var putAwayAt: Date?
    private(set) var ending = SessionStanding.Ending.plain
    /// Done by its own word (收尾了): the rows 关闭所有已收尾的 closes.
    var isSettled: Bool { standing == .done && ending == .finished && ended?.stoppedShort != true }
    /// What a row at rest says of the last turn: what its reply says is left open, else its first line.
    var result: String? {
        ending.line ?? lastAgentMessage.flatMap(SessionStanding.headline)
    }

    /// Last prompt the user typed, to tell idle sessions of one folder apart in the list
    var lastUserPrompt: String?

    /// The current turn's final answer: `task_complete.last_agent_message`, else the last
    /// assistant message that wasn't commentary. Cleared when a new turn starts.
    var lastAgentMessage: String? {
        // As `ClaudeMessage.text` and its state's `ending`: converted and read once, here.
        didSet {
            lastAgentMessage?.makeContiguousUTF8()
            readEnding()
        }
    }
    /// It has used no tool so far (`SessionStanding.isChat`).
    var isChat = false {
        didSet { readEnding() }
    }
    private mutating func readEnding() { ending = SessionStanding.ending(of: lastAgentMessage, inChat: isChat) }

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when actively processing
    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools }
}
