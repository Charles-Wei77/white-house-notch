import Foundation
import Security

/// Strings in the login keychain under this app's bundle id, one account per key.
///
/// ⚠️ `load` never on the app's main actor (`SSHAskpass`, which calls it, is a process of its own).
/// Whenever the app's signature changes (every version of the downloadable package, a build of
/// one's own without a developer team), macOS puts up an approval dialog and `SecItemCopyMatching`
/// blocks until the user answers — and the notch panel sits above that dialog, so it can be
/// invisible. Measured twice: the whole app froze (notch stopped hiding for Mission Control, timers
/// never firing) with no crash and no log. `sample <pid>` is the fastest way to spot it.
enum KeychainHelper {
    private static let service = Bundle.main.bundleIdentifier ?? "com.charles.whitehousenotch"

    private static func query(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: key]
    }

    /// Replaces rather than updates: an item another build of this app wrote stays that build's to
    /// read however often it is updated; deleting it and adding a new one asks for nothing.
    @discardableResult
    static func save(key: String, value: String) -> Bool {
        delete(key: key)
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load(key: String) -> String? {
        var item = query(key)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(item as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func delete(key: String) -> Bool {
        let status = SecItemDelete(query(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Asked without the contents, which an item another build wrote gives only after that dialog:
    /// the renewal of Claude's sign-in asks this before it writes the new one back for Claude Code.
    static func exists(key: String) -> Bool {
        SecItemCopyMatching(query(key) as CFDictionary, nil) == errSecSuccess
    }
}
