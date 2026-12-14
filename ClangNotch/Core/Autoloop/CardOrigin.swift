import Foundation

/// The conversation an autoloop card was sent from. The hub keeps no record of it (`ask` takes
/// no link, and a card's own `link` is the hub's page for it). A sender that knows its own
/// session says so in the card's `about` (`marker`), which is exact; for a card without that
/// line, the command that sent it is in the conversation's transcript.
///
/// The command has to carry the card's title. Time alone isn't enough: on 2026-11-29 cards
/// #13 and #15, sent by the hub's own rounds, fell inside another conversation's long
/// `agent-autoloop ask` command (it waited for the rounds).
enum CardOrigin {
    /// The longest a Bash command can run before it sends the card.
    private static let longestCommand: TimeInterval = 600
    /// The transcript's clock and the hub's are the same Mac's; this only covers rounding.
    private static let slack: TimeInterval = 1

    /// What a sender puts before its Claude desktop session's id (`local_…`, its
    /// `CLAUDE_CODE_HOST_SESSION_ID`) on a line of the card's `about`.
    static let marker = "来源会话："

    /// The desktop session a card's `about` names. Only the app's own kind of id counts: the
    /// text is an agent's, and it ends up in a link.
    static func session(inAbout about: String?) -> String? {
        for line in (about ?? "").split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(marker) else { continue }
            let id = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            guard id.hasPrefix("local_"), UUID(uuidString: String(id.dropFirst("local_".count))) != nil else { return nil }
            return id
        }
        return nil
    }

    /// The Claude app's address for the conversation that sent the card. nil when none did
    /// (a hub round sent it), or when the app no longer has it open to go to (archived).
    /// Reads every transcript written since the card: off the main thread only.
    static func link(title: String, createdAt: String?, about: String?) -> URL? {
        if let session = session(inAbout: about) {
            return SessionAppResolver.claudeDesktopSessionIsOpen(session) ? SessionAppLauncher.claudeLink(session: session) : nil
        }
        let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        guard let created = date(createdAt) else { return nil }
        for conversation in conversations(title: title, created: created, in: projects) {
            if let session = SessionAppResolver.claudeDesktopSession(conversationId: conversation),
               let link = SessionAppLauncher.claudeLink(session: session) { return link }
        }
        return nil
    }

    /// The conversations with the command that sent the card, the latest command first. More
    /// than one when a conversation was forked: a fork carries the same command, so the
    /// older transcript goes first.
    static func conversations(title: String, created: Date, in projects: URL) -> [String] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        let wanted = plain(title)
        guard !wanted.isEmpty,
              let files = FileManager.default.enumerator(at: projects, includingPropertiesForKeys: Array(keys)) else { return [] }
        var found: [(conversation: String, at: Date, born: Date)] = []
        for case let file as URL in files where file.pathExtension == "jsonl" {
            guard let values = try? file.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate,
                  modified >= created.addingTimeInterval(-longestCommand),
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            for line in lines(of: data, containing: "agent-autoloop") {
                guard let call = sendingCall(line), call.commands.contains(where: { plain($0).contains(wanted) }),
                      call.at <= created.addingTimeInterval(slack),
                      created.timeIntervalSince(call.at) <= longestCommand else { continue }
                found.append((call.conversation, call.at, values.creationDate ?? .distantFuture))
            }
        }
        found.sort { $0.at != $1.at ? $0.at > $1.at : $0.born < $1.born }
        var seen = Set<String>()
        return found.map(\.conversation).filter { seen.insert($0).inserted }
    }

    /// The Bash commands in a transcript line that send a card. A subagent's line carries the
    /// conversation it works for in `sessionId`, which is the one the app can show.
    private static func sendingCall(_ line: Data) -> (conversation: String, at: Date, commands: [String])? {
        guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              record["type"] as? String == "assistant",
              let conversation = record["sessionId"] as? String,
              let at = date(record["timestamp"] as? String),
              let content = (record["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return nil }
        let commands = content.compactMap { block -> String? in
            guard block["type"] as? String == "tool_use", block["name"] as? String == "Bash",
                  let command = (block["input"] as? [String: Any])?["command"] as? String,
                  command.range(of: #"agent-autoloop["']?\s+(ask|tell)\b"#, options: .regularExpression) != nil
            else { return nil }
            return command
        }
        return commands.isEmpty ? nil : (conversation, at, commands)
    }

    /// Without what quoting in a shell or in JSON adds to a title.
    private static func plain(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !"\\\"'".unicodeScalars.contains($0) })
    }

    /// Whole lines with the word in them. Found by bytes: parsing every line of hundreds of
    /// megabytes of transcripts would take minutes.
    private static func lines(of data: Data, containing word: String) -> [Data] {
        let needle = Array(word.utf8)
        return data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Data] in
            guard let base = bytes.baseAddress else { return [] }
            var out: [Data] = []
            var from = 0
            while from < bytes.count, let hit = memmem(base + from, bytes.count - from, needle, needle.count) {
                let at = UnsafeRawPointer(hit) - base
                var start = at
                while start > from, bytes[start - 1] != 0x0A { start -= 1 }
                let end = memchr(base + at, 0x0A, bytes.count - at).map { UnsafeRawPointer($0) - base } ?? bytes.count
                out.append(Data(bytes[start..<end]))
                from = end + 1
            }
            return out
        }
    }

    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
