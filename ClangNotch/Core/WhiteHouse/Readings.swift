import Foundation

/// Where a scheduled task leaves what it writes for reading: its folder of cards, notes or
/// reports, and which files there are its issues rather than the folder's index or spec.
struct ReadingShelf: Equatable, Identifiable {
    let taskId: String
    let folder: URL
    /// The Obsidian vault the folder is in, for `[[links]]` and `![[embeds]]`; the notes'
    /// own folder otherwise.
    let vault: URL?

    var id: String { taskId }

    /// The tasks that write something to read, by scheduler id, as `brief.json` lists them:
    /// `~` in a path is `home`. An entry without a task or a folder is left out, and of two for
    /// one task the first counts. A task that moves its folder has to be moved in the file too.
    static func shelves(from entries: [BriefConfig.Shelf],
                        home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: ReadingShelf] {
        func place(_ path: String) -> URL {
            if path == "~" { return home }
            return path.hasPrefix("~/") ? home.appendingPathComponent(String(path.dropFirst(2))) : URL(fileURLWithPath: path)
        }
        let shelves = entries.filter { !$0.taskId.isEmpty && !$0.folder.isEmpty }.map {
            ReadingShelf(taskId: $0.taskId, folder: place($0.folder), vault: $0.vault.flatMap { $0.isEmpty ? nil : place($0) })
        }
        return Dictionary(shelves.map { ($0.taskId, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The folder's index (MOC), writing spec and Q&A book are not issues.
    static func isIssue(_ name: String) -> Bool {
        guard name.hasSuffix(".md") else { return false }
        return !["MOC", "Spec", "QA ·", "写作规范", "答疑本"].contains { name.contains($0) }
    }

    /// When an issue here was last written, to tell a run that left something from one that
    /// only started (`RoutineOutcome`). nil for a folder with no issue.
    func lastWritten() -> Date? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                                                                  options: [.skipsHiddenFiles])) ?? []
        return files.filter { Self.isIssue($0.lastPathComponent) }
            .compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }

    /// Newest first: by the day it was written, then by file name (the cards' numbers).
    func issues() -> [ReadingIssue] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey],
                                                 options: [.skipsHiddenFiles])) ?? []
        return files.filter { Self.isIssue($0.lastPathComponent) }
            .map { ReadingIssue(url: $0) }
            .sorted { ($0.day, $0.url.lastPathComponent) > ($1.day, $1.url.lastPathComponent) }
    }
}

/// One card, note or report: its title and the day it was written.
struct ReadingIssue: Equatable, Identifiable {
    let url: URL
    let title: String
    /// yyyy-MM-dd: the front matter's `created`, a date in the file name, or the file's own.
    let day: String

    var id: String { url.path }

    init(url: URL) {
        self.url = url
        let head = Self.head(of: url)
        let name = url.deletingPathExtension().lastPathComponent
        let split = ReadingDocument.splitFrontMatter(head)
        title = split.body.split(separator: "\n", omittingEmptySubsequences: false)
            .first { $0.hasPrefix("# ") }
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) } ?? name
        if let created = split.fields["created"], created.count >= 10 {
            day = String(created.prefix(10))
        } else if let range = name.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) {
            day = String(name[range])
        } else {
            let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            day = formatter.string(from: created)
        }
    }

    /// The first 4 KB: enough for the front matter and the title.
    private static func head(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 4096)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

/// A note made ready for the reading room: front matter off, Obsidian's `[[links]]` as
/// `wh-note:` links, images as `wh-file:` addresses the reading room serves from disk.
enum ReadingDocument {
    static let noteScheme = "wh-note"
    static let fileScheme = "wh-file"

    static func splitFrontMatter(_ text: String) -> (fields: [String: String], body: String) {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard text.hasPrefix("---\n") else { return ([:], text) }
        let rest = text.dropFirst(4)
        guard let end = rest.range(of: "\n---\n") ?? (rest.hasSuffix("\n---") ? rest.range(of: "\n---", options: .backwards) : nil)
        else { return ([:], text) }
        var fields: [String: String] = [:]
        for line in rest[..<end.lowerBound].split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            fields[key] = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return (fields, String(rest[end.upperBound...]))
    }

    /// `find` turns a file name into the file, for `![[embeds]]` and bare `[[links]]`.
    static func prepare(_ markdown: String, at note: URL, find: (String) -> URL?) -> String {
        let folder = note.deletingLastPathComponent()
        var out: [String] = []
        var fence: Substring?
        for line in splitFrontMatter(markdown).body.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " || $0 == ">" }
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
                out.append(String(line))
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = trimmed.prefix(3)
                out.append(String(line))
                continue
            }
            out.append(rewrite(String(line), folder: folder, find: find))
        }
        return out.joined(separator: "\n")
    }

    private static let embed = try! NSRegularExpression(pattern: #"!\[\[([^\]|]+?)(?:\\?\|([^\]]*))?\]\]"#)
    private static let wiki = try! NSRegularExpression(pattern: #"\[\[([^\]|]+?)(?:\\?\|([^\]]*))?\]\]"#)
    private static let image = try! NSRegularExpression(pattern: #"!\[([^\]]*)\]\(([^)\s]+)\)"#)
    private static let noteLink = try! NSRegularExpression(pattern: #"(?<!!)\[([^\]]*)\]\(([^)\s:#]+\.md)(?:#[^)\s]*)?\)"#)
    private static let imageTypes: Set<String> = ["png", "jpg", "jpeg", "gif", "svg", "webp", "avif", "bmp"]

    /// One line outside code: inline code spans are left as they are.
    private static func rewrite(_ line: String, folder: URL, find: (String) -> URL?) -> String {
        let parts = line.components(separatedBy: "`")
        return parts.enumerated().map { index, part in
            index % 2 == 1 ? part : rewriteText(part, folder: folder, find: find)
        }.joined(separator: "`")
    }

    private static func rewriteText(_ text: String, folder: URL, find: (String) -> URL?) -> String {
        guard text.contains("[") else { return text }
        var text = replace(embed, in: text) { groups in
            let target = (groups[0] ?? "").trimmingCharacters(in: .whitespaces)
            let ext = (target as NSString).pathExtension.lowercased()
            guard imageTypes.contains(ext) else { return link(target, label: groups[1]) }
            guard let file = find(target) else { return "*\(escape(target))*" }
            let width = Int(groups[1]?.trimmingCharacters(in: .whitespaces) ?? "").map { "#w=\($0)" } ?? ""
            return "![\(escape((target as NSString).deletingPathExtension))](\(fileAddress(file))\(width))"
        }
        text = replace(image, in: text) { groups in
            let source = groups[1] ?? ""
            guard !source.contains(":"), !source.hasPrefix("#") else { return nil }
            let path = source.removingPercentEncoding ?? source
            let file = folder.appendingPathComponent(path).standardizedFileURL
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            return "![\(groups[0] ?? "")](\(fileAddress(file)))"
        }
        // `[上周](2026-11-20.md)`: a note beside this one, opened here like a [[link]].
        text = replace(noteLink, in: text) { groups in
            let path = groups[1] ?? ""
            return link(((path.removingPercentEncoding ?? path) as NSString).lastPathComponent, label: groups[0])
        }
        return replace(wiki, in: text) { groups in link(groups[0] ?? "", label: groups[1]) }
    }

    private static func link(_ target: String, label: String?) -> String {
        let target = target.trimmingCharacters(in: .whitespaces)
        let shown = label.map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
            ?? target.components(separatedBy: "#").first ?? target
        return "[\(escape(shown))](\(noteScheme):\(encode(target)))"
    }

    static func fileAddress(_ file: URL) -> String {
        "\(fileScheme)://\(encode(file.path))"
    }

    /// The note a `wh-note:` link names, without its `#heading`.
    static func noteName(of url: URL) -> String? {
        guard url.scheme == noteScheme else { return nil }
        let raw = url.absoluteString.dropFirst(noteScheme.count + 1)
        let name = (String(raw).removingPercentEncoding ?? String(raw)).components(separatedBy: "#")[0]
        return name.isEmpty ? nil : name
    }

    enum Route: Equatable { case load, note(String), browser, ignore }

    /// What a navigation in the page does. Only a click opens anything: a note's own HTML
    /// (a meta refresh, say) never sends the reader elsewhere, and `wh-file:` is for pictures, never opened.
    static func route(_ url: URL, clicked: Bool) -> Route {
        if url.scheme == "about" { return .load }
        guard clicked else { return .ignore }
        if let name = noteName(of: url) { return .note(name) }
        return ["http", "https", "mailto"].contains(url.scheme ?? "") ? .browser : .ignore
    }

    /// The file a `wh-file:` address names.
    static func filePath(of url: URL) -> String? {
        guard url.scheme == fileScheme else { return nil }
        let raw = url.absoluteString.dropFirst(fileScheme.count + 3).components(separatedBy: "#")[0]
        return raw.removingPercentEncoding
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "/-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
    }

    /// Replaces each match by what `make` returns from its groups; nil keeps the match.
    private static func replace(_ regex: NSRegularExpression, in text: String, make: ([String?]) -> String?) -> String {
        let ns = text as NSString
        var result = ""
        var last = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let groups = (1..<match.numberOfRanges).map { i -> String? in
                let r = match.range(at: i)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            result += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            result += make(groups) ?? ns.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return result + ns.substring(from: last)
    }
}

/// Every file in a vault by name, for `[[links]]` and `![[embeds]]` that give only a name.
struct VaultIndex {
    private var byName: [String: URL] = [:]
    private var byStem: [String: URL] = [:]

    init(vault: URL?) {
        guard let vault,
              let walker = FileManager.default.enumerator(at: vault, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants, .producesRelativePathURLs])
        else { return }
        for case let url as URL in walker {
            let name = url.lastPathComponent
            if name == "node_modules" || name == ".trash" { walker.skipDescendants(); continue }
            let path = url.relativePath
            let url = url.absoluteURL
            byName[path] = url
            byName[name] = byName[name] ?? url
            if url.pathExtension == "md" {
                let stem = url.deletingPathExtension().lastPathComponent
                byStem[stem] = byStem[stem] ?? url
            }
        }
    }

    /// `name` as written in the link: a file name, a note's name without `.md`, or a path in
    /// the vault ending in either.
    func find(_ name: String) -> URL? {
        if name.contains("/"), let exact = byName[name] ?? byName[name + ".md"] { return exact }
        let last = (name as NSString).lastPathComponent
        return byName[last] ?? byStem[last] ?? byStem[(last as NSString).deletingPathExtension]
    }
}
