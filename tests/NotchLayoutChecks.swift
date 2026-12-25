import SwiftUI
import AppKit

func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed") {
    guard condition() else {
        print("FAIL: \(message)")
        exit(1)
    }
}

@main
struct NotchLayoutChecks {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let expected: [NotchMode: CGFloat] = [
            .ai: 500, .clipboard: 500,
            .volume: 500, .battery: 500, .speed: 500,
            .sidecar: 500, .keyboardLock: 500
        ]
        for (mode, width) in expected {
            check(mode.expandedSize == CGSize(width: width, height: 540))
        }
        check(NotchMode.order(from: "battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "battery,ai")) == Set(NotchMode.allCases))
        check(NotchMode.order(from: "folder,battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "folder,battery,ai")) == Set(NotchMode.allCases))

        // 아이콘 모자: subagents outrank a long turn, and the hard hat comes at two minutes.
        let hatNow = Date()
        var hatState = ClaudeCodeState()
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil, "An idle session wears no hat")
        hatState.turnStartTime = hatNow.addingTimeInterval(-119)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == nil && ClaudeIconHat.hardhatDue(hatState, now: hatNow) != nil,
              "Under two minutes: no hat yet, and a time to redraw at")
        hatState.turnStartTime = hatNow.addingTimeInterval(-120)
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .hardhat && ClaudeIconHat.hardhatDue(hatState, now: hatNow) == nil,
              "Two minutes in: the hard hat")
        let helper = { (id: String) in ClaudeSubagent(id: id, description: "", agentType: "Explore", awaitedToolUseId: nil) }
        hatState.subagents = [helper("a")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .tophat, "Subagents outrank the long turn")
        hatState.subagents = [helper("a"), helper("b"), helper("c")]
        check(ClaudeIconHat.wearing(hatState, now: hatNow) == .wizard, "Three subagents are an orchestra")

        let surface = NotchShape(topCornerRadius: 19, bottomCornerRadius: 24)
            .path(in: CGRect(x: 0, y: 0, width: 420, height: 340))
        check(surface.contains(CGPoint(x: 210, y: 100)))
        check(!surface.contains(CGPoint(x: 5, y: 100)), "Transparent shoulders must pass clicks through")
        check(!surface.contains(CGPoint(x: 20, y: 339)), "Transparent bottom corners must pass through")

        let model = NotchViewModel()
        let closed = model.closedNotchSize
        model.open(size: NotchMode.ai.expandedSize)
        model.resizeOpen(to: NotchMode.keyboardLock.expandedSize)
        check(model.notchState == .open && model.notchSize.width == openNotchMaxWidth)
        model.peek(duration: nil, additionalHeight: 1000)
        check(model.notchState == .open, "A notification must not replace an open tab")
        model.close()

        model.peek(duration: nil, additionalHeight: 1000, width: openNotchSize.width)
        check(model.notchSize == CGSize(width: 600, height: 340), "Codex questions need the expanded tab width")
        model.close()
        model.peek(duration: nil)
        check(model.notchSize.width == 420, "Other dropdowns must keep their existing width")
        model.close()

        model.peek(duration: 0.04, additionalHeight: 70)
        model.peek(duration: nil, additionalHeight: 1000)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .peeking, "A replaced peek must cancel its old timer")
        check(model.notchSize == CGSize(width: 420, height: 340))
        model.resizeOpen(to: NotchMode.ai.expandedSize)
        check(model.notchSize.width == 420, "Selected tab width must not leak into a question")
        model.close()
        check(model.notchSize == closed)

        model.peek(duration: 0.04)
        model.open(size: NotchMode.sidecar.expandedSize)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .open && model.notchSize.width == openNotchMaxWidth)
        model.close()
        model.peek(duration: 0.04)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .closed && model.notchSize == closed)

        let questions = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        func request(_ text: String, options: [AgentInputOption] = []) -> CodexInputRequest {
            CodexInputRequest(id: "layout", questions: [AgentInputQuestion(header: "Question", question: text, options: options)])
        }
        let chrome = NotchChromeFixture()
        check(!chrome.baseNotchActive, "A closed idle notch must remain transparent")
        chrome.closedTally = AttentionTally(waiting: 1)
        check(chrome.baseNotchActive, "What waits on the user must keep the closed notch background visible without active work")
        chrome.closedTally = AttentionTally(finished: 1)
        check(chrome.baseNotchActive, "So must a conversation that finished unseen")
        chrome.closedTally = AttentionTally()
        check(!chrome.baseNotchActive, "Nothing left for the user must release the idle background")
        chrome.doneFlash = 1
        check(chrome.baseNotchActive, "A Done flash must draw the closed notch background after work ends")
        chrome.doneFlash = nil

        // Whom the message box counts: each conversation once, red before green.
        let tally = TallyFixture()
        check(tally.closedTally.isEmpty)
        tally.claudeCodeManager.sessionsWaitingOnYou = [FixtureSession(id: "asks")]
        tally.codexManager.sessionsWaitingOnYou = [FixtureSession(id: "thread")]
        func ended(_ minutesAgo: Double, failed: Bool = false) -> TallyFixture.Unseen.Row {
            .init(agent: .claude, end: TurnEnd(at: Date(timeIntervalSinceNow: -60 * minutesAgo), failed: failed))
        }
        tally.unseen.rows = ["asks": ended(1), "older": ended(30), "failed": ended(20, failed: true), "latest": ended(2),
                             "broke off": .init(agent: .claude, end: .brokenOff(at: Date(timeIntervalSinceNow: -600)))]
        check(tally.sessionsForYou.waiting.map(\.sessionId) == ["asks", "thread", "failed"],
              "Those that wait on the user, then those an error stopped unseen")
        check(tally.sessionsForYou.finished.map(\.sessionId) == ["latest", "broke off", "older"],
              "The rest that finished unseen, the latest first; one that broke off is with them, not red (2026-12-24)")
        check(tally.closedTally == AttentionTally(waiting: 3, finished: 3))
        tally.settings.showSourceCodex = false
        check(tally.closedTally.waiting == 2, "A hidden source has nothing for the user")
        tally.claudeCodeManager.sessionStates["asks"] = {
            var state = ClaudeCodeState()
            state.needsPermission = true
            return state
        }()
        check(tally.closedTally.waiting == 2)
        tally.settings.showPermissionIndicator = false
        check(tally.closedTally.waiting == 1 && tally.sessionsForYou.waiting.count == 2,
              "With 显示权限提示 off a permission isn't told outside; the open notch still has it")
        tally.settings.showSourceCodex = true
        tally.codexManager.sessionStates["thread"] = {
            var state = CodexState()
            state.needsPermission = true
            return state
        }()
        check(tally.closedTally.waiting == 1 && tally.sessionsForYou.waiting.count == 3, "Nor is a Codex one")

        // 紧凑侧翼: what waits on the user is the message box's alone.
        let box = AttentionSign.Place.closedNotch.width
        let wings = ClosedWingFixture()
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        wings.closedTally = AttentionTally(waiting: 1)
        let question = wings.layout()
        check(!question.leftVisible && question.rightWidth == 0 && question.wholeRight == box, "A lone question is the box at the right edge")
        wings.codexManager.state.isThinking = true
        let midTurn = wings.layout()
        check(midTurn.leftVisible && midTurn.leftWidth == ClosedAgentIconStack.iconSize && midTurn.wholeRight == box,
              "A turn stopped for the user keeps its agent's icon, without a number: nothing is at work")
        wings.claudeCodeManager.state.isThinking = true
        let beside = wings.layout()
        check(beside.claudeOnRight && beside.leftWidth == ClosedAgentIconStack.iconSize && beside.rightWidth > ClosedAgentIconStack.iconSize
              && beside.wholeRight == beside.rightWidth + 6 + box, "Beside it Claude's own wing and number stay, then the box")
        // Switched off, Claude's sessions are still followed, and the notch says nothing of them.
        wings.settings.showSourceClaudeCode = false
        let claudeOff = wings.layout()
        check(!claudeOff.claudeOnRight && claudeOff.wholeRight == midTurn.wholeRight, "Switched off, a working Claude has no wing")
        wings.settings.showSourceClaudeCode = true
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.closedTally = AttentionTally()

        // The text widths below belong to the full wings (紧凑侧翼 off).
        wings.settings.compactWings = false
        let answer = ceil(("Answer" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium)]).width)
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == answer, "A lone question keeps the compact Answer wing and a short Waiting on the left")
        wings.claudeCodeManager.state.isThinking = true
        let waitingWithClaude = wings.layout()
        check(waitingWithClaude.leftVisible && waitingWithClaude.claudeOnRight, "A waiting Codex question must not hide Claude's normal right wing")
        check(waitingWithClaude.leftWidth == answer && waitingWithClaude.rightWidth > answer, "Answer and Claude must each reserve their own content width")
        wings.settings.showSourceCodex = false
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight, "A hidden Codex source must leave Claude in its single-agent layout")
        wings.settings.showSourceCodex = true
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = true
        check(wings.layout().leftVisible && wings.layout().claudeOnRight, "The existing two-active-agent layout must stay intact")
        let claudeWait = ClaudeInputRequest(id: "claude-wait", input: ["questions": [["question": "Claude 답변 대기"]]])
        wings.claudeCodeManager.pendingInputRequests = [claudeWait]
        wings.claudeCodeManager.state.activeTools = [ClaudeToolExecution(id: "claude-wait", toolName: "AskUserQuestion", argument: nil, startTime: Date())]
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight && wings.layout().rightWidth == answer, "A Claude question must show Answer on the right while Codex keeps its left wing")
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth == answer && wings.layout().rightWidth == answer && !wings.layout().claudeOnRight, "Two waiting agents must each show a compact Answer instead of AskUserQuestion")
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = false
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == answer, "A lone Claude question must keep its compact right Answer, not AskUserQuestion on the left")
        wings.doneFlash = .init(source: .claude)
        check(wings.layout().leftWidth < 80 && wings.layout().rightWidth == answer, "A waiting question must keep Answer over Done")
        wings.claudeCodeManager.pendingInputRequests.removeAll()
        wings.claudeCodeManager.state.activeTools.removeAll()
        let done = wings.layout()
        check(done.leftVisible && done.rightWidth == DoneCheckmarkView.size && done.leftWidth > 18, "Done takes the left wing and the check the right wing on an idle notch")
        wings.claudeCodeManager.state.isThinking = true
        wings.codexManager.state.isThinking = true
        check(!wings.layout().claudeOnRight && wings.layout().rightWidth == DoneCheckmarkView.size, "Done replaces the two-agent layout for its moment")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.doneFlash = nil
        wings.batteryManager.closedNotchLowBattery = 15
        check(wings.layout().leftVisible && wings.layout().batteryWings, "A low battery alone takes both wings: the device on the left")
        wings.nowPlayingMonitor.isShowing = true
        check(wings.layout().leftVisible && !wings.layout().batteryWings, "Music keeps both wings; the battery rides as the small badge")
        wings.nowPlayingMonitor.isShowing = false
        wings.claudeCodeManager.state.isThinking = true
        check(!wings.layout().batteryWings, "An agent at work keeps its wings; the battery rides as the small badge")
        wings.claudeCodeManager.state.isThinking = false
        wings.batteryManager.closedNotchLowBattery = nil
        check(!wings.layout().leftVisible && !wings.layout().batteryWings, "No low battery, no wings")

        // The message box stands at the right edge whatever the wings show, its number from two on.
        for compact in [true, false] {
            wings.settings.compactWings = compact
            wings.closedTally = AttentionTally(finished: 1)
            check(!wings.layout().leftVisible && wings.layout().rightWidth == 0 && wings.layout().wholeRight == box,
                  "One that finished unseen is the box alone, with its green dot")
            wings.closedTally = AttentionTally(finished: 2)
            let two = wings.layout()
            check(two.wholeRight > box + 3 && two.wholeRight < box + 15, "Two are the box and the number")
            wings.closedTally.waiting = 1
            check(wings.layout().wholeRight == box, "The number is of those that wait, when some do")
            wings.closedTally.waiting = 0
            wings.batteryManager.closedNotchLowBattery = 15
            check(!wings.layout().batteryWings && wings.layout().wholeRight > two.wholeRight, "A low battery beside it rides as the small badge")
            wings.batteryManager.closedNotchLowBattery = nil
            wings.nowPlayingMonitor.isShowing = true
            let music = wings.layout()
            wings.closedTally = AttentionTally()
            check(music.leftVisible && music.wholeRight == wings.layout().wholeRight + 6 + two.wholeRight, "Music keeps both wings; the box follows its bars")
            wings.nowPlayingMonitor.isShowing = false
            wings.claudeCodeManager.state.isThinking = true
            let working = wings.layout()
            wings.closedTally = AttentionTally(finished: 2)
            let both = wings.layout()
            check(both.leftWidth == working.leftWidth && both.rightWidth == working.rightWidth
                  && both.wholeRight == working.wholeRight + 6 + two.wholeRight, "An agent at work keeps its wings; the box follows")
            wings.claudeCodeManager.state.isThinking = false
            wings.closedTally = AttentionTally()
            check(!wings.layout().leftVisible && wings.layout().wholeRight == 0, "Everything seen, no wings")
        }

        let trioWings = ClosedWingFixture()
        trioWings.codexManager.state.isThinking = true
        trioWings.claudeCodeManager.state.isThinking = true
        let claudeRightWidth = trioWings.layout().rightWidth
        var geminiState = GeminiState()
        geminiState.isTurnInProgress = true
        geminiState.activeTool = GeminiToolExecution(id: "gemini-read", name: "view_file", argument: nil, startTime: Date())
        trioWings.geminiManager = .init(hasAnySessionActivity: true, workingCount: 1, wingState: geminiState)
        let trio = trioWings.layout()
        check(trio.claudeOnRight && trio.rightWidth == claudeRightWidth + 16,
              "With all three agents working, Antigravity adds its 10 pt icon and 6 pt gap to Claude's wing")
        trioWings.claudeCodeManager.state.isThinking = false
        let geminiAndCodex = trioWings.layout()
        trioWings.settings.showSourceGemini = false
        check(!geminiAndCodex.claudeOnRight && geminiAndCodex.rightWidth > trioWings.layout().rightWidth,
              "Beside Codex, Antigravity takes its own right wing until its source is hidden")

        questions.triggerCodexInputNotice(request("짧은 질문"))
        let shortHeight = questions.notchVM.notchSize.height
        check(shortHeight < 170, "A short question must not leave a large empty band")
        let options = ["첫 번째", "두 번째", "세 번째"].map { AgentInputOption(label: $0, description: "") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: options))
        let choicesHeight = questions.notchVM.notchSize.height
        check(choicesHeight > shortHeight && choicesHeight < 230, "Compact options need their actual line heights")
        questions.triggerCodexInputNotice(request(String(repeating: "여러 줄로 표시해야 하는 긴 질문입니다. ", count: 5), options: options))
        check(questions.notchVM.notchSize.height > choicesHeight, "Wrapped question text must increase the dropdown height")
        let described = options.map { AgentInputOption(label: $0.label, description: "선택지에 대한 추가 설명입니다.") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: described))
        check(questions.notchVM.notchSize.height > choicesHeight, "Option descriptions must contribute their rendered height")
        questions.triggerCodexInputNotice(request("긴 내용", options: [AgentInputOption(label: "선택", description: String(repeating: "아주 긴 설명을 모두 읽을 수 있어야 합니다. ", count: 100))]))
        check(questions.notchVM.notchSize == CGSize(width: 600, height: maximumPeekHeight), "Long content must use the capped scroll viewport")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        check(questions.notchVM.notchSize.height == shortHeight, "A shorter replacement must shrink again")

        let claudeQuestion = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        claudeQuestion.triggerCodexInputNotice(request("이전 질문"))
        let claudeInput = ClaudeInputRequest(id: "claude", input: ["questions": [["header": "질문", "question": "선택지를 골라 주세요", "options": [["label": "선택", "description": "자세한 설명"]]]]])
        claudeQuestion.triggerClaudeInputNotice(claudeInput)
        check(claudeQuestion.notchVM.notchSize.width == 600)
        check(claudeQuestion.codexInputRequest == nil && claudeQuestion.claudeInputRequest == claudeInput, "Replacing a question must use the new source")
        try await Task.sleep(for: .seconds(13))
        check(claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .peeking, "An unanswered question must remain after 12 seconds")
        claudeQuestion.dismissQuestionNotice()
        check(!claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .closed)
        check(claudeQuestion.claudeInputRequest == claudeInput, "Manual collapse must keep the question pending")
        print("PASS: question layout, Claude waiting past 12s, source replacement and manual collapse")
    }
}
