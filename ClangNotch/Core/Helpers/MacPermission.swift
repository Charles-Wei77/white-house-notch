import Foundation

/// What macOS calls the permission to drive other apps and to catch keys, and so what the user looks
/// for in System Settings. macOS 27 renamed it, and in Chinese the page it is on.
enum MacPermission {
    private static let renamed = if #available(macOS 27, *) { true } else { false }

    static var control: String {
        renamed ? L("기기 제어 및 데이터 접근", "Device Control and Data Access", "设备控制和数据访问")
            : L("손쉬운 사용", "Accessibility", "辅助功能")
    }

    /// Where it is switched on.
    static var path: String {
        [L("시스템 설정", "System Settings", "系统设置"),
         L("개인정보 보호 및 보안", "Privacy & Security", renamed ? "隐私与安全" : "隐私与安全性"), control].joined(separator: " -> ")
    }
}
