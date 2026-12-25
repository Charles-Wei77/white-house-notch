import Foundation

/// The one way the app changes an agent's own settings (`~/.claude/settings.json`,
/// `~/.codex/hooks.json`, `~/.gemini/config/hooks.json`). They hold the user's permissions and
/// hooks, and the agents write them too, so:
/// - a part that isn't the shape ours goes into stops the change: the file is left as it is;
/// - the file is read again right before it is replaced: one saved in between is the one changed;
/// - the first original is kept beside it, readable by the user alone (it can hold keys), and a
///   dotfiles link stays a link.
enum AgentSettingsFile {
    struct Refused: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    /// Runs `change` on the file's settings (none for a file that isn't there) and writes them
    /// back when it changed something. `change` may run again, on newer settings.
    /// `removesEmpty`: with nothing left in it, the file goes instead of staying as `{}`.
    static func update(_ file: URL, backup: String, removesEmpty: Bool = false,
                       _ change: (inout [String: Any]) throws -> Void) throws {
        let kept = file.appendingPathExtension(backup)
        // Those kept before 2026-12-25 could be read by every account on the Mac. All of this file's:
        // the change some are from isn't made any more.
        let folder = file.deletingLastPathComponent()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(file.lastPathComponent + ".clangnotch-") {
            let copy = folder.appendingPathComponent(name).path
            if let mode = try? FileManager.default.attributesOfItem(atPath: copy)[.posixPermissions] as? Int, mode != 0o600 {
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy)
            }
        }
        for _ in 0..<3 {
            let existing = try contents(of: file)
            var settings: [String: Any] = [:]
            if let existing, !existing.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                    throw Refused("\(file.lastPathComponent) is not a JSON object")
                }
                settings = parsed
            }
            let before = NSDictionary(dictionary: settings)
            try change(&settings)
            guard !before.isEqual(to: settings) else { return }

            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let existing, !FileManager.default.fileExists(atPath: kept.path),
               !FileManager.default.createFile(atPath: kept.path, contents: existing, attributes: [.posixPermissions: 0o600]) {
                throw Refused("no copy of \(file.lastPathComponent) could be kept")
            }
            guard try contents(of: file) == existing else { continue }
            if settings.isEmpty, removesEmpty {
                if existing != nil { try FileManager.default.removeItem(at: file) }
            } else {
                try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
            }
            return
        }
        throw Refused("\(file.lastPathComponent) kept changing")
    }

    private static func contents(of file: URL) throws -> Data? {
        FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
    }

    /// `settings["hooks"]`, empty when it isn't there.
    static func hooks(in settings: [String: Any]) throws -> [String: Any] {
        guard let value = settings["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any] else { throw Refused("\"hooks\" is not an object") }
        return hooks
    }

    /// One event's groups, empty when it has none.
    static func groups(_ event: String, in hooks: [String: Any]) throws -> [[String: Any]] {
        guard let value = hooks[event] else { return [] }
        guard let groups = value as? [[String: Any]] else { throw Refused("\"\(event)\" is not a list of hook groups") }
        return groups
    }
}
