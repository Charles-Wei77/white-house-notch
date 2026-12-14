# Security

White House Notch is a fork of [ClangNotch](https://github.com/Clang-error/clangnotch). A problem in what the fork adds (the bills, the President's Daily Brief, Antigravity sessions, agent-autoloop cards) belongs here. A problem that is also in ClangNotch is better reported [upstream](https://github.com/Clang-error/clangnotch/security), where the fix reaches everyone.

## Reporting a vulnerability

Report it privately through GitHub: open this repository's **Security** tab and choose **Report a vulnerability**. Please don't open a public issue for it.

It helps to include:

- the commit you built and your macOS version
- the steps that lead to the problem
- what someone could do with it

## Supported versions

The newest commit on the default branch. There are no signed releases of the fork: you build it yourself, and a fix arrives when you pull.

## What the app touches

For judging whether something is in scope:

- **Local receiver.** The app listens on `127.0.0.1:4318` for the hooks Claude Code, Codex and Antigravity post. It is bound to the loopback address only and refuses requests a browser page could make (any with an `Origin` header, or a `Host` other than `127.0.0.1` or `localhost`). Any program running as you can still post to it. The notch's approval dropdown spells out invisible characters, and for a command too long to show at once Allow stays off until it has been opened and scrolled to the end; a very long one can only be answered in the agent's own prompt. Settings -> Security can turn either lock off for someone who accepts the risk; both are on by default. File edits show their paths, not their contents.
- **Agent files.** It reads session files under `~/.claude`, `~/.codex` and `~/.gemini`, and the Claude desktop app's scheduled tasks under `~/Library/Application Support/Claude`. Approving from the notch adds hooks to `~/.claude/settings.json`, `~/.codex/hooks.json` and `~/.gemini/config/hooks.json`, backing up the originals first.
- **agent-autoloop.** Only when `~/.local/bin/agent-autoloop` exists. The app runs that command to list its cards and to send your answer to one, and watches its folder under `~/.agent-autoloop` for changes. 以后都这样 (from now on) writes one line to `~/.agent-autoloop/决定记录.md`.
- **The brief's own file.** `~/Library/Application Support/com.charles.whitehousenotch/brief.json`, which you write and the app only reads. The reading room opens the note folders it names, and nothing else.
- **SSH hosts.** A password you choose to save is kept in the Keychain. The helper that hands it to `ssh` answers only an `ssh` that the app itself started.
- **Energy mode helper.** Off unless you install it from the Battery tab (click the Mac's row, then the install button) and allow it in System Settings -> General -> Login Items. It then runs as root to change the Mac's energy mode without a password. It takes only a mode number (automatic, low power or high power) and runs one fixed `pmset` command; it answers only a copy of the app signed by the team that built it, and a release build also refuses a copy a debugger can attach to. Remove it from Settings -> Features or from Login Items.
- **Updates.** None. The fork does not check for, download or install new versions.
- **Network.** With their features on: Anthropic for Claude usage (with Claude Code's own sign-in), Cloudflare for the speed test, T world for the SKT shared data balance, and the SSH hosts you add. Clipboard history and key presses stay on this Mac. The brief sends nothing anywhere.
- **Demo mode.** A copy started with `--demo` reads none of the files above, does not start the receiver and never runs agent-autoloop.

---

## 中文

漏洞请不要开公开的 issue，从本仓库的 **Security** 页点 **Report a vulnerability** 私下报告。上游 ClangNotch 里同样存在的问题，报给[上游](https://github.com/Clang-error/clangnotch/security)更好，修了大家都受益。

请附上你编译的提交号、macOS 版本、重现步骤，以及别人能拿这个问题做什么。

只维护默认分支上最新的提交。这个分支没有签名发布的安装包，要自己编译，修复随 `git pull` 拿到。应用会读写哪些东西，见上面的 *What the app touches*。
