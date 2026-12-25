import Foundation

/// The user's own settings survive the app's hooks: a shape it doesn't know is left alone, and
/// something saved while it works is kept.
@main
struct AgentSettingsFileChecks {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        func json() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any] }

        let installers: [(String, () throws -> Void)] = [
            ("PermissionRequest", { try PermissionHooks.install(in: file, port: 4318, maxTime: 600) }),
            ("PreToolUse", { try ClaudeQuestionHooks.install(in: folder, port: 4318) }),
            ("Notification", { try ClaudeNotificationHooks.install(in: file, port: 4318, types: ["permission_prompt"]) }),
            ("Stop", { try NextStepHooks.sync(in: file, port: 4318, maxTime: 600, enabled: true) }),
        ]
        for (event, install) in installers {
            for shape in [#"{"hooks":["mine"],"keep":1}"#, #"{"hooks":{"\#(event)":{"mine":true}},"keep":1}"#,
                          #"{"hooks":{"\#(event)":[{"hooks":[]},"mine"]}}"#, #"["mine"]"#] {
                let original = Data(shape.utf8)
                try original.write(to: file)
                do {
                    try install()
                    preconditionFailure("\(event) went into settings it doesn't understand: \(shape)")
                } catch {
                    precondition((try? Data(contentsOf: file)) == original, "\(event) replaced \(shape)")
                }
            }
        }

        // At every launch the same hook, once, at the address the app listens on.
        try? FileManager.default.removeItem(at: file)
        for port in [UInt16(4320), 4318, 4318] { try PermissionHooks.install(in: file, port: port, maxTime: 600) }
        let groups = (try json()["hooks"] as! [String: Any])["PermissionRequest"] as! [[String: Any]]
        let commands = groups.flatMap { $0["hooks"] as! [[String: Any]] }.map { $0["command"] as! String }
        precondition(commands.count == 1 && commands[0].contains(" http://127.0.0.1:4318/permission-hook "), "\(commands)")

        // The first original is kept, and for the user alone: such a file can hold a key.
        func mode(_ url: URL) throws -> Int { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int }
        let kept = file.appendingPathExtension("bak")
        let first = Data(#"{"env":{"KEY":"1"}}"#.utf8)
        try first.write(to: file)
        for turn in 1...2 { try AgentSettingsFile.update(file, backup: "bak") { $0["turn"] = turn } }
        precondition((try? Data(contentsOf: kept)) == first)
        let first600 = try mode(kept)
        precondition(first600 == 0o600)
        let before = file.appendingPathExtension("clangnotch-question-bak"), theirs = file.appendingPathExtension("mine-bak")
        for copy in [before, theirs] {
            FileManager.default.createFile(atPath: copy.path, contents: first, attributes: [.posixPermissions: 0o644])
        }
        try AgentSettingsFile.update(file, backup: "bak") { _ in }
        let again600 = try mode(before), untouched = try mode(theirs)
        precondition(again600 == 0o600 && untouched == 0o644, "One kept before is closed too, with nothing else to change; the user's own is theirs")
        for copy in [before, theirs] { try FileManager.default.removeItem(at: copy) }
        try FileManager.default.removeItem(at: kept)

        // Saved by the agent between our read and our write: both changes are in the file.
        try Data(#"{"permissions":{"allow":["Read"]}}"#.utf8).write(to: file)
        var runs = 0
        try AgentSettingsFile.update(file, backup: "bak") { settings in
            runs += 1
            if runs == 1 { try Data(#"{"permissions":{"allow":["Read","Bash(ls)"]}}"#.utf8).write(to: file) }
            settings["ours"] = true
        }
        let both = try json()
        precondition(both["ours"] as? Bool == true)
        precondition((both["permissions"] as? [String: [String]])?["allow"] == ["Read", "Bash(ls)"], "what the agent saved was lost")

        // Someone who never stops writing keeps the file.
        do {
            try AgentSettingsFile.update(file, backup: "bak") { settings in
                runs += 1
                try Data(#"{"run":\#(runs)}"#.utf8).write(to: file)
                settings["late"] = true
            }
            preconditionFailure("a file that keeps changing must not be replaced")
        } catch {
            let left = try json()
            precondition(left["late"] == nil && left["run"] as? Int == runs)
        }

        // The status line: the user's command stays, wrapped once, and moves with the port.
        try Data(#"{"statusLine":{"type":"command","command":"mine.sh","padding":0}}"#.utf8).write(to: file)
        try StatuslineBridge.install(in: file, port: 4318)
        try StatuslineBridge.install(in: file, port: 4320)
        let line = try json()["statusLine"] as! [String: Any]
        precondition(line["command"] as? String == StatuslineBridge.prefix(port: 4320) + "{ mine.sh\n}" && line["padding"] as? Int == 0)
        // Wrapped before 2026-12-24, bare after the pipe: only its first command got the JSON.
        let mine = "read -r j; echo \"got $j\""
        let old = ["statusLine": ["type": "command", "command": StatuslineBridge.prefix(port: 4320) + mine]]
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        try StatuslineBridge.install(in: file, port: 1)
        let wrapped = (try json()["statusLine"] as! [String: Any])["command"] as! String
        precondition(wrapped == StatuslineBridge.prefix(port: 1) + "{ \(mine)\n}")
        let shell = Process(), fed = Pipe(), said = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", wrapped]
        shell.standardInput = fed
        shell.standardOutput = said
        try shell.run()
        fed.fileHandleForWriting.write(Data("{}".utf8))
        try fed.fileHandleForWriting.close()
        let line1 = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        precondition(line1 == "got {}\n", "Each command of the user's own line reads what it read before: \(line1)")
        let without = Data(#"{"keep":1}"#.utf8)
        try without.write(to: file)
        try StatuslineBridge.install(in: file, port: 4318)
        precondition((try? Data(contentsOf: file)) == without, "no status line: nothing is added")
        print("PASS: hooks leave unknown settings alone and keep what is saved meanwhile")
    }
}
