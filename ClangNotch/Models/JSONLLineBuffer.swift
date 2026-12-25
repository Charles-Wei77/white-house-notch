import Foundation

/// A transcript line's date, "2026-12-21T21:05:12.345Z" or with whole seconds. Every line read has
/// one: `ISO8601DateFormatter` takes 40 µs over it, this a third of one (measured 2026-12-21).
enum JSONLDate {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()

    static func parse(_ text: String) -> Date? { (try? fractional.parse(text)) ?? (try? whole.parse(text)) }
}

/// One line of a transcript. Output cut in the middle of an emoji leaves half of it in the text
/// (`\ud83d` with nothing after), which `JSONSerialization` refuses: the whole line was lost, and a
/// tool's result with it. That half reads as the replacement character.
enum JSONLine {
    static func object(_ line: Data) -> [String: Any]? {
        if let json = try? JSONSerialization.jsonObject(with: line) { return json as? [String: Any] }
        return mended(line).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// nil: no half character in it.
    private static func mended(_ line: Data) -> Data? {
        guard line.range(of: Data(#"\ud"#.utf8)) != nil else { return nil }
        var bytes = [UInt8](line), found = false
        /// The second byte's nibble of an escape `\udXXX` at `index`: 8 to b open a pair, c to f close one.
        func surrogate(at index: Int) -> UInt8? {
            guard index + 5 < bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75, bytes[index + 2] | 0x20 == 0x64 else { return nil }
            let digit = bytes[index + 3]
            let value = digit < 0x3A ? digit &- 0x30 : (digit | 0x20) &- 0x57
            return (8...15).contains(value) ? value : nil
        }
        var index = 0
        while index < bytes.count {
            guard bytes[index] == 0x5C else { index += 1; continue }
            guard let half = surrogate(at: index) else { index += 2; continue }
            if half < 12, let next = surrogate(at: index + 6), next >= 12 { index += 12; continue }
            bytes.replaceSubrange(index + 2..<index + 6, with: Array("fffd".utf8))
            found = true
            index += 6
        }
        return found ? Data(bytes) : nil
    }
}

/// Reads a transcript from its end: what is asked of one is mostly in its last lines, and one runs
/// to hundreds of megabytes.
enum JSONLTail {
    /// How the dump of a request begins: a line of its own that repeats earlier messages and the tools'
    /// descriptions, and runs to megabytes. Told without parsing it.
    static let requestDump = Data(#"{"type":"api-request"#.utf8)

    /// What `read` makes of the newest line holding one of `markers`; a line it makes nothing of
    /// is passed over. nil once `limit` bytes were looked through. `upTo`: only what stands before it.
    static func newest<T>(in file: URL, holding markers: [String], limit: UInt64 = .max, upTo: UInt64? = nil,
                          _ read: ([String: Any]) -> T?) -> T? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let markers = markers.map { Data($0.utf8) }
        let end = upTo ?? handle.seekToEndOfFile()
        var position = end
        // The line the block boundary cut, its last piece first. A line longer than the block, a
        // pasted picture, is joined once it is there whole: joined again with every piece, one of
        // 46 MB took 7 s (they exist: GitHub issue #3).
        var cut: [Data] = []
        while position > 0, end - position < limit {
            let start = position > 256 * 1024 ? position - 256 * 1024 : 0
            // Off the main thread nothing else lets the blocks go until the walk is over: 607 MB of a
            // conversation took 531 MB of memory each time it finished a turn (2026-12-24).
            guard var block = autoreleasepool(invoking: { () -> Data? in
                handle.seek(toFileOffset: start)
                return try? handle.read(upToCount: Int(position - start))
            }) else { return nil }
            position = start
            var begun = Data()
            if start > 0 {
                guard let newline = block.firstIndex(of: 0x0A) else { cut.append(block); continue }
                begun = Data(block[..<newline])
                block = Data(block[newline...])
            }
            for piece in cut.reversed() { block.append(piece) }
            cut = [begun]
            var rest = block.startIndex..<block.endIndex
            while let hit = markers.compactMap({ block.range(of: $0, options: .backwards, in: rest) })
                .max(by: { $0.lowerBound < $1.lowerBound }) {
                let from = block[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? block.startIndex
                let to = block[hit.upperBound...].firstIndex(of: 0x0A) ?? block.endIndex
                if !block[from..<to].starts(with: requestDump), let line = JSONLine.object(block[from..<to]),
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
