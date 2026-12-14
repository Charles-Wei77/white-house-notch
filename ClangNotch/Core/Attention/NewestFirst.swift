import Foundation

/// The order of the lists the user reads through (待签法案, 夜里处理的事项, the notch's AUTOLOOP
/// desk, the handoffs under a session): by time, the newest on top. What waits on the user is
/// told by its label, not by its place. Equal times go by id, so two rows never swap.
enum NewestFirst {
    static func precedes(_ lhs: Date, id lhsID: String, _ rhs: Date, id rhsID: String) -> Bool {
        lhs != rhs ? lhs > rhs : lhsID < rhsID
    }
}
