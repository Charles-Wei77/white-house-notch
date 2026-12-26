<p align="center">
  <img src="icon.png" width="128" alt="White House Notch icon">
</p>

<h1 align="center">White House Notch</h1>

<p align="center">
  <a href="README.md">中文</a> · English
</p>

<p align="center">
  Claude Code, Codex and Antigravity work in your Mac's notch. When one needs a decision, a bill comes down for you to sign.
</p>

<p align="center">
  <img src="assets/whitehouse-bill.png" width="100%" alt="A bill awaiting signature comes down from the notch, with a Sign button">
</p>

---

White House Notch (白宫刘海) is a fork of [ClangNotch](https://github.com/Clang-error/clangnotch), taken at its 1.5.0 beta 1. ClangNotch shows what your coding agents are doing in the notch. This fork adds a White House on top of it: you are the President, your sessions are filed under the departments of a cabinet, everything waiting on you is a bill, and in the morning there is a President's Daily Brief.

ClangNotch's tools at that version are all still here: clipboard history, per-app volume, batteries, the speed test, the media and AirPods dropdowns, the volume and brightness sliders. They are described in [the upstream README of that version](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#features). For sessions go by this page, as that part has changed: one that is simply done brings no card down, one stopped on a question or a Claude permission rings once more and not again, and a quiet one stays listed for 12 hours by default. What upstream has added since is not merged in yet.

The brief and agent-autoloop's bills are in Chinese only, and so are the reply line of a next step and the note about an answer that couldn't be delivered. Everything else is in Korean, Chinese or English: your system's language, or the one picked in Settings -> General.

## What the notch gains

- **Three agents.** Antigravity sessions are followed next to Claude Code and Codex.
- **Bills awaiting signature (待签法案).** A session that asks a question, wants a permission, ends by offering next steps to pick from, or stops unfinished and needs you (see the next point) brings a bill down from the notch, and most you answer right there. Claude's permissions and questions work at once; for Codex's permissions, trust the app's hook once in Codex's `/hooks`; the Claude desktop app's next steps are switched on in the notch's own Settings -> Experimental (the gear at the top right of the open notch) and need Device Control and Data Access, which macOS 26 and earlier call Accessibility. An unfinished session and Codex's questions have a button to their conversation instead. A command with a danger sign or a very long one, the approval of a plan in plan mode, and Antigravity's permissions bring nothing down: they are answered in their own window.
- **"Not finished" is for the agent to say.** The notch goes by one line of the reply that begins with 没收尾 (Chinese for not finished) and says what it needs from you, for example `没收尾: I need your API key`. Agents don't write it by themselves: add a line to your `CLAUDE.md` or `AGENTS.md`, such as "When you need me to decide or do something, write one line of the reply that begins with 没收尾: and says what." A line in English always counts as waiting for you. Without one, only a question on the reply's last line counts, and not in a chat where the agent hasn't read a file, run a command or the like.
- **Finished, not seen yet.** A session that finishes while you look elsewhere brings no card down: the message box at the notch's right gets a green dot until you open the session or write to it. The box turns red only when something is yours to do: a permission, a question, a next step to choose, a session that says it isn't finished and needs you, or one an error stopped that you haven't looked at. In the open notch, a click on the red box goes to the conversation, and with a green dot it first opens the reply in the notch; with several at once, their rows light up in the list for you to pick. A session cut off half way, say because its app quit while it was working, gets the green dot too once nothing has gone on with it for two minutes, and its row says "Broke off". A scheduled run that simply finishes doesn't count.
- **A page for each session.** Click a row to read what it said last across the whole page; "Last N steps" above the text opens its steps beside it, and a click on the text goes to the conversation (for one in an editor, in Antigravity or in a terminal like Ghostty only the app comes forward, and one on an SSH host has nowhere to go). While it works, its steps stand on the left and, beside them, its latest words or what it just changed or ran; the same button folds them away.
- **Sign, annotate, withdraw, set aside.** On bills from [agent-autoloop](https://github.com/KKKKhazix/agent-autoloop) (another open-source tool, which sends agents to work by rules you set), picking an option signs it (签署) and a line of your own is an annotation (批示). Withdraw (撤案) drops a bill you don't want to deal with, with six seconds to undo; set aside (暂缓) folds it for later. A session's own requests are answered as they come: allow or deny a permission, pick a question's option, and for a next step pick an option, type a reply or withdraw it.
- **From now on (以后都这样).** After signing you can keep the decision in `~/.agent-autoloop/决定记录.md`. Tell the task to read that file before it asks, and the same question doesn't come again. This, signing and the plans below work with agent-autoloop; without it everything else runs as usual.
- **Plans first.** An agent-autoloop task can hand in a plan and start only once you approve it.

## The President's Daily Brief

Click the notch to open it, then click the gold seal marked 白宫. With Settings -> General -> Show menu bar icon on, the menu bar icon opens the brief too.

<p align="center">
  <img src="assets/whitehouse-brief.png" width="100%" alt="The masthead of the President's Daily Brief and the list of what happened overnight">
</p>

- **Overnight (夜里处理的事项).** What every session, every scheduled task and agent-autoloop did while you were away from the Mac for the night, one line each, to mark as read. What still waits for a signature and agent-autoloop rounds that failed are in red; a session that stopped on an error or broke off says so above its title.
- **Bills awaiting signature (待签法案).** Everything waiting on you, newest first. Most can be signed on this page; the rest have a button to their conversation.
- **Situation Room (战情室).** A scheduled task that didn't run on time, one that stopped short, one that wrote no new note (for tasks whose folder you list under `shelves` below), an agent-autoloop round that failed.
- **The Cabinet (内阁).** The last three days of sessions filed by department: Treasury, Labor, Education, Commerce, National Intelligence, Science & Technology Policy, the Press Secretary and the National Archives, with the Office of Administration for the rest. Each card says how many are at work and how many wait.
- **Standing orders (例行公事).** For the Claude desktop app's scheduled tasks, when each last finished; for agent-autoloop's rules, when each runs next. The notes of a task listed under `shelves` can be read in the brief's reading room.

<p align="center">
  <img src="assets/whitehouse-cabinet.png" width="100%" alt="The Cabinet: sessions filed by department">
</p>

## Telling the brief about your work

A session goes to the first department, in the order of the table below, that has a keyword in its folder path or title (case-sensitive). The default keywords are general ones (finance, hiring, courses, customer, research, plugin, website, notes, and their Chinese counterparts). To file by your own projects, write `~/Library/Application Support/com.charles.whitehousenotch/brief.json`:

```json
{
  "departments": {
    "treasury": ["ledger-reports", "invoices"],
    "press": ["quill-docs", "homepage"]
  },
  "closedWorkspaces": ["old-client-site"],
  "routineTitles": { "Weekly finance report": "weekly-finance-report" },
  "shelves": [
    { "taskId": "weekly-finance-report", "folder": "~/Notes/Reports", "vault": "~/Notes" }
  ]
}
```

| Key | What it does |
|---|---|
| `departments` | A department's keywords. A department you list uses yours only; one you leave out keeps its defaults. The ids are `treasury`, `labor`, `education`, `commerce`, `dni` (National Intelligence), `ostp` (Science & Technology Policy), `press`, `archives`, in that order |
| `closedWorkspaces` | Sessions whose folder path has one of these in it are left out of the brief, for projects that have ended (the notch still lists them) |
| `routineTitles` | Where a scheduled task's sessions are titled differently from the task, the title and the task's id |
| `shelves` | The folder a scheduled task writes its notes to, for the reading room. `vault` is the Obsidian vault it is in; leave it out for a folder of plain Markdown |

Every key is optional, and so is the file: create it when you want to change something. A change takes effect the next time the app starts.

## Install

The easiest way is to let an agent do it: give this repository's address to your Claude Code, Codex or Antigravity and ask it to install the app. It needs these three lines, which you can also run yourself in a terminal:

```bash
curl -fL -o /tmp/WhiteHouseNotch.zip https://github.com/Charles-Wei77/white-house-notch/releases/latest/download/WhiteHouseNotch.zip &&
ditto -x -k /tmp/WhiteHouseNotch.zip /Applications &&
open "/Applications/White House Notch.app"
```

Requires macOS 14.2 or later, on Apple silicon or Intel. Xcode is not needed. On a Mac without a notch it appears in the same shape at the top of the screen. For the permissions see [Permissions in the upstream README](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#permissions). Device Control and Data Access (Accessibility before macOS 27) has more uses here: seeing which conversation the Claude or ChatGPT app has in front, so that no card comes down for it; closing the notch's cards with Esc; and, with the next-step experiment on, typing the answer you pick into the Claude app and sending it. [SECURITY.md](SECURITY.md) lists what the app reads and writes.

The app uses port 4318 on this Mac, which is also an OpenTelemetry collector's default. If you run one, give it another port, or one of the two gets nothing.

The download is not notarized by Apple. The three lines above are not affected; if you downloaded the zip in a browser, unzip it, move White House Notch.app to the Applications folder, and run this line before the first launch:

```bash
xattr -dr com.apple.quarantine "/Applications/White House Notch.app"
```

The fork does not use upstream's automatic updates; new versions are on the [releases page](https://github.com/Charles-Wei77/white-house-notch/releases). To update, click the notch to open it, quit the app with its power button, move the old White House Notch from Applications to the Trash and install again. The date in brackets in the app's Settings -> About is the version you have; (31) is a package from before 2026.12.25.

The package has no developer signature, so macOS takes a new version for a different app. If you had given it Device Control and Data Access, open System Settings -> Privacy & Security -> Device Control and Data Access (Accessibility before macOS 27) after updating, remove the old 白宫刘海 (it may be listed as White House Notch) with − and add the new one from Applications with +. Otherwise its switch looks on but does nothing.

To stop using it, first switch Antigravity off in the app's Settings -> Agents, which takes out the hooks the app gave it, then quit the app and move it to the Trash. The hooks in `~/.claude/settings.json` and `~/.codex/hooks.json` (settings that have an agent tell the notch what it is doing) stay: give this paragraph to your agent and have it delete the entries that say `ClangNotch`. If the command in `statusLine` says it too, keep only the part between the braces inside that command, which is your own.

## Build from source

```bash
git clone https://github.com/Charles-Wei77/white-house-notch.git
cd white-house-notch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release \
  -derivedDataPath build DEVELOPMENT_TEAM=<your team id> build
open build/Build/Products/Release/ClangNotch.app
```

This needs Xcode. Without a developer account, replace `DEVELOPMENT_TEAM=<your team id>` with `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`.

## Demo mode

To record the screen without showing your own projects, run it on made-up data:

```bash
open -n build/Build/Products/Release/ClangNotch.app --args --demo --demo-scene brief --white-house
```

With `--demo` the app reads none of this Mac's sessions and sends nothing anywhere. `--demo-scene` is one of `brief` (the brief, and a bill that comes down), `both`, `trio`, `many`, `claude`, `codex`, `media`, `airpods`, `osd` and more; the whole list is at the top of [`DemoDriver.swift`](ClangNotch/Core/Demo/DemoDriver.swift). The pictures on this page were taken this way.

## Development

```bash
tools/check.sh --all                              # the project's own checks
for s in tests/run_*.py; do python3 "$s"; done    # the tests that need no interface
```

## Credits and license

White House Notch is built on [ClangNotch](https://github.com/Clang-error/clangnotch) by AppGram and Clang_error: the notch itself and every tool tab are their work. Both are released under the [MIT license](LICENSE).
