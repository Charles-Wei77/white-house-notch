import Foundation

// Antigravity CLI (`agy`, Google's successor to Gemini CLI since 2026-06) and the Antigravity
// app: their conversations under `<root>/brain/<conversation id>/`, told apart by the hooks
// `GeminiHooks` installs. Types keep upstream ClangNotch's name, Gemini; on screen it is "Antigravity".

/// Where a conversation runs. The Antigravity app runs the same agent as `agy`, with the same
/// hooks (it reads `~/.gemini/config/hooks.json` too), the same transcript and presence locks and
/// the same cancel line in its log, under a folder of its own (measured 2026-11-30, app 2.35.1).
/// Antigravity IDE (`antigravity-ide/`) is not one of them.
enum GeminiHost: Equatable, Sendable, CaseIterable {
    case cli, app

    var root: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(self == .cli ? ".gemini/antigravity-cli" : ".gemini/antigravity")
    }

    var brain: URL { root.appendingPathComponent("brain") }
    var presence: URL { root.appendingPathComponent("presence") }
    /// Names and folders (`GeminiSummaries`).
    var summaries: URL { root.appendingPathComponent("conversation_summaries.db") }

    /// The process that holds a running conversation's presence lock: one `agy` per
    /// conversation; the app's `language_server`, one for all of its conversations, so for the
    /// app it only says whether the app is still open.
    var processName: String { self == .cli ? "agy" : "language_server" }

    /// Where it writes "Cancel requested for cascade <id>" (`GeminiCancelWatch`): one
    /// `cli-*.log` per `agy` process; the app's `language_server.log`, started over at each launch.
    var logs: URL {
        self == .cli ? root.appendingPathComponent("log")
            : URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Antigravity")
    }

    static let appBundleIdentifier = "com.google.antigravity"

    /// The host whose `brain/` holds this transcript; nil for anywhere else (the IDE).
    static func of(transcript: URL) -> GeminiHost? {
        allCases.first { transcript.path.hasPrefix($0.brain.path + "/") }
    }
}

/// A conversation `agy` or the Antigravity app is running or ran lately.
struct GeminiSession: Identifiable, Equatable {
    let id: String  // conversationId
    let host: GeminiHost
    /// The agent's working folder, from its hooks or `GeminiSummaries`; empty when neither has it.
    var cwd: String
    let transcript: URL
    var timestamp: Date
    /// The conversation's name as the app shows it (`GeminiSummaries`).
    var title: String?

    var displayName: String {
        if let title, !title.isEmpty { return title }
        return cwd.isEmpty ? "Antigravity" : URL(fileURLWithPath: cwd).lastPathComponent
    }
}

/// One tool step, from a planner response's `tool_calls` and the step that ran it.
struct GeminiToolExecution: Identifiable, Equatable {
    let id: String
    /// The tool as `agy` names it (`run_command`, `view_file`).
    let name: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var failed = false

    var isRunning: Bool { endTime == nil }

    /// The wing's word for it, in the words the other agents' wings use.
    var displayName: String { Self.displayName(for: name) }

    static func displayName(for name: String) -> String {
        switch name.lowercased() {
        case "run_command": return "Shell"
        case "view_file", "read_file": return "Read"
        case "code_action", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content", "edit_file": return "Edit"
        case "list_directory", "list_dir": return "List"
        case "grep_search", "find_by_name": return "Grep"
        case "search_web", "read_url_content": return "Web"
        case "invoke_subagent": return "Subagent"
        case "send_message": return "Message"
        default:
            return name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }
    }

    var durationMs: Int? {
        guard let endTime else { return nil }
        return Int(endTime.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        ToolDuration.text(milliseconds: durationMs ?? Int(Date().timeIntervalSince(startTime) * 1000))
    }
}

struct GeminiState: Equatable {
    var model = ""
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    /// The tool the transcript shows running; `agy` writes a step only when it starts and ends.
    var activeTool: GeminiToolExecution?
    var recentTools: [GeminiToolExecution] = []
    /// From the first `PreInvocation` until a `Stop` with nothing left in the background.
    var isTurnInProgress = false
    var turnStartTime: Date?
    var ended: TurnEnd?
    /// As `ClaudeCodeState.unsettled`: no answer ended it. How it did end the app's own record says
    /// (`GeminiManager.settleEnds`).
    var unsettled: TurnEnd?
    /// `GeminiSummaries.Row.isProgram`: what its answer leaves open, it leaves to the program that ran it.
    var isProgram = false
    var lastUserPrompt: String?
    /// The last hook or transcript change, for the turn's safety timeout.
    var lastUpdateTime: Date?
    /// Background tasks still running (`GeminiTranscript.BackgroundTask`).
    var backgroundShells: [GeminiShell] = []
    /// The agent's plan from its last `update_steps`, for the Current Tasks 카드.
    var steps: [ClaudeTodoItem] = []
    /// The last answer the transcript holds, for the 세션 화면 and the brief.
    var lastAnswer: String? {
        // As `CodexState.lastAgentMessage`: converted and read once, here.
        didSet {
            lastAnswer?.makeContiguousUTF8()
            readEnding()
        }
    }
    /// It has used no tool so far (`SessionStanding.isChat`).
    var isChat = false {
        didSet { readEnding() }
    }
    private(set) var ending = SessionStanding.Ending.plain
    private mutating func readEnding() { ending = SessionStanding.ending(of: lastAnswer, inChat: isChat) }

    var activeTools: [GeminiToolExecution] { activeTool.map { [$0] } ?? [] }
    var isThinking: Bool { isTurnInProgress && activeTool == nil }
    var isActive: Bool { isTurnInProgress }
    /// It asks nothing through a hook, so only what its last answer leaves open waits on the user.
    var standing: SessionStanding {
        if isActive { return .working }
        if !isProgram, SessionStanding.stillAsks(ending, saidAt: ended?.at ?? lastUpdateTime, putAwayAt: putAwayAt) { return .asked }
        return .done
    }
    /// As `ClaudeCodeState.putAwayAt`.
    var putAwayAt: Date?
    /// Done by its own word (收尾了): the rows 关闭所有已收尾的 closes.
    var isSettled: Bool { standing == .done && ending == .finished && ended?.stoppedShort != true }
    /// What a row at rest says of the last turn: what its answer says is left open, else its first line.
    var result: String? { ending.line ?? lastAnswer.flatMap(SessionStanding.headline) }
}

/// A `run_command` the agent left running in the background.
struct GeminiShell: Identifiable, Equatable {
    let id: String
    let title: String
    let command: String?
    let startTime: Date
}
