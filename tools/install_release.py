"""Build and install this Mac's signed release. No lock on development or verification."""

import argparse
import fcntl
import hashlib
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import uuid
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOME = Path.home()
TARGET = HOME / "Applications/白宫刘海.app"
STATE = HOME / ".local/state/white-house-notch"


def signing_team() -> str:
    """This Mac's Apple developer team: DEVELOPMENT_TEAM in the environment, else in tools/local.env."""
    team = os.environ.get("DEVELOPMENT_TEAM", "")
    env = ROOT / "tools/local.env"
    if not team and env.exists():
        for line in env.read_text().splitlines():
            key, _, value = line.partition("=")
            if key.strip() == "DEVELOPMENT_TEAM":
                team = value.strip()
    if not team:
        sys.exit("没有签名团队：在 tools/local.env 里写一行 DEVELOPMENT_TEAM=<你的 Apple 开发团队编号>。")
    return team


IDENTIFIER = "com.charles.whitehousenotch"
IDLE_TIMEOUT = 20 * 60
IDLE_INTERVAL = 5
INPUTS = (
    "ClangNotch",
    "ClangNotch.xcodeproj",
    "ClangNotch.entitlements",
    "Info.plist",
    "EnergyHelper",
    "NowPlayingBridge",
    "assets",
    "icon.png",
)


def output(*args, env=None):
    return subprocess.check_output(args, cwd=ROOT, text=True, env=env).strip()


def version(commit):
    if (
        ROOT != (HOME / "Desktop/白宫刘海").resolve()
        or output("git", "branch", "--show-current") != "white-house"
    ):
        raise RuntimeError("请先把获准的改动合到白宫刘海主目录的 white-house 分支。")
    if not re.fullmatch("[0-9a-f]{7,40}", commit) or not output("git", "rev-parse", "HEAD").startswith(
        commit
    ):
        raise RuntimeError("当前分支与要安装的提交不一致，请核对版本，未安装。")
    if output("git", "status", "--porcelain", "-uall", "--", *INPUTS):
        raise RuntimeError("正式版源码有未提交改动，请核对后再装。")
    # Documentation and test-only commits do not change the app.
    inputs = output("git", "ls-tree", "-r", commit, "--", *INPUTS)
    return hashlib.sha256((inputs + "\n" + output("xcodebuild", "-version")).encode()).hexdigest()


def signed_id(app):
    if app.is_symlink():
        raise RuntimeError("应用目录是链接，未替换。")
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    info = subprocess.run(
        ["codesign", "-dv", "--verbose=4", app], capture_output=True, text=True, check=True
    )
    fields = dict(line.split("=", 1) for line in info.stderr.splitlines() if "=" in line)
    if (
        fields.get("Identifier") != IDENTIFIER
        or fields.get("TeamIdentifier") != signing_team()
        or not fields.get("CDHash")
    ):
        raise RuntimeError("应用标识或签名团队不符，未接受这份应用。")
    return fields["CDHash"]


def processes(fields):
    # One language for ps: in a Chinese one its dates have other words, in C the path's 白宫 are escapes.
    return output("/bin/ps", "-ax", "-o", fields, env={**os.environ, "LC_ALL": "en_US.UTF-8"}).splitlines()


def running(app):
    binary = str(app / "Contents/MacOS/ClangNotch")
    matches = []
    for line in processes("pid=,lstart=,comm="):
        parts = line.split(None, 6)
        if len(parts) == 7 and parts[-1] == binary:
            matches.append((int(parts[0]), " ".join(parts[1:6])))
    if len(matches) > 1:
        raise RuntimeError("正式路径有多个进程，无法确定目标，已停止。")
    return matches[0] if matches else None


def healthy(app):
    proc = running(app)
    if not proc:
        return False
    listener = subprocess.run(
        ["/usr/sbin/lsof", "-nP", "-a", "-p", str(proc[0]), "-iTCP:4318", "-sTCP:LISTEN", "-Fp"],
        text=True,
        capture_output=True,
        check=False,
    )
    return (
        listener.returncode == 0
        and f"p{proc[0]}" in listener.stdout.splitlines()
        and running(app) == proc
    )


def other_copy(target):
    # SingleInstance.swift can activate or quit another copy during a Release launch.
    binary = str(target / "Contents/MacOS/ClangNotch")
    return any(
        path.endswith("/Contents/MacOS/ClangNotch") and path != binary
        for path in processes("comm=")
    )


def check_install_window(target):
    if other_copy(target):
        raise RuntimeError("另有刘海副本在运行，暂缓安装。请等该副本自行退出。")


def launch(app):
    subprocess.run(["/usr/bin/open", app], check=True)
    for _ in range(60):
        if healthy(app):
            return
        time.sleep(0.25)
    raise RuntimeError("新进程未在 4318 端口就绪。")


def stop(app, expected, recheck):
    deadline = None
    while True:
        if running(app) != expected:
            raise RuntimeError("运行中的正式版已变化，未退出新进程。")
        if not expected:
            check_install_window(app)
            return
        # Requests stay connected until a decision or hand-back.
        fields = output(
            "/usr/sbin/lsof", "-nP", "-a", "-p", str(expected[0]), "-iTCP:4318", "-FpT"
        ).splitlines()
        count = sum(field.startswith("f") for field in fields)
        if f"p{expected[0]}" not in fields or "TST=LISTEN" not in fields or not count:
            raise RuntimeError("正式版有请求尚未结束或无法确认空闲，未退出。请稍后再装。")
        # A verification copy another session started exits by itself within a minute or two.
        busy = "有请求尚未结束" if count != 1 else "旁边另有刘海副本在运行" if other_copy(app) else None
        if not busy:
            break
        if deadline is None:
            deadline = time.monotonic() + IDLE_TIMEOUT
            print(f"正式版{busy}，正在等待空闲，最长等待 {IDLE_TIMEOUT / 60:g} 分钟。", flush=True)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError(f"已等待 {IDLE_TIMEOUT / 60:g} 分钟，正式版仍未空闲（{busy}），未退出。请稍后再装。")
        time.sleep(min(IDLE_INTERVAL, remaining))
        recheck()

    if running(app) != expected:
        raise RuntimeError("运行中的正式版已变化，未退出新进程。")
    os.kill(expected[0], signal.SIGTERM)
    for _ in range(50):
        if running(app) is None:
            return
        time.sleep(0.1)
    raise RuntimeError("旧版没有完全退出，未替换。")


def snapshot(commit, directory):
    # A worktree edit followed by a revert is invisible to before/after status checks.
    with tempfile.TemporaryFile() as archive:
        subprocess.run(
            ["git", "archive", "--format=tar", commit, "--", *INPUTS],
            cwd=ROOT,
            stdout=archive,
            check=True,
        )
        archive.seek(0)
        subprocess.run(["/usr/bin/tar", "-xf", "-"], cwd=directory, stdin=archive, check=True)


def build(lock_fd, commit):
    with tempfile.TemporaryDirectory(prefix="white-house-source-") as source:
        snapshot(commit, source)
        return compile_release(lock_fd, source)


def compile_release(lock_fd, source):
    derived = ROOT / "build/WhiteHouseRelease"
    subprocess.run(
        [
            "xcodebuild",
            "-project",
            "ClangNotch.xcodeproj",
            "-scheme",
            "ClangNotch",
            "-configuration",
            "Release",
            "-derivedDataPath",
            derived,
            f"DEVELOPMENT_TEAM={signing_team()}",
            "build",
            "-quiet",
        ],
        cwd=source,
        check=True,
        pass_fds=(lock_fd,),
    )
    app = derived / "Build/Products/Release/ClangNotch.app"
    # Development signing adds it unless the project says not to (CODE_SIGN_INJECT_BASE_ENTITLEMENTS), and
    # the energy helper of a Release build refuses an app that has it: the energy mode never changed.
    if "get-task-allow" in output("codesign", "-d", "--entitlements", "-", "--xml", app):
        raise RuntimeError("编译出的正式版带着调试权限（get-task-allow），能耗辅助程序会拒绝它，未安装。")
    return app


def replace(target, staged, original, trash, identity, recheck):
    stamp = datetime.now().strftime("%Y%m%d-%H%M%S") + "-" + uuid.uuid4().hex[:8]
    backup = trash / f"{stamp}-白宫刘海旧版.app"
    was_running = original[1]
    stop(target, was_running, recheck)
    moved = placed = False
    try:
        if original[0]:
            target.rename(backup)
            moved = True
        staged.rename(target)
        placed = True
        check_install_window(target)
        launch(target)
        if signed_id(target) != identity or not healthy(target):
            raise RuntimeError("正式版签名、进程或监听未通过复核。")
    except BaseException as failure:
        # Never terminate an unowned relaunch or undo a user's decision to quit.
        try:
            if running(target) is not None:
                raise RuntimeError("正式路径仍有进程，未退出或移动它")
            if placed:
                if signed_id(target) != identity:
                    raise RuntimeError("安装包已经变化，未移动它")
                target.rename(trash / f"{stamp}-白宫刘海启动失败.app")
            if moved:
                if target.exists() or target.is_symlink():
                    raise RuntimeError("正式路径已被占用，未覆盖")
                backup.rename(target)
        except Exception as rollback:
            location = backup if moved else "未移走旧版"
            raise RuntimeError(
                f"安装异常（{failure}），未完成回退（{rollback}）。旧版：{location}。请核实 {target}"
            ) from rollback
        reason = str(failure).rstrip("。")
        raise RuntimeError(
            f"{reason}。已恢复安装前的文件状态，脚本不再启动它；看守会在一分钟左右重新打开旧版，用户自己点 ⏻ 关的除外。"
        ) from failure
    if moved:
        print("旧版保留在", backup)


def coordinate(commit, target, state, trash):
    requested = version(commit)
    state.mkdir(parents=True, exist_ok=True)
    receipt = state / "installed.txt"
    with (state / "install.lock").open("a") as lock:
        waited = False
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            waited = True
            print("另一会话正在处理正式安装，等待核对结果。", flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
        if version(commit) != requested:
            raise RuntimeError("等待期间版本变化，未安装。")
        old = signed_id(target) if target.exists() or target.is_symlink() else None
        if old and receipt.is_file() and receipt.read_text().splitlines()[:2] == [requested, old]:
            if not healthy(target):
                raise RuntimeError("同版已安装，但当前未确认运行。请核实是否主动退出，不重复安装。")
            return "同版签名、进程和端口均已核对，未重复编译或安装。"
        if waited:
            raise RuntimeError("前一会话未完成同版安装，请核对其结果和目标版本，未覆盖。")
        original = (old, running(target))
        if old and not original[1]:
            raise RuntimeError("正式版当前已退出，请核实是否主动退出，未编译或启动。")
        product = build(lock.fileno(), commit)
        identity = signed_id(product)
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=target.parent, prefix=".white-house-") as tmp:
            staged = Path(tmp) / target.name
            subprocess.run(["/usr/bin/ditto", product, staged], check=True)

            def recheck(phase="等待期间"):
                if signed_id(staged) != identity or version(commit) != requested:
                    raise RuntimeError(f"{phase}源码或安装包变化，未替换。")
                current = (signed_id(target) if target.exists() or target.is_symlink() else None, running(target))
                if current != original:
                    raise RuntimeError(f"{phase}正式版或进程变化，未替换。")

            recheck("编译期间")
            if old != identity:
                replace(target, staged, original, trash, identity, recheck)
            elif not healthy(target):
                raise RuntimeError("正式版签名、进程或监听未通过复核，未记录成功。")
            temp = state / "installed.tmp"
            try:
                # The source's fingerprint, the app's signature, and which commit that was.
                temp.write_text(f"{requested}\n{identity}\n{commit}")
                temp.replace(receipt)
            except OSError as exc:
                return f"正式版已核验成功，记录未写入（{exc}）。无需重装，下次可能重新编译。"
            return (
                "已核对正式版签名、进程和 4318 端口。"
                if old != identity
                else "相同安装包已在运行，未替换。"
            )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("commit", help="获准安装的 white-house 提交号，至少 7 位")
    try:
        print(coordinate(parser.parse_args().commit, TARGET, STATE, HOME / ".Trash"))
        # The keeper that reopens a build gone without quitting follows the repository's copy.
        subprocess.run([sys.executable, str(Path(__file__).with_name("keeper.py")), "--install"], check=True)
    except (OSError, RuntimeError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f"正式安装未完成：{exc}") from exc
