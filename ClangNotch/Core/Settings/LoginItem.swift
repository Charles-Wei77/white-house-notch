import Foundation
import ServiceManagement

/// Wraps macOS login-item registration for the main app via SMAppService.
/// Source of truth is the system status, not UserDefaults: the switch shows what macOS does,
/// whether that was set here or in System Settings -> General -> Login Items.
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

    enum State {
        case unavailable, off, on
        /// Switched off in System Settings: macOS takes it from nobody but the user, there.
        case needsApproval

        /// Under the switch's name.
        var note: String {
            switch self {
            case .off, .on: ""
            case .unavailable: LoginItem.whereItWorks
            case .needsApproval: L("시스템 설정 -> 로그인 항목에서 허용해야 함", "Has to be allowed in System Settings -> Login Items", "要在「系统设置 -> 登录项」中允许")
            }
        }
    }

    static var state: State {
        guard mayAsk else { return .unavailable }
        return switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    static var isEnabled: Bool { state == .on }

    /// What came of it, which isn't always what was asked.
    static func setEnabled(_ enabled: Bool) -> State {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            debugLog("LoginItem toggle failed: \(error)")
        }
        let now = state
        if enabled && now == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
        return now
    }
}
