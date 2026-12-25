"""Exercise the installed hook script's jq and Python paths without a network request."""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / "ClangNotch/Core/ClaudeCode/RemoteClaudeManager.swift").read_text()
script = textwrap.dedent(source.split('private nonisolated static let hookScript = #"""', 1)[1].split('"""#', 1)[0]).lstrip()
question = {"session_id": "fixture", "hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_use_id": "q", "tool_input": {"questions": [{"header": "선택", "question": "어떤 방식인가요?", "multiSelect": True, "options": [{"label": "방식", "description": "긴 설명 " * 100}]}]}}
normal = {"session_id": "fixture", "hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": "x" * 500, "nested": [1, 2]}, "tool_output": "not forwarded"}
jq = shutil.which("jq")
assert jq, "jq is required to verify both installed script paths"
with tempfile.TemporaryDirectory(prefix="clangnotch-hook-checks-") as folder:
    temp = Path(folder)
    hook = temp / "hook.sh"
    hook.write_text(script.replace("__HOST__", "fixture"))
    subprocess.run(["/bin/sh", "-n", str(hook)], check=True)
    for use_jq in [True, False]:
        binary_dir = temp / ("jq" if use_jq else "python")
        binary_dir.mkdir()
        (binary_dir / "cat").symlink_to("/bin/cat")
        (binary_dir / "python3").symlink_to(sys.executable)
        if use_jq:
            (binary_dir / "jq").symlink_to(jq)
        curl = binary_dir / "curl"
        curl.write_text(f"#!{sys.executable}\nimport os, pathlib, sys\npathlib.Path(os.environ['CLANGNOTCH_CAPTURE']).write_text(sys.argv[sys.argv.index('--data-binary') + 1])\n")
        curl.chmod(0o755)
        for index, payload in enumerate([question, normal]):
            capture = temp / f"{use_jq}-{index}.json"
            env = dict(os.environ, PATH=str(binary_dir), CLANGNOTCH_CAPTURE=str(capture))
            subprocess.run(["/bin/sh", str(hook)], input=json.dumps(payload), text=True, env=env, check=True)
            for _ in range(100):
                if capture.exists() and capture.stat().st_size:
                    break
                time.sleep(0.01)
            body = json.loads(capture.read_text())
            assert body["clangnotch_host"] == "fixture"
            if index == 0:
                assert body["tool_input"] == question["tool_input"], "Question arrays and long descriptions must survive SSH forwarding"
            else:
                assert body["tool_input"] == {"command": "x" * 200}
                assert "tool_output" not in body
        print(f"PASS: {'jq' if use_jq else 'Python'} hook preserves questions and descriptions; ordinary tool fields stay trimmed")


# The two commands that put the entries into a host's settings, in a home of their own: read and
# written over ssh a while apart, so what is saved there meanwhile must not be written over.
checksum = source.split('let checksum = #"', 1)[1].split('"#', 1)[0]
reads, writes = [
    re.sub(r"\\\n\s*", "", re.sub(r'\\\(L\("[^"]*", "([^"]*)", "[^"]*"\)\)', r"\1", command.split('"""', 1)[0]))
    .replace(r"\(Self.checksum)", checksum)
    .replace(r"\(remoteScriptPath)", "~/.claude/hook.sh")
    for command in source.split('try await ssh(host, command: """\n')[1:3]
]
new = json.dumps({"hooks": {"Stop": []}, "kept": "设置"}, ensure_ascii=False).encode()


def install(shell, home, meanwhile=None, sent=new):
    env = dict(os.environ, HOME=str(home))
    out = subprocess.run([shell, "-c", reads], input=b"#!/bin/sh\n", env=env, check=True, capture_output=True).stdout.decode()
    at, seen, was = (out + "\n\n").split("\n", 2)
    assert at == str(home)
    if meanwhile:
        meanwhile()
    command = writes.replace(r"\(data.count)", str(len(new))).replace(r"\(read)", seen)
    assert r"\(" not in reads + command, "Something of the command isn't filled in here"
    result = subprocess.run([shell, "-c", command], input=sent, env=env, check=False, capture_output=True)
    assert not (home / ".claude/settings.json.clangnotch-tmp").exists(), "The upload is not left lying about"
    return was.strip(), result.returncode


def check_install(shell):
    with tempfile.TemporaryDirectory(prefix="clangnotch-remote-settings-") as folder:
        home = Path(folder)
        settings = home / ".claude/settings.json"
        assert install(shell, home) == ("", 0) and settings.read_bytes() == new, "The first settings of a host"
        settings.write_text('{"mine": 1}')
        settings.chmod(0o600)
        assert install(shell, home) == ('{"mine": 1}', 0) and settings.read_bytes() == new
        assert settings.stat().st_mode & 0o777 == 0o600, "Its permissions stay"
        assert (home / ".claude/settings.json.clangnotch-bak").read_text() == '{"mine": 1}'
        assert install(shell, home, lambda: settings.write_text('{"mine": 2}'))[1] == 5
        assert settings.read_text() == '{"mine": 2}', "Saved between the reading and the writing: left as it is"
        assert install(shell, home, sent=new[:9])[1] == 4 and settings.read_text() == '{"mine": 2}', "Cut short"
        settings.unlink()
        assert install(shell, home, lambda: settings.write_text('{"mine": 3}'))[1] == 5 and settings.read_text() == '{"mine": 3}'
        dotfile = home / "dotfile.json"
        settings.rename(dotfile)
        settings.symlink_to(dotfile)
        assert install(shell, home)[1] == 0 and settings.is_symlink() and dotfile.read_bytes() == new, "A dotfiles link stays one"


for shell in ["/bin/sh", "/bin/dash"]:
    check_install(shell)
print("PASS: a host's settings are replaced whole, and only while they are the ones that were read")
