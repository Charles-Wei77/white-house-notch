"""Exercise production parsers/history/read/idle methods with isolated fixture state.
Only UI, timers, conversation and quota side effects are stubbed. No real logs touched.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]

def method(source, name):
    prefix = '    private func ' if '    private func ' + name + '(' in source else '    func '
    start = source.index(prefix + name + '(')
    end = source.index('\n    }', start) + len('\n    }')
    return source[start:end].replace('private func', 'func', 1)

def static(source, name):
    start = source.index('    static func ' + name + '(')
    return source[start:source.index('\n    }', start) + len('\n    }')]

def computed(source, name):
    start = source.index('    var ' + name + ':')
    return source[start:source.index('\n    }', start) + len('\n    }')]

claude = (root/'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
codex = (root/'ClangNotch/Core/Codex/CodexManager.swift').read_text()
stale = next(line for line in claude.splitlines() if 'let staleLineAfter' in line).strip().removeprefix('private ')
common = '''
    let objectWillChange = ObservableObjectPublisher()
    var selectedSession: Selection? = Selection(id: "s")
    var sessionReadPositions: [String: UInt64] = [:]
    var sessionFileHandles: [String: FileHandle] = [:]
    var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    var isLoadingHistoryBySession: [String: Bool] = [:]
    var nextCheck: TimeInterval?
    func resetIdleTimer(after delay: TimeInterval? = nil) { nextCheck = delay }
'''
swift = '''import Foundation
import Combine
func debugLog(_ value: @autoclosure () -> String) {}
func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed", line: Int = #line, in name: String = #function) {
    guard condition() else {
        print("FAIL: \\(message) (\\(name), line \\(line))")
        exit(1)
    }
}
func L(_ korean: String, _ english: String, _ chinese: String? = nil) -> String { korean }
struct Selection { let id: String }
struct AppSettings { static var shared = AppSettings(); var showCodexUsage = true }
// What the user has withdrawn, as `BillWithdrawals` has it saved.
final class BillWithdrawals {
    static let shared = BillWithdrawals()
    var hidden: Set<String> = []
    func hidesRequest(_ id: String) -> Bool { hidden.contains(id) }
    func putAwayAt(_ billId: String) -> Date? { nil }
}
// Which Codex files have lost their writer, as lsof would say, or were opened again by a later one,
// and what the SSH hosts say.
enum SessionAppResolver {
    static var closed: Set<String> = []
    static var reopened: [String: Date] = [:]
    static var macStarted: Date?
    static var chatGPTStarted: Date?
''' + static((root/'ClangNotch/Core/Coordinators/SessionAppResolver.swift').read_text(), 'chatGPTQuit') + '''
    static let asked = OSAllocatedUnfairLock(initialState: Set<String>())
    static func isOpenByCodex(_ file: URL, since date: Date) -> Bool {
        asked.withLock { _ = $0.insert(file.path) }
        return !closed.contains(file.path) && (reopened[file.path].map { $0 < date } ?? true)
    }
}
final class RemoteCodexManager {
    static let shared = RemoteCodexManager()
    func codexRunning(on host: String) -> Bool { false }
}
final class ClaudeFixture {
''' + common + '''
    var state = ClaudeCodeState()
    var sessionStates = ["s": ClaudeCodeState()]
    var sessionScanTimer: Bool? = true
    var remoteSessions: [String: ClaudeSession] = [:]
    var availableSessions: [ClaudeSession] = []
    var sessionJSONLPaths = ["s": "/test.jsonl"]
    var cwdByFile: [String: String] = [:]
    var originByFile: [String: ClaudeOrigin] = [:]
    var starterLookups: [String] = []
    func findStarter(of file: URL) { starterLookups.append(file.path) }
    var completedQuestionHookIDs: [String: Set<String>] = [:]
    var completedTurnMessageIDs: [String: String] = [:]
    var continuedTranscripts: [String: Date] = [:]
    var dismissedInputRequestIDs: Set<String> = []
    var lastCompletedTurn: CompletedTurn?
    // What the session's subagents folder would say is still running.
    var runningSubagents: [ClaudeSubagent] = []
    func subagents(inTranscriptAt: String, waitingOn: [ClaudeToolExecution]) -> [ClaudeSubagent] { runningSubagents }
    let questionToolName = "AskUserQuestion"
    let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    let questionWaitStaleAfter: TimeInterval = 300
''' + stale + '''
    let turnSafetyTimeout: TimeInterval = 300
    let idleStatusGrace: TimeInterval = 10
    let endedSessionGrace: TimeInterval = 30
    struct LiveSessionRecord { let isIdle: Bool; let statusChangedAt: Date?; var startedAt: Date? = nil }
    /// What the last look found in Claude Code's own registry.
    var reading: (live: [String: LiveSessionRecord]?, begun: Date) = (nil, .distantPast)
    var lastSeenLive: [String: Date] = [:]
    var launchedAt = Date()
    func holdsWrapUpForStopHook(_ sessionId: String) -> Bool { false }
    func updateSessionsNeedingPermission() {}
    var sessionsNeedingPermission: [ClaudeSession] = []
    var lastActivityTime = Date.distantPast
    let activityGracePeriod: TimeInterval = 1
    var dismissedPermissions: [String: Date] = [:]
    var looks = 0
    func scan(within delay: TimeInterval) { looks += 1 }
    func scanForSessions() { availableSessions = Array(remoteSessions.values) }
    // Transcripts a look at their folder would find.
    var onDisk: [String: String] = [:]
    func listFolder(of transcript: String) {
        guard let id = onDisk[transcript] else { return }
        sessionJSONLPaths[id] = transcript
        sessionStates[id] = ClaudeCodeState()
    }
'''
start = claude.index('    private static let attentionNotificationTypes:')
end = claude.index('\n    ]', start) + len('\n    ]')
swift += claude[start:end].replace('private static let', 'static let', 1) + '\n'
for name in ['sessionTitle', 'newestLineTimestamp', 'movedTo']:
    start = claude.index('    nonisolated', claude.rindex('\n\n', 0, claude.index('static func ' + name + '(')))
    text = claude[start:claude.index('\n    }', start) + len('\n    }')]
    swift += 'static func' + text.split('static func', 1)[1] + '\n'
for name in ['captureConversation','displayableUserPrompt','appendConversationMessage','parseMessageForSession','parseJSONLLineForSession','syncStateIfSelected','sessionId','handleLocalQuestionHook','handleNotificationHook','handleRemoteHook','loadRecentHistoryForSession','readNewSessionDataForSession','markAllSessionsIdle','isAtWork','takeNote','dismissInputRequest','setInputRequest','marked','dismissPermission','endContinuedSession','clearEndedSessions','registers','settleEnds','extractCwd']:
    swift += method(claude, name) + '\n'
swift += computed(claude, 'workingCount') + '\n' + computed(claude, 'hasAnySessionActivity') + '\n'
swift += '}\nfinal class CodexFixture {\n' + common + '''
    var state = CodexState()
    var sessionStates = ["s": CodexState()]
    var dismissedInputRequestIDs: Set<String> = []
    var externalImportSessions: Set<String> = []
    var sessionsDir = FileManager.default.temporaryDirectory
    // Not this Mac's real mirror of SSH hosts: a session running there would show up in the checks.
    var remoteSessionsDir = URL(fileURLWithPath: "/nonexistent-clangnotch-remote-codex")
    var availableSessions: [CodexSession] = []
    var sessionWatchers: [String: Bool] = [:]
    var sessionActivityCache: [URL: (modifiedAt: Date, fileSize: UInt64, activity: Date?)] = [:]
    var rateLimits = CodexRateLimits()
    var quotaTime: Date?
    var lastCompletedTurn: CompletedTurn?
    var endedCheckTimes: [String: Date] = [:]
    var launchedAt = Date()
    var chatGPTQuitAt: Date?
    /// The app lists the folders off the main thread first (`CodexManager.look`).
    var rollouts: [CodexRollout] { CodexRollout.all(in: sessionsDir, isRemote: false) }
    func loadThreadNames(for sessionIDs: [String]) {}
    var automationThreads: Set<String> = []
    var automatedGone: [String: Date] = [:]
    func findStarters(for sessions: [CodexSession]) {}

    func selectSession(_ session: CodexSession) { selectedSession = Selection(id: session.id) }
    func startWatchingSession(_ session: CodexSession) {
        sessionWatchers[session.id] = true
        sessionStates[session.id] = CodexState()
        loadRecentHistoryForSession(from: session.jsonlFile, sessionId: session.id)
    }
    func stopWatchingSession(id: String) { sessionWatchers.removeValue(forKey: id); sessionStates.removeValue(forKey: id) }
    let staleLineAfter: TimeInterval = 120
    func markUsageLimitExceeded(at: Date) {}

    func mergeRateLimits(_ limits: CodexRateLimits, at time: Date) { rateLimits = limits; quotaTime = time }
    func isRemote(_ sessionId: String) -> Bool { false }
'''
for name in ['loadLatestRateLimits','parseRateLimits','parseRateLimitWindow','scanForSessions','parseSessionFromFile','readFirstJSONLRecord','parseResponseItem','parseInputRequest','parseEventMsg','parseJSONLLine','loadRecentHistoryForSession','readNewSessionData','markAllSessionsIdle','setInputRequest','clearEndedSessions','settleEnds']:
    swift += method(codex, name) + '\n'
if '    private func latestCodexActivityDate(' in codex:
    swift += method(codex, 'latestCodexActivityDate') + '\n'
gemini = (root/'ClangNotch/Core/Gemini/GeminiManager.swift').read_text()
swift += '''}
final class GeminiFixture {
    var availableSessions: [GeminiSession] = []
    var turns = GeminiTurns()
    var transcripts: [String: GeminiTranscript.Summary] = [:]
    var launchedAt = Date()
    // What the app's own database says, and whether what ran the conversation is still there.
    var row: GeminiSummaries.Row?
    var held = false
    func summary(of id: String, host: GeminiHost) -> GeminiSummaries.Row? { row }
    func isHeld(_ session: GeminiSession, since date: Date) -> Bool { held }
    func refreshTranscript(_ id: String, force: Bool) {}
'''
swift += method(gemini, 'settleEnds')
brief = (root/'ClangNotch/Core/WhiteHouse/PresidentsBrief.swift').read_text()
swift += "}\nimport os\n" + brief[brief.index("struct BriefTextKey:"):brief.index("// MARK: - Snapshot")]
swift += '''
@main struct Checks {
    static func main() async throws {
        // A run that failed in the keep-time checks would leave its values in this binary's defaults.
        for key in [SessionRetention.hoursKey, SessionRetention.pinnedKey, SessionRetention.closedKey,
                    SessionRetention.broughtBackKey, SessionRetention.clearedKey] { UserDefaults.standard.removeObject(forKey: key) }
        let quotaFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: quotaFile) }
        let quota = #"{"timestamp":"2026-12-13T10:10:10.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":25,"window_minutes":300}}}}"#
        for padding in 0..<3 {
            let body = #"{"text":""# + String(repeating: "中", count: 90000) + #""}"# + "\\n" + quota + String(repeating: " ", count: padding)
            try Data(body.utf8).write(to: quotaFile)
            let fixture = CodexFixture()
            fixture.loadLatestRateLimits(from: quotaFile)
            precondition(fixture.rateLimits.primary?.usedPercent == 25, "Split UTF-8 in a previous line must not hide the quota")
        }
        let plainQuota = CodexFixture()
        try Data(quota.replacingOccurrences(of: ".000Z", with: "Z").utf8).write(to: quotaFile)
        plainQuota.loadLatestRateLimits(from: quotaFile)
        precondition(plainQuota.quotaTime == ISO8601DateFormatter().date(from: "2026-12-13T10:10:10Z"),
                     "Quota samples with whole seconds must retain their time")
        let wholeSeconds = #"{"timestamp":"2026-12-13T10:10:10Z","type":"session_meta","payload":{"id":"s","cwd":"/项目"}}"#
        try Data(wholeSeconds.utf8).write(to: quotaFile)
        let parsedTime = CodexFixture().parseSessionFromFile(quotaFile)?.timestamp
        precondition(parsedTime == ISO8601DateFormatter().date(from: "2026-12-13T10:10:10Z"),
                     "A session without milliseconds must not jump to now on every scan")
        let compacted = [
            #"{"type":"assistant","timestamp":"2026-12-13T10:00:00Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"没收尾：等你登录"}]}}"#,
            #"{"type":"user","isCompactSummary":true,"timestamp":"2026-12-12T10:00:00Z","message":{"role":"user","content":"This session is being continued"}}"#,
            #"{"type":"user","isMeta":true,"timestamp":"2026-12-12T10:01:00Z","message":{"role":"user","content":"[Image: original 200x100]"}}"#
        ]
        try Data(compacted.joined(separator: "\\n").utf8).write(to: quotaFile)
        precondition(ClaudeFixture.newestLineTimestamp(in: quotaFile) == ISO8601DateFormatter().date(from: "2026-12-13T10:00:00Z"),
                     "Backdated compaction must not expire a recent session")
        // The desktop app opening a conversation from November appends untimed bookkeeping to it
        // (a finished course's conversation, 2026-12-14): its last activity is still November.
        let bookkept = [
            #"{"type":"assistant","timestamp":"2026-11-04T03:20:37.112Z","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"要删掉这几样吗？"}]}}"#,
            #"{"type":"system","subtype":"stop_hook_summary","timestamp":"2026-11-04T03:20:41.103Z"}"#,
            #"{"type":"bridge-session","sessionId":"s","bridgeSessionId":"cse_1","lastSequenceNum":0}"#,
            #"{"type":"last-prompt","lastPrompt":"换个办法","sessionId":"s"}"#,
            #"{"type":"cost-state","sessionId":"s","totalCostUSD":2.8,"startTime":1793759577588}"#
        ]
        try Data(bookkept.joined(separator: "\\n").utf8).write(to: quotaFile)
        let milliseconds = ISO8601DateFormatter()
        milliseconds.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let written = milliseconds.date(from: "2026-11-04T03:20:41.103Z")!
        precondition(abs(ClaudeFixture.newestLineTimestamp(in: quotaFile)!.timeIntervalSince(written)) < 0.001,
                     "Bookkeeping appended to an old conversation is not activity")
        for text in ["2026-12-13T10:10:10+08:00", "2026-12-13T10:10:10Z"] {
            precondition(JSONLDate.parse(text) == ISO8601DateFormatter().date(from: text), "Whole seconds, any offset: \\(text)")
        }
        precondition(JSONLDate.parse("2026-12-13") == nil && JSONLDate.parse("") == nil, "Not a line's date")
        let replay = ClaudeFixture()
        replay.isLoadingHistoryBySession["s"] = true
        for line in compacted { replay.parseJSONLLineForSession(line, sessionId: "s") }
        precondition(replay.state.standing == .asked, "A compaction summary and image metadata are not user replies")
        // Every possible split, including the middle of a Korean UTF-8 character.
        let bytes = Data("{\\"text\\":\\"생각중\\"}\\n{\\"end\\":true}\\n".utf8)
        for split in 0...bytes.count {
            var buffer = JSONLLineBuffer()
            let lines = buffer.append(Data(bytes.prefix(split))) + buffer.append(Data(bytes.dropFirst(split)))
            precondition(lines.count == 2)
            precondition(lines.allSatisfy { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil })
        }
        // Claude desktop next-step box: waits past its own tool result, ends on the user's message.
        let w = ClaudeFixture()
        let box: [String: Any] = ["ask": "받아도 될까요?",
                                  "actions": [["label": "받아도 돼", "line": "받아서 조사해"], ["label": "안 받고", "line": "웹으로만"]]]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        w.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"box"]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The box waits for the turn's closing message, as in the app")
        // The turn's closing message: the box shows from here.
        func close(_ fixture: ClaudeFixture) {
            fixture.parseMessageForSession(["role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        }
        close(w)
        precondition(w.state.pendingInputRequests.first?.questions.first?.options.map(\\.label) == ["받아도 돼", "안 받고"],
                     "A box with a question stays after its tool result, with or without blocked")
        precondition(w.state.standing == .asked && w.state.result == "받아도 될까요?" && !w.state.standing.isUnderway,
                     "A finished turn that left a next step waits on the user with its turn over, and its row says the question. Got \\(w.state.standing), \\(w.state.result ?? "nil")")
        w.parseMessageForSession(["role":"user", "content":"<system-reminder>x</system-reminder>"], sessionId:"s", isMeta: true)
        precondition(w.state.isAwaitingInput, "Meta lines are not the user's answer")
        w.parseMessageForSession(["role":"user", "content":"받아서 조사해"], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The user's message answers the box")
        precondition(!w.state.standing.waitsOnYou, "Answered, it no longer waits on the user")
        let recap: [String: Any] = ["recap": "끝났습니다."]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "A recap without a question waits for nothing")
        w.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"r"]]], sessionId:"s")
        close(w)
        precondition(w.state.standing == .done && w.state.result == "끝났습니다.",
                     "Finished with nothing asked, the row says the closing box's recap. Got \\(w.state.standing), \\(w.state.result ?? "nil")")
        w.parseMessageForSession(["role":"user", "content":"다음"], sessionId:"s")
        precondition(w.state.recap == nil, "The recap goes with the user's next message")
        let plain = ClaudeFixture()
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "**다 됐습니다** [여기](https://example.com/a)\\n자세한 내용")]
        precondition(plain.state.standing == .done && plain.state.result == "다 됐습니다 여기",
                     "With no closing box, the row says the first line of the last reply, a link down to its words. Got \\(plain.state.standing), \\(plain.state.result ?? "nil")")
        // The status line a reply closes with decides whether the matter is over.
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "初筛保留了三个方案。\\n\\n没收尾：等你扫码登录后继续。\\n")]
        precondition(plain.state.standing == .asked && plain.state.result == "没收尾：等你扫码登录后继续。" && !plain.state.isSettled,
                     "A reply that ends on 没收尾 waits on the user and says so; 关闭所有已收尾的 leaves it. Got \\(plain.state.standing), \\(plain.state.result ?? "nil")")
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "第一节写好了。\\n\\n没收尾：下一步我接着写第二节。")]
        precondition(plain.state.standing == .done && plain.state.result == "没收尾：下一步我接着写第二节。" && !plain.state.isSettled,
                     "没收尾 with the rest its own waits on nobody, and its row says so. Got \\(plain.state.standing), \\(plain.state.result ?? "nil")")
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "都改好了。\\n\\n**收尾了**")]
        precondition(plain.state.standing == .done && plain.state.isSettled, "收尾了 is done by its own word: 关闭所有已收尾的 closes that row")
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "原因是端口被占了。")]
        precondition(plain.state.standing == .done && !plain.state.isSettled, "A plain answer is at rest, but nothing says it is done: 关闭所有已收尾的 leaves it")
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "有两种做法。\\n要我用第一种吗？")]
        precondition(plain.state.standing == .asked, "A closing question waits on the user")
        for asking in ["要上线吗？回「上线」或「先不上线」。", "预览还是旧版在跑。现在重启吗（重启 / 先不用）？不重启就看不到新按钮。",
                       "Should I commit this? Reply \\"commit\\" or \\"not yet\\".", "要现在改吗?回“现在改”就行。"] {
            plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "都核对过了。\\n" + asking)]
            precondition(plain.state.standing == .asked && plain.state.ending == .open(asking), "...also one that goes on with how to answer: \\(asking)")
        }
        plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: "都改好了。\\n收尾了：已推送。要不要顺手清掉旧版？")]
        precondition(plain.state.standing == .done && plain.state.isSettled, "收尾了 is done, whatever it asks after: 收尾的不弹出")
        for said in ["用户可能会问：“这个按钮怎么用？”说明里写一句：点一下就行。", "地址是 https://example.com/?fps 和 https://a.com/s?q=1&b=2。",
                     "来源：[早睡不如早起？](https://a.com/b.html)"] {
            plain.state.recentMessages = [ClaudeMessage(role: .assistant, text: said)]
            precondition(plain.state.standing == .done, "A question only quoted, a link's title or an address asks nothing: \\(said)")
        }
        // At work or not, for the closed notch. Until 2026-12-21 a 没收尾 kept its glow going round.
        let listed = ClaudeSession(pid: 1, workspaceFolders: ["/x#1"], ideName: "Terminal")
        func atWork(_ set: (inout ClaudeCodeState) -> Void) -> (Bool, Int) {
            let fixture = ClaudeFixture()
            fixture.availableSessions = [listed]
            var state = ClaudeCodeState()
            state.recentMessages = [ClaudeMessage(role: .assistant, text: "没收尾：等你扫码登录后继续。")]
            set(&state)
            fixture.sessionStates = [listed.id: state]
            return (fixture.hasAnySessionActivity, fixture.workingCount)
        }
        precondition(atWork { _ in } == (false, 0), "One that ended and left something to the user isn't at work")
        precondition(atWork { $0.turnStartTime = Date() } == (true, 1))
        precondition(atWork { $0.turnStartTime = Date(); $0.needsPermission = true } == (true, 0),
                     "Stopped for the user its turn goes on, but it isn't one of those working")
        var thread = CodexState()
        thread.lastAgentMessage = "登录页已在侧边打开。\\n\\n没收尾：等你扫码登录后继续。"
        precondition(thread.standing == .asked && !thread.isSettled && thread.result == "没收尾：等你扫码登录后继续。", "The same for a Codex thread")
        thread.lastAgentMessage = "收尾了"
        precondition(thread.standing == .done && thread.isSettled, "And 收尾了 settles it")
        let citations = "\\n<oai-mem-citation>\\n<citation_entries>\\nexample\\n</citation_entries>\\n</oai-mem-citation>"
        thread.lastAgentMessage = "没收尾：等你登录" + citations
        precondition(thread.standing == .asked && thread.result == "没收尾：等你登录", "Citations must not hide a pending decision")
        for gap in ["", " ", "\\r\\n"] {
            let tail = gap + citations.dropFirst()
            thread.lastAgentMessage = "没收尾：等你登录" + tail
            precondition(thread.standing == .asked && thread.result == "没收尾：等你登录",
                         "A citation can immediately follow the last word")
            precondition(BriefText.leftOpen("是否继续？" + tail) == "是否继续？")
            precondition(BriefText.short("已处理" + tail) == "已处理", "An internal citation is not the session summary")
            precondition(SessionStanding.headline(of: "已处理" + tail) == "已处理", "No internal tags on the Done dropdown")
        }
        precondition(SessionStanding.withoutTrailingCitations("正文" + citations + "后文").hasSuffix("后文"))
        thread.lastAgentMessage = "收尾了" + citations
        precondition(thread.isSettled, "Citations must not keep a finished thread out of 关闭所有已收尾的")
        thread.lastAgentMessage = "收尾了，还要继续吗？"
        precondition(thread.standing == .done && thread.isSettled, "The same for a Codex thread")
        precondition(BriefText.leftOpen("是否继续？" + citations) == "是否继续？", "The brief must see a question above citations")
        precondition(BriefText.leftOpen("是否继续？\\n收尾了") == nil, "A finished status line closes the earlier question")
        for (reply, asked) in [("都核对过了。\\n预览还是旧版在跑。要上线吗？回「上线」或「先不上线」。", "要上线吗？回「上线」或「先不上线」。"),
                               ("都改好了。\\n收尾了：已推送。要清掉旧版吗？", nil), ("两版都在。\\n没收尾：等你定。先做哪个？定了我就接着做。", "没收尾：等你定。先做哪个？定了我就接着做。"),
                               ("都改好了，见 [说明](https://example.com/a?b=c)。先看哪一处？", "先看哪一处？"), ("要不要换底色？\\n预览在 8080 端口。", nil),
                               ("第二批图要不要换底色？\\n没收尾：第二批图还在画，画完我接着排版。", nil),
                               ("有人会问：「怎么用？」说明里写一句：点一下就行。", nil)] {
            precondition(BriefText.leftOpen(reply) == asked, "What the notch counts as the user's is on the desk: \\(reply), got \\(BriefText.leftOpen(reply) ?? "nil")")
            thread.lastAgentMessage = reply
            precondition(thread.standing.waitsOnYou == (asked != nil), "...and nothing else. \\(reply)")
        }
        precondition(BriefText.leftOpen("你猜呢？", inChat: true) == nil && BriefText.leftOpen("你猜呢？") == "你猜呢？",
                     "A chat's closing question waits on nobody in the brief either")
        // Current Tasks: TaskCreate adds a task, its result names it, TaskUpdate moves it.
        let tasks = ClaudeFixture()
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"c1", "name":"TaskCreate", "input":["subject":"첫 작업"]],
                                                                   ["type":"tool_use", "id":"c2", "name":"TaskCreate", "input":["subject":"둘째 작업"]]]], sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"1","subject":"첫 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c1"}]}}"#, sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"2","subject":"둘째 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c2"}]}}"#, sessionId:"s")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u1", "name":"TaskUpdate", "input":["taskId":"1", "status":"completed"]],
                                                                   ["type":"tool_use", "id":"u2", "name":"TaskUpdate", "input":["taskId":"2", "status":"in_progress"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\\.content) == ["첫 작업", "둘째 작업"]
                     && tasks.state.todos.map(\\.status) == [.completed, .inProgress], "TaskCreate/TaskUpdate fill the Current Tasks list")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u3", "name":"TaskUpdate", "input":["taskId":"1", "status":"deleted"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\\.content) == ["둘째 작업"], "A deleted task leaves the list")
        let closed = ClaudeFixture()
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(closed.state.isAwaitingInput)
        closed.dismissInputRequest(id: "box")
        precondition(!closed.state.isAwaitingInput, "The X closes the box")
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(!closed.state.isAwaitingInput, "Reading the closed box's line again doesn't reopen it")
        // 撤案: a relaunch reads the withdrawn box again and must leave it out; 恢复 shows it.
        BillWithdrawals.shared.hidden = ["box", "ask"]
        let relaunched = ClaudeFixture()
        relaunched.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(relaunched)
        precondition(!relaunched.state.isAwaitingInput, "A withdrawn box must not come back when its transcript is read again")
        relaunched.setInputRequest(id: "box", withdrawn: false)
        precondition(relaunched.state.isAwaitingInput, "A restored box waits again")
        relaunched.setInputRequest(id: "box", withdrawn: true)
        relaunched.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"next", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(relaunched)
        precondition(relaunched.state.pendingInputRequests.map(\\.id) == ["next"], "The session's next box shows")
        let asked = ClaudeFixture()
        asked.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"ask", "name":"AskUserQuestion", "input":["questions":[]]]]], sessionId:"s")
        asked.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        precondition(!asked.state.isAwaitingInput, "A notification for a withdrawn question must not raise it again")
        let codexAsked = CodexFixture()
        var codexState = CodexState()
        codexAsked.parseResponseItem(["type":"function_call", "name":"request_user_input", "call_id":"ask",
                                      "arguments":#"{"questions":[{"id":"q","header":"h","question":"?","options":[]}]}"#],
                                     sessionState: &codexState, sessionId: "s", eventTimestamp: Date())
        precondition(codexState.inputRequest != nil && codexState.pendingInputRequest == nil, "A withdrawn Codex question stays out too")
        codexAsked.sessionStates["s"] = codexState
        codexAsked.setInputRequest(id: "ask", withdrawn: false)
        precondition(codexAsked.sessionStates["s"]?.pendingInputRequest != nil, "A restored Codex question waits again")
        BillWithdrawals.shared.hidden = []
        let newer = ClaudeFixture()
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(newer)
        precondition(newer.state.isAwaitingInput)
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r2", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!newer.state.isAwaitingInput, "A newer box without a question retires the older one")
        close(newer)
        precondition(!newer.state.isAwaitingInput, "...and brings no box of its own")
        let queued = ClaudeFixture()
        queued.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(queued)
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"x","origin":{"kind":"peer"}}}"#, sessionId:"s")
        precondition(queued.state.isAwaitingInput, "A queued message from another session is not the user's answer")
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"받아서 조사해","origin":{"kind":"human"}}}"#, sessionId:"s")
        precondition(!queued.state.isAwaitingInput, "A message typed mid-turn answers the box")
        let early = ClaudeFixture()
        early.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        early.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"그만","origin":{"kind":"human"}}}"#, sessionId:"s")
        close(early)
        precondition(!early.state.isAwaitingInput, "A message typed before the turn ended answers the box it was about to show")
        let c = ClaudeFixture()
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        precondition(c.state.isActive && c.state.hasActiveTools)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.state.isThinking && c.state.isActive && !c.state.hasActiveTools)
        c.sessionStates["s"]?.turnStartTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isActive && c.nextCheck! > 290, "Recent work must extend an old turn")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        c.markAllSessionsIdle()
        precondition(!c.state.isActive, "Missing completion must expire")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"thinking"]]], sessionId:"s")
        for (record, isWorking) in [(ClaudeFixture.LiveSessionRecord(isIdle: false, statusChangedAt: nil), true), (.init(isIdle: true, statusChangedAt: nil), false)] {
            c.reading.live = ["test": record]
            c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -301)
            c.markAllSessionsIdle()
            precondition(c.state.isActive == isWorking && (!isWorking || c.nextCheck! > 290),
                         "Thinking for longer than that, it is at work for as long as its process says so")
        }
        c.reading.live = nil
        for terminal in ["end_turn", "stop_sequence", "max_tokens"] {
            c.parseMessageForSession(["role":"assistant", "stop_reason":terminal, "content":[["type":"text", "text":"done"]]], sessionId:"s")
            precondition(!c.state.isActive)
        }
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "A thinking line of the final message is not the end yet")
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(c.lastCompletedTurn != nil, "The final answer text closes the turn")
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"more"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "One message announces Done once")
        c.isLoadingHistoryBySession["s"] = true
        c.parseMessageForSession(["id":"m2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"old"]]], sessionId:"s")
        c.isLoadingHistoryBySession["s"] = nil
        precondition(c.lastCompletedTurn == nil, "Replayed history must not announce Done")
        c.parseMessageForSession(["id":"m3", "role":"assistant", "stop_reason":"max_tokens", "content":[["type":"text", "text":"cut"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "Only end_turn counts as a normal finish")
        // Subagents still at work when the turn ends: the session keeps working and Done waits.
        let agents = ClaudeFixture()
        agents.runningSubagents = [ClaudeSubagent(id: "a1", description: "조사", agentType: "general-purpose", awaitedToolUseId: nil, tool: nil)]
        agents.parseMessageForSession(["id":"e1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"조사 중"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn == nil && agents.state.heldTurn != nil && agents.state.isActive,
                     "A turn that ends with subagents at work holds Done and keeps the session working")
        agents.runningSubagents = []
        agents.parseMessageForSession(["id":"e2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn != nil && agents.state.heldTurn == nil && !agents.state.isActive,
                     "The turn after the subagents finish says Done")
        // Sent to the background: the transcript closes mid-turn with continued-in.
        let moved = ClaudeFixture()
        moved.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        moved.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        precondition(moved.state.isActive)
        moved.parseJSONLLineForSession(#"{"type":"continued-in","timestamp":"2026-11-10T05:04:17.251Z","sessionId":"s","continuedInSessionId":"n"}"#, sessionId:"s")
        precondition(!moved.state.isActive && moved.continuedTranscripts["/test.jsonl"] != nil,
                     "A transcript continued elsewhere ends at once and leaves the list")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t2", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t2"]]], sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"api-request-blob","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash"}]}}"#, sessionId:"s")
        precondition(!c.state.hasActiveTools, "A request blob replaying the prompt must not re-run a finished tool")
        c.parseMessageForSession(["id":"m4", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(!c.state.isActive, "The turn ends with no ghost tool left running")
        c.parseJSONLLineForSession("{\\"type\\":\\"system\\"}", sessionId:"s")
        precondition(!c.state.isActive, "Metadata must not restart a finished turn")
        c.parseJSONLLineForSession(#"{"type":"ai-title","aiTitle":"자동 이름","sessionId":"s"}"#, sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"custom-title","customTitle":"내 이름","sessionId":"s"}"#, sessionId:"s")
        precondition(c.sessionStates["s"]?.title == "내 이름" && !c.state.isActive, "A title line names the session and nothing else")
        // Esc: Claude Code writes the mark in the user's name. The same words in a tool's output,
        // or in a reply about them, stop nothing: a session reading such a log was taken for one
        // that was stopped, and its tool, its question and its turn went with it (2026-12-21).
        let stopped = ClaudeFixture()
        stopped.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"grep", "name":"Bash"], ["type":"tool_use", "id":"test", "name":"Bash"]]], sessionId:"s")
        stopped.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"stdout":"[Request interrupted by user]"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"grep","content":"[Request interrupted by user]"}]}}"#, sessionId:"s")
        precondition(stopped.state.isActive && stopped.state.activeTools.map(\\.id) == ["test"], "A tool that printed the words was not interrupted")
        stopped.parseMessageForSession(["role":"assistant", "content":[["type":"text", "text":"标记是“[Request interrupted by user]”。"]]], sessionId:"s")
        precondition(stopped.state.isActive && stopped.state.recentMessages.last?.text.contains("[Request interrupted") == true,
                     "Nor was a turn whose reply quotes them, and the reply is kept")
        stopped.parseJSONLLineForSession(#"{"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#, sessionId:"s")
        precondition(!stopped.state.isActive && stopped.state.activeTools.isEmpty, "Esc ends the turn")
        precondition(stopped.state.recentMessages.last?.role == .assistant, "The mark is not something the user said")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"q", "name":"AskUserQuestion"]]], sessionId:"s")
        precondition(!c.state.needsPermission, "Questions must not be classified as tool approvals")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isAwaitingInput && !c.state.needsPermission && c.state.isActive)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"q"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission && c.state.isThinking)

        let questionInput: [String: Any] = ["questions": [["header": "선택", "question": "어떤 방식을 사용할까요?", "multiSelect": true, "options": [["label": "첫 방식", "description": "긴 선택지 설명"], ["label": "둘째 방식", "description": "다른 설명"]]]]]
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"details", "name":"AskUserQuestion", "input": questionInput]]], sessionId:"s")
        let question = c.state.pendingInputRequests.first!.questions.first!
        precondition(question.header == "선택" && question.question == "어떤 방식을 사용할까요?" && question.multiSelect)
        precondition(question.options.first?.description == "긴 선택지 설명")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "A question notification must not become a tool approval")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"parallel", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"parallel"]]], sessionId:"s")
        precondition(c.state.isAwaitingInput, "An unrelated tool result must not dismiss a question")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"details"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission)
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"approval", "name":"Bash"]]], sessionId:"s")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(!c.state.needsPermission && !c.state.isAwaitingInput && c.looks == 1,
                     "A notification only asks for a look: a late one must not revive an answered request")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"approval"]]], sessionId:"s")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "MCP input is a question rather than an approval")
        precondition(c.state.pendingInputRequests.first?.questions.isEmpty == true, "A notification without question text must not invent content")
        c.parseMessageForSession(["role":"user", "content":"답변"], sessionId:"s")
        precondition(!c.state.isAwaitingInput)

        let pair = ClaudeFixture()
        pair.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        let firstNotice = pair.state.pendingInputRequests.first!.id
        let remoteNotice = ["session_id":"notice-remote", "hook_event_name":"Notification", "notification_type":"elicitation_dialog"]
        pair.handleRemoteHook(host: "fixture", json: remoteNotice)
        let otherID = pair.remoteSessions["notice-remote"]!.id
        precondition(pair.sessionStates[otherID]?.isAwaitingInput == true)
        pair.dismissInputRequest(id: firstNotice)
        precondition(!pair.state.isAwaitingInput && pair.sessionStates[otherID]?.isAwaitingInput == true,
                     "Closing one tool-less notification must not dismiss another session's question")
        pair.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        let nextNotice = pair.state.pendingInputRequests.first!.id
        precondition(nextNotice != firstNotice, "A new prompt must not inherit an earlier dismissal")
        pair.handleRemoteHook(host: "fixture", json: ["session_id":"notice-remote", "hook_event_name":"UserPromptSubmit"])
        precondition(pair.sessionStates[otherID]?.isAwaitingInput == false && pair.state.isAwaitingInput)
        pair.parseMessageForSession(["role":"user", "content":"已答"], sessionId:"s")
        precondition(!pair.state.isAwaitingInput && pair.dismissedInputRequestIDs.isEmpty)

        // A hook must show the complete question even before any tool_use JSONL exists.
        let local = ClaudeFixture()
        let questionHook: [String: Any] = ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q", "tool_input":questionInput]
        local.handleLocalQuestionHook(json: questionHook)
        precondition(local.state.pendingInputRequests.first?.questions.first == question)
        precondition(!local.state.needsPermission && local.state.isAwaitingInput)
        local.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(!local.state.needsPermission, "A native question notification must stay an answer wait")
        local.handleLocalQuestionHook(json: questionHook)
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(local.state.pendingInputRequests.count == 1, "Hook and JSONL must identify the same question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"Bash", "tool_use_id":"unrelated"])
        precondition(local.state.isAwaitingInput, "Other hooks must not close the question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q"])
        precondition(!local.state.isAwaitingInput, "A real answer hook must close the question before JSONL is written")
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(!local.state.isAwaitingInput && !local.state.hasActiveTools, "Late JSONL must not reopen an answered question")
        local.handleLocalQuestionHook(json: questionHook)
        precondition(!local.state.isAwaitingInput, "A duplicate start arriving after completion must be ignored")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q", "tool_input":questionInput])
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUseFailure", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q"])
        precondition(!local.state.isAwaitingInput, "Failed questions must not remain pending")
        // Closed by hand, or brand-new: not listed when its conversation asks.
        local.onDisk = ["/unlisted.jsonl": "u", "/later.jsonl": "l"]
        precondition(local.sessionId(forTranscript: "/unlisted.jsonl") == "u" && local.sessionId(forTranscript: "/unknown.jsonl") == nil,
                     "A hook that beats the scan has its session listed on the spot")
        local.sessionScanTimer = nil
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"tracking-off", "tool_input":questionInput])
        precondition(!local.state.isAwaitingInput && local.sessionId(forTranscript: "/later.jsonl") == nil, "Hooks must respect disabled tracking")

        let remote = ClaudeFixture()
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "cwd":"/example", "hook_event_name":"PreToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        let remoteId = remote.remoteSessions["remote"]!.id
        precondition(remote.sessionStates[remoteId]?.pendingInputRequests.first?.questions.first == question)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Notification", "notification_type":"permission_prompt"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true && remote.sessionStates[remoteId]?.needsPermission == false)
        remote.sessionStates[remoteId]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        remote.markAllSessionsIdle()
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true, "Known SSH questions must wait for the answer instead of expiring")
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PostToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PreToolUse", "tool_use_id":"cancel-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Stop"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)

        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Notification", "notification_type":"permission_prompt"])
        precondition(remote.sessionStates[remoteId]?.needsPermission == false, "A remote status has no local approval channel")

        let approval = CodexFixture()
        func reviewRecord(_ type: String, _ payload: [String: Any]) {
            let record: [String: Any] = ["type": type, "payload": payload,
                "timestamp": milliseconds.string(from: Date())]
            let line = try! JSONSerialization.data(withJSONObject: record)
            approval.parseJSONLLine(String(decoding: line, as: UTF8.self), sessionId: "s")
        }
        func review(_ turn: String?, _ expected: Bool) {
            precondition(approval.sessionStates["s"]!.canReviewPermission(turnID: turn) == expected,
                         "Only the current human-reviewed turn may have approval cards")
        }
        reviewRecord("event_msg", ["type":"task_started","turn_id":"a"])
        review("a", false)
        reviewRecord("turn_context", ["turn_id":"a","approval_policy":"on-request","approvals_reviewer":"auto_review"])
        review("a", false)
        reviewRecord("turn_context", ["turn_id":"a","approval_policy":"never","approvals_reviewer":"user"])
        review("a", false)
        reviewRecord("turn_context", ["turn_id":"a","approval_policy":"on-request"])
        review("a", false)
        reviewRecord("turn_context", ["turn_id":"a","approval_policy":"on-request","approvals_reviewer":"user"])
        review("a", true)
        review("b", false)
        review(nil, false)
        reviewRecord("event_msg", ["type":"task_started","turn_id":"b"])
        review("a", false)
        reviewRecord("turn_context", ["turn_id":"a","approval_policy":"on-request","approvals_reviewer":"user"])
        review("a", false)
        review("b", false)
        reviewRecord("turn_context", ["turn_id":"b","approval_policy":["granular":["rules":true]],"approvals_reviewer":"user"])
        review("b", true)
        reviewRecord("event_msg", ["type":"task_complete","turn_id":"b"])
        review("b", false)
        reviewRecord("event_msg", ["type":"task_started","turn_id":"c"])
        reviewRecord("turn_context", ["turn_id":"c","approval_policy":"on-request","approvals_reviewer":"user"])
        review("c", true)
        reviewRecord("event_msg", ["type":"turn_aborted","turn_id":"c"])
        review("c", false)

        let x = CodexFixture()
        var xs = CodexState()
        x.parseResponseItem(["type":"reasoning"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isTurnInProgress && xs.isThinking, "No task_started required")
        x.sessionStates["s"] = xs
        x.markAllSessionsIdle()
        precondition(x.state.isActive && x.state.isThinking && x.nextCheck! > 290)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"commentary", "content":[["type":"output_text", "text":"working"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"t", "name":"exec_command", "input":"{}"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.hasActiveTools && xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"t", "output":"ok"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isThinking && !xs.hasActiveTools)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"done"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(!xs.isActive)

        let asyncInput = #"{"questions":[{"title":"색상과 폭은 어떤가요?","options":["정상","아직 좁음"]},{"title":"추가 의견"}]}"#
        x.parseResponseItem(["type":"function_call", "call_id":"async-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.questions.first?.question == "색상과 폭은 어떤가요?", "Desktop async questions must be detected")
        precondition(xs.pendingInputRequest?.questions.first?.options.map(\\.label) == ["정상", "아직 좁음"])
        x.parseResponseItem(["type":"function_call_output", "call_id":"async-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && xs.activeTools.isEmpty, "Acceptance is not an answer")
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"commentary", "content":[["type":"output_text", "text":"checking"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.id == "async-q", "Progress is not a final reply")
        var completed = xs
        var history = xs
        x.parseEventMsg(["type":"task_complete","last_agent_message":"done"], sessionState:&history, sessionId:"s", rateLimitTimestamp:Date())
        precondition(history.pendingInputRequest == nil, "History with only a final completion message retires the question")
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"done"]]], sessionState:&completed, sessionId:"s", eventTimestamp:Date())
        precondition(completed.pendingInputRequest == nil, "A final reply must retire a question without a separate answer")
        x.parseResponseItem(["type":"function_call", "call_id":"fresh", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&completed, sessionId:"s", eventTimestamp:Date())
        precondition(completed.pendingInputRequest?.id == "fresh", "Later questions still appear")
        x.parseEventMsg(["type":"task_complete","last_agent_message":"  "], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && !xs.isActive, "An empty completion alone is not a final reply")
        precondition(x.lastCompletedTurn != nil, "task_complete announces Done")
        x.lastCompletedTurn = nil
        var multipart = CodexState()
        x.parseEventMsg(["type":"task_started"], sessionState:&multipart, sessionId:"s", rateLimitTimestamp:Date())
        x.parseResponseItem(["type":"message","role":"assistant","phase":"final_answer","content":[
            ["type":"output_text","text":"没收尾："],["type":"output_text","text":"等你登录。"]]],
            sessionState:&multipart, sessionId:"s", eventTimestamp:Date())
        x.parseEventMsg(["type":"task_complete","last_agent_message":""], sessionState:&multipart, sessionId:"s", rateLimitTimestamp:Date())
        precondition(multipart.result == "没收尾：等你登录。")
        precondition(x.lastCompletedTurn?.leftOpen == multipart.result, "A completion with no repeated text must use this turn's answer")
        func card(_ answer: String) -> String? { CompletedTurn(sessionId: "s", answer: answer, elapsed: nil).leftOpen }
        precondition(card("两处都改好了。\\n\\n收尾了：两处都改好。") == nil && card("原因是端口被占了。") == nil
                     && card("图画了一半。\\n\\n没收尾：第二批图还在画，画完我接着排版。") == nil, "Nothing left to the user, nothing for a card")
        precondition(card("改好了。\\n\\n**没收尾：等你看 [样稿](a.png)**") == "没收尾：等你看 样稿" && card("两种都行。\\n用第一种吗？") == "用第一种吗？")
        precondition(card("都改好了。\\n\\n收尾了：已推送。\\n\\n要清掉旧版吗？") == nil && card("没收尾：还剩两件：\\n- 首图：等你选。\\n- 旧版：不用清。") == "没收尾：还剩两件：首图：等你选。旧版：不用清。")
        x.lastCompletedTurn = nil
        var aborted = CodexState()
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        x.parseEventMsg(["type":"task_complete", "error":["codex_error_info":"usage_limit_exceeded"]], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        precondition(x.lastCompletedTurn == nil, "Aborted or rejected turns are not Done")
        func reply(_ call: String, indices: [Int]) throws -> [String: Any] {
            let answers: [[String: Any]] = try indices.map { index in
                let key = String(data: try JSONSerialization.data(withJSONObject: ["request_user_input_async", call, index]), encoding: .utf8)!
                return ["questionItemId": key, "answer": "정상"]
            }
            let body = String(data: try JSONSerialization.data(withJSONObject: answers), encoding: .utf8)!
            return ["type":"message", "role":"user", "content":[["type":"input_text", "text":"<send_user_message_question_reply>\\n" + body + "\\n</send_user_message_question_reply>"]]]
        }
        x.parseResponseItem(try reply("other-q", indices: [0, 1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Another request's answer must not dismiss this question")
        x.parseResponseItem(try reply("async-q", indices: [0]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Keep waiting for unanswered questions")
        x.parseResponseItem(try reply("async-q", indices: [1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The matching answers must dismiss the dropdown")
        x.parseResponseItem(["type":"function_call", "call_id":"notch-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        let notchReply = CodexAppIPC.questionReply(callId: "notch-q", answers: [(index: 0, question: "색상과 폭은 어떤가요?", answer: "정상"), (index: 1, question: "추가 의견", answer: "a/b")])!
        precondition(notchReply.contains(#""questionItemId":"[\\"request_user_input_async\\",\\"notch-q\\",0]""#) && notchReply.contains("a/b"), "The id is the app's JSON.stringify form, and slashes stay as typed")
        x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":notchReply]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The answer the notch sends through the Codex app must dismiss the dropdown")
        for prompt in ["켜놨어", "그냥 냅둬라 언제오는지만"] {
            x.parseResponseItem(["type":"function_call", "call_id":"text-reply-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseResponseItem(["type":"function_call_output", "call_id":"text-reply-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseEventMsg(["type":"task_complete"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":"<external_context>updated</external_context>"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest != nil, "Context updates must not dismiss an unanswered question")
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":prompt]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest == nil && xs.lastUserPrompt == prompt, "A normal chat reply or new instruction must retire the previous async question")
        }
        x.parseResponseItem(["type":"function_call", "call_id":"rejected-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseResponseItem(["type":"function_call_output", "call_id":"rejected-q", "output":#"{"accepted":false}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "A rejected question must not remain pending")
        let syncInput = #"{"questions":[{"header":"Test","question":"질문","options":[{"label":"선택","description":"설명"}]}]}"#
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"sync-q", "name":"request_user_input", "input":syncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.questions.first?.options.first?.description == "설명")
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"sync-q", "output":"answer"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "Existing blocking questions must still end on tool output")
        x.parseEventMsg(["type":"task_started"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.isActive)
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(!xs.isActive)
        xs.isTurnInProgress = true; xs.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        x.sessionStates["s"] = xs; x.markAllSessionsIdle()
        precondition(!x.state.isActive)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let oldDate = Date(timeIntervalSinceNow: -3600)
        let oldTimestamp = timestamp.string(from: oldDate)
        let imported = folder.appendingPathComponent("imported.jsonl")
        let oldCodexLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
        try Data(oldCodexLine.utf8).write(to: imported)
        let importedCodex = CodexFixture()
        importedCodex.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedCodex.state.isActive, "Fresh file mtime must not revive old imported reasoning")
        precondition(abs(importedCodex.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1)
        let appendedCodex = CodexFixture()
        appendedCodex.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(!appendedCodex.state.isActive, "Re-appended old reasoning must not start a turn")
        let oldClaudeLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n"
        try Data(oldClaudeLine.utf8).write(to: imported)
        let importedClaude = ClaudeFixture()
        importedClaude.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedClaude.state.isActive)
        precondition(abs(importedClaude.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1, "Sync mtime must not replace Claude activity time")
        // A session a program ran ends with a prompt snapshot after its reply, one line of about
        // 160 KB, past the 50 KB the history reads first: its 没收尾 must still be read.
        func jsonLine(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        let snapshotted = folder.appendingPathComponent("snapshotted.jsonl")
        let pastTimestamp = timestamp.string(from: Date(timeIntervalSinceNow: -180))
        let snapshottedLines = [
            try jsonLine(["type": "user", "timestamp": pastTimestamp, "message": ["role": "user", "content": "登录后继续"]]),
            try jsonLine(["type": "assistant", "timestamp": pastTimestamp,
                          "message": ["role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": "没收尾：等你登录"]]]]),
            try jsonLine(["type": "attachment", "attachment": ["type": "prompt_snapshot", "text": String(repeating: "x", count: 160_000)]]),
            try jsonLine(["type": "last-prompt", "lastPrompt": "登录后继续"])
        ]
        try Data((snapshottedLines.joined(separator: "\\n") + "\\n").utf8).write(to: snapshotted)
        let snapshottedClaude = ClaudeFixture()
        snapshottedClaude.loadRecentHistoryForSession(from: snapshotted, sessionId: "s")
        precondition(snapshottedClaude.state.standing == .asked && snapshottedClaude.state.result == "没收尾：等你登录",
                     "A reply behind a prompt snapshot still says the session waits on the user. Got \\(snapshottedClaude.state.standing), \\(snapshottedClaude.state.result ?? "nil")")
        let importing = CodexFixture()
        let importTimestamp = timestamp.string(from: Date())
        let importStart = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"task_started\\",\\"turn_id\\":\\"external-import-turn-1\\"}}"
        importing.parseJSONLLine(importStart, sessionId: "s")
        precondition(!importing.state.isActive, "External import must not start live activity")
        let importMessage = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"message\\",\\"role\\":\\"user\\",\\"content\\":[{\\"type\\":\\"input_text\\",\\"text\\":\\"Imported prompt\\"}]}}"
        importing.parseJSONLLine(importMessage, sessionId: "s")
        precondition(!importing.state.isActive && importing.state.lastUserPrompt == "Imported prompt")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "external-import-turn-1", with: "live-turn"), sessionId: "s")
        precondition(importing.state.isActive, "A real turn after import must still start")
        let liveUpdate = importing.state.lastUpdateTime
        importing.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate)
        importing.parseJSONLLine(importStart, sessionId: "s")
        importing.parseJSONLLine(importMessage.replacingOccurrences(of: "user", with: "assistant"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate, "Import must not end a running turn")
        let truncatedImport = CodexFixture()
        let importEnd = importStart.replacingOccurrences(of: "task_started", with: "task_complete")
        let discoveryFolder = folder.appendingPathComponent("discovery")
        try FileManager.default.createDirectory(at: discoveryFolder, withIntermediateDirectories: true)
        func sessionFile(_ id: String, _ body: String) throws -> URL {
            let file = discoveryFolder.appendingPathComponent("rollout-" + id + ".jsonl")
            let meta = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"\\(id)\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"Codex Desktop\\"}}\\n"
            try Data((meta + body + "\\n").utf8).write(to: file)
            return file
        }
        let importedOnly = try sessionFile("claude-only", importStart + "\\n" + importMessage + "\\n" + importEnd)
        let discovery = CodexFixture(); discovery.sessionsDir = discoveryFolder
        // An hour's keep time: "opened-old" last worked just past it.
        UserDefaults.standard.set(1, forKey: SessionRetention.hoursKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.isEmpty, "Claude-only imports must not appear as recent Codex sessions")
        let realStart = importStart.replacingOccurrences(of: "external-import-turn-1", with: "real-turn")
        _ = try sessionFile("real", realStart)
        _ = try sessionFile("opened-old", realStart.replacingOccurrences(of: importTimestamp, with: oldTimestamp))
        _ = try sessionFile("metadata-only", "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\"}}")
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real"], "Opening old conversations or settings must not count as Codex activity")
        let append = try FileHandle(forWritingTo: importedOnly)
        append.seekToEndOfFile(); append.write(Data((realStart + "\\n").utf8)); try append.close()
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real", "claude-only"], "Imported conversation must appear after genuine Codex work starts")
        let largeMetadata = "{\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\",\\"padding\\":\\"" + String(repeating: "동기화", count: 80_000) + "\\"}}"
        _ = try sessionFile("large-tail", realStart + "\\n" + largeMetadata)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "large-tail" }, "A large metadata record must not hide actual work")
        _ = try sessionFile("replayed-history", realStart + "\\n" + oldCodexLine)
        let restarted = CodexFixture(); restarted.sessionsDir = discoveryFolder; restarted.scanForSessions()
        precondition(restarted.availableSessions.contains { $0.id == "replayed-history" }, "Older replayed records must not hide recent real work after restart")
        let guardian = discoveryFolder.appendingPathComponent("rollout-guardian.jsonl")
        try Data(("{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"guardian\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"codex_chatgpt_ios_remote\\",\\"source\\":{\\"subagent\\":{\\"other\\":\\"guardian\\"}}}}\\n" + realStart + "\\n").utf8).write(to: guardian)
        restarted.scanForSessions()
        precondition(!restarted.availableSessions.contains { $0.id == "guardian" }, "A thread Codex starts for itself (the command reviewer) is not a session")
        try FileManager.default.removeItem(at: guardian)
        // A finished thread a program ran (`codex exec`) leaves after half an hour, and stays off
        // once its state has gone with it; new work brings it back.
        let execWork = timestamp.string(from: Date(timeIntervalSinceNow: -45 * 60))
        let execTurn = realStart.replacingOccurrences(of: importTimestamp, with: execWork).replacingOccurrences(of: "real-turn", with: "exec-turn")
        let execFile = discoveryFolder.appendingPathComponent("rollout-exec-thread.jsonl")
        try Data(("{\\"timestamp\\":\\"\\(execWork)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"exec-thread\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"codex_exec\\",\\"source\\":\\"exec\\"}}\\n"
                  + execTurn + "\\n" + execTurn.replacingOccurrences(of: "task_started", with: "task_complete") + "\\n").utf8).write(to: execFile)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "exec-thread" }, "Not read yet, a program's thread is listed")
        precondition(discovery.sessionStates["exec-thread"]?.standing == .done, "Read, it is finished")
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "exec-thread" }, "Finished more than half an hour ago, it leaves")
        precondition(discovery.sessionStates["exec-thread"] == nil, "Its state goes with it")
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "exec-thread" }, "And it stays off, though nothing says it is finished now")
        let execAppend = try FileHandle(forWritingTo: execFile)
        execAppend.seekToEndOfFile(); execAppend.write(Data((realStart.replacingOccurrences(of: "real-turn", with: "exec-turn-2") + "\\n").utf8)); try execAppend.close()
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "exec-thread" }, "New work brings it back")
        try FileManager.default.removeItem(at: execFile)
        discovery.scanForSessions()
        // An automation's thread goes the same way, unless an error stopped it: nothing else would tell of that.
        discovery.automationThreads = ["auto-done", "auto-failed", "auto-open"]
        let autoFiles = try discovery.automationThreads.map { id in
            let end = execTurn.replacingOccurrences(of: "task_started", with: "task_complete")
            return try sessionFile(id, execTurn + "\\n" + (id == "auto-failed" ? end.replacingOccurrences(of: "\\"turn_id\\"", with: "\\"error\\":{\\"message\\":\\"x\\"},\\"turn_id\\"") : id == "auto-open" ? "" : end))
        }
        discovery.scanForSessions()
        precondition(discovery.sessionStates["auto-failed"]?.ended?.failed == true && discovery.sessionStates["auto-done"]?.ended?.failed == false)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "auto-failed" } && !discovery.availableSessions.contains { $0.id == "auto-done" },
                     "Half an hour later a run that went wrong is still listed")
        precondition(discovery.availableSessions.contains { $0.id == "auto-open" }, "So is one left open, whose writer is only being looked for")
        for file in autoFiles { try FileManager.default.removeItem(at: file) }
        discovery.automationThreads = []
        discovery.scanForSessions()
        // The keep time and pins (`SessionRetention`): "opened-old" last worked an hour ago.
        UserDefaults.standard.removeObject(forKey: SessionRetention.hoursKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "The default keep time lists a session that went quiet an hour ago")
        UserDefaults.standard.set(1, forKey: SessionRetention.hoursKey)
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "An hour's keep time drops it")
        UserDefaults.standard.set("Terminal:/x#y\\nopened-old", forKey: SessionRetention.pinnedKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "A pinned session stays whatever the time")
        UserDefaults.standard.removeObject(forKey: SessionRetention.pinnedKey)
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "Unpinned, it goes")
        // Its page was opened: on the list for the keep time from then, as the user takes it off by hand.
        SessionRetention.seen = ["opened-old": Date()]
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "A thread the user just looked at stays")
        SessionRetention.seen = [:]
        // 搜索会话 brought it back: listed again for the keep time from then.
        SessionRetention.bringBack("opened-old")
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "A thread brought back is listed again")
        UserDefaults.standard.removeObject(forKey: SessionRetention.broughtBackKey)
        // Before the last shutdown: off the list, whatever the keep time.
        UserDefaults.standard.set(2, forKey: SessionRetention.hoursKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "Two hours list it again")
        UserDefaults.standard.set(Date(timeIntervalSinceNow: -60).timeIntervalSince1970, forKey: SessionRetention.clearedKey)
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "A shutdown since clears it")
        precondition(discovery.availableSessions.contains { $0.id == "real" }, "Work after the shutdown stays listed")
        UserDefaults.standard.removeObject(forKey: SessionRetention.clearedKey)
        // Closed by hand (`SessionRetention.closed`): off the list until Codex works in it again.
        SessionRetention.close(["opened-old"], at: Date(timeIntervalSinceNow: -60))
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "A session closed by hand leaves the list inside its keep time")
        precondition(discovery.availableSessions.contains { $0.id == "real" }, "Closing one session leaves the others listed")
        UserDefaults.standard.set("opened-old", forKey: SessionRetention.pinnedKey)
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "A pin does not bring a closed session back")
        UserDefaults.standard.removeObject(forKey: SessionRetention.pinnedKey)
        // The same thread written to after the close, as a session of its own so the fixture's others stay as they were.
        let reopened = try sessionFile("closed-then-worked", realStart)
        SessionRetention.close(["closed-then-worked"], at: Date(timeIntervalSinceNow: -60))
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "closed-then-worked" }, "Work after the close lists the session again")
        SessionRetention.close(["closed-then-worked"], at: Date(timeIntervalSinceNow: 60))
        discovery.sessionStates["closed-then-worked"] = nil
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "closed-then-worked" }, "Closed after its last work, it is off the list")
        SessionRetention.reopen("closed-then-worked")
        precondition(SessionRetention.closed["closed-then-worked"] == nil, "Reopening drops the mark")
        SessionRetention.close(["long-gone"], at: Date(timeIntervalSinceNow: -73 * 3600))
        SessionRetention.close(["just-now"])
        precondition(Set(SessionRetention.closed.keys) == ["opened-old", "just-now"], "Marks past the longest keep time are dropped. Got \\(SessionRetention.closed.keys.sorted())")
        // The brief knows a conversation by its own id; a Claude row's holds its folder too.
        SessionRetention.close(["Terminal:/a/b#talk"])
        precondition(SessionRetention.isClosed("talk", since: Date(timeIntervalSinceNow: -5))
                     && SessionRetention.isClosed("just-now", since: Date(timeIntervalSinceNow: -5)),
                     "A row closed by hand must be closed for the brief: its 待签 would stay")
        precondition(!SessionRetention.isClosed("talk", since: Date(timeIntervalSinceNow: 5)) && !SessionRetention.isClosed("alk", since: .distantPast),
                     "One that went on since asks again, and another conversation is untouched")
        try FileManager.default.removeItem(at: reopened)
        UserDefaults.standard.removeObject(forKey: SessionRetention.closedKey)
        discovery.sessionStates["closed-then-worked"] = nil
        discovery.scanForSessions()
        // A long thread Codex carried on in a new file, "rollout-<thread>_<page>.jsonl" (2026-12-14):
        // listed once, from the file written last, and closed by its id like any other.
        let firstPage = try sessionFile("paged", realStart)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: firstPage.path)
        let nextPage = discoveryFolder.appendingPathComponent("rollout-paged_next-page.jsonl")
        try FileManager.default.copyItem(at: firstPage, to: nextPage)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: nextPage.path)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.filter { $0.id == "paged" }.map(\\.jsonlFile.lastPathComponent) == [nextPage.lastPathComponent],
                     "A thread in two files is listed once, from the one written last")
        SessionRetention.close(["paged"])
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "paged" }, "Closing it takes its next file off too")
        try FileManager.default.removeItem(at: firstPage)
        try FileManager.default.removeItem(at: nextPage)
        UserDefaults.standard.removeObject(forKey: SessionRetention.closedKey)
        discovery.scanForSessions()
        let retained = discovery.availableSessions.first { $0.id == "real" }!
        var running = CodexState()
        running.activeTools = [CodexToolExecution(id: "tool", toolName: "Bash", argument: nil, startTime: oldDate)]
        discovery.sessionStates[retained.id] = running
        discovery.sessionWatchers[retained.id] = true
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: retained.jsonlFile.path)
        UserDefaults.standard.set(1, forKey: SessionRetention.hoursKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == retained.id }, "Quiet running tools must stay listed past the keep time")
        UserDefaults.standard.removeObject(forKey: SessionRetention.hoursKey)
        try Data((importMessage + "\\n" + importEnd + "\\n").utf8).write(to: imported)
        truncatedImport.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!truncatedImport.state.isActive, "History without the import start marker must finish idle")
        for agent in ["claude", "codex"] {
            let past = timestamp.string(from: Date(timeIntervalSinceNow: -180))
            let tool = agent == "claude" ? "{\\"timestamp\\":\\"\\(past)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"tool_use\\",\\"id\\":\\"q\\",\\"name\\":\\"AskUserQuestion\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(past)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"custom_tool_call\\",\\"call_id\\":\\"q\\",\\"name\\":\\"exec_command\\",\\"input\\":\\"{}\\"}}\\n"
            try Data(tool.utf8).write(to: imported)
            if agent == "claude" {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission, "Recent unanswered question must survive restart")
                precondition(f.state.standing == .blocked && f.state.standing.isUnderway, "A question in the middle of a turn stops it there")
                let last = f.state.lastUpdateTime
                f.parseJSONLLineForSession(oldClaudeLine, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission && f.state.lastUpdateTime == last)
            } else {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.hasActiveTools, "Recent running tool must survive restart")
            }
        }
        for agent in ["claude", "codex"] {
            let file = folder.appendingPathComponent(agent + ".jsonl")
            let nowTimestamp = timestamp.string(from: Date())
            let record = agent == "claude" ? "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
            let full = Data(record.utf8)
            let cut = full.count - 5
            try full.prefix(cut).write(to:file)
            if agent == "claude" {
                let f = ClaudeFixture()
                let h = try FileHandle(forReadingFrom:file)
                f.sessionReadPositions["s"] = h.seekToEndOfFile(); f.sessionFileHandles["s"] = h
                f.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                f.readNewSessionDataForSession(sessionId:"s")
                precondition(f.state.isActive, "History partial line must survive watcher startup")
                // Watched before its first prompt: who started it is read off the prompt when it comes.
                precondition(f.sessionStates["s"]?.origin == nil, "No prompt yet, so no origin")
                let w2 = try FileHandle(forWritingTo:file); w2.seekToEndOfFile()
                w2.write(Data("{\\"type\\":\\"user\\",\\"turnOrigin\\":\\"scheduled\\",\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"message\\":{\\"role\\":\\"user\\",\\"content\\":\\"每日巡检\\"}}\\n".utf8)); try w2.close()
                f.readNewSessionDataForSession(sessionId:"s")
                precondition(f.sessionStates["s"]?.origin?.kind == .scheduled && f.originByFile["/test.jsonl"]?.kind == .scheduled,
                             "A prompt written after the watch began still says a schedule started the session. Got \\(String(describing: f.sessionStates["s"]?.origin))")
                precondition(f.state.origin?.kind == .scheduled, "The selected session's copy has it too")
                try h.close()
                let fresh = ClaudeFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive, "Restart must retain fresh thinking")
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = ClaudeFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            } else {
                let f = CodexFixture()
                let h = try FileHandle(forReadingFrom:file)
                f.sessionReadPositions["s"] = h.seekToEndOfFile(); f.sessionFileHandles["s"] = h
                f.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                f.readNewSessionData(sessionId:"s")
                precondition(f.state.isActive)
                try h.close()
                let fresh = CodexFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive)
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = CodexFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            }
        }
        // How the last turn ended, which 没看 goes by: read past what the app writes after a reply,
        // after a relaunch, and from lines that come late.
        let ends = folder.appendingPathComponent("ends.jsonl")
        let repliedAt = JSONLDate.parse("2026-12-21T10:00:05.000Z")!
        let asks = #"{"type":"user","timestamp":"2026-12-21T10:00:00.000Z","origin":{"kind":"human"},"message":{"role":"user","content":"改一下"}}"#
        let replies = #"{"type":"assistant","timestamp":"2026-12-21T10:00:05.000Z","message":{"role":"assistant","model":"claude-opus-5-6","stop_reason":"end_turn","content":[{"type":"text","text":"好了"}]}}"#
        let bookkeeping = (0...100).map { #"{"type":"agent-name","agentName":"\\#($0)","sessionId":"s"}"# }
        try Data(([asks, replies] + bookkeeping + [""]).joined(separator: "\\n").utf8).write(to: ends)
        let relaunchedAfter = ClaudeFixture()
        relaunchedAfter.loadRecentHistoryForSession(from: ends, sessionId: "s")
        precondition(relaunchedAfter.state.ended == TurnEnd(at: repliedAt), "101 lines of the app's own after a reply don't hide it")
        let slept = ClaudeFixture()
        slept.parseJSONLLineForSession(replies, sessionId: "s")
        precondition(slept.sessionStates["s"]?.ended == TurnEnd(at: repliedAt), "A reply read long after it was written ended its turn all the same")
        slept.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -1)
        slept.parseJSONLLineForSession(asks, sessionId: "s")
        precondition(slept.sessionStates["s"]?.ended != nil, "A replayed line sets no turn going")
        func live(_ line: String) -> String {
            line.replacingOccurrences(of: #"2026-12-21T10:00:\\d\\d.000Z"#, with: milliseconds.string(from: Date()), options: .regularExpression)
        }
        slept.parseJSONLLineForSession(live(asks), sessionId: "s")
        precondition(slept.sessionStates["s"]?.ended == nil, "The next message does")
        slept.parseJSONLLineForSession(live(replies), sessionId: "s")
        precondition(slept.sessionStates["s"]?.ended?.failed == false)
        slept.parseJSONLLineForSession(live(asks).replacingOccurrences(of: "改一下", with: "[Request interrupted by user]"), sessionId: "s")
        precondition(slept.sessionStates["s"]?.ended == nil, "One the user stopped has no finish")

        // An error ends the turn only once the session stands still after it.
        func ago(_ seconds: TimeInterval) -> Date { Date(timeIntervalSinceNow: -seconds) }
        let failing = ClaudeFixture()
        let erroredAt = ago(20)
        failing.sessionStates["s"]?.unsettled = TurnEnd(at: erroredAt, failed: true)
        failing.settleEnds(["test": .init(isIdle: false, statusChangedAt: Date())])
        failing.settleEnds(["test": .init(isIdle: true, statusChangedAt: erroredAt.addingTimeInterval(-60))])
        failing.settleEnds([:])
        precondition(failing.sessionStates["s"]?.ended == nil, "Still trying; its status not written anew; its process gone only just now")
        failing.settleEnds(["test": .init(isIdle: true, statusChangedAt: erroredAt.addingTimeInterval(1))])
        precondition(failing.sessionStates["s"]?.ended == TurnEnd(at: erroredAt, failed: true) && failing.sessionStates["s"]?.unsettled == nil)

        // One that broke off is told too (the user, 2026-12-24): a turn no line ended broke off once nothing is left that
        // could go on with it. How each last line reads, the shapes from 45 days of transcripts:
        func said(_ role: String, _ content: String, at seconds: TimeInterval, _ more: String = "", stop: String = "null") -> String {
            #"{"type":"\\#(role)","entrypoint":"claude-desktop","timestamp":"\\#(milliseconds.string(from: ago(seconds)))"\\#(more),"message":{"role":"\\#(role)","model":"\\#(more.contains("Synthetic") ? "<synthetic>" : "claude-opus-5-6")","stop_reason":\\#(stop),"content":\\#(content)}}"#
        }
        let prompted = said("user", #""改一下颜色""#, at: 209)
        let calls = said("assistant", #"[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]"#, at: 205, stop: #""tool_use""#)
        func result(_ more: String = "", _ text: String = "ok") -> String {
            said("user", #"[{"type":"tool_result","tool_use_id":"t1","content":"\\#(text)"}]"#, at: 202, more)
        }
        let stops = #"[{"type":"text","text":"[Request interrupted by user for tool use]"}]"#
        func answers(_ text: String, stop: String = #""end_turn""#) -> String {
            said("assistant", #"[{"type":"text","text":"\\#(text)"}]"#, at: 200, stop: stop)
        }
        let thinks = said("assistant", #"[{"type":"thinking","thinking":""}]"#, at: 200)
        let underWay: [String: [String]] = [
            "the prompt alone": [said("user", #""改一下颜色""#, at: 200)], "thinking": [prompted, thinks],
            "words before a tool": [prompted, answers("先看一眼样式表。", stop: #""tool_use""#)], "a tool running": [prompted, calls],
            "its result": [prompted, calls, result()],
            "the app was quit": [prompted, calls, result("", "Exit code 137"), said("user", stops, at: 200, #","interruptedByShutdown":true"#)],
        ]
        let over: [String: [String]] = [
            "the user stopped it": [prompted, calls, result("", "x"), said("user", stops, at: 200)],
            "a tool that ends it": [prompted, calls, result(#","mcpMeta":{"_meta":{"claude/endTurn":true}}"#)],
            "it chose silence": [prompted, thinks, said("assistant", #"[{"type":"text","text":"No response requested."}]"#, at: 199,
                                                       #","closesQuietTurn":true,"note":"Synthetic""#, stop: #""stop_sequence""#)],
            "cut at its longest without a word": [prompted, said("assistant", #"[{"type":"thinking","thinking":""}]"#, at: 200, stop: #""max_tokens""#)],
        ]
        func read(_ lines: [String], _ set: (ClaudeFixture) -> Void = { _ in }) -> ClaudeFixture {
            let fixture = ClaudeFixture()
            fixture.launchedAt = ago(3600)
            fixture.isLoadingHistoryBySession["s"] = true
            for line in lines { fixture.parseJSONLLineForSession(line, sessionId: "s") }
            fixture.isLoadingHistoryBySession["s"] = false
            set(fixture)
            return fixture
        }
        typealias Live = [String: ClaudeFixture.LiveSessionRecord]
        func told(_ lines: [String], _ live: Live, _ set: (ClaudeFixture) -> Void = { _ in }) -> TurnEnd? {
            let fixture = read(lines, set)
            fixture.clearEndedSessions(live)
            fixture.settleEnds(live)
            let state = fixture.sessionStates["s"]!
            precondition(!state.standing.waitsOnYou && (state.ended == nil || state.standing == .done), "Told of one at rest, and never in red")
            return state.ended
        }
        for (name, lines) in underWay {
            precondition(read(lines).sessionStates["s"]!.unsettled?.brokeOff == true, "Under way: \\(name)")
            precondition(told(lines, [:])?.brokeOff == true, "Its process gone for good: \\(name)")
        }
        for (name, lines) in over {
            precondition(read(lines).sessionStates["s"]!.unsettled == nil && told(lines, [:]) == nil, "Over: \\(name)")
        }
        precondition(told([prompted, answers("改好了。")], [:]).map { !$0.stoppedShort } == true, "A reply is a finish, whatever its process does")
        // ...and who has the conversation now. `cut` ended 202 seconds ago.
        let cut = [prompted, calls, result()]
        let cutAt = read(cut).sessionStates["s"]!.unsettled!.at
        func live(idle: Bool = true, since: TimeInterval, startedAt: TimeInterval) -> Live {
            ["test": .init(isIdle: idle, statusChangedAt: ago(since), startedAt: ago(startedAt))]
        }
        precondition(told(cut, live(idle: false, since: 208, startedAt: 9000)) == nil, "Its process is at work: silence says nothing")
        precondition(told(cut, live(since: 150, startedAt: 9000)) == nil, "What ran it stands idle: over without a word")
        precondition(told(cut, live(since: 150, startedAt: 160))?.knownFrom.timeIntervalSince(cutAt) ?? 0 > 40, "A later process has it and doesn't go on")
        precondition(told(cut, live(since: 100, startedAt: 110)) == nil, "...or not yet: the Claude app does within seconds")
        precondition(told(cut, live(idle: false, since: 150, startedAt: 160)) == nil, "...or it does")
        precondition(told(cut, [:], { $0.lastSeenLive["test"] = ago(110) }) == nil, "Gone for less than two minutes")
        precondition(told(cut, [:], { $0.lastSeenLive["test"] = ago(130) })?.knownFrom.timeIntervalSince(cutAt) ?? 0 > 60,
                     "What was seen of it before its process went was seen of a turn at work")
        precondition(told(cut, [:], { $0.launchedAt = ago(60) }) == nil, "The notch only just launched: the apps may be on their way back as well")
        SessionAppResolver.macStarted = ago(150)
        precondition(told(cut, [:]).map { abs($0.knownFrom.timeIntervalSince(cutAt) - 52) < 2 } == true, "The Mac's restart took it: what was seen before was seen of a turn at work")
        SessionAppResolver.macStarted = nil
        let elsewhere = cut.map { $0.replacingOccurrences(of: "claude-desktop", with: "claude-vscode") }
        precondition(told(elsewhere, [:]) == nil, "A host that may never register: nothing says its process is gone")
        precondition(told(elsewhere, [:], { $0.lastSeenLive["test"] = ago(130) })?.brokeOff == true, "...unless it did before")
        precondition(told(cut, [:], { $0.sessionJSONLPaths["s"] = "/example/ssh-1/test.jsonl" }) == nil, "A copy of one on an SSH host: it may be at work over there")
        // Behind its last message can be more than a megabyte of the app's own records, and among
        // them what looks like one: the messages it sends along, a note of its own.
        let buried = folder.appendingPathComponent("buried.jsonl")
        let record = try jsonLine(["type": "attachment", "attachment": ["type": "prompt_snapshot", "text": String(repeating: "x", count: 600_000)]])
        let sent = Array(repeating: #"{"type":"api-request-blob","message":{"role":"user","content":"改一下颜色"}}"#, count: 60)
        let note = said("user", #"[{"type":"text","text":"[Image: original 200x100]"}]"#, at: 201, #","isMeta":true"#)
        try Data(((cut + [record, note, record, note] + sent).joined(separator: "\\n") + "\\n").utf8).write(to: buried)
        let dug = ClaudeFixture()
        dug.loadRecentHistoryForSession(from: buried, sessionId: "s")
        precondition(dug.sessionStates["s"]!.unsettled?.at == cutAt, "Under way, as its last message says")
        // What a next-step box asks waits on, unless the notch saw its process go or it was a terminal's.
        let boxed = [prompted, said("assistant", #"[{"type":"tool_use","id":"t1","name":"mcp__ccd_turn__wrap_up","input":{"ask":"要合并吗？","actions":[{"label":"合并"}]}}]"#,
                                    at: 205, stop: #""tool_use""#), result()]
        func standing(_ lines: [String], _ set: (ClaudeFixture) -> Void = { _ in }) -> SessionStanding {
            let fixture = read(lines, set)
            fixture.clearEndedSessions([:])
            fixture.settleEnds([:])
            return fixture.sessionStates["s"]!.standing
        }
        for lines in [boxed, boxed + [answers("做完了。")]] {
            precondition(standing(lines) == .asked, "Asked before the notch launched: still theirs to answer")
            precondition(standing(lines, { $0.lastSeenLive["test"] = ago(130) }) == .done)
            precondition(standing(lines.map { $0.replacingOccurrences(of: "claude-desktop", with: "cli") }) == .done)
        }
        // What they answered is no longer asked, in whichever form the app keeps their words, also when
        // the turn breaks off before its first one.
        let open = [prompted, answers("没收尾：等你定要不要合并。")]
        let own = ["plain": #""合并""#, "beside a picture": #"[{"type":"image","source":{}},{"type":"text","text":"合并"}]"#,
                   "below a reminder": #"[{"type":"text","text":"<system-reminder>x</system-reminder>"},{"type":"text","text":"合并"}]"#,
                   "to a part of the reply": #""<!-- reply 1 -->\\n> 等你定要不要合并\\n\\n合并""#,
                   "pasted": #""<pasted_content id=\\"1\\">\\n合并\\n</pasted_content>""#, "a picture alone": #"[{"type":"image","source":{}}]"#,
                   "beside a command": #"[{"type":"text","text":"<command-name>/model</command-name>"},{"type":"text","text":"合并"}]"#]
        for (name, words) in own {
            let answered = open + [said("user", words, at: 199)]
            precondition(standing(open) == .asked && standing(answered) == .done && told(answered, [:])?.brokeOff == true, "Answered: \\(name)")
            precondition(read(answered).state.recentMessages.last.map { $0.role == .user && ["合并", "(첨부)"].contains($0.text) } == true, "In their own words: \\(name)")
        }
        for words in [note.replacingOccurrences(of: "original", with: "source"), said("user", #""<command-name>/model</command-name>""#, at: 199)] {
            precondition(standing(open + [words]) == .asked, "Claude Code's own line answers nothing")
        }
        // Nor does it begin a turn: what a skill hands on to Claude follows its command in a line of its own.
        let finished = [prompted, answers("改好了。")], typed = [said("user", #""<command-name>/model</command-name>""#, at: 5),
                                                             said("user", #""<local-command-stdout>Set model</local-command-stdout>""#, at: 5)]
        precondition(read(finished + typed).state.standing == .done && read(open + typed).state.standing == .asked, "Nothing is under way")
        // The reply before it is still the last, and its finish stands. So it is after the app's filler,
        // written when it chooses silence.
        let filler = said("assistant", #"[{"type":"text","text":"No response requested."}]"#, at: 198, #","note":"Synthetic""#, stop: #""stop_sequence""#)
        for after in [typed, [filler]] {
            let state = read(finished + after).state
            precondition(told(finished + after, [:]).map { !$0.stoppedShort } == true && state.model == "claude-opus-5-6")
            precondition(state.recentMessages.last { $0.role == .assistant }?.text == "改好了。" && state.recentMessages.last?.text != "No response requested.")
        }
        precondition(read([prompted, calls] + typed).state.standing == .working, "Typed while it works, the turn goes on")
        precondition(read(finished + [typed[0], said("user", #"[{"type":"text","text":"按清单验收"}]"#, at: 5, #","isMeta":true"#)]).state.standing == .working)
        // A side chat is a copy of the conversation it was opened from, its turn under way included.
        let copy = folder.appendingPathComponent("test.jsonl")
        try Data((cut.joined(separator: "\\n") + "\\n").utf8).write(to: copy)
        func inFile(_ lines: [String], made: TimeInterval) throws -> TurnEnd? {
            try FileManager.default.setAttributes([.creationDate: ago(made)], ofItemAtPath: copy.path)
            return told(lines, [:]) {
                $0.sessionJSONLPaths["s"] = copy.path
                $0.sessionStates["s"]!.origin = ClaudeOrigin.read(line: Data(lines[0].utf8))
            }
        }
        var ended = try inFile(cut, made: 190)
        precondition(ended == nil, "A turn older than its own file is another's")
        ended = try inFile(cut, made: 208.9)
        precondition(ended?.brokeOff == true, "Its own")
        ended = try inFile([prompted], made: 206.7)
        precondition(ended?.brokeOff == true, "Cut before a word came: a new file is up to 2.3 s younger than its first prompt")
        // Its first line is a picture too long to look through for where it came from.
        func unread(made: TimeInterval) -> Bool {
            ClaudeOrigin.isCopied(.brokenOff(at: ago(200)), from: nil, file: ago(made))
        }
        precondition(!unread(made: 199) && unread(made: 100), "Goes by the last line instead: its own when the file is as old")
        // Watched all along, and taken up again after it was told.
        let watched = ClaudeFixture()
        watched.launchedAt = ago(3600)
        watched.parseJSONLLineForSession(calls.replacingOccurrences(of: #""timestamp":"[^"]*""#, with: #""timestamp":"\\#(milliseconds.string(from: ago(5)))""#,
                                                                    options: .regularExpression), sessionId: "s")
        precondition(watched.state.isActive && watched.state.unsettled?.brokeOff == true && watched.state.ended == nil, "At work")
        watched.sessionStates["s"]!.lastUpdateTime = ago(200)
        watched.sessionStates["s"]!.unsettled = .brokenOff(at: ago(200))
        watched.lastSeenLive["test"] = ago(150)
        watched.clearEndedSessions([:])
        watched.settleEnds([:])
        precondition(!watched.state.isActive && watched.state.ended?.brokeOff == true && !watched.state.isSettled)
        watched.parseJSONLLineForSession(live(asks), sessionId: "s")
        precondition(watched.state.isActive && watched.state.ended == nil, "Gone on with, it is at work like any other")

        let ssh = ClaudeFixture()
        func hook(_ event: String, _ more: [String: Any] = [:]) {
            ssh.handleRemoteHook(host: "fixture", json: ["session_id": "ssh", "cwd": "/example", "hook_event_name": event].merging(more) { $1 })
        }
        hook("UserPromptSubmit", ["prompt": "改一下"])
        hook("Stop", ["clangnotch_history": true])
        let sshRow = ssh.remoteSessions["ssh"]!.id
        precondition(ssh.sessionStates[sshRow]?.ended == nil, "A host's turn from before this Mac listened is no finish")
        hook("UserPromptSubmit", ["prompt": "再改一下"])
        hook("Stop")
        precondition(ssh.sessionStates[sshRow]?.ended != nil)
        hook("UserPromptSubmit", ["prompt": "好"])
        precondition(ssh.sessionStates[sshRow]?.ended == nil)

        let finishing = CodexFixture()
        func event(_ type: String, _ more: String = "", at date: Date = Date()) {
            finishing.parseJSONLLine(#"{"timestamp":"\\#(milliseconds.string(from: date))","type":"event_msg","payload":{"type":"\\#(type)"\\#(more)}}"#, sessionId: "s")
        }
        var threadEnd: TurnEnd? { finishing.sessionStates["s"]?.ended }
        event("task_started", #","turn_id":"t1""#)
        event("task_complete", #","turn_id":"t1","last_agent_message":"好了""#)
        precondition(threadEnd?.turn == "t1" && threadEnd?.failed == false)
        event("task_started", #","turn_id":"t2""#)
        precondition(threadEnd == nil)
        event("task_complete", #","turn_id":"t2","error":{"message":"x"}"#)
        precondition(threadEnd?.turn == "t2" && threadEnd?.failed == true)
        event("task_started", #","turn_id":"t3""#)
        event("turn_aborted", #","turn_id":"t3""#)
        precondition(threadEnd == nil, "Stopped by the user")
        finishing.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -900)
        event("task_complete", #","turn_id":"t4""#, at: Date(timeIntervalSinceNow: -600))
        precondition(threadEnd?.turn == "t4", "Read ten minutes late it ended all the same")
        event("task_complete", #","turn_id":"t0""#, at: Date(timeIntervalSinceNow: -1800))
        precondition(threadEnd?.turn == "t4", "...but nothing older than what is known counts")

        // A Codex turn's last line is an event, but for one whose writer went away without one.
        func codexLine(_ kind: String, _ payload: String, at seconds: TimeInterval) -> String {
            #"{"timestamp":"\\#(milliseconds.string(from: ago(seconds)))","type":"\\#(kind)","payload":\\#(payload)}"#
        }
        let begun = codexLine("event_msg", #"{"type":"task_started","turn_id":"t"}"#, at: 700)
        func runs(at seconds: TimeInterval) -> String {
            codexLine("response_item", #"{"type":"function_call","call_id":"c","name":"exec_command","arguments":"{}"}"#, at: seconds)
        }
        let reasons = codexLine("response_item", #"{"type":"reasoning"}"#, at: 690)
        let refusal = "This action was rejected due to unacceptable risk."
        func refused(at seconds: TimeInterval) -> [String] {
            [codexLine("event_msg", #"{"type":"item_completed","item":{"type":"mcp_tool_call","error":{"message":"\\#(refusal) x"}}}"#, at: seconds),
             codexLine("response_item", #"{"type":"function_call_output","call_id":"c","output":[{"type":"input_text","text":"\\#(refusal) x"}]}"#, at: seconds)]
        }
        func abort(at seconds: TimeInterval, _ more: String = #","completed_at":1798140000"#) -> String {
            codexLine("event_msg", #"{"type":"turn_aborted","turn_id":"t","reason":"interrupted"\\#(more)}"#, at: seconds)
        }
        // The thread as the notch has it: its file, who has that open, and when the Mac started.
        func rollout(_ lines: [String], open: Bool = false, reopenedAt: Date? = nil, bootedAt: Date? = nil, host: String? = nil,
                    _ set: (CodexFixture) -> Void = { _ in }) async throws -> CodexFixture {
            let file = folder.appendingPathComponent("rollout-\\(UUID().uuidString).jsonl")
            try Data((lines.joined(separator: "\\n") + "\\n").utf8).write(to: file)
            let fixture = CodexFixture()
            fixture.launchedAt = ago(3600)
            SessionAppResolver.macStarted = bootedAt
            defer { SessionAppResolver.macStarted = nil }
            let mirrored = host.map { CodexSession.remoteMirrorRoot.appendingPathComponent($0 + "/" + file.lastPathComponent) }
            fixture.availableSessions = [CodexSession(id: "s", cwd: "/x", timestamp: Date(), jsonlFile: mirrored ?? file)]
            if !open { SessionAppResolver.closed.insert(file.path) }
            SessionAppResolver.reopened[file.path] = reopenedAt
            fixture.loadRecentHistoryForSession(from: file, sessionId: "s")
            set(fixture)
            fixture.markAllSessionsIdle()
            fixture.clearEndedSessions()
            // The look at who has the file open is in the background, late on a busy Mac.
            if host == nil, fixture.endedCheckTimes["s"] != nil {
                for _ in 0..<400 where !SessionAppResolver.asked.withLock({ $0.contains(file.path) }) {
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            try await Task.sleep(for: .milliseconds(30))
            fixture.settleEnds()
            return fixture
        }
        func breaksOff(_ lines: [String], open: Bool = false, reopenedAt: Date? = nil, bootedAt: Date? = nil, host: String? = nil,
                       _ set: (CodexFixture) -> Void = { _ in }) async throws -> Bool {
            let state = try await rollout(lines, open: open, reopenedAt: reopenedAt, bootedAt: bootedAt, host: host, set).sessionStates["s"]!
            precondition(!state.standing.waitsOnYou && !state.isActive, "At rest, and never in red")
            return state.ended?.brokeOff == true
        }
        for (name, lines) in ["reasoning": [begun, reasons], "a tool running": [begun, runs(at: 650)], "only begun": [begun]] {
            var told = try await breaksOff(lines)
            precondition(told, "Its writer gone: \\(name)")
            told = try await breaksOff(lines, open: true)
            precondition(!told, "Its writer there: silence says nothing. \\(name)")
            told = try await breaksOff(lines, open: true, reopenedAt: ago(300))
            precondition(told, "Only opened again since: \\(name)")
            told = try await breaksOff(lines, open: true, reopenedAt: ago(800))
            precondition(!told, "By what ran it: \\(name)")
            told = try await breaksOff(lines, host: "server")
            precondition(!told, "A host that doesn't answer may only have lost its connection. \\(name)")
        }
        // A turn's start is mostly out of reach of what is read of its file at first.
        let far = codexLine("world_state", "{\\"state\\":\\"\\(String(repeating: "x", count: 60_000))\\"}", at: 660)
        for (name, lines) in ["at work": [begun, far, runs(at: 650)], "asked": [begun, far, codexLine("response_item", #"{"type":"message","role":"user","content":[]}"#, at: 650)]] {
            let told = try await breaksOff(lines)
            precondition(told, "Its start is far back: \\(name)")
        }
        var told = try await breaksOff([begun, runs(at: 650), far, codexLine("event_msg", #"{"type":"token_count"}"#, at: 640)]) { fixture in
            precondition(abs(fixture.sessionStates["s"]!.lastUpdateTime!.timeIntervalSince(ago(650))) < 2,
                         "Dated by its last work, as it was while it was followed: seen then, it is no news after a relaunch")
        }
        precondition(told, "One long line is all that was read of it")
        let answer = codexLine("response_item", #"{"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"好了"}]}"#, at: 600)
        told = try await breaksOff([begun, far, answer])
        precondition(!told, "The answer is out in full, only its end line is missing")
        let opening = codexLine("response_item", #"{"type":"message","role":"user","content":[{"type":"input_text","text":"<context>x</context>"}]}"#, at: 600)
        told = try await breaksOff([abort(at: 601, ""), opening])
        precondition(!told, "A copy of another thread that nobody has spoken in yet has no turn")
        let output = codexLine("response_item", #"{"type":"function_call_output","call_id":"c","output":"ok"}"#, at: 610)
        told = try await breaksOff([runs(at: 620), output, abort(at: 601, ""), opening])
        precondition(!told, "...nor one that brought the other's work along")
        told = try await breaksOff([begun, abort(at: 601, ""), far, output, opening])
        precondition(!told, "...however far back that ended")
        // Read long after it was written (the Mac slept just then), an end is still that turn's end,
        // and nothing it had running goes on.
        for (name, end) in ["done": #"{"type":"task_complete","turn_id":"t","last_agent_message":"好了"}"#,
                            "failed": #"{"type":"task_complete","turn_id":"t","error":{"message":"x"}}"#,
                            "stopped": #"{"type":"turn_aborted","turn_id":"t","completed_at":1798140000}"#] {
            let state = try await rollout([begun]) { fixture in
                fixture.parseJSONLLine(codexLine("event_msg", #"{"type":"task_started","turn_id":"t"}"#, at: 0), sessionId: "s")
                fixture.parseJSONLLine(runs(at: 0), sessionId: "s")
                precondition(fixture.sessionStates["s"]!.isActive && fixture.sessionStates["s"]!.hasActiveTools)
                fixture.sessionStates["s"]!.lastUpdateTime = ago(620)
                fixture.parseJSONLLine(codexLine("event_msg", end, at: 600), sessionId: "s")
                precondition(!fixture.sessionStates["s"]!.isActive && !fixture.sessionStates["s"]!.hasBegun && fixture.lastCompletedTurn == nil,
                             "Over, and no news: \\(name)")
            }.sessionStates["s"]!
            precondition(state.unsettled == nil && state.ended?.brokeOff != true, "It didn't break off: \\(name)")
            precondition(name == "done" ? state.ended?.failed == false && state.lastAgentMessage == "好了"
                         : name == "failed" ? state.ended?.failed == true : state.ended == nil, name)
        }
        told = try await breaksOff([begun, codexLine("event_msg", #"{"type":"task_complete","turn_id":"t","last_agent_message":"好了"}"#, at: 600)])
        precondition(!told, "Done, whatever became of its writer")
        // An abort reads the same whoever stopped the turn.
        told = try await breaksOff([begun, runs(at: 610), abort(at: 600)])
        precondition(!told, "The user stopped it")
        told = try await breaksOff([begun, runs(at: 610)] + refused(at: 600.01) + [abort(at: 600)])
        precondition(told, "Codex did, right after its reviewer turned a call down")
        told = try await breaksOff([begun, runs(at: 640)] + refused(at: 629) + [abort(at: 600)])
        precondition(!told, "The user did, half a minute after such a refusal")
        told = try await breaksOff([begun, runs(at: 610), codexLine("response_item", #"{"type":"function_call_output","call_id":"c","output":"\\#(String(repeating: "x", count: 300)) \\#(refusal)"}"#, at: 600.01), abort(at: 600)])
        precondition(!told, "A call that only read those words was turned down by nobody")
        told = try await breaksOff([begun, runs(at: 610), abort(at: 600)], bootedAt: ago(540))
        precondition(told, "The Mac's restart did")
        told = try await breaksOff([begun, runs(at: 610), abort(at: 600)], bootedAt: ago(400))
        precondition(!told, "...but not three minutes later")
        told = try await breaksOff([begun, runs(at: 610), abort(at: 600)], bootedAt: ago(700))
        precondition(!told, "...nor one before the turn")
        told = try await breaksOff([abort(at: 600, "")], bootedAt: ago(540))
        precondition(!told, "The abort at the head of a copy is the other thread's")
        // ChatGPT quitting writes it too, into the threads it runs.
        for (originator, quit, breaks) in [("Codex Desktop", 597.0, true), ("codex_chatgpt_ios_remote", 597, true), ("codex_cli_rs", 597, false), ("Codex Desktop", 580, false)] {
            let fixture = try await rollout([begun, runs(at: 610), abort(at: 600)], open: true) {
                $0.availableSessions[0].originator = originator
                $0.chatGPTQuitAt = ago(quit)
            }
            fixture.chatGPTQuitAt = ago(597)
            fixture.settleEnds()
            precondition(fixture.sessionStates["s"]!.ended?.brokeOff == breaks || !breaks && fixture.sessionStates["s"]!.ended == nil,
                         "\\(originator), \\(quit)")
        }
        SessionAppResolver.chatGPTStarted = ago(590)
        for (launched, breaks) in [(300.0, true), (3600, false)] {
            let before = try await rollout([begun, runs(at: 610), abort(at: 600)]) {
                $0.availableSessions[0].originator = "Codex Desktop"
                $0.launchedAt = ago(launched)
            }
            before.settleEnds()
            precondition((before.sessionStates["s"]!.ended?.brokeOff == true) == breaks,
                         "Its next start tells of what the notch wasn't there to see, and only of that")
        }
        SessionAppResolver.chatGPTStarted = nil
        let quitting = try await rollout([begun, runs(at: 5), abort(at: 3)]) {
            $0.availableSessions[0].originator = "Codex Desktop"
            $0.chatGPTQuitAt = ago(2)
        }
        precondition(quitting.sessionStates["s"]!.stoppedAt != nil, "It gets the time to be gone")
        quitting.parseJSONLLine(codexLine("event_msg", #"{"type":"task_started","turn_id":"t2"}"#, at: 0), sessionId: "s")
        precondition(quitting.sessionStates["s"]!.stoppedAt == nil, "Gone on with, nothing is asked any more")
        // A silence is over once the turn goes on, or ends: the row of a schedule's then leaves in time.
        for (name, next) in ["goes on": runs(at: 1), "ends": codexLine("event_msg", #"{"type":"task_complete","turn_id":"t","last_agent_message":"好了"}"#, at: 600)] {
            let silent = try await rollout([begun, runs(at: 650)], open: true)
            precondition(silent.sessionStates["s"]!.leftOpenAt != nil, "Silent, and its writer there")
            silent.parseJSONLLine(next, sessionId: "s")
            precondition(silent.sessionStates["s"]!.leftOpenAt == nil, "It \\(name)")
        }
        // Two minutes for the app to go on with it by itself, from when its writer was last there.
        told = try await breaksOff([begun, runs(at: 650)]) { $0.endedCheckTimes["s"] = ago(70) }
        precondition(!told, "Its writer was there a minute ago")
        let left = try await rollout([begun, runs(at: 650)]) { $0.endedCheckTimes["s"] = ago(130) }.sessionStates["s"]!.ended
        precondition(left.map { $0.brokeOff && $0.knownFrom.timeIntervalSince($0.at) > 500 } == true,
                     "What was seen of it while its writer was there was seen of a turn at work")
        let shutDown = try await rollout([begun, runs(at: 650)], bootedAt: ago(400)).sessionStates["s"]!.ended
        precondition(shutDown.map { $0.brokeOff && abs($0.knownFrom.timeIntervalSince($0.at) - 250) < 2 } == true, "The Mac's restart took its writer")
        told = try await breaksOff([begun, reasons]) { $0.launchedAt = ago(60) }
        precondition(!told, "The notch only just launched")
        let resumed = try await rollout([begun, runs(at: 650)])
        resumed.parseJSONLLine(codexLine("event_msg", #"{"type":"task_started","turn_id":"t2"}"#, at: 0), sessionId: "s")
        precondition(resumed.state.isActive && resumed.state.ended == nil && resumed.state.unsettled == nil, "Gone on with, it is at work like any other")

        // Antigravity's own record says how a run ended that no answer ended.
        func gemini(_ run: GeminiSummaries.Run?, at seconds: TimeInterval = 200, by gone: TimeInterval? = nil, answered: Bool = false,
                    _ set: (GeminiFixture) -> Void = { _ in }) -> GeminiState {
            let fixture = GeminiFixture()
            fixture.launchedAt = ago(3600)
            fixture.availableSessions = [GeminiSession(id: "g", host: .cli, cwd: "/x", transcript: URL(fileURLWithPath: "/g"), timestamp: Date())]
            var state = GeminiState()
            state.unsettled = .brokenOff(at: ago(gone ?? seconds))
            fixture.turns.add("g", state)
            fixture.row = run.map { .init(run: $0) }
            fixture.transcripts["g"] = .init(endedAt: answered ? ago(seconds) : nil, lastStepAt: ago(seconds))
            set(fixture)
            fixture.settleEnds()
            return fixture.turns.states["g"]!
        }
        for run in [GeminiSummaries.Run.cut, .going] {
            let state = gemini(run, by: 150)
            precondition(state.ended.map { $0.brokeOff && abs($0.knownFrom.timeIntervalSince($0.at) - 50) < 1 } == true && state.unsettled == nil,
                         "Broken off at its last step, known since its process went")
            precondition(gemini(run, by: 100).ended == nil && gemini(run, by: 100).unsettled != nil, "Not two minutes yet")
            precondition(gemini(run) { $0.launchedAt = ago(60) }.ended == nil, "The notch only just launched")
        }
        precondition(gemini(.going) { $0.held = true }.ended == nil, "What runs it is there: silence says nothing")
        precondition(gemini(.over).ended == nil && gemini(.over).unsettled == nil, "The user stopped it")
        precondition(gemini(.over, answered: true).ended?.stoppedShort == false, "Answered, its Stop missed")
        precondition(gemini(.failed, at: 5).ended?.failed == true, "Given up on an error: told at once, as for the others")
        precondition(gemini(.failed, at: 290, by: 5).ended.map { abs($0.knownFrom.timeIntervalSinceNow + 5) < 2 } == true,
                     "Tried again for minutes after its last step: a look meanwhile saw it at work")
        precondition(gemini(nil).ended == nil && gemini(nil).unsettled != nil, "No record yet")
        // A step says only when it began: the Mac's restart cut it, minutes after a look at it.
        SessionAppResolver.macStarted = ago(150)
        let restartedIn = gemini(.going).ended, failedBefore = gemini(.failed).ended
        precondition(restartedIn.map { abs($0.knownFrom.timeIntervalSince($0.at) - 50) < 1 } == true, "At work until then")
        precondition(failedBefore.map { abs($0.at.timeIntervalSinceNow + 200) < 1 } == true, "An error keeps its own time")
        SessionAppResolver.macStarted = nil

        for path in CommandLine.arguments.dropFirst() {
            let file = URL(fileURLWithPath: path)
            if file.lastPathComponent.hasPrefix("rollout-") {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count)")
                // Copy only for the test: fresh mtime reproduces opening/importing without changing the user's log.
                let snapshotFolder = folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
                let snapshot = snapshotFolder.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: snapshot)
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: snapshot.path)
                let d = CodexFixture(); d.sessionsDir = snapshotFolder; d.scanForSessions()
                print("LIVE DISCOVERY WITH FRESH MTIME: \\(file.lastPathComponent) listed=\\(!d.availableSessions.isEmpty)")
            } else {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count)")
            }
        }
        try lateJoins()
        try toolsSideBySide()
        try movedFolder()
        try taskNote()
        try heldFinish()
        try notesThatBegin()
        try workflowAgents()
        try planBefore()
        print("PASS: discovery excludes import/open/settings-only sessions; real Codex work, tools and questions preserved; restart and split JSONL/UTF-8")
    }

    static func stamp(_ secondsAgo: Double) -> String { Date(timeIntervalSinceNow: -secondsAgo).ISO8601Format(.init(includingFractionalSeconds: true)) }

    /// A Codex turn taken up 200 KB in: its permissions still get a card, and its question is still there.
    static func lateJoins() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func line(_ type: String, _ payload: [String: Any], _ ago: Double) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: ["timestamp": stamp(ago), "type": type, "payload": payload]), as: UTF8.self)
        }
        func user(_ text: String, _ ago: Double) -> String {
            line("response_item", ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]], ago)
        }
        let work = (0..<220).map { i in
            line("response_item", ["type": "function_call_output", "call_id": "w\\(i)", "output": String(repeating: "x", count: 1000)], 30)
        }
        let ask = line("response_item", ["type": "function_call", "name": "request_user_input_async", "call_id": "q",
                                         "arguments": #"{"questions":[{"question":"用哪个?","options":["A","B"]}]}"#], 50)
        let accepted = line("response_item", ["type": "function_call_output", "call_id": "q", "output": #"{"accepted":true}"#], 49)
        let begun = [line("event_msg", ["type": "task_started", "turn_id": "t"], 60), user("做吧", 59),
                     line("turn_context", ["turn_id": "t", "model": "gpt", "approval_policy": "on-request", "approvals_reviewer": "user"], 58)]
        func read(_ lines: [String]) throws -> CodexState {
            try Data((lines.joined(separator: "\\n") + "\\n").utf8).write(to: file)
            let f = CodexFixture()
            f.loadRecentHistoryForSession(from: file, sessionId: "s")
            return f.sessionStates["s"]!
        }
        let late = try read(begun + [ask, accepted] + work)
        precondition(late.canReviewPermission(turnID: "t") && late.model == "gpt", "A turn begun out of reach has its card")
        precondition(late.pendingInputRequest?.id == "q", "A question asked out of reach still waits")
        precondition(late.isTurnInProgress && !late.activeTools.contains { $0.id == "q" })
        let answered = try read(begun + [ask, accepted, user("用 A", 40)] + work)
        precondition(answered.inputRequest == nil, "Answered in the chat since")
        let refused = try read(begun + [ask, line("response_item", ["type": "function_call_output", "call_id": "q", "output": "{}"], 49)] + work)
        precondition(refused.inputRequest == nil,
                     "Not taken, or answered")
        let earlier = [line("event_msg", ["type": "task_started", "turn_id": "e"], 90), ask, line("event_msg", ["type": "task_complete", "turn_id": "e"], 61)]
        let next = try read(earlier + begun + work)
        precondition(next.inputRequest == nil, "An earlier turn's question is not this one's")
        let over = try read(begun + [ask, accepted] + work + [line("event_msg", ["type": "task_complete", "turn_id": "t"], 5)])
        precondition(!over.canReviewPermission(turnID: "t") && over.inputRequest == nil, "A turn that is over asks nothing")
    }

    static func claude(_ role: String, _ content: Any, _ ago: Double, _ more: [String: Any] = [:], stop: String? = nil) -> String {
        var message: [String: Any] = ["role": role, "content": content]
        if role == "assistant" { message["id"] = UUID().uuidString }
        if let stop { message["stop_reason"] = stop }
        return String(decoding: try! JSONSerialization.data(withJSONObject: ["type": role, "timestamp": stamp(ago), "message": message]
            .merging(more) { $1 }, options: .withoutEscapingSlashes), as: UTF8.self)
    }

    /// Two tools at once: the first one's result comes after a later line, stamped before it.
    static func toolsSideBySide() throws {
        let f = ClaudeFixture()
        for line in [claude("assistant", [["type": "tool_use", "id": "a", "name": "Read", "input": [:]]], 9),
                     claude("assistant", [["type": "tool_use", "id": "b", "name": "Bash", "input": [:]]], 8),
                     claude("user", [["type": "tool_result", "tool_use_id": "a"]], 8.5)] {
            f.parseJSONLLineForSession(line, sessionId: "s")
        }
        precondition(f.sessionStates["s"]!.activeTools.map(\\.id) == ["b"] && f.sessionStates["s"]!.recentTools.map(\\.id) == ["a"],
                     "A result stamped a moment early still ends its tool")
        // Output cut inside an emoji leaves half of one, which no JSON reader takes.
        let half = claude("user", [["type": "tool_result", "tool_use_id": "b", "content": "HALF 😀"]], 7).replacingOccurrences(of: "HALF", with: #"\\ud83d"#)
        f.parseJSONLLineForSession(half, sessionId: "s")
        precondition(!f.sessionStates["s"]!.hasActiveTools, "Half an emoji in its output, and it is over all the same")
        // A message's lines are all written once it is finished, each with the time its part was done.
        let late = ClaudeFixture()
        late.parseJSONLLineForSession(claude("assistant", [["type": "tool_use", "id": "c", "name": "Write", "input": [:]]], 370), sessionId: "s")
        precondition(late.sessionStates["s"]!.activeTools.map(\\.id) == ["c"], "A step before a long file comes minutes late")
    }

    /// A background agent's report starts another turn: until that one speaks, the session is at work,
    /// and the finish held back for it is never told.
    static func heldFinish() throws {
        let f = ClaudeFixture()
        f.runningSubagents = [ClaudeSubagent(id: "a", description: "查", agentType: "", awaitedToolUseId: nil, tool: nil)]
        f.parseJSONLLineForSession(claude("assistant", [["type": "text", "text": "等它回来"]], 60, stop: "end_turn"), sessionId: "s")
        f.sessionStates["s"]!.subagents = []
        precondition(f.sessionStates["s"]!.isActive && f.lastCompletedTurn == nil, "Its report is on the way")
        f.runningSubagents = []
        f.parseJSONLLineForSession(claude("user", "<task-notification>done</task-notification>", 50, ["queueTranscriptOnly": true]), sessionId: "s")
        f.parseJSONLLineForSession(claude("assistant", [["type": "thinking", "thinking": ""]], 40), sessionId: "s")
        precondition(f.sessionStates["s"]!.heldTurn != nil && f.lastCompletedTurn == nil, "One that says nothing leaves the last finish the last")
        f.parseJSONLLineForSession(claude("assistant", [["type": "text", "text": "都好了"]], 30, stop: "end_turn"), sessionId: "s")
        precondition(f.sessionStates["s"]!.heldTurn == nil && !f.sessionStates["s"]!.isActive && f.lastCompletedTurn != nil)
    }

    /// Claude Code's own notes in the user's name: they say nothing of theirs, but some set Claude to
    /// work, up to a minute before its first line.
    static func notesThatBegin() throws {
        let box: [String: Any] = ["ask": "先做哪个？", "actions": [["label": "甲", "line": "做甲"], ["label": "乙", "line": "做乙"]]]
        let ended = [claude("assistant", [["type": "tool_use", "id": "box", "name": "mcp__ccd_turn__wrap_up", "input": box]], 60),
                     claude("user", [["type": "tool_result", "tool_use_id": "box"]], 59.5),
                     claude("assistant", [["type": "text", "text": "Done."]], 59, stop: "end_turn")]
        func read(_ lines: String...) -> ClaudeCodeState {
            let f = ClaudeFixture()
            for line in ended + lines { f.parseJSONLLineForSession(line, sessionId: "s") }
            return f.sessionStates["s"]!
        }
        let feedback = claude("user", "Stop hook feedback:\\n[guard.py]: again", 50, ["isMeta": true])
        let again = claude("assistant", [["type": "text", "text": "改好了。"]], 40, stop: "end_turn")
        precondition(read().standing == .asked && read(feedback).standing == .working, "Sent back by a Stop hook, it is at work")
        precondition(read(feedback, again).nextStep?.id == "box" && read(feedback, again).standing == .asked, "...on the same turn: its box stands")
        precondition(read(again).nextStep == nil, "Another turn passed it over")
        let message = claude("user", "Another Claude session sent a message:", 50, ["isMeta": true, "turnOrigin": "peer"])
        precondition(read(message).standing == .working && read(message, again).nextStep == nil, "Another conversation's message begins a turn")
        for note in [claude("user", "[Image: original 200x100]", 50, ["isMeta": true]), claude("user", "Another Claude session sent", 70, ["isMeta": true, "turnOrigin": "peer"]),
                     claude("user", "This session is being continued", 50, ["isCompactSummary": true, "turnOrigin": "human"]),
                     claude("user", "<command-name>/model</command-name>", 50)] {
            precondition(read(note).standing == .asked, "These begin nothing")
        }
        let goal = read(claude("user", "<command-name>/goal</command-name>\\n<command-args>x</command-args>", 50, ["turnOrigin": "human"]))
        precondition(goal.standing == .working && goal.nextStep == nil, "A command that hands words on to Claude is the user's word")
        precondition(read(claude("user", [["type": "image", "source": [:]]], 50)).nextStep == nil, "So is a picture alone")
    }

    /// Agents a workflow runs lie one folder further in, and only its journal says which have ended.
    static func workflowAgents() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), run = folder.appendingPathComponent("subagents/workflows/wf_1")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: run, withIntermediateDirectories: true)
        for id in ["a", "b", "c"] {
            try Data().write(to: run.appendingPathComponent("agent-\\(id).jsonl"))
            try Data(#"{"agentType":"workflow-subagent","description":"查 \\#(id)"}"#.utf8).write(to: run.appendingPathComponent("agent-\\(id).meta.json"))
        }
        let journal = [("launched", ""), ("started", "a"), ("started", "b"), ("result", "a"), ("failed", "b"), ("started", "b"), ("started", "c")]
            .map { #"{"type":"\\#($0)","agentId":"\\#($1)","text":"\\#(String(repeating: "x", count: 2000))"}"# }.joined(separator: "\\n")
        try Data(journal.utf8).write(to: run.appendingPathComponent("journal.jsonl"))
        let running = ClaudeSubagents.unfinished(of: folder, quietLimit: 60)
        precondition(running.map(\\.id).sorted() == ["b", "c"] && running.allSatisfy(\\.inWorkflow), "One reported, one tried again, one at work")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("workflows"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("workflows/wf_1.json"))
        precondition(ClaudeSubagents.unfinished(of: folder, quietLimit: 60).isEmpty, "The run is over")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 5)], ofItemAtPath: run.appendingPathComponent("journal.jsonl").path)
        precondition(ClaudeSubagents.unfinished(of: folder, quietLimit: 60).count == 2, "Taken up again")
    }

    /// The plan a session works by, made before the notch read along.
    static func planBefore() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func plan(_ input: [String: Any]) -> String { claude("assistant", [["type": "tool_use", "id": UUID().uuidString, "name": ClaudeTodoItem.planTool, "input": input]], 60) }
        let dump = #"{"type":"api-request","tools":[{"name":"\\#(ClaudeTodoItem.planTool)"}]}"#
        let lines = [plan(["items": [["content": "旧"]]]), plan(["items": [["content": "一", "status": "in_progress"], ["content": "二"], ["content": "三"]]]), dump,
                     plan(["advance": true]), dump, plan(["done": [2], "start": 3])].joined(separator: "\\n") + "\\n"
        try Data(lines.utf8).write(to: file)
        let found = ClaudeTodoItem.plan(in: file, upTo: UInt64(lines.utf8.count))
        precondition(found.map(\\.content) == ["一", "二", "三"] && found.map(\\.status) == [.completed, .completed, .inProgress], "The last whole one, and the steps since")
    }

    static func movedFolder() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let first = claude("user", "你好", 9, ["cwd": "/tmp/scratch"])
        try Data((first + "\\n").utf8).write(to: file)
        precondition(ClaudeFixture().extractCwd(from: file) == "/tmp/scratch")
        // Behind a long first line, and past one that only speaks of a folder.
        let speaks = claude("user", #"{"cwd":"/not/this"} "# + String(repeating: "长", count: 60_000), 9.5)
        try Data((speaks + "\\n" + first + "\\n").utf8).write(to: file)
        precondition(ClaudeFixture().extractCwd(from: file) == "/tmp/scratch", "Its own folder, however far in")
        let moved = #"{"type":"relocated","relocatedCwd":"/Users/me/项目","sessionId":"s"}"#
        try Data((first + "\\n" + moved + "\\n").utf8).write(to: file)
        precondition(ClaudeFixture().extractCwd(from: file) == "/Users/me/项目", "The folder it was moved to, not where it began")
        let live = ClaudeFixture()
        live.parseJSONLLineForSession(moved, sessionId: "s")
        precondition(live.cwdByFile["/test.jsonl"] == "/Users/me/项目" && live.sessionStates["s"]!.cwd == "/Users/me/项目")
    }

    /// A background task's note on a finished conversation: what it asked still waits.
    static func taskNote() throws {
        let box: [String: Any] = ["ask": "要发吗？", "actions": [["label": "发", "line": "发吧"], ["label": "不发", "line": "先不发"]]]
        func asked() -> ClaudeFixture {
            let f = ClaudeFixture()
            f.parseJSONLLineForSession(claude("assistant", [["type": "tool_use", "id": "box", "name": "mcp__ccd_turn__wrap_up", "input": box]], 60), sessionId: "s")
            f.parseJSONLLineForSession(claude("user", [["type": "tool_result", "tool_use_id": "box"]], 59), sessionId: "s")
            f.parseJSONLLineForSession(claude("assistant", [["type": "text", "text": "写好了"]], 58, stop: "end_turn"), sessionId: "s")
            f.parseJSONLLineForSession(claude("user", "<task-notification>done</task-notification>", 20, ["queueTranscriptOnly": true]), sessionId: "s")
            return f
        }
        let f = asked()
        precondition(f.sessionStates["s"]!.nextStep != nil, "A note answers nothing")
        f.clearEndedSessions(["test": .init(isIdle: true, statusChangedAt: Date(timeIntervalSinceNow: -57))])
        precondition(f.sessionStates["s"]!.standing == .asked, "Idle since before the note: no turn began")
        let went = asked()
        went.parseJSONLLineForSession(claude("assistant", [["type": "text", "text": "后台的也好了"]], 1, stop: "end_turn"), sessionId: "s")
        precondition(went.sessionStates["s"]!.nextStep == nil && went.sessionStates["s"]!.standing != .asked, "The note started a turn: the box is behind it")
    }
}
'''
swift = swift.replace('precondition(', 'check(')
with tempfile.TemporaryDirectory(prefix='clangnotch-activity-checks-') as folder:
    temp = Path(folder)
    # `UserDefaults.standard` goes by the program's name: two runs at once (two conversations verifying)
    # under one name wrote over each other's settings, and good code failed (4 of 6 runs, 2026-12-24).
    checks = temp/f'activity-{temp.name}'
    (temp/'Checks.swift').write_text(swift)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root/'ClangNotch/Models/AgentInputModels.swift'),
                    str(root/'ClangNotch/Models/ClaudeCodeModels.swift'),
                    str(root/'ClangNotch/Models/CodexModels.swift'),
                    str(root/'ClangNotch/Models/JSONLLineBuffer.swift'),
                    str(root/'ClangNotch/Models/ReplyBlock.swift'),
                    str(root/'ClangNotch/Core/ClaudeCode/ClaudeSubagents.swift'),
                    str(root/'ClangNotch/Models/CodexActivityScan.swift'),
                    str(root/'ClangNotch/Core/Codex/CodexAppIPC.swift'),
                    str(root/'ClangNotch/Core/Codex/CodexAnswerRoute.swift'),
                    str(root/'ClangNotch/Core/Settings/SessionRetention.swift'),
                    str(root/'ClangNotch/Models/GeminiModels.swift'),
                    str(root/'ClangNotch/Core/Gemini/GeminiTurns.swift'),
                    str(root/'ClangNotch/Core/Gemini/GeminiTranscript.swift'),
                    str(root/'ClangNotch/Core/Gemini/GeminiSummaries.swift'),
                    str(root/'ClangNotch/Core/Helpers/ReadOnlyDatabase.swift'),
                    str(temp/'Checks.swift'), '-o', str(checks)], check=True)
    subprocess.run([str(checks), *sys.argv[1:]], check=True)
