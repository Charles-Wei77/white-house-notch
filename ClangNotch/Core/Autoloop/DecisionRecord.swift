import Foundation

/// 以后都这样: what the user decided once and wants followed from then on. One plain file
/// (`~/.agent-autoloop/决定记录.md`) that every scheduled task reads before it sends a card: a
/// section per task, a line per decision, newest first. The user can change or delete a line
/// by hand; nothing else holds a copy.
enum DecisionRecord {
    struct Entry: Equatable {
        /// 2026-11-30
        let date: String
        let question: String
        let choice: String
        let card: Int?
    }

    /// What a card shows of a decision that bears on it.
    struct Precedent: Equatable {
        let text: String
        /// 11-30; nil when the card names a decision this file no longer has.
        let date: String?
    }

    static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".agent-autoloop/决定记录.md")
    }

    static let heading = "# 决定记录"
    static let preface = "在刘海或简报里签完卡片后点「以后都这样」记下来的。定时任务发卡片之前先读自己那一节：定过的照办，不再问。要改口，直接改或删这里的行。"
    /// What a sender puts before a decision it knows of on a line of the card's `about`.
    static let marker = "相关决定："

    static func line(_ entry: Entry) -> String {
        "- \(entry.date) \(flat(entry.question)) → \(flat(entry.choice))" + (entry.card.map { "（卡片 #\($0)）" } ?? "")
    }

    static func parse(_ line: String) -> Entry? {
        let line = line.trimmingCharacters(in: .whitespaces)
        guard line.hasPrefix("- ") else { return nil }
        let rest = line.dropFirst(2)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        let date = String(rest[..<space])
        guard date.count == 10, date.split(separator: "-").count == 3, date.allSatisfy({ $0.isNumber || $0 == "-" }),
              let arrow = rest.range(of: " → ", options: .backwards), arrow.lowerBound > space else { return nil }
        let question = rest[rest.index(after: space)..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
        var choice = String(rest[arrow.upperBound...])
        var card: Int?
        if choice.hasSuffix("）"), let open = choice.range(of: "（卡片 #", options: .backwards) {
            card = Int(choice[open.upperBound...].dropLast())
            if card != nil { choice = String(choice[..<open.lowerBound]) }
        }
        choice = choice.trimmingCharacters(in: .whitespaces)
        guard !question.isEmpty, !choice.isEmpty else { return nil }
        return Entry(date: date, question: question, choice: choice, card: card)
    }

    /// `text` with the decision at the top of its task's section; the heading and the section
    /// are added when missing. The same question under the same task replaces its earlier
    /// line, so a changed mind doesn't leave two answers.
    static func adding(_ entry: Entry, under rule: String, to text: String) -> String {
        let rule = flat(rule)
        var lines = text.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if lines.isEmpty { lines = [heading, "", preface] }
        let title = "## \(rule)"
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == title }) else {
            return (lines + ["", title, "", line(entry)]).joined(separator: "\n") + "\n"
        }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
        var section = lines[(start + 1)..<end].filter { parse($0)?.question != flat(entry.question) }
        while section.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { section.removeFirst() }
        while section.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { section.removeLast() }
        let rebuilt = ["", line(entry)] + section + (end < lines.count ? [""] : [])
        lines.replaceSubrange((start + 1)..<end, with: rebuilt)
        return lines.joined(separator: "\n") + "\n"
    }

    static func entries(under rule: String, in text: String) -> [Entry] {
        let lines = text.components(separatedBy: "\n")
        let title = "## \(flat(rule))"
        guard let start = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == title }) else { return [] }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("## ") } ?? lines.count
        return lines[(start + 1)..<end].compactMap(parse)
    }

    /// The decision on record that bears on a card: the one its sender names in `about`
    /// (`marker`), or the one made on this very question before.
    static func precedent(title: String, about: String?, rule: String?, in text: String) -> Precedent? {
        let made = rule.map { entries(under: $0, in: text) } ?? []
        for line in (about ?? "").split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix(marker) else { continue }
            let named = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            guard !named.isEmpty else { continue }
            let entry = made.first { named.contains($0.choice) || named.contains($0.question) }
            return Precedent(text: named, date: entry.map { short($0.date) })
        }
        guard let same = made.first(where: { $0.question == flat(title) }) else { return nil }
        return Precedent(text: same.choice, date: short(same.date))
    }

    private static let recordLock = NSLock()

    /// Writes the decision into the file. False when it couldn't be written.
    static func record(_ entry: Entry, under rule: String, in file: URL = file) -> Bool {
        recordLock.lock()
        defer { recordLock.unlock() }
        do {
            let text: String
            do { text = try String(contentsOf: file, encoding: .utf8) }
            catch CocoaError.fileReadNoSuchFile { text = "" }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try adding(entry, under: rule, to: text).write(to: file, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    static func today(_ now: Date = Date()) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: now)
    }

    private static func short(_ date: String) -> String { String(date.dropFirst(5)) }

    /// One line, whatever the card's text had in it.
    private static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
