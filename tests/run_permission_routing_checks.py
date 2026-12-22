"""Run the actual approval queue with isolated managers and in-memory hook replies."""
import subprocess
import tempfile
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ClangNotch"
center = (app / "Core/Permission/PermissionRequestCenter.swift").read_text()
# Run the real question and Stop paths with no desktop, clipboard or notification access.
swift = center[:center.index("    private func notSent(")] + """
    private func notSent(_ text: String, why: String, inComposer: Bool = false) {}
""" + center[center.index("    private func realSend("):center.index("    func note(")] + center[center.index("    /// Lets the hook end"):]
brief = (app / "Core/WhiteHouse/PresidentsBrief.swift").read_text()
manager = (app / "Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
def taken(start):
    """One piece of the real session manager, opened up for the checks."""
    begin = manager.index(start)
    return manager[begin:manager.index("\n    }", begin) + len("\n    }")].replace("private ", "") + "\n"
swift += """
@MainActor final class Brief {
    var flashes: [String] = []
    func flash(_ message: String) { flashes.append(message) }
""" + brief[brief.index("    func answerClaude("):brief.index("    func answerCodex(")] + """
}
enum DemoMode { static let isActive = false }
class DemoDriver {
    static let shared = DemoDriver()
    func answer(sessionId: String) {}
    func answerNextStep(sessionId: String) {}
}
enum RealSendLog { static func write(_ s: String) {} }
@MainActor enum ComposerSender {
    struct Target { let link = URL(fileURLWithPath: "/fixture"); let title = "测试" }
    enum Outcome { case sent, cancelled, notVerified(String, String), failed(String, Bool) }
    static var beforeRelease: (() -> Void)?
    static var sent: [String] = []
    static func ensureTrusted() -> Bool { true }
    nonisolated(unsafe) static var reachable = true
    nonisolated static func claudeTarget(desktopSession: String) -> Target? { reachable ? Target() : nil }
    static func send(_ text: String, to: Target, release: () -> Bool) async -> Outcome {
        beforeRelease?()
        guard release() else { return .cancelled }
        sent.append(text)
        return .sent
    }
}
func L(_ k: String, _ e: String, _ c: String? = nil) -> String { e }
func debugLog(_ text: @autoclosure () -> String) {}
class AppSettings {
    static let shared = AppSettings()
    var experimentalClaudeNextStepAnswers = true
    var showSourceClaudeCode = true, showSourceCodex = true, permissionAllowFlagged = false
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
        var needsPermission = false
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
    func showStagedWrapUp(for id: String) {}
    func desktopAppSession(for id: String) -> String? { id }
    func dismissInputRequest(id: String) {}
}
class CodexManager: ObservableObject {
    static let shared = CodexManager()
    let availableSessions = [CodexSession(id:"s", cwd:"/", timestamp:Date(), jsonlFile:URL(fileURLWithPath:"/.codex/current"))]
    @Published var sessionStates = ["s": CodexState()]
}
@main struct RoutingChecks {
    @MainActor static func main() async throws {
        AttentionLog.write = { _ in }
        let center = PermissionRequestCenter.shared
        let manager = CodexManager.shared
        let registry = ClaudeCodeManager.shared.registryDir
        try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: registry) }
        var answers: [String] = []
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
        request(command:"one\\ntwo\\nthree\\nfour")
        precondition(center.queue.count == 1 && !center.queue[0].text.isWhole)
        let id = center.queue[0].id
        precondition(center.decide(id, .allow) && answers.last!.contains("allow"))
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
        precondition(answers.count == 18 && answers.last == "pass", "The superseded question is released")
        center.answerQuestion(sessionId: "claude", request: ClaudeInputRequest(id: "old", input: input), answers: ["去哪里？": "上海"])
        precondition(question.isOpen && delivered == nil, "A stale click must not approve the next question")
        center.answerQuestion(sessionId: "claude", request: current, answers: ["去哪里？": "上海"])
        precondition(!question.isOpen && String(decoding: delivered!, as: UTF8.self).contains("上海"))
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
        precondition(center.answerQuestion(sessionId: "claude", request: current, answers: ["去哪里？": "上海"]))
        let before = observed
        AttentionGate.check = { manager.sessionStates["s"]?.userReviewsPermissions = false; return false }
        manager.sessionStates["s"]?.isTurnInProgress = true
        request()
        for _ in 0..<100 where answers.count < 19 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(observed == before && answers.count == 19 && answers.last == "pass", "Re-check after suspension")
        manager.sessionStates["s"]?.userReviewsPermissions = true
        AttentionGate.check = { UICoordinator.shared.isVisible = false; return false }
        request()
        for _ in 0..<100 where answers.count < 20 && center.queue.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(observed == before && answers.count == 20 && answers.last == "pass",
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
        var count = answers.count
        let asked = Date()
        request("/claude", mode: "bypassPermissions")
        let refused = try await answered(after: count)
        precondition(refused && answers.last == "pass" && Date().timeIntervalSince(asked) < 1,
                     "A command nobody is asked about goes back at once: Claude Code holds its own refusal for the hook")
        says("waiting", "permission prompt")
        count = answers.count
        request("/claude", mode: "auto", tool: "mcp__computer-use__request_full_control")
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
        let box = ClaudeInputRequest.wrapUp(id: "box", input: ["ask": "下一步", "actions": [["label": "继续"]]])!
        claude.sessionStates["claude"]?.pendingInputRequests = [box]
        // Its buttons light up only when an answer can reach the conversation: a pick must not be
        // the first to find out that it can't.
        ComposerSender.reachable = false
        let unreachable = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: unreachable)
        try await Task.sleep(for: .milliseconds(60))
        precondition(unreachable.isOpen && center.answerableNextStepSessions.isEmpty, "No target, no buttons")
        ComposerSender.reachable = true
        claude.sessionStates["claude"]?.pendingInputRequests = [box]
        for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.answerableNextStepSessions == ["claude"], "They light up on a later look")
        let stop = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: stop)
        for _ in 0..<100 where unreachable.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.answerableNextStepSessions.contains("claude"))
        let brief = Brief()
        let old = ClaudeInputRequest.wrapUp(id: "old", input: ["ask": "旧题", "actions": [["label": "旧答案"]]])!
        brief.answerNextStep(sessionId: "claude", request: old, option: old.questions[0].options[0])
        try await Task.sleep(for: .milliseconds(30))
        precondition(stop.isOpen && ComposerSender.sent.isEmpty, "An old next-step click must not reach a new box")
        precondition(!brief.flashes.contains("已签署：旧答案"), "No success for a stale click")
        brief.replyNextStep(sessionId: "claude", request: box, text: "继续")
        precondition(!brief.flashes.contains("已批示，送回 Claude"), "No success before delivery")
        for _ in 0..<100 where ComposerSender.sent.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!stop.isOpen && ComposerSender.sent == ["继续"])
        precondition(brief.flashes.last == "已批示，送回 Claude")
        let later = HookReply { precondition($0 == nil) }
        center.receiveNextStep(Data(#"{"transcript_path":"/claude"}"#.utf8), reply: later)
        for _ in 0..<100 where center.answerableNextStepSessions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        precondition(center.answerableNextStepSessions.contains("claude"))
        ComposerSender.beforeRelease = { claude.sessionStates["claude"]?.pendingInputRequests = [] }
        center.replyNextStep(sessionId: "claude", requestId: box.id, text: "已在应用里答过")
        for _ in 0..<100 where later.isOpen { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!later.isOpen && ComposerSender.sent == ["继续"], "Question ended while switching apps")
        print("PASS: 19 hook cases, automatic modes by the registry, a conversation on screen, stale and current question and next-step answers")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="approval-queue-") as folder:
    main = Path(folder) / "RoutingChecks.swift"
    main.write_text(swift)
    sources = [app / "Models/AgentInputModels.swift", app / "Models/CodexModels.swift", app / "Models/ClaudeCodeModels.swift",
               app / "Core/Permission/PermissionText.swift", app / "Core/Permission/PermissionRisk.swift",
               app / "Core/Hooks/HookHTTPServer.swift", app / "Core/Attention/AttentionGate.swift"]
    binary = Path(folder) / "check"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    *sources, main, "-o", binary], check=True)
    subprocess.run([binary], check=True)
