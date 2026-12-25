import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() throws {
        // The editors a name points to (`EditorName`), as a session's app is found by it.
        precondition(SessionAppDestination.editor(named: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.editor(named: "Visual Studio Code") == .vscode
                     && SessionAppDestination.editor(named: "code") == .vscode && SessionAppDestination.editor(named: "codex_vscode") == .vscode)
        precondition(SessionAppDestination.editor(named: "Cursor") == .cursor && SessionAppDestination.editor(named: "Zed") == .zed)
        precondition(SessionAppDestination.editor(named: "Terminal") == nil && SessionAppDestination.editor(named: "Codex Desktop") == nil)
        let folder = ClipboardFixture.imageFolder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("截图.png")
        try Data([1]).write(to: file)
        let copy = ClipboardFixture()
        precondition(FileManager.default.fileExists(atPath: file.path), "A sample must leave the running app's images alone")
        let item = ClipboardItem(text: "截图", copiedAt: Date(), kind: .image(file: file, type: .png, thumbnail: NSImage()))
        copy.copyToClipboard(item)
        precondition(copy.pasteboard.changeCount == 1)
        try FileManager.default.removeItem(at: file)
        copy.copyToClipboard(item)
        precondition(copy.pasteboard.changeCount == 1, "A missing image must not erase the clipboard")
        precondition(SessionAppDestination.codex(originator: "Codex Desktop", source: "vscode") == .codex)
        // Whether ChatGPT quit as it wrote a line, or the user stopped that turn.
        let line = Date(timeIntervalSinceReferenceDate: 0)
        func quit(seen: TimeInterval?, started: TimeInterval?, launched: TimeInterval) -> Bool {
            SessionAppResolver.chatGPTQuit(at: line, seen: seen.map { line + $0 }, since: line + launched, started: started.map { line + $0 })
        }
        precondition(quit(seen: 3, started: nil, launched: -60) && quit(seen: 3, started: 5, launched: -60), "Seen to quit; back at once after an update")
        precondition(!quit(seen: nil, started: 30, launched: -60) && !quit(seen: 20, started: nil, launched: -60) && !quit(seen: -5, started: -3, launched: -60),
                     "Never seen to; closed a while after the user stopped it; quit before")
        precondition(quit(seen: nil, started: 43, launched: 60) && !quit(seen: nil, started: 300, launched: 60) && !quit(seen: nil, started: nil, launched: 60),
                     "From before the notch launched only its next start tells")
        precondition(SessionAppDestination.codex(originator: "codex_chatgpt_ios_remote", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_cli_rs", source: "cli") == .terminal)
        precondition(SessionAppDestination.codex(originator: "codex_vscode", source: "vscode") == .vscode)
        precondition(SessionAppDestination.codex(originator: "Antigravity", source: "vscode") == .antigravity)
        precondition(SessionAppDestination.codex(originator: "", source: "") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Terminal") == .claude)
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Visual Studio Code") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Cursor") == .cursor)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Terminal") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Unrecognised editor") == nil)
        for destination in [SessionAppDestination.codex, .claude, .terminal, .vscode, .antigravity] {
            let application = destination.bundleIdentifiers.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }.first
            print("\(destination.label): \(application?.path ?? "not installed")")
        }
        precondition(SessionAppResolver.application(containing: "/Users/example/.local/bin/codex") == nil)
        precondition(SessionAppResolver.application(containing: "/Applications/ChatGPT.app/Contents/Resources/codex") == .codex)
        if CommandLine.arguments.count > 1 {
            let actual = SessionAppResolver.codexOwner(of: URL(fileURLWithPath: CommandLine.arguments[1]))
            precondition(actual == .terminal, "Resumed terminal session must override old Desktop metadata")
            print("Live transcript owner: Terminal")
        }
        // A Claude desktop session's record: its name and whether it is archived come from the
        // start of the file, and only its own top-level members count.
        func top(_ json: String) -> [String: Any]? {
            SessionAppResolver.topLevel(["title", "isArchived"], inStartOf: Data(json.utf8))
        }
        let record = #"{"sessionId":"local_1","folderPlace":{"title":"not this","deep":[{"isArchived":true}]},"note":"a \"title\": } ] in words","isArchived":false,"title":"\u4fee\u767b\u5f55\u9875 \"v2\"","big":{"x":1}}"#
        precondition(top(record)?["title"] as? String == "修登录页 \"v2\"" && top(record)?["isArchived"] as? Bool == false,
                     "A nested member's title, or one inside a string, is not the record's")
        precondition(top(String(record.prefix(60)))?.isEmpty == true, "A start that ends before them finds neither")
        precondition(top("[1,2]") == nil && top("") == nil, "Not a record at all")
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("session-records-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: store) }
        let padding = String(repeating: "x", count: 20_000)
        try! Data(#"{"isArchived":true,"title":"归档的","cliSessionId":"c1"}"#.utf8).write(to: store.appendingPathComponent("a.json"))
        try! Data(#"{"connectors":"\#(padding)","isArchived":false,"title":"在后面","cliSessionId":"c2"}"#.utf8).write(to: store.appendingPathComponent("b.json"))
        let archived = SessionAppResolver.claudeDesktopRecord(store.appendingPathComponent("a.json"))
        let late = SessionAppResolver.claudeDesktopRecord(store.appendingPathComponent("b.json"))
        precondition(archived?.conversation == "c1" && archived?.archived == true, "Read from the start of the file")
        precondition(late?.conversation == "c2" && late?.archived == false, "Past the start, the whole record is read instead")
        precondition(SessionAppResolver.claudeDesktopRecord(store.appendingPathComponent("none.json")) == nil, "No record")
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback, session records")
    }
}
