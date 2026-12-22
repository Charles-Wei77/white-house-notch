//
//  CodexModels.swift
//  ClangNotch
//
//  Created for OpenAI Codex CLI JSONL integration
//

import Foundation

// MARK: - Session Discovery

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
    var isProgram: Bool {
        source == "exec"
            || !(originator.isEmpty || Self.appOriginators.contains(originator) || EditorName(originator) != nil)
    }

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

    func canReviewPermission(turnID: String?) -> Bool {
        isTurnInProgress && userReviewsPermissions && turnID?.isEmpty == false && turnID == permissionTurnID
    }

    /// When this run of work began (the line that made it active); nil while idle. The 세션 줄's
    /// tracing outline counts its lap from here.
    var turnStartTime: Date?

    var ended: TurnEnd?

    /// The unanswered question as the transcript has it, also when withdrawn.
    var inputRequest: CodexInputRequest?
    /// Interactive question waiting for an answer in Codex
    var pendingInputRequest: CodexInputRequest? { inputRequest.flatMap { $0.withdrawn ? nil : $0 } }
    var standing: SessionStanding {
        if pendingInputRequest != nil { return .blocked }
        if isActive { return .working }
        if case .open = ending { return .asked }
        return .done
    }
    var ending: SessionStanding.Ending { SessionStanding.ending(of: lastAgentMessage) }
    /// Done by its own word (收尾了): the rows 关闭所有已收尾的 closes.
    var isSettled: Bool { standing == .done && ending == .finished }
    /// What a row at rest says of the last turn: what its reply says is left open, else its first line.
    var result: String? {
        if case .open(let line) = ending { return line }
        return lastAgentMessage.flatMap(SessionStanding.headline)
    }

    /// Last prompt the user typed, to tell idle sessions of one folder apart in the list
    var lastUserPrompt: String?

    /// The current turn's final answer: `task_complete.last_agent_message`, else the last
    /// assistant message that wasn't commentary. Cleared when a new turn starts.
    var lastAgentMessage: String? {
        // As `ClaudeMessage.text`: converted once, here.
        didSet { lastAgentMessage?.makeContiguousUTF8() }
    }

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when actively processing
    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools }
}
