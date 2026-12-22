import Foundation

/// Which copy of the app writes the agents' own settings: `~/.claude/settings.json` (here and on
/// SSH hosts), `~/.codex/hooks.json` and `~/.gemini/config/hooks.json`. The app itself does, a
/// release build started with no flags. A Debug build, or a copy started with any flag, runs
/// beside it on the same files and leaves them alone: one on another port pointed every hook at
/// itself, and approvals and questions reached nobody until they were put back (2026-12-19).
enum HookInstall {
    static let allowed: Bool = {
        #if DEBUG
        return false
        #else
        return Overnight.recordsHere
        #endif
    }()

    /// The port for the hooks to post to, in a copy that may write them; nil in any other.
    @MainActor static var port: UInt16? {
        allowed ? UInt16(exactly: AppSettings.shared.hookPort) : nil
    }
}
