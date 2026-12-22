import Foundation
import SQLite3

/// What Antigravity notes of a conversation as the user goes through them, in
/// `annotations/<conversation id>.pbtxt` (seen 2026-12-21, app 2.36.0):
/// `title:"…" archived:false last_user_view_time:{seconds:1797861626 nanos:579000000}`.
struct GeminiAnnotation: Equatable, Sendable {
    /// When they last brought it up. One open all along keeps the time it was opened.
    var viewed: Date?
    var archived = false

    static func read(_ conversation: String) -> GeminiAnnotation? {
        GeminiHost.allCases.lazy.compactMap {
            try? String(contentsOf: $0.root.appendingPathComponent("annotations/\(conversation).pbtxt"), encoding: .utf8)
        }.first.map(GeminiAnnotation.init)
    }

    init(_ text: String) {
        // The name is the user's own words: nothing in it is a field.
        let fields = text.replacingOccurrences(of: #""(\\.|[^"\\])*""#, with: "", options: .regularExpression)
        archived = fields.range(of: #"\barchived:\s*true"#, options: .regularExpression) != nil
        if let time = fields.range(of: #"last_user_view_time:?\s*\{[^}]*\}"#, options: .regularExpression) {
            func number(_ name: String) -> Double? {
                fields[time].range(of: name + #":\s*\d+"#, options: .regularExpression)
                    .flatMap { Double(fields[$0].drop { !$0.isNumber }) }
            }
            viewed = number("seconds").map { Date(timeIntervalSince1970: $0 + (number("nanos") ?? 0) / 1e9) }
        }
    }
}

/// What Antigravity's own `conversation_summaries.db` says about its conversations: the name
/// the app shows, the folder and the parent of a subagent. Read-only; the transcripts and
/// hooks hold none of the names (seen 2026-11-30, app 2.36.0).
enum GeminiSummaries {
    struct Row: Equatable, Sendable {
        var title: String?
        var folder: String?
        var parent: String?
    }

    /// Changes when the database was written to, its write-ahead log included.
    static func stamp(of database: URL) -> [Date?] {
        [database.path, database.path + "-wal"].map {
            (try? FileManager.default.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }
    }

    /// nil when it can't be read (no file, the app holding a lock): ask again later.
    static func read(_ database: URL) -> [String: Row]? {
        guard FileManager.default.fileExists(atPath: database.path),
              let handle = ReadOnlyDatabase.open(database) else { return nil }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT conversation_id, title, workspace_uris, parent_conversation_id FROM conversation_summaries"
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        func text(_ column: Int32) -> String? {
            guard let value = sqlite3_column_text(statement, column) else { return nil }
            let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var rows: [String: Row] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let id = text(0) { rows[id] = Row(title: text(1), folder: folder(in: text(2)), parent: text(3)) }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? rows : nil
    }

    /// `workspace_uris` is a JSON array of `file://` addresses; a conversation outside a
    /// project has none.
    static func folder(in uris: String?) -> String? {
        guard let uris, let list = try? JSONSerialization.jsonObject(with: Data(uris.utf8)) as? [String],
              let url = list.first.flatMap(URL.init(string:)), url.isFileURL else { return nil }
        return url.path
    }
}
