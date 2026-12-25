import Foundation

/// Red is for what the user has to act on; news, a finish and work that goes on by itself get the
/// ordinary message box (the user, 2026-12-24). Every line here is made up, in the shapes the agents
/// really close with.
@main
struct WhoseTurnChecks {
    static func reply(_ line: String) -> String { "登录页改好了，两处测试也过了。\n\n" + line + "\n" }

    static func claude(_ line: String, box: [String: Any]? = nil, from kind: ClaudeOrigin.Kind? = nil) -> ClaudeCodeState {
        var state = ClaudeCodeState()
        state.recentMessages = [ClaudeMessage(role: .assistant, text: reply(line))]
        state.inputRequests = [ClaudeInputRequest.wrapUp(id: "box", input: box)].compactMap(\.self)
        if let kind { state.origin = ClaudeOrigin(kind: kind, prompt: "跑一遍", startedBy: nil) }
        return state
    }

    /// Whether a transcript holds a tool call, each agent's as it writes one.
    static func checkTranscripts() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("whose-turn-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func isChat(_ agent: AgentKind, _ lines: String...) -> Bool {
            try! Data(lines.joined(separator: "\n").utf8).write(to: file)
            return SessionStanding.isChat(file, of: agent)
        }
        let quoted = #"{"type":"user","message":{"role":"user","content":"\"type\":\"tool_use\", \"function_call\", \"tool_calls\":[{"}}"#
        for agent in [AgentKind.claude, .codex, .gemini] {
            precondition(isChat(agent) && isChat(agent, quoted), "Nothing used yet, and a call only quoted in a message")
        }
        precondition(!isChat(.claude, quoted, #"{"message":{"content":[{"type":"tool_use","id":"t1","name":"Bash"}]}}"#))
        precondition(!isChat(.codex, quoted, #"{"payload":{"type":"function_call","name":"exec_command"}}"#)
                     && !isChat(.codex, #"{"payload":{"type":"custom_tool_call","name":"apply_patch"}}"#))
        precondition(!isChat(.gemini, quoted, #"{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"view_file"}]}"#)
                     && isChat(.gemini, #"{"type":"PLANNER_RESPONSE","tool_calls":[]}"#))
        // Read in pieces of 256 KB: one that lies across two is found all the same.
        let call = #""type":"tool_use""#
        for before in [256 * 1024 - call.utf8.count, 256 * 1024 - 5, 256 * 1024] {
            precondition(!isChat(.claude, String(repeating: "x", count: before) + call))
        }
        precondition(!SessionStanding.isChat(file.appendingPathExtension("gone"), of: .claude), "Unread, a question still counts")
    }

    static func main() {
        let yours = [
            "没收尾：卡在登录，请你登录后我接着做。", "没收尾：你登录后我接着导出。", "没收尾：你说「可以」，我就放上去。",
            "没收尾：权限被拦，无法继续。", "没收尾：还差配图、排版等三处没改。", "没收尾：麻烦你先登录，之后我继续。",
            "没收尾：由你决定，我接着做别的。", "没收尾：初稿做完，再请你定标题。", "没收尾：还没提交。", "**没收尾**",
            "没收尾：等你和 Codex 都看完，我接着合。", "没收尾：等确认后我接着推送。", "没收尾：还差登录，登录后继续。",
            "没收尾：确认后我接着部署。", "没收尾：需要授权才能继续。", "没收尾：等付款。", "没收尾：网页还没上线，等审批通过后自动发布。",
            "没收尾：两版都在这里，先做哪一版？定了我就接着做。", "要我现在推送吗？", "要上线吗？回「上线」或「先不上线」。",
            "没收尾：需要手动登录才能继续。", "没收尾：需要在 Chrome 里手动登录，我才能继续。", "没收尾：还要在 GitHub Desktop 里授权一次，我接着推送。",
            "没收尾：Chrome 没登录，登录好了我接着抓。", "没收尾：选一版，我接着做。",
            "没收尾：要在手机上点允许，然后我继续。", "没收尾：账号还没充值，充好我接着跑。", "没收尾：第三张图要人工核对，核对完我接着排。",
            "没收尾：流水线还在跑，你那边点一下合并就行。", "没收尾：你不用改文件，把线插上就行，插上后我接着装。",
            "没收尾：回「继续」，我接着做第三步。", "没收尾：点「允许」后自动继续。", "没收尾：定了用哪版我接着排。",
            "没收尾：要在系统设置里打开麦克风，我接着测。", "没收尾：需要重启一次电脑，我接着验。",
            "没收尾：验证码会发到你手机上，收到后发我，我接着登。", "没收尾：剩下两页留给你，我接着写别的。",
            "没收尾：页面还在本地，你看过了再上线。",
            // What is left as a list under it, and the next-step box's question written out once more.
            "没收尾：两处改好了，还剩两件：\n\n- **首图**：建议换，等你决定用哪张。\n- 旧版：不用清。",
            "没收尾：测试在跑，跑完我把结果给你。\n\n要不要顺手清掉旧版？",
        ]
        let itsOwn = [
            "没收尾：还剩核对，你不用操作。", "没收尾：测试在跑，跑完我把结果给你。", "没收尾：等 Codex 交回，我接着核对，不需要你决定什么。",
            "没收尾：等审稿回来，再请你定标题。", "没收尾：剩下的都由我接着做，做完再给你看。", "没收尾：正在等 Codex 确认数字，我接着写报告。",
            "没收尾：第二批图还在画，画完我接着排版。", "没收尾：明早 8 点自动再跑一次。", "**没收尾：下一步我接着做第三节。**",
            "没收尾：测试在跑，跑完我再手动核对一遍。", "没收尾：明天 9:00 的任务会自动补，不用手动处理。", "没收尾：正在等 Neon 确认字数，我接着排版。",
            "没收尾：还差登录页没改，我接着改。", "没收尾：等 Codex 交稿，我核对完给你看，你定了再印。",
            "没收尾：导出还在跑，跑完发到你邮箱。", "没收尾：两组都在跑，跑完我再把图交给你选。",
            "没收尾：你的主页还在部署，部署完我核一遍。", "没收尾：手机宽度还没核对，我接着核。",
            "没收尾：正文排好了，还剩两件：\n- 目录：我接着做。\n- 封底：现在不用做。",
        ]
        let over = ["收尾了：两处都改好，已推送。", "**收尾了**", "收尾了：已推送。要不要顺手清掉旧版？", "原因是端口被占了。",
                    // Until 2026-12-24 a question under it had two finished turns in three with a box red.
                    "收尾了：两处都改好，已推送。\n\n要不要顺手清掉旧版？", "**收尾了：两处都改好。**\n\n- 清掉旧版：不急，下次再说。",
                    "没收尾的那几条也写进去了。"]

        // The three agents read it alike.
        func standings(_ line: String) -> [SessionStanding] {
            var codex = CodexState(), gemini = GeminiState()
            codex.lastAgentMessage = reply(line)
            gemini.lastAnswer = reply(line)
            return [claude(line).standing, codex.standing, gemini.standing]
        }
        for line in yours {
            precondition(standings(line) == [.asked, .asked, .asked], "The user's: red until they have dealt with it. \(line)")
        }
        for line in itsOwn {
            precondition(standings(line) == [.done, .done, .done], "The agent's own: an ordinary message box. \(line)")
            precondition(claude(line).result?.hasPrefix("没收尾") == true && !claude(line).isSettled,
                         "Its row still says how it stands, and 关闭所有已收尾的 leaves it. \(line)")
        }
        for line in over {
            precondition(standings(line) == [.done, .done, .done], "Done, and nothing asked. \(line)")
        }
        precondition(SessionStanding.ending(of: reply("没收尾：还剩两件：\n\n- **首图**：等你看 [样稿](a.png)\n- `old.css`：不用清。"))
                     == .open("没收尾：还剩两件：首图：等你看 样稿；old.css：不用清。"), "What is left is said in one line, without Markdown")
        precondition(SessionStanding.ending(of: reply("收尾了：都改好了。\n要清掉旧版吗？")) == .finished
                     && SessionStanding.ending(of: "提交说明：\n```\n要不要清掉旧版？\n```") == .plain, "The last line of a code block asks nothing")
        precondition(SessionStanding.ending(of: reply("没收尾：还剩封底。\n\n封底要放照片吗？")) == .open("封底要放照片吗？"), "...or the question under it")
        for quoted in ["- 没收尾：等你登录。\n- 收尾了：都改好了。", "> 收尾了：都改好了。", "```\n收尾了：都改好了。\n```"] {
            precondition(SessionStanding.ending(of: reply("两种写法：\n\n\(quoted)\n\n要按这版改规则吗？")) == .open("要按这版改规则吗？")
                         && SessionStanding.ending(of: reply("两种写法：\n\n\(quoted)")) == .plain, "Said as an example, it is no status")
        }
        // A chat has used no tool: a question it closes on is only talk (one stood red, the user, 2026-12-24).
        let talk = ["说好看一集就睡，这都第三季了，对吧？？", "这首歌是原版，还是翻唱的？", "Hello！有什么想聊的？"]
        for line in talk {
            var said = claude(line), codex = CodexState(), gemini = GeminiState()
            said.isChat = true
            codex.isChat = true
            codex.lastAgentMessage = reply(line)
            gemini.isChat = true
            gemini.lastAnswer = reply(line)
            precondition([said.standing, codex.standing, gemini.standing] == [.done, .done, .done], "Talk waits on nobody. \(line)")
            precondition(CompletedTurn(sessionId: "s", answer: reply(line), elapsed: nil, inChat: true).leftOpen == nil)
            precondition(standings(line) == [.asked, .asked, .asked], "Where work was done, the same question is asked. \(line)")
            said.isChat = false
            precondition(said.standing == .asked, "Its first tool ends the chat")
        }
        var chat = claude("没收尾：等你登录。")
        chat.isChat = true
        precondition(chat.standing == .asked, "没收尾 is said of work, in a chat too")
        checkTranscripts()

        // Rather red than missed: needing them outweighs going on.
        precondition(standings("没收尾：测试还在跑，另外等你登录。") == [.asked, .asked, .asked])

        // The desktop app's next-step box: after 收尾了 it only offers something further.
        let box: [String: Any] = ["ask": "接下来做哪一项？", "actions": [["label": "清掉旧版", "line": "只删上个月的，不动配置"], ["label": "先不用"]]]
        let offered = claude("收尾了：两处都改好，已推送。", box: box)
        for said in [offered, claude("收尾了：两处都改好，已推送。\n\n接下来做哪一项？", box: box)] {
            precondition(said.standing == .done && !said.isAwaitingInput && !said.endsOnNextStep && said.isSettled,
                         "收尾了 with a box waits on nobody")
        }
        precondition(offered.nextStep?.questions.first?.options.map(\.description) == ["只删上个月的，不动配置", ""],
                     "...and its page still has the box, with what each button leads to")
        for line in ["没收尾：等你定。", "没收尾：测试在跑，跑完我把结果给你。", "都核对过了。"] {
            let asked = claude(line, box: box)
            precondition(asked.standing == .asked && asked.endsOnNextStep && asked.result == "接下来做哪一项？",
                         "Any other turn's box asks. \(line)")
        }
        var withdrawn = claude("没收尾：测试在跑，跑完我把结果给你。", box: box)
        withdrawn.inputRequests[0].withdrawn = true
        precondition(withdrawn.standing == .done && withdrawn.nextStep == nil, "撤案 takes the box away")

        // A program's run leaves things to the program.
        precondition(claude("没收尾：等你登录。", from: .program).standing == .done && claude("没收尾：等你登录。", from: .scheduled).standing == .asked)
        var thread = CodexState(isProgram: true)
        thread.lastAgentMessage = reply("没收尾：等你登录。")
        precondition(thread.standing == .done, "codex exec: the same")

        // Whatever a reply says, a permission or a question in the middle of a turn is the user's.
        var stopped = claude("收尾了：已推送。")
        stopped.needsPermission = true
        precondition(stopped.standing == .blocked)
        print("WhoseTurnChecks: \(yours.count) lines for the user, \(itsOwn.count + over.count + talk.count) that wait on nobody")
    }
}
