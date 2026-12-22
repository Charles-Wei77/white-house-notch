import AppKit
import QuartzCore

/// `open -n ClangNotch.app --args --motion-bench [<json file>]`: opens and closes the notch ten
/// times (the way a click or hovering does, past any dropdown that is down), switches its tabs, then sits closed, timing every frame meanwhile; writes
/// the numbers to the file (default `~/Library/Logs/WhiteHouseNotch/motion-bench.json`) and quits.
/// It reads what the installed app reads (sessions, bills, handoffs), so the timings carry the
/// real background load, and leaves to the installed one what would touch it or the system: the
/// hook port, remote mirrors, sounds, volume, update notes (`ClangNotchAppDelegate`).
/// The brief opens with the pointer where it is (on the notch, when it is opened from there);
/// it scrolls and its cards open with the pointer in its middle.
///
/// Per phase: frames late on the display's own cadence (`hitchMsPerSecond`, Apple's hitch time
/// ratio: how long a late frame stayed on screen past its slot), and how long the main thread
/// was busy (`busyMsPerSecond`, `longestBusyMs`), which is where SwiftUI lays out every frame
/// of an animation.
@MainActor
enum MotionBench {
    static let isActive = CommandLine.arguments.contains("--motion-bench")

    private static var output: URL {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--motion-bench"), i + 1 < args.count, !args[i + 1].hasPrefix("--") {
            return URL(fileURLWithPath: (args[i + 1] as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/WhiteHouseNotch/motion-bench.json")
    }

    static func start() {
        guard isActive else { return }
        Task { @MainActor in
            // The startup glow (3 s and its fade) and the first scans are over by then.
            try? await Task.sleep(for: .seconds(6))
            let recorder = FrameRecorder()
            recorder.start()
            var phases: [[String: Any]] = []
            @MainActor func measure(_ name: String, seconds: Double, _ action: () -> Void) async {
                recorder.mark()
                action()
                try? await Task.sleep(for: .seconds(seconds))
                var summary = recorder.summary(name)
                // How tall the notch ended up: tells an open that didn't happen from a fast one.
                summary["notchHeight"] = NSApp.windows.compactMap { $0 as? NotchPanel }.first?.notchInteractiveSize.height ?? 0
                summary["pointerInBrief"] = pointerInBrief()
                phases.append(summary)
            }
            // Half a minute closed and untouched: what the app costs when nobody looks at it,
            // every thread of it, not only the main one.
            if parts.contains("idle") {
                let before = processSeconds()
                await measure("closed-idle-30s", seconds: 30) {}
                phases[phases.count - 1]["processMs"] = Int((processSeconds() - before) * 1000)
            }
            if parts.contains("notch") {
                await measure("closed-idle-before", seconds: 4) {}
                for _ in 0..<10 {
                    await measure("open", seconds: 1.3) { notch(open: true) }
                    await measure("close", seconds: 1.3) { notch(open: false) }
                }
            }
            // Each tab the open panel has, twice round; `tab` alone runs only this.
            if parts.contains("notch") || parts.contains("tab") {
                notch(open: true)
                try? await Task.sleep(for: .seconds(1.3))
                for _ in 0..<8 {
                    await measure("tab", seconds: 0.8) {
                        NotificationCenter.default.post(name: .motionBenchNotch, object: nil, userInfo: ["nextTab": true])
                    }
                }
                notch(open: false)
                try? await Task.sleep(for: .seconds(1.5))
            }
            if parts.contains("notch") {
                await measure("closed-idle-after", seconds: 6) {}
            }
            // A card let down onto the closed notch and folded away: what the notch does most.
            if parts.contains("card") {
                for _ in 0..<8 {
                    await measure("card-down", seconds: 1.5) { showCard(true) }
                    await measure("card-fold", seconds: 1.2) { showCard(false) }
                }
            }
            // The brief: opened, scrolled down and back a wheel step a frame, as a trackpad flick
            // would, then closed (its window is kept and its page goes back to how it starts).
            if parts.contains("brief") {
                for round in 0..<4 {
                    // The first opening finds the window made ahead at launch (`prepare`) and
                    // has never shown it; the ones after find it kept (`show`).
                    await measure(round == 0 ? "brief-open-first" : "brief-open", seconds: 2.5) {
                        PresidentsBriefWindowController.shared.show()
                    }
                    let pointer = pointerToBrief()
                    for direction in [1.0, -1.0] {
                        recorder.mark()
                        let before = briefScrollOffset()
                        await scrollBrief(by: 24 * direction, steps: 90)
                        var summary = recorder.summary("brief-scroll")
                        // How far the page went: tells a scroll that didn't happen from a smooth one.
                        summary["scrolledPoints"] = briefScrollOffset() - before
                        summary["pointerInBrief"] = pointerInBrief()
                        phases.append(summary)
                    }
                    pointerBack(pointer)
                    await measure("brief-close", seconds: 1.2) { PresidentsBriefWindowController.shared.close() }
                    // What the closed brief still costs.
                    await measure("brief-closed-idle", seconds: 3) {}
                }
            }
            // The first row of cabinet cards: each one with more than it shows opened (另有 N 份)
            // and closed (收起) the way its button does, with the cabinet scrolled to the top.
            if parts.contains("expand") {
                PresidentsBriefWindowController.shared.show()
                try? await Task.sleep(for: .seconds(3))
                NotificationCenter.default.post(name: .motionBenchShowCabinet, object: nil)
                try? await Task.sleep(for: .seconds(1))
                let firstRow = PresidentsBriefWindowController.shared.cabinet.prefix(3).filter { $0.sessions.count > 6 }
                let pointer = pointerToBrief()
                for _ in 0..<2 {
                    for card in firstRow {
                        for name in ["expand", "collapse"] {
                            await measure(name, seconds: 1.0) {
                                NotificationCenter.default.post(name: .motionBenchCabinet, object: nil, userInfo: ["id": card.id])
                            }
                        }
                    }
                }
                pointerBack(pointer)
                PresidentsBriefWindowController.shared.close()
                try? await Task.sleep(for: .seconds(1))
            }
            recorder.stop()

            let report: [String: Any] = [
                "build": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
                "refreshHz": recorder.refreshHz,
                "phases": phases,
                "totals": MotionBench.totals(phases),
            ]
            try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output)
            }
            NSApp.terminate(nil)
        }
    }

    /// The processor time this app has used so far, on all its threads.
    private static func processSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    /// `--bench-parts notch,brief,expand`: which of them to run; those three by default.
    /// `idle`, `card` and `tab` (the tabs without the twenty openings before them) are asked for by name.
    private static var parts: Set<String> {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench-parts"), i + 1 < args.count else { return ["notch", "brief", "expand"] }
        return Set(args[i + 1].split(separator: ",").map(String.init))
    }

    private static func notch(open: Bool) {
        NotificationCenter.default.post(name: .motionBenchNotch, object: nil, userInfo: ["open": open])
    }

    private static func showCard(_ shown: Bool) {
        NotificationCenter.default.post(name: .motionBenchNotch, object: nil, userInfo: ["card": shown])
    }

    /// The kind of card that comes down most, a finished turn's next step, at its usual length.
    static let card = ClaudeInputRequest.wrapUp(id: "motion-bench", input: [
        "recap": "登录页的错位修好了，桌面和手机两种宽度都看过。改动还没提交，深色主题没有检查。",
        "ask": "现在提交并推送吗？",
        "actions": [["label": "提交并推送"], ["label": "先看深色主题"]],
    ])

    private static func briefScrollOffset() -> Double {
        guard let content = NSApp.windows.first(where: { $0.title.hasPrefix("白宫") && $0.isVisible })?.contentView
        else { return 0 }
        func scrollViews(_ view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        return scrollViews(content).map { Double($0.contentView.bounds.origin.y) }.max() ?? 0
    }

    /// Scroll-wheel events at the middle of the brief, `points` a frame for `steps` frames, the
    /// way a trackpad flick arrives: through the window, to whatever scroll view is under it.
    private static func scrollBrief(by points: CGFloat, steps: Int) async {
        guard let window = NSApp.windows.first(where: { $0.title.hasPrefix("白宫") && $0.isVisible }),
              let content = window.contentView else { return }
        let middle = window.convertPoint(toScreen: NSPoint(x: content.bounds.midX, y: content.bounds.midY))
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        for _ in 0..<steps {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                   wheel1: Int32(-points), wheel2: 0, wheel3: 0) else { return }
            cg.location = CGPoint(x: middle.x, y: top - middle.y)
            if let event = NSEvent(cgEvent: cg) { window.sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(8))
        }
    }

    /// The phases of one kind added up: open, close, tab and the idle ones.
    private static func totals(_ phases: [[String: Any]]) -> [String: Any] {
        var byName: [String: [[String: Any]]] = [:]
        for phase in phases { byName[phase["name"] as? String ?? "", default: []].append(phase) }
        return byName.mapValues { group in
            let seconds = group.reduce(0) { $0 + ($1["seconds"] as? Double ?? 0) }
            let hitch = group.reduce(0) { $0 + ($1["hitchMs"] as? Double ?? 0) }
            let busy = group.reduce(0) { $0 + ($1["busyMs"] as? Double ?? 0) }
            let dropped = group.reduce(0) { $0 + ($1["droppedFrames"] as? Int ?? 0) }
            let frames = group.reduce(0) { $0 + ($1["frames"] as? Int ?? 0) }
            let longest = group.map { $0["longestBusyMs"] as? Double ?? 0 }.max() ?? 0
            let worst = group.map { $0["worstFrameMs"] as? Double ?? 0 }.max() ?? 0
            return [
                "runs": group.count,
                "frames": frames,
                "droppedFrames": dropped,
                "hitchMsPerSecond": seconds > 0 ? hitch / seconds : 0,
                "busyMsPerSecond": seconds > 0 ? busy / seconds : 0,
                "longestBusyMs": longest,
                "worstFrameMs": worst,
            ] as [String: Any]
        }
    }
}

/// `--motion-record <json file>` (with `--demo`): one fixed script on the notch for a screen
/// recording (`tools/record-notch.swift`), the same in every build so two can be laid side by side:
/// open, close, then in and out quickly (open, close before it is out, open before it is in, close).
/// One open and close goes first, unrecorded: the first open after launch goes for a panel size
/// measured on the way, which is not what the notch does after. Starts `--motion-record-at`
/// seconds after launch (10.5: in the `both` demo, both sessions run and nothing drops down
/// until 17), writes when each recorded step was sent (CACurrentMediaTime's clock, the
/// recording's too) and quits.
@MainActor
enum MotionRecord {
    static let isActive = CommandLine.arguments.contains("--motion-record")

    static func start() {
        guard isActive else { return }
        let args = CommandLine.arguments
        let output = args.firstIndex(of: "--motion-record").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
        let startAt = args.firstIndex(of: "--motion-record-at").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 10.5
        let warmUp: [(at: Double, open: Bool)] = [(0, true), (0.9, false)]
        let script: [(at: Double, open: Bool)] = warmUp + [
            (2, true), (3.4, false),
            (4.6, true), (4.75, false), (4.9, true), (5.4, false),
        ]
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(startAt))
            let origin = CACurrentMediaTime()
            var sent: [[String: Any]] = []
            for (index, step) in script.enumerated() {
                let wait = origin + step.at - CACurrentMediaTime()
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                if index >= warmUp.count { sent.append(["at": CACurrentMediaTime(), "open": step.open]) }
                NotificationCenter.default.post(name: .motionBenchNotch, object: nil, userInfo: ["open": step.open])
            }
            try? await Task.sleep(for: .seconds(1.2))
            if let output, let data = try? JSONSerialization.data(withJSONObject: ["steps": sent]) {
                try? data.write(to: URL(fileURLWithPath: (output as NSString).expandingTildeInPath))
            }
            NSApp.terminate(nil)
        }
    }
}

extension Notification.Name {
    static let motionBenchNotch = Notification.Name("motionBenchNotch")
    static let motionBenchShowCabinet = Notification.Name("motionBenchShowCabinet")
    static let motionBenchCabinet = Notification.Name("motionBenchCabinet")
}

/// Frame times from a display link on the notch's screen, and the main thread's busy stretches
/// from a run-loop observer (from waking up to going back to sleep).
@MainActor
private final class FrameRecorder: NSObject {
    private var link: CADisplayLink?
    private var observer: CFRunLoopObserver?
    private var frames: [CFTimeInterval] = []
    private var busy: [(start: CFTimeInterval, end: CFTimeInterval)] = []
    private var busySince: CFTimeInterval?
    private var phaseStart: CFTimeInterval = 0
    private var frameIndex = 0
    private var busyIndex = 0
    private(set) var period: CFTimeInterval = 1.0 / 120

    var refreshHz: Double { (1 / period).rounded() }

    func start() {
        let screen = NotchDetector.notchScreen ?? NSScreen.main
        if let link = screen?.displayLink(target: self, selector: #selector(tick(_:))) {
            let maxRate = Float(screen?.maximumFramesPerSecond ?? 120)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: maxRate, maximum: maxRate, preferred: maxRate)
            link.add(to: .main, forMode: .common)
            self.link = link
            period = 1.0 / Double(maxRate)
        }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
            let now = CACurrentMediaTime()
            MainActor.assumeIsolated {
                guard let self else { return }
                if activity == .afterWaiting {
                    self.busySince = now
                } else if let since = self.busySince {
                    self.busy.append((since, now))
                    self.busySince = nil
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    func stop() {
        link?.invalidate()
        link = nil
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        frames.append(CACurrentMediaTime())
    }

    func mark() {
        phaseStart = CACurrentMediaTime()
        frameIndex = frames.count
        busyIndex = busy.count
    }

    func summary(_ name: String) -> [String: Any] {
        let end = CACurrentMediaTime()
        let seconds = end - phaseStart
        // From the last frame before the action: a stall inside the action itself counts too,
        // but not more than one slot of the time before it.
        var stamps = Array(frames[max(frameIndex - 1, 0)...])
        if frameIndex > 0, let first = stamps.first { stamps[0] = max(first, phaseStart - period) }
        var hitch = 0.0
        var dropped = 0
        var worst = 0.0
        // Each late frame: when in the phase it ended (ms) and how long it stayed up (ms).
        var late: [[Int]] = []
        for (a, b) in zip(stamps, stamps.dropFirst()) {
            let interval = b - a
            worst = max(worst, interval)
            // Late by more than half a slot: the frame stayed up past its own slot.
            if interval > period * 1.5 {
                hitch += interval - period
                dropped += Int((interval / period).rounded()) - 1
                late.append([Int((b - phaseStart) * 1000), Int(interval * 1000)])
            }
        }
        var stretches = busy[busyIndex...].map { $0.end - max($0.start, phaseStart) }.filter { $0 > 0 }
        // The stretch the main thread is in right now (this summary runs inside it).
        if let since = busySince { stretches.append(end - max(since, phaseStart)) }
        let busyTotal = stretches.reduce(0, +)
        return [
            "name": name,
            // On the clock a screen recording stamps its frames with (`tools/record-notch.swift`),
            // to find this phase in one: what reached the screen, not only what the main thread did.
            "start": phaseStart,
            "seconds": seconds,
            "frames": stamps.count,
            "droppedFrames": dropped,
            "hitchMs": hitch * 1000,
            "worstFrameMs": worst * 1000,
            "busyMs": busyTotal * 1000,
            "longestBusyMs": (stretches.max() ?? 0) * 1000,
            "lateFrames": late,
        ]
    }
}

// MARK: - Pointer

/// Over the brief, AppKit sets the pointer again whenever the page's regions change, and SwiftUI
/// hit-tests for hover on every frame something moves under it: where it is changes the timings.
@MainActor private var briefWindow: NSWindow? {
    NSApp.windows.first { $0.isVisible && $0.title.hasPrefix("白宫") }
}

@MainActor private func pointerInBrief() -> Bool {
    briefWindow?.frame.contains(NSEvent.mouseLocation) ?? false
}

/// Puts the pointer in the middle of the brief, over the cards, where a hand scrolling it or
/// opening a card has it; gives back where it was.
@MainActor private func pointerToBrief() -> CGPoint? {
    guard let window = briefWindow else { return nil }
    let saved = NSEvent.mouseLocation
    warpPointer(to: CGPoint(x: window.frame.midX, y: window.frame.midY))
    return saved
}

@MainActor private func pointerBack(_ saved: CGPoint?) {
    if let saved { warpPointer(to: saved) }
}

/// `point` in AppKit's screen coordinates (origin bottom left of the main display).
@MainActor private func warpPointer(to point: CGPoint) {
    let height = NSScreen.screens.first?.frame.height ?? 0
    CGWarpMouseCursorPosition(CGPoint(x: point.x, y: height - point.y))
}
