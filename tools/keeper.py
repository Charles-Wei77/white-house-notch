"""看一眼装好的白宫刘海和它靠的两样东西，launchd 每分钟跑一次。

- 刘海没按正常步骤退出（崩了、被强杀）：重新打开，提醒一次。你点 ⏻ 关掉的不算，
  刘海正常退出时会收走 running 这个标记。
- 关机、重启、注销时，开了「登录时启动」的刘海把标记改成 login。登录以后系统会自己打开它，
  没打开就由这里打开，只记日志不提醒。
- 刘海开着但 4318 端口不通，或 Claude 的设置里没有它的钩子：提醒一次。
- 夜间执行器（AUTOLOOP，3350 端口）装了却没在运行：提醒一次。
同一件事好了再坏才会再提醒。正在装新版时什么都不做。

python3 tools/keeper.py --install   装上（复制到 ~/.local/share/white-house-notch，登记 launchd）
python3 tools/keeper.py --uninstall 卸掉
只用标准库，/usr/bin/python3（3.9）能跑。
"""
import fcntl
import json
import os
import plistlib
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
STATE = HOME / ".local/state/white-house-notch"
APP = HOME / "Applications/白宫刘海.app"
# One per user account, named after it.
LABEL = f"com.{Path.home().name}.white-house-keeper"
INSTALLED = HOME / ".local/share/white-house-notch/keeper.py"
PLIST = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
LOG = HOME / "Library/Logs/WhiteHouseNotch/keeper.log"

# A crash on every launch must not turn into a relaunch every minute.
RELAUNCH_LIMIT = 3
RELAUNCH_WINDOW = 600
# A port closed on one look may be the thing starting up: two looks running count.
LOOKS_BEFORE_TELLING = 2
# With a mark left for the login, macOS is about to open the app itself: this many looks running
# find it missing first. Looks, one a minute and only while someone is logged in, and not the
# mark's age: it was left when the Mac went down, maybe the evening before.
LOGIN_LOOKS = 3

MESSAGES = {
    "gone": "白宫刘海意外退出，已重新打开",
    "login": "登录以后白宫刘海没开着，已打开",
    "loop": "白宫刘海连着退出了 3 次，先不重开，过 10 分钟再试",
    "port": "白宫刘海开着，但 4318 端口不通，收不到 Claude 的授权和提问",
    "hooks": "Claude 的设置里没有白宫刘海的钩子，授权和提问到不了刘海",
    "executor": "夜间执行器（AUTOLOOP）没在运行，夜里的事不会有人办",
}


def decide(seen, memory, now):
    """What to do about what was seen. Pure: `seen` is this look, `memory` what earlier looks left.

    seen: marked, login, alive, installing, port, hooks, executor_expected, executor (booleans)
    Returns (relaunch, tell, memory): whether to open the app, the MESSAGES keys to tell now,
    and the memory to keep.
    """
    memory = {
        "told": list(memory.get("told", [])),
        "bad": dict(memory.get("bad", {})),
        "relaunched": [t for t in memory.get("relaunched", []) if now - t < RELAUNCH_WINDOW],
        "login": memory.get("login", 0),
    }
    if seen["installing"]:
        return False, [], memory
    memory["login"] = memory["login"] + 1 if seen["login"] and not seen["alive"] else 0
    tell = []

    def standing(key, wrong):
        """A condition that lasts: told once it has been wrong for enough looks, again only after it mended."""
        if not wrong:
            memory["bad"].pop(key, None)
            if key in memory["told"]:
                memory["told"].remove(key)
            return
        memory["bad"][key] = memory["bad"].get(key, 0) + 1
        if memory["bad"][key] >= LOOKS_BEFORE_TELLING and key not in memory["told"]:
            memory["told"].append(key)
            tell.append(key)

    relaunch = False
    if seen["marked"] and not seen["alive"] and not 0 < memory["login"] < LOGIN_LOOKS:
        if len(memory["relaunched"]) < RELAUNCH_LIMIT:
            relaunch = True
            memory["relaunched"].append(now)
            # Still dying since the loop was told: opened again without another word.
            if "loop" not in memory["told"]:
                tell.append("login" if seen["login"] else "gone")
        elif "loop" not in memory["told"]:
            memory["told"].append("loop")
            tell.append("loop")
    elif seen["alive"] and not memory["relaunched"] and "loop" in memory["told"]:
        memory["told"].remove("loop")

    standing("port", seen["alive"] and not seen["port"])
    standing("hooks", seen["alive"] and not seen["hooks"])
    standing("executor", seen["executor_expected"] and not seen["executor"])
    return relaunch, tell, memory


def port_open(port):
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            return True
    except OSError:
        return False


def installing(state):
    """`install_release.py` holds this lock from before it stops the old build until the new one runs."""
    try:
        with (state / "install.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                return True
            fcntl.flock(lock, fcntl.LOCK_UN)
    except OSError:
        pass
    return False


def mark(state):
    """(marked, login): whether the app should be open, and whether that is since a login (`RunningMark`)."""
    try:
        return True, (state / "running").read_text(encoding="utf-8") == "login"
    except OSError:
        return False, False


def look(state=STATE, app=APP):
    binary = str(app / "Contents/MacOS") + "/"
    alive = subprocess.run(["/usr/bin/pgrep", "-f", "^" + binary], capture_output=True, check=False).returncode == 0
    try:
        settings = json.loads((HOME / ".claude/settings.json").read_text(encoding="utf-8"))
        events = settings.get("hooks", {})

        def installed(event, route):
            return any(
                ":4318/" + route in handler.get("command", "")
                for group in events.get(event, []) if isinstance(group, dict)
                for handler in group.get("hooks", []) if isinstance(handler, dict)
            )

        hooks = installed("PermissionRequest", "permission-hook") and installed("PreToolUse", "claude-hook")
    except (ValueError, AttributeError, TypeError):
        hooks = False
    except OSError:
        hooks = True  # No settings to read is not this one's finding.
    marked, login = mark(state)
    return {
        "marked": marked,
        "login": login,
        "alive": alive,
        "installing": installing(state),
        "port": port_open(4318),
        "hooks": hooks,
        "executor_expected": (HOME / "Library/LaunchAgents/agent-autoloop.plist").exists(),
        "executor": port_open(3350),
    }


def notify(text):
    script = 'display notification "{}" with title "白宫刘海"'.format(text.replace('"', "'"))
    subprocess.run(["/usr/bin/osascript", "-e", script], capture_output=True, check=False)


def run(state=STATE, app=APP):
    state.mkdir(parents=True, exist_ok=True)
    memory_file = state / "keeper.json"
    try:
        memory = json.loads(memory_file.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        memory = {}
    relaunch, tell, memory = decide(look(state, app), memory, time.time())
    if relaunch and subprocess.run(["/usr/bin/open", str(app)], check=False).returncode != 0:
        tell = [key for key in tell if key not in ("gone", "login")]
    if tell:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with LOG.open("a", encoding="utf-8") as log:
            for key in tell:
                log.write("{} {}\n".format(time.strftime("%Y-%m-%dT%H:%M:%S"), MESSAGES[key]))
                if key != "login":
                    notify(MESSAGES[key])
    memory_file.write_text(json.dumps(memory), encoding="utf-8")


def launchctl(*args):
    return subprocess.run(["/bin/launchctl", *args], capture_output=True, text=True, check=False)


def install():
    """Idempotent: the installed copy follows this file, and launchd is told only when the job changed."""
    INSTALLED.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(Path(__file__).resolve(), INSTALLED)
    job = {
        "Label": LABEL,
        "ProgramArguments": ["/usr/bin/python3", str(INSTALLED)],
        "StartInterval": 60,
        "RunAtLoad": True,
        "ProcessType": "Background",
        "StandardErrorPath": str(LOG.parent / "keeper.err.log"),
    }
    wanted = plistlib.dumps(job)
    target = f"gui/{os.getuid()}"
    loaded = launchctl("print", f"{target}/{LABEL}").returncode == 0
    if PLIST.exists() and PLIST.read_bytes() == wanted and loaded:
        return "看守已在运行。"
    LOG.parent.mkdir(parents=True, exist_ok=True)
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    if loaded:
        launchctl("bootout", f"{target}/{LABEL}")
    PLIST.write_bytes(wanted)
    done = launchctl("bootstrap", target, str(PLIST))
    if done.returncode != 0:
        raise RuntimeError("launchd 没收下看守：" + done.stderr.strip())
    return "看守已装上，每分钟看一次。"


def uninstall():
    launchctl("bootout", f"gui/{os.getuid()}/{LABEL}")
    for path in (PLIST, INSTALLED, STATE / "keeper.json"):
        if path.exists():
            path.unlink()
    return "看守已卸掉。"


if __name__ == "__main__":
    if sys.argv[1:] == ["--install"]:
        print(install())
    elif sys.argv[1:] == ["--uninstall"]:
        print(uninstall())
    elif not sys.argv[1:]:
        run()
    else:
        raise SystemExit(__doc__)
