#!/bin/bash
# 交接记账：一件事交给另一个 agent 时记一笔，交回、验收、退回、不采用各再记一笔；项目自己跑的验收也记在这里。
# 白宫刘海读这些记录，把它们挂在发起的会话下面。派活脚本、Gemini 的建任务脚本和各项目的验收脚本会自己调用。
#
#   handoff.sh open <codex|gemini|verify> <动词> <做什么> [--where 目录] [--id 编号]   记「派出」，输出编号
#   handoff.sh mark <编号> <returned|accepted|rejected|dropped|failed> [一句话] [条数…]  记后面的一步
#       rejected 是退回重做；dropped 是交回的不用了，不是做错了（别处已经做好、方向改了），不再派。
#       审查交回时带 --must N --advice N（必须改、建议各几条）；
#       核对完审查带 --fixed N --later N --false N（改了、留待办、不属实各几条，加起来等于必须改的条数）；
#       交回时没记上条数的，核对时把 --must N --advice N 一起写上。同一步再记一次是更正，不是新的一步
#   handoff.sh rounds <codex|gemini|verify> <动词> <做什么>    这场对话里同一件事已经派过几次
#   handoff.sh reviews [天数]                                 近几天 Codex 审查的条数和去向，默认 7 天
#
# 记录在 ~/.local/state/handoffs/<编号>.json，一件交接一个文件，每一步一条。
set -uo pipefail

dir="${HANDOFF_DIR:-$HOME/.local/state/handoffs}"
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

[ $# -ge 1 ] || usage
cmd=$1; shift
mkdir -p "$dir" || { echo "建不了交接记录的目录：$dir" >&2; exit 1; }

case "$cmd" in
open)
    [ $# -ge 3 ] || usage
    to=$1; verb=$2; what=$3; shift 3
    where=""; id=""
    while [ $# -gt 0 ]; do
        case "$1" in
        --where) [ $# -ge 2 ] || usage; where=$2; shift 2 ;;
        --id) [ $# -ge 2 ] || usage; id=$2; shift 2 ;;
        *) usage ;;
        esac
    done
    case "$to" in codex|gemini|verify) ;; *) usage ;; esac
    [ -n "$id" ] || id="$(date +%Y%m%d-%H%M%S)-$$"
    id=$(printf '%s' "$id" | tr '/' '-')
    HANDOFF_FILE="$dir/$id.json" HANDOFF_ID="$id" HANDOFF_TO="$to" HANDOFF_VERB="$verb" \
    HANDOFF_WHAT="$what" HANDOFF_WHERE="$where" python3 - <<'PY' || { echo "交接没记上：$id" >&2; exit 1; }
import datetime, json, os
now = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
record = {
    "id": os.environ["HANDOFF_ID"],
    "to": os.environ["HANDOFF_TO"],
    "verb": os.environ["HANDOFF_VERB"],
    "what": " ".join(os.environ["HANDOFF_WHAT"].split())[:80],
    # 发起这次交接的 Claude 会话：桌面应用里的编号，和对话记录的编号。
    "session": os.environ.get("CLAUDE_CODE_HOST_SESSION_ID", ""),
    "conversation": os.environ.get("CLAUDE_CODE_SESSION_ID", ""),
    "cwd": os.getcwd(),
    "where": os.environ["HANDOFF_WHERE"],
    "events": [{"at": now, "stage": "sent", "note": ""}],
}
path = os.environ["HANDOFF_FILE"]
with open(path + ".tmp", "w", encoding="utf-8") as out:
    json.dump(record, out, ensure_ascii=False, indent=1)
os.replace(path + ".tmp", path)
PY
    echo "$id"
    ;;
mark)
    [ $# -ge 2 ] || usage
    id=$(printf '%s' "$1" | tr '/' '-'); stage=$2; shift 2
    case "$stage" in returned|accepted|rejected|dropped|failed) ;; *) usage ;; esac
    note=""; counts=""
    while [ $# -gt 0 ]; do
        case "$1" in
        --must|--advice|--fixed|--later|--false)
            [ $# -ge 2 ] || usage
            case "$2" in ''|*[!0-9]*) echo "$1 后面要写条数" >&2; exit 2 ;; esac
            counts="$counts ${1#--}=$2"; shift 2 ;;
        --*) usage ;;
        *) note=$1; shift ;;
        esac
    done
    [ -f "$dir/$id.json" ] || { echo "没有这条交接记录：$id" >&2; exit 1; }
    HANDOFF_FILE="$dir/$id.json" HANDOFF_STAGE="$stage" HANDOFF_NOTE="$note" HANDOFF_COUNTS="$counts" python3 - <<'PY'
import datetime, json, os, sys
import fcntl
path = os.environ["HANDOFF_FILE"]
directory = os.open(os.path.dirname(os.path.abspath(path)), os.O_RDONLY)
fcntl.flock(directory, fcntl.LOCK_EX)
with open(path, encoding="utf-8") as source:
    record = json.load(source)
now = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
events = record.setdefault("events", [])
stage = os.environ["HANDOFF_STAGE"]
last = events[-1]["stage"] if events else ""
note = " ".join(os.environ["HANDOFF_NOTE"].split())[:120]
counts = {key: int(value) for key, value in (pair.split("=") for pair in os.environ["HANDOFF_COUNTS"].split())}
# 同一步再记一次，什么都没带，或者合并之后又检查了一遍回答，都不是新的一步：检查可以重复跑。
if (stage == last and not note and not counts) or (stage == "returned" and last == "accepted"):
    raise SystemExit(0)
if stage == last:
    # 更正：没重说的照旧，只换掉这次说了的。
    counts = {**events[-1].get("counts", {}), **counts}
    note = note or events[-1].get("note", "")
# 审查的每条必须改，核对完都要有去向：一周后看误报多不多，靠的就是这几个数。
if stage == "accepted" and record.get("verb") == "审":
    found = next((e.get("counts", {}) for e in reversed(events) if e["stage"] == "returned"), {})
    if "must" in found and "must" in counts and counts["must"] != found["must"]:
        sys.exit(f"交回时记的是必须改 {found['must']} 条，这里写的是 {counts['must']} 条：去掉 --must，或先弄清哪个对。")
    must = found.get("must", counts.get("must"))
    went = sum(counts.get(key, 0) for key in ("fixed", "later", "false"))
    if must is None and went:
        sys.exit("这次审查交回时没记上条数：自己数一下，核对时一起写上，例如 --must 3 --advice 1 --fixed 2 --later 1 --false 0。")
    if must is not None and went != must:
        sys.exit(f"这次审查有 {must} 条必须改：核对完写清每条的去向，三个数加起来要等于 {must}。"
                 "例如 --fixed 2 --later 1 --false 0（改了、留待办、不属实各几条）。")
event = {"at": now, "stage": stage, "note": note}
if counts:
    event["counts"] = counts
if stage == last:
    # 更正：这一步还是原来那个时间。
    event["at"] = events[-1]["at"]
    events[-1] = event
else:
    events.append(event)
with open(path + ".tmp", "w", encoding="utf-8") as out:
    json.dump(record, out, ensure_ascii=False, indent=1)
os.replace(path + ".tmp", path)
PY
    code=$?
    [ $code -eq 0 ] || { echo "这一步没记上：$id" >&2; exit 1; }
    ;;
rounds)
    [ $# -eq 3 ] || usage
    HANDOFF_DIR_="$dir" HANDOFF_TO="$1" HANDOFF_VERB="$2" HANDOFF_WHAT="$3" python3 - <<'PY'
import glob, json, os
what = " ".join(os.environ["HANDOFF_WHAT"].split())[:80]
mine = os.environ.get("CLAUDE_CODE_SESSION_ID", "")
count = 0
for path in glob.glob(os.path.join(os.environ["HANDOFF_DIR_"], "*.json")):
    try:
        with open(path, encoding="utf-8") as source:
            record = json.load(source)
    except (OSError, ValueError):
        continue
    if (record.get("conversation"), record.get("to"), record.get("verb"), record.get("what")) == \
            (mine, os.environ["HANDOFF_TO"], os.environ["HANDOFF_VERB"], what):
        count += 1
print(count)
PY
    ;;
reviews)
    days=${1:-7}
    case "$days" in ''|*[!0-9]*) usage ;; esac
    HANDOFF_DIR_="$dir" HANDOFF_DAYS="$days" python3 - <<'PY'
import datetime, glob, json, os
days = int(os.environ["HANDOFF_DAYS"])
since = datetime.datetime.now().astimezone() - datetime.timedelta(days=days)
rows, running, broken = [], 0, 0
for path in sorted(glob.glob(os.path.join(os.environ["HANDOFF_DIR_"], "*.json"))):
    try:
        with open(path, encoding="utf-8") as source:
            record = json.load(source)
        events = record["events"]
        if record.get("to") != "codex" or record.get("verb") != "审":
            continue
        done = next((e for e in reversed(events) if e["stage"] == "accepted"), None)
        # 交回那一步要是没记上，核对过的也算审完，时间按核对的算。
        back = next((e for e in reversed(events) if e["stage"] == "returned"), None) or done
        # 审完的按交回的时间算；还在审的、没审完的另外数，不算进「审完」。
        if back is None:
            if datetime.datetime.fromisoformat(events[-1]["at"]) >= since:
                if events[-1]["stage"] == "failed":
                    broken += 1
                else:
                    running += 1
            continue
        if datetime.datetime.fromisoformat(back["at"]) < since:
            continue
    except (OSError, ValueError, KeyError, IndexError):
        continue
    # 条数在交回那一步；交回时没记上的，在核对那一步补。
    found = next((e["counts"] for e in (back, done) if e and "must" in e.get("counts", {})), None)
    rows.append((record.get("what", ""), found, done.get("counts", {}) if done else None))
counted = [row for row in rows if row[1] is not None]
must = sum(row[1].get("must", 0) for row in counted)
advice = sum(row[1].get("advice", 0) for row in counted)
checked = [row for row in counted if row[2] is not None]
fixed, later, false = (sum(row[2].get(key, 0) for row in checked) for key in ("fixed", "later", "false"))
waiting = sum(1 for row in counted if row[2] is None and row[1].get("must", 0) > 0)
print(f"近 {days} 天 Codex 审完 {len(rows)} 次：必须改 {must} 条（改了 {fixed}，留待办 {later}，不属实 {false}），建议 {advice} 条。")
if waiting:
    print(f"还有 {waiting} 次提了必须改的没核对。")
if len(rows) > len(counted):
    print(f"另有 {len(rows) - len(counted)} 次交回时没写条数，核对时也没补。")
if running:
    print(f"还在审 {running} 次。")
if broken:
    print(f"没审完 {broken} 次。")
for what, found, done in rows:
    if found is None:
        state = "没有条数"
    elif done is None:
        state = f"必须改 {found.get('must', 0)}，建议 {found.get('advice', 0)}，没核对"
    else:
        state = f"必须改 {found.get('must', 0)}：改了 {done.get('fixed', 0)}，留待办 {done.get('later', 0)}，不属实 {done.get('false', 0)}"
    print(f"  {what}：{state}")
PY
    ;;
*) usage ;;
esac
