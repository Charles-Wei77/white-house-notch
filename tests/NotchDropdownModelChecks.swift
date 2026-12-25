import Foundation

// Model of the notch's dropdowns, mirroring ClangNotchContentView (handlePermissionQueue,
// handleClaudeQuestions, showInputNotice, bringDownWhatWaited, dismissQuestionNotice, putAwayQuestion,
// handleOpenedConversation, letDownDone, show/end/dismissDoneNotice, notchBackOnScreen,
// trigger/dismissTetherNotice, foldPeek, restorePeek, handleHover, the 400 ms re-drop after close).
// Speed is left out (it only drops after the open panel closes mid-test).
// Every event order is tried, so a rule that breaks comes with the shortest path to it.
// It found a dropdown left down and empty, and a Done or question that never came down
// (2026-11-17), then a Done taken off the wait behind a panel opened mid-fold (2026-12-10).
// Until 2026-12-24 a question that came behind another tab or page counted as dealt with once the
// panel folded: the rule only asked for questions the notch still meant to show. Two questions of
// one agent since then: the list, which has a card for the first only, put away the second as well.
// 2026-12-25, a second model, cut from the source and run at random, found what this one left out: a
// card replaced under the typing, a Done that ran out behind a full-screen app, and what came as the
// panel folded going ahead of a permission that had waited behind it.
// When those handlers change, change this the same way and run it.

enum Notch: Hashable { case closed, peeking, open }
enum FoldClear: Hashable { case none, permission, done, media }

struct Question: Hashable {
    var dealtWith = false      // opened, put away or seen in the open panel (AttentionGate.seen)
    var onShow = false         // its card has been before the user, or its conversation
    var isDown = false         // the one the dropdown is about (claudeInputRequest), shown or covered
    var typedIn = false        // the keyboard is in its card's field
}

struct S: Hashable {
    var notch = Notch.closed
    var queue = false          // permissionCenter.queue non-empty
    var showPerm = false
    var questions: [Question] = []  // one agent's that wait, the latest first; two at most
    var showQ = false
    var list = false           // the open panel has the list on show, not another tab or a session's page
    var done = false           // doneNotice
    var pendingDone = false
    var tether = false
    var media = false          // the 미디어 드롭다운 attached to the notch
    var hidden = false         // for a full-screen app or Mission Control
    var came = false           // cameWhileTyping
    var swept = false          // a question took the place of a card that was typed in and still waited
    var lost = false           // a Done's time ran out while it was hidden
    var fold = FoldClear.none  // foldPeek's clear still to run
    var settle = false         // the 400 ms re-drop after the panel closed, still to run
}

enum E: String, CaseIterable {
    case permissionArrives = "a permission request arrives"
    case permissionAnswered = "the permission is answered"
    case questionArrives = "a question arrives"
    case questionAnswered = "the latest question is answered"
    case olderAnswered = "the older of two questions is answered"
    case questionOpened = "you open the conversation of the latest question, or put it away with × or Esc"
    case olderOpened = "you open the conversation of the older of two questions, or put it away"
    case youType = "you click into the field of the card that is down and type"
    case keyboardLeaves = "the keyboard leaves the notch: the line is sent, Esc, a click into another app"
    case turnEnds = "a turn ends that gets a Done dropdown (AttentionRule.finish)"
    case doneOpened = "you open the conversation whose Done is down"
    case waitingDoneOpened = "you open, answer, put away or close the conversation whose Done waits its turn"
    case doneTimesOut = "the Done dropdown's time runs out"
    case tetherStarts = "tethering starts"
    case tetherTimesOut = "the tethering dropdown's time runs out"
    case mediaStarts = "something starts playing (attached player)"
    case mediaTimesOut = "the player's time runs out"
    case foldLands = "a fold finishes"
    case settleRuns = "the panel's close settles"
    case hides = "an app goes full screen, or Mission Control opens"
    case shows = "the notch is back on screen"
    case youOpen = "you hover open"
    case youTurn = "you turn from the list to another tab or a page, or back"
    case youLeave = "you move away"
}

func peek(_ s: inout S) { if s.notch != .open { s.notch = .peeking } }
func fold(_ s: inout S) { if s.notch != .closed { s.settle = true }; s.notch = .closed }
func closeNotch(_ s: inout S) { if s.notch != .closed { s.settle = true }; s.notch = .closed }

func hasNoticeAfter(_ s: S, permission: Bool = false, done: Bool = false, media: Bool = false) -> Bool {
    (!permission && s.showPerm) || s.showQ || s.tether || (!done && s.done) || s.pendingDone || (!media && s.media)
}

func handlePermissionQueue(_ s: inout S) {
    if s.queue {
        guard s.notch != .open else { return }
        s.showPerm = true
        for i in s.questions.indices { s.questions[i].typedIn = false }  // The field goes with its card.
        peek(&s)
    } else if s.showPerm {
        if s.notch == .peeking, !hasNoticeAfter(s, permission: true) {
            fold(&s); s.fold = .permission; return
        }
        s.showPerm = false
        restorePeek(&s)
    }
}

func showInputNotice(_ s: inout S, _ i: Int) {
    if s.questions.indices.contains(where: { $0 != i && s.questions[$0].typedIn && !s.questions[$0].dealtWith }) { s.swept = true }
    for j in s.questions.indices {
        s.questions[j].isDown = j == i
        if j != i { s.questions[j].typedIn = false }
    }
    s.showQ = true
    guard !s.showPerm, !s.queue else { return }
    peek(&s)
}

/// cardIsTypedIn
func typing(_ s: S) -> Bool { s.notch == .peeking && s.showQ && !s.showPerm && s.questions.contains { $0.isDown && $0.typedIn } }

/// handleClaudeQuestions: what waits has changed.
func handleQuestions(_ s: inout S) {
    guard let i = next(s) else { return dismissQuestionNotice(&s) }
    guard !s.questions[i].isDown else { return }
    guard !typing(s) else { s.came = true; return }
    showInputNotice(&s, i)
}

func bringDownWhatWaited(_ s: inout S) {
    guard s.came else { return }
    s.came = false
    handleQuestions(&s)
}

func dismissQuestionNotice(_ s: inout S) {
    s.showQ = false
    restorePeek(&s)
}

/// The question the dropdown is about, or would be.
func next(_ s: S) -> Int? { s.questions.firstIndex { !$0.dealtWith } }
func down(_ s: S) -> Int? { s.questions.firstIndex { $0.isDown } }

/// After one is put away.
func putAwayQuestion(_ s: inout S) {
    if let i = next(s) { showInputNotice(&s, i) } else { dismissQuestionNotice(&s) }
}

/// The open panel's list has a card for the latest question: that one needs no dropdown any more.
func seeList(_ s: inout S) {
    guard s.notch == .open, s.list, !s.questions.isEmpty else { return }
    s.questions[0].onShow = true
    guard !s.questions[0].dealtWith else { return }
    s.questions[0].dealtWith = true
    putAwayQuestion(&s)
}

func showDoneNotice(_ s: inout S) { s.done = true; peek(&s) }

func dismissDoneNotice(_ s: inout S) {
    guard s.done else { return }
    if s.notch == .peeking, !hasNoticeAfter(s, done: true) {
        fold(&s); s.fold = .done; return
    }
    s.done = false
    restorePeek(&s)
}

func dismissTetherNotice(_ s: inout S) {
    let was = s.tether
    s.tether = false
    if was, s.notch == .peeking, !s.showQ, !s.showPerm, !s.done { restorePeek(&s) }
}

func dismissMedia(_ s: inout S) {
    guard s.media else { return }
    if s.notch == .peeking, !hasNoticeAfter(s, media: true) {
        fold(&s); s.fold = .media; return
    }
    s.media = false
    restorePeek(&s)
}

func restorePeek(_ s: inout S) {
    guard s.notch != .open else { return }
    if s.queue { handlePermissionQueue(&s) }
    else if s.showQ, let i = down(s) { showInputNotice(&s, i) }
    else if s.tether { peek(&s) }
    else if s.done { peek(&s) }
    else if s.pendingDone, !s.hidden { s.pendingDone = false; showDoneNotice(&s) }
    else if s.media { peek(&s) }
    else if s.notch == .peeking { fold(&s) }
}

func step(_ s0: S, _ e: E) -> S? {
    var s = s0
    switch e {
    case .permissionArrives:
        guard !s.queue else { return nil }
        s.queue = true; handlePermissionQueue(&s)
    case .permissionAnswered:
        guard s.queue else { return nil }
        s.queue = false; handlePermissionQueue(&s)
    case .questionArrives:
        guard s.questions.count < 2 else { return nil }
        s.questions.insert(Question(), at: 0)
        handleQuestions(&s)
        seeList(&s)
    case .questionAnswered, .olderAnswered:
        let i = e == .olderAnswered ? 1 : 0
        guard s.questions.indices.contains(i) else { return nil }
        s.questions.remove(at: i)
        if s.showQ { handleQuestions(&s) }
        seeList(&s)
    case .questionOpened, .olderOpened:
        let i = e == .olderOpened ? 1 : 0
        guard s.questions.indices.contains(i), !s.questions[i].dealtWith else { return nil }
        s.questions[i].dealtWith = true
        s.questions[i].onShow = true
        if s.showQ, s.questions[i].isDown { putAwayQuestion(&s) }
    case .youType:
        guard s.notch == .peeking, s.showQ, !s.showPerm, !s.hidden, let i = down(s), !s.questions[i].typedIn else { return nil }
        s.questions[i].typedIn = true
    case .keyboardLeaves:
        guard s.came || s.questions.contains(where: \.typedIn) else { return nil }
        for i in s.questions.indices { s.questions[i].typedIn = false }
        bringDownWhatWaited(&s)
    case .turnEnds:
        guard s.notch != .open, !s.done, !s.pendingDone else { return nil }
        if s.showPerm || s.queue || s.showQ || s.tether || s.hidden { s.pendingDone = true } else { showDoneNotice(&s) }
    case .doneTimesOut:
        guard s.done, s.fold != .done else { return nil }
        if s.showPerm || s.showQ || s.hidden {
            s.done = false; s.pendingDone = true
            if s.hidden { restorePeek(&s) }
        } else { dismissDoneNotice(&s) }
        if s.hidden, !s.pendingDone { s.lost = true }
    case .doneOpened:
        guard s.done, s.fold == .none else { return nil }
        dismissDoneNotice(&s)
    case .waitingDoneOpened:
        guard s.pendingDone else { return nil }
        s.pendingDone = false
    case .tetherStarts:
        guard !s.tether, s.notch == .closed, !s.showQ, !s.showPerm, !s.queue, !s.done else { return nil }
        s.tether = true; peek(&s)
    case .tetherTimesOut:
        guard s.tether else { return nil }
        dismissTetherNotice(&s)
    case .mediaStarts:
        guard !s.media, s.notch == .closed, s.fold == .none, !hasNoticeAfter(s), !s.queue else { return nil }
        s.media = true; peek(&s)
    case .mediaTimesOut:
        guard s.media, s.fold != .media else { return nil }
        dismissMedia(&s)
    case .foldLands:
        switch s.fold {
        case .none: return nil
        case .media:
            s.fold = .none
            s.media = false
            restorePeek(&s)
        case .permission:
            s.fold = .none
            if !s.queue { s.showPerm = false }
            restorePeek(&s)
        case .done:
            s.fold = .none
            s.done = false
            restorePeek(&s)
        }
    case .settleRuns:
        guard s.settle else { return nil }
        s.settle = false
        if s.notch == .closed, s.fold == .none, s.queue || s.showQ || s.pendingDone { restorePeek(&s) }
    case .hides:
        guard !s.hidden else { return nil }
        s.hidden = true
        for i in s.questions.indices { s.questions[i].typedIn = false }
        if s.notch == .open { s.tether = false; s.list = false; closeNotch(&s) }
        bringDownWhatWaited(&s)
    case .shows:
        guard s.hidden else { return nil }
        s.hidden = false
        if s.fold == .none, s.done || s.pendingDone { restorePeek(&s) }
    case .youOpen:
        guard s.notch != .open, !s.hidden else { return nil }
        if s.notch == .peeking, s.showQ || s.showPerm || s.done || s.media { return nil }
        s.notch = .open
        s.list = true
        seeList(&s)
    case .youTurn:
        guard s.notch == .open else { return nil }
        s.list.toggle()
        seeList(&s)
    case .youLeave:
        guard !s.hidden, s.notch == .open || (s.notch == .peeking && !s.showQ && !s.showPerm && !s.done && !s.media) else { return nil }
        s.tether = false
        s.list = false
        closeNotch(&s)
    }
    if s.notch == .peeking, s.showQ, !s.showPerm, let i = down(s) { s.questions[i].onShow = true }
    return s
}

let rules: [(String, (S) -> Bool)] = [
    ("A dropdown that is down always shows a notice",
     { s in s.notch != .peeking || s.showPerm || s.showQ || s.tether || s.done || s.media }),
    ("A waiting permission, question or Done is on screen or about to come down",
     { s in
        let waiting = s.queue || next(s) != nil || s.pendingDone && !s.hidden
        return !waiting || s.notch != .closed || s.fold != .none || s.settle
     }),
    ("A permission that waits isn't behind another card",
     { s in !s.queue || s.notch != .peeking || s.showPerm }),
    ("A question whose conversation you opened is not down, whatever comes and goes after",
     { s in !s.showQ || down(s).map { !s.questions[$0].dealtWith } == true }),
    ("A card you type in isn't taken away by another question",
     { s in !s.swept }),
    ("The latest question is the one that is down, or comes once the keyboard has left the notch",
     { s in !s.showQ || down(s) == next(s) || typing(s) || s.came }),
    ("A Done doesn't run out its time while the notch is hidden",
     { s in !s.lost }),
    ("A question counts as dealt with only once it was before the user",
     { s in s.questions.allSatisfy { $0.onShow || !$0.dealtWith } }),
    ("A Done taken off the wait is on screen (not behind the open panel, to time out unseen)",
     { s in !s.done || s.notch == .peeking || s.fold == .done }),
]

@MainActor final class HoverFixture {
    enum TrackpadHaptics { static func tap(strength: Int) {} }
    let settings = (notchOpensOnHover: false, notchOpenDelay: 0.1, notchHapticsEnabled: false, notchHapticStrength: 0)
    var notchState = Notch.closed
    var notchVM: HoverFixture { self }
    var hoverTask, doneNoticeTask, mediaNoticeTask, housingWatch: Task<Void, Never>?
    var ui = (isVisible: true, hoveredWing: 0)
    var notchHovered = false, isMenuTracking = false, notchFieldHasDraft = false
    var showQuestionNotice = false, showDecisionNotice = false
    var doneNotice, mediaNotice: Int?
    var sessionDetail: Int?
    var leftPage: (page: Int, at: Date)?
    var doneScheduled: Double?, mediaScheduled: Double?
    var doneNoticeUntil, mediaNoticeUntil: Date?
    func closeNotch() { notchState = .closed }
    func openSelectedMode() {}
    func watchHousing() {}
    func scheduleDoneNoticeDismiss(after: Double) { doneScheduled = after }
    func scheduleMediaNoticeDismiss(after: Double) { mediaScheduled = after }
}

@main
struct NotchDropdownModelChecks {
    @MainActor static func main() async {
        for kind in ["question", "decision", "done", "media"] {
            let hover = HoverFixture()
            hover.handleHover(false)
            switch kind {
            case "question": hover.showQuestionNotice = true
            case "decision": hover.showDecisionNotice = true
            case "done": hover.doneNotice = 1
            default: hover.mediaNotice = 1
            }
            hover.notchVM.notchState = .peeking
            await hover.hoverTask?.value
            precondition(hover.notchState == .peeking, "An old exit closed a newly arrived \(kind)")
        }

        for media in [false, true] {
            let hover = HoverFixture()
            hover.notchState = .peeking
            if media {
                hover.mediaNotice = 1
                hover.mediaNoticeTask = Task { try? await Task.sleep(for: .seconds(10)) }
            } else {
                hover.doneNotice = 1
                hover.doneNoticeTask = Task { try? await Task.sleep(for: .seconds(10)) }
            }
            hover.handleHover(true)
            hover.showDecisionNotice = true
            hover.handleHover(false)
            precondition((media ? hover.mediaScheduled : hover.doneScheduled) == 1.5,
                         "A paused dropdown behind a permission must time out after the pointer leaves")
        }

        // One that came down where the pointer was, and shorter than what was there: off it without a
        // move, it keeps its set time. One the pointer came to and left folds soon.
        for cameToIt in [false, true] {
            let under = HoverFixture()
            under.notchState = .peeking
            under.notchHovered = true
            under.doneNotice = 1
            under.doneNoticeUntil = Date().addingTimeInterval(5.5)
            if cameToIt { under.handleHover(true) }
            under.handleHover(false)
            precondition(cameToIt ? under.doneScheduled == 1.5 : under.doneScheduled! > 5)
        }

        // Out of the open panel by mistake: the page it was on is kept for the way back in.
        let page = HoverFixture()
        page.notchState = .open
        page.sessionDetail = 7
        page.handleHover(false)
        await page.hoverTask?.value
        precondition(page.notchState == .closed && page.leftPage?.page == 7)
        // Hidden for a full-screen app with a line half typed: the keyboard goes back, the panel stays.
        let typing = HoverFixture()
        typing.notchState = .open
        typing.ui.isVisible = false
        typing.handleHover(false)
        await typing.hoverTask?.value
        precondition(typing.notchState == .open)

        // Breadth-first from a quiet closed notch: every reachable state, with the event path to it.
        var parent: [S: (S, E)] = [:]
        var order = [S()]
        var seen: Set<S> = [S()]
        var i = 0
        while i < order.count {
            let s = order[i]; i += 1
            for e in E.allCases {
                if let t = step(s, e), seen.insert(t).inserted { parent[t] = (s, e); order.append(t) }
            }
        }
        var broken = false
        for (name, holds) in rules {
            guard let bad = order.first(where: { !holds($0) }) else { continue }
            broken = true
            var path: [String] = []; var cur = bad
            while let (p, e) = parent[cur] { path.append(e.rawValue); cur = p }
            print("BREAKS: \(name)")
            for (n, e) in path.reversed().enumerated() { print("  \(n + 1). \(e)") }
        }
        fflush(stdout)  // A failing run is often piped to a file: the path goes out before the trap.
        precondition(!broken, "a dropdown rule breaks; see the path above")
        print("NotchDropdownModelChecks: \(order.count) states, all rules hold")
    }
}
