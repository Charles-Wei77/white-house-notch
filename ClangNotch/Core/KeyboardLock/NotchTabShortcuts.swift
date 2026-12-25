import AppKit
import Carbon.HIToolbox

extension Notification.Name {
    /// userInfo["index"]: Int — position in the visible tab strip.
    static let notchSelectTab = Notification.Name("notchSelectTab")
    /// Esc, taken while the notch shows something to close (`NotchTabShortcuts.setEscapeActive`).
    static let notchEscape = Notification.Name("notchEscape")
}

/// ⌘1–⌘7 switch tabs while the notch is open, and Esc closes what the notch shows while it is
/// open, a dropdown is under the cursor, or a notch field has the keyboard. The panel doesn't
/// become key, so the keystrokes are taken from a CGEvent tap instead — one that exists only
/// while one of those holds. Otherwise: no tap, nothing intercepted, Esc reaches the app in front.
///
/// One press of Esc is one step, however long it is held. Held for a quarter of a second it began
/// to repeat: one card after another closed, and what came after the last went to the app in
/// front, where Esc can stop an agent at work (2026-12-24).
///
/// A tap is handed no key at all while a password field has the keyboard (secure input), and an
/// app can keep that for hours from a background window: Chrome did, on a sign-in page left open,
/// and Esc did nothing on a dropdown (2026-12-13). For as long as that lasts, and only while the
/// tap would be there, the same keys are read from the keyboard's state instead. Read, not
/// taken: the key reaches the app in front as well, as it did before with the tap blind. Nothing
/// else worked: a hot key for plain Esc registers and never fires, and a panel made key for it
/// lost the keyboard by itself and did not give it back to the app in front.
@MainActor
final class NotchTabShortcuts {
    static let shared = NotchTabShortcuts()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tabsActive = false
    private var escapeActive = false
    /// The tap took a press of Esc that isn't let go yet.
    private var escapeHeld = false

    private init() {}

    /// ⌘1–⌘7: called by the notch view as its state changes (open only).
    func setActive(_ active: Bool) {
        tabsActive = active
        refreshTap()
    }

    /// Esc: called by the notch view as it starts or stops showing something Esc closes.
    func setEscapeActive(_ active: Bool) {
        escapeActive = active
        refreshTap()
    }

    private func refreshTap() {
        if tabsActive || escapeActive {
            startStateWatch()
            guard eventTap == nil, AXIsProcessTrusted() else { return }
            _ = startTap()
        } else if !escapeHeld {
            stopTap()
            stateWatch?.invalidate()
            stateWatch = nil
        }
    }

    // MARK: - While the tap is blind

    private var stateWatch: Timer?
    /// The keys found down at the last look, so one press counts once.
    private var keysDown: Set<Int64> = []
    /// `NotchPanel.isComposing` at the last look: this Esc has reached the field already.
    private var wasComposing = false

    /// A look every 15 ms while the tap would be there (a quick press of Esc is down for 40 ms or
    /// so); each one ends at once unless secure input is on.
    private func startStateWatch() {
        guard stateWatch == nil else { return }
        // A key held from before is not a press.
        keysDown = IsSecureEventInputEnabled() ? Self.watchedKeys.filter(Self.isDown) : []
        let timer = Timer(timeInterval: 0.015, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookAtKeys() }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        stateWatch = timer
    }

    private static let watchedKeys = Set(digitKeyCodes.keys).union([Int64(kVK_Escape)])
    private static func isDown(_ key: Int64) -> Bool {
        CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))
    }

    private func lookAtKeys() {
        guard IsSecureEventInputEnabled() else {
            keysDown = []
            wasComposing = false
            return
        }
        let down = Self.watchedKeys.filter(Self.isDown)
        let pressed = down.subtracting(keysDown)
        keysDown = down
        let composing = wasComposing
        wasComposing = NotchPanel.isComposing
        guard !pressed.isEmpty else { return }
        let modifiers = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        if escapeActive, modifiers.isEmpty, pressed.contains(Int64(kVK_Escape)) {
            guard !composing else { return }
            NotificationCenter.default.post(name: .notchEscape, object: nil)
        } else if tabsActive, modifiers == .maskCommand,
                  let index = pressed.compactMap({ Self.digitKeyCodes[$0] }).min() {
            NotificationCenter.default.post(name: .notchSelectTab, object: nil, userInfo: ["index": index])
        }
    }

    private static let digitKeyCodes: [Int64: Int] = [
        Int64(kVK_ANSI_1): 0, Int64(kVK_ANSI_2): 1, Int64(kVK_ANSI_3): 2, Int64(kVK_ANSI_4): 3,
        Int64(kVK_ANSI_5): 4, Int64(kVK_ANSI_6): 5, Int64(kVK_ANSI_7): 6
    ]

    private func startTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue | 1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                // Synchronous and allocation-free, like KeyboardLockManager's tap.
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let shortcuts = Unmanaged<NotchTabShortcuts>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = shortcuts.eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                // Caps lock / fn / keypad bits ignored.
                let modifiers = event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
                // Plain Esc only; ⌘Esc, ⌥Esc etc. pass through, and one that drops a pinyin syllable.
                // A press is taken or left whole: what it repeats, and its release, go where it went.
                if event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape) {
                    if type == .keyDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                        shortcuts.escapeHeld = shortcuts.escapeActive && modifiers.isEmpty
                            && !MainActor.assumeIsolated { NotchPanel.isComposing }
                        if shortcuts.escapeHeld {
                            DispatchQueue.main.async {
                                NotificationCenter.default.post(name: .notchEscape, object: nil)
                            }
                        }
                    }
                    guard shortcuts.escapeHeld else { return Unmanaged.passUnretained(event) }
                    if type == .keyUp {
                        shortcuts.escapeHeld = false
                        DispatchQueue.main.async { shortcuts.refreshTap() }
                    }
                    return nil
                }
                guard type == .keyDown else { return Unmanaged.passUnretained(event) }
                // Exactly ⌘; ⌘⇧1, ⌃⌘1 etc. pass through.
                guard shortcuts.tabsActive, modifiers == .maskCommand,
                      let index = NotchTabShortcuts.digitKeyCodes[event.getIntegerValueField(.keyboardEventKeycode)]
                else { return Unmanaged.passUnretained(event) }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .notchSelectTab, object: nil, userInfo: ["index": index])
                }
                return nil
            },
            userInfo: refcon
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopTap() {
        if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source = runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        eventTap = nil
        runLoopSource = nil
    }
}
