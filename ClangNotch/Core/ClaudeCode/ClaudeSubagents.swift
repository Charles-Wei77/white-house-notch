import Foundation

/// Reads the subagents a Claude session is running from their own files. An Agent tool
/// call's work is not in the session's transcript: it goes to
/// `<conversation>/subagents/agent-<id>.jsonl`, with `agent-<id>.meta.json` beside it
/// (`description`, `agentType`, and `finished` once it has ended). A workflow's lie one folder
/// further in, `subagents/workflows/<run>/`, and are never marked: its `journal.jsonl` says which
/// have ended, and `<conversation>/workflows/<run>.json` is written once the run is over.
enum ClaudeSubagents {
    /// Subagents of the conversation in `folder` that have not finished, oldest first. One whose
    /// transcript has been silent for `quietLimit` is left out: a subagent that was stopped never gets
    /// `finished`, and it would otherwise stay listed for good.
    static func unfinished(of folder: URL, quietLimit: TimeInterval) -> [ClaudeSubagent] {
        let directory = folder.appendingPathComponent("subagents"), runs = directory.appendingPathComponent("workflows")
        var found = unfinished(in: directory, but: [], quietLimit: quietLimit)
        for run in (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? [] {
            let result = folder.appendingPathComponent("workflows/\(run).json")
            let run = runs.appendingPathComponent(run), journal = run.appendingPathComponent("journal.jsonl")
            // Taken up again, a run goes on writing in its journal behind the result of its first end
            // (3 of 77). At its end the result is the newer of the two (all 76, 2026-12-25).
            if let over = written(result), over >= written(journal) ?? .distantPast { continue }
            found += unfinished(in: run, but: ended(in: journal), quietLimit: quietLimit).map {
                var subagent = $0
                subagent.inWorkflow = true
                return subagent
            }
        }
        return found.sorted { ($0.startTime ?? .distantPast, $0.id) < ($1.startTime ?? .distantPast, $1.id) }
    }

    private static func written(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// The agents of a run that have ended, by its journal: one line as each starts, another with what
    /// came of it. Those run to the length of a report, and name the agent near their start.
    private static func ended(in journal: URL) -> Set<String> {
        guard let data = try? Data(contentsOf: journal, options: .mappedIfSafe) else { return [] }
        let mark = Data(#""agentId":""#.utf8), started = Data(#"{"type":"started""#.utf8)
        var ended = Set<String>()
        for line in data.split(separator: 0x0A) {
            guard let at = line.range(of: mark, in: line.startIndex..<min(line.endIndex, line.startIndex + 1024))?.upperBound,
                  let end = line[at...].firstIndex(of: 0x22) else { continue }
            let agent = String(decoding: line[at..<end], as: UTF8.self)
            if line.starts(with: started) { ended.remove(agent) } else { ended.insert(agent) }
        }
        return ended
    }

    private static func unfinished(in directory: URL, but ended: Set<String>, quietLimit: TimeInterval) -> [ClaudeSubagent] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)) else { return [] }

        let now = Date()
        var found: [ClaudeSubagent] = []
        for transcript in files where transcript.pathExtension == "jsonl" {
            let name = transcript.deletingPathExtension().lastPathComponent
            let id = name.hasPrefix("agent-") ? String(name.dropFirst(6)) : name
            guard !ended.contains(id), let values = try? transcript.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) < quietLimit,
                  let data = try? Data(contentsOf: directory.appendingPathComponent(name + ".meta.json")),
                  let meta = JSONLine.object(data),
                  meta["finished"] as? Bool != true else { continue }
            let awaited = meta["requestShape"] as? String == "foreground" && meta["spawnDepth"] as? Int == 1
            found.append(ClaudeSubagent(
                id: id,
                description: meta["description"] as? String ?? "",
                agentType: meta["agentType"] as? String ?? "",
                awaitedToolUseId: awaited ? meta["toolUseId"] as? String : nil,
                tool: runningTool(in: transcript),
                startTime: values.creationDate ?? modified
            ))
        }
        return found
    }

    /// The tool a subagent is running: the last tool_use in its transcript's tail that has
    /// no result yet. The tail is enough, since nothing is written while a tool runs.
    private static func runningTool(in transcript: URL) -> ClaudeToolExecution? {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        let start = size > tailBytes ? size - tailBytes : 0
        handle.seek(toFileOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(...newline) }

        var running: [ClaudeToolExecution] = []
        for line in data.split(separator: 0x0A) {
            // Only transcript messages with a tool block. The request dumps are the big lines,
            // replay earlier tool_use blocks, and are told by how they begin without parsing.
            guard !line.starts(with: JSONLTail.requestDump), line.range(of: toolBlock) != nil,
                  let json = JSONLine.object(line),
                  let type = json["type"] as? String, type == "assistant" || type == "user",
                  let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                    // The line's own time, so the same tool reads the same on every scan.
                    let started = (json["timestamp"] as? String).flatMap(JSONLDate.parse) ?? .distantPast
                    var tool = ClaudeToolExecution(id: id, toolName: name,
                                                   argument: ClaudeToolExecution.argument(from: block["input"]),
                                                   startTime: started)
                    tool.description = (block["input"] as? [String: Any])?["description"] as? String
                    running.append(tool)
                case "tool_result":
                    running.removeAll { $0.id == block["tool_use_id"] as? String }
                default:
                    break
                }
            }
        }
        return running.last
    }

    private static let tailBytes: UInt64 = 128 * 1024
    private static let toolBlock = Data(#""type":"tool_"#.utf8)
}
