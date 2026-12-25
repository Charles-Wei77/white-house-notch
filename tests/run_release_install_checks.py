"""Exercise installation in disposable directories. Never launch or quit an actual app."""

import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from tools import install_release as installer

LISTENER = "p25\nf160\nTST=LISTEN"
BUSY = LISTENER + "\nf161\nTST=ESTABLISHED"


def exercise(base, mode, lsof=None):
    base = Path(base)
    product = base / "build.app"
    target = base / "installed.app"
    state = base / "state"

    real_signed_id = installer.signed_id

    def version(_):
        return "changed" if (base / "changed").exists() else mode.split(":")[0]

    def build(_, commit):
        with (base / "builds").open("a") as f:
            f.write("one\n")
        if "wait" in mode:
            for _ in range(500):
                if (base / "resume").exists():
                    break
                time.sleep(0.01)
            else:
                raise RuntimeError("test timed out")
        if "failbuild" in mode:
            raise RuntimeError("build failed")
        if "change" in mode:
            (base / "changed").touch()
        product.mkdir(exist_ok=True)
        (product / "signature").write_text("new")
        return product

    def kill(pid, sig):
        assert (pid, sig) == (25, installer.signal.SIGTERM)
        expected = running(target)
        with (base / "stops").open("a") as file:
            file.write(str(expected) + "\n")

    def running(app):
        if (base / "launches").exists() and "faillaunch" in mode:
            return (26, "later") if "relaunch" in mode else None
        if (base / "stops").exists() and not (base / "launches").exists():
            return None
        if (base / "exited").exists():
            return None
        return (25, "stamp") if app.exists() and "quit" not in mode else None

    def launch(app):
        with (base / "launches").open("a") as f:
            key = (app / "signature").read_text()
            f.write(key + "\n")
        if key == "new" and "faillaunch" in mode:
            raise RuntimeError("launch failed")

    with patch.object(os, "kill", kill), patch.multiple(
        installer,
        version=version,
        build=build,
        launch=launch,
        signed_id=lambda app: real_signed_id(app) if app.is_symlink() else (app / "signature").read_text(),
        running=running,
        output=lsof or (lambda *args: LISTENER),
        check_install_window=lambda _: None,
        other_copy=lambda _: "copy" in mode and not (base / "copy-gone").exists(),
        healthy=lambda _: "offline" not in mode,
    ):
        return installer.coordinate("1234567", target, state, base)


class ReleaseInstall(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.base = Path(temp.name)
        self.target = self.base / "installed.app"
        self.target.mkdir()
        self.signature = self.target / "signature"
        self.signature.write_text("old")
        # The team is this Mac's own (tools/local.env, which the repository doesn't carry).
        team = patch.dict(os.environ, {"DEVELOPMENT_TEAM": "TESTTEAM00"})
        team.start()
        self.addCleanup(team.stop)

    def test_simultaneous_verifications_have_distinct_paths(self):
        # Evaluate only the naming template, without running the verification script.
        source = (installer.ROOT / "tools/verify.sh").read_text()
        name = next(line for line in source.splitlines() if line.startswith("id="))
        same_second = name.replace("$(date +%Y%m%d-%H%M%S)", "20261213-012345")
        self.assertNotEqual(same_second.replace("$$", "123"), same_second.replace("$$", "124"))

    def test_record_pid_does_not_change_dimensions_or_remove_the_filter(self):
        source = (installer.ROOT / "tools/record-notch.swift").read_text()
        args = source[source.index("let args ="):source.index("final class Recorder")]
        script = self.base / "args.swift"
        script.write_text("import Foundation\n" + args + 'print(widthPt, heightPt, onlyPid ?? 0)\n')
        binary = self.base / "args"
        subprocess.run(["swiftc", script, "-o", binary], check=True)
        for options, expected in [([], "600.0 600.0 0"), (["--pid", "72001"], "600.0 600.0 72001"),
                                  (["800", "400", "--pid", "44"], "800.0 400.0 44"),
                                  (["--pid"], None), (["--pid", "abc"], None)]:
            result = subprocess.run([binary, "1", "临时.mp4", *options], check=False, capture_output=True, text=True)
            if expected is None:
                self.assertEqual(result.returncode, 2)
            else:
                self.assertEqual(result.stdout.strip(), expected)

    def test_signature_fields(self):
        # macOS omits CDHash with plain codesign -dv.
        def describe(args, **kwargs):
            info = f"Identifier={installer.IDENTIFIER}\nTeamIdentifier={installer.signing_team()}\n"
            if "--verbose=4" in args:
                info += "CDHash=abcd\n"
            return subprocess.CompletedProcess(args, 0, stderr=info)

        with patch.object(subprocess, "run", side_effect=describe):
            self.assertEqual(installer.signed_id(self.target), "abcd")

    def test_overlap(self):
        # Two separate interpreters, real flock, ditto, directory swaps and receipt.
        def worker(mode):
            return subprocess.Popen(
                [sys.executable, "-B", __file__, str(self.base), mode],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
            )

        first = worker("same:wait")
        try:
            for _ in range(400):
                if (self.base / "builds").exists():
                    break
                time.sleep(0.01)
            self.assertTrue((self.base / "builds").exists())
            second = worker("same")
            third = worker("different")
            try:
                for p in (second, third):
                    assert p.stdout is not None
                    self.assertIn("等待", p.stdout.readline())
            finally:
                (self.base / "resume").touch()
                other = second.communicate(timeout=10)[0]
                conflict = third.communicate(timeout=10)[0]
        finally:
            (self.base / "resume").touch()
            first_output = first.communicate(timeout=10)[0]
        self.assertEqual(first.returncode, 0, first_output)
        self.assertEqual(second.returncode, 0, other)
        self.assertIn("未重复", other)
        self.assertNotEqual(third.returncode, 0)
        self.assertIn("未覆盖", conflict)
        self.assertEqual((self.base / "builds").read_text(), "one\n")
        self.assertEqual((self.base / "launches").read_text(), "new\n")
        self.assertEqual(self.signature.read_text(), "new")
        self.assertEqual(len(list(self.base.glob("*旧版.app"))), 1)

    def test_dangling_target_is_not_a_first_install(self):
        original = self.base / "moved.app"
        self.target.rename(original)
        self.target.symlink_to(self.base / "unmounted.app")
        with self.assertRaisesRegex(RuntimeError, "链接"):
            exercise(self.base, "same")
        self.assertTrue(self.target.is_symlink())
        self.assertFalse((self.base / "builds").exists())

    def test_build_failure(self):
        with self.assertRaisesRegex(RuntimeError, "build failed"):
            exercise(self.base, "same:failbuild")
        self.assertEqual(self.signature.read_text(), "old")
        self.assertFalse((self.base / "launches").exists())
        exercise(self.base, "same")
        self.assertEqual(self.signature.read_text(), "new")

    def test_version_drift(self):
        with self.assertRaisesRegex(RuntimeError, "编译期间"):
            exercise(self.base, "same:change")
        self.assertEqual(self.signature.read_text(), "old")

    def test_rollback(self):
        with self.assertRaisesRegex(RuntimeError, "launch failed"):
            exercise(self.base, "same:faillaunch")
        self.assertEqual(self.signature.read_text(), "old")
        self.assertEqual((self.base / "launches").read_text(), "new\n")
        self.assertFalse((self.base / "state/installed.txt").exists())

    def test_relaunch_during_rollback(self):
        with self.assertRaisesRegex(RuntimeError, "未完成回退.*旧版.app"):
            exercise(self.base, "same:faillaunch-relaunch")
        self.assertEqual((self.base / "stops").read_text().splitlines(), ["(25, 'stamp')"])
        self.assertEqual(self.signature.read_text(), "new")
        self.assertEqual(len(list(self.base.glob("*旧版.app"))), 1)
        self.assertFalse((self.base / "state/installed.txt").exists())

    def test_receipt_error(self):
        (self.base / "state/installed.tmp").mkdir(parents=True)
        self.assertIn("记录未写入", exercise(self.base, "same"))
        self.assertEqual(self.signature.read_text(), "new")

    def test_snapshot(self):
        def git(*args):
            env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
            return subprocess.check_output(["git", *args], cwd=self.base, env=env, text=True).strip()

        git("init", "-q")
        source = self.base / "Info.plist"
        source.write_text("approved")
        git("add", "Info.plist")
        # Make a temporary tree without touching any real branch or commit.
        tree = git("write-tree")
        source.write_text("unapproved")
        destination = self.base / "source"
        destination.mkdir()
        with (
            patch.multiple(installer, ROOT=self.base, INPUTS=("Info.plist",)),
            patch.dict(
                os.environ,
                {k: v for k, v in os.environ.items() if not k.startswith("GIT_")},
                clear=True,
            ),
        ):
            installer.snapshot(tree, destination)
        source.write_text("approved")
        self.assertEqual((destination / "Info.plist").read_text(), "approved")

    def test_installed_but_quit(self):
        exercise(self.base, "same")
        with self.assertRaisesRegex(RuntimeError, "主动退出"):
            exercise(self.base, "same:offline")
        self.assertEqual((self.base / "builds").read_text(), "one\n")

    def test_other_copy(self):
        binary = str(self.target / "Contents/MacOS/ClangNotch")
        with patch.object(installer, "output", return_value=binary):
            installer.check_install_window(self.target)
        other = "/tmp/Example.app/Contents/MacOS/ClangNotch"
        with (
            patch.object(installer, "output", return_value=binary + "\n" + other),
            self.assertRaisesRegex(RuntimeError, "另有"),
        ):
            installer.check_install_window(self.target)

    def test_quit_before_first_install(self):
        with self.assertRaisesRegex(RuntimeError, "主动退出"):
            exercise(self.base, "same:quit")
        self.assertFalse((self.base / "builds").exists())

    def wait_for_requests(self, responses, during_wait=None):
        # Advance the real production deadline without sleeping.
        with patch.object(installer, "time") as clock:
            clock.monotonic.return_value = 0

            def advance(seconds):
                self.assertGreater(seconds, 0)
                clock.monotonic.return_value += seconds
                if during_wait:
                    during_wait()

            clock.sleep.side_effect = advance
            self.clock = clock
            self.lsof = Mock(side_effect=responses)
            return exercise(self.base, "same", self.lsof)

    def assert_untouched(self):
        self.assertEqual(self.signature.read_text(), "old")
        self.assertFalse((self.base / "stops").exists())
        self.assertFalse((self.base / "launches").exists())
        self.assertFalse((self.base / "state/installed.txt").exists())
        self.assertFalse(list(self.base.glob("*旧版.app")))
        self.assertFalse(list(self.base.glob(".white-house-*")))

    def test_requests_finish(self):
        with (
            patch("builtins.print") as printed,
            patch.object(subprocess, "run", wraps=subprocess.run) as run,
        ):
            self.wait_for_requests([BUSY, BUSY, BUSY, LISTENER])
        self.assertEqual(sum(c.args[0][0] == "/usr/bin/ditto" for c in run.call_args_list), 1)
        messages = [c for c in printed.call_args_list if "等待" in c.args[0]]
        self.assertEqual(len(messages), 1)
        self.assertIn("20 分钟", messages[0].args[0])
        self.assertTrue(messages[0].kwargs["flush"])
        self.assertEqual(self.clock.sleep.call_count, 3)
        self.assertEqual(self.lsof.call_count, 4)
        self.assertEqual((self.base / "builds").read_text(), "one\n")
        self.assertEqual((self.base / "launches").read_text(), "new\n")
        self.assertEqual(self.signature.read_text(), "new")
        self.assertEqual((self.base / "state/installed.txt").read_text(), "same\nnew\n1234567")

    def test_copy_exits(self):
        with patch.object(installer, "time") as clock, patch("builtins.print") as printed:
            clock.monotonic.return_value = 0

            def advance(seconds):
                clock.monotonic.return_value += seconds
                if clock.sleep.call_count == 2:
                    (self.base / "copy-gone").touch()

            clock.sleep.side_effect = advance
            exercise(self.base, "same:copy")
        self.assertEqual(clock.sleep.call_count, 2)
        self.assertEqual(sum("副本" in c.args[0] for c in printed.call_args_list), 1)
        self.assertEqual((self.base / "builds").read_text(), "one\n")
        self.assertEqual(self.signature.read_text(), "new")

    def test_copy_stays(self):
        with patch.object(installer, "time") as clock, self.assertRaisesRegex(RuntimeError, "已等待 20 分钟.*副本"):
            clock.monotonic.return_value = 0
            clock.sleep.side_effect = lambda seconds: setattr(clock.monotonic, "return_value", clock.monotonic.return_value + seconds)
            exercise(self.base, "same:copy")
        self.assert_untouched()

    def test_requests_timeout(self):
        with self.assertRaisesRegex(RuntimeError, "已等待 20 分钟.*空闲"):
            self.wait_for_requests(lambda *args: BUSY)
        self.assertEqual(self.clock.monotonic.return_value, 1200)
        self.assert_untouched()

    def test_quit_while_waiting(self):
        with self.assertRaisesRegex(RuntimeError, "进程"):
            self.wait_for_requests([BUSY], (self.base / "exited").touch)
        self.assert_untouched()

    def test_version_drift_while_waiting(self):
        def change_version():
            if self.clock.sleep.call_count == 2:
                (self.base / "changed").touch()

        with self.assertRaisesRegex(RuntimeError, "等待期间源码或安装包变化"):
            self.wait_for_requests([BUSY, BUSY], change_version)
        self.assert_untouched()

    def test_staged_drift_while_waiting(self):
        def change_signature():
            next(self.base.glob(".white-house-*/installed.app/signature")).write_text("other")

        with self.assertRaisesRegex(RuntimeError, "源码或安装包变化"):
            self.wait_for_requests([BUSY], change_signature)
        self.assert_untouched()

    def test_unknown_idle_state(self):
        for fields in ("p26\nf160\nTST=LISTEN", "p25\nf161\nTST=ESTABLISHED", "p25\nTST=LISTEN"):
            with self.subTest(fields=fields), self.assertRaisesRegex(RuntimeError, "无法确认空闲"):
                self.wait_for_requests([fields])
            self.clock.sleep.assert_not_called()
            self.assert_untouched()

    def test_idle_process_stops(self):
        proc = (27, "before")
        listener = "p27\nf160\nTST=LISTEN"
        with (
            patch.object(installer, "running", side_effect=[proc, proc, None]),
            patch.object(installer, "output", return_value=listener),
            patch.object(os, "kill") as kill,
        ):
            installer.stop(self.target, proc, self.fail)
        kill.assert_called_once_with(27, installer.signal.SIGTERM)

    def test_process_changed_after_idle_check(self):
        proc = (25, "stamp")
        with (
            patch.object(installer, "running", side_effect=[proc, (25, "later")]),
            patch.object(installer, "output", return_value=LISTENER),
            patch.object(os, "kill") as kill,
            self.assertRaisesRegex(RuntimeError, "进程"),
        ):
            installer.stop(self.target, proc, self.fail)
        kill.assert_not_called()

    def test_process_changed(self):
        with (
            patch.object(installer, "running", return_value=(27, "later")),
            patch.object(os, "kill") as kill,
        ):
            with self.assertRaisesRegex(RuntimeError, "进程"):
                installer.stop(self.target, (27, "before"), self.fail)
            kill.assert_not_called()


if __name__ == "__main__":
    if len(sys.argv) == 3:
        print(exercise(sys.argv[1], sys.argv[2]))
    else:
        unittest.main()
