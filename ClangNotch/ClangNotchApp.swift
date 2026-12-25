import SwiftUI

@main
struct ClangNotchApp: App {
    @NSApplicationDelegateAdaptor(ClangNotchAppDelegate.self) var appDelegate

    // Everything lives in the notch panel and the menu bar item; the settings window is
    // `ClangNotchAppDelegate.showSettingsWindow`. The menu this scene makes is never on show, but
    // its keys work wherever the app has the keyboard, a line typed in the notch included: ⌘, opens
    // the app's own settings, and there is no ⌘Q, which ended the notch.
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button(L("설정…", "Settings…", "设置…")) { appDelegate.showSettingsWindow() }
                        .keyboardShortcut(",")
                }
                CommandGroup(replacing: .appTermination) {}
            }
    }
}
