import Foundation

/// A reply's Markdown cut into the pieces the 세션 화면 draws one under another (`ReplyText`):
/// what the agents write in their final replies, no more.
enum ReplyBlock: Equatable {
    case heading(String, level: Int)
    case paragraph(String)
    /// `mark`: the bullet, or the number as written; empty for an item's later paragraphs.
    case item(String, mark: String, depth: Int)
    case quote(String)
    case code(String)
    /// The first row heads it.
    case table([[String]])
    case rule

    static func blocks(of reply: String) -> [ReplyBlock] {
        let lines = reply.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var blocks: [ReplyBlock] = []
        /// The open list's indents, the outermost first.
        var indents: [Int] = []
        /// The line before was blank: what follows starts a piece of its own.
        var apart = true
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let text = line.trimmingCharacters(in: .whitespaces)
            let indent = Self.indent(of: line)
            index += 1
            guard !text.isEmpty else { apart = true; continue }
            defer { apart = false }

            if text.hasPrefix("```") || text.hasPrefix("~~~") {
                let fence = String(text.prefix(3))
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(dropping(indent, from: lines[index]))
                    index += 1
                }
                index += 1
                blocks.append(.code(code.joined(separator: "\n")))
            } else if text.hasPrefix("|"), index < lines.count, isTableRule(lines[index]) {
                var rows = [cells(of: text)]
                index += 1
                while index < lines.count, lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                    rows.append(cells(of: lines[index].trimmingCharacters(in: .whitespaces)))
                    index += 1
                }
                blocks.append(.table(rows))
                indents = []
            } else if isRule(text) {
                blocks.append(.rule)
                indents = []
            } else if let (level, title) = heading(text) {
                blocks.append(.heading(title, level: level))
                indents = []
            } else if text.hasPrefix(">") {
                let said = text.drop { $0 == ">" || $0 == " " }
                if !apart, case .quote(let before) = blocks.last {
                    blocks[blocks.count - 1] = .quote(before + "\n" + said)
                } else {
                    blocks.append(.quote(String(said)))
                }
            } else if let (mark, said) = item(text) {
                while let last = indents.last, indent < last { indents.removeLast() }
                if indents.last != indent { indents.append(indent) }
                blocks.append(.item(said, mark: mark, depth: indents.count - 1))
            } else if indent > 0, !indents.isEmpty {
                // Under its item: the same paragraph's next line, or a further paragraph of it.
                if !apart, case .item(let before, let mark, let depth) = blocks.last {
                    blocks[blocks.count - 1] = .item(before + "\n" + text, mark: mark, depth: depth)
                } else {
                    blocks.append(.item(text, mark: "", depth: indents.count - 1))
                }
            } else {
                indents = []
                if !apart, case .paragraph(let before) = blocks.last {
                    blocks[blocks.count - 1] = .paragraph(before + "\n" + text)
                } else {
                    blocks.append(.paragraph(text))
                }
            }
        }
        return blocks
    }

    /// Bold, code and links within a line.
    static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let written = settingBoldApart(settingTildesApart(settingAddressesApart(namingFiles(text))))
        guard var line = try? AttributedString(markdown: written, options: options) else {
            return AttributedString(text)
        }
        while let space = line.range(of: apartSpace) { line.removeSubrange(space) }
        return line
    }

    /// ChatGPT's own marks in a Codex reply: the file it made or read, which its skills for documents,
    /// sheets, slides and PDFs have it write in place of the name, becomes a link with the name. The
    /// others say nothing outside ChatGPT.
    static func namingFiles(_ text: String) -> String {
        guard text.contains(":codex-") else { return text }
        return text.replacing(codexMark) { mark in
            guard let path = mark.output.1 else { return "" }
            return "[\((String(path) as NSString).lastPathComponent)](<\(path)>)"
        }
    }
    private static let codexMark = #/:{1,3}codex-[a-z-]+(?:\[[^\]\n]*\])?\{(?:path="([^"\n]+)")?[^}\n]*\}/#

    /// The parser strikes out what lies between two single tildes and drops them (「涨 10~20%，跌
    /// 30~40%」 read 1020% and 3040%): only two on each side mean that. Not in code, nor in an address.
    private static func settingTildesApart(_ text: String) -> String {
        guard text.contains("~") else { return text }
        return text.components(separatedBy: "`").enumerated().map { place, piece in
            place.isMultiple(of: 2) ? piece.replacing(tilde) { $0.output == "~" ? "\\~" : String($0.output) } : piece
        }.joined(separator: "`")
    }
    private static let tilde = #/<https?:[^>]*>|\\~|~+/#

    /// The parser takes a bare web address up to the next space, and with it the Chinese right behind
    /// it (「在 https://example.com/a。下一步」): angle brackets say where it ends. Not in code, nor in
    /// a link as written.
    private static func settingAddressesApart(_ text: String) -> String {
        guard text.contains("://") else { return text }
        return text.components(separatedBy: "`").enumerated().map { place, piece in
            guard place.isMultiple(of: 2) else { return piece }
            return piece.replacing(address) { match in
                guard match.output.hasPrefix("http") else { return String(match.output) }
                var address = match.output
                // Chinese belongs to it where a name begins (…/文档.html), not right behind a word (…/a这一页).
                if let chinese = address.firstIndex(where: { !$0.isASCII }),
                   !"/=#?&-_".contains(address[address.index(before: chinese)]) { address = address[..<chinese] }
                func count(_ mark: Character) -> Int { address.filter { $0 == mark }.count }
                // The sentence's own marks aren't the address's.
                while let last = address.last, ".,:;?!'\"".contains(last) || last == ")" && count(")") > count("(") {
                    address.removeLast()
                }
                return "<\(address)>" + match.output.dropFirst(address.count)
            }
        }.joined(separator: "`")
    }
    private static let address = #/(?:\]\(|\[|<)?https?://[!-)+-;=-~\u{4E00}-\u{9FFF}]+/#

    /// A space nobody types, for `settingBoldApart`.
    private static let apartSpace = "\u{205F}"

    /// Markdown tells an opening `**` from a closing one by the characters around it, and next to
    /// Chinese punctuation it can't (「**结论：**可以」 kept its asterisks). A space outside each pair
    /// settles it; `inline` takes them out again.
    private static func settingBoldApart(_ text: String) -> String {
        guard text.contains("**") else { return text }
        var pieces = [""]
        var inCode = false
        var rest = text[...]
        while let character = rest.first {
            if character == "`" { inCode.toggle() }
            if !inCode, rest.hasPrefix("**") {
                pieces.append("")
                rest = rest.dropFirst(2)
            } else {
                pieces[pieces.count - 1].append(character)
                rest = rest.dropFirst()
            }
        }
        return pieces.dropFirst().enumerated().reduce(pieces[0]) { line, piece in
            let opens = piece.offset.isMultiple(of: 2)
            let paired = !opens || piece.offset + 2 < pieces.count
            return line + (!paired ? "**" : opens ? apartSpace + "**" : "**" + apartSpace) + piece.element
        }
    }

    private static func indent(of line: String) -> Int {
        var columns = 0
        for character in line {
            if character == " " { columns += 1 } else if character == "\t" { columns += 4 } else { break }
        }
        return columns
    }

    /// A fence inside a list is indented with it; its code isn't.
    private static func dropping(_ indent: Int, from line: String) -> String {
        String(line.dropFirst(min(indent, line.prefix { $0 == " " }.count)))
    }

    private static func isRule(_ text: String) -> Bool {
        let marks = text.filter { $0 != " " }
        return marks.count >= 3 && ["-", "*", "_"].contains { mark in marks.allSatisfy { String($0) == mark } }
    }

    private static func heading(_ text: String) -> (Int, String)? {
        let level = text.prefix { $0 == "#" }.count
        guard (1...6).contains(level), text.dropFirst(level).first == " " else { return nil }
        return (level, text.dropFirst(level).trimmingCharacters(in: .whitespaces))
    }

    private static func item(_ text: String) -> (String, String)? {
        let digits = text.prefix { $0.isASCII && $0.isNumber }
        let mark: String
        if (1...3).contains(digits.count), let dot = text.dropFirst(digits.count).first, dot == "." || dot == ")" {
            mark = digits + "."
        } else if let bullet = text.first, "-*+".contains(bullet) {
            mark = "•"
        } else {
            return nil
        }
        let rest = text.dropFirst(mark == "•" ? 1 : digits.count + 1)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let said = rest.trimmingCharacters(in: .whitespaces)
        for (box, drawn) in [("[ ] ", "☐"), ("[x] ", "☑"), ("[X] ", "☑")] where said.hasPrefix(box) {
            return (drawn, String(said.dropFirst(box.count)))
        }
        return (mark, said)
    }

    private static func isTableRule(_ line: String) -> Bool {
        line.contains("-") && line.contains("|") && line.allSatisfy { "|-: \t".contains($0) }
    }

    private static func cells(of row: String) -> [String] {
        var cells = [""]
        var escaped = false
        var inCode = false
        for character in row {
            if escaped {
                cells[cells.count - 1] += character == "|" ? "|" : "\\\(character)"
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|", !inCode {
                cells.append("")
            } else {
                if character == "`" { inCode.toggle() }
                cells[cells.count - 1].append(character)
            }
        }
        // The row opens with a bar, and closes with one as a rule.
        cells.removeFirst()
        if cells.last?.allSatisfy(\.isWhitespace) == true { cells.removeLast() }
        return cells.map {
            $0.replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<br/>", with: "\n")
                .trimmingCharacters(in: .whitespaces)
        }
    }
}

/// Where a link in a reply leads. The agents write a page's address, a conversation as `#local_…`
/// and a file by its path, mostly from the conversation's folder and often with a line number
/// after it (6,600 replies in 30 days, 2026-12-24).
enum ReplyLink: Equatable {
    case page(URL)
    /// One of the Claude app's conversations, by its id there.
    case conversation(String)
    case file(URL)
    /// Only the conversation's own app can show it: a terminal tab, a file that isn't here.
    case inApp

    init(_ url: URL, folders: [String], exists: (String) -> Bool = FileManager.default.fileExists(atPath:)) {
        if let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            self = .page(url)
            return
        }
        let written = url.isFileURL ? url.path : url.absoluteString.removingPercentEncoding ?? url.absoluteString
        if let id = written.wholeMatch(of: #/#(local_[\w-]+)/#)?.1 {
            self = .conversation(String(id))
            return
        }
        let path = (written as NSString).expandingTildeInPath
        // As written first: a name may hold a colon or a # of its own.
        for path in [path, path.replacing(#/(?::\d+){1,2}$|#[^/]*$/#, with: "")] where !path.isEmpty {
            for file in path.hasPrefix("/") ? [path] : folders.map({ $0 + "/" + path }) where exists(file) {
                self = .file(URL(fileURLWithPath: file))
                return
            }
        }
        self = .inApp
    }
}
