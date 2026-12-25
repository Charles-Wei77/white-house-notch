import Foundation

/// A reply as the 세션 화면 draws it, piece by piece, and where its links lead. Made-up text.
@main
struct ReplyBlockChecks {
    static func main() {
        let reply = """
        ## 改了什么
        登录页和
        设置页都改好了。

        1. **登录页**：按钮改成蓝色
           - 手机上也看过
             两种宽度都对
        2. 设置页

           顺手删了一行

        | 页面 | 状态 |
        |---|:---:|
        | 登录 | 好 |
        | `a|b` | 有 \\| 竖线<br>换行 |

        > 引用第一行
        > 第二行

        ```swift
        let a = 1

        // ## 不是标题
        ```
        - [x] 已测
        ---
        收尾了：都改好。
        """
        let expected: [ReplyBlock] = [
            .heading("改了什么", level: 2),
            .paragraph("登录页和\n设置页都改好了。"),
            .item("**登录页**：按钮改成蓝色", mark: "1.", depth: 0),
            .item("手机上也看过\n两种宽度都对", mark: "•", depth: 1),
            .item("设置页", mark: "2.", depth: 0),
            .item("顺手删了一行", mark: "", depth: 0),
            .table([["页面", "状态"], ["登录", "好"], ["`a|b`", "有 | 竖线\n换行"]]),
            .quote("引用第一行\n第二行"),
            .code("let a = 1\n\n// ## 不是标题"),
            .item("已测", mark: "☑", depth: 0),
            .rule,
            .paragraph("收尾了：都改好。"),
        ]
        let blocks = ReplyBlock.blocks(of: reply)
        for (n, pair) in zip(blocks, expected).enumerated() {
            precondition(pair.0 == pair.1, "Piece \(n + 1): got \(pair.0), expected \(pair.1)")
        }
        precondition(blocks.count == expected.count, "\(blocks.count) pieces, expected \(expected.count)")
        precondition(ReplyBlock.blocks(of: "") == [] && ReplyBlock.blocks(of: "| 不是表格 |") == [.paragraph("| 不是表格 |")])
        precondition(ReplyBlock.blocks(of: "```\n没关上") == [.code("没关上")], "A fence still being written")
        precondition(ReplyBlock.blocks(of: "2026. 年份不是序号\n#标签\n-5 度") == [.paragraph("2026. 年份不是序号\n#标签\n-5 度")])

        // Bold beside Chinese punctuation, which Markdown leaves with its asterisks.
        func plain(_ text: String) -> String { String(ReplyBlock.inline(text).characters) }
        func bold(_ text: String) -> [String] {
            ReplyBlock.inline(text).runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
                .map { String(ReplyBlock.inline(text)[$0.range].characters) }
        }
        precondition(plain("**结论：**可以上线。") == "结论：可以上线。" && bold("**结论：**可以上线。") == ["结论："])
        precondition(plain("先看**“登录页”**，再说") == "先看“登录页”，再说" && bold("先看**“登录页”**，再说") == ["“登录页”"])
        precondition(plain("用 `a ** b ** c` 算") == "用 a ** b ** c 算" && bold("用 `a ** b ** c` 算").isEmpty, "Not inside code")
        precondition(plain("2 ** 3 等于 8") == "2 ** 3 等于 8", "A lone pair of asterisks stays")
        // Two ranges in one line, which Markdown strikes through and joins into other numbers.
        for text in ["涨幅 10~20%，回撤 30~40%", "15:00~16:00，17:00~18:00", "从 3~5 天到 7~9 天", "~/a 和 ~/b", "跑 `a ~b~ c`，再 1~2 次，3~4 回"] {
            precondition(plain(text) == text.replacingOccurrences(of: "`", with: ""), "The tildes stay: \(plain(text))")
        }
        precondition(plain("~~旧的~~新的") == "旧的新的" && plain("已写成 \\~10") == "已写成 ~10", "Struck out and escaped as written")
        precondition(ReplyBlock.inline("见 [说明](docs/a.md)").runs.compactMap(\.link).map(\.absoluteString) == ["docs/a.md"])

        // A bare address ends before the Chinese behind it.
        func links(_ text: String) -> [String] { ReplyBlock.inline(text).runs.compactMap(\.link).map(\.absoluteString) }
        for (text, address) in [("在 https://example.com/a。下一步", "https://example.com/a"), ("（https://example.com/a）里有", "https://example.com/a"),
                                ("(见 https://example.com/a)。", "https://example.com/a"), ("看 https://example.com/x_(y)，再说", "https://example.com/x_(y)"),
                                ("**https://example.com/a**，好了", "https://example.com/a"), ("见 https://example.com/a?b=1#c.", "https://example.com/a?b=1#c"),
                                ("见https://example.com/a这一页", "https://example.com/a"),
                                // Chinese in the address itself.
                                ("开 http://localhost:80/左右对照.html。好了", URL(string: "http://localhost:80/左右对照.html")!.absoluteString)] {
            precondition(links(text) == [address], "\(text): \(links(text))")
            precondition(plain(text) == text.replacingOccurrences(of: "*", with: ""), "The text stays as written: \(plain(text))")
        }
        precondition(links("[https://example.com/a](https://example.com/b)。") == ["https://example.com/b"])
        precondition(links("1~2 次见 https://example.com/~a，3~4 次见 [b](https://example.com/~b)") == ["https://example.com/~a", "https://example.com/~b"])
        // The file a Codex skill made, in ChatGPT's own mark.
        let made = #":codex-file-citation{path="/work/报告 (终稿).docx" purpose="output"}"#
        precondition(plain("好了：\(made)") == "好了：报告 (终稿).docx" && links(made).map { URL(string: $0)?.path } == ["/work/报告 (终稿).docx"])
        precondition(plain(#"第一点:codex-annotation{id="1"}，第二点"#) == "第一点，第二点")
        precondition(links("跑 `curl https://example.com/a。` 就行").isEmpty && plain("跑 `curl https://example.com/a。`") == "跑 curl https://example.com/a。")

        // Links, from a conversation in /work/site or its worktree.
        let files: Set<String> = ["/work/site/docs/a.md", "/work/tree/docs/a.md", "/work/site/图 1.png", "/work/site/issue#12"]
        func leads(_ address: String, folders: [String] = ["/work/site"]) -> ReplyLink {
            ReplyLink(URL(string: address)!, folders: folders, exists: files.contains)
        }
        func file(_ path: String) -> ReplyLink { .file(URL(fileURLWithPath: path)) }
        precondition(leads("https://example.com/a?b=1#c") == .page(URL(string: "https://example.com/a?b=1#c")!))
        precondition(leads("#local_00000000-1111-4222-8333-444444444444") == .conversation("local_00000000-1111-4222-8333-444444444444"))
        precondition(leads("docs/a.md:12") == file("/work/site/docs/a.md") && leads("docs/a.md:12:3") == file("/work/site/docs/a.md"),
                     "A line number is not the file's name")
        precondition(leads("docs/a.md#L12") == file("/work/site/docs/a.md") && leads("issue%2312") == file("/work/site/issue#12"))
        precondition(leads("docs/a.md", folders: ["/work/tree", "/work/site"]) == file("/work/tree/docs/a.md"), "The worktree's own copy first")
        precondition(leads("%E5%9B%BE%201.png") == file("/work/site/图 1.png") && leads("/work/site/docs/a.md") == file("/work/site/docs/a.md"))
        precondition(leads("#terminal/3") == .inApp && leads("docs/gone.md") == .inApp, "What only the app can show opens the app")
        print("ReplyBlockChecks: \(blocks.count) pieces, links and bold")
    }
}
