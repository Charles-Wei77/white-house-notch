#!/bin/bash
# Mechanical checks for mistakes that kept coming back. Each message says what to write instead.
#   tools/check.sh           lines added in the staged diff (the commit hook runs this, through
#                            .pre-commit-config.yaml), and whether the staged code was verified
#   tools/check.sh --all     the whole tree
# Errors stop the commit; warnings only print.
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"

# file:line:text for every line to look at: the whole tree with --all, else the lines the
# staged diff adds. The pattern is matched against the text alone.
if [ "${1:-}" = "--all" ]; then
    candidates() { grep -rn '' $1 2>/dev/null; }
else
    candidates() {
        git diff --cached -U0 --diff-filter=AM -- $1 | awk '
            /^\+\+\+ b\// { file = substr($0, 7); next }
            /^@@/ { split($3, a, ","); line = substr(a[1], 2) + 0; next }
            /^\+/ { print file ":" line ":" substr($0, 2); line++; next }
            /^ / { line++ }'
    }
fi
lines() {
    candidates "$1" | RE="$2" awk 'BEGIN { re = ENVIRON["RE"] }
        { i = index($0, ":"); rest = substr($0, i + 1); j = index(rest, ":")
          if (substr(rest, j + 1) ~ re) print }'
}

errors=0
report() {  # level, message, hits
    [ -z "$3" ] && return
    echo "$1: $2"
    echo "$3" | sed 's/^/    /' | cut -c1-200
    [ "$1" = "error" ] && errors=$((errors + 1))
}

# The text of the settings window: its own folder, and the settings pages kept beside the feature
# they belong to (their files hold notch screens too, which may use ·).
settings_lines() {
    lines "ClangNotch/Views/Settings" "$1"
    while read -r view file; do
        range=$(awk -v start="^struct $view" '$0 ~ start { from = NR } from && /^}/ { print from, NR; exit }' "$file")
        lines "$file" "$1" | awk -F: -v range="$range" 'BEGIN { split(range, r, " ") } $2 >= r[1] && $2 <= r[2]'
    done <<'VIEWS'
ClaudeUsageSettingsView ClangNotch/Views/ClaudeCode/UsageViews.swift
TWorldSettingsView ClangNotch/Views/Network/TWorldUsageView.swift
TetherPlacesSettingsView ClangNotch/Views/Network/TetherPlaceViews.swift
VIEWS
}

# Settings window text: menu paths take "->" and lists take commas (not ›, → or ·), in every language.
report error 'Settings text: write menu paths with "->" and lists with commas, not ›, → or ·. The notch screens are the exception.' \
    "$(settings_lines '(L\(|^[[:space:]]*")(.*[^"])?("[^"]*)?(›|→|·)')"

# What comes down from the notch is a 드롭다운 in the settings text; 방울 is a code name.
report error 'Settings text: call it a 드롭다운 (복사 드롭다운), not 방울.' \
    "$(settings_lines 'L\("[^"]*방울')"

# A test copy must leave the agents' own settings alone (its hooks on another port cut the installed
# app off, 2026-12-19): what installs takes the port from HookInstall, which has none for a test copy.
report error 'Hooks: take the port to install with from HookInstall.port (nil in a test copy), not from AppSettings.hookPort; that one is for the listener and the SSH tunnel.' \
    "$(lines "ClangNotch" '\.hookPort' | grep -v -e '/HookInstall.swift:' -e '/HookReceiver.swift:' -e '/RemoteClaudeManager.swift:')"

# FileHandle's older write raises where the newer one throws: a process gone from the other end of a
# pipe, a full disk. AppKit swallows the exception and the main queue never runs again (2026-12-24).
report error 'FileHandle: write with "try? handle.write(contentsOf: data)"; handle.write(data) raises, and the app then stays there frozen.' \
    "$(lines "ClangNotch" '\.write\(' | grep '\.swift:' | grep -vE '\.write\((contentsOf|to|toFile):|(AttentionLog|RealSendLog|Darwin|CodexAppIPC)\.write\(')"

# Other sessions run test copies of the app; killing by name takes those down too.
report error 'Scripts: kill the one instance by its pid (pgrep -f "^/Applications/ClangNotch.app/..."), never pkill or killall.' \
    "$(lines "tools" '(^|[;&|])[[:space:]]*(pkill|killall)([[:space:]]|$)')"

# Under pipefail, grep -q quits at the first match and the command feeding it dies of SIGPIPE
# (141): the pipe fails although the text was there (release.sh's helper check, 2026-11-18).
report error 'Scripts: "| grep -q" fails under pipefail when the writer is still writing (SIGPIPE). Read the output into a variable and test it, or use grep without -q.' \
    "$(lines "tools" '\|[[:space:]]*grep[[:space:]]+(-[a-zA-Z]*q|--quiet)' | grep -v -e '^[^:]*:[0-9]*:[[:space:]]*#' -e '^tools/check.sh:')"

report warning 'repeatForever: fine for a fixed view; on a view whose SF Symbol name changes it redraws at display rate for good (the 30% CPU usage-card bug). Keep the symbol name fixed.' \
    "$(lines "ClangNotch" '\.repeatForever\(')"

report warning 'notchVM.fold(): a dropdown that ends goes through restorePeek() or foldPeek(), which hand the notch to the next notice; a bare fold left notices that never came down (tests/NotchDropdownModelChecks.swift).' \
    "$(lines "ClangNotch/Views" 'notchVM\.fold\(\)')"

# A line marked allow-print is one that must print: debugLog itself, or a script embedded in a string.
report warning 'print(: app logging goes through debugLog() so release builds stay quiet. A print that must stay (debugLog itself, a script in a string) gets an allow-print comment on its line.' \
    "$(lines "ClangNotch" '^[[:space:]]*print\(' | grep -v 'allow-print')"

# Code that goes in without tools/verify.sh having passed on it: each passing run leaves the
# whole tree it ran on in ~/.local/state/verify/<id>/tree.txt (mode, content hash and path of
# every file but the documents), and what is staged has to be one of those trees, whole: files
# that each passed are not a tree that passed when some of what they were verified with stays
# behind. Only said, not stopped, until the warning has shown it is not wrong about this.
if [ "${1:-}" != "--all" ] && [ -z "${VERIFY_RUN:-}" ] && ! git diff --cached --quiet -- . ':(exclude)*.md'; then
    staged=$(git -c core.quotepath=false ls-files -s -- . ':(exclude)*.md')
    latest=""
    verified=no
    for run in $(ls -d "$HOME"/.local/state/verify/*/ 2>/dev/null | sort -r); do
        [ "$(cat "$run/result" 2>/dev/null)" = passed ] && [ "$(cat "$run/repo" 2>/dev/null)" = "$PWD" ] && [ -f "$run/tree.txt" ] || continue
        [ -n "$latest" ] || latest=$run
        if [ "$staged" = "$(cat "$run/tree.txt")" ]; then verified=yes; break; fi
    done
    if [ "$verified" = no ]; then
        if [ -n "$latest" ]; then
            differs=$(diff <(printf '%s\n' "$staged") "$latest/tree.txt" | sed -n 's/^[<>] [^\t]*\t//p' | sort -u || true)
        else
            differs=$(git -c core.quotepath=false diff --cached --name-only -- . ':(exclude)*.md')
        fi
        report warning 'Not verified: the code as staged is not a tree tools/verify.sh has passed on. It verifies the working tree as a whole, so stage all of what it ran on, or run it again (about a minute, in the background) and look at its screenshots. These differ from the last tree that passed:' "$differs"
    fi
fi

exit $((errors > 0))
