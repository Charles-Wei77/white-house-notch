import AppKit
import Combine

/// 没看 counts the conversations that finished while the user looked elsewhere: none missed, none
/// wrong, and one they wrote to is read (the user, 2026-12-21).
@main
struct UnseenFinishesChecks {
    /// The listed sessions, and what can be found out about each.
    @MainActor
    final class Desk {
        struct Entry {
            var agent = AgentKind.claude
            var ended: TurnEnd?
            var standing = SessionStanding.done
            var lastUpdate: Date?
            var isProgram = false
            var isAutomated = false
            var hasTranscript = true
            var found = FinishEvidence()
        }
        var entries: [String: Entry] = [:]
        var saved: UnseenFinishes.Record?
        /// Happens while the screen is being looked at.
        var meanwhile: (() -> Void)?
        var lookTakes = Duration.milliseconds(5)

        func open(_ record: UnseenFinishes.Record = .init(since: .distantPast), lookEvery: Duration = .milliseconds(5)) -> UnseenFinishes {
            UnseenFinishes(record, lookEvery: lookEvery, sessions: { [self] in
                entries.map { id, entry in
                    FinishedSession(id: id, row: "row-" + id, agent: entry.agent, ended: entry.ended, standing: { entry.standing },
                                    lastUpdate: entry.lastUpdate, isProgram: entry.isProgram, isAutomated: entry.isAutomated,
                                    transcript: entry.hasTranscript ? URL(fileURLWithPath: "/" + id) : nil)
                }
            }, witness: { [self] sessions in
                let found = sessions.map { session in
                    var evidence = entries[session.id]!.found
                    if session.transcript == nil { evidence.wrote = nil }
                    return (session.id, evidence)
                }
                try? await Task.sleep(for: lookTakes)
                meanwhile?()
                meanwhile = nil
                return Dictionary(uniqueKeysWithValues: found)
            }, save: { [self] in saved = $0 })
        }
    }

    static func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }
    static func end(_ seconds: Double, failed: Bool = false) -> TurnEnd { TurnEnd(at: time(seconds), failed: failed) }
    /// Broken off after a last line at `seconds`, by then without anything to go on with it.
    static func cut(_ seconds: Double, by gone: Double) -> TurnEnd { .brokenOff(at: time(seconds), by: time(gone)) }

    /// How one finish at 100 is taken, given what is set on it.
    @MainActor
    static func counts(_ set: (inout Desk.Entry) -> Void) async throws -> Bool {
        let desk = Desk()
        var entry = Desk.Entry(ended: end(100))
        set(&entry)
        desk.entries = ["a": entry]
        let unseen = desk.open()
        unseen.review()
        try await rest()
        return unseen.rows["row-a"] != nil
    }

    static func rest() async throws { try await Task.sleep(for: .milliseconds(60)) }
    static func anAppComesToTheFront() {
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    @MainActor
    static func main() async throws {
        AttentionLog.write = { _ in }
        try await aFinish()
        try await aBreak()
        try await aReply()
        try await overAndOver()
        try await seenLater()
        try await atRest()
        try await overARelaunch()
        ownMessages()
        turnEnds()
        print("UnseenFinishesChecks: all passed")
    }

    // MARK: - One finish

    @MainActor
    static func aFinish() async throws {
        var is没看 = try await counts { $0.found = .init(appInFront: false, onScreen: false) }
        precondition(is没看, "A conversation that finishes while the user is elsewhere is unseen")
        is没看 = try await counts { $0.found = .init(appInFront: true, onScreen: false) }
        precondition(is没看, "...also with another conversation of the same app on screen")
        is没看 = try await counts { $0.found = .init(appInFront: true, onScreen: true) }
        precondition(!is没看, "The one on screen has been seen")
        is没看 = try await counts { $0.found = .init(appInFront: true) }
        precondition(!is没看, "Where only the app can be told (a terminal, Antigravity), that one in front is enough")
        is没看 = try await counts { $0.found = .init(onScreen: false, opened: time(101)) }
        precondition(!is没看, "Opened since: seen, though it isn't on screen any more")
        is没看 = try await counts { $0.found = .init(onScreen: false, opened: time(99)) }
        precondition(is没看, "Opened before it finished says nothing")
        is没看 = try await counts { $0.found = .init(onScreen: false, read: true) }
        precondition(!is没看, "What the Codex app has as read is read")
        is没看 = try await counts { $0.found = .init(onScreen: false, gone: true) }
        precondition(!is没看, "Archived, or taken back to an earlier message: nothing left to open")

        // Schedules don't count unless one went wrong, or the user talks in it.
        is没看 = try await counts { $0.isAutomated = true }
        precondition(!is没看, "A schedule's finish is no news")
        is没看 = try await counts { $0.isAutomated = true; $0.ended = end(100, failed: true) }
        precondition(is没看, "...unless an error stopped it")
        is没看 = try await counts { $0.isAutomated = true; $0.found.wrote = OwnMessage(at: time(90), onPhone: false) }
        precondition(is没看, "...or the user wrote in it: from then on it is a conversation like any other")
        is没看 = try await counts { $0.isProgram = true; $0.ended = end(100, failed: true) }
        precondition(!is没看, "A program reads what its own run says, an error too")

        // Asking something: the red badge has these too, the closed notch counts them all.
        is没看 = try await counts { $0.standing = .asked }
        precondition(is没看, "A finish that asks something is unseen like any other")
    }

    // MARK: - One that broke off is told too (the user, 2026-12-24)

    @MainActor
    static func aBreak() async throws {
        func broke(_ set: (inout Desk.Entry) -> Void) async throws -> Bool {
            try await counts { $0.ended = cut(100, by: 160); set(&$0) }
        }
        var is没看 = try await broke { _ in }
        precondition(is没看, "Told like a finish")
        is没看 = try await broke { $0.found = .init(appInFront: true, onScreen: true) }
        precondition(!is没看, "...and as one on screen, not told")
        is没看 = try await broke { $0.found = .init(onScreen: false, opened: time(130)) }
        precondition(is没看, "Looked at while it still worked: that says nothing of its end")
        is没看 = try await broke { $0.found = .init(onScreen: false, opened: time(170)) }
        precondition(!is没看, "Looked at since")
        is没看 = try await broke { $0.found.wrote = OwnMessage(at: time(130), onPhone: false) }
        precondition(is没看, "Queued behind the turn that broke off, a message is no answer to it")
        is没看 = try await broke { $0.found.wrote = OwnMessage(at: time(170), onPhone: false) }
        precondition(!is没看, "Answered since")
        is没看 = try await broke { $0.found.wrote = OwnMessage(at: time(90), onPhone: true) }
        precondition(is没看, "Sent from the phone: nothing came there to be read")
        is没看 = try await broke { $0.isAutomated = true }
        precondition(is没看, "A schedule's too: its work isn't done")
        is没看 = try await broke { $0.isProgram = true }
        precondition(!is没看, "A program sees for itself")
        is没看 = try await broke { $0.found.gone = true }
        precondition(!is没看, "Archived")

        // Kept over a relaunch, seen once and no more, and gone when it goes on by itself.
        let desk = Desk()
        desk.entries = ["a": .init(ended: cut(100, by: 160))]
        var unseen = desk.open()
        unseen.review()
        try await rest()
        // Read anew from its transcript the moment it went isn't known any more.
        desk.entries["a"]!.ended = cut(100, by: 100)
        unseen = desk.open(try JSONDecoder().decode(UnseenFinishes.Record.self, from: JSONEncoder().encode(desk.saved!)))
        unseen.review()
        try await rest()
        precondition(unseen.rows["row-a"]?.end == cut(100, by: 160))
        unseen.see(["row-a"], "opened")
        unseen.review()
        try await rest()
        unseen = desk.open(desk.saved!)
        unseen.review()
        try await rest()
        precondition(unseen.rows.isEmpty, "One look is enough")
        desk.entries["a"]!.ended = cut(300, by: 360)
        unseen.review()
        try await rest()
        precondition(unseen.rows["row-a"] != nil, "Another turn that broke off is news again")
        desk.entries["a"]!.ended = nil
        desk.entries["a"]!.standing = .working
        desk.entries["a"]!.lastUpdate = time(400)
        unseen.review()
        precondition(unseen.rows.isEmpty, "The app went on with it after all")
        desk.entries["a"]!.standing = .done
        desk.entries["a"]!.ended = end(410)
        unseen.review()
        try await rest()
        precondition(unseen.rows["row-a"]?.end == end(410), "...and its finish counts as any does")

        // A Codex turn's reads as under way at a relaunch, until nothing is found to run it.
        desk.entries = ["b": .init(agent: .codex, ended: cut(500, by: 560), lastUpdate: time(500), hasTranscript: false)]
        unseen.review()
        try await rest()
        desk.entries["b"]!.ended = nil
        desk.entries["b"]!.standing = .working
        unseen = desk.open(desk.saved!)
        unseen.review()
        precondition(unseen.rows.isEmpty)
        desk.entries["b"]!.standing = .done
        unseen.review()
        precondition(unseen.rows["row-b"]?.end == cut(500, by: 560), "No line since: nobody has answered it")
        desk.entries["b"]!.standing = .working
        desk.entries["b"]!.lastUpdate = time(600)
        unseen.review()
        precondition(unseen.record.unseen["b"] == nil, "Gone on with")
    }

    // MARK: - 回复过的也算是已读

    @MainActor
    static func aReply() async throws {
        var is没看 = try await counts { $0.found.wrote = OwnMessage(at: time(101), onPhone: false) }
        precondition(!is没看, "Written to since it finished: read")
        is没看 = try await counts { $0.found.wrote = OwnMessage(at: time(50), onPhone: false) }
        precondition(is没看, "The message that started the turn is no reply to it")
        is没看 = try await counts { $0.found.wrote = OwnMessage(at: time(50), onPhone: true) }
        precondition(!is没看, "A turn started from the phone is read there")
        is没看 = try await counts { $0.found = .init(onScreen: false, opened: time(60), wrote: OwnMessage(at: time(50), onPhone: true)) }
        precondition(is没看, "...unless its conversation was opened on the Mac after that")

        // The reply, and what becomes of its own turn.
        let desk = Desk()
        desk.entries = ["a": .init(ended: end(100))]
        let unseen = desk.open()
        unseen.review()
        try await rest()
        precondition(unseen.rows["row-a"] == .init(agent: .claude, end: end(100)))
        desk.entries["a"]!.ended = nil
        desk.entries["a"]!.standing = .working
        desk.entries["a"]!.found.wrote = OwnMessage(at: time(110), onPhone: false)
        unseen.review()
        precondition(unseen.rows.isEmpty, "At work again it isn't counted")
        try await rest()
        desk.entries["a"]!.standing = .done
        desk.entries["a"]!.lastUpdate = time(120)
        unseen.review()
        try await rest()
        precondition(unseen.rows.isEmpty && desk.saved?.unseen.isEmpty == true,
                     "Replied to, and that turn stopped by the user: read, without a new finish")

        // A turn Claude started by itself and the user didn't write to.
        desk.entries["a"] = .init(ended: end(200))
        unseen.review()
        try await rest()
        desk.entries["a"]!.ended = nil
        desk.entries["a"]!.lastUpdate = time(210)
        desk.entries["a"]!.found.wrote = OwnMessage(at: time(190), onPhone: false)
        unseen.review()
        try await rest()
        precondition(unseen.rows["row-a"]?.end == end(200), "Lines the user didn't write take no mark off")

        // Codex, Antigravity, an SSH host's: only the user starts turns there.
        desk.entries = ["b": .init(agent: .codex, ended: end(300), hasTranscript: false)]
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-b"])
        desk.entries["b"]!.ended = nil
        desk.entries["b"]!.standing = .working
        unseen.review()
        precondition(unseen.record.unseen["b"] == nil, "A new turn in a Codex thread is the user's reply")

        // An answer given or a question put away in the notch.
        desk.entries = ["c": .init(ended: end(400), standing: .asked), "d": .init(ended: end(400)), "e": .init(ended: end(400))]
        unseen.review()
        try await rest()
        precondition(unseen.rows.count == 3)
        unseen.see(["c"], "its question was put away")
        unseen.see(["row-d"], "opened")
        precondition(unseen.rows.keys.sorted() == ["row-e"], "Its own id or its row's: seen either way, and no other")
        precondition(SessionRetention.kept().isSuperset(of: ["c", "d", "e"]), "Their green dots gone, their rows stay")
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-e"], "...for good")
        unseen.seeAll()
        precondition(unseen.rows.isEmpty && desk.saved?.unseen.isEmpty == true, "全部已阅 leaves none")

        // Put away before it was even looked at.
        desk.entries = ["f": .init(ended: end(500), standing: .asked)]
        unseen.review()
        unseen.see(["f"], "its question was put away")
        precondition(desk.saved?.settled["f"] == time(500), "...and kept: a relaunch right after doesn't judge it again")
        try await rest()
        precondition(unseen.rows.isEmpty, "What the user did while the screen was looked at stands")

        // Last night's finish marked read in the brief, with this morning's there already or just in.
        desk.entries = ["n": .init(ended: end(550)), "m": .init(ended: end(550))]
        unseen.review()
        try await rest()
        desk.entries["n"]!.ended = end(590)
        unseen.review()
        try await rest()
        desk.entries["m"]!.ended = end(590)
        for id in ["n", "m"] { unseen.see([id], "marked read in the brief", inBrief: true, until: time(555)) }
        precondition(unseen.rows.keys.sorted() == ["row-n"], "The night's mark is gone, the morning's stands")
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-m", "row-n"], "...and one not judged by then is still told")
        unseen.see(["n", "m"], "opened")

        // 全部已阅 takes one still being looked at along, but not one at work.
        desk.entries = ["g": .init(ended: end(600)), "h": .init(ended: end(600), standing: .working)]
        unseen.review()
        unseen.seeAll()
        try await rest()
        precondition(unseen.rows.isEmpty, "全部已阅 also means what finished that very moment")
        desk.entries["h"]!.standing = .done
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-h"], "What still ran then is news once it is done")
    }

    // MARK: - 同一个会话干完几次都只算 1 个

    @MainActor
    static func overAndOver() async throws {
        let desk = Desk()
        let unseen = desk.open()
        for round in 1...3 {
            desk.entries = ["a": .init(ended: end(Double(round) * 100)), "b": .init(ended: end(50))]
            unseen.review()
            unseen.review()
            try await rest()
            precondition(unseen.rows.count == 2 && unseen.rows["row-a"]?.end == end(Double(round) * 100),
                         "Finished \(round) times it is one, as of the last")
        }
        // The last of them on screen: that one was seen, and all before it with it.
        desk.entries["a"]!.ended = end(400)
        desk.entries["a"]!.found = .init(appInFront: true, onScreen: true)
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-b"])
    }

    // MARK: - 打开过就消

    @MainActor
    static func seenLater() async throws {
        let desk = Desk()
        desk.entries = ["a": .init(ended: end(100)), "b": .init(ended: end(100))]
        let unseen = desk.open()
        unseen.follow(PassthroughSubject<Void, Never>().eraseToAnyPublisher())
        try await rest()
        precondition(unseen.rows.count == 2, "What stands there at launch is judged without anything changing")
        // The user goes to the app, which shows b, then to a's conversation.
        for id in ["a", "b"] { desk.entries[id]!.found = .init(appInFront: true, onScreen: id == "b") }
        anAppComesToTheFront()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-a"], "Opened, its mark goes, and only its own")
        desk.entries["a"]!.found.onScreen = true
        desk.entries["b"]!.found.onScreen = false
        try await rest()
        precondition(unseen.rows.isEmpty, "Looked at for as long as the app is in front")

        // In the app already, on another conversation: no app comes to the front when they switch.
        desk.entries["a"] = .init(ended: end(200), found: .init(appInFront: true, onScreen: false))
        unseen.review()
        try await rest()
        precondition(unseen.rows.keys.sorted() == ["row-a"])
        desk.entries["a"]!.found.onScreen = true
        try await rest()
        precondition(unseen.rows.isEmpty, "Switching to it inside the app is opening it")

        // Archived in its app: nothing holds its row any more.
        desk.entries["z"] = .init(ended: end(250), found: .init(appInFront: true, onScreen: false))
        unseen.review()
        try await rest()
        precondition(SessionRetention.kept().contains("z"))
        desk.entries["z"]!.found.gone = true
        anAppComesToTheFront()
        try await rest()
        precondition(!SessionRetention.kept().contains("z") && SessionRetention.kept().contains("a"))

        // It finishes again while a look at the last finish is still under way.
        let twice = Desk()
        twice.entries = ["a": .init(ended: end(300))]
        let again = twice.open()
        again.follow(PassthroughSubject<Void, Never>().eraseToAnyPublisher())
        try await rest()
        twice.entries["a"]!.found = .init(appInFront: true, onScreen: true)
        twice.lookTakes = .milliseconds(50)
        anAppComesToTheFront()
        try await Task.sleep(for: .milliseconds(20))
        twice.lookTakes = .milliseconds(5)
        twice.entries["a"]!.found = .init(appInFront: false, onScreen: false)
        twice.entries["a"]!.ended = end(400)
        again.review()
        try await rest()
        try await rest()
        precondition(again.rows["row-a"]?.end == end(400), "What was on screen before a finish says nothing of it")

        // Every change of a session is followed.
        let changes = PassthroughSubject<Void, Never>()
        let other = Desk()
        let following = other.open()
        following.follow(changes.eraseToAnyPublisher())
        other.entries = ["c": .init(ended: end(100))]
        changes.send()
        try await rest()
        precondition(following.rows.keys.sorted() == ["row-c"])
    }

    // MARK: - Not before it stands still

    @MainActor
    static func atRest() async throws {
        // Its reply is out while its subagents still run.
        let desk = Desk()
        desk.entries = ["a": .init(ended: end(100), standing: .working)]
        let unseen = desk.open()
        unseen.review()
        try await rest()
        precondition(unseen.rows.isEmpty && unseen.record.unseen.isEmpty)
        desk.entries["a"]!.standing = .done
        unseen.review()
        try await rest()
        precondition(unseen.rows.count == 1, "Judged once they are done")

        // It goes on by itself just as the screen is looked at.
        desk.entries["b"] = .init(ended: end(200))
        desk.meanwhile = { desk.entries["b"]!.standing = .working }
        unseen.review()
        try await rest()
        precondition(unseen.record.unseen["b"] == nil)
        desk.entries["b"]!.standing = .done
        unseen.review()
        try await rest()
        precondition(unseen.record.unseen["b"] == end(200), "A finish isn't lost to the moment it was looked at")
    }

    // MARK: - 重启或更新后还记得

    @MainActor
    static func overARelaunch() async throws {
        let desk = Desk()
        desk.entries = ["a": .init(ended: end(100)), "seen": .init(ended: end(110), found: .init(appInFront: true, onScreen: true))]
        let before = desk.open()
        before.review()
        try await rest()
        let kept = try JSONDecoder().decode(UnseenFinishes.Record.self, from: JSONEncoder().encode(desk.saved!))
        precondition(kept.unseen == ["a": end(100)] && kept.settled == ["a": time(100), "seen": time(110)])
        // As the app kept it up to 2026-12-24.
        let older = try JSONDecoder().decode(UnseenFinishes.Record.self, from: Data(#"{"since":0,"settled":{},"unseen":{"a":{"at":5,"failed":false}}}"#.utf8))
        precondition(older.unseen.keys.sorted() == ["a"], "An update loses no mark")

        desk.entries["seen"]!.found = .init()
        desk.entries["meanwhile"] = .init(ended: end(120))
        desk.entries["opened"] = .init(ended: end(130), found: .init(onScreen: false, opened: time(140)))
        // The app quit while this one was looked at, with one that ended after it settled already.
        desk.entries["overtaken"] = .init(ended: end(105))
        let after = desk.open(kept)
        precondition(SessionRetention.unseen == ["a"], "The unseen ones stay listed from the start")
        after.review()
        precondition(after.rows.keys.sorted() == ["row-a"], "...and are shown at once")
        try await rest()
        precondition(after.rows.keys.sorted() == ["row-a", "row-meanwhile", "row-overtaken"],
                     "What finished while the app was off is judged too; what was settled before isn't again")

        // Its list comes a while after launch: looked at then, as everything before was at launch.
        let late = Desk()
        let relisted = late.open(kept)
        relisted.follow(PassthroughSubject<Void, Never>().eraseToAnyPublisher())
        try await rest()
        precondition(relisted.rows.isEmpty && relisted.record.unseen == ["a": end(100)], "Not listed yet, its mark waits")
        late.entries = ["a": .init(ended: end(100), found: .init(onScreen: false, opened: time(140)))]
        relisted.review()
        try await rest()
        precondition(relisted.rows.isEmpty && relisted.record.unseen.isEmpty, "Opened while the app was off: seen")

        // The record forgets what no list goes back to, and none of that is news again.
        var record = UnseenFinishes.Record(since: .distantPast)
        record.settle("old", end(0))
        record.settle("new", end(SessionRetention.longestKeep + 10))
        precondition(Array(record.settled.keys) == ["new"] && !record.isNew("old", end(0)) && !record.isNew("other", end(5))
                     && record.isNew("other", end(20)))
    }

    // MARK: - The transcripts

    static func ownMessages() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("unseen-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func last(_ lines: String...) -> OwnMessage? {
            try! lines.joined(separator: "\n").appending("\n").write(to: file, atomically: true, encoding: .utf8)
            return OwnMessage.last(in: file)
        }
        func line(_ second: Int, _ kind: String, _ rest: String = "", text: String = "x") -> String {
            #"{"type":"user","timestamp":"2026-12-21T10:00:\#(String(format: "%02d", second)).500Z","origin":{"kind":"\#(kind)"}\#(rest),"message":{"role":"user","content":"\#(text)"}}"#
        }
        func queued(_ second: Int) -> String {
            #"{"type":"attachment","timestamp":"2026-12-21T10:00:\#(String(format: "%02d", second)).500Z","attachment":{"type":"queued_command","origin":{"kind":"human"},"prompt":"x"}}"#
        }
        func at(_ second: Int) -> Date { JSONLDate.parse(String(format: "2026-12-21T10:00:%02d.500Z", second))! }
        let reply = #"{"type":"assistant","timestamp":"2026-12-21T10:00:59.500Z","message":{"role":"assistant","content":[]}}"#

        precondition(last(line(1, "human"), line(5, "human"), reply) == OwnMessage(at: at(5), onPhone: false))
        precondition(last(line(1, "human"), line(5, "scheduled-task"), reply) == OwnMessage(at: at(1), onPhone: false),
                     "A schedule's message isn't the user's")
        precondition(last(line(5, "scheduled-task"), reply) == nil, "They never wrote in it")
        precondition(last(line(1, "human", #","clientPlatform":"ios""#), reply)?.onPhone == true)
        precondition(last(line(1, "human", #","clientPlatform":"ios""#), queued(4), reply) == OwnMessage(at: at(4), onPhone: true),
                     "A queued one doesn't say where it came from: as the one before it")
        precondition(last(line(1, "human"), queued(4), queued(6), reply) == OwnMessage(at: at(6), onPhone: false))
        precondition(last(line(1, "human"), line(2, "peer", text: #"\"kind\":\"human\""#), reply)?.at == at(1),
                     "Text that quotes the mark isn't a message of theirs")
        // A pasted picture's line is longer than a block read at once, and so may what follows be.
        let picture = String(repeating: "A", count: 700_000)
        precondition(last(line(1, "human"), line(5, "human", text: picture), reply)?.at == at(5))
        precondition(last(line(5, "human"), line(7, "tool", text: picture), reply)?.at == at(5))
        precondition(last(line(1, "human"), String(line(5, "human").dropLast(9)))?.at == at(1), "A line still being written waits")
    }

    static func turnEnds() {
        func reply(_ stop: String, text: Bool = true, model: String = "claude-opus-5-6") -> [String: Any] {
            ["type": "assistant", "message": ["model": model, "stop_reason": stop,
                                              "content": [["type": text ? "text" : "thinking"]]] as [String: Any]]
        }
        var state = ClaudeCodeState()
        state.noteEnd(reply("end_turn"), at: time(1))
        precondition(state.ended == end(1))
        state.noteEnd(["type": "user", "isMeta": true, "message": ["role": "user"]], at: time(2))
        state.noteEnd(reply("end_turn", model: "<synthetic>"), at: time(2))
        precondition(state.ended == end(1), "Claude Code's own lines say nothing of the turn")
        state.noteEnd(["type": "user", "message": ["role": "user"]], at: time(3))
        precondition(state.ended == nil, "The next message goes on with it")
        state.noteEnd(reply("end_turn", text: false), at: time(4))
        precondition(state.ended == nil, "The reply is still to come")
        state.noteEnd(reply("max_tokens"), at: time(5))
        precondition(state.ended == end(5), "Cut off at its longest it is over too")
        var error = reply("stop_sequence", model: "<synthetic>")
        error["isApiErrorMessage"] = true
        state.noteEnd(["type": "user", "message": ["role": "user"]], at: time(6))
        state.noteEnd(error, at: time(7))
        precondition(state.ended == nil && state.unsettled == end(7, failed: true), "Whether the turn stopped at an error shows later")
        state.noteEnd(reply("tool_use"), at: time(8))
        precondition(state.unsettled == cut(8, by: 8), "It went on by itself, and would have broken off here")
        state.noteEnd(reply("end_turn"), at: time(9))
        precondition(state.unsettled == nil)

        precondition(TurnEnd.codex(["type": "task_complete", "turn_id": "t"], at: time(1)) == TurnEnd(at: time(1), turn: "t"))
        precondition(TurnEnd.codex(["type": "task_complete", "error": NSNull()], at: time(1)) == end(1))
        precondition(TurnEnd.codex(["type": "task_complete", "error": ["message": "x"]], at: time(1)) == end(1, failed: true))
        precondition(TurnEnd.codex(["type": "turn_aborted"], at: time(1)) == nil, "Stopped by the user: they know")
    }
}
