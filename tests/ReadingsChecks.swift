import Foundation

@main
struct ReadingsChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("clangnotch-readings-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let vault = root.appendingPathComponent("Vault")
        let folder = vault.appendingPathComponent("15 - Release Notes · 发布说明")
        let attachments = vault.appendingPathComponent("_attachments/release")
        let other = vault.appendingPathComponent("02 - Guides")
        for dir in [folder, attachments, other] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
        func write(_ url: URL, _ text: String) throws { try Data(text.utf8).write(to: url) }

        // The folder: two cards, its index, spec and Q&A book.
        try write(folder.appendingPathComponent("057 - Orbit API · 接口.md"),
                  "---\ntype: release\ncreated: 2026-12-06\n---\n\n# 057 · Orbit API · 接口\n\nbody\n")
        try write(folder.appendingPathComponent("058 - Atlas CLI · 命令行.md"),
                  "---\ntype: release\ncreated: 2026-12-07\n---\n\n# 058 · Atlas CLI\n\nbody\n")
        try write(folder.appendingPathComponent("T01 - Packaging · 专题：打包.md"),
                  "---\ncreated: 2026-10-20\n---\n# T01\n")
        for name in ["Release Notes MOC · 发布说明.md", "Release Notes Spec · 写作规范.md", "Release Notes QA · 答疑本.md"] {
            try write(folder.appendingPathComponent(name), "# index\n")
        }
        try write(folder.appendingPathComponent("notes.txt"), "not markdown")
        let shelf = ReadingShelf(taskId: "release-notes", folder: folder, vault: vault)
        let issues = shelf.issues()
        precondition(issues.map(\.title) == ["058 · Atlas CLI", "057 · Orbit API · 接口", "T01"],
                     "Issues are the folder's notes but its MOC, spec and Q&A, newest first by front matter `created`. Got \(issues.map(\.title))")
        precondition(issues[0].day == "2026-12-07")

        // A report folder without front matter: the date in the file name.
        let reports = root.appendingPathComponent("reports")
        try fm.createDirectory(at: reports, withIntermediateDirectories: true)
        try write(reports.appendingPathComponent("2026-11-29.md"), "# 财务周报 · 2026-11-29\n")
        try write(reports.appendingPathComponent("2026-12-06.md"), "# 财务周报 · 2026-12-06\n")
        let weekly = ReadingShelf(taskId: "weekly-report", folder: reports, vault: nil).issues()
        precondition(weekly.map(\.day) == ["2026-12-06", "2026-11-29"], "Reports go by the date in their name. Got \(weekly.map(\.day))")
        precondition(ReadingShelf(taskId: "none", folder: root.appendingPathComponent("missing"), vault: nil).issues().isEmpty)

        // The shelves `brief.json` lists, by their scheduler ids.
        let home = URL(fileURLWithPath: "/Users/demo")
        let listed = try JSONDecoder().decode(BriefConfig.self, from: Data(#"""
        {"shelves": [
            {"taskId": "release-notes", "folder": "~/Vault/15 - Release Notes · 发布说明", "vault": "~/Vault"},
            {"taskId": "weekly-report", "folder": "/srv/ledger-reports/reports"},
            {"taskId": "home-notes", "folder": "~", "vault": ""},
            {"taskId": "release-notes", "folder": "~/elsewhere"},
            {"taskId": "", "folder": "~/nameless"},
            {"taskId": "nowhere", "folder": ""}
        ]}
        """#.utf8))
        let shelves = ReadingShelf.shelves(from: listed.shelves, home: home)
        precondition(Set(shelves.keys) == ["release-notes", "weekly-report", "home-notes"],
                     "An entry without a task or a folder is not a shelf. Got \(shelves.keys.sorted())")
        precondition(shelves["release-notes"]?.folder.path == "/Users/demo/Vault/15 - Release Notes · 发布说明"
                     && shelves["release-notes"]?.vault?.path == "/Users/demo/Vault",
                     "~ is the home folder, and of two entries for one task the first counts")
        precondition(shelves["weekly-report"]?.folder.path == "/srv/ledger-reports/reports" && shelves["weekly-report"]?.vault == nil,
                     "A whole path stays as written; no vault is none")
        precondition(shelves["home-notes"]?.folder.path == "/Users/demo" && shelves["home-notes"]?.vault == nil)
        precondition(ReadingShelf.shelves(from: [], home: home).isEmpty, "No shelf unless the file lists one")

        // The rest of the file: every key is optional, and one of the wrong shape leaves the others.
        let config = try JSONDecoder().decode(BriefConfig.self, from: Data(#"""
        {"departments": {"treasury": ["ledger-reports", ""], "press": []},
         "closedWorkspaces": ["old-client-site", ""],
         "routineTitles": {"每周一 9 点 · 财务周报": "weekly-finance-report"},
         "shelves": "none"}
        """#.utf8))
        precondition(config.departments == ["treasury": ["ledger-reports"], "press": []] && config.closedWorkspaces == ["old-client-site"],
                     "An empty keyword is in every text: it is dropped")
        precondition(config.routineTitles == ["每周一 9 点 · 财务周报": "weekly-finance-report"] && config.shelves.isEmpty)
        let configFile = root.appendingPathComponent("brief.json")
        precondition(BriefConfig.load(from: configFile) == BriefConfig(), "No file: the defaults")
        try write(configFile, "{\"closedWorkspaces\": [\"old\"]")
        precondition(BriefConfig.load(from: configFile) == BriefConfig(), "A file cut short: the defaults")
        try write(configFile, "[1, 2]")
        precondition(BriefConfig.load(from: configFile) == BriefConfig(), "Not an object: the defaults")
        try write(configFile, "{\"closedWorkspaces\": [\"old\"], \"later\": true}")
        precondition(BriefConfig.load(from: configFile).closedWorkspaces == ["old"] && BriefConfig.load(from: configFile).shelves.isEmpty,
                     "A key the app doesn't know is passed over")
        precondition(BriefConfig().departments.isEmpty && BriefConfig().closedWorkspaces.isEmpty
                     && BriefConfig().routineTitles.isEmpty && BriefConfig().shelves.isEmpty)

        // Front matter.
        let split = ReadingDocument.splitFrontMatter("---\ntype: note\nsources: \"订阅列表 80 条\"\n---\n\n# Title\n")
        precondition(split.fields["sources"] == "订阅列表 80 条" && split.body == "\n# Title\n")
        precondition(ReadingDocument.splitFrontMatter("# No front matter\n---\n").body == "# No front matter\n---\n")

        let windows = other.appendingPathComponent("跨平台.md")
        try write(windows, "---\r\ncreated: 2026-11-28\r\n---\r\n\r\n# 双行结束符\r\n")
        let issue = ReadingIssue(url: windows)
        precondition(issue.title == "双行结束符" && issue.day == "2026-11-28")

        // Links, embeds and pictures.
        let svg = attachments.appendingPathComponent("012-diagram.svg")
        try write(svg, "<svg/>")
        let diagrams = folder.appendingPathComponent("diagrams")
        try fm.createDirectory(at: diagrams, withIntermediateDirectories: true)
        try write(diagrams.appendingPathComponent("flow chart.png"), "png")
        let linked = other.appendingPathComponent("Style Guide · 写法总览.md")
        try write(linked, "# 写法总览\n")
        let twin = "同名简报.md"
        for dir in [folder, other] { try write(dir.appendingPathComponent(twin), "# 同名") }
        let index = VaultIndex(vault: vault)
        func same(_ a: URL?, _ b: URL) -> Bool { a?.resolvingSymlinksInPath().path == b.resolvingSymlinksInPath().path }
        precondition(same(index.find("012-diagram.svg"), svg))
        precondition(same(index.find("Style Guide · 写法总览"), linked))
        precondition(same(index.find("02 - Guides/Style Guide · 写法总览.md"), linked))
        precondition(index.find("nowhere") == nil)
        for dir in [folder, other] {
            precondition(same(index.find(dir.lastPathComponent + "/同名简报"), dir.appendingPathComponent(twin)),
                         "An explicit vault folder must decide between two notes with the same name")
        }

        let note = folder.appendingPathComponent("058 - Atlas CLI · 命令行.md")
        let source = """
        ---
        created: 2026-12-07
        ---
        # 058
        > 索引：[[Release Notes MOC · 发布说明]]，对照 [[024 - Prism Web · 前端|Prism]]
        | 灵感 | 映射 |
        |---|---|
        | 见 [[Style Guide · 写法总览\\|写法]] | 调研 |
        ![[012-diagram.svg|700]]
        ![[missing.png]]
        ![流程](diagrams/flow%20chart.png)
        ![远程](https://example.com/a.png)
        `[[not a link]]` and [[Heading#节|跳到节]]
        上周见 [上一期](2026-11-20.md)，[外面](https://example.com/x.md)
        ```
        [[inside code]]
        ```
        """
        let prepared = ReadingDocument.prepare(source, at: note, find: index.find)
        precondition(!prepared.contains("created:"), "Front matter is not part of the page")
        precondition(prepared.contains("[Release Notes MOC · 发布说明](wh-note:Release%20Notes%20MOC%20%C2%B7%20"),
                     "A [[link]] becomes a wh-note: link. Got:\n\(prepared)")
        precondition(prepared.contains("[Prism](wh-note:024%20-%20Prism%20Web"), "[[target|alias]] shows the alias")
        precondition(prepared.contains("| 见 [写法](wh-note:Style%20Guide%20%C2%B7%20%E5%86%99%E6%B3%95%E6%80%BB%E8%A7%88"),
                     "In a table, [[target\\|alias]] keeps the table's cells. Got:\n\(prepared)")
        precondition(prepared.contains("![012-diagram](wh-file:///") && prepared.contains("012-diagram.svg#w=700)"),
                     "![[embed|width]] becomes a picture served from the vault, with its width. Got:\n\(prepared)")
        precondition(prepared.contains("*missing.png*"), "An embed that isn't there says its name")
        precondition(prepared.contains("![流程](wh-file:///") && prepared.contains("diagrams/flow%20chart.png)"),
                     "A relative picture is found next to the note. Got:\n\(prepared)")
        precondition(prepared.contains("![远程](https://example.com/a.png)"), "Web pictures stay as they are")
        precondition(prepared.contains("`[[not a link]]`") && prepared.contains("[[inside code]]"),
                     "Code is left alone")
        precondition(prepared.contains("[跳到节](wh-note:Heading%23%E8%8A%82)"))
        precondition(prepared.contains("[上一期](wh-note:2026-11-20.md)"),
                     "A relative .md link opens that note in the reading room. Got:\n\(prepared)")
        precondition(prepared.contains("[外面](https://example.com/x.md)"), "Web links stay as they are")

        // Only a click opens anything; wh-file is never opened.
        let page = URL(string: "about:blank")!, web = URL(string: "https://example.com")!
        let file = URL(string: ReadingDocument.fileAddress(svg))!
        precondition(ReadingDocument.route(page, clicked: false) == .load)
        precondition(ReadingDocument.route(web, clicked: true) == .browser)
        precondition(ReadingDocument.route(web, clicked: false) == .ignore,
                     "A navigation the reader didn't click (a note's meta refresh) must not open the browser")
        precondition(ReadingDocument.route(URL(string: "wh-note:Heading%23%E8%8A%82")!, clicked: true) == .note("Heading"))
        precondition(ReadingDocument.route(URL(string: "wh-note:Heading")!, clicked: false) == .ignore)
        precondition(ReadingDocument.route(file, clicked: true) == .ignore,
                     "A wh-file: link in a note must not open files: it serves pictures only")
        precondition(ReadingDocument.route(URL(string: "file:///Applications/Calculator.app")!, clicked: true) == .ignore)

        // Reading the links back.
        precondition(ReadingDocument.noteName(of: URL(string: "wh-note:Heading%23%E8%8A%82")!) == "Heading")
        precondition(ReadingDocument.noteName(of: URL(string: "wh-note:Style%20Guide%20%C2%B7%20%E5%86%99%E6%B3%95%E6%80%BB%E8%A7%88")!)
                     == "Style Guide · 写法总览")
        precondition(ReadingDocument.noteName(of: URL(string: "https://example.com")!) == nil)
        let address = ReadingDocument.fileAddress(svg)
        precondition(ReadingDocument.filePath(of: URL(string: address + "#w=700")!) == svg.path,
                     "A wh-file: address names its file, width or not")
        print("PASS: readings — issues, shelves and the rest of brief.json, front matter, links, embeds and pictures")
    }
}
