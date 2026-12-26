<p align="center">
  <img src="icon.png" width="128" alt="白宫刘海图标">
</p>

<h1 align="center">白宫刘海</h1>

<p align="center">
  中文 · <a href="README.en.md">English</a>
</p>

<p align="center">
  Claude Code、Codex 和 Antigravity 在刘海里办事，要你拿主意的时候，递上来一张待签的法案。
</p>

<p align="center">
  <img src="assets/whitehouse-bill.png" width="100%" alt="一张待签法案从刘海落下，上面有「签署」按钮">
</p>

---

白宫刘海是 [ClangNotch](https://github.com/Clang-error/clangnotch) 的一个分支，从它的 1.5.0 beta 1 分出来。ClangNotch 让你在 Mac 的刘海里看到编程智能体正在做什么；这个分支在它上面加了一层「白宫」：你是总统，各个会话按部门归进内阁，等你决定的事都叫法案，早上起来有一份《总统每日简报》。

ClangNotch 那个版本的工具都在：剪贴板、分应用音量、电量、测速、媒体和耳机下拉条、音量亮度条。它们的说明见[上游当时的 README](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#features)。会话这一块改过，以本页为准：干完的会话不弹卡片，停在提问或 Claude 权限上的只再提醒一次，空闲的会话默认留 12 小时。上游之后新增的功能，这个分支还没有合进来。

## 刘海里多了什么

- **三家智能体。** 除了 Claude Code 和 Codex，也看得到 Antigravity 的会话。
- **待签法案。** 会话问了问题、要一个权限、做完后列出几个「下一步」让你选，或者没收尾要等你（见下一条），都会从刘海落下来，多数在刘海里就能答。Claude 的权限和提问装好就能用；Codex 的权限要先在它的 `/hooks` 里信任一次这个应用加的钩子；Claude 桌面应用的「下一步」要先在刘海的 设置 -> 实验功能 里打开（展开刘海，点右上角的齿轮），再给「设备控制和数据访问」权限（macOS 26 及更早的系统叫「辅助功能」）。没收尾的会话和 Codex 的提问，点按钮回那场对话里答。有危险标记或特别长的命令、计划模式的批准和 Antigravity 的权限不会落下来，在它们自己的窗口里处理。
- **「没收尾」要智能体自己写。** 刘海看的是回复里单独的一行：以「没收尾：」开头，写明等你做什么。智能体默认不会这样写，要在你的 `CLAUDE.md` 或 `AGENTS.md` 里加一句，比如「有事要我决定或动手时，在回复里单独写一行，以『没收尾：等你』开头，写明做什么」。没有这一行时，只看最后一行是不是在问你（只是聊天、智能体还没读过文件或跑过命令的不算）。
- **没看的会话。** 你没看着时干完的会话不弹卡片，刘海右边的小消息框上亮一个绿点，打开过或回过话就消。消息框变红，只在有事要你动手时：批权限、回答问题、选下一步，会话说没收尾、要等你，或者出错停下、你还没看过。展开后点消息框：红的带你去那场对话，绿点先在刘海里打开它的回复；有好几场时，先在列表里把它们标亮，由你挑。会话半路断掉的（比如 Claude 应用在它干到一半时退出了），两分钟没接上也亮绿点，列表里写「中断了」。定时任务正常干完的不算。
- **会话页。** 点列表里的一行，整页看它最后说了什么，做过的步骤收在正文左上角的「最近 N 步」里，点开就并排看；点正文就去那场对话（在编辑器、Antigravity 或 Ghostty 这类终端里的，只把应用叫到前面；SSH 主机上的没有地方可去）。还在干活的，左边是步骤，右边是它刚说的话，或者刚改了什么、跑了什么；按「最近 N 步」，步骤也能收起来。
- **签署、批示、撤案、暂缓。** [agent-autoloop](https://github.com/KKKKhazix/agent-autoloop)（另一个开源工具，按你定的规则派智能体干活）递来的法案，点选项是签署，写一句话是批示；不想理会就撤案（6 秒内可以撤销），暂时不看就暂缓。会话自己的事照原样答：权限点允许或拒绝，提问点选项，「下一步」点选项、回一句话或撤案。
- **以后都这样。** 签完一张法案，可以把这次的决定记进 `~/.agent-autoloop/决定记录.md`。在任务的说明里写明「问之前先读它」，同一件事就不再来问。这一条、上面的签署和下面的计划都要配合 agent-autoloop 使用，没装它时其余功能照常。
- **计划先过目。** agent-autoloop 的任务可以先交一份计划，批准后才动手。

## 总统每日简报

点一下刘海把它展开，再点顶上那枚写着「白宫」的金色徽章。在 设置 -> 通用 里打开「显示菜单栏图标」后，也可以从菜单栏打开。

<p align="center">
  <img src="assets/whitehouse-brief.png" width="100%" alt="总统每日简报的报头和「夜里处理的事项」">
</p>

- **夜里处理的事项。** 你离开电脑的那一夜里，每个会话、每个定时任务和 agent-autoloop 派的每件事做了什么，一条一条列出来，看过的点「已阅」。等你签字的，和 agent-autoloop 失败的那几轮标红；出错停下或半路断掉的会话，会写明「出错停下了」「中断了」。
- **待签法案。** 所有等你决定的事，按新旧排好，多数在这一页就能签，签不了的点按钮去那场对话。
- **战情室。** 定时任务没按时跑、半路停下、该写的笔记没写（要先在下面的 `shelves` 里告诉它笔记写在哪），或者 agent-autoloop 的任务失败，都在这里报警。
- **内阁。** 最近三天的会话按部门归档：财政部、劳工部、教育部、商务部、国家情报总监、科技政策办公室、新闻秘书、国家档案馆，归不进去的在白宫办公厅。每个部门有几件在办、几件待签一眼看得到。
- **例行公事。** Claude 桌面应用里的定时任务，看上次什么时候办结；agent-autoloop 的规则，看下次什么时候跑。在 `shelves` 里写了文件夹的任务，笔记可以直接在阅读室里读。

<p align="center">
  <img src="assets/whitehouse-cabinet.png" width="100%" alt="内阁：会话按部门归档">
</p>

## 告诉简报你的工作

会话归到哪个部门，看它的文件夹路径和标题里有没有那个部门的关键词（区分大小写），按下面表里的顺序，先对上哪个就归哪个。默认的关键词是通用的（「财务」「招聘」「课程」「客户」「调研」「插件」「网站」「笔记」这一类）。想按自己的项目来分，在 `~/Library/Application Support/com.charles.whitehousenotch/brief.json` 里写：

```json
{
  "departments": {
    "treasury": ["ledger-reports", "对账"],
    "press": ["quill-docs", "官网"]
  },
  "closedWorkspaces": ["old-client-site"],
  "routineTitles": { "每周一 9 点 · 财务周报": "weekly-finance-report" },
  "shelves": [
    { "taskId": "weekly-finance-report", "folder": "~/Notes/Reports", "vault": "~/Notes" }
  ]
}
```

| 键 | 作用 |
|---|---|
| `departments` | 部门的关键词。写了的部门只用你写的，没写的用默认的。部门代号依次是 `treasury` 财政部、`labor` 劳工部、`education` 教育部、`commerce` 商务部、`dni` 国家情报总监、`ostp` 科技政策办公室、`press` 新闻秘书、`archives` 国家档案馆 |
| `closedWorkspaces` | 文件夹路径里带这些字的会话不进简报，给已经结束的项目用（刘海的列表里照样有） |
| `routineTitles` | 定时任务跑出来的会话标题和任务代号对不上时，在这里对应起来 |
| `shelves` | 定时任务把笔记写在哪个文件夹，简报的阅读室从这里读。`vault` 是它所在的 Obsidian 库，纯 Markdown 文件夹可以不写 |

四个键都可以不写，文件也可以没有，要改时自己新建。改完重启白宫刘海生效。

## 安装

最省事的办法是让智能体来装：把这个仓库的地址发给你的 Claude Code、Codex 或 Antigravity，跟它说「帮我装上」。它要做的是下面三行，你也可以自己在终端里跑：

```bash
curl -fL -o /tmp/WhiteHouseNotch.zip https://github.com/Charles-Wei77/white-house-notch/releases/latest/download/WhiteHouseNotch.zip &&
ditto -x -k /tmp/WhiteHouseNotch.zip /Applications &&
open "/Applications/White House Notch.app"
```

需要 macOS 14.2 或更新的系统，Apple 芯片和 Intel 的 Mac 都能用，不用装 Xcode。没有刘海的 Mac 上，它以同样的形状出现在屏幕顶部。权限说明见[上游 README 的 Permissions 一节](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#permissions)。「设备控制和数据访问」（macOS 26 及更早叫「辅助功能」）在这里还用来：看 Claude 或 ChatGPT 应用里眼前开着的是哪场对话，那一场就不弹卡片；按 Esc 收起刘海上的卡片；打开「下一步」那个实验功能后，把你选的答案填进 Claude 应用并发出去。应用会读写哪些东西，见 [SECURITY.md](SECURITY.md)。

应用要用本机的 4318 端口，这也是 OpenTelemetry 收集器的默认端口。两样都用的话，请给收集器换一个端口，不然总有一方收不到东西。

安装包没有经过苹果公证。照上面三行装不受影响；压缩包如果是用浏览器下载的，解压后先把 White House Notch.app 拖进「应用程序」文件夹，跑完下面这一行再打开：

```bash
xattr -dr com.apple.quarantine "/Applications/White House Notch.app"
```

这个分支不走上游的自动更新，新版本在[发布页](https://github.com/Charles-Wei77/white-house-notch/releases)。更新时先点一下刘海把它展开，点电源按钮退出应用，把「应用程序」里旧的 White House Notch 移到废纸篓，再照上面装一遍。刘海的 设置 -> 关于 里，括号中的日期就是装着的版本，写着 (31) 的是 2026.12.25 以前的包。

安装包没有开发者签名，macOS 会把新版当成另一个应用。给过它「设备控制和数据访问」权限的，更新后打开 系统设置 -> 隐私与安全 -> 设备控制和数据访问（macOS 26 及更早是 隐私与安全性 -> 辅助功能），用「−」删掉旧的白宫刘海（可能写作 White House Notch），再用「+」从「应用程序」里把新的加回来。不然开关看着是开的，其实没有生效。

不想用了，先在刘海的 设置 -> Agent 里关掉 Antigravity，刘海给它加的钩子会跟着去掉，再退出应用，移到废纸篓。加在 `~/.claude/settings.json` 和 `~/.codex/hooks.json` 里的钩子（让智能体把动静告诉刘海的设置）会留着，把这段话发给你的智能体，让它把带 `ClangNotch` 的那几条删掉；`statusLine` 的命令里要是也有，只留这条命令中间花括号里的部分，那是你自己原来的命令。

## 从源码编译

```bash
git clone https://github.com/Charles-Wei77/white-house-notch.git
cd white-house-notch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release \
  -derivedDataPath build DEVELOPMENT_TEAM=<你的团队编号> build
open build/Build/Products/Release/ClangNotch.app
```

要有 Xcode。没有开发者账号也能编：把 `DEVELOPMENT_TEAM=<你的团队编号>` 换成 `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`。

## 演示模式

想录屏又不想露出自己的项目，可以让它跑在一套虚构的数据上：

```bash
open -n build/Build/Products/Release/ClangNotch.app --args --demo --demo-scene brief --white-house
```

`--demo` 下应用不读本机的任何会话，也不往外发任何东西。`--demo-scene` 可以是 `brief`（简报和一张会落下来的法案）、`both`、`trio`、`many`、`claude`、`codex`、`media`、`airpods`、`osd` 等，完整的单子在 [`DemoDriver.swift`](ClangNotch/Core/Demo/DemoDriver.swift) 开头。本页的截图都是这样拍的。

## 开发

```bash
tools/check.sh --all                              # 项目自己的检查
for s in tests/run_*.py; do python3 "$s"; done    # 不依赖界面的测试
```

## 致谢和许可

白宫刘海建立在 [ClangNotch](https://github.com/Clang-error/clangnotch)（AppGram、Clang_error）之上，刘海本身和所有工具页都是他们的作品。两者都以 [MIT 许可](LICENSE)发布。
