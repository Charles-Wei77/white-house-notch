import Foundation
import SQLite3

/// Another app's SQLite database, only to read.
enum ReadOnlyDatabase {
    /// The open database, for the caller to close; nil when it can't be read.
    static func open(_ file: URL) -> OpaquePointer? {
        // An app that quits takes its write-ahead log away with it, and the system's SQLite won't
        // read a database whose log is missing: Antigravity's conversations had no names while it
        // was closed (2026-12-21). Nothing writes to it then, so it is read as a file at rest.
        for options in ["", "?immutable=1"] {
            var database: OpaquePointer?
            if sqlite3_open_v2(file.absoluteString + options, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK {
                sqlite3_busy_timeout(database, 100)
                if sqlite3_exec(database, "PRAGMA schema_version", nil, nil, nil) != SQLITE_CANTOPEN { return database }
            }
            sqlite3_close(database)
        }
        return nil
    }
}
