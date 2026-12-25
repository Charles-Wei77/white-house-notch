#!/bin/bash
# 验收：规范检查、tests/ 里的每一组检查脚本、带签名编译，再启动编译出的副本截五张图、点一遍浮层按钮，并记一笔验收
# （白宫刘海把它挂在发起的会话下面）。放后台跑，约 1 分钟；跑完读它列出的截图，再提交或装新版。
#
#   tools/verify.sh
#
# 记录在 ~/.local/state/verify/<编号>/：每一步的输出、shots/*.png、tree.txt（这次验的是哪一份代码：
# 每个文件的模式、内容指纹和路径，提交时 check.sh 拿暂存的代码和它比）。脚本只管跑和出图，图对不对要自己看。
# 跑的时候别改代码，也别在这个仓库里提交：开头和结尾的代码对不上，这次就不算数。
set -uo pipefail
cd "$(git rev-parse --show-toplevel)"
# 签名团队是这台 Mac 自己的：环境变量 DEVELOPMENT_TEAM，或 tools/local.env 里的同名一行（不进仓库）。
[ -n "${DEVELOPMENT_TEAM:-}" ] || { [ -f tools/local.env ] && . tools/local.env; }
: "${DEVELOPMENT_TEAM:?在 tools/local.env 里写一行 DEVELOPMENT_TEAM=<你的 Apple 开发团队编号>}"

id="$(date +%Y%m%d-%H%M%S)-$$-白宫刘海-verify"
out="$HOME/.local/state/verify/$id"
mkdir -p "$out/shots"
pwd > "$out/repo"
# 旧记录自己清：最近 10 次都留，更早的满 3 天就删。每份约 8 MB，2026-12-22 时已经攒了 84 份。
ls -d "$HOME"/.local/state/verify/*-白宫刘海-verify | sort -r | tail -n +11 | while read -r old; do
    find "$old" -maxdepth 0 -mtime +2 -exec rm -rf {} +
done
tools/handoff.sh open verify 验收 白宫刘海 --where "$out" --id "$id" > /dev/null || echo "（验收没记进账本，不影响验收本身）" >&2

# 此刻工作区里的整份代码（文档除外）：每个文件一行「模式 内容指纹 路径」。连同没跟踪的一起
# 放进一份临时索引来算，不动真正的暂存区。
index=$(mktemp)
snapshot() {
    cp "$(git rev-parse --git-dir)/index" "$index"
    GIT_INDEX_FILE=$index git add -A
    GIT_INDEX_FILE=$index git -c core.quotepath=false ls-files -s -- . ':(exclude)*.md'
}
snapshot > "$out/tree.txt"

failed=()
# 规范检查、tests/ 里的每一组检查、编译互不相干，同时跑，跑完按固定的顺序报。
# tests/ 里的每一组检查都跑：新加的脚本不用来这里登记，也就漏不掉。
start() {  # 名字, 命令…
    local name=$1; shift
    ( "$@" > "$out/$name.txt" 2>&1; echo $? > "$out/$name.rc" ) &
}
report() {  # 名字
    printf '%s … ' "$1"
    if [ "$(cat "$out/$1.rc" 2>/dev/null)" = 0 ]; then echo 过; return 0; fi
    echo "没过，输出在 $out/$1.txt"; failed+=("$1"); return 1
}
start 规范检查 env GIT_INDEX_FILE="$index" VERIFY_RUN=1 tools/check.sh
names=(规范检查)
for script in tests/run_*.py; do
    name=$(basename "$script" .py); name=${name#run_}
    names+=("$name")
    start "$name" python3 "$script"
done
start 编译 xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Debug -derivedDataPath build DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" build
wait
checks=0
for name in "${names[@]}"; do report "$name" && checks=$((checks + 1)); done
report 编译
rm -f "$out"/*.rc

# 截图用这次验收自己的副本：别的会话也会从 build/ 启动副本，按那条路径找进程会截错、杀错。
# 五张同时截，每张一份自己的副本（进程按副本的路径认），等的秒数和一张张截时一样。
app="$out/ClangNotch.app"
shot() {  # 名字, 窗口标题, 等几秒, 启动参数…
    local name=$1 title=$2 wait=$3; shift 3
    local copy="$out/副本-$name.app" pid window
    cp -cR "$app" "$copy" 2>/dev/null || cp -R "$app" "$copy" || { echo "副本没起来" > "$out/$name.shot"; return; }
    # 从命令行直接跑二进制会崩（蓝牙权限算到发起它的程序头上），所以用 open。
    if open -n "$copy" --args "$@"; then
        sleep "$wait"
        pid=$(pgrep -f "^$copy/Contents/MacOS/ClangNotch" || true)
        case "$pid" in
            ''|*[!0-9]*) echo "副本没起来" > "$out/$name.shot" ;;
            *)
                window=$("$out/window-id" "$pid" "$title" || true)
                if [ -n "$window" ] && screencapture -x -o -l"$window" "$out/shots/$name.png"; then
                    echo 过 > "$out/$name.shot"
                else
                    echo "找不到标题带「$title」的窗口" > "$out/$name.shot"
                fi
                kill "$pid" 2>/dev/null
                for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
                ;;
        esac
    else
        echo "副本没起来" > "$out/$name.shot"
    fi
    rm -rf "$copy"
}
shots=0
shown() {  # 名字…
    local name result
    for name in "$@"; do
        result=$(cat "$out/$name.shot" 2>/dev/null || echo "没跑完")
        rm -f "$out/$name.shot"
        if [ "$result" = 过 ]; then echo "截图 $name … 过"; shots=$((shots + 1)); else echo "截图 $name … 没过：$result"; failed+=("截图-$name"); fi
    done
}
# 浮在简报上的按钮和夜里一节的「去签署」，用鼠标的路子点一遍：点击进副本自己的事件队列，经过窗口的命中测试，不动鼠标。
# 阅读室的「简报」曾经点了没反应，辅助功能接口的「按」绕过命中测试，照样报通过。
clicks() {
    printf '点击 浮层按钮 … '
    local result="$out/点击.txt" pid
    if pgrep -f "^$app/Contents/MacOS/ClangNotch" > /dev/null; then
        echo "没过：上一份副本还没退出"; failed+=(点击); return
    fi
    # 阅读室读仓库自带的一篇样例，不读这台 Mac 的 brief.json：换一台 Mac 结果一样。
    printf '{"shelves": [{"taskId": "sample-digest", "folder": "%s/tests/fixtures/reading"}]}\n' "$PWD" > "$out/brief.json"
    # 副本点完把结果写进 $result 就自己退出。
    open -n "$app" --args --white-house --white-house-sample --white-house-overnight-sample --white-house-withdraw-demo \
        --white-house-config "$out/brief.json" --white-house-read sample-digest --white-house-click-check "$result" || { echo "没过：副本没起来"; failed+=(点击); return; }
    for _ in $(seq 80); do [ -s "$result" ] && break; sleep 0.5; done
    pid=$(pgrep -f "^$app/Contents/MacOS/ClangNotch" || true)
    case "$pid" in
        ''|*[!0-9]*) ;;
        *) kill "$pid" 2>/dev/null; for _ in $(seq 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done ;;
    esac
    if pgrep -f "^$app/Contents/MacOS/ClangNotch" > /dev/null; then
        echo "没过：副本没退出"; failed+=(点击)
    elif [ -s "$result" ] && grep -q '^PASS' "$result" && ! grep -q '^FAIL' "$result"; then
        echo 过
    else
        echo "没过，见 $result"; failed+=(点击)
    fi
}
if [[ " ${failed[*]-} " == *" 编译 "* ]]; then
    :
elif ! cp -R "$PWD/build/Build/Products/Debug/ClangNotch.app" "$app" 2> "$out/副本.txt"; then
    echo "编译过了，却没有可启动的应用，见 $out/副本.txt"; failed+=(截图)
else
    if swiftc tools/window-id.swift -o "$out/window-id" > "$out/window-id.txt" 2>&1; then
        shot 样张-刘海卡片和交接 bill-samples 5 --bill-samples &
        shot 简报-浅色 总统每日简报 8 --white-house --white-house-sample --white-house-light --white-house-height 1560 &
        shot 简报-深色 总统每日简报 8 --white-house --white-house-sample --white-house-dark --white-house-height 1560 &
        shot 简报-夜里 总统每日简报 8 --white-house --white-house-sample --white-house-overnight-sample --white-house-light --white-house-height 1560 &
        # 第 6 秒才滚到内阁，会话还要再读几秒才齐。
        shot 简报-内阁 总统每日简报 16 --white-house --white-house-section cabinet --white-house-height 1560 &
        wait
        shown 样张-刘海卡片和交接 简报-浅色 简报-深色 简报-夜里 简报-内阁
    else
        echo "截图用的小工具没编译过，输出在 $out/window-id.txt"; failed+=(截图工具)
    fi
    clicks
    rm -rf "$app"
    [ "$shots" -eq 5 ] || [[ " ${failed[*]-} " == *截图* ]] || failed+=(截图不齐)
fi

# 检查和编译读的是工作区：跑的这一两分钟里代码要是变了，开头记下的那一版就没被验过。
snapshot > "$out/tree-end.txt"
rm -f "$index"
if ! cmp -s "$out/tree.txt" "$out/tree-end.txt"; then
    echo "验收期间代码变了，这次不算数：改完再跑一遍"; failed+=(验收期间代码变了)
fi

if [ ${#failed[@]} -eq 0 ]; then
    echo passed > "$out/result"
    tools/handoff.sh mark "$id" accepted "$checks 组检查、编译、$shots 张截图、浮层按钮的点击" || true
    echo "验收通过。看一下这几张图和这次的改动对不对得上："
    ls "$out"/shots/*.png
    exit 0
fi
echo failed > "$out/result"
# 系统自带的 bash 3.2 里 IFS 只认一个字节，拿「、」去拼会拼出半个字。
names=""
for name in "${failed[@]}"; do names="${names:+${names}、}$name"; done
tools/handoff.sh mark "$id" failed "$names" || true
echo "验收没过：$names。记录在 $out"
exit 1
