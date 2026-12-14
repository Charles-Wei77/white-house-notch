import AppKit
import SwiftUI

/// The brief's window: one at a time, brought forward if already open, its frame kept
/// between launches. ⌘W closes it even though the app has no menu bar of its own.
private final class BriefWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        if flags == .command, event.charactersIgnoringModifiers == "m" {
            performMiniaturize(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// While the page moves (a card opening, a scroll), the window's regions are worked out once
    /// it has stopped, not on every frame. SwiftUI marks them stale each frame a hover area or
    /// tooltip moves, and AppKit then measured the title bar's drag margins over the whole page
    /// and set the cursor again; with the pointer's colours changed in Accessibility, each set
    /// draws the cursor image anew. The two were half of every frame while a cabinet card opened
    /// (2026-12-10). `_updateStructuralRegionsOnNextDisplayCycle` is AppKit's own, unpublished;
    /// if it goes away this is simply never called.
    /// When the regions went stale; nil while they are up to date.
    private var regionsStaleSince: CFTimeInterval?
    private var regionsTimer: Timer?

    @objc(_updateStructuralRegionsOnNextDisplayCycle)
    private func regionsChanged() {
        let now = CACurrentMediaTime()
        let since = regionsStaleSince ?? now
        regionsStaleSince = since
        regionsTimer?.invalidate()
        // Once still for 0.1 s; and every 0.3 s while something never stops (a pulsing status dot).
        let wait = min(0.1, max(0, since + 0.3 - now))
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRegions() }
        }
        // Common modes: also while a scroller or the window is being dragged, as AppKit's own
        // display cycle runs then.
        RunLoop.main.add(timer, forMode: .common)
        regionsTimer = timer
    }

    private func updateRegions() {
        guard regionsStaleSince != nil else { return }
        regionsStaleSince = nil
        let selector = Selector(("_updateStructuralRegionsOnNextDisplayCycle"))
        guard let method = class_getInstanceMethod(NSWindow.self, selector) else { return }
        typealias Update = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(method), to: Update.self)(self, selector)
    }

    override func close() {
        regionsTimer?.invalidate()
        regionsTimer = nil
        regionsStaleSince = nil
        super.close()
    }
}

@MainActor
final class PresidentsBriefWindowController: NSObject, NSWindowDelegate {
    static let shared = PresidentsBriefWindowController()

    /// Kept once made: closing only hides it, and opening it again is quicker than making one.
    private var window: NSWindow?
    private var model: PresidentsBriefModel?
    /// Closed, to open again as a new window would: at the top, nothing left open or typed.
    private var closed = false

    static let defaultSize = NSSize(width: 1180, height: 820)
    static let minimumSize = NSSize(width: 900, height: 640)

    var isOpen: Bool { window != nil && !closed }
    /// The cabinet as the open window shows it (`--motion-bench`).
    var cabinet: [BriefCabinetCard] { model?.snapshot.cabinet ?? [] }

    func show() {
        if let window, let model {
            if closed {
                closed = false
                model.start()
                // The page as it is now before the window shows, not as it was closed.
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if window.isMiniaturized { window.deminiaturize(nil) }
            bringForward(window)
            return
        }
        let (window, model) = make()
        bringForward(window)
        #if DEBUG
        BriefClickCheck.runIfAsked(window: window, model: model)
        #endif
    }

    /// Makes the window ahead of its first opening and leaves it as a closed one is, hidden and
    /// following nothing, so the first click finds it kept like every later one. Building the
    /// page was 0.3 s of that click (2026-12-13). Called at launch, once the ledger is read.
    func prepare() {
        guard window == nil else { return }
        let (window, model) = make()
        model.stop()
        closed = true
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func make() -> (NSWindow, PresidentsBriefModel) {
        let model = PresidentsBriefModel()
        let host = NSHostingController(rootView: PresidentsBriefView(model: model))
        // The window keeps its own size; the view fills it.
        host.sizingOptions = []

        let window = BriefWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "白宫 · 总统每日简报"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // An empty unified toolbar gives the 52pt title bar, so the traffic lights sit in the
        // masthead's top strip like any modern Mac app's.
        let toolbar = NSToolbar(identifier: "WhiteHouseBrief")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.minSize = Self.minimumSize
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0x0d / 255, green: 0x1a / 255, blue: 0x2e / 255, alpha: 1)
                : NSColor(srgbRed: 0xf6 / 255, green: 0xf1 / 255, blue: 0xe6 / 255, alpha: 1)
        }
        #if DEBUG
        // `--white-house-dark` / `--white-house-light`: look at one appearance whatever the system's.
        if CommandLine.arguments.contains("--white-house-dark") { window.appearance = NSAppearance(named: .darkAqua) }
        if CommandLine.arguments.contains("--white-house-light") { window.appearance = NSAppearance(named: .aqua) }
        #endif
        window.setContentSize(Self.defaultSize)
        window.center()
        var tall: CGFloat?
        #if DEBUG
        // `--white-house-height 1600`: a window that tall, to look at what is below the fold.
        // It doesn't take over the saved frame, which the installed app shares.
        if let index = CommandLine.arguments.firstIndex(of: "--white-house-height"), index + 1 < CommandLine.arguments.count {
            tall = Double(CommandLine.arguments[index + 1]).map { CGFloat($0) }
        }
        #endif
        if DemoMode.isActive {
            // A `--demo` copy's window is for a recording: one size, centred, and the saved
            // frame, which the installed app shares, neither read nor written.
            window.setContentSize(CGSize(width: 1400, height: 900))
            window.center()
        } else if let tall {
            window.setContentSize(CGSize(width: Self.defaultSize.width, height: tall))
        } else {
            // Restores the frame the window had last time, if there is one.
            window.setFrameAutosaveName("WhiteHouseBriefWindow")
            if window.frame.width < Self.minimumSize.width || window.frame.height < Self.minimumSize.height {
                window.setContentSize(Self.defaultSize)
                window.center()
            }
        }
        // The page goes in once the window has its frame: it is laid out once, at the size it
        // shows at, not first at another and then again.
        host.view.frame = NSRect(origin: .zero, size: window.contentView?.bounds.size ?? Self.defaultSize)
        window.contentViewController = host

        self.window = window
        self.model = model
        return (window, model)
    }

    /// An accessory app's activation can be turned down while another app is in use; the
    /// window still comes to the front, and takes key once the app is active.
    private func bringForward(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // No button starts out focused: with keyboard navigation on, the first 已阅 wore a focus
        // ring from the moment the brief opened. Tab still starts from the top.
        window.makeFirstResponder(nil)
    }

    func close() {
        window?.performClose(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        // Its page follows nothing while it is closed, and goes back to how a new window starts.
        model?.stop()
        NotificationCenter.default.post(name: .briefClosed, object: nil)
        closed = true
    }
}

extension Notification.Name {
    /// The brief window closed, to open again later as it was made.
    static let briefClosed = Notification.Name("briefClosed")
}

extension View {
    /// What this view keeps goes back to how a new window starts it when the brief closes, for
    /// the next opening: nothing open, picked, typed or hovered.
    func onBriefClosed(_ reset: @escaping () -> Void) -> some View {
        onReceive(NotificationCenter.default.publisher(for: .briefClosed)) { _ in reset() }
    }
}
