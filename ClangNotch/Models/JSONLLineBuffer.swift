import Foundation

/// A transcript line's date, "2026-12-21T21:05:12.345Z" or with whole seconds. Every line read has
/// one: `ISO8601DateFormatter` takes 40 µs over it, this a third of one (measured 2026-12-21).
enum JSONLDate {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()

    static func parse(_ text: String) -> Date? { (try? fractional.parse(text)) ?? (try? whole.parse(text)) }
}

/// Reads a transcript from its end: what is asked of one is mostly in its last lines, and one runs
/// to hundreds of megabytes.
enum JSONLTail {
    /// What `read` makes of the newest line holding one of `markers`; a line it makes nothing of
    /// is passed over. nil once `limit` bytes were looked through.
    static func newest<T>(in file: URL, holding markers: [String], limit: UInt64 = .max,
                          _ read: ([String: Any]) -> T?) -> T? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let markers = markers.map { Data($0.utf8) }
        let end = handle.seekToEndOfFile()
        var position = end
        var cut = Data()  // the start of a line the block boundary cut
        while position > 0, end - position < limit {
            let start = position > 256 * 1024 ? position - 256 * 1024 : 0
            handle.seek(toFileOffset: start)
            guard let data = try? handle.read(upToCount: Int(position - start)) else { return nil }
            var block = data + cut
            position = start
            cut = Data()
            if start > 0 {
                // One line longer than the block, a pasted picture: joined whole first.
                guard let newline = block.firstIndex(of: 0x0A) else { cut = block; continue }
                cut = Data(block[..<newline])
                block = Data(block[newline...])
            }
            var rest = block.startIndex..<block.endIndex
            while let hit = markers.compactMap({ block.range(of: $0, options: .backwards, in: rest) })
                .max(by: { $0.lowerBound < $1.lowerBound }) {
                let from = block[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? block.startIndex
                let to = block[hit.upperBound...].firstIndex(of: 0x0A) ?? block.endIndex
                if let line = try? JSONSerialization.jsonObject(with: block[from..<to]) as? [String: Any],
                   let found = read(line) { return found }
                rest = block.startIndex..<from
            }
        }
        return nil
    }
}

/// Splits appended file data into complete UTF-8 lines and keeps the unfinished tail.
/// Only bytes not looked at before are searched, and the consumed lines are dropped in one cut:
/// searching from the start and cutting each line off in turn made a long line arriving in
/// pieces cost the square of its length (GitHub issue #3).
struct JSONLLineBuffer {
    private var pending = Data()
    /// Bytes at the start of `pending` already known to hold no newline.
    private var searched = 0

    mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        var lineStart = 0
        let from = searched
        // memchr and String(data:) stay fast in unoptimized (Debug) builds too; a Swift byte loop didn't.
        var ends: [Int] = []
        pending.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var at = from
            while at < raw.count, let hit = memchr(base + at, 0x0A, raw.count - at) {
                let index = base.distance(to: UnsafeRawPointer(hit))
                ends.append(index)
                at = index + 1
            }
        }
        for end in ends {
            if end > lineStart, let line = String(data: pending.subdata(in: lineStart..<end), encoding: .utf8) {
                lines.append(line)
            }
            lineStart = end + 1
        }
        if lineStart > 0 { pending = Data(pending.dropFirst(lineStart)) }
        searched = pending.count
        return lines
    }
}
