import Foundation

/// The installed build says it is running by a file the keeper (`tools/keeper.py`, once a
/// minute from launchd) reads: there while it runs, taken away when it quits in order (⏻, a
/// logout, an update). Gone without that, by a crash or a kill, the mark is left with no
/// process behind it and the keeper opens the app again. Only the copy in ~/Applications
/// leaves one: a build under test is not kept alive.
enum RunningMark {
    private static var file: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard Bundle.main.bundlePath == home.appendingPathComponent("Applications/白宫刘海.app").path else { return nil }
        return home.appendingPathComponent(".local/state/white-house-notch/running")
    }

    static func set() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(getpid()).write(to: file, atomically: true, encoding: .utf8)
    }

    /// Only its own: a second launch that bows out to the one already running leaves that one's mark.
    static func clear() {
        guard let file, (try? String(contentsOf: file, encoding: .utf8)) == String(getpid()) else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
