import Foundation

@main
struct OvernightChecks {
    static var failures = 0

    static func check(_ ok: Bool, _ what: String) {
        if ok { print("PASS \(what)") } else { print("FAIL \(what)"); failures += 1 }
    }

    /// Feeds the idle clock one input time after another, as the minute timer would.
    static func run(_ inputs: [Date]) -> AwayLog.State {
        inputs.reduce(AwayLog.State()) { AwayLog.step($0, input: $1) }
    }

    static func main() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ hours: Double) -> Date { t0.addingTimeInterval(hours * 3600) }
        let minute = 1.0 / 60
        /// At the Mac from one hour to another: an input every minute.
        func present(_ from: Double, _ to: Double) -> [Date] { stride(from: from, through: to, by: minute).map(at) }

        let first = run([at(0)])
        check(first.lastInput == at(0) && first.chain == nil && first.night == nil,
              "the first look only notes the time")

        let busy = run(present(0, 2))
        check(busy.chain == nil && busy.night == nil, "input every minute is no time away")

        let slept = run([at(0), at(5)])
        check(slept.night == AwaySpan(start: at(0), end: at(5)), "five hours away is a night, from the last input to the first")

        let lecture = run([at(0), at(3)])
        check(lecture.chain == AwaySpan(start: at(0), end: at(3)) && lecture.night == nil,
              "three hours away is not a night")

        // Away 23:00–02:30, a look at the screen until 02:50, away again until 07:30.
        let woke = run([at(0)] + present(3.5, 3.5 + 20 * minute) + [at(8.5)])
        check(woke.night == AwaySpan(start: at(0), end: at(8.5)), "a short look in the night keeps it one night")

        // A night, two hours back, two hours out: the night stays.
        let afterwards = run([at(0)] + present(7, 9) + [at(11)])
        check(afterwards.night == AwaySpan(start: at(0), end: at(7)), "a later two hours away does not replace the night")
        check(afterwards.chain == AwaySpan(start: at(9), end: at(11)), "it starts a chain of its own")

        // The lid closed for five hours, the Mac up for a minute of itself every quarter of an hour: the
        // idle clock stands still while it sleeps, so the last input came out later at each wake.
        var lid = AwayLog.State(), lastInput: TimeInterval?
        func look(_ hours: Double, uptime: TimeInterval, input: TimeInterval) {
            guard AwayLog.isNew(input, after: lastInput) else { return }
            lastInput = input
            lid = AwayLog.step(lid, input: at(hours).addingTimeInterval(input - uptime))
        }
        look(0, uptime: 1000, input: 995)
        for wake in 1...20 { look(Double(wake) / 4, uptime: 1000 + 60 * Double(wake), input: 995) }
        look(5.1, uptime: 2210, input: 2205)
        check(lid.night == AwaySpan(start: at(0).addingTimeInterval(-5), end: at(5.1).addingTimeInterval(-5)),
              "the lid closed, the night begins at the last input, whatever wakes the Mac meanwhile. Got \(String(describing: lid.night))")

        let back = AwayLog.step(slept, input: at(4))
        check(back == slept, "an input time before the latest one changes nothing")

        let next = run([at(0)] + present(7, 16) + [at(24)])
        check(next.night == AwaySpan(start: at(16), end: at(24)), "the next night replaces the one before")

        check(AwaySpan(start: at(0), end: at(5)).contains(at(5)) && !AwaySpan(start: at(0), end: at(5)).contains(at(5.01)),
              "a night holds its own ends")

        // Out two hours, back for 45 minutes of work, out an hour and a half: 4 h 15 from end to
        // end, but only 3 h 30 away.
        let evening = run([at(0)] + present(2, 2.75) + [at(4.25)])
        check(evening.chain == AwaySpan(start: at(0), end: at(4.25)) && evening.night == nil,
              "two breaks of an evening are not a night: only the time away counts")
        let longer = run([at(0)] + present(2.5, 3.25) + [at(5.25)])
        check(longer.night == AwaySpan(start: at(0), end: at(5.25)), "four and a half hours away in all is one")

        // The Mac woke in the dark for a moment, no one at it (a single input time), then slept on.
        let darkWake = run([at(0), at(3.8), at(8)])
        check(darkWake.night == AwaySpan(start: at(0), end: at(8)), "a wake with no one there leaves the night whole")

        // The clock set back half an hour while at the Mac: its inputs pass unseen until it catches
        // up, and a long time away after still adds up.
        let clockBack = run([at(0)] + present(1, 2) + present(1.5, 2.5) + [at(7.5)])
        check(clockBack.night == AwaySpan(start: at(2.5), end: at(7.5)), "after the clock goes back, a night still counts")

        // 已阅: clicked at 3:10 for what showed, from 3:00.
        check(AwayLog.read(at(3), at(3)), "marked as it showed, it reads as read")
        check(!AwayLog.read(at(3), at(4)), "the same session's next question, at 4:00, reads as new")
        check(!AwayLog.read(at(3), at(3 + 5 * minute)), "one at 3:05 that showed only after the click reads as new")
        check(!AwayLog.read(nil, at(3)), "never marked, it is unread")

        // A card off the desk: in the night 0–8 if any of its times is.
        let n = AwaySpan(start: at(0), end: at(8))
        check(n.time(created: at(-4.7), decided: at(0.1), closed: at(0.2)) == at(0.2),
              "a card that came before the night and was closed in it is the night's, at its closing")
        check(n.time(created: at(2), decided: nil, closed: at(9)) == at(2),
              "one that came in the night and was closed after is the night's, at its coming")
        check(n.time(created: at(2), decided: at(3), closed: at(3.1)) == at(3.1), "one from inside the night, at its closing")
        check(n.time(created: at(-2), decided: at(7.9), closed: at(8.5)) == at(7.9), "one answered in it and closed after, at its answer")
        check(n.time(created: at(-2), decided: nil, closed: at(9)) == nil, "one from before, closed after, is not the night's")

        check(Overnight.keepsRecord(["/Users/x/Applications/白宫刘海.app/Contents/MacOS/ClangNotch"]),
              "the installed app, started with no flags, keeps the record")
        check(Overnight.keepsRecord(["/x/ClangNotch", "-NSDocumentRevisionsDebugMode", "YES"]),
              "Xcode's own single-dash flags don't make it a copy")
        check(!Overnight.keepsRecord(["/x/ClangNotch", "--white-house", "--white-house-section", "cabinet"]),
              "the verify run's copy on real data only reads")
        check(!Overnight.keepsRecord(["/x/ClangNotch", "--settings", "agents"]), "a copy opened on a settings page only reads")

        if failures > 0 {
            print("\(failures) failed")
            exit(1)
        }
    }
}
