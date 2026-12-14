import AppKit
import SwiftUI

final class ClangNotchAppDelegate: NSObject, NSApplicationDelegate {
    /// This delegate. `NSApp.delegate` is SwiftUI's own object (it only forwards selectors to
    /// this one), so `NSApp.delegate as? ClangNotchAppDelegate` is always nil.
    nonisolated(unsafe) static private(set) weak var shared: ClangNotchAppDelegate?

    private var settingsWindow: NSWindow?
    private var settingsToolbar: SettingsToolbarController?
    private var settingsNavigator: SettingsNavigator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Read before anything below writes a setting (`WhatsNew.showIfUpdated`), in release
        // builds too: `debugLog` doesn't evaluate its message there.
        let hadSettings = WhatsNew.hadSettingsAtLaunch
        debugLog("[WhatsNew] settings from an earlier run: \(hadSettings)")
        NSApp.setActivationPolicy(.accessory)

        #if DEBUG
        // `--bill-samples`: only the notch's bill in each of its states (`BillSamples`), to look at.
        if MainActor.assumeIsolated({ BillSamples.showIfAsked() }) { return }
        #endif

        // ssh started this copy to ask the user something (`SSHHost`): it answers and exits.
        if SSHAskpass.runIfRequested() { return }

        // Recording mode: only the notch and the scripted sessions. No hook receiver
        // (the real instance owns port 4318), no update checks.
        if DemoMode.isActive {
            Task { @MainActor in
                UICoordinator.shared.setupUI()
                DemoDriver.shared.start()
                MotionRecord.start()
            }
            return
        }

        #if !DEBUG
        // Another ClangNotch already running: the newer of the two stays (`SingleInstance`).
        // A `--motion-bench` copy runs beside the installed one and quits by itself.
        if !MainActor.assumeIsolated({ MotionBench.isActive }),
           MainActor.assumeIsolated({ SingleInstance.thisCopyShouldQuit() }) {
            NSApp.terminate(nil)
            return
        }
        #endif

        // Before the first scan lists anything: a shutdown since the last launch clears the list.
        if Overnight.recordsHere { SessionRetention.noteBoot() }

        Task { @MainActor in
            UICoordinator.shared.setupUI()
            MotionBench.start()
        }

        // A `--motion-bench` copy beside the installed one reads what it reads and leaves the
        // rest to it: the hook port, the remote mirrors, the system's sounds and volume, update
        // notes (settings both write).
        let benchCopy = MainActor.assumeIsolated { MotionBench.isActive }
        if !benchCopy { RunningMark.set() }

        Task { @MainActor in
            if !benchCopy { HookReceiver.shared.start() }
            // White House: agent-autoloop's open cards are the 待签法案.
            AutoloopManager.shared.start()
            #if DEBUG
            AutoloopManager.shared.selfTestIfAsked()
            #endif
            // What the sessions have handed to Codex and Gemini, under each of them.
            HandoffManager.shared.start()
            // 夜里处理的事项: when the user was away, for the brief to list what happened.
            Overnight.shared.start()
            PresidentsBriefModel.preloadLedger()
        }
        if benchCopy { return }

        Task { @MainActor in
            AppSettings.shared.migrateRemoteSwitches()
            RemoteClaudeManager.shared.apply()
            RemoteCodexManager.shared.apply()
        }

        // `--settings agents`: the settings window on that page at launch, to look at a page
        // without clicking through to it.
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--settings"), index + 1 < arguments.count,
           let page = SettingsPage(rawValue: arguments[index + 1]) {
            Task { @MainActor in self.showSettingsWindow(page: page) }
        }

        // `--white-house`: the President's Daily Brief window at launch, to look at it.
        if arguments.contains("--white-house") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                PresidentsBriefWindowController.shared.show()
            }
        }

        Task { @MainActor in
            SystemBannerCenterer.shared.syncWithSettings()
            // 모니터 소리 줄이기 also runs with 볼륨, 밝기 표시 바꾸기 off.
            SoftwareVolume.shared.syncWithSettings()
            TypingSounds.shared.syncWithSettings()
            // Starts following the Accessibility setting, which the key taps above wait on.
            KeyboardLockManager.shared.refreshPermissionStatus()
            UpdateChecker.shared.syncWithSettings()
            // The first launch after an update: its release notes, once.
            WhatsNew.shared.showIfUpdated()
        }
        #if DEBUG
        if arguments.contains("--update-preview") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))   // after the real check has settled
                if let notes = await WhatsNew.notes(for: UpdateChecker.currentVersion) {
                    UpdateChecker.shared.preview(notes: notes, ready: arguments.contains("ready"))
                }
            }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        RunningMark.clear()
        MainActor.assumeIsolated {
            // 撤案 still inside its undo window: resolve them before going.
            AutoloopManager.shared.commitWithdrawalsBeforeQuit()
            RemoteClaudeManager.shared.stopAll()
            RemoteCodexManager.shared.stopAll()
            HookReceiver.shared.stop()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc func showSettingsWindow() {
        if let existingWindow = settingsWindow, existingWindow.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            existingWindow.makeKeyAndOrderFront(nil)
            return
        }

        let (settingsView, toolbarController, navigator) = MainActor.assumeIsolated {
            let navigator = SettingsNavigator()
            return (AgentSettingsView(navigator: navigator), SettingsToolbarController(navigator: navigator), navigator)
        }
        settingsNavigator = navigator

        let hostingController = NSHostingController(rootView: settingsView)
        // The window is sized below. Left to size it, the controller added the toolbar's 52pt
        // to the fixed 600pt view, and the view (drawn up under the toolbar) left that strip
        // empty at the bottom.
        hostingController.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 300),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // The sidebar runs up under the title bar; the unified toolbar makes that bar 52pt
        // tall so the traffic lights line up with the back/forward control and the title.
        // Set before the content: added after, the window sizes itself 66pt too tall.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = toolbarController.toolbar
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.contentViewController = hostingController
        window.title = L("ClangNotch 설정", "ClangNotch Settings", "ClangNotch 设置")
        // New key: the old one restores the tab-style window's 600×560 frame.
        window.setFrameAutosaveName("SettingsWindowSidebar")
        // The saved frame can be from a build that sized the window wrong, so the size is set
        // here. The view runs under the toolbar (full-size content) and fills the frame:
        // setContentSize put the toolbar's 52pt on top and left that strip empty at the bottom
        // (measured 780×652, 2026-11-11).
        window.setFrame(NSRect(x: 0, y: 0, width: 780, height: 600), display: false)
        window.center()
        window.isReleasedWhenClosed = false

        settingsWindow = window
        // The toolbar holds its delegate weakly.
        settingsToolbar = toolbarController
        // A closed window kept its whole SwiftUI view tree alive, still following every
        // manager it observes, until the next open replaced it.
        var closeObserver: NSObjectProtocol?
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            window?.contentViewController = nil
            if self?.settingsWindow === window {
                self?.settingsWindow = nil
                self?.settingsToolbar = nil
                self?.settingsNavigator = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The settings window, on `page`.
    @MainActor
    func showSettingsWindow(page: SettingsPage) {
        showSettingsWindow()
        settingsNavigator?.open(page)
    }
}
