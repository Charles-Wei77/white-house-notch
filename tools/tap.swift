import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

// Real mouse and keyboard input for one app, the way a person gives it: the events go through the
// window server and the windows' own hit testing. An accessibility press goes straight to the
// element instead, so a button that a view on top swallows clicks for still "works" that way.
//
//   tap <pid> <window|*> <text> [nth]   click what accessibility finds with <text> in its title,
//                                       description, value or placeholder, after scrolling it into view
//   tap <pid> scrollto <window|*> <text> only scroll it into view
//   tap <pid> frame <window|*> <text>    print its role and frame
//   tap <pid> at <x> <y>                 click at a screen point (top-left origin)
//   tap <pid> dclick <x> <y>             double-click there
//   tap <pid> drag <x> <y> <dx> <dy>     press there, move by (dx, dy), let go
//   tap <pid> hover <x> <y>              move the pointer there and leave it
//   tap <pid> type <text> [--return]     type into the field that has the keyboard
//   tap <pid> key <keycode> [cmd]        press one key, with ⌘ if asked
//   tap <pid> move <window> <x> <y> <w> <h>  move and size one of its windows
//   tap front [pid]                      print the frontmost app's pid, or bring that app back
//
// Nothing else gets the input. It brings the app to the front first, and moves the pointer to a
// point only where one of the app's windows is on top. With the pointer there, it refuses when what
// the click would reach belongs to another app or another window, and a target still out of reach
// after scrolling is not clicked. A target found by its text is looked at once more right before
// the press, so a list that moved under the pointer isn't pressed somewhere else. Every press, turn
// of the wheel and key is watched after the window server has picked the app it goes to: one going
// to another app is dropped, with everything after it, and the tool stops. The pointer goes back
// where it was.
// For the notch: TAP_NO_ACTIVATE=1 leaves the front app as it is (the notch takes clicks and typing
// without it), and TAP_WINDOW_ONLY=1 goes by the window server alone where accessibility sees
// nothing of the app (the closed notch, which it reads as the menu bar).

let args = CommandLine.arguments
/// Where the pointer was before the tool moved it, put back when it is done or stops.
var pointerBack: CGPoint?
func fail(_ message: String, _ code: Int32 = 1) -> Never {
    if let pointerBack { CGWarpMouseCursorPosition(pointerBack) }
    print(message)
    exit(code)
}

if args.count >= 2, args[1] == "front" {
    if args.count > 2, let pid = pid_t(args[2]) {
        NSRunningApplication(processIdentifier: pid)?.activate()
        print("front", pid)
    } else {
        print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0)
    }
    exit(0)
}
guard args.count >= 4, let pid = pid_t(args[1]) else {
    FileHandle.standardError.write(Data("usage: tap <pid> <window|*> <text> [nth] — see the top of tools/tap.swift\n".utf8))
    exit(2)
}
let app = AXUIElementCreateApplication(pid)
Watch.target = pid

func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    AXUIElementCopyAttributeValue(e, name as CFString, &value)
    return value
}
func element(_ value: AnyObject?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
}
func text(_ e: AXUIElement) -> String {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute]
        .compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " | ")
}
func frame(_ e: AXUIElement) -> CGRect? {
    guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}
func windows(titled title: String) -> [AXUIElement] {
    ((attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []).filter {
        title == "*" || (attr($0, kAXTitleAttribute) as? String ?? "").contains(title)
    }
}
/// The nth element with `target` in its text, among the roles given: never a window or a group
/// unless asked, whose centre could be anything.
func find(window: String, target: String, nth: Int, roles: [String]) -> AXUIElement? {
    var hits: [AXUIElement] = []
    func walk(_ e: AXUIElement, _ depth: Int) {
        guard depth < 46 else { return }
        if roles.contains(attr(e, kAXRoleAttribute) as? String ?? ""), text(e).contains(target) { hits.append(e) }
        for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
    }
    windows(titled: window).forEach { walk($0, 0) }
    return hits.indices.contains(nth) ? hits[nth] : nil
}
let pressable = ["AXButton", "AXLink", "AXMenuItem", "AXCheckBox", "AXRadioButton", "AXTextField", "AXTextArea"]
let visible = pressable + ["AXStaticText", "AXHeading", "AXImage", "AXGroup"]

/// The owner of the topmost on-screen window under `point`.
func owner(at point: CGPoint) -> (pid: pid_t, name: String)? {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for window in list {
        guard let b = window[kCGWindowBounds as String] as? [String: CGFloat],
              (window[kCGWindowAlpha as String] as? CGFloat ?? 0) > 0.01 else { continue }
        let rect = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        guard rect.contains(point) else { continue }
        let owner = window[kCGWindowOwnerPID as String] as? pid_t ?? 0
        // The Dock lays a transparent window over the whole screen: it is the Dock's at a point
        // only where accessibility finds the Dock there too.
        if window[kCGWindowLayer as String] as? Int == 20, rect.size == NSScreen.screens.first?.frame.size,
           let reached = hit(point), reached.pid != owner { continue }
        return (owner, window[kCGWindowOwnerName as String] as? String ?? "?")
    }
    return nil
}
/// What a click at `point` reaches, as accessibility finds it, through any window that lets
/// clicks pass (the notch's, the Dock's overlay).
func hit(_ point: CGPoint) -> (pid: pid_t, window: AXUIElement?, element: AXUIElement)? {
    var found: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &found) == .success,
          let found else { return nil }
    var hitPid: pid_t = 0
    AXUIElementGetPid(found, &hitPid)
    return (hitPid, element(attr(found, kAXWindowAttribute)), found)
}
let environment = ProcessInfo.processInfo.environment
func bringForward() {
    guard environment["TAP_NO_ACTIVATE"] != "1",
          NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else { return }
    NSRunningApplication(processIdentifier: pid)?.activate()
    usleep(400_000)
}
/// Why the pointer shouldn't go to `point`: the window on top there isn't one of this app's.
func onTop(_ point: CGPoint) -> String? {
    guard let top = owner(at: point) else { return "refused: nothing on screen at \(point)" }
    guard top.pid == pid else { return "refused: \(top.name) (pid \(top.pid)) is on top at \(point)" }
    return nil
}
/// Why a click at `point`, with the pointer on it, could reach something else than this app (and
/// that window, when one is given), or nil when it can only reach it.
func refusal(at point: CGPoint, in window: AXUIElement? = nil) -> String? {
    if let refused = onTop(point) { return refused }
    if environment["TAP_WINDOW_ONLY"] == "1" { return nil }
    guard let reached = hit(point), reached.pid == pid else {
        return "refused: what is at \(point) is not this app's (pid \(hit(point)?.pid ?? 0))"
    }
    if let window, reached.window.map({ !CFEqual($0, window) }) ?? true {
        return "refused: what is at \(point) is in another window: \(reached.window.flatMap { attr($0, kAXTitleAttribute) as? String } ?? "none")"
    }
    return nil
}

func name(_ type: CGEventType) -> String {
    switch type {
    case .leftMouseDown: return "press"
    case .leftMouseUp: return "release"
    case .leftMouseDragged: return "drag"
    case .scrollWheel: return "turn of the wheel"
    default: return "key"
    }
}
/// Watches the tool's own presses, turns of the wheel and keys after the window server has picked
/// the app each goes to, right before that app gets it. A person's own input goes by untouched.
enum Watch {
    static let mark: Int64 = 0x7461_7032
    static let lock = NSLock()
    static var target: pid_t = 0
    static var sent = 0, seen = 0
    /// Why the tool stops, from the first press that went to another app or was taken before the
    /// window server picked one. Everything the tool sends after it is dropped.
    static var dropped: (type: CGEventType, to: pid_t)?
    static var taken: String?
    static var tap: CFMachPort?

    static func start() {
        guard tap == nil else { return }
        let types: [CGEventType] = [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << CGEventMask($1.rawValue) }
        guard let port = CGEvent.tapCreate(tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, _ in
            guard event.getIntegerValueField(.eventSourceUserData) == Watch.mark else { return Unmanaged.passUnretained(event) }
            let to = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
            Watch.lock.lock(); defer { Watch.lock.unlock() }
            Watch.seen += 1
            if Watch.dropped != nil || Watch.taken != nil { return nil }
            guard to != Watch.target else { return Unmanaged.passUnretained(event) }
            // A release alone does nothing, and its press went where it should: the app may have
            // handed the keyboard on with that press (Return in a 批示 field does).
            if type == .leftMouseUp || type == .keyUp { return nil }
            Watch.dropped = (type, to)
            return nil
        }, userInfo: nil) else { fail("refused: the input can't be watched (the event tap needs Accessibility)") }
        tap = port
        let ready = DispatchSemaphore(value: 0)
        Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            ready.signal()
            CFRunLoopRun()
        }.start()
        ready.wait()
    }
    /// Stops before a press, a turn of the wheel or a key the watch can't see.
    static func ready(keys: Bool = false) {
        start()
        guard let tap, CGEvent.tapIsEnabled(tap: tap) else { fail("refused: the input can't be watched any more") }
        // While a password field anywhere has the keyboard, keys pass no watch (secure input).
        if keys, IsSecureEventInputEnabled() { fail("refused: a password field has the keyboard, so keys can't be watched") }
    }
    /// The apps whose event taps can take an event of `type` before the window server picks an
    /// app for it (the notch takes Esc that way, while it shows something Esc closes).
    static func earlierTaps(_ type: CGEventType) -> [String] {
        var count: UInt32 = 0
        CGGetEventTapList(0, nil, &count)
        var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
        CGGetEventTapList(count, &taps, &count)
        let names = taps.prefix(Int(count))
            .filter { $0.enabled && $0.options == .defaultTap && $0.tapPoint != .cgAnnotatedSessionEventTap
                && $0.eventsOfInterest & (CGEventMask(1) << CGEventMask(type.rawValue)) != 0 }
            .map { NSRunningApplication(processIdentifier: $0.tappingProcess)?.localizedName ?? "pid \($0.tappingProcess)" }
        return Array(Set(names)).sorted()
    }
    /// Stops if a press went to another app, or was taken before the window server picked one.
    static func check() {
        lock.lock(); let dropped = dropped, taken = taken; lock.unlock()
        if let dropped {
            let to = NSRunningApplication(processIdentifier: dropped.to)?.localizedName ?? "no app"
            fail("refused: the window server gave the \(name(dropped.type)) to \(to) (pid \(dropped.to)): it was dropped, with what came after")
        }
        if let taken { fail("stopped: \(taken); what came after was dropped") }
    }
}
/// Posts one of the tool's own events where a person's input comes in, and waits until the watch
/// has seen it.
func send(_ event: CGEvent?) {
    guard let event else { return }
    let type = event.type
    let press = type == .leftMouseDown || type == .keyDown || type == .scrollWheel
    // Looked at before it goes: the notch's tap for Esc is gone once the Esc that folded the notch is let go.
    let earlier = press ? Watch.earlierTaps(type) : []
    event.setIntegerValueField(.eventSourceUserData, value: Watch.mark)
    Watch.lock.lock(); Watch.sent += 1; Watch.lock.unlock()
    event.post(tap: .cghidEventTap)
    for _ in 0..<500 {
        Watch.lock.lock(); let caughtUp = Watch.seen >= Watch.sent; Watch.lock.unlock()
        if caughtUp { return }
        usleep(2_000)
    }
    Watch.lock.lock(); defer { Watch.lock.unlock() }
    Watch.seen = Watch.sent
    guard press, Watch.dropped == nil, Watch.taken == nil else { return }
    Watch.taken = "the \(name(type)) was taken before the window server picked an app for it"
        + (earlier.isEmpty ? "" : ", by an event tap of \(earlier.joined(separator: ", "))")
}
/// The pointer to `point`, as a person moves it. Not watched: it only hovers.
func moveTo(_ point: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
}
func mouse(_ type: CGEventType, _ point: CGPoint, clickState: Int64 = 1) -> CGEvent? {
    let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.setIntegerValueField(.mouseEventClickState, value: clickState)
    return event
}
/// One click where the pointer is, let go even when the press was dropped, so the button doesn't
/// stay down.
func press(_ point: CGPoint, clickState: Int64 = 1) {
    Watch.ready()
    send(mouse(.leftMouseDown, point, clickState: clickState)); usleep(60_000)
    send(mouse(.leftMouseUp, point, clickState: clickState)); usleep(150_000)
    Watch.check()
}
func key(_ code: CGKeyCode, unicode: UInt16? = nil, flags: CGEventFlags = []) {
    Watch.ready(keys: true)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
        if var unit = unicode { event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit) }
        if !flags.isEmpty { event?.flags = flags }
        send(event); usleep(12_000)
    }
    Watch.check()
}
func scroll(_ lines: Int32) {
    Watch.ready()
    send(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0))
    Watch.check()
}
/// Runs `body` with the pointer, and puts the pointer back where it was.
func withPointer(_ body: () -> Void) {
    pointerBack = CGEvent(source: nil)?.location
    body()
    if let pointerBack { CGWarpMouseCursorPosition(pointerBack) }
    pointerBack = nil
}
/// Clicks at `point`, `count` times in a row (2 is a double-click), each press judged with the
/// pointer there.
func click(_ point: CGPoint, count: Int64 = 1) {
    bringForward()
    if let refused = onTop(point) { fail(refused) }
    withPointer {
        moveTo(point); usleep(120_000)
        for state in 1...count {
            if let refused = refusal(at: point) { fail(refused) }
            press(point, clickState: state)
        }
    }
}
func number(_ i: Int) -> Double {
    guard i < args.count, let value = Double(args[i]) else { fail("usage: a number is missing at argument \(i)", 2) }
    return value
}

switch args[2] {
case "at":
    let point = CGPoint(x: number(3), y: number(4))
    click(point)
    print("clicked", Int(point.x), Int(point.y))
case "dclick":
    let point = CGPoint(x: number(3), y: number(4))
    click(point, count: 2)
    print("double-clicked", Int(point.x), Int(point.y))
case "drag":
    let start = CGPoint(x: number(3), y: number(4)), delta = CGPoint(x: number(5), y: number(6))
    bringForward()
    if let refused = onTop(start) { fail(refused) }
    withPointer {
        moveTo(start); usleep(120_000)
        if let refused = refusal(at: start) { fail(refused) }
        Watch.ready()
        send(mouse(.leftMouseDown, start)); usleep(120_000)
        for step in 1...12 {
            let t = Double(step) / 12
            send(mouse(.leftMouseDragged, CGPoint(x: start.x + delta.x * t, y: start.y + delta.y * t))); usleep(25_000)
        }
        send(mouse(.leftMouseUp, CGPoint(x: start.x + delta.x, y: start.y + delta.y))); usleep(150_000)
        Watch.check()
    }
    print("dragged from", Int(start.x), Int(start.y), "by", Int(delta.x), Int(delta.y))
case "hover":
    let point = CGPoint(x: number(3), y: number(4))
    if let refused = onTop(point) { fail(refused) }
    moveTo(point)
    print("hovering", Int(point.x), Int(point.y))
case "type":
    for unit in args[3].utf16 { key(0, unicode: unit) }
    if args.dropFirst(4).contains("--return") { key(36) }
    print("typed", args[3].count, "characters")
case "key":
    guard let code = CGKeyCode(args[3]) else { fail("usage: tap <pid> key <keycode> [cmd]", 2) }
    let command = args.count > 4 && args[4] == "cmd"
    key(code, flags: command ? .maskCommand : [])
    print("pressed", code, command ? "with ⌘" : "")
case "move":
    guard let window = windows(titled: args[3]).first else { fail("not found: a window titled \(args[3])") }
    var origin = CGPoint(x: number(4), y: number(5)), size = CGSize(width: number(6), height: number(7))
    // Sized before and after the move: a window too tall for where it is gets cut short.
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!)
    print("moved to", frame(window).map { "\(Int($0.minX)) \(Int($0.minY)) \(Int($0.width)) \(Int($0.height))" } ?? "?")
case "frame":
    guard args.count > 4, let found = find(window: args[3], target: args[4], nth: 0, roles: visible), let f = frame(found) else {
        fail("not found")
    }
    print(attr(found, kAXRoleAttribute) as? String ?? "", Int(f.minX), Int(f.minY), Int(f.width), Int(f.height))
default:
    let scrollOnly = args[2] == "scrollto"
    let rest = scrollOnly ? Array(args[3...]) : Array(args[2...])
    guard rest.count >= 2 else { fail("usage: tap <pid> <window|*> <text> [nth]", 2) }
    let nth = rest.count > 2 ? Int(rest[2]) ?? 0 : 0
    guard let target = find(window: rest[0], target: rest[1], nth: nth, roles: scrollOnly ? visible : pressable),
          var f = frame(target) else { fail("not found: \(rest[1])") }
    print("target", attr(target, kAXRoleAttribute) as? String ?? "", text(target).prefix(60))
    guard let window = element(attr(target, kAXWindowAttribute)), let w = frame(window) else {
        fail("not found: the window \(rest[1]) is in")
    }
    func ancestors(_ e: AXUIElement) -> [AXUIElement] {
        var chain: [AXUIElement] = []
        var current = element(attr(e, kAXParentAttribute))
        while let c = current, chain.count < 60 { chain.append(c); current = element(attr(c, kAXParentAttribute)) }
        return chain
    }
    // What the element shows through: its window cut down to every scroll area it sits in.
    // A point just past a scroll area's edge is the panel around it, not the element.
    let shown = ancestors(target)
        .filter { attr($0, kAXRoleAttribute) as? String == "AXScrollArea" }
        .compactMap(frame)
        .reduce(w) { $0.intersection($1) }
    let inside = shown.insetBy(dx: 2, dy: 2)
    let middle = CGPoint(x: shown.midX, y: shown.midY)
    /// Whether a click at `point` reaches the element itself, not a bar over it: what
    /// accessibility finds there is the element or inside it. Where it finds only something
    /// around it (the notch's panel reads as one group), nothing else in the window's tree may
    /// cover that point, and that is looked at once more after the walk, right before the press.
    func reaches(_ point: CGPoint) -> Bool {
        guard frame(target)?.contains(point) == true, let found = hit(point)?.element else { return false }
        if CFEqual(found, target) || ancestors(found).contains(where: { CFEqual($0, target) }) { return true }
        let around = ancestors(target)
        guard around.contains(where: { CFEqual($0, found) }) else { return false }
        var covered = false
        func walk(_ e: AXUIElement, _ depth: Int) {
            guard !covered, depth < 46 else { return }
            if CFEqual(e, target) { return }
            if !around.contains(where: { CFEqual($0, e) }), visible.contains(attr(e, kAXRoleAttribute) as? String ?? ""),
               frame(e)?.contains(point) == true { covered = true; return }
            for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth + 1) }
        }
        walk(window, 0)
        return !covered && frame(target)?.contains(point) == true && hit(point).map { CFEqual($0.element, found) } == true
    }
    // The pointer goes onto the app once and stays there until the click: the notch takes the
    // pointer only while it is over it, and starts closing when it leaves.
    bringForward()
    var tries = 0, turns = 0
    withPointer {
        while true {
            let centre = CGPoint(x: f.midX, y: f.midY)
            if inside.contains(centre), onTop(centre) == nil {
                moveTo(centre); usleep(150_000)
                // Judged with the pointer on it, as the click will be, and last thing before it.
                if refusal(at: centre, in: window) == nil, reaches(centre) {
                    if turns > 0 { print("scrolled \(turns) times") }
                    if scrollOnly {
                        print("in view at", Int(centre.x), Int(centre.y))
                    } else {
                        press(centre)
                        print("clicked", Int(centre.x), Int(centre.y))
                    }
                    return
                }
            }
            tries += 1
            // Never a click on whatever else is there instead.
            guard tries <= 60 else { fail("refused: \(rest[1]) is still out of reach after \(turns) turns of the wheel") }
            guard let now = frame(target) else { fail("not found any more: \(rest[1])") }
            // It moved when the pointer came onto it (a row that grows on hover): after it.
            if now != f, inside.contains(CGPoint(x: now.midX, y: now.midY)) { f = now; continue }
            // Out of sight or under a bar: scrolled into view with the wheel, as a person would, over
            // the middle of what it scrolls in.
            if let refused = onTop(middle) { fail("\(refused) (to scroll)") }
            moveTo(middle); usleep(60_000)
            if let refused = refusal(at: middle, in: window) { fail("\(refused) (to scroll)") }
            // Below the middle: further down; above it (under the top bar, say): back up.
            scroll(f.midY > shown.midY ? -3 : 3); usleep(90_000)
            turns += 1
            guard let again = frame(target) else { fail("not found any more: \(rest[1])") }
            f = again
        }
    }
}
