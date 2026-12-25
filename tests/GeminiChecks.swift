import Foundation
import SQLite3

/// Antigravity CLI and app (Gemini): the hooks entry in `~/.gemini/config/hooks.json`, what its command
/// does with the app gone, and the transcript reading.
@main
struct GeminiChecks {
    static func main() throws {
        try hooks()
        try commandWithoutApp()
        try transcript()
        try backgroundTasks()
        turns()
        try cancelLog()
        hosts()
        try summaries()
        annotations()
        standing()
        print("PASS: Antigravity hooks entry, turns, transcript, background tasks, cancel log, hosts, names, folders and views")
    }

    static func hooks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config/hooks.json")
        let port: UInt16 = 4318

        // A fresh install makes the file with our entry only.
        try GeminiHooks.install(in: file, port: port)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let entry = json[GeminiHooks.key] as! [String: Any]
        precondition(Set(entry.keys) == ["SessionStart", "PreInvocation", "PostToolUse", "Stop"],
                     "PreToolUse must never be installed: an answer without a decision denies the tool")
        let command = ((entry["Stop"] as! [[String: Any]])[0]["command"] as! String)
        precondition(command.contains("http://127.0.0.1:4318/gemini-hook")
            && command.hasSuffix("; echo '{}'"))
        let post = (entry["PostToolUse"] as! [[String: Any]])[0]
        precondition(post["matcher"] as? String == "*" && (post["hooks"] as! [[String: Any]]).count == 1)
        precondition(!FileManager.default.fileExists(atPath: file.appendingPathExtension("clangnotch-bak").path),
                     "Nothing to back up for a file that didn't exist")

        // Someone else's entry stays; installing again changes nothing.
        try FileManager.default.removeItem(at: file)
        let original = Data(#"{"lint":{"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"./lint.sh"}]}]}}"#.utf8)
        try original.write(to: file)
        try GeminiHooks.install(in: file, port: port)
        let installed = try Data(contentsOf: file)
        json = try JSONSerialization.jsonObject(with: installed) as! [String: Any]
        precondition(Set(json.keys) == ["lint", GeminiHooks.key])
        precondition((try? Data(contentsOf: file.appendingPathExtension("clangnotch-bak"))) == original)
        try GeminiHooks.install(in: file, port: port)
        let again = try Data(contentsOf: file)
        precondition(again == installed, "A second install must not rewrite the file")

        // A changed port updates the command.
        try GeminiHooks.install(in: file, port: 4999)
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let moved = (((json[GeminiHooks.key] as! [String: Any])["Stop"] as! [[String: Any]])[0]["command"] as! String)
        precondition(moved.contains("127.0.0.1:4999/"))

        // Removal leaves the other entry; with ours the only one, the file goes.
        try GeminiHooks.remove(from: file)
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        precondition(Set(json.keys) == ["lint"])
        try FileManager.default.removeItem(at: file)
        try GeminiHooks.install(in: file, port: port)
        try GeminiHooks.remove(from: file)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try GeminiHooks.remove(from: file)
    }

    /// agy runs hooks synchronously and reads their stdout as JSON: with nothing listening the
    /// command must still print `{}`, and quickly.
    static func commandWithoutApp() throws {
        // Port 9 (discard): nothing listens there on a Mac.
        let entry = GeminiHooks.entry(port: 9)
        let command = ((entry["Stop"] as! [[String: Any]])[0]["command"] as! String)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let start = Date()
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"hookEventName":"Stop"}"#.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let printed = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        precondition(printed == "{}\n", "Printed \(printed ?? "nil")")
        precondition(process.terminationStatus == 0)
        precondition(Date().timeIntervalSince(start) < 1.5, "A closed port must not hold the agent up")
    }

    /// Hook orders captured from agy 1.5.19 on 2026-11-29 (times in seconds from the first).
    static func turns() {
        let base = Date(timeIntervalSince1970: 1_795_000_000)
        func replay(_ events: [(Double, [String: Any])], parentOf: @escaping (String) -> String? = { _ in nil })
            -> (GeminiTurns, [GeminiTurns.Finish], [Double: Bool]) {
            var turns = GeminiTurns()
            var finishes: [GeminiTurns.Finish] = []
            var working: [Double: Bool] = [:]
            for (at, event) in events {
                finishes += turns.receive(event, at: base.addingTimeInterval(at), parentOf: parentOf)
                working[at] = turns.states["P"]?.isTurnInProgress
            }
            return (turns, finishes, working)
        }
        func hook(_ id: String, _ event: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["conversationId": id, "hookEventName": event, "modelName": "gemini-4-neon-high"].merging(extra) { $1 }
        }
        let prompt: [String: Any] = ["lastUserInput": "Read a.txt, then run sleep 3"]
        let stop: [String: Any] = ["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]

        // `-p` with two tools: one turn, one Done, the tools newest first.
        var (turns, finishes, _) = replay([
            (0, hook("P", "SessionStart", prompt)), (0, hook("P", "PreInvocation", prompt.merging(["invocationNum": 0]) { $1 })),
            (7, hook("P", "PostToolUse", prompt.merging(["toolCall": ["id": "c1", "name": "read_file", "args": ["Path": "/tmp/a.txt"]], "error": ""]) { $1 })),
            (7, hook("P", "PostInvocation", prompt)), (7, hook("P", "PreInvocation", prompt.merging(["invocationNum": 1]) { $1 })),
            (19, hook("P", "PostToolUse", prompt.merging(["toolCall": ["id": "c2", "name": "run_command", "args": ["CommandLine": "sleep 3"]], "error": ""]) { $1 })),
            (19, hook("P", "PostInvocation", prompt)), (19, hook("P", "PreInvocation", prompt.merging(["invocationNum": 2]) { $1 })),
            (26, hook("P", "PostInvocation", prompt)), (26, hook("P", "Stop", prompt.merging(stop) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 26)])
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.states["P"]?.model == "gemini-4-neon-high")
        precondition(turns.states["P"]?.ended == TurnEnd(at: base.addingTimeInterval(26)), "When it ended, for 没看")
        precondition(turns.states["P"]?.recentTools.map(\.name) == ["run_command", "read_file"]
            && turns.states["P"]?.recentTools.first?.argument == "sleep 3")

        // A subagent: the parent's two Stops both say fullyIdle false and nothing of the parent's
        // follows its subagent's Stop. The parent works until then; the subagent is never listed.
        let sub = ["lastUserInput": "Start one subagent"] as [String: Any]
        let parentStop: [String: Any] = sub.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 }
        var working: [Double: Bool]
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", sub)), (0, hook("P", "PreInvocation", sub.merging(["invocationNum": 0]) { $1 })),
            (8, hook("P", "PostToolUse", sub.merging(["toolCall": ["id": "c1", "name": "invoke_subagent", "args": [:]]]) { $1 })),
            (8, hook("S", "SessionStart")), (8, hook("P", "PostInvocation", sub)), (8, hook("S", "PreInvocation")),
            (8, hook("P", "PreInvocation", sub.merging(["invocationNum": 1]) { $1 })),
            (13, hook("S", "PostToolUse", ["toolCall": ["id": "s1", "name": "read_file", "args": [:]]])),
            (13, hook("S", "PostInvocation")), (13, hook("S", "PreInvocation")), (13, hook("P", "PostInvocation", sub)),
            (13, hook("P", "Stop", parentStop)),
            (22, hook("S", "PostToolUse", ["toolCall": ["id": "s2", "name": "send_message", "args": [:]]])),
            (22, hook("P", "PreInvocation", sub.merging(["invocationNum": 0]) { $1 })), (22, hook("S", "PostInvocation")),
            (22, hook("S", "PreInvocation")), (28, hook("P", "PostInvocation", sub)), (28, hook("P", "Stop", parentStop)),
            (33, hook("S", "PostInvocation")), (33, hook("S", "Stop", stop)),
        ])
        precondition(working[13] == true && working[28] == true, "A parent with its subagent at work keeps working")
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 33)], "One Done, when the subagent stops: \(finishes)")
        precondition(turns.states["S"] == nil && turns.subagents == ["S"] && turns.workingSubagents.isEmpty)
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.states["P"]?.ended == TurnEnd(at: base.addingTimeInterval(33)))

        // Interactive: Esc sends nothing; the next prompt's PreInvocation starts a turn of its own.
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", ["lastUserInput": "Run sleep 20, then reply TWO."])),
            (0, hook("P", "PreInvocation", ["lastUserInput": "Run sleep 20, then reply TWO.", "invocationNum": 0])),
            (16, hook("P", "PreInvocation", ["lastUserInput": "Reply THREE.", "invocationNum": 0])),
            (21, hook("P", "PostInvocation", ["lastUserInput": "Reply THREE."])),
            (21, hook("P", "Stop", ["lastUserInput": "Reply THREE."].merging(stop) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 5)], "Timed from the second prompt: \(finishes)")
        precondition(turns.states["P"]?.lastUserPrompt == "Reply THREE.")

        // A cancelled or failed loop ends without a Done; so does a turn ended from outside.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)),
            (3, hook("P", "Stop", prompt.merging(["terminationReason": "USER_CANCELED", "fullyIdle": true]) { $1 })),
        ])
        precondition(finishes.isEmpty && turns.states["P"]?.isTurnInProgress == false && turns.states["P"]?.ended == nil)
        precondition(turns.states["P"]?.unsettled == .brokenOff(at: base.addingTimeInterval(3)), "How it ended the app's own record says")
        (turns, _, _) = replay([(0, hook("P", "PreInvocation", prompt))])
        turns.endTurn("P", at: base.addingTimeInterval(4))
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.states["P"]?.unsettled == .brokenOff(at: base.addingTimeInterval(4)))
        _ = turns.receive(hook("P", "PreInvocation", prompt), at: base.addingTimeInterval(9), parentOf: { _ in nil })
        precondition(turns.states["P"]?.unsettled == nil, "Gone on with, it is at work like any other")

        // The app came up late in a turn and its Stop is all it hears: a finish without a time, which
        // gets no Done but has its answer read. Also when it is held for a subagent.
        (turns, finishes, _) = replay([(5, hook("P", "Stop", prompt.merging(stop) { $1 }))])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: nil)] && turns.states["P"]?.ended == TurnEnd(at: base.addingTimeInterval(5)))
        (turns, finishes, _) = replay([
            (0, hook("S", "PreInvocation")), (5, hook("P", "Stop", parentStop)), (7, hook("S", "PostToolUse", ["toolCall": ["id": "s1", "name": "read_file"]])),
            (9, hook("S", "Stop", stop)),
        ], parentOf: { $0 == "S" ? "P" : nil })
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: nil)] && turns.states["P"]?.ended == TurnEnd(at: base.addingTimeInterval(9)),
                     "It ends with its subagent: \(finishes), \(String(describing: turns.states["P"]?.ended))")

        // The app came up mid-run: a subagent is known by its transcript, which names its parent.
        (turns, _, _) = replay([(0, hook("P", "PreInvocation", prompt)), (0, hook("S", "PreInvocation"))],
                               parentOf: { $0 == "S" ? "P" : nil })
        precondition(turns.states["S"] == nil && turns.workingSubagents == ["S"] && turns.parents["S"] == "P")

        // A killed run sends no Stop for its subagent: the parent's turn ends from outside and takes
        // the subagent with it, so the next conversation's non-idle Stop isn't held for it.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)), (1, hook("S", "SessionStart")), (1, hook("S", "PreInvocation")),
            (5, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
        ], parentOf: { $0 == "S" ? "P" : nil })
        precondition(finishes.isEmpty && turns.held["P"] != nil && turns.states["P"]?.isTurnInProgress == true)
        turns.endTurn("P", at: base.addingTimeInterval(6))
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.workingSubagents.isEmpty && turns.held.isEmpty)
        let later = base.addingTimeInterval(60)
        _ = turns.receive(hook("Q", "PreInvocation", prompt), at: later, parentOf: { _ in nil })
        let next = turns.receive(hook("Q", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 }),
                                 at: later.addingTimeInterval(3), parentOf: { _ in nil })
        precondition(next == [GeminiTurns.Finish(id: "Q", elapsed: 3)])

        // Two parents: one's subagent stopping releases that parent only.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)), (0, hook("Q", "PreInvocation", prompt)),
            (1, hook("S", "PreInvocation")), (1, hook("T", "PreInvocation")),
            (5, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
            (5, hook("Q", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
            (9, hook("S", "Stop", stop)),
        ], parentOf: { ["S": "P", "T": "Q"][$0] })
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 9)] && turns.held["Q"] != nil)

        // A non-idle Stop with no subagent known to be at work ends the turn there.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)),
            (4, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 4)])

        // `-p` leaving a background task (measured 2026-11-30): the turn's Stop says it is not idle
        // and ends it; the task's end comes as a PostToolUse that starts the next turn, whose
        // PreInvocation 0 carries the same prompt; that turn's Stop is the last.
        let task: [String: Any] = ["lastUserInput": "Run sleep 25 and reply started"]
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", task)), (0, hook("P", "PreInvocation", task.merging(["invocationNum": 0]) { $1 })),
            (6, hook("P", "PreInvocation", task.merging(["invocationNum": 1]) { $1 })),
            (8, hook("P", "Stop", task.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false, "continuationActive": false]) { $1 })),
            (31, hook("P", "PostToolUse", task.merging(["toolCall": ["id": "c1", "name": "run_command", "args": ["CommandLine": "sleep 25"]], "error": ""]) { $1 })),
            (31, hook("P", "PreInvocation", task.merging(["invocationNum": 0]) { $1 })),
            (40, hook("P", "Stop", task.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]) { $1 })),
        ])
        precondition(working[8] == false && working[31] == true && working[40] == false,
                     "The not-idle Stop ends the turn; the task's PostToolUse starts the next")
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 8), GeminiTurns.Finish(id: "P", elapsed: 9)],
                     "Each turn gets its own Done")
    }

    static func cancelLog() throws {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let id = "5b65a94c-add3-4345-b23e-a7a5b1db57d8"
        let file = logs.appendingPathComponent("cli-20261129_023203.log")
        func append(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        // A cancel already in the log when watching starts is an earlier turn's.
        try "I1129 02:20:00.0 1 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)\n"
            .write(to: file, atomically: true, encoding: .utf8)
        var watch = GeminiCancelWatch()
        watch.begin(logs: [logs])
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        try append("I1129 02:32:36.200057    1312 http_helpers.go:787] URL: https://example")
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        try append("I1129 02:32:40.248185    1956 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)")
        precondition(watch.newEnds(logs: [logs]) == [id])
        precondition(watch.newEnds(logs: [logs]).isEmpty, "Each cancel is reported once")
        let partial = try FileHandle(forWritingTo: file)
        try partial.seekToEnd()
        try partial.write(contentsOf: Data("Cancel requested for cascade \(id.prefix(8))".utf8))
        try partial.close()
        precondition(watch.newEnds(logs: [logs]).isEmpty, "A partial cancellation id is not an ended turn")
        try append(String(id.dropFirst(8)) + " (kill_background_tasks=false)")
        precondition(watch.newEnds(logs: [logs]) == [id], "A cancel split across two polls must end the turn")
        // A look that lands inside a multibyte character (a Korean prompt being written) must not
        // lose the cancel that follows it.
        let korean = Array("I1129 02:33:00.0 1 input_loop.go:104] HandleUserInput called with text: \"한글\"\n".utf8)
        let cut = korean.count - 4  // inside "글"
        var handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(korean[..<cut]))
        try handle.close()
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(korean[cut...]))
        try handle.close()
        try append("I1129 02:33:01.0 1 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)")
        precondition(watch.newEnds(logs: [logs]) == [id], "The cancel after a split character is found")
        // Another agy process's log, started after watching began, is read from its start.
        try "I1129 02:40:00.0 2 x.go:1] Cancel requested for cascade abc-123\n"
            .write(to: logs.appendingPathComponent("cli-20261129_024000.log"), atomically: true, encoding: .utf8)
        precondition(watch.newEnds(logs: [logs]) == ["abc-123"])

        // The app's folder beside the CLI's: its log is read too, and a file of the same name in
        // each folder keeps its own place.
        let appLogs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: appLogs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: appLogs) }
        let appLog = appLogs.appendingPathComponent("language_server.log")
        try "ERROR: logging before google.Init: I1130 04:16:14.1 1 server.go:2714] Starting language server process\n"
            .write(to: appLog, atomically: true, encoding: .utf8)
        try "x\n".write(to: logs.appendingPathComponent("language_server.log"), atomically: true, encoding: .utf8)
        watch.begin(logs: [logs, appLogs])
        let appId = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let appHandle = try FileHandle(forWritingTo: appLog)
        try appHandle.seekToEnd()
        try appHandle.write(contentsOf: Data("ERROR: logging before google.Init: I1130 04:24:01.3 9134 cascade_manager.go:2678] Cancel requested for cascade \(appId) (kill_background_tasks=true)\n".utf8))
        try appHandle.close()
        precondition(watch.newEnds(logs: [logs, appLogs]) == [appId], "The app's cancel line is found")
        // A relaunch starts the app's log over.
        try "Cancel requested for cascade abc-456\n".write(to: appLog, atomically: true, encoding: .utf8)
        precondition(watch.newEnds(logs: [logs, appLogs]) == ["abc-456"], "A log started over is read from its start")

        // A turn given up on an error (measured 2026-11-30, app 2.35.1): no Stop, no id on the
        // line; the running turn the log named last.
        func appAppend(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: appLog)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        let other = "0f4387a3-8bc4-400d-8153-a4d9f73a43b9"
        let error = "ERROR: logging before google.Init: E1130 13:43:57.586971   42149 errorreport.go:282] agent executor error: generating and executing: transport error (ResourceExhausted, HTTP 429): Resource has been exhausted (e.g. check quota)."
        try appAppend("ERROR: logging before google.Init: I1130 13:43:51.4 43163 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=false, reason=\"The agent is killing its own task (`\(appId)/task-759`)\"")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [appId, other]]) == [appId],
                     "The error ends the running turn the log named last")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [other]]) == [other],
                     "Named turn gone: the one turn running for that host")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [other, "c2"]]).isEmpty,
                     "Two running and none named: neither")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [logs: [other]]).isEmpty,
                     "Another host's running turn is not this log's")
    }

    static func hosts() {
        let id = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let tail = "\(id)/.system_generated/logs/transcript_full.jsonl"
        let home = NSHomeDirectory()
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity-cli/brain/\(tail)")) == .cli)
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity/brain/\(tail)")) == .app)
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity-ide/brain/\(tail)")) == nil, "Not the IDE")
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity/brainy/\(tail)")) == nil)
    }

    /// Shapes from a real app conversation (2026-11-30): a `run_command` past its
    /// `WaitMsBeforeAsync`, its end as a message file and as a system message, `update_steps`.
    static func backgroundTasks() throws {
        func line(_ object: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        let conversation = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let task = "\(conversation)/task-3"
        var lines = [
            line(["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-29T19:18:28Z",
                  "tool_calls": [["name": "update_steps", "args": ["steps": [["status": "done", "title": "구조 파악"],
                                                                         ["status": "in_progress", "title": "학습 실행"],
                                                                         ["status": "pending", "title": "비교"]]]],
                                 ["name": "run_command", "args": ["CommandLine": "\"find ~ -name x; git status\"", "WaitMsBeforeAsync": 5000,
                                                                  "toolSummary": "\"Find sessions and check git status\""]]]]),
            line(["step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "DONE", "created_at": "2026-11-29T19:18:34Z",
                  "content": "Created At: 2026-11-30T04:18:34+09:00\nCompleted At: 2026-11-30T04:18:35+09:00\nOK"]),
            line(["step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:35Z",
                  "content": "Created At: 2026-11-30T04:18:35+09:00\nTool is running as a background task with task id: \(task)\nTask Description: find ~ -name x; git status\nTask logs are available at: file:///tmp/brain/\(conversation)/.system_generated/tasks/task-3.log"]),
            // A file the agent read that quotes the same words further down starts nothing.
            line(["step_index": 4, "source": "MODEL", "type": "VIEW_FILE", "status": "DONE", "created_at": "2026-11-29T19:18:40Z",
                  "content": "Created At: 2026-11-30T04:18:40+09:00\n" + String(repeating: "x", count: 500) + "running as a background task with task id: other/task-9"]),
            // `schedule`'s timer is a background task too, and no shell; nor one whose call has left the tail.
            line(["step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-29T19:18:41Z",
                  "tool_calls": [["name": "schedule", "args": ["DurationSeconds": "\"360\"", "TimerCondition": "\"\(task)\""]]]]),
            line(["step_index": 6, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:42Z",
                  "content": "Created At: 2026-11-30T04:18:42+09:00\nTool is running as a background task with task id: \(conversation)/task-6\nTask Description: Timer: 6m, Prompt: Check status of task-3"]),
            line(["step_index": 7, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:43Z",
                  "content": "Created At: 2026-11-30T04:18:43+09:00\nTool is running as a background task with task id: \(conversation)/task-7\nTask Description: Timer: 3m, Prompt: Wait for task-3"]),
        ]
        precondition(GeminiTranscript.date("2026-11-30T04:18:34+09:00") == GeminiTranscript.date("2026-11-29T19:18:34Z")
                     && GeminiTranscript.date("2026-11-29T19:18:34Z") != nil, "Its steps' times carry an hour offset, its lines' don't")
        var summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.backgroundTasks.count == 1, "One task; a quoted one further down and timers are not")
        precondition(!summary.isChat, "It has called tools")
        let started = summary.backgroundTasks[0]
        precondition(started.id == task && started.title == "Find sessions and check git status"
            && started.command == "find ~ -name x; git status"
            && started.logFile?.path == "/tmp/brain/\(conversation)/.system_generated/tasks/task-3.log")
        precondition(summary.endedTasks.isEmpty)
        precondition(summary.steps == [GeminiTranscript.Step(title: "구조 파악", status: "done"),
                                       GeminiTranscript.Step(title: "학습 실행", status: "in_progress"),
                                       GeminiTranscript.Step(title: "비교", status: "pending")])
        // Delivered later as a system message in the transcript.
        lines.append(line(["step_index": 5, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-11-29T19:18:50Z",
                           "content": "<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-29T19:18:50Z sender=\(task) priority=MESSAGE_PRIORITY_HIGH content=Task id \"\(task)\" finished with result:\nCommand exited with code 128.\n\nCommand output:\nfatal"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.endedTasks == [task: .exited(128)])

        // The message file, written as the task ends.
        let messages = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: messages.appendingPathComponent("undelivered"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: messages) }
        func message(_ name: String, _ object: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: messages.appendingPathComponent(name))
        }
        try message("423b901f.json", ["sender": task, "recipient": conversation,
                                      "content": "Task id \"\(task)\" finished with result:\nCommand exited with code 0.\n\nCommand output:\nok"])
        try message("ea385175.json", ["sender": "\(conversation)/task-61", "hideFromUser": true,
                                      "content": "Task id \"\(conversation)/task-61\" was canceled with result:\nTool execution was canceled"])
        try message("read.json", ["423b901f": true])
        // Another session's message to this one is not a task's end.
        try message("b1.json", ["sender": "other-conversation", "content": "Task id \"x/task-1\" finished with result:\nCommand exited with code 1."])
        precondition(GeminiTranscript.taskEnds(inMessages: messages) == [task: .exited(0), "\(conversation)/task-61": .canceled])

        // Which still run, across transcript reads.
        let start = Date(timeIntervalSince1970: 1000)
        func shell(_ task: GeminiTranscript.BackgroundTask) -> GeminiShell {
            GeminiShell(id: task.id, title: task.title, command: task.command, startTime: task.startTime)
        }
        let other = GeminiTranscript.BackgroundTask(id: "\(conversation)/task-90", title: "u", command: nil, startTime: start, logFile: nil)
        var running = GeminiTasks.running(previous: [], started: [started, other], ends: [:], processAlive: true, shell: shell)
        precondition(running.map(\.id) == [task, other.id])
        // The start step of task-3 has left the 512 KB tail: it stays.
        running = GeminiTasks.running(previous: running, started: [other], ends: [:], processAlive: true, shell: shell)
        precondition(running.map(\.id) == [task, other.id], "A task whose start left the tail is still listed")
        // task-3 ends with an error, task-90 is canceled: neither runs.
        let ends: [String: GeminiTranscript.TaskEnd] = [task: .exited(1), other.id: .canceled]
        let after = GeminiTasks.running(previous: running, started: [other], ends: ends, processAlive: true, shell: shell)
        precondition(after.isEmpty)
        // The process gone: nothing runs.
        let gone = GeminiTasks.running(previous: running, started: [started, other], ends: [:], processAlive: false, shell: shell)
        precondition(gone.isEmpty)
        precondition(GeminiTranscript.taskEnd(in: "Task id \"a/task-1\" finished with result:\n\n\t\tThe command completed successfully.")?.1 == .exited(0),
                     "Older agy's wording")
    }

    static func transcript() throws {
        func line(_ object: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        var lines = [
            line(["step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE", "created_at": "2026-11-28T16:20:41Z",
                  "content": "<USER_REQUEST>\nRead a.txt\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>"]),
            line(["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:42Z",
                  "model": "gemini-4-neon-high", "input_tokens": 2208, "output_tokens": 90, "cache_read_tokens": 0,
                  "tool_calls": [["name": "view_file", "args": ["AbsolutePath": "\"/tmp/a.txt\"", "toolSummary": "\"Reading a.txt\""]]]]),
        ]
        // The call has no step yet: it is running.
        var summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool?.name == "view_file" && summary.runningTool?.displayName == "Read"
            && summary.runningTool?.argument == "Reading a.txt")
        precondition(summary.model == "gemini-4-neon-high" && summary.inputTokens == 2208 && summary.lastUserPrompt == "Read a.txt")
        lines.append(line(["step_index": 2, "source": "MODEL", "type": "VIEW_FILE", "status": "DONE", "created_at": "2026-11-28T16:20:43Z",
                           "content": "Created At: 2026-11-28T16:20:43Z\nCompleted At: 2026-11-28T16:20:45Z\nhi"]))
        lines.append(line(["step_index": 3, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:46Z",
                           "tool_calls": [["name": "run_command", "args": ["CommandLine": "sleep 3"]]]]))
        lines.append(line(["step_index": 4, "source": "MODEL", "type": "RUN_COMMAND", "status": "RUNNING", "created_at": "2026-11-28T16:20:47Z"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool?.displayName == "Shell" && summary.runningTool?.argument == "sleep 3" && summary.endedAt == nil)
        precondition(summary.lastStepAt == Date(timeIntervalSince1970: 1_795_882_847))
        precondition(summary.finishedTools.count == 1 && summary.finishedTools[0].displayName == "Read"
            && summary.finishedTools[0].durationMs == 2000)
        lines[lines.count - 1] = line(["step_index": 4, "source": "MODEL", "type": "RUN_COMMAND", "status": "ERROR",
                                       "created_at": "2026-11-28T16:20:47Z", "content": "Completed At: 2026-11-28T16:20:50Z"])
        lines.append(line(["step_index": 5, "source": "SYSTEM", "type": "EPHEMERAL_MESSAGE", "status": "DONE", "created_at": "2026-11-28T16:20:50Z"]))
        lines.append(line(["step_index": 6, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:51Z",
                           "content": "a.txt says hi"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool == nil && summary.lastAnswer == "a.txt says hi")
        precondition(summary.endedAt == Date(timeIntervalSince1970: 1_795_882_851), "Nothing follows the answer: the turn ended there")
        precondition(summary.finishedTools.first?.failed == true, "A step that ended in ERROR failed")
        for status in ["CANCELED", "INTERRUPTED"] {
            let half = lines.dropLast() + [lines.last!.replacingOccurrences(of: "DONE", with: status)]
            let stopped = GeminiTranscript.summarize(Data(half.joined(separator: "\n").utf8))
            precondition(stopped.lastAnswer == nil && stopped.endedAt == nil && stopped.lastStepAt != nil,
                         "The words it had when it was stopped or cut are no answer: \(status)")
        }
        // A new prompt: the old answer isn't this turn's, so a cancelled turn shows none.
        lines.append(line(["step_index": 7, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE",
                           "created_at": "2026-11-28T16:21:00Z", "content": "<USER_REQUEST>Next</USER_REQUEST>"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.lastAnswer == nil && summary.lastUserPrompt == "Next", "An earlier turn's answer is not shown again")
        precondition(summary.endedAt == nil, "...and its end is not this one's")
        lines.removeLast()

        // A subagent's conversation opens with its parent's message.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try (line(["step_index": 0, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
                   "content": "<SYSTEM_MESSAGE>\n[Message] sender=d6f728dc-523d priority=HIGH content=Read a.txt"]) + "\n").write(to: file, atomically: true, encoding: .utf8)
        precondition(GeminiTranscript.isSubagent(file))
        for padding in 0..<3 {
            let prefix = #"{"type":"SYSTEM_MESSAGE","content":"[Message] sender=d6f728dc-523d priority=HIGH content="#
            let long = prefix + String(repeating: " ", count: padding) + String(repeating: "中", count: 2000) + #""}"#
            try long.write(to: file, atomically: true, encoding: .utf8)
            precondition(GeminiTranscript.parent(file) == "d6f728dc-523d", "A partial UTF-8 character must not hide the parent")
        }
        try (lines[0] + "\n").write(to: file, atomically: true, encoding: .utf8)
        precondition(!GeminiTranscript.isSubagent(file))
        precondition(GeminiTranscript.read(file)?.lastUserPrompt == "Read a.txt")
        precondition(GeminiTranscript.read(file)?.isChat == true, "No tool called yet")
        let said = line(["step_index": 1, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "content": String(repeating: "x", count: 2000)]) + "\n"
        try (lines[0] + "\n" + String(repeating: said, count: 300)).write(to: file, atomically: true, encoding: .utf8)
        precondition(GeminiTranscript.read(file)?.isChat == false, "Its start wasn't read: a call may stand there")
    }

    /// `conversation_summaries.db`, with the columns the app's has.
    static func summaries() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = folder.appendingPathComponent("conversation_summaries.db")
        precondition(GeminiSummaries.read(database) == nil, "No database: nothing read, none made")
        precondition(!FileManager.default.fileExists(atPath: database.path))

        var handle: OpaquePointer?
        precondition(sqlite3_open(database.path, &handle) == SQLITE_OK)
        precondition(sqlite3_exec(handle, """
        PRAGMA journal_mode = WAL;
        CREATE TABLE conversation_summaries (conversation_id text, title text NOT NULL DEFAULT "",
            workspace_uris text NOT NULL, parent_conversation_id text NOT NULL DEFAULT "", raw_summary blob);
        INSERT INTO conversation_summaries VALUES
            ('a', '发布检查', '["file:///Users/demo/%E9%A1%B9%E7%9B%AE"]', '', NULL),
            ('b', '', '', '', x'\(record(status: 2, mode: 1).map { String(format: "%02x", $0) }.joined())'),
            ('c', 'Sub', '[]', 'a', x'\(record(status: 1, reason: 4, mode: 2).map { String(format: "%02x", $0) }.joined())');
        """, nil, nil, nil) == SQLITE_OK)
        precondition(GeminiSummaries.read(database)?.count == 3, "With the app open, what it wrote last included")
        // Antigravity takes its write-ahead log away on quitting (the system's SQLite, used here,
        // leaves it): its names couldn't be read until it was open again (2026-12-21).
        precondition(sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        for suffix in ["-wal", "-shm"] { try FileManager.default.removeItem(atPath: database.path + suffix) }
        let rows = GeminiSummaries.read(database)
        precondition(rows?["a"] == .init(title: "发布检查", folder: "/Users/demo/项目", parent: nil), "Escaped folder decoded")
        precondition(rows?["b"] == .init(title: nil, folder: nil, parent: nil, run: .going), "Blank columns are none")
        precondition(rows?["c"] == .init(title: "Sub", folder: nil, parent: "a", isProgram: true, run: .over))
        precondition(GeminiSummaries.folder(in: #"["https://example.com/x"]"#) == nil, "Only a file address is a folder")

        // How its last run stands, as the 57 records of 2026-12-24 have it.
        func run(_ status: UInt64, _ reason: UInt64? = nil, interrupted: UInt64? = nil) -> GeminiSummaries.Run? {
            GeminiSummaries.run(GeminiSummaries.numbers(in: record(status: status, reason: reason, interrupted: interrupted, mode: 1)))
        }
        precondition(run(1, 4) == .over && run(1, 2) == .over, "Answered; stopped by the user")
        precondition(run(1, 2, interrupted: 1) == .cut && run(1, 3) == .cut, "The app went down with it; a limit was reached")
        precondition(run(1, 1) == .failed && run(2) == .going && run(3) == .going && run(4) == .going)
        precondition(GeminiSummaries.run([:]) == nil, "No record says nothing")
        // A record cut short anywhere is read up to there, and never past its end.
        let whole = record(status: 1, reason: 2, interrupted: 1, mode: 2)
        for length in 0..<whole.count { _ = GeminiSummaries.numbers(in: whole.prefix(length)) }
        precondition(GeminiSummaries.numbers(in: whole.dropFirst(0)) == [.status: 1, .reason: 2, .interrupted: 1, .mode: 2])
        precondition(GeminiSummaries.numbers(in: Data(repeating: 0xFF, count: 40)).isEmpty)
    }

    /// `raw_summary`, with fields of every kind around the ones that are read.
    static func record(status: UInt64, reason: UInt64? = nil, interrupted: UInt64? = nil, mode: UInt64) -> Data {
        func varint(_ value: UInt64) -> [UInt8] {
            value < 0x80 ? [UInt8(value)] : [UInt8(value & 0x7F) | 0x80] + varint(value >> 7)
        }
        func number(_ field: UInt64, _ value: UInt64) -> [UInt8] { varint(field << 3) + varint(value) }
        func bytes(_ field: UInt64, _ value: [UInt8]) -> [UInt8] { varint(field << 3 | 2) + varint(UInt64(value.count)) + value }
        let metadata = number(5, 9) + bytes(1, Array("发布检查".utf8)) + number(25, mode)
        let record = bytes(1, Array(String(repeating: "长", count: 100).utf8)) + number(2, 1_798_000_000_000) + number(5, status)
            + varint(9 << 3 | 1) + [1, 2, 3, 4, 5, 6, 7, 8] + bytes(17, metadata) + varint(20 << 3 | 5) + [1, 2, 3, 4]
            + (interrupted.map { number(25, $0) } ?? []) + (reason.map { number(28, $0) } ?? [])
        return Data(record)
    }

    /// `annotations/<conversation id>.pbtxt`, as the app writes it (2026-12-21).
    static func annotations() {
        let real = GeminiAnnotation(#"title:"发布检查" last_user_view_time:{seconds:1798000000 nanos:500000000}"#)
        precondition(real.viewed == Date(timeIntervalSince1970: 1_798_000_000.5) && !real.archived)
        let tricky = GeminiAnnotation(#"title:"看 \"archived:true\" last_user_view_time:{seconds:1}" archived:false"#)
        precondition(tricky.viewed == nil && !tricky.archived, "The name is the user's own words")
        let archived = GeminiAnnotation("archived: true\narchival_status_timestamp: {\n  seconds: 5\n}\nlast_user_view_time: {\n  seconds: 1798000000\n}")
        precondition(archived.archived && archived.viewed == Date(timeIntervalSince1970: 1_798_000_000))
    }

    /// Antigravity asks nothing through a hook: only how its last answer closes says it waits.
    static func standing() {
        var state = GeminiState()
        state.lastAnswer = "两种都行。\n要我用第一种吗？"
        precondition(state.standing == .asked && state.result == "要我用第一种吗？")
        state.lastAnswer = "都改好了。\n\n收尾了：两处都改好。"
        precondition(state.standing == .done && state.isSettled && state.result == "都改好了。")
        state.lastAnswer = "图画了一半。\n\n没收尾：第二批图还在画，画完我接着排版。"
        precondition(state.standing == .done && !state.isSettled && state.result == "没收尾：第二批图还在画，画完我接着排版。",
                     "The rest is its own: it waits on nobody, and its row says so")
        state.lastAnswer = "都改好了。\n\n收尾了：两处都改好。"
        state.ended = .brokenOff(at: Date())
        precondition(state.standing == .done && !state.isSettled, "The turn after it broke off: not done by its own word any more")
        state.ended = nil
        state.lastAnswer = "没收尾：等你登录"
        state.isProgram = true
        precondition(state.standing == .done, "`agy -p`: what it asks, it asks the program that ran it")
        state.isProgram = false
        precondition(state.standing == .asked)
        state.isTurnInProgress = true
        precondition(state.standing == .working, "At work again, the last answer's question is over")
    }
}
