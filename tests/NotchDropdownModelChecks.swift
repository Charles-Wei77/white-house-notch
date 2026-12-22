import Foundation

// Model of the notch's dropdowns, mirroring ClangNotchContentView (handlePermissionQueue,
// showInputNotice, dismissQuestionNotice, handleOpenedConversation, letDownDone, show/dismissDoneNotice,
// trigger/dismissTetherNotice, foldPeek, restorePeek, handleHover, the 400 ms re-drop after close).
// Speed is left out (it only drops after the open panel closes mid-test).
// Every event order is tried, so a rule that breaks comes with the shortest path to it.
// It found a dropdown left down and empty, and a Done or question that never came down
// (2026-11-17), then a Done taken off the wait behind a panel opened mid-fold (2026-12-10).
// When those handlers change, change this the same way and run it.

enum Notch: Hashable { case closed, peeking, open }
enum FoldClear: Hashable { case none, permission, done, media }

struct S: Hashable {
    var notch = Notch.closed
    var queue = false          // permissionCenter.queue non-empty
    var showPerm = false
    var question = false       // a pending question exists
    var showQ = false
    var opened = false         // ...whose conversation the user has opened (AttentionGate.seen)
    var done = false           // doneNotice
    var pendingDone = false
    var tether = false
    var media = false          // the 미디어 드롭다운 attached to the notch
    var fold = FoldClear.none  // foldPeek's clear still to run
    var settle = false         // the 400 ms re-drop after the panel closed, still to run
}

enum E: String, CaseIterable {
    case permissionArrives = "a permission request arrives"
    case permissionAnswered = "the permission is answered"
    case questionArrives = "a question arrives"
    case questionAnswered = "the question is answered"
    case questionOpened = "you open the question's conversation"
    case turnEnds = "a turn ends that gets a Done dropdown (AttentionRule.finish)"
    case doneOpened = "you open the conversation whose Done is down"
    case waitingDoneOpened = "you open the conversation whose Done waits its turn"
    case doneTimesOut = "the Done dropdown's time runs out"
    case tetherStarts = "tethering starts"
    case tetherTimesOut = "the tethering dropdown's time runs out"
    case mediaStarts = "something starts playing (attached player)"
    case mediaTimesOut = "the player's time runs out"
    case foldLands = "a fold finishes"
    case settleRuns = "the panel's close settles"
    case youOpen = "you hover open"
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
        peek(&s)
    } else if s.showPerm {
        if s.notch == .peeking, !hasNoticeAfter(s, permission: true) {
            fold(&s); s.fold = .permission; return
        }
        s.showPerm = false
        restorePeek(&s)
    }
}

func showInputNotice(_ s: inout S) {
    s.showQ = true
    guard !s.showPerm else { return }
    peek(&s)
}

func dismissQuestionNotice(_ s: inout S) {
    s.showQ = false
    restorePeek(&s)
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
    else if s.showQ, s.question { showInputNotice(&s) }
    else if s.tether { peek(&s) }
    else if s.done { peek(&s) }
    else if s.pendingDone { s.pendingDone = false; showDoneNotice(&s) }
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
        guard !s.question else { return nil }
        s.question = true; showInputNotice(&s)
    case .questionAnswered:
        guard s.question else { return nil }
        s.question = false; s.opened = false; dismissQuestionNotice(&s)
    case .questionOpened:
        guard s.question, !s.opened else { return nil }
        s.opened = true
        if s.showQ { dismissQuestionNotice(&s) }
    case .turnEnds:
        guard s.notch != .open, !s.done, !s.pendingDone else { return nil }
        if s.showPerm || s.showQ || s.tether { s.pendingDone = true } else { showDoneNotice(&s) }
    case .doneTimesOut:
        guard s.done, s.fold != .done else { return nil }
        dismissDoneNotice(&s)
    case .doneOpened:
        guard s.done, s.fold == .none else { return nil }
        dismissDoneNotice(&s)
    case .waitingDoneOpened:
        guard s.pendingDone else { return nil }
        s.pendingDone = false
    case .tetherStarts:
        guard !s.tether, s.notch == .closed, !s.showQ, !s.showPerm, !s.done else { return nil }
        s.tether = true; peek(&s)
    case .tetherTimesOut:
        guard s.tether else { return nil }
        dismissTetherNotice(&s)
    case .mediaStarts:
        guard !s.media, s.notch == .closed, s.fold == .none, !hasNoticeAfter(s) else { return nil }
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
        if s.notch == .closed, s.fold == .none, s.queue || s.pendingDone { restorePeek(&s) }
    case .youOpen:
        guard s.notch != .open else { return nil }
        if s.notch == .peeking, s.showQ || s.showPerm || s.done || s.media { return nil }
        s.notch = .open
    case .youLeave:
        guard s.notch == .open || (s.notch == .peeking && !s.showQ && !s.showPerm && !s.done && !s.media) else { return nil }
        dismissQuestionNotice(&s)
        s.tether = false
        closeNotch(&s)
    }
    return s
}

let rules: [(String, (S) -> Bool)] = [
    ("A dropdown that is down always shows a notice",
     { s in s.notch != .peeking || s.showPerm || s.showQ || s.tether || s.done || s.media }),
    ("A waiting permission, question or Done is on screen or about to come down",
     { s in
        let waiting = s.queue || (s.question && s.showQ) || s.pendingDone
        return !waiting || s.notch != .closed || s.fold != .none || s.settle
     }),
    ("A question whose conversation you opened is not down, whatever comes and goes after",
     { s in !(s.opened && s.showQ) }),
    ("A Done taken off the wait is on screen (not behind the open panel, to time out unseen)",
     { s in !s.done || s.notch == .peeking || s.fold == .done }),
]

@MainActor final class HoverFixture {
    enum TrackpadHaptics { static func tap(strength: Int) {} }
    let settings = (notchOpensOnHover: false, notchOpenDelay: 0.1, notchHapticsEnabled: false, notchHapticStrength: 0)
    var notchState = Notch.closed
    var notchVM: HoverFixture { self }
    var hoverTask, doneNoticeTask, mediaNoticeTask, housingWatch: Task<Void, Never>?
    var notchHovered = false, isMenuTracking = false, notchFieldHasDraft = false
    var showQuestionNotice = false, showDecisionNotice = false
    var doneNotice, mediaNotice: Int?
    var hoverExitNotBefore = Date.distantPast
    var doneScheduled = false, mediaScheduled = false
    func closeNotch() { notchState = .closed }
    func openSelectedMode() {}
    func watchHousing() {}
    func scheduleDoneNoticeDismiss(after: Double) { doneScheduled = true }
    func scheduleMediaNoticeDismiss(after: Double) { mediaScheduled = true }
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
            precondition(media ? hover.mediaScheduled : hover.doneScheduled,
                         "A paused dropdown behind a permission must time out after the pointer leaves")
        }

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
