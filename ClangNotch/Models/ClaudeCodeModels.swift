//
//  ClaudeCodeModels.swift
//  ClangNotch
//
//  Created for Claude Code JSONL integration
//

import Foundation

// MARK: - Session Discovery

/// Represents an active Claude Code IDE session from ~/.claude/ide/*.lock
struct ClaudeSession: Identifiable, Codable, Equatable {
    var id: String { "\(ideName):\(workspaceFolders.first ?? "\(pid)")" }

    let pid: Int
    let workspaceFolders: [String]
    let ideName: String

    /// Real working directory of a terminal session. The project-dir name is a lossy
    /// encoding (both "/" and "_" become "-"), so `workspaceFolders` is kept in its
    /// lossy-decoded form for project-key lookup while the real path (from the JSONL
    /// `cwd` field) is stored here for display. Optional → absent in IDE lock files.
    var cwd: String? = nil

    /// SSH host alias for a session running on a remote server (fed by hook events over
    /// the reverse tunnel, not by a local JSONL). nil for every local session.
    var remoteHost: String? = nil

    /// Derived from workspace path for project JSONL lookup
    /// Claude Code uses path with "/" replaced by "-" as the project directory name
    var projectKey: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        // Strip session fragment if present (e.g., /path#sessionId -> /path)
        let cleanPath = workspace.components(separatedBy: "#").first ?? workspace
        // Claude Code escapes the path by replacing every character that isn't an ASCII
        // letter/digit or "-" with "-". So "/", "_", ".", spaces, "~" all become "-".
        // e.g. /Users/foo/my_app -> -Users-foo-my-app
        return String(cleanPath.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" ? ch : "-"
        })
    }

    /// Folder path for display and grouping: the real `cwd` when known, otherwise the
    /// workspace path with any session fragment stripped (e.g., /path#sessionId -> /path).
    var workspacePath: String? {
        if let cwd, !cwd.isEmpty { return cwd }
        guard let workspace = workspaceFolders.first else { return nil }
        return workspace.components(separatedBy: "#").first ?? workspace
    }

    /// Display name for UI (last folder component)
    var displayName: String {
        guard let workspacePath else { return L("알 수 없음", "Unknown", "未知") }
        return URL(fileURLWithPath: workspacePath).lastPathComponent
    }

    /// Terminal session ID extracted from workspace fragment (nil for IDE sessions)
    var terminalSessionId: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let parts = workspace.components(separatedBy: "#")
        return parts.count > 1 ? parts[1] : nil
    }
}

// MARK: - Token Usage

/// Token usage data from JSONL message.usage field
struct ClaudeTokenUsage: Equatable {
    var inputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
}

// MARK: - Tool Execution

/// Represents a tool call in progress or completed
struct ClaudeToolExecution: Identifiable, Equatable {
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // New fields from JSONL
    var description: String?
    /// Edit/Write's removed and added lines, for the 세션 화면.
    var change: ToolChange?

    /// The name the wings and lists show: an MCP tool without its "mcp__<server>__" prefix.
    /// The Claude app's own tools came through whole (mcp__ccd_turn__update_plan) and
    /// stretched the wings into a bar (2026-11-11). `toolName` stays whole for the logic.
    var displayName: String {
        guard toolName.hasPrefix("mcp__"), let cut = toolName.range(of: "__", options: .backwards),
              cut.lowerBound > toolName.index(toolName.startIndex, offsetBy: 3) else { return toolName }
        return String(toolName[cut.upperBound...])
    }

    /// The Claude app's own requests for the screen. The app asks the user itself, from inside the
    /// running tool; Claude Code never hears of it and goes on saying `busy`. What was granted
    /// before is through within two seconds, and each of the 20 its log covers that took longer had
    /// the question up (read 2026-12-25; one had stood for an hour).
    static let screenRequests: Set<String> = ["mcp__computer-use__request_access", "mcp__computer-use__request_full_control"]

    /// Since when it has waited on the user, once it does.
    var asksForScreenSince: Date? {
        Self.screenRequests.contains(toolName) && isRunning && Date().timeIntervalSince(startTime) >= 2 ? startTime : nil
    }

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        ToolDuration.text(milliseconds: durationMs ?? Int(Date().timeIntervalSince(startTime) * 1000))
    }

    /// The one input worth showing next to a tool's name.
    static func argument(from input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }

        if let pattern = input["pattern"] as? String { return pattern }
        if let command = input["command"] as? String { return String(command.prefix(50)) }
        if let filePath = input["file_path"] as? String { return URL(fileURLWithPath: filePath).lastPathComponent }
        if let query = input["query"] as? String { return String(query.prefix(50)) }
        if let prompt = input["prompt"] as? String { return String(prompt.prefix(50)) }

        return nil
    }
}

// MARK: - Subagent

/// A subagent a session started with its Agent tool, while it runs (서브에이전트 줄).
struct ClaudeSubagent: Identifiable, Equatable {
    /// Its agent id, as in its transcript's file name.
    let id: String
    /// The short task name the session gave it.
    let description: String
    /// "general-purpose", "Explore", a project agent's name.
    let agentType: String
    /// The session's own Agent tool call that waits for it; nil for one in the background
    /// (that call returned at once) or one started by another subagent.
    let awaitedToolUseId: String?
    /// The tool it is running; nil while it thinks.
    var tool: ClaudeToolExecution?
    /// When it started (its transcript's creation), where its row's tracing outline counts from.
    var startTime: Date? = nil
    /// One of a workflow's: the run, not the turn, is what goes on.
    var inWorkflow = false
}

// MARK: - Todo Item

/// Claude Code todo item from TodoWrite tool
/// One line of the Current Tasks 카드: a TodoWrite entry, or a task from TaskCreate that
/// TaskUpdate then moves along by `taskId`.
struct ClaudeTodoItem: Identifiable, Equatable {
    let id = UUID()
    var content: String
    var status: TodoStatus
    /// TaskCreate's tool_use id, until its result names the task.
    var createdBy: String? = nil
    var taskId: String? = nil

    enum TodoStatus: String {
        case pending
        case inProgress = "in_progress"
        case completed
    }

    /// The Claude app's plan (its sessions use neither of the others, 2026-11-11).
    static let planTool = "mcp__ccd_turn__update_plan"

    /// The plan as the first `end` bytes of a transcript leave it: the last call that wrote it whole, and
    /// the steps ticked since. Empty without one.
    static func plan(in transcript: URL, upTo end: UInt64) -> [ClaudeTodoItem] {
        var calls: [(tool: String, input: [String: Any])] = []
        let whole: Bool? = JSONLTail.newest(in: transcript, holding: [#""name":"\#(planTool)""#, #""name":"TodoWrite""#], upTo: end) { line in
            for block in ((line["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).reversed() {
                guard let tool = block["name"] as? String, [planTool, "TodoWrite"].contains(tool),
                      let input = block["input"] as? [String: Any] else { continue }
                calls.append((tool, input))
                if input["items"] is [[String: Any]] || input["todos"] is [[String: Any]] { return true }
            }
            return nil
        }
        guard whole == true else { return [] }
        return calls.reversed().reduce(into: []) { $0.apply($1.tool, toolId: "", input: $1.input) }
    }
}

extension [ClaudeTodoItem] {
    /// The Current Tasks 카드's list. Claude Code used to rewrite it whole with TodoWrite; it now
    /// makes one task per TaskCreate and moves it with TaskUpdate (status, or "deleted").
    mutating func apply(_ toolName: String, toolId: String, input: [String: Any]) {
        func items(_ key: String) -> [ClaudeTodoItem]? {
            (input[key] as? [[String: Any]])?.compactMap { item in
                guard let content = item["content"] as? String else { return nil }
                return ClaudeTodoItem(content: content, status: .init(rawValue: item["status"] as? String ?? "") ?? .pending)
            }
        }
        switch toolName {
        case "TodoWrite":
            if let whole = items("todos") { self = whole }
        case "TaskCreate":
            guard let subject = input["subject"] as? String, !contains(where: { $0.createdBy == toolId }) else { return }
            append(ClaudeTodoItem(content: subject, status: .pending, createdBy: toolId))
        case "TaskUpdate":
            guard let taskId = input["taskId"] as? String, let index = firstIndex(where: { $0.taskId == taskId }) else { return }
            if input["status"] as? String == "deleted" {
                remove(at: index)
                return
            }
            if let status = (input["status"] as? String).flatMap(ClaudeTodoItem.TodoStatus.init(rawValue:)) { self[index].status = status }
            if let subject = input["subject"] as? String { self[index].content = subject }
        case ClaudeTodoItem.planTool:
            // "items" rewrites it like TodoWrite; "done" and "start" are step numbers from 1; "advance"
            // finishes the step under way and starts the next.
            if let whole = items("items") {
                self = whole
                return
            }
            if input["advance"] as? Bool == true {
                if let current = firstIndex(where: { $0.status == .inProgress }) { self[current].status = .completed }
                if let next = firstIndex(where: { $0.status == .pending }) { self[next].status = .inProgress }
                return
            }
            for step in input["done"] as? [Int] ?? [] where indices.contains(step - 1) { self[step - 1].status = .completed }
            if let step = input["start"] as? Int, indices.contains(step - 1) { self[step - 1].status = .inProgress }
        default:
            break
        }
    }
}

// MARK: - Entrypoint (input environment)

/// Where the Claude Code input originated, from the JSONL top-level `entrypoint` field.
enum ClaudeEntrypoint: Equatable {
    case terminal   // "cli"
    case desktop    // "claude-desktop"
    case vscode     // "claude-vscode"
    case sdk        // "sdk-ts", "sdk-cli"
    case ssh        // remote server session (never read from JSONL)
    case unknown

    init(raw: String) {
        switch raw {
        case "cli": self = .terminal
        case "claude-desktop": self = .desktop
        case "claude-vscode": self = .vscode
        case "sdk-ts", "sdk-cli", "sdk": self = .sdk
        default: self = .unknown
        }
    }
}

// MARK: - Conversation Message

/// A single conversation message parsed from JSONL (user prompt or assistant text)
struct ClaudeMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }

    let id: UUID
    let role: Role
    let text: String

    init(role: Role, text: String) {
        self.id = UUID()
        self.role = role
        // Out of the JSON reader it converts itself again at every look, and a row looks at how
        // it ends and what it opens with on each redraw: converted once here.
        var text = text
        text.makeContiguousUTF8()
        self.text = text
    }
}

// MARK: - Interactive Input

struct ClaudeInputRequest: Identifiable, Equatable {
    let id: String
    let questions: [AgentInputQuestion]

    /// A tool-less prompt has no transcript id. Distinguish simultaneous and later prompts.
    static var notificationID: String { "notification:" + UUID().uuidString }
    static func isNotification(_ id: String) -> Bool {
        id == "notification" || id.hasPrefix("notification:")
    }

    /// The Claude desktop app's next-step box (`mcp__ccd_turn__wrap_up` with an `ask`). Its
    /// tool result comes back at once, so only the user's next message ends it.
    var isWrapUp = false
    /// The box's explanation above its question.
    var recap: String?
    /// Taken off the desk by the user (`BillWithdrawals`): kept, so 恢复 can bring it back,
    /// but out of everything that shows or counts what waits.
    var withdrawn = false

    /// A box asking the user something, or nil for a plain recap. A button's `line` says what it
    /// leads to: the app gives one to each in a box with three or four of them.
    static func wrapUp(id: String, input: Any?) -> ClaudeInputRequest? {
        // Most boxes with a question carry no `blocked` at all; only `ask` marks one.
        guard let raw = input as? [String: Any], let ask = raw["ask"] as? String,
              !ask.isEmpty else { return nil }
        let options = (raw["actions"] as? [[String: Any]] ?? []).compactMap { action -> AgentInputOption? in
            guard let label = action["label"] as? String else { return nil }
            return AgentInputOption(label: label, description: action["line"] as? String ?? "")
        }
        var request = ClaudeInputRequest(id: id, questions: [
            AgentInputQuestion(header: L("Next step", "Next step", "下一步"), question: ask, options: options)
        ])
        request.isWrapUp = true
        request.recap = raw["recap"] as? String
        return request
    }

    private init(id: String, questions: [AgentInputQuestion]) {
        self.id = id
        self.questions = questions
    }

    init(id: String, input: Any?) {
        self.id = id
        let raw = input as? [String: Any]
        questions = (raw?["questions"] as? [[String: Any]] ?? []).compactMap { question in
            guard let text = question["question"] as? String else { return nil }
            let options = (question["options"] as? [[String: Any]] ?? []).compactMap { option -> AgentInputOption? in
                guard let label = option["label"] as? String else { return nil }
                return AgentInputOption(label: label, description: option["description"] as? String ?? "")
            }
            return AgentInputQuestion(header: question["header"] as? String ?? L("Question", "Question", "问题"),
                                      question: text, options: options,
                                      multiSelect: question["multiSelect"] as? Bool ?? false)
        }
    }
}

// MARK: - Origin

/// Who started a Claude conversation, read off its first prompt (`turnOrigin`). The 세션 줄
/// says so under its name, and a finished one that a schedule or a program started leaves after
/// half an hour (`SessionRetention`).
struct ClaudeOrigin: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// Typed by the user.
        case user
        /// One of the desktop app's schedules.
        case scheduled
        /// The 中台 (Agent 自动化中台) handed it over under a rule, by that rule's name.
        case hub(rule: String)
        /// Another session started it in the app, as a conversation of its own.
        case session
        /// A program ran it (`claude -p`, the SDK): another session's probe, a script.
        case program
    }

    var kind: Kind
    /// The first line of the first prompt: the row's name when the conversation has none.
    var prompt: String?
    /// The name of the session that started it, once found (`StartingSession`).
    var startedBy: String?
    /// When that prompt was written: long before its file in a copy of another conversation.
    var at: Date?

    /// Started by a schedule or a program: finished, it leaves after half an hour.
    var isAutomated: Bool {
        switch kind {
        case .scheduled, .hub, .program: true
        case .user, .session: false
        }
    }

    /// Started by another session or a program: the row looks for which (`StartingSession`).
    var hasStarter: Bool { kind == .session || kind == .program }

    /// The origin in a transcript: its first prompt, within the first megabyte (a pasted image
    /// can make that line longer; such a prompt was typed by the user anyway).
    static func read(file: URL) -> ClaudeOrigin? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        var start = 0
        while data.count < 1024 * 1024 {
            guard let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            data.append(chunk)
            while let newline = data[start...].firstIndex(of: 0x0A) {
                if let origin = read(line: data[start..<newline]) { return origin }
                start = newline + 1
            }
        }
        return nil
    }

    /// From one transcript line: nil unless it is a prompt (not a meta line or a tool's result).
    static func read(line: Data) -> ClaudeOrigin? {
        guard line.range(of: Data(#""type":"user""#.utf8)) != nil,
              line.range(of: Data(#""type":"tool_result""#.utf8)) == nil,
              let json = JSONLine.object(line),
              json["type"] as? String == "user", json["isMeta"] as? Bool != true,
              let message = json["message"] as? [String: Any] else { return nil }
        let text: String
        if let string = message["content"] as? String {
            text = string
        } else if let blocks = message["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        } else {
            return nil
        }
        // Older transcripts have no `turnOrigin`: an SDK entrypoint then says a program ran it.
        let turnOrigin = json["turnOrigin"] as? String
        let kind: Kind
        if turnOrigin == "scheduled" {
            kind = .scheduled
        } else if turnOrigin == "host_synthetic" {
            kind = .session
        } else if turnOrigin == "sdk" || (turnOrigin == nil && (json["entrypoint"] as? String)?.hasPrefix("sdk") == true) {
            kind = hubRule(in: text).map { .hub(rule: $0) } ?? .program
        } else {
            kind = .user
        }
        return ClaudeOrigin(kind: kind, prompt: firstLine(of: text), at: (json["timestamp"] as? String).flatMap(JSONLDate.parse))
    }

    /// Whether `end` is older than the transcript itself, made at `made`: a side chat starts as a
    /// copy of the conversation it was opened from, and such a turn is that one's. Every file is a
    /// little younger than its first prompt: 2.3 s at most, a copy more than a minute (1,115 files,
    /// 2026-12-24).
    static func isCopied(_ end: TurnEnd, from origin: ClaudeOrigin?, file made: Date?) -> Bool {
        made.map { end.at < $0 && origin?.at ?? end.at < $0.addingTimeInterval(-10) } == true
    }

    /// Whether what runs the conversation is on another machine: the Claude app keeps a copy of one
    /// on an SSH host here, in a folder of its own (`ssh-…`), and brings it up to date after a turn.
    static func isElsewhere(_ transcript: URL) -> Bool {
        transcript.deletingLastPathComponent().lastPathComponent.hasPrefix("ssh-")
    }

    /// "Agent 自动化中台按规则「每天 8:30 · field-notes 摘要」把这件活派给你": the rule's name.
    static func hubRule(in text: String) -> String? {
        guard let open = text.range(of: "自动化中台按规则「"),
              let close = text.range(of: "」", range: open.upperBound..<text.endIndex) else { return nil }
        let rule = text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        return rule.isEmpty ? nil : rule
    }

    /// The prompt's first line worth naming it by: past the app's reminders, a wrapper tag (a
    /// schedule's, pasted text's), the part of a reply it quotes and the header a started session's
    /// brief opens with.
    static func firstLine(of text: String) -> String? {
        var text = text
        while let open = text.range(of: "<system-reminder>"),
              let close = text.range(of: "</system-reminder>", range: open.upperBound..<text.endIndex) {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("<"), !line.hasPrefix(">"),
                  !line.hasPrefix("Background (from the session that started this one)") else { continue }
            return line.count > 60 ? String(line.prefix(60)) + "…" : line
        }
        return nil
    }
}

// MARK: - Complete State

/// Complete Claude Code state for display
struct ClaudeCodeState: Equatable {
    var model: String = ""
    var cwd: String = ""
    var entrypoint: ClaudeEntrypoint = .unknown
    /// The session's name: one set with /rename or in the desktop app, else Claude's own.
    var title: String?
    /// Who started the session, read off its first prompt.
    var origin: ClaudeOrigin?
    /// What the 세션 줄 calls the session: its name; else the 中台 rule it came under, or the
    /// first line it was asked. The desktop app's placeholder "New session" is no name.
    var name: String? {
        if let title, !title.isEmpty, title != "New session" { return title }
        if case .hub(let rule) = origin?.kind { return rule }
        return origin?.prompt
    }

    var tokenUsage: ClaudeTokenUsage = ClaudeTokenUsage()

    var activeTools: [ClaudeToolExecution] = []
    var recentTools: [ClaudeToolExecution] = []
    /// Subagents the session started that are still running, oldest first. A background one
    /// keeps working after the turn that started it has ended.
    var subagents: [ClaudeSubagent] = []

    /// Recent conversation messages (user prompts + assistant text), oldest first
    var recentMessages: [ClaudeMessage] = [] {
        // Read once per message: every row and every count on the notch asks for it.
        didSet { readEnding() }
    }
    /// It has used no tool so far (`SessionStanding.isChat`).
    var isChat = false {
        didSet { readEnding() }
    }
    private(set) var ending = SessionStanding.Ending.plain
    private mutating func readEnding() { ending = SessionStanding.ending(of: lastReply, inChat: isChat) }
    /// When the user last put away what this session asks (`BillWithdrawals`).
    var putAwayAt: Date?

    var todos: [ClaudeTodoItem] = []

    var lastUpdateTime: Date?

    /// Unanswered questions as the transcript has them, withdrawn ones too.
    var inputRequests: [ClaudeInputRequest] = []
    /// Questions waiting for answers, separate from tool execution approval. The next-step box
    /// of a turn that ended 收尾了 isn't one: it only offers something further (`nextStep`).
    var pendingInputRequests: [ClaudeInputRequest] {
        inputRequests.filter { !$0.withdrawn && !($0.isWrapUp && ending == .finished) }
    }
    /// The next-step box on the desk, whether it asks or only offers: what the 세션 화면 shows.
    var nextStep: ClaudeInputRequest? { inputRequests.first { $0.isWrapUp && !$0.withdrawn } }
    var isAwaitingInput: Bool { !pendingInputRequests.isEmpty }
    /// A question asked in the middle of a turn (not the next-step box a finished turn leaves).
    var asksMidTurn: Bool { pendingInputRequests.contains { !$0.isWrapUp } }
    var standing: SessionStanding {
        if needsPermission || asksMidTurn { return .blocked }
        if isActive { return .working }
        if !pendingInputRequests.isEmpty { return .asked }
        // 没收尾：等你…, or a closing question: its turn is over, the matter waits on the user. A
        // program's (`claude -p`) says it to the program that ran it.
        if origin?.kind != .program,
           SessionStanding.stillAsks(ending, saidAt: ended?.at ?? lastUpdateTime, putAwayAt: putAwayAt) { return .asked }
        return .done
    }
    private var lastReply: String? { recentMessages.last.flatMap { $0.role == .assistant ? $0.text : nil } }
    /// Done by its own word (收尾了): the rows 关闭所有已收尾的 closes. A closing box alone isn't
    /// that word: a discussion ends in one too. Nor is it when a later turn stopped short of an end.
    var isSettled: Bool { standing == .done && ending == .finished && ended?.stoppedShort != true }
    /// What a row at rest says of the last turn: the next step it asks about, else what its
    /// reply says is left open, else its closing box's recap, else the first line of its last reply.
    var result: String? {
        if let ask = pendingInputRequests.first(where: \.isWrapUp)?.questions.first?.question { return ask }
        if let line = ending.line { return line }
        if let recap, !recap.isEmpty { return recap }
        return lastReply.flatMap(SessionStanding.headline)
    }

    /// The next-step box of a turn that is still being written. Claude makes the box before
    /// its closing message, but the app draws it once the turn has ended, so it joins
    /// `inputRequests` only then.
    var stagedWrapUp: ClaudeInputRequest?
    /// The turn ends on a next-step box that asks and is on the desk, or about to be.
    var endsOnNextStep: Bool {
        ending != .finished && (stagedWrapUp ?? nextStep)?.withdrawn == false
    }
    /// The closing box's recap of the last turn, until the user's next message.
    var recap: String?

    mutating func showStagedWrapUp() {
        guard let box = stagedWrapUp else { return }
        stagedWrapUp = nil
        if !inputRequests.contains(where: { $0.id == box.id }) { inputRequests.append(box) }
    }

    /// The message that ended the last turn (its lines all have its id), until something follows it.
    var closingMessage: String?
    /// The last turn's finish, not told yet: a subagent was still at work as it ended, and its report
    /// starts the next turn. Until that one speaks, or the process stands idle, the session is at work:
    /// up to 107 s pass between the two, and it read as finished meanwhile (435 times in 45 days, 2026-12-25).
    var heldTurn: CompletedTurn?

    /// The last turn is behind, and the box it left with it: the user wrote, or another turn began,
    /// whoever started it.
    mutating func leaveLastTurn() {
        inputRequests.removeAll { $0.isWrapUp }
        stagedWrapUp = nil
        recap = nil
        closingMessage = nil
    }

    /// A tool's result is in: from the running ones to the finished ones.
    mutating func finishTool(_ id: String, at date: Date) {
        inputRequests.removeAll { $0.id == id && !$0.isWrapUp }
        guard let index = activeTools.firstIndex(where: { $0.id == id }) else { return }
        var tool = activeTools.remove(at: index)
        tool.endTime = max(date, tool.startTime)
        recentTools.insert(tool, at: 0)
        if recentTools.count > 10 { recentTools.removeLast() }
    }

    var ended: TurnEnd?
    /// How the turn will have ended if nothing more is written: at the error that came in place
    /// of the reply, or broken off. Whether it did shows later (`settleEnds`).
    var unsettled: TurnEnd?
    /// Its last line is a background task's note, left for the next turn to read. Most start one
    /// (174 of 201 in 45 days); until something follows, it answers nothing and nothing has begun.
    var endsOnTaskNote = false

    /// What Claude Code writes in the user's name when a turn is stopped with Esc. There and at
    /// the start of the text only: the words were looked for in replies and in tools' output too,
    /// and a session reading a file or a log that has them was taken for one that was stopped
    /// (40 such lines in 1016 transcripts, 2026-12-21; all 88 real ones read as above).
    static let interruptionMark = "[Request interrupted by user"

    /// What a transcript line says of the turn: a reply ends it, any other message goes on with
    /// it. Meta lines, Claude Code's own ("No response requested."), a command typed at it (/model)
    /// and what a background task left for the next turn to read say nothing.
    mutating func noteEnd(_ line: [String: Any], at date: Date) {
        guard let message = line["message"] as? [String: Any], line["isMeta"] as? Bool != true,
              line["queueTranscriptOnly"] as? Bool != true, !Self.isCommand(line) else { return }
        if line["isApiErrorMessage"] as? Bool == true {
            unsettled = TurnEnd(at: date, failed: true)
        } else if Self.isPlaceholder(line) {
            // Woken by a task's note, it chose to say nothing.
            if line["closesQuietTurn"] as? Bool == true { unsettled = nil }
        } else {
            ended = TurnEnd.claude(message, at: date)
            unsettled = ended == nil && Self.leavesOpen(line, message) ? .brokenOff(at: date) : nil
        }
    }

    /// Whether a line can say anything to `noteEnd`, by its bytes: parsing them all takes too long.
    static func speaksOfTurn(_ line: UnsafeRawBufferPointer) -> Bool {
        func has(_ mark: StaticString) -> Bool {
            memmem(line.baseAddress, line.count, mark.utf8Start, mark.utf8CodeUnitCount) != nil
        }
        return !line.starts(with: JSONLTail.requestDump)
            && (has(#""role":"assistant""#) || has(#""role":"user""#))
            && !has(#""isMeta":true"#) && !has(#""isCompactSummary":true"#) && !has(#""queueTranscriptOnly":true"#)
    }

    /// Whether a turn whose last line this is was still under way, as the Claude app judges it
    /// too when it goes on with those it cut (read in its 20.1351.0, 2026-12-24).
    private static func leavesOpen(_ line: [String: Any], _ message: [String: Any]) -> Bool {
        guard message["role"] as? String == "user" else {
            // Any other reason ends it, with words or without.
            return [nil, "tool_use", "pause_turn"].contains(message["stop_reason"] as? String)
        }
        // A tool that ends the turn, without a word.
        let mark = ((line["mcpMeta"] as? [String: Any])?["_meta"] as? [String: Any])?["claude/endTurn"]
        if mark as? Bool == true { return false }
        // The same line comes when the app is quit in the middle of the turn, with this mark.
        if opens(message, with: [interruptionMark]) { return line["interruptedByShutdown"] as? Bool == true }
        // Typed at Claude Code itself (!ls) and what that printed.
        return !opens(message, with: ["<bash-"])
    }

    /// A command with a slash, or what it printed, and nothing beside it. A skill's words come in a
    /// line of their own, written with it. Claude answers `!ls` like any message, and /goal with words,
    /// whose line says it begins a turn (`turnOrigin`). What the user says after /model can come in one
    /// message with it (57 times in 45 days, 2026-12-25): theirs, then.
    static func isCommand(_ line: [String: Any]) -> Bool {
        guard line["turnOrigin"] == nil, let message = line["message"] as? [String: Any],
              message["role"] as? String == "user" else { return false }
        let marks = ["<command-", "<local-command-"]
        if let text = message["content"] as? String { return marks.contains(where: text.hasPrefix) }
        let parts = (message["content"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "" }
        return parts.allSatisfy { text in (marks + ["<system-reminder>"]).contains(where: text.hasPrefix) }
            && opens(message, with: marks)
    }

    /// Whether a line in the user's name has something in it that was sent: words, or a picture alone.
    static func isSaid(_ message: [String: Any]) -> Bool {
        message["content"] is String
            || (message["content"] as? [[String: Any]] ?? []).contains { ["text", "image"].contains($0["type"] as? String) }
    }

    /// Claude Code's note that a Stop hook of the user's sent Claude back to work: the turn that had
    /// just ended goes on, and its box still stands in the Claude app. Taken for another turn, the
    /// words that followed lost 6 boxes with a question in 56 days (2026-12-25).
    static func isSentOn(_ line: [String: Any]) -> Bool {
        line["isMeta"] as? Bool == true
            && ((line["message"] as? [String: Any])?["content"] as? String)?.hasPrefix("Stop hook feedback:") == true
    }

    /// Claude Code's own line in Claude's name, with nothing in it: "No response requested." An error
    /// that came in place of a reply is one too, and says something.
    static func isPlaceholder(_ line: [String: Any]) -> Bool {
        (line["message"] as? [String: Any])?["model"] as? String == "<synthetic>" && line["isApiErrorMessage"] as? Bool != true
    }

    private static func opens(_ message: [String: Any], with marks: [String]) -> Bool {
        let parts = (message["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        return ([message["content"] as? String].compactMap { $0 } + parts).contains { text in marks.contains(where: text.hasPrefix) }
    }

    /// True when Claude is waiting for user permission to execute a tool
    var needsPermission: Bool = false

    /// True when Claude is actively generating a response (thinking)
    var isThinking: Bool = false

    /// When the current turn started (set on user/assistant activity, cleared on end_turn).
    /// nil = no turn in progress. Keeps the active indicator alive across silent
    /// thinking gaps where no JSONL is written.
    var turnStartTime: Date?

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when the session is actively processing (thinking, running tools, or waiting
    /// on its subagents)
    var isActive: Bool { turnStartTime != nil || isThinking || hasActiveTools || !subagents.isEmpty || heldTurn != nil }
}
