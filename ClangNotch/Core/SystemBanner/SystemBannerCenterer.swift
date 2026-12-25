import AppKit
import ApplicationServices
import Combine

/// "볼륨, 밝기 표시 바꾸기": takes over macOS system banners the moment they appear.
/// Volume and brightness banners go off screen and ClangNotch's own 조절창
/// (`SystemControlOSD`) shows instead; every other banner (AirPods, …) moves from the
/// top-right corner to the horizontal center of its screen, just below the menu bar.
///
/// On macOS 27 these banners are windows of MenuBarAgent. Volume changes that skip
/// the keyboard (an AirPods Max crown) can't be caught with a key tap, so the window
/// itself is moved through Accessibility the moment it is created. Needs
/// Accessibility permission.
///
/// Since macOS 27.2 the move is ignored (the banner window can't be moved from outside); what
/// still works there is noticing the window, which is how a change made without a key shows
/// the 조절창. The keys themselves are handled by `SystemControlOSD`, so no banner appears.
@MainActor
final class SystemBannerCenterer {
    static let shared = SystemBannerCenterer()

    nonisolated private static let agentBundleID = "com.apple.MenuBarAgent"
    private static let volumeBannerID = "volume-system-banner"
    private static let brightnessBannerID = "display-brightness-system-banner"

    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var launches: AnyCancellable?
    private var retry: Task<Void, Never>?

    private init() {}

    func syncWithSettings() {
        if AppSettings.shared.centerSystemBanners { start() } else { stop() }
    }

    func start() {
        SystemControlOSD.shared.start()
        if launches == nil {
            // MenuBarAgent is KeepAlive; after a restart the old observer is dead. It has no Dock icon,
            // and `didLaunchApplicationNotification` never comes for such an app (tried, 2026-12-24).
            launches = NSWorkspace.shared.publisher(for: \.runningApplications).dropFirst().sink { _ in
                Task { @MainActor in SystemBannerCenterer.shared.attach() }
            }
        }
        attach()
    }

    func stop() {
        launches = nil
        retry?.cancel()
        detach()
        SystemControlOSD.shared.stop()
    }

    /// Just started, the agent doesn't answer yet (-25204, for some 50 ms with a stand-in for it): asked
    /// again for a few seconds, or its banners would go unseen until the next start.
    private func attach(tries: Int = 20) {
        retry?.cancel()
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Self.agentBundleID).first,
              agent.processIdentifier != observedPID
        else { return }
        detach()

        let pid = agent.processIdentifier
        var newObserver: AXObserver?
        let created = AXObserverCreate(pid, { _, window, _, _ in
            // The run loop source is on the main run loop.
            MainActor.assumeIsolated { SystemBannerCenterer.takeOver(window) }
        }, &newObserver)
        guard created == .success, let newObserver else {
            debugLog("[SystemBanner] AXObserverCreate failed: \(created.rawValue)")
            return
        }
        let added = AXObserverAddNotification(newObserver, AXUIElementCreateApplication(pid), kAXWindowCreatedNotification as CFString, nil)
        guard added == .success else {
            debugLog("[SystemBanner] MenuBarAgent pid \(pid) can't be watched yet: \(added.rawValue), \(tries) tries left")
            guard tries > 0 else { return }
            retry = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { self?.attach(tries: tries - 1) }
            }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        observedPID = pid
        debugLog("[SystemBanner] watching MenuBarAgent pid \(pid)")
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = nil
    }

    private static func takeOver(_ window: AXUIElement) {
        // MenuBarAgent's menu bar windows are dialogs; banners are not. Banners carry an
        // AXIdentifier; the icon being ⌘-dragged in the menu bar is an unnamed window, and
        // centering it broke rearranging menu bar icons (2026-11-03).
        guard (attribute(window, kAXSubroleAttribute) as? String) != kAXDialogSubrole as String,
              let identifier = attribute(window, "AXIdentifier") as? String, !identifier.isEmpty,
              let frame = frame(of: window)
        else { return }

        // AX frames have a top-left origin on the primary screen; NSScreen is bottom-left.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: frame.midX, y: primaryTop - frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mid) }) ?? NSScreen.main else { return }

        switch identifier {
        case volumeBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showVolume(on: screen)
        case brightnessBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showBrightness(on: screen)
        default:
            // Only x changes: MenuBarAgent already places the banner just below the
            // menu bar, and moving it higher puts it behind the physical notch.
            move(window, to: CGPoint(x: screen.frame.midX - frame.width / 2, y: frame.minY))
        }
    }

    private static func move(_ window: AXUIElement, to point: CGPoint) {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}
