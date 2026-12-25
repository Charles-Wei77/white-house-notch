import AppKit
import SwiftUI

/// The borderless, see-through window the notch is drawn in. It is far larger than the
/// visible notch; `UICoordinator` lets clicks through everywhere outside
/// `notchInteractiveSize` / `notchInteractiveShape`.
final class NotchPanel: NSPanel {
    var notchInteractiveSize = CGSize(width: 250, height: 40)
    var notchInteractiveShape: NotchShape?

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        // ⌘H in the brief or the settings, and 隐藏其他 in another app, leave the notch.
        canHide = false
        appearance = NSAppearance(named: .darkAqua)
        // Its hover texts too: another app is in front whenever the notch is used.
        allowsToolTipsWhenApplicationIsInactive = true
        // Above the menu bar, so the notch can cover it.
        level = .mainMenu + 3
        // On every Space and fixed in place while Spaces slide. Not on full-screen Spaces:
        // the notch hides there anyway (`UICoordinator.applyFullScreenVisibility`).
        // `NotchOverlaySpace` then takes it out of the desktop Spaces for Stage Manager.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    func setContent<Content: View>(@ViewBuilder content: () -> Content) {
        let hosting = NSHostingView(rootView: content())
        hosting.autoresizingMask = [.width, .height]
        let container = NSView(frame: frame)
        // The open panel's outline opens and closes in Core Animation around the SwiftUI view.
        NotchShell.shared.install(in: container, hosting: hosting)
        // Top centre, behind the notch: a window screenshot crops to what the window draws, and
        // in the bottom-left corner it stretched the shot to that corner, the notch pushed to
        // one side (user, 2026-11-12).
        let keepalive = StageSwitchKeepalive(frame: NSRect(x: container.bounds.midX, y: container.bounds.maxY - 1,
                                                          width: 1, height: 1))
        keepalive.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        container.addSubview(keepalive)
        contentView = container
    }

    /// On while a 待签法案 with a 批示 field, an answerable next-step box with its 回复… field,
    /// or 搜索会话's field is on screen. Only a click into a text field then makes the panel key (`sendEvent`),
    /// without activating the app, so typing reaches the field; every other click still goes
    /// through as before.
    @MainActor static var acceptsTextInput = false {
        didSet {
            guard !acceptsTextInput, oldValue else { return }
            giveKeyboardBack()
        }
    }

    /// The keyboard back to the app in front once a 批示 or 回复… field is done with it. A panel
    /// that doesn't activate the app still makes it active while it has the keyboard, and the app
    /// in front, active all along, gets the keyboard back only when this one lets go: asking that
    /// app to activate did nothing. With this app in front itself (the brief open), its own
    /// window takes the keyboard instead.
    @MainActor static func giveKeyboardBack() {
        for panel in NSApp.windows.compactMap({ $0 as? NotchPanel }) where panel.isKeyWindow {
            panel.makeFirstResponder(nil)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                NSApp.windows.first { !($0 is NotchPanel) && $0.isVisible && $0.canBecomeKey }?.makeKey()
            } else {
                NSApp.deactivate()
            }
        }
    }

    /// A syllable is still being spelled in one of its fields (pinyin's raw letters, a hangul block):
    /// Esc is then the input method's, to drop it.
    @MainActor static var isComposing: Bool {
        NSApp.keyWindow is NotchPanel && NSApp.isComposing
    }

    /// The keyboard to the notch for a field that opens ready for typing (搜索会话), without a
    /// click into it.
    @MainActor static func takeKeyboard() {
        guard acceptsTextInput else { return }
        NSApp.windows.compactMap { $0 as? NotchPanel }.first { $0.isVisible && !$0.isKeyWindow }?.makeKey()
    }

    override var canBecomeKey: Bool { MainActor.assumeIsolated { Self.acceptsTextInput } }
    override var canBecomeMain: Bool { false }

    /// A click into a text field makes the panel key, as `becomesKeyOnlyIfNeeded` says a click
    /// on a view that needs it does. With another app in front, a real click left the field
    /// editing in a panel that wasn't key: no caret, and the typing went to that app. A click the
    /// app posts to itself does make the panel key, so only a real one shows it
    /// (`tools/tap.swift`). A click on a button needs no key panel and leaves the keyboard where
    /// it is.
    override func sendEvent(_ event: NSEvent) {
        var wantsKey = false
        if event.type == .leftMouseDown, !isKeyWindow, canBecomeKey,
           let content = contentView, let frame = content.superview {
            wantsKey = content.hitTest(frame.convert(event.locationInWindow, from: nil))?.needsPanelToBecomeKey == true
        }
        super.sendEvent(event)
        if wantsKey, !isKeyWindow { makeKey() }
    }
}

extension NSApplication {
    /// A syllable is still being spelled in the field that has the keyboard. The field's text
    /// doesn't hold it yet, so a click on 发送 leaves the line alone until the word is picked: sent
    /// at once it went without that word, and the next press sent its start again (2026-12-25).
    var isComposing: Bool { (keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true }
}
