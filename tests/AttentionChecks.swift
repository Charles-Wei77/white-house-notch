import Foundation

/// A dropdown is held back only for the very conversation the user is looking at, comes down
/// once they look away, and everything that waits has one order.
@main
struct AttentionChecks {
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ value: Bool) { self.value = value }
        func set(_ new: Bool) { lock.lock(); value = new; lock.unlock() }
        var isOn: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }

    @MainActor
    static func main() async throws {
        AttentionLog.write = { _ in }

        // The rule.
        let page = "修登录页的样式 - Claude Code"
        precondition(AttentionRule.isWatching(idleSeconds: 2, shown: [page], title: "修登录页的样式", pages: true),
                     "The Claude app's page carries the session's title before its own suffix")
        precondition(AttentionRule.isWatching(idleSeconds: 2, shown: ["核对发布说明"], title: "核对发布说明", pages: false),
                     "The ChatGPT app's window is called just what the thread is")
        precondition(!AttentionRule.isWatching(idleSeconds: 2, shown: ["另一场对话 - Claude Code"], title: "修登录页的样式", pages: true),
                     "Another conversation in the same app is not this one: its question still comes down")
        precondition(!AttentionRule.isWatching(idleSeconds: 2, shown: nil, title: "修登录页的样式", pages: false),
                     "Another app in front, or a window that can't be read: not looking")
        precondition(!AttentionRule.isWatching(idleSeconds: AttentionRule.idleLimit, shown: [page], title: "修登录页的样式", pages: true),
                     "On screen but nobody at the Mac: not looking")
        precondition(!AttentionRule.isWatching(idleSeconds: 2, shown: [page], title: "", pages: true), "A session without a name can't be told")
        precondition(AttentionRule.pageTitle("A - B - Claude Code", is: "A - B") && !AttentionRule.pageTitle("A - B - Claude Code", is: "A"),
                     "Only the app's own suffix comes off a title")

        precondition(!AttentionRule.isWatching(idleSeconds: 1, shown: ["发布 - 预演"], title: "发布", pages: false),
                     "A different Codex thread with the same prefix must not silence this one")
        precondition(!AttentionRule.pageTitle("发布 - 预演 - Claude Code", is: "发布"), "Only the app's own suffix is stripped")

        precondition(!AttentionRule.isWatching(idleSeconds: 1, shown: [page], title: "修登录页的样式", pages: false),
                     "A Codex thread title is literal, even if it ends in Claude Code")

        // The order.
        let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)
        precondition(NewestFirst.precedes(late, id: "b", early, id: "a")
                     && !NewestFirst.precedes(early, id: "a", late, id: "b"), "The newest goes on top")
        precondition(NewestFirst.precedes(early, id: "a", early, id: "b")
                     && !NewestFirst.precedes(early, id: "b", early, id: "a"), "Equal times keep one order by id")
        let listed = [(early, "x"), (late, "y"), (early, "w")].sorted { NewestFirst.precedes($0.0, id: $0.1, $1.0, id: $1.1) }
        precondition(listed.map(\.1) == ["y", "w", "x"], "A list reads newest first")

        // The gate.
        func item(_ id: String, _ flag: Flag?) -> AttentionGate.Pending {
            .init(id: id) { flag.map { flag in { @Sendable in flag.isOn } } }
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(120)) }
        let gate = AttentionGate(recheckEvery: .milliseconds(20))
        precondition(gate.isReleased("anything"), "Before the first look everything may show")

        let watched = Flag(true)
        gate.observe([item("waiting-at-launch", watched)])
        precondition(gate.isReleased("waiting-at-launch") && gate.heldIDs.isEmpty,
                     "What already waits at launch shows as it did, looked at or not")

        gate.observe([item("waiting-at-launch", watched), item("looked-at", watched), item("terminal", nil)])
        precondition(gate.isReleased("terminal"), "A session whose window can't say what it shows is never held back")
        precondition(!gate.isReleased("looked-at"), "A new question shows nowhere until it is known whether it is being looked at")
        try await settle()
        precondition(!gate.isReleased("looked-at") && gate.heldIDs == ["looked-at"],
                     "The question of the conversation on screen is held back")

        watched.set(false)
        try await settle()
        precondition(gate.isReleased("looked-at") && gate.heldIDs.isEmpty, "...and comes down once the user looks away")

        let elsewhere = Flag(false)
        gate.observe([item("looked-at", watched), item("other-conversation", elsewhere)])
        try await settle()
        precondition(gate.isReleased("other-conversation"), "A question from a conversation not on screen comes down at once")
        precondition(!gate.isReleased("waiting-at-launch"), "An answered question is forgotten")

        let again = Flag(true)
        gate.observe([item("answered-in-app", again)])
        try await settle()
        precondition(gate.heldIDs == ["answered-in-app"], "Held while it is looked at")
        gate.observe([])
        try await settle()
        precondition(gate.heldIDs.isEmpty && !gate.isReleased("answered-in-app"),
                     "Answered where it was asked: it never comes down")

        print("AttentionChecks: all passed")
    }
}
