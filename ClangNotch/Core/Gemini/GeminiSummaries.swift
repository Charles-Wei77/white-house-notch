import Foundation
import SQLite3

/// What Antigravity notes of a conversation as the user goes through them, in
/// `annotations/<conversation id>.pbtxt` (seen 2026-12-21, app 2.36.0):
/// `title:"…" archived:false last_user_view_time:{seconds:1798000000 nanos:500000000}`.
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
/// the app shows, the folder, the parent of a subagent and how the last run stands. Read-only;
/// the transcripts and hooks hold none of the names (seen 2026-11-30, app 2.36.0).
enum GeminiSummaries {
    struct Row: Equatable, Sendable {
        var title: String?
        var folder: String?
        var parent: String?
        /// A program runs it and reads what it says (`agy -p`).
        var isProgram = false
        var run: Run?
    }

    /// How a conversation's last run stands.
    enum Run: Equatable, Sendable {
        /// Under way, or killed: then nothing ends it here.
        case going
        /// Answered, stopped by the user or by a hook of theirs.
        case over
        /// Cut from outside: the app or `agy` went down, or a limit was reached.
        case cut
        case failed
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
        let sql = "SELECT conversation_id, title, workspace_uris, parent_conversation_id, raw_summary FROM conversation_summaries"
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        func text(_ column: Int32) -> String? {
            guard let value = sqlite3_column_text(statement, column) else { return nil }
            let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        var rows: [String: Row] = [:]
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let id = text(0) {
                let record = sqlite3_column_blob(statement, 4).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(statement, 4))) }
                let numbers = record.map { Self.numbers(in: $0) } ?? [:]
                rows[id] = Row(title: text(1), folder: folder(in: text(2)), parent: text(3),
                               isProgram: numbers[.mode] == 2, run: run(numbers))
            }
            result = sqlite3_step(statement)
        }
        return result == SQLITE_DONE ? rows : nil
    }

    /// The numbers in the app's own record of a conversation (`raw_summary`, a protobuf) that say
    /// how its last run stands, by their field's path. Names and values as `agy` 1.5 has them, held
    /// against the 57 records there were on 2026-12-24.
    enum Field: Sendable {
        /// 1 idle, 2 running, 3 canceling, 4 busy.
        case status
        /// Set when a shutdown or a time limit cut the run, whose reason then reads as the user's stop.
        case interrupted
        /// 1 an error, 2 cancelled, 4 answered; 3, 6 and 11 a limit; the rest a step or a hook that ends it.
        case reason
        /// 1 interactive, 2 not.
        case mode
    }

    static func numbers(in record: Data) -> [Field: UInt64] {
        var found: [Field: UInt64] = [:]
        ProtobufFields.read(record) { field, value in
            switch (field, value) {
            case (5, .number(let number)): found[.status] = number
            case (25, .number(let number)): found[.interrupted] = number
            case (28, .number(let number)): found[.reason] = number
            case (17, .bytes(let metadata)):
                ProtobufFields.read(metadata) { field, value in
                    if field == 25, case .number(let number) = value { found[.mode] = number }
                }
            default: break
            }
        }
        return found
    }

    static func run(_ numbers: [Field: UInt64]) -> Run? {
        guard let status = numbers[.status] else { return nil }
        guard status == 1 else { return .going }
        switch numbers[.reason] {
        case 1: return .failed
        case 2: return numbers[.interrupted] == 1 ? .cut : .over
        case 3, 6, 11: return .cut
        default: return .over
        }
    }

    /// `workspace_uris` is a JSON array of `file://` addresses; a conversation outside a
    /// project has none.
    static func folder(in uris: String?) -> String? {
        guard let uris, let list = try? JSONSerialization.jsonObject(with: Data(uris.utf8)) as? [String],
              let url = list.first.flatMap(URL.init(string:)), url.isFileURL else { return nil }
        return url.path
    }
}

/// The top fields of a protobuf message: numbers as they are, the rest as bytes.
enum ProtobufFields {
    enum Value {
        case number(UInt64)
        case bytes(Data)
    }

    static func read(_ message: Data, _ take: (_ field: UInt64, _ value: Value) -> Void) {
        var rest = message[...]
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), to: 64, by: 7) {
                guard let byte = rest.popFirst() else { return nil }
                value |= UInt64(byte & 0x7F) << shift
                if byte < 0x80 { return value }
            }
            return nil
        }
        while let key = varint() {
            switch key & 7 {
            case 0:
                guard let number = varint() else { return }
                take(key >> 3, .number(number))
            case 2:
                guard let count = varint(), count <= UInt64(rest.count) else { return }
                take(key >> 3, .bytes(Data(rest.prefix(Int(count)))))
                rest = rest.dropFirst(Int(count))
            case 1: rest = rest.dropFirst(8)
            case 5: rest = rest.dropFirst(4)
            default: return
            }
        }
    }
}
