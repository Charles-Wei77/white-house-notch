import Foundation

/// When the 세션 화면 has its reply large, and when the button that brings it back is there.
@main
struct StepsFoldChecks {
    static func main() {
        func page(over: Bool, reply: Bool = true, asks: Bool = false, onReply: Bool = true, chosen: Bool? = nil) -> StepsFold {
            StepsFold(isOver: over, hasReply: reply, asks: asks, showsReply: onReply, chosen: chosen)
        }
        // At work the page had no button, so nothing brought the large reply back (the user, 2026-12-25).
        precondition(!page(over: false).isWide && page(over: false).canFold, "At work: side by side, and it can be folded")
        precondition(page(over: false, chosen: false).isWide && !page(over: false, chosen: true).isWide, "The button does both at work")
        precondition(page(over: true).isWide && !page(over: true, chosen: true).isWide && page(over: true, chosen: true).canFold)
        let looking = page(over: true, onReply: false)
        precondition(!looking.isWide && looking.canFold, "A step looked at as the turn ended stays, with the button to leave it")
        for over in [true, false] {
            precondition(!page(over: over, asks: true, chosen: false).isWide && !page(over: over, asks: true).canFold, "A question stands beside the steps")
            precondition(!page(over: over, reply: false, onReply: false, chosen: false).isWide, "Nothing said yet, nothing to show large")
            precondition(page(over: over, chosen: true).shape == page(over: over, chosen: false).shape, "A press of the button holds up no click")
        }
        precondition(page(over: false).shape != page(over: true).shape, "A page that changed by itself does")
        print("PASS")
    }
}
