import Foundation

/// The tick's listing of `~/.claude/projects`: folders written in since the last listing are
/// listed again, the rest are kept as they were (`ClaudeCodeManager.projectFolders`).
@main
enum ProjectListingChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("projects-\(UUID().uuidString)")
        let elsewhere = fm.temporaryDirectory.appendingPathComponent("linked-\(UUID().uuidString)")
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: elsewhere)
        }
        func write(_ folder: URL, _ name: String, at seconds: TimeInterval) throws {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent(name)
            try Data("{}\n".utf8).write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: seconds)], ofItemAtPath: file.path)
        }
        func seen(_ folders: [ClaudeCodeManager.ProjectFolder]) -> [String: [String: Int]] {
            Dictionary(uniqueKeysWithValues: folders.map { folder in
                (folder.dir.lastPathComponent,
                 Dictionary(uniqueKeysWithValues: folder.transcripts.map { ($0.id, Int($0.modified.timeIntervalSince1970)) }))
            })
        }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try write(a, "one.jsonl", at: 1000)
        try write(a, "agent-x.jsonl", at: 1000)
        try write(b, "two.jsonl", at: 1000)
        try Data("x".utf8).write(to: root.appendingPathComponent("stray.txt"))
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: elsewhere)

        let first = ClaudeCodeManager.projectFolders(in: root)
        precondition(seen(first) == ["a": ["one": 1000], "b": ["two": 1000], "link": [:]],
                     "Every folder with its transcripts, a link to a folder too; not a subagent's file, not a stray file")

        // Written since: a and b got new lines, and a new folder came.
        try write(a, "one.jsonl", at: 2000)
        try write(b, "two.jsonl", at: 2000)
        try write(b, "three.jsonl", at: 2000)
        try write(root.appendingPathComponent("c"), "four.jsonl", at: 2000)

        let second = ClaudeCodeManager.projectFolders(in: root, keeping: first, except: ["a"])
        precondition(seen(second) == ["a": ["one": 2000], "b": ["two": 1000], "c": ["four": 2000], "link": [:]],
                     "The folder named is listed again, and one not known yet; the rest is kept as it was")
        precondition(seen(ClaudeCodeManager.projectFolders(in: root, keeping: second, except: ["b"]))["b"] == ["two": 2000, "three": 2000],
                     "Named the next time, it catches up")

        try fm.removeItem(at: b)
        precondition(seen(ClaudeCodeManager.projectFolders(in: root, keeping: second))["b"] == nil,
                     "A folder that is gone is not kept from the earlier listing")
        precondition(seen(ClaudeCodeManager.projectFolders(in: root)) == ["a": ["one": 2000], "c": ["four": 2000], "link": [:]],
                     "Without an earlier listing everything is read")
        print("ProjectListingChecks: all passed")
    }
}
