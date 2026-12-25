"""The keeper's decisions, and one look in a disposable folder. Never opens or quits an app."""

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools import keeper

FINE = {"marked": True, "login": False, "alive": True, "installing": False, "port": True, "hooks": True,
        "executor_expected": True, "executor": True}


def seen(**changes):
    return {**FINE, **changes}


class Decisions(unittest.TestCase):
    def test_all_well_does_nothing(self):
        self.assertEqual(keeper.decide(FINE, {}, 0)[:2], (False, []))

    def test_quit_in_order_is_left_alone(self):
        # ⏻ takes the mark away: not running and not marked is the user's own doing.
        self.assertEqual(keeper.decide(seen(marked=False, alive=False, port=False), {}, 0)[:2], (False, []))

    def test_gone_without_quitting_is_reopened_and_told(self):
        relaunch, tell, _ = keeper.decide(seen(alive=False, port=False), {}, 0)
        self.assertTrue(relaunch)
        self.assertEqual(tell, ["gone"])

    def test_not_open_after_a_login_is_opened(self):
        # 2026-12-20: the login item led to a deleted test build, and no notch came for a day.
        # macOS has its time first, counted from the login however old the mark is.
        memory, opened = {}, []
        for look in range(keeper.LOGIN_LOOKS):
            relaunch, tell, memory = keeper.decide(seen(login=True, alive=False, port=False), memory, look * 60)
            opened.append((relaunch, tell))
        self.assertEqual(opened, [(False, [])] * (keeper.LOGIN_LOOKS - 1) + [(True, ["login"])])
        self.assertEqual(keeper.decide(seen(login=True), {}, 0)[:2], (False, []))
        # One that macOS did open starts the count again.
        self.assertEqual(keeper.decide(FINE, memory, 0)[2]["login"], 0)

    def test_install_under_way_is_left_alone(self):
        self.assertEqual(keeper.decide(seen(alive=False, port=False, installing=True), {}, 0)[:2], (False, []))

    def test_a_build_that_keeps_dying_is_not_reopened_forever(self):
        memory, opened, told = {}, 0, []
        for minute in range(8):
            relaunch, tell, memory = keeper.decide(seen(alive=False, port=False), memory, minute * 60)
            opened += relaunch
            told += tell
        self.assertEqual(opened, keeper.RELAUNCH_LIMIT)
        self.assertEqual(told, ["gone"] * keeper.RELAUNCH_LIMIT + ["loop"])
        # Ten minutes on it tries again, without telling it all over.
        later = 8 * 60 + keeper.RELAUNCH_WINDOW
        relaunch, tell, memory = keeper.decide(seen(alive=False, port=False), memory, later)
        self.assertEqual((relaunch, tell), (True, []))
        _, _, memory = keeper.decide(FINE, memory, later + 60)
        relaunch, tell, memory = keeper.decide(seen(alive=False, port=False), memory, later + 120)
        self.assertEqual((relaunch, tell), (True, []))
        # Open for ten minutes, it is well: the next time is news again.
        _, _, memory = keeper.decide(FINE, memory, later + 120 + keeper.RELAUNCH_WINDOW)
        self.assertEqual(keeper.decide(seen(alive=False, port=False), memory, later + 180 + keeper.RELAUNCH_WINDOW)[1], ["gone"])

    def test_a_closed_port_is_told_once_after_two_looks_and_again_only_after_it_mended(self):
        memory, told = {}, []
        for _ in range(5):
            _, tell, memory = keeper.decide(seen(port=False), memory, 0)
            told.append(tell)
        self.assertEqual(told, [[], ["port"], [], [], []])
        _, tell, memory = keeper.decide(FINE, memory, 0)
        self.assertEqual(tell, [])
        _, _, memory = keeper.decide(seen(port=False), memory, 0)
        self.assertEqual(keeper.decide(seen(port=False), memory, 0)[1], ["port"])

    def test_the_executor_is_only_missed_where_it_is_installed(self):
        memory = {}
        for _ in range(3):
            _, tell, memory = keeper.decide(seen(executor_expected=False, executor=False), memory, 0)
            self.assertEqual(tell, [])
        _, _, memory = keeper.decide(seen(executor=False), {}, 0)
        self.assertEqual(keeper.decide(seen(executor=False), memory, 0)[1], ["executor"])

    def test_missing_hooks_are_told_while_the_notch_runs(self):
        _, _, memory = keeper.decide(seen(hooks=False), {}, 0)
        self.assertEqual(keeper.decide(seen(hooks=False), memory, 0)[1], ["hooks"])
        self.assertEqual(keeper.decide(seen(alive=False, marked=False, port=False, hooks=False), memory, 0)[1], [])


class OneLook(unittest.TestCase):
    def test_run_reopens_tells_and_remembers(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder) / "state"
            app = Path(folder) / "installed.app"
            calls = []
            with patch.object(keeper, "look", return_value=seen(alive=False, port=False)), \
                 patch.object(keeper, "LOG", Path(folder) / "keeper.log"), \
                 patch.object(keeper.subprocess, "run", side_effect=lambda cmd, **_: calls.append(cmd) or subprocess.CompletedProcess(cmd, 0)):
                keeper.run(state, app)
            self.assertIn(["/usr/bin/open", str(app)], calls)
            self.assertTrue(any(cmd[0] == "/usr/bin/osascript" for cmd in calls))
            self.assertIn(keeper.MESSAGES["gone"], (Path(folder) / "keeper.log").read_text(encoding="utf-8"))
            self.assertEqual(len(keeper.json.loads((state / "keeper.json").read_text())["relaunched"]), 1)

    def test_the_mark_says_whether_it_was_left_for_a_login(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            self.assertEqual(keeper.mark(state), (False, False))
            (state / "running").write_text("4242")
            self.assertEqual(keeper.mark(state), (True, False))
            (state / "running").write_text("login")
            self.assertEqual(keeper.mark(state), (True, True))

    def test_opened_after_a_login_is_logged_without_a_notification(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            (state / "keeper.json").write_text(keeper.json.dumps({"login": keeper.LOGIN_LOOKS - 1}))
            calls = []
            with patch.object(keeper, "look", return_value=seen(login=True, alive=False, port=False)), \
                 patch.object(keeper, "LOG", state / "keeper.log"), \
                 patch.object(keeper, "notify") as notify, \
                 patch.object(keeper.subprocess, "run", side_effect=lambda cmd, **_: calls.append(cmd) or subprocess.CompletedProcess(cmd, 0)):
                keeper.run(state, state / "installed.app")
            self.assertEqual(calls, [["/usr/bin/open", str(state / "installed.app")]])
            notify.assert_not_called()
            self.assertIn(keeper.MESSAGES["login"], (state / "keeper.log").read_text(encoding="utf-8"))

    def test_status_line_and_notifications_are_not_decision_hooks(self):
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder)
            settings = home / ".claude/settings.json"
            settings.parent.mkdir()
            def group(route):
                return [{"hooks": [{"type": "command", "command": "curl http://127.0.0.1:4318/" + route}]}]
            hooks = {"Notification": group("claude-hook")}
            with patch.object(keeper, "HOME", home), patch.object(keeper, "port_open"), patch.object(keeper.subprocess, "run"):
                for event, route, ready in [(None, None, False), ("PermissionRequest", "permission-hook", False),
                                            ("PreToolUse", "claude-hook", True)]:
                    if event:
                        hooks[event] = group(route)
                    settings.write_text(keeper.json.dumps({"hooks": hooks, "statusLine": {"command": "4318"}}))
                    self.assertEqual(keeper.look(home, home / "app")["hooks"], ready)
                settings.write_bytes(bytes([0xff]))
                self.assertFalse(keeper.look(home, home / "app")["hooks"])

    def test_failed_open_never_claims_a_restart(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            with patch.object(keeper, "look", return_value=seen(alive=False)), \
                 patch.object(keeper, "LOG", state / "keeper.log"), \
                 patch.object(keeper.subprocess, "run", return_value=subprocess.CompletedProcess([], 1)), \
                 patch.object(keeper, "notify") as notify:
                keeper.run(state, state / "missing.app")
                notify.assert_not_called()
            self.assertEqual(len(keeper.json.loads((state / "keeper.json").read_text())["relaunched"]), 1)

    def test_an_install_holding_the_lock_is_seen(self):
        with tempfile.TemporaryDirectory() as folder:
            state = Path(folder)
            self.assertFalse(keeper.installing(state))
            with (state / "install.lock").open("a") as lock:
                keeper.fcntl.flock(lock, keeper.fcntl.LOCK_EX)
                self.assertTrue(keeper.installing(state))
            self.assertFalse(keeper.installing(state))


if __name__ == "__main__":
    unittest.main(verbosity=0)
