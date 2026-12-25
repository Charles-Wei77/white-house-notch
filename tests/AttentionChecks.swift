import Foundation

/// A dropdown stays away from the very conversation on the user's screen, goes once they open its
/// conversation and doesn't come back, and everything that waits has one order.
@main
struct AttentionChecks {
    final class Screen: @unchecked Sendable {
        private let lock = NSLock()
        private var conversations: Set<String> = []
        private var looks = 0
        func show(_ ids: String...) { lock.lock(); conversations = Set(ids); lock.unlock() }
        func look(for asked: Set<String>) -> Set<String> {
            lock.lock(); defer { lock.unlock() }
            looks += 1
            return conversations.intersection(asked)
        }
        var timesLooked: Int { lock.lock(); defer { lock.unlock() }; return looks }
    }

    @MainActor
    static func main() async throws {
        AttentionLog.write = { _ in }

        // The rule. The Claude app's page has the conversation's own id in its address: half of the
        // open conversations share their name with another.
        let login = "local_00000000-1111-4222-8333-444444444444", release = "local_55555555-6666-4777-8888-999999999999"
        func page(_ path: String) -> String { "https://claude.ai/" + path }
        precondition(AttentionRule.conversations(at: [page("epitaxy/" + login)]) == [login], "The page's address says which one it is")
        precondition(AttentionRule.conversations(at: [page("epitaxy/" + login), page("epitaxy/\(release)?tab=diff#end")]) == [login, release]
                     && AttentionRule.conversations(at: [page("epitaxy/\(login)?beside=\(release)")]) == [login, release],
                     "Two conversations side by side are both on screen")
        precondition(AttentionRule.conversations(at: [page("epitaxy"), page("chat/00000000-1111-4222-8333-444444444444"), page("epitaxy/local_"), ""]).isEmpty
                     && AttentionRule.conversations(at: []).isEmpty, "A new one not sent yet, a chat, no page: none is on screen")
        let threads = ["release": "核对发布说明", "rehearsal": "发布 - 预演", "publish": "发布", "mon": "周报", "tue": "周报"]
        func codex(_ title: String) -> Set<String> { AttentionRule.threads(called: [title], threads) }
        precondition(codex("核对发布说明") == ["release"] && codex("发布 - 预演") == ["rehearsal"], "The ChatGPT app's window is called just what the thread is")
        precondition(codex("另一场对话").isEmpty && codex("核对发布说明 - Codex").isEmpty && AttentionRule.threads(called: [], threads).isEmpty,
                     "A thread the list doesn't know, or no window: nothing is on screen")
        precondition(codex("周报").isEmpty, "Two threads of one name can't be told apart: neither is taken for the one on screen")

        // A finish. 收尾的不弹出 (the user, 2026-12-21, when every finish came down).
        let yours = SessionStanding.Ending.open("没收尾：等你登录。"), itsOwn = SessionStanding.Ending.goesOn("没收尾：测试还在跑。")
        func finish(_ onScreen: Bool?, _ ending: SessionStanding.Ending = .finished, appInFront: Bool = false, box: Bool = false) -> AttentionRule.Finish {
            AttentionRule.finish(onScreen: onScreen, appInFront: appInFront, nextStepBox: box, ending: ending)
        }
        for front in [false, true] {
            precondition(finish(false, appInFront: front) == .wing && finish(nil, .plain, appInFront: front) == .wing,
                         "A turn that is simply done never comes down, wherever the user is")
            // One Claude window holds every conversation: the app in front says nothing.
            precondition(finish(false, yours, appInFront: front) == .card,
                         "One that leaves something to the user does, also while the Claude app shows another conversation")
            precondition(finish(false, itsOwn, appInFront: front) == .nothing && finish(nil, itsOwn, appInFront: front) == .nothing,
                         "没收尾 that goes on by itself is neither theirs nor done: no card, no tick, no sound")
        }
        precondition(finish(true, yours, appInFront: true) == .nothing && finish(true, yours, appInFront: true, box: true) == .nothing
                     && finish(true, appInFront: true) == .nothing, "The conversation the user has open says nothing when it finishes")
        precondition(finish(false, .plain, box: true) == .box && finish(false, yours, box: true) == .box,
                     "A finish with a next-step box is one card, the box's")
        precondition(finish(nil, yours, appInFront: true) == .wing && finish(nil, yours) == .card,
                     "Where the conversation can't be told, the app in front decides between the wing and a card")

        // The order.
        let early = Date(timeIntervalSince1970: 100), late = Date(timeIntervalSince1970: 200)
        precondition(NewestFirst.precedes(late, id: "b", early, id: "a")
                     && !NewestFirst.precedes(early, id: "a", late, id: "b"), "The newest goes on top")
        precondition(NewestFirst.precedes(early, id: "a", early, id: "b")
                     && !NewestFirst.precedes(early, id: "b", early, id: "a"), "Equal times keep one order by id")
        let listed = [(early, "x"), (late, "y"), (early, "w")].sorted { NewestFirst.precedes($0.0, id: $0.1, $1.0, id: $1.1) }
        precondition(listed.map(\.1) == ["y", "w", "x"], "A list reads newest first")

        // The gate.
        let screen = Screen()
        let gate = AttentionGate(lookEvery: .milliseconds(20)) { screen.look(for: $0) }
        var rung: [String] = []
        func item(_ id: String, in conversation: String?) -> AttentionGate.Pending {
            .init(id: id, what: "question", conversation: { conversation }, ring: { rung.append(id) })
        }
        func settle() async throws { try await Task.sleep(for: .milliseconds(120)) }
        precondition(gate.isReleased("anything"), "Before the first look everything may show")

        let atLaunch = item("waiting-at-launch", in: "A")
        gate.observe([atLaunch])
        precondition(gate.isReleased("waiting-at-launch"), "What already waits at launch shows as it did")
        screen.show("A")
        try await settle()
        precondition(gate.seen == ["waiting-at-launch"] && rung.isEmpty, "...and goes once its conversation is opened, without a sound")

        // Someone in the conversation, or just its window left in front: no card, one ring.
        screen.show("B")
        let here = item("in-front", in: "B"), there = item("elsewhere", in: "C"), terminal = item("terminal", in: nil)
        gate.observe([atLaunch, here, there, terminal])
        precondition(gate.isReleased("terminal"), "A session whose window can't say what it shows comes down at once")
        precondition(!gate.isReleased("in-front") && !gate.isReleased("elsewhere"), "The others show nowhere until it is known what is on screen")
        try await settle()
        precondition(!gate.isReleased("in-front") && gate.seen.contains("in-front") && rung == ["in-front"],
                     "The question of the conversation on screen rings once instead of coming down")
        precondition(gate.isReleased("elsewhere") && !gate.seen.contains("elsewhere"), "One from another conversation comes down")

        screen.show()
        try await settle()
        precondition(!gate.isReleased("in-front") && rung == ["in-front"], "Left unanswered, it neither comes down nor rings again")

        screen.show("C")
        try await settle()
        precondition(gate.seen.contains("elsewhere"), "Opening a conversation takes its card back")
        screen.show()
        try await settle()
        precondition(gate.seen.contains("elsewhere") && gate.isReleased("elsewhere"), "...for good: leaving it unanswered doesn't bring it down again")
        precondition(!gate.seen.contains("terminal"), "A card whose conversation can't be told stays")

        // A new question of a conversation seen before is a new card.
        gate.observe([there, item("next", in: "C")])
        precondition(!gate.isReleased("in-front") && !gate.seen.contains("in-front"), "An answered question is forgotten")
        try await settle()
        precondition(gate.isReleased("next") && !gate.seen.contains("next"), "The next question of the same conversation comes down")

        // Answered before anyone could look: nothing shows and nothing rings.
        screen.show("D")
        gate.observe([item("answered-at-once", in: "D")])
        gate.observe([])
        try await settle()
        precondition(!gate.isReleased("answered-at-once") && gate.seen.isEmpty && rung == ["in-front"], "A question answered meanwhile is dropped")

        // Put away with × or Esc it counts as opened, and leaves the next one its place.
        gate.observe([item("put-away", in: nil), item("behind-it", in: nil)])
        precondition(gate.isReleased("put-away") && gate.isReleased("behind-it"))
        gate.putAway("put-away")
        precondition(gate.seen.contains("put-away") && !gate.seen.contains("behind-it"), "× puts away the one that is down, not those behind it")
        gate.observe([])

        // An approval: told once when its conversation is opened, not told when it went before that.
        var opened: [String] = []
        gate.watch("handed-back", in: "E") { opened.append("handed-back") }
        gate.watch("answered-here", in: "E") { opened.append("answered-here") }
        gate.unwatch("answered-here")
        screen.show("E")
        try await settle()
        precondition(opened == ["handed-back"], "An approval goes back when its conversation is opened, and only once")

        // With nothing watched it stops looking at the screen.
        let looks = screen.timesLooked
        try await settle()
        precondition(screen.timesLooked == looks, "Nothing waits: the screen is left alone")
        gate.watch("later", in: "F") { opened.append("later") }
        screen.show("F")
        try await settle()
        precondition(opened == ["handed-back", "later"], "...and it looks again for the next one")

        print("AttentionChecks: all passed")
    }
}
