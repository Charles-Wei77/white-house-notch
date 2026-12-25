"""Run the actual approval queue with isolated managers and in-memory hook replies."""
import subprocess
import tempfile
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ClangNotch"
center = (app / "Core/Permission/PermissionRequestCenter.swift").read_text()
# Run the real question and Stop paths with no desktop, a clipboard of their own, and no notifications.
assert "NSPasteboard.general" in center
swift = center.replace("NSPasteboard.general", 'NSPasteboard(name: NSPasteboard.Name("clangnotch-routing-checks"))')
brief = (app / "Core/WhiteHouse/PresidentsBrief.swift").read_text()
manager = (app / "Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
codex = (app / "Core/Codex/CodexManager.swift").read_text()
def taken(start, manager=manager):
    """One piece of the real session manager, opened up for the checks."""
    begin = manager.index(start)
    return manager[begin:manager.index("\n    }", begin) + len("\n    }")].replace("private ", "") + "\n"
swift += """
@MainActor final class Brief {
    var flashes: [String] = []
    var toast: String?
    func flash(_ message: String, answered: String? = nil) { flashes.append(message); toast = message; self.answered = answered }
""" + brief[brief.index("    private var answered: String?"):brief.index("    func answerCodex(")] + brief[brief.index("    func decide(_ item:"):brief.index("    /// The same places the notch goes")] + """
}
""" + brief[brief.index("extension PermissionRequestItem {"):brief.index("/// What a waiting session asks")] + """
enum DemoMode { static let isActive = false }
enum HookInstall { static let allowed = false }
class DemoDriver {
    static let shared = DemoDriver()
    func answer(sessionId: String) {}
    func answerNextStep(sessionId: String) {}
}
enum RealSendLog { static func write(_ s: String) {} }
@MainActor enum ComposerSender {
    struct Target { let link = URL(fileURLWithPath: "/fixture"); let session: String }
    enum Outcome { case sent, cancelled, notVerified(log: String, note: String), failed(note: String, inComposer: Bool?), unsure(note: String) }
    /// How the next one ends once it is in the composer, when not as sent.
    static var ends: Outcome?
    static var beforeRelease: (() -> Void)?
    static var sent: [String] = []
    /// How many of the next tries don't get as far as the composer.
    static var misses = 0
    static func ensureTrusted() -> Bool { true }
    nonisolated(unsafe) static var reachable = true
    nonisolated static func claudeTarget(desktopSession: String) -> Target? { reachable ? Target(session: desktopSession) : nil }
    static func send(_ text: String, to: Target, release: () -> Bool) async -> Outcome {
        beforeRelease?()
        if misses > 0 { misses -= 1; return .notVerified(log: "fixture", note: "Claude 没切到这个会话") }
        guard release() else { return .cancelled }
        sent.append(text)
        defer { ends = nil }
        return ends ?? .sent
    }
}
func L(_ k: String, _ e: String, _ c: String? = nil) -> String { e }
func debugLog(_ text: @autoclosure () -> String) {}
class AppSettings {
    static let shared = AppSettings()
    var experimentalClaudeNextStepAnswers = true
    var showSourceClaudeCode = true, showSourceCodex = true, permissionAllowFlagged = false, permissionAllowUnread = false
}
class UICoordinator { static let shared = UICoordinator(); var isVisible = true }
@MainActor enum NotchSounds {
    static var rung: [String?] = []
    static func playAttention(for sessionId: String?) { rung.append(sessionId) }
}
// The real gate, on a made-up screen: `check` says whether the session's conversation is on it.
extension AttentionGate {
    static var check: (() async -> Bool)?
    static func look() async -> Set<String> { await check?() == true ? ["conversation"] : [] }
    static let shared = AttentionGate(lookEvery: .milliseconds(5)) { _ in await look() }
    static func conversation(for: AgentKind, sessionId: String?) -> String? { check == nil ? nil : "conversation" }
}
class ClaudeCodeManager: ObservableObject {
    static let shared = ClaudeCodeManager()
    struct State {
        var pendingInputRequests: [ClaudeInputRequest] = []; var recentTools: [ClaudeToolExecution] = []
        var activeTools: [ClaudeToolExecution] = []
        var needsPermission = false
        var recentMessages: [ClaudeMessage] = []
        /// The turn's last message is in.
        var ended: Date? = Date()
        var nextStep: ClaudeInputRequest? { pendingInputRequests.first(where: \\.isWrapUp) }
    }
    // Claude Code's registry, in a folder of our own, read and followed by the app's real code.
    let registryDir = FileManager.default.temporaryDirectory.appendingPathComponent("registry-" + UUID().uuidString)
    var sessionJSONLPaths = ["claude": "/claude"]
    var dismissedPermissions: [String: Date] = [:]
    func syncStateIfSelected(_ sessionId: String) {}
    func updateSessionsNeedingPermission() {}
""" + "".join(taken(start) for start in [
    "    private struct LiveSessionRecord", "    nonisolated private static func liveSessionRecords(",
    "    nonisolated private static func isApproval(", "    nonisolated private static func isProcessRunning(",
    "    private func followPermissionPrompts(", "    func keepsAskingPermission(", "    func dismissPermission("]) + """
    @Published var sessionStates = ["claude": State()]
    func sessionId(forTranscript path: String) -> String? { path == "/claude" ? "claude" : nil }
    var remoteId: String?
    func remoteSessionId(conversation: String) -> String? { remoteId }
    var boxesShown = 0
    func showStagedWrapUp(for id: String) { boxesShown += 1 }
    func desktopAppSession(for id: String) -> String? { id }
    func dismissInputRequest(id: String) {}
}
class CodexManager: ObservableObject {
    static let shared = CodexManager()
    let availableSessions = [CodexSession(id:"s", cwd:"/", timestamp:Date(), jsonlFile:URL(fileURLWithPath:"/.codex/current"))]
    @Published var sessionStates = ["s": CodexState()]
""" + taken("    func followPermissions(", codex) + """
}
@main struct RoutingChecks {
    @MainActor static func main() async throws {
        var log: [String] = []
        AttentionLog.write = { log.append($0) }
        let center = PermissionRequestCenter.shared
        let manager = CodexManager.shared
        let registry = ClaudeCodeManager.shared.registryDir
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: registry) }
        var answers: [String] = []
        var count = 0
        var observed = 0
        let watch = center.$queue.sink { observed += $0.count }
        defer { watch.cancel() }
        func request(_ path: String = "/.codex/current", mode: String = "default",
                     session: String = "s", turn: String = "t", command: String = "git status", tool: String = "Bash") {
            var hook: [String:Any] = ["hook_event_name":"PermissionRequest", "permission_mode":mode,
                "session_id":session, "tool_name":tool, "transcript_path":path, "tool_input":["command":command]]
            if path != "/claude" { hook["turn_id"] = turn }
            let reply = HookReply { data in
                answers.append(data.map { String(decoding:$0,as:UTF8.self) } ?? "pass")
            }
            center.receive(try! JSONSerialization.data(withJSONObject:hook), reply:reply)
        }
        manager.sessionStates["s"]?.isTurnInProgress = true
        manager.sessionStates["s"]?.permissionTurnID = "t"
        request()
        request(tool:"mcp__example__write")
        manager.sessionStates["s"]?.userReviewsPermissions = true
        request(session:"other")
        request(turn:"old")
        request(turn:"")
        request("/.codex/unknown")
        request(command:"sudo echo example")
        request(command:String(repeating:"x", count:20001))
        request(command:"*** Update File: test.txt\\n" + String(repeating:"x", count:20001), tool:"apply_patch")
        for mode in ["auto","dontAsk","bypassPermissions","unknown"] { request("/claude", mode:mode) }
        for _ in 0..<200 where answers.count < 13 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(observed == 0 && answers == Array(repeating:"pass",count:13),
                     "A skipped hook must not flash, wait, allow or deny")
        precondition(NotchSounds.rung.isEmpty, "Nor ring: Codex's own reviewer may answer these")
        request("/claude", command:"sudo echo example")
        request("/claude", command:String(repeating:"x", count:20001))
        precondition(observed == 0 && answers.count == 15 && answers.suffix(2) == ["pass", "pass"] && NotchSounds.rung == ["claude", "claude"],
                     "One that no card may allow goes back to Claude's own prompt, with a ring: it waits on the user all the same")
        NotchSounds.rung = []
        request(command:"one\\ntwo\\nthree\\nfour")
        precondition(center.queue.count == 1 && !center.queue[0].text.isWhole)
        precondition(manager.sessionStates["s"]?.standing == .blocked, "While its card is up, a Codex permission waits on the user in the list too")
        let desk = Brief(), id = center.queue[0].id, replied = answers.count
        desk.decide(center.queue[0], allow: true)
        precondition(center.queue.count == 1 && answers.count == replied && desk.flashes.last == "未处理，请回原会话确认",
                     "The brief cuts a long one, so it can't be allowed there")
        precondition(center.decide(id, .allow) && answers.last!.contains("allow"))
        precondition(manager.sessionStates["s"]?.standing == .working, "Answered, it goes on")
        precondition(!center.decide(id, .deny))
        request()
        let stale = center.queue[0].id
        manager.sessionStates["s"]?.userReviewsPermissions = false
        precondition(!center.decide(stale, .allow) && answers.last == "pass")
        manager.sessionStates["s"]?.userReviewsPermissions = true
        request()
        manager.sessionStates["s"]?.isTurnInProgress = false
        for _ in 0..<100 where !center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.queue.isEmpty && answers.last == "pass", "Completed turns must leave the queue")
        request("/claude", mode:"acceptEdits")
        precondition(center.decide(center.queue[0].id, .deny) && answers.last!.contains("deny"))
        request("/claude", mode:"auto", tool:"AskUserQuestion")
        precondition(center.answerableQuestionSessions.contains("claude") && center.queue.isEmpty)
        let claude = ClaudeCodeManager.shared
        let input = ["questions": [["question": "去哪里？", "options": [["label": "上海"]]]]]
        let current = ClaudeInputRequest(id: "new", input: input)
        claude.sessionStates["claude"]?.pendingInputRequests = [current]
        let hook: [String: Any] = ["tool_name": "AskUserQuestion", "transcript_path": "/claude",
                                   "tool_input": input, "tool_use_id": current.id]
        var delivered: Data?
        let question = HookReply { delivered = $0 }
        center.receive(try JSONSerialization.data(withJSONObject: hook), reply: question)
        precondition(answers.count == 20 && answers.last == "pass", "The superseded question is released")
        center.answerQuestion(sessionId: "claude", request: ClaudeInputRequest(id: "old", input: input), answers: ["去哪里？": "上海"])
        precondition(question.isOpen && delivered == nil, "A stale click must not approve the next question")
        let brief = Brief()
        brief.answerClaude(sessionId: "claude", request: current, answers: ["去哪里？": "上海"])
        precondition(!question.isOpen && String(decoding: delivered!, as: UTF8.self).contains("上海"))
        // Its card keeps its buttons and its pick until the answer is in the conversation.
        precondition(center.answerableQuestionSessions.isEmpty && center.answeredQuestions == [current.id])
        brief.answerClaude(sessionId: "claude", request: current, answers: ["去哪里？": "北京"])
        precondition(brief.flashes == ["已签署，送回 Claude"] && String(decoding: delivered!, as: UTF8.self).contains("上海"),
                     "The second press of a double click neither fails nor sends")
        let lingering = HookReply { precondition($0 == nil) }
        center.receive(try JSONSerialization.data(withJSONObject: hook), reply: lingering)
        claude.sessionStates["claude"]?.pendingInputRequests = [ClaudeInputRequest(id: "notification", input: nil)]
        for _ in 0..<100 where lingering.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!lingering.isOpen, "An unrelated notification must not keep an answered hook open")
        let early = HookReply { delivered = $0 }
        center.receive(try JSONSerialization.data(withJSONObject: hook), reply: early)
        claude.sessionStates["claude"]?.pendingInputRequests = []
        try await Task.sleep(for: .milliseconds(40))
        precondition(early.isOpen, "An older notification disappearing must not release a new question")
        claude.sessionStates["claude"]?.pendingInputRequests = [current]
        delivered = nil
        precondition(center.answerQuestion(sessionId: "claude", request: current, answers: ["去哪里？": "上海"]) && delivered != nil)
        let before = observed
        AttentionGate.check = { manager.sessionStates["s"]?.userReviewsPermissions = false; return false }
        manager.sessionStates["s"]?.isTurnInProgress = true
        request()
        for _ in 0..<100 where answers.count < 21 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(observed == before && answers.count == 21 && answers.last == "pass", "Re-check after suspension")
        manager.sessionStates["s"]?.userReviewsPermissions = true
        AttentionGate.check = { UICoordinator.shared.isVisible = false; return false }
        request()
        for _ in 0..<100 where answers.count < 22 && center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(observed == before && answers.count == 22 && answers.last == "pass",
                     "A notch hidden during the attention check cannot present an approval")
        AttentionGate.check = nil
        UICoordinator.shared.isVisible = true
        var remoteHook = hook
        remoteHook["session_id"] = "remote"
        remoteHook["clangnotch_host"] = "fixture"
        let hidden = HookReply { precondition($0 == nil) }
        center.receive(try JSONSerialization.data(withJSONObject: remoteHook), reply: hidden)
        UICoordinator.shared.isVisible = false
        claude.remoteId = "claude"
        for _ in 0..<100 where hidden.isOpen && center.answerableQuestionSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!hidden.isOpen && center.answerableQuestionSessions.isEmpty,
                     "A remote question discovered after hiding must go back to Claude")
        UICoordinator.shared.isVisible = true
        let approvalData = try JSONSerialization.data(withJSONObject: [
            "hook_event_name":"PermissionRequest", "permission_mode":"default",
            "tool_name":"Bash", "transcript_path":"/claude", "tool_use_id":"bash-1",
            "tool_input":["command":"git status"]
        ] as [String: Any])
        func finished(_ id: String) -> ClaudeToolExecution {
            ClaudeToolExecution(id: id, toolName: "Bash", argument: "git status", startTime: Date(), endTime: Date())
        }
        let doneEarly = HookReply { precondition($0 == nil) }
        AttentionGate.check = {
            claude.sessionStates["claude"]?.recentTools = [finished("bash-1")]
            return false
        }
        center.receive(approvalData, reply: doneEarly)
        for _ in 0..<100 where doneEarly.isOpen && center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!doneEarly.isOpen && observed == before, "An approval completed during the front-window check must not appear")
        AttentionGate.check = nil
        claude.sessionStates["claude"]?.recentTools = []
        let pending = HookReply { precondition($0 == nil) }
        center.receive(approvalData, reply: pending)
        precondition(center.queue.count == 1)
        claude.sessionStates["claude"]?.recentTools = [finished("bash-2")]
        try await Task.sleep(for: .milliseconds(50))
        precondition(pending.isOpen && center.queue.count == 1, "A different Bash finishing must not drop this approval")
        claude.sessionStates["claude"]?.recentTools = [finished("bash-1")]
        precondition(!center.decide(center.queue[0].id, .allow) && !pending.isOpen,
                     "An approval completed in Claude must be rechecked before allowing it")
        request("/claude")
        precondition(center.queue.count == 1, "A result from before a hook without an id does not dismiss it")
        claude.sessionStates["claude"]?.recentTools = [finished("bash-3")]
        for _ in 0..<100 where !center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.queue.isEmpty && answers.last == "pass", "The transcript also ends approvals without tool ids")
        // A card shows all of what it would allow, whatever the text looks like.
        func card(_ tool: String, _ input: [String: Any], _ reply: HookReply = HookReply { _ in }) -> PermissionRequestItem {
            let hook: [String: Any] = ["hook_event_name": "PermissionRequest", "permission_mode": "default", "tool_name": tool,
                                       "transcript_path": "/claude", "tool_input": input]
            center.receive(try! JSONSerialization.data(withJSONObject: hook), reply: reply)
            return center.queue.last!
        }
        let patched = "cat <<'E'\\n*** Update File: notes.txt\\nE\\ngit push"
        precondition(card("Bash", ["command": patched]).text.full == patched, "A shell command with a patch's lines in it is no patch")
        let mail = card("mcp__mail__run", ["command": "send", "to": "everyone"]).text.full
        precondition(mail.contains("send") && mail.contains("everyone"), "Of a plug-in's tool every field shows, not its command alone: \\(mail)")
        for item in center.queue { center.decide(item.id, .terminal) }
        // Its hook gone, a card goes, and what is pressed on it a moment before counts for nothing.
        let gone = HookReply { _ in }
        let late = card("Bash", ["command": "git status"], gone)
        gone.connectionClosed()
        precondition(!center.decide(late.id, .allow) && log.last == "allowed: Claude Code Bash permission, but its hook had ended", "Nothing was allowed: \\(log.last!)")
        let left = HookReply { _ in }
        _ = card("Bash", ["command": "git status"], left)
        left.connectionClosed()
        for _ in 0..<100 where !center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.queue.isEmpty && log.last == "taken back: Claude Code Bash permission, its hook has ended", "Answered in Claude, its card goes")
        count = answers.count
        request("/claude", tool: "ExitPlanMode")
        precondition(center.queue.isEmpty && answers.count == count + 1 && answers.last == "pass", "A plan is approved in its own window")
        // The conversation on screen: its approval is answered there, never allowed or denied from here.
        claude.sessionStates["claude"]?.recentTools = []
        var isInFront = true
        AttentionGate.check = { isInFront }
        let shownBefore = observed
        let inFront = HookReply { precondition($0 == nil) }
        center.receive(approvalData, reply: inFront)
        for _ in 0..<100 where inFront.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!inFront.isOpen && observed == shownBefore && NotchSounds.rung == ["claude"],
                     "An approval whose conversation is on screen rings once and goes back without a card")
        isInFront = false
        let opened = HookReply { precondition($0 == nil) }
        center.receive(approvalData, reply: opened)
        for _ in 0..<100 where center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(30))
        precondition(opened.isOpen && center.queue.count == 1, "From another conversation it comes down and waits")
        isInFront = true
        for _ in 0..<100 where opened.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!opened.isOpen && center.queue.isEmpty && NotchSounds.rung.count == 1,
                     "Opening its conversation hands it back, quietly")
        AttentionGate.check = nil
        // Claude's automatic modes. Whether the user is asked at all is in its registry: only a
        // prompt that stays open comes down.
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let file = claude.registryDir.appendingPathComponent("\\(pid).json")
        func says(_ status: String, _ waitingFor: String? = nil, since: Date = Date()) {
            var record: [String: Any] = ["pid": pid, "sessionId": "claude", "status": status, "statusUpdatedAt": since.timeIntervalSince1970 * 1000]
            record["waitingFor"] = waitingFor
            try! JSONSerialization.data(withJSONObject: record).write(to: file)
            claude.followPermissionPrompts(ClaudeCodeManager.liveSessionRecords(in: claude.registryDir)!)
        }
        var marked: Bool { claude.sessionStates["claude"]!.needsPermission }
        func answered(after count: Int) async throws -> Bool {
            for _ in 0..<600 where answers.count == count { try await Task.sleep(for: .milliseconds(5)) }
            return answers.count == count + 1
        }
        let quiet = observed
        says("busy")
        count = answers.count
        let asked = Date()
        request("/claude", mode: "bypassPermissions")
        let refused = try await answered(after: count)
        precondition(refused && answers.last == "pass" && Date().timeIntervalSince(asked) < 1,
                     "A command nobody is asked about goes back at once: Claude Code holds its own refusal for the hook")
        says("waiting", "permission prompt")
        count = answers.count
        request("/claude", mode: "auto", tool: "mcp__mail__send")
        try await Task.sleep(for: .milliseconds(600))
        precondition(answers.count == count, "Held while it is open")
        says("busy")
        let settled = try await answered(after: count)
        precondition(settled && answers.last == "pass" && observed == quiet && !marked, "Nor does one the app answers by itself flash a card")
        says("waiting", "input needed", since: Date(timeIntervalSinceNow: -5))
        precondition(!marked, "A question is not an approval")
        let openedAt = Date()
        says("waiting", "permission prompt", since: openedAt)
        precondition(!marked, "Nor is one that may still be answered by the app")
        request("/claude", mode: "auto", tool: "mcp__ccd_directory__change_directory")
        try await Task.sleep(for: .milliseconds(500))
        try Data("{".utf8).write(to: file) // caught while Claude Code rewrites it
        try await Task.sleep(for: .milliseconds(200))
        says("waiting", "permission prompt", since: openedAt)
        precondition(observed == quiet)
        for _ in 0..<600 where center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        says("waiting", "permission prompt", since: openedAt)
        precondition(center.queue.first?.mode == "auto" && marked, "One that waits on the user comes down")
        precondition(center.decide(center.queue[0].id, .allow) && answers.last!.contains("allow") && !marked)
        claude.followPermissionPrompts(ClaudeCodeManager.liveSessionRecords(in: claude.registryDir)!)
        precondition(!marked, "Answered from here, its mark stays away though the record is a moment behind")
        // The app's own request for the screen: the record says nothing of it, its running tool does.
        let screen = "mcp__computer-use__request_access"
        func runs(since: Date?) {
            claude.sessionStates["claude"]!.activeTools = since.map { [ClaudeToolExecution(id: "screen", toolName: screen, argument: nil, startTime: $0)] } ?? []
            says("busy")
        }
        let unasked = observed
        count = answers.count
        request("/claude", mode: "auto", tool: screen)
        runs(since: Date())
        precondition(!marked)
        runs(since: nil)
        let granted = try await answered(after: count)
        precondition(granted && answers.last == "pass" && observed == unasked && !marked, "Granted before, it asks nobody")
        for mode in ["auto", "default"] {
            request("/claude", mode: mode, tool: screen)
            runs(since: Date())
            for _ in 0..<600 where center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            says("busy")
            precondition(center.queue.first?.isAskedByTheApp == true && marked, "One that waits on the user comes down")
            center.decide(center.queue[0].id, .terminal)
            precondition(answers.last == "pass" && marked, "And shows as waiting until it is answered in the app")
            runs(since: nil)
            precondition(!marked)
        }
        // The card goes, the mark follows the prompt: × takes both.
        func waitsAgain() async throws {
            let since = Date()
            try await Task.sleep(for: .seconds(2.1))
            says("waiting", "permission prompt", since: since)
        }
        try await waitsAgain()
        request("/claude")
        center.decide(center.queue[0].id, .terminal)
        precondition(answers.last == "pass" && marked, "Left to its own prompt, the request still shows as waiting")
        says("busy")
        precondition(!marked, "Answered there, it no longer does")
        try await waitsAgain()
        precondition(marked)
        request("/claude")
        request("/claude", command: "git log")
        center.close(center.queue[0])
        precondition(answers.last == "pass" && marked, "Another card of the session is still up")
        center.close(center.queue[0])
        precondition(answers.last == "pass" && !marked, "× on the last card takes the mark along")
        says("busy")
        // The box waits for the turn's last message, which says whether it asks (红) or only
        // offers something further (收尾了): shown before it, every finished turn flashed red.
        claude.sessionStates["claude"]?.ended = nil
        let tooEarly = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: tooEarly)
        try await Task.sleep(for: .milliseconds(300))
        precondition(claude.boxesShown == 0 && tooEarly.isOpen, "The last message isn't in yet")
        claude.sessionStates["claude"]?.ended = Date()
        for _ in 0..<100 where claude.boxesShown == 0 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(claude.boxesShown > 0, "Now it is")
        for _ in 0..<600 where tooEarly.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!tooEarly.isOpen, "With no box on the desk the hook goes back")
        let box = ClaudeInputRequest.wrapUp(id: "box", input: ["ask": "下一步", "actions": [["label": "继续", "line": "接着做第二节"], ["label": "停"]]])!
        claude.sessionStates["claude"]?.pendingInputRequests = [box]
        // Its buttons light up only when an answer can reach the conversation: a pick must not be
        // the first to find out that it can't.
        ComposerSender.reachable = false
        let unreachable = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: unreachable)
        try await Task.sleep(for: .milliseconds(60))
        precondition(unreachable.isOpen && center.answerableNextStepSessions.isEmpty, "No target, no buttons")
        ComposerSender.reachable = true
        let stop = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: stop)
        for _ in 0..<100 where unreachable.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.answerableNextStepSessions.contains("claude"))
        let old = ClaudeInputRequest.wrapUp(id: "old", input: ["ask": "旧题", "actions": [["label": "旧答案"]]])!
        brief.answerNextStep(sessionId: "claude", request: old, option: old.questions[0].options[0])
        try await Task.sleep(for: .milliseconds(30))
        precondition(stop.isOpen && ComposerSender.sent.isEmpty, "An old next-step click must not reach a new box")
        precondition(!brief.flashes.contains("已签署：旧答案"), "No success for a stale click")
        precondition(!center.replyNextStep(sessionId: "claude", requestId: "old", text: "旧答案") && stop.isOpen && ComposerSender.sent.isEmpty,
                     "Nor from the notch, which asks the centre itself")
        var onTheWay: [String: String] = [:]
        ComposerSender.beforeRelease = {
            precondition(center.answerableNextStepSessions.isEmpty && center.openNextSteps == ["claude"], "Its card keeps its buttons while the answer goes in")
            onTheWay = center.nextStepsOnTheWay
        }
        brief.replyNextStep(sessionId: "claude", request: box, text: "继续")
        precondition(brief.flashes.last == "正在送回 Claude", "On its way, and no success before delivery")
        precondition(!center.replyNextStep(sessionId: "claude", requestId: box.id, text: "停"), "A second one waits for the first")
        for _ in 0..<100 where ComposerSender.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        ComposerSender.beforeRelease = nil
        precondition(!stop.isOpen && ComposerSender.sent == ["继续"])
        precondition(onTheWay == ["claude": "继续"] && center.nextStepsOnTheWay.isEmpty && center.openNextSteps.isEmpty)
        precondition(brief.flashes.last == "已批示，送回 Claude")
        for option in box.questions[0].options {
            let pressed = HookReply { precondition($0 == nil) }
            center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: pressed)
            for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            brief.answerNextStep(sessionId: "claude", request: box, option: option)
            for _ in 0..<100 where pressed.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        }
        precondition(ComposerSender.sent == ["继续", "继续\\n接着做第二节", "停"], "A button sends what a press in the app does: its label, and its line under it")
        ComposerSender.sent = ["继续"]
        let later = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: later)
        for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.answerableNextStepSessions.contains("claude"))
        ComposerSender.beforeRelease = { claude.sessionStates["claude"]?.pendingInputRequests = [] }
        center.replyNextStep(sessionId: "claude", requestId: box.id, text: "已在应用里答过")
        for _ in 0..<100 where later.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!later.isOpen && ComposerSender.sent == ["继续"], "Question ended while switching apps")
        // The line about an answer that didn't go in is there as long as it is true, and no longer.
        try await Task.sleep(for: .milliseconds(40))
        precondition(center.deliveryNote?.contains("已经不在等") == true, "With the question gone already, it is there to be read")
        ComposerSender.beforeRelease = nil
        for again in [true, false] {
            claude.sessionStates["claude"]?.pendingInputRequests = [box]
            ComposerSender.misses = 1
            let missed = HookReply { precondition($0 == nil) }
            center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: missed)
            for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            center.replyNextStep(sessionId: "claude", requestId: box.id, text: "继续")
            for _ in 0..<100 where center.deliveryNote?.contains("没切到") != true { try await Task.sleep(for: .milliseconds(5)) }
            claude.sessionStates["claude"]?.recentTools = [finished("bash-4")]
            try await Task.sleep(for: .milliseconds(40))
            precondition(missed.isOpen && center.deliveryNote?.contains("没切到") == true, "It waits to be read, and the box for another try")
            if again {
                precondition(center.replyNextStep(sessionId: "claude", requestId: box.id, text: "继续") && center.deliveryNote == nil, "Being sent again")
                for _ in 0..<100 where missed.isOpen { try await Task.sleep(for: .milliseconds(5)) }
                precondition(ComposerSender.sent.last == "继续" && ComposerSender.sent.count == 2)
            }
            claude.sessionStates["claude"]?.pendingInputRequests = []
            for _ in 0..<100 where center.deliveryNote != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(center.deliveryNote == nil, "Sent on a second try, or answered in Claude: 没送到 is no longer so")
        }
        // Pressed, but whether it went out can't be told: the conversation says, by the user's own line.
        // Without one 5 s on it didn't, and the note says where the words are. That the box has gone
        // says nothing: Claude quitting takes it along.
        for (ends, comes, words) in [(ComposerSender.Outcome.unsure(note: "可能没发出"), "their line", nil), (.unsure(note: "可能没发出"), "nothing", "按回车"),
                                     (.unsure(note: "可能没发出"), "its end", "没有就按 ⌘V"), (.failed(note: "切到了别的会话", inComposer: false), "nothing", "按 ⌘V 发送"),
                                     (.failed(note: "切到了别的会话", inComposer: nil), "nothing", "没有就按 ⌘V")] {
            claude.sessionStates["claude"]?.recentMessages = [ClaudeMessage(role: .user, text: "问"), ClaudeMessage(role: .assistant, text: "答")]
            claude.sessionStates["claude"]?.pendingInputRequests = [box]
            let hook = HookReply { precondition($0 == nil) }
            center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: hook)
            for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
            ComposerSender.ends = ends
            center.replyNextStep(sessionId: "claude", requestId: box.id, text: "继续")
            for _ in 0..<100 where hook.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            try await Task.sleep(for: .milliseconds(300))
            if comes == "their line" { claude.sessionStates["claude"]?.recentMessages.append(ClaudeMessage(role: .user, text: "继续")) }
            if comes != "nothing" { claude.sessionStates["claude"]?.pendingInputRequests = [] }
            for _ in 0..<700 where !center.nextStepsOnTheWay.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            precondition(words == nil ? center.deliveryNote == nil : center.deliveryNote?.contains(words!) == true, "\\(ends), \\(comes): \\(center.deliveryNote ?? "no line")")
            claude.sessionStates["claude"]?.pendingInputRequests = []
            if comes == "its end", let note = center.deliveryNote { center.noteWasSeen(note) }
            for _ in 0..<100 where center.deliveryNote != nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        // With Claude switched off, its question goes straight back, and one already held goes too.
        claude.sessionStates["claude"]?.pendingInputRequests = [current]
        let held = HookReply { precondition($0 == nil) }, off = HookReply { precondition($0 == nil) }
        center.receive(try JSONSerialization.data(withJSONObject: hook), reply: held)
        try await Task.sleep(for: .milliseconds(40))
        precondition(held.isOpen)
        AppSettings.shared.showSourceClaudeCode = false
        claude.sessionStates["claude"]?.recentTools = [finished("bash-5")]
        for _ in 0..<100 where held.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        center.receive(try JSONSerialization.data(withJSONObject: hook), reply: off)
        precondition(!held.isOpen && !off.isOpen && center.answerableQuestionSessions.isEmpty)
        AppSettings.shared.showSourceClaudeCode = true
        // Every card that came down has a line for how it ended: nothing is allowed unseen.
        func lines(_ starts: String...) -> Int { log.filter { line in starts.contains { line.hasPrefix($0) } }.count }
        precondition(lines("queued: ") > 10 && lines("queued: ") == lines("allowed: ", "denied: ", "taken back: "), log.joined(separator: "\\n"))
        precondition(lines("allowed: ") == answers.filter { $0.contains("allow") }.count + 1, "One more was pressed after its hook had ended")
        print("PASS: 21 hook cases, automatic modes by the registry, a conversation on screen, stale and current question and next-step answers")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="approval-queue-") as folder:
    main = Path(folder) / "RoutingChecks.swift"
    main.write_text(swift)
    # A hook that ends by itself: its connection closes.
    server = Path(folder) / "HookHTTPServer.swift"
    server.write_text((app / "Core/Hooks/HookHTTPServer.swift").read_text()
                      .replace("fileprivate func connectionClosed()", "func connectionClosed()"))
    sources = [app / "Models/AgentInputModels.swift", app / "Models/CodexModels.swift", app / "Models/ClaudeCodeModels.swift",
               app / "Models/JSONLLineBuffer.swift", app / "Core/Permission/PermissionText.swift", app / "Core/Permission/PermissionRisk.swift",
               server, app / "Core/Attention/AttentionGate.swift",
               app / "Core/Helpers/MacPermission.swift"]
    binary = Path(folder) / "check"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    *sources, main, "-o", binary], check=True)
    subprocess.run([binary], check=True)
