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

Everything ClangNotch did at that version is still here: clipboard history, per-app volume, batteries, the speed test, the media and AirPods dropdowns, the volume and brightness sliders. They are described in [the upstream README of that version](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#features). What upstream has added since is not merged in yet.

The fork's own interface is written in Chinese. The parts inherited from ClangNotch follow your system language as before.

## What the notch gains

- **Three agents.** Antigravity sessions are followed next to Claude Code and Codex.
- **Bills awaiting signature (待签法案).** A session that asks a question, wants a permission, or ends on a next-step box brings a bill down from the notch, and you answer it there.
- **Finished, not seen yet.** A session that finishes while you look elsewhere brings no card down: the message box at the notch's right gets a green dot until you open the session or write to it. The box is red while something waits on you. In the open notch, click it to go straight to the conversation. Scheduled runs don't count unless they fail.
- **Sign, annotate, withdraw, set aside.** Picking an option signs it (签署); a line of your own is an annotation (批示). Withdraw (撤案) drops a bill you don't want to deal with, with six seconds to undo; set aside (暂缓) folds it for later.
- **From now on (以后都这样).** After signing you can keep the decision, so the same question isn't asked again. This and the plans below work with [agent-autoloop](https://github.com/KKKKhazix/agent-autoloop); without it everything else runs as usual.
- **Plans first.** An agent-autoloop task can hand in a plan and start only once you approve it.

## The President's Daily Brief

Open the notch and click the gold seal marked 白宫, or open it from the menu bar icon.

<p align="center">
  <img src="assets/whitehouse-brief.png" width="100%" alt="The masthead of the President's Daily Brief and the list of what happened overnight">
</p>

- **Overnight (夜里处理的事项).** What every session, card and scheduled task did while you were away from the Mac for the night, one line each, to mark as read. What failed or waits for a signature is in red.
- **Bills awaiting signature (待签法案).** Everything waiting on you, newest first, signed on this page.
- **Situation Room (战情室).** A scheduled task that didn't run on time, one that ran and left nothing, an automatic round that failed.
- **The Cabinet (内阁).** The last three days of sessions filed by department: Treasury, Labor, Education, Commerce, National Intelligence, Science & Technology Policy, the Press Secretary and the National Archives, with the Office of Administration for the rest. Each card says how many are at work and how many wait.
- **Standing orders (例行公事).** The Claude desktop app's scheduled tasks and agent-autoloop's rules: when each last finished and when it runs next. What a task writes can be read in the brief's reading room.

<p align="center">
  <img src="assets/whitehouse-cabinet.png" width="100%" alt="The Cabinet: sessions filed by department">
</p>

## Telling the brief about your work

A session goes to the first department one of whose keywords is in its folder name or title. The default keywords are general ones (finance, hiring, courses, customer, research, plugin, website, notes, and their Chinese counterparts). To file by your own projects, write `~/Library/Application Support/com.charles.whitehousenotch/brief.json`:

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
| `departments` | A department's keywords. A department you list uses yours only; one you leave out keeps its defaults. The ids are `treasury`, `labor`, `education`, `commerce`, `dni`, `ostp`, `press`, `archives`, in that order |
| `closedWorkspaces` | Sessions whose folder path has one of these in it are no longer shown: for projects that have ended |
| `routineTitles` | Where a scheduled task's sessions are titled differently from the task, the title and the task's id |
| `shelves` | The folder a scheduled task writes its notes to, for the reading room. `vault` is the Obsidian vault it is in; leave it out for a folder of plain Markdown |

Every key is optional, and so is the file. A change takes effect the next time the app starts.

## Install

The easiest way is to let an agent do it: give this repository's address to your Claude Code, Codex or Antigravity and ask it to install the app. It needs these three lines, which you can also run yourself in a terminal:

```bash
curl -fL -o /tmp/WhiteHouseNotch.zip https://github.com/Charles-Wei77/white-house-notch/releases/latest/download/WhiteHouseNotch.zip
ditto -x -k /tmp/WhiteHouseNotch.zip /Applications
open "/Applications/White House Notch.app"
```

Requires macOS 14.2 or later, on Apple silicon or Intel. Xcode is not needed. On a Mac without a notch it appears in the same shape at the top of the screen. Permissions are the same as upstream's: see [Permissions in the upstream README](https://github.com/Clang-error/clangnotch/blob/e6c0f33468e1c124f404eded3c9dffabe1851d74/README.md#permissions).

The download is not notarized by Apple. The three lines above are not affected; if you downloaded the zip in a browser, run this line after unzipping and before the first launch:

```bash
xattr -dr com.apple.quarantine "/Applications/White House Notch.app"
```

The fork does not use upstream's automatic updates. For a new version, quit the app, move the old one to the Trash and install again.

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
