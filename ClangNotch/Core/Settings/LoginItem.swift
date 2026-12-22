import Foundation
import ServiceManagement

/// Wraps macOS login-item registration for the main app via SMAppService.
/// Source of truth is the system status, not UserDefaults, so the toggle stays
/// in sync even if the user changes it from System Settings > General > Login Items.
///
/// macOS keeps one record per bundle identifier and moves it to whichever copy asks about it, if
/// only for its status ("updating item … URL" in backgroundtaskmanagementd's log, 2026-12-21). A
/// build under test, opened on a settings page, had become the login item that way; it was deleted
/// since, and after a restart no notch came for a day. So only a copy in an Applications folder
/// asks, and that one does at every launch, which brings the record back to it.
enum LoginItem {
    /// This copy may ask the system about what it has registered: the login item, the energy helper.
    static let mayAsk: Bool = {
        let here = Bundle.main.bundleURL.standardizedFileURL.path
        return FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .contains { here.hasPrefix($0.standardizedFileURL.path + "/") }
    }()

    static var whereItWorks: String {
        L("앱을 「응용 프로그램」 폴더에 넣어야 쓸 수 있음", "Works once the app is in the Applications folder", "把应用放进「应用程序」文件夹后才能用")
    }

    static var isEnabled: Bool {
        mayAsk && SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            debugLog("LoginItem toggle failed: \(error)")
        }
    }
}
