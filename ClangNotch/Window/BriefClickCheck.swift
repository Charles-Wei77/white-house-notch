#if DEBUG
import AppKit

/// `--white-house-click-check <file>`, with `--white-house --white-house-sample
/// --white-house-overnight-sample --white-house-withdraw-demo --white-house-read <a shelf's task id>`:
/// clicks the buttons that float over the brief, and 去签署, the way the mouse does, through the
/// app's own event queue and the window's hit testing, writes PASS or FAIL for each to <file> and
/// quits. The reading room's 「简报」 once lost every click to the brief's scroll view beneath it,
/// while a press through accessibility, which goes straight to the button, said it worked. The
/// pointer stays where it is. `tools/verify.sh` runs it.
@MainActor
enum BriefClickCheck {
    static func runIfAsked(window: NSWindow, model: PresidentsBriefModel) {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--white-house-click-check"), index + 1 < args.count else { return }
        let file = URL(fileURLWithPath: args[index + 1])
        Task { @MainActor in
            var lines: [String] = []
            func record(_ passed: Bool, _ what: String) { lines.append((passed ? "PASS " : "FAIL ") + what) }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            _ = await until(3) { window.isKeyWindow }
            if !window.isKeyWindow { lines.append("NOTE 简报窗口没成为当前窗口（另一个应用占着前台），点击可能只把它叫到前面") }

            // SwiftUI makes a window's accessibility elements only once the app has been asked through
            // the accessibility API, as another app asks: until then no button is found in here.
            await Task.detached {
                var windows: AnyObject?
                AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
            }.value

            // Open from the start (`--white-house-read`): its 「简报」 closes it.
            if let back = await button("简报", in: window, within: 10) {
                click(back, in: window)
                record(await until(2) { model.reading == nil }, "阅读室的「简报」关上阅读室")
            } else {
                record(false, "阅读室的「简报」没找到")
            }
            // The sample card withdrawn five seconds in (`--white-house-withdraw-demo`): 撤销 on its
            // banner puts it back on the desk, and the banner goes.
            if let undo = await button("撤销", in: window, within: 12) {
                let card = "card--12"
                let wasOff = !model.snapshot.bills.contains { $0.id == card }
                click(undo, in: window)
                let back = await until(2) { model.snapshot.bills.contains { $0.id == card } }
                let gone = await until(2) { BillWithdrawals.shared.banner == nil }
                record(wasOff && back && gone, "横幅的「撤销」把撤下的法案放回案头，横幅收起"
                       + (wasOff ? "" : "（点之前法案就在案头）") + (back ? "" : "（法案没回来）") + (gone ? "" : "（横幅还在）"))
            } else {
                record(false, "横幅的「撤销」没出现")
            }
            // 去签署 in 夜里处理的事项 brings the bill's card on the desk into view. It once named the
            // card where the desk's lazy grid doesn't look, and nothing moved.
            let nightBill = model.snapshot.overnight?.items.lazy.compactMap { item -> BriefBill? in
                if case .bill(let bill) = item.kind, !item.seen { return bill }
                return nil
            }.first
            if let nightBill, let sign = await reveal("去签署", in: window, within: 5) {
                let before = shown(nightBill.sourceLabel, in: window)
                click(sign, in: window)
                let after = await until(3) { shown(nightBill.sourceLabel, in: window) }
                record(!before && after, "夜里一节的「去签署」把案头那张法案滚进窗口"
                       + (before ? "（点之前就在窗口里）" : "") + (after ? "" : "（没滚到）"))
            } else {
                record(false, "夜里一节的「去签署」没找到" + (nightBill == nil ? "（夜里没有待签）" : ""))
            }
            try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// Waits up to `seconds` for `condition`.
    private static func until(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// The middle of the first button with this label, in the window's coordinates, as the
    /// window's accessibility has it (the same frames a person's pointer would aim at), once it
    /// has stopped moving: a banner slides in.
    private static func button(_ label: String, in window: NSWindow, within seconds: Double) async -> NSPoint? {
        var found: NSPoint?
        _ = await until(seconds) {
            found = point(of: label, under: window, in: window, depth: 0)
            return found != nil
        }
        guard var last = found else { return nil }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(250))
            guard let now = point(of: label, under: window, in: window, depth: 0) else { return nil }
            if now == last { return now }
            last = now
        }
        return last
    }

    /// The first button with this label, once the wheel has brought it into the window below the
    /// bar over its top, as a person scrolls to a row low in a list before clicking it. The
    /// pointer stays where it is: the turns go to the scroll view under the button.
    private static func reveal(_ label: String, in window: NSWindow, within seconds: Double) async -> NSPoint? {
        guard var at = await button(label, in: window, within: seconds), let content = window.contentView else { return nil }
        let visible = content.bounds.divided(atDistance: 60, from: .maxYEdge).remainder.insetBy(dx: 0, dy: 24)
        for _ in 0..<30 where !visible.contains(at) {
            guard let turns = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                      wheel1: at.y < visible.minY ? -5 : 5, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: turns),
                  let scroller = content.hitTest(content.convert(NSPoint(x: at.x, y: visible.midY), from: nil))?.enclosingScrollView
            else { return nil }
            scroller.scrollWheel(with: event)
            try? await Task.sleep(for: .milliseconds(120))
            guard let now = point(of: label, under: window, in: window, depth: 0) else { return nil }
            at = now
        }
        return visible.contains(at) ? await button(label, in: window, within: 1) : nil
    }

    private static func point(of label: String, under element: AnyObject, in window: NSWindow, depth: Int) -> NSPoint? {
        guard depth < 60 else { return nil }
        let role = element.accessibilityRole?() ?? nil
        let names = [element.accessibilityLabel?() ?? nil, element.accessibilityTitle?() ?? nil].compactMap { $0 }
        if role == .button, names.contains(where: { $0 == label || $0.hasPrefix(label + ",") }),
           let frame = element.accessibilityFrame?(), frame.width > 0 {
            return window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        }
        for child in (element.accessibilityChildren?() ?? nil) ?? [] {
            if let hit = point(of: label, under: child as AnyObject, in: window, depth: depth + 1) { return hit }
        }
        return nil
    }

    /// A text with exactly these words is on screen in the window, below the bar over its top.
    private static func shown(_ words: String, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        let visible = content.bounds.divided(atDistance: 60, from: .maxYEdge).remainder
        return frames(of: words, under: window, depth: 0).contains { frame in
            visible.contains(window.convertFromScreen(frame))
        }
    }

    private static func frames(of words: String, under element: AnyObject, depth: Int) -> [NSRect] {
        guard depth < 60 else { return [] }
        let value = (element.accessibilityValue as (() -> Any?)?)?() as? String
        let texts = [element.accessibilityLabel?() ?? nil, value].compactMap { $0 }
        var found: [NSRect] = []
        if texts.contains(words), let frame = element.accessibilityFrame?(), frame.width > 0 { found.append(frame) }
        for child in (element.accessibilityChildren?() ?? nil) ?? [] {
            found += frames(of: words, under: child as AnyObject, depth: depth + 1)
        }
        return found
    }

    /// A press and a release at `point`, queued like the mouse's own: they reach whatever the
    /// window's hit testing finds there, as a real click does.
    private static func click(_ point: NSPoint, in window: NSWindow) {
        for (type, pressure) in [(NSEvent.EventType.leftMouseDown, Float(1)), (.leftMouseUp, Float(0))] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: pressure) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }
}
#endif
