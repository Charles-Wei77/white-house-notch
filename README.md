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

ClangNotch 那个版本的功能都在：剪贴板、分应用音量、电量、测速、媒体和耳机下拉条、音量亮度条。它们的说明见[上游当时的 README](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#features)。上游之后新增的功能，这个分支还没有合进来。

## 刘海里多了什么

- **三家智能体。** 除了 Claude Code 和 Codex，也跟 Antigravity 的会话。
- **待签法案。** 会话问了问题、要一个权限、做完后给出「下一步」，都会从刘海落下来，在刘海里就能答。
- **没看的会话。** 你没看着时干完的会话不弹卡片，刘海右边的小消息框上亮一个绿点，打开过或回过话就消；有事等你时消息框是红的。展开后点它，直接带你去那场对话。定时任务不算，出错的除外。
- **签署、批示、撤案、暂缓。** 点选项是签署，写一句话是批示；不想理会就撤案（6 秒内可以撤销），暂时不看就暂缓。
- **以后都这样。** 签完一张法案可以记下这次的决定，下次同一件事不再来问。这一条和下面的计划都要配合 [agent-autoloop](https://github.com/KKKKhazix/agent-autoloop) 使用，没装它时其余功能照常。
- **计划先过目。** agent-autoloop 的任务可以先交一份计划，批准后才动手。

## 总统每日简报

展开刘海，点顶上那枚写着「白宫」的金色徽章，或者从菜单栏图标打开。

<p align="center">
  <img src="assets/whitehouse-brief.png" width="100%" alt="总统每日简报的报头和「夜里处理的事项」">
</p>

- **夜里处理的事项。** 你离开电脑的那一夜里，每个会话、每张卡片、每个定时任务做了什么，一条一条列出来，看过的点「已阅」。出错的和等你签字的标红。
- **待签法案。** 所有等你决定的事，按新旧排好，在这一页就能签。
- **战情室。** 定时任务没按时跑、跑完没留下东西、自动任务失败，都在这里报警。
- **内阁。** 最近三天的会话按部门归档：财政部、劳工部、教育部、商务部、国家情报总监、科技政策办公室、新闻秘书、国家档案馆，归不进去的在白宫办公厅。每个部门有几件在办、几件待签一眼看得到。
- **例行公事。** Claude 桌面应用里的定时任务和 agent-autoloop 的规则，各自上次什么时候办结、下次什么时候跑。任务写出来的笔记可以直接在阅读室里读。

<p align="center">
  <img src="assets/whitehouse-cabinet.png" width="100%" alt="内阁：会话按部门归档">
</p>

## 告诉简报你的工作

会话归到哪个部门，看它的文件夹名和标题里有没有那个部门的关键词。默认的关键词是通用的（「财务」「招聘」「课程」「客户」「调研」「插件」「网站」「笔记」这一类）。想按自己的项目来分，在 `~/Library/Application Support/com.charles.whitehousenotch/brief.json` 里写：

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
| `departments` | 部门的关键词。写了的部门只用你写的，没写的用默认的。部门代号依次是 `treasury`、`labor`、`education`、`commerce`、`dni`、`ostp`、`press`、`archives` |
| `closedWorkspaces` | 文件夹路径里带这些字的会话不再显示，给已经结束的项目用 |
| `routineTitles` | 定时任务跑出来的会话标题和任务代号对不上时，在这里对应起来 |
| `shelves` | 定时任务把笔记写在哪个文件夹，简报的阅读室从这里读。`vault` 是它所在的 Obsidian 库，纯 Markdown 文件夹可以不写 |

四个键都可以不写，文件也可以没有。改完重启应用生效。

## 安装

最省事的办法是让智能体来装：把这个仓库的地址发给你的 Claude Code、Codex 或 Antigravity，跟它说「帮我装上」。它要做的是下面三行，你也可以自己在终端里跑：

```bash
curl -fL -o /tmp/WhiteHouseNotch.zip https://github.com/Charles-Wei77/white-house-notch/releases/latest/download/WhiteHouseNotch.zip
ditto -x -k /tmp/WhiteHouseNotch.zip /Applications
open "/Applications/White House Notch.app"
```

需要 macOS 14.2 或更新的系统，Apple 芯片和 Intel 的 Mac 都能用，不用装 Xcode。没有刘海的 Mac 上，它以同样的形状出现在屏幕顶部。权限说明和上游一样，见[上游 README 的 Permissions 一节](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#permissions)。

安装包没有经过苹果公证。照上面三行装不受影响；压缩包如果是用浏览器下载的，解压后先跑下面这一行再打开：

```bash
xattr -dr com.apple.quarantine "/Applications/White House Notch.app"
```

这个分支不走上游的自动更新。有新版本时，先退出应用、把旧的移到废纸篓，再照上面装一遍。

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
