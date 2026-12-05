"""The connector installer (install.py): where it looks for the Claude desktop app's config, and that it adds,
refreshes and removes its one entry without touching anything else in the file.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_install.py" -v
"""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import install  # noqa: E402

PY = "C:/Python/python.exe"
SERVER = Path("C:/repo/scripts/agent_bridge/mcp_server.py")


class Candidates(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def test_windows_packaged_app_is_found_before_the_classic_place(self):
        local = self.root / "Local"
        roaming = self.root / "Roaming"
        packaged = local / "Claude-Data" / "claude_abc123"
        packaged.mkdir(parents=True)
        (packaged / install.CONFIG_NAME).write_text("{}", encoding="utf-8")
        got = install.desktop_config_candidates(
            env={"LOCALAPPDATA": str(local), "APPDATA": str(roaming)}, platform="win32", home=self.root
        )
        self.assertEqual(got[0], packaged / install.CONFIG_NAME)
        self.assertEqual(got[-1], roaming / "Claude" / install.CONFIG_NAME)
        self.assertEqual(len(got), len({str(p).lower() for p in got}), "no path twice")

    def test_windows_packaged_app_without_a_config_yet(self):
        local = self.root / "Local"
        (local / "Claude-Data" / "claude_abc123").mkdir(parents=True)
        cands = install.desktop_config_candidates(env={"LOCALAPPDATA": str(local)}, platform="win32", home=self.root)
        self.assertEqual(
            install.find_desktop_configs(cands), [local / "Claude-Data" / "claude_abc123" / install.CONFIG_NAME]
        )

    def test_mac_and_linux_places(self):
        mac = install.desktop_config_candidates(env={}, platform="darwin", home=self.root)
        self.assertEqual(mac, [self.root / "Library" / "Application Support" / "Claude" / install.CONFIG_NAME])
        linux = install.desktop_config_candidates(
            env={"XDG_CONFIG_HOME": str(self.root / "cfg")}, platform="linux", home=self.root
        )
        self.assertEqual(linux, [self.root / "cfg" / "Claude" / install.CONFIG_NAME])

    def test_nothing_found_when_no_app_folder_exists(self):
        cands = install.desktop_config_candidates(
            env={"APPDATA": str(self.root / "Roaming")}, platform="win32", home=self.root
        )
        self.assertEqual(install.find_desktop_configs(cands), [])

    def test_every_existing_config_is_a_target(self):
        a = self.root / "a" / install.CONFIG_NAME
        b = self.root / "b" / install.CONFIG_NAME
        for p in (a, b):
            p.parent.mkdir()
            p.write_text("{}", encoding="utf-8")
        missing = self.root / "c" / install.CONFIG_NAME
        self.assertEqual(install.find_desktop_configs([a, missing, b]), [a, b])


class Entry(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / install.CONFIG_NAME
        self.backup = self.path.with_name(self.path.name + install.BACKUP_SUFFIX)

    def load(self):
        return json.loads(self.path.read_text(encoding="utf-8"))

    def test_added_to_a_missing_file(self):
        self.assertEqual(install.set_entry(self.path, PY, SERVER), "added")
        self.assertEqual(self.load(), {"mcpServers": {"malediction": {"command": PY, "args": [str(SERVER)]}}})
        self.assertFalse(self.backup.exists(), "nothing to back up")

    def test_other_entries_and_keys_survive_and_the_old_file_is_kept(self):
        before = {"mcpServers": {"other": {"command": "x", "args": ["y"]}}, "preferences": {"theme": "dark"}}
        self.path.write_text(json.dumps(before), encoding="utf-8")
        self.assertEqual(install.set_entry(self.path, PY, SERVER), "added")
        after = self.load()
        self.assertEqual(after["mcpServers"]["other"], before["mcpServers"]["other"])
        self.assertEqual(after["preferences"], before["preferences"])
        self.assertEqual(after["mcpServers"]["malediction"]["args"], [str(SERVER)])
        self.assertEqual(json.loads(self.backup.read_text(encoding="utf-8")), before)

    def test_an_old_entry_is_updated_and_a_same_entry_is_left_alone(self):
        self.path.write_text(
            json.dumps({"mcpServers": {"malediction": {"command": "python", "args": ["old.py"]}}}), encoding="utf-8"
        )
        self.assertEqual(install.set_entry(self.path, PY, SERVER), "updated")
        stamp = self.path.stat().st_mtime_ns
        self.assertEqual(install.set_entry(self.path, PY, SERVER), "unchanged")
        self.assertEqual(self.path.stat().st_mtime_ns, stamp, "an unchanged config is not rewritten")

    def test_the_first_backup_is_never_overwritten(self):
        first = {"mcpServers": {}, "marker": 1}
        self.path.write_text(json.dumps(first), encoding="utf-8")
        install.set_entry(self.path, PY, SERVER)
        install.set_entry(self.path, PY + "2", SERVER)
        self.assertEqual(json.loads(self.backup.read_text(encoding="utf-8")), first)

    def test_dry_run_writes_nothing(self):
        self.path.write_text("{}", encoding="utf-8")
        self.assertEqual(install.set_entry(self.path, PY, SERVER, dry_run=True), "added")
        self.assertEqual(self.path.read_text(encoding="utf-8"), "{}")
        self.assertFalse(self.backup.exists())

    def test_a_broken_config_is_refused_and_left_as_it_was(self):
        self.path.write_text("{ not json", encoding="utf-8")
        with self.assertRaises(install.InstallError):
            install.set_entry(self.path, PY, SERVER)
        self.assertEqual(self.path.read_text(encoding="utf-8"), "{ not json")
        self.path.write_text('{"mcpServers": []}', encoding="utf-8")
        with self.assertRaises(install.InstallError):
            install.set_entry(self.path, PY, SERVER)

    def test_a_file_with_a_byte_order_mark_is_read(self):
        self.path.write_text('{"mcpServers": {}}', encoding="utf-8-sig")
        self.assertEqual(install.set_entry(self.path, PY, SERVER), "added")

    def test_remove(self):
        self.assertEqual(install.remove_entry(self.path), "absent")
        self.path.write_text(json.dumps({"mcpServers": {"other": {"command": "x"}}}), encoding="utf-8")
        self.assertEqual(install.remove_entry(self.path), "absent")
        install.set_entry(self.path, PY, SERVER)
        self.assertEqual(install.remove_entry(self.path, dry_run=True), "removed")
        self.assertIn("malediction", self.load()["mcpServers"])
        self.assertEqual(install.remove_entry(self.path), "removed")
        self.assertEqual(self.load()["mcpServers"], {"other": {"command": "x"}})

    def test_describe(self):
        line, fix = install.describe_entry(self.path)
        self.assertEqual(line, "no config file yet")
        self.assertIn("install.py", fix)
        self.path.write_text("{}", encoding="utf-8")
        self.assertEqual(install.describe_entry(self.path)[0], "no entry")
        install.set_entry(self.path, sys.executable, install.SERVER)
        line, fix = install.describe_entry(self.path, sys.executable)
        self.assertTrue(line.startswith("entry present"), line)
        self.assertNotIn("(", line.split("mcp_server.py")[-1], "this folder's own entry has no warning")
        self.assertIsNone(fix)
        line, fix = install.describe_entry(self.path, str(Path(self.tmp.name) / "venv" / "bin" / "python"))
        self.assertIn("does not use the connector's own environment", line)
        self.assertIn("install.py", fix)
        install.set_entry(self.path, sys.executable, Path(self.tmp.name) / "gone.py")
        self.assertIn("does not exist", install.describe_entry(self.path)[0])

    def test_a_mod_file_goes_into_the_entry(self):
        install.set_entry(self.path, PY, SERVER, mod_file="/saves/dev.json")
        self.assertEqual(self.load()["mcpServers"]["malediction"]["env"], {"MALEDICTION_MOD_FILE": "/saves/dev.json"})
        cmd = install.claude_code_add_command(PY, SERVER, "/saves/dev.json")
        self.assertEqual(cmd[5:8], ["-e", "MALEDICTION_MOD_FILE=/saves/dev.json", "--"])


class Checks(unittest.TestCase):
    def test_python_version_gate(self):
        self.assertFalse(install.python_ok((3, 10, 9)))
        self.assertTrue(install.python_ok((3, 11, 0)))
        self.assertTrue(install.python_ok((3, 14, 0)))

    def test_claude_code_command(self):
        cmd = install.claude_code_add_command(PY, SERVER)
        self.assertEqual(cmd[:5], ["mcp", "add", "--scope", "user", "malediction"])
        self.assertEqual(cmd[5:], ["--", PY, str(SERVER)])

    def test_the_real_server_answers_initialize(self):
        ok, detail = install.server_starts(sys.executable, install.SERVER, timeout=60)
        self.assertTrue(ok, detail)
        self.assertIn("malediction", detail)

    def test_a_script_that_is_not_a_server_is_reported(self):
        with tempfile.TemporaryDirectory() as tmp:
            bad = Path(tmp) / "bad.py"
            bad.write_text("import sys\nsys.stderr.write('boom\\n')\nsys.exit(3)\n", encoding="utf-8")
            ok, detail = install.server_starts(sys.executable, bad, timeout=30)
        self.assertFalse(ok)
        self.assertEqual(detail, "boom")

    def test_the_probe_reads_a_real_python(self):
        info = install.probe(sys.executable)
        self.assertEqual(info["version"][:2], list(sys.version_info[:2]))
        self.assertIn(info["bits"], (32, 64))
        self.assertIn("lupa", info)


MAC_314 = {"version": [3, 14, 0], "bits": 64, "impl": "CPython", "machine": "arm64", "system": "Darwin"}


class Result:
    def __init__(self, code=0, out="", err=""):
        self.returncode, self.stdout, self.stderr = code, out, err


class FakeRun:
    """subprocess.run for the environment plan: `python -m venv` makes the environment's python (a file), the probe
    answers from `info` (lupa present or not), pip answers `pip` and puts lupa in on success."""

    def __init__(self, venv: Path, platform: str, info=None, venv_rc=0, venv_out="", pip=(0, ""), loads=True):
        self.venv, self.platform = venv, platform
        self.info = dict(info or MAC_314)
        self.info.setdefault("lupa", None)
        self.venv_rc, self.venv_out, self.pip, self.loads = venv_rc, venv_out, pip, loads
        self.calls: list = []

    def __call__(self, cmd, **kw):
        self.calls.append([str(c) for c in cmd])
        if cmd[1:3] == ["-m", "venv"]:
            if self.venv_rc == 0:
                py = install.venv_python(self.venv, self.platform)
                py.parent.mkdir(parents=True, exist_ok=True)
                py.write_text("", encoding="utf-8")
                (self.venv / "pyvenv.cfg").write_text("home = x\n", encoding="utf-8")
            return Result(self.venv_rc, "", self.venv_out)
        if cmd[1] == "-c":
            return Result(0, json.dumps(self.info) + "\n")
        if cmd[1:4] == ["-m", "pip", "install"]:
            code, out = self.pip
            if code == 0 and self.loads:
                self.info["lupa"] = "2.8"
            elif code == 0:
                self.info["lupa_error"] = "ImportError: dlopen failed"
            return Result(code, "", out)
        raise AssertionError(f"unexpected command {cmd}")

    def kinds(self):
        out = []
        for c in self.calls:
            out.append("venv" if c[1:3] == ["-m", "venv"] else "probe" if c[1] == "-c" else "pip")
        return out


class VenvPlan(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.venv = Path(self.tmp.name) / ".connector-venv"
        self.lines: list = []

    def test_the_venv_python_is_never_resolved(self):
        self.assertEqual(install.venv_python(self.venv, "darwin"), self.venv / "bin" / "python")
        self.assertEqual(install.venv_python(self.venv, "win32"), self.venv / "Scripts" / "python.exe")
        self.assertEqual(install.VENV.name, ".connector-venv")
        self.assertEqual(install.VENV.parent, install.REPO)

    def test_a_new_environment_then_lupa(self):
        run = FakeRun(self.venv, sys.platform)
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append)
        self.assertEqual(run.calls[0], ["/usr/bin/python3", "-m", "venv", str(self.venv)])
        self.assertEqual(py, install.venv_python(self.venv))
        info = install.ensure_lupa(py, info, run=run, out=self.lines.append)
        self.assertEqual(info["lupa"], "2.8")
        pip = [c for c in run.calls if c[1:3] == ["-m", "pip"]][0]
        self.assertEqual(pip[0], str(py), "lupa goes into the environment, never the system Python")
        self.assertIn("--only-binary", pip)
        self.assertEqual(run.kinds(), ["venv", "probe", "pip", "probe"])

    def test_running_again_changes_nothing(self):
        run = FakeRun(self.venv, sys.platform)
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append)
        install.ensure_lupa(py, info, run=run, out=self.lines.append)
        run.calls.clear()
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append)
        install.ensure_lupa(py, info, run=run, out=self.lines.append)
        self.assertEqual(run.kinds(), ["probe"], "an environment with lupa is kept as it is")

    def test_a_broken_environment_is_made_again(self):
        py = install.venv_python(self.venv)
        py.parent.mkdir(parents=True)
        py.write_text("", encoding="utf-8")
        run = FakeRun(self.venv, sys.platform, info={**MAC_314, "version": [3, 9, 6]})
        with self.assertRaises(install.InstallError):
            # the new one still probes as 3.9: refused
            install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append)
        self.assertIn("--clear", run.calls[1])

    def test_dry_run_runs_nothing_that_writes(self):
        run = FakeRun(self.venv, sys.platform)
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append, dry_run=True)
        install.ensure_lupa(py, info, run=run, out=self.lines.append, dry_run=True)
        self.assertEqual(run.calls, [])
        self.assertFalse(self.venv.exists())

    def test_no_venv_support_says_how_to_get_it(self):
        out = "The virtual environment was not created successfully because ensurepip is not available. ... apt install python3.12-venv"
        run = FakeRun(self.venv, "linux", venv_rc=1, venv_out=out)
        with self.assertRaises(install.InstallError) as e:
            install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append, platform="linux")
        self.assertIn("sudo apt install python3-venv", str(e.exception))
        self.assertIn("Nothing was set up", str(e.exception))

    def test_no_wheel_names_the_python_and_the_fix(self):
        out = "ERROR: Could not find a version that satisfies the requirement lupa>=2.0\nERROR: No matching distribution found for lupa>=2.0"
        run = FakeRun(self.venv, "darwin", pip=(1, out))
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append, platform="darwin")
        with self.assertRaises(install.InstallError) as e:
            install.ensure_lupa(py, info, run=run, out=self.lines.append, platform="darwin")
        msg = str(e.exception)
        self.assertIn("lupa has no ready-made package (wheel) for Python 3.14.0 (64-bit CPython) on macOS arm64", msg)
        self.assertIn("Python 3.12 from https://www.python.org/downloads/", msg)
        self.assertIn("python3.12 scripts/agent_bridge/install.py", msg)
        self.assertIn("cannot play without it", msg)

    def test_other_lupa_failures(self):
        cases = [
            ({**MAC_314, "bits": 32}, (1, "x"), "needs a 64-bit Python"),
            ({**MAC_314, "impl": "PyPy"}, (1, "x"), "needs CPython"),
            (
                MAC_314,
                (1, "WARNING: Retrying ... ConnectionError: Could not fetch URL"),
                "could not reach the internet",
            ),
            (MAC_314, (1, "/x/python: No module named pip"), "has no pip"),
            (MAC_314, (1, "something odd happened"), "something odd happened"),
        ]
        for info, pip, want in cases:
            with self.subTest(want=want):
                venv = Path(self.tmp.name) / want.replace(" ", "_")
                run = FakeRun(venv, "darwin", info=info, pip=pip)
                py, got = install.ensure_venv("/usr/bin/python3", venv, run=run, out=self.lines.append)
                with self.assertRaises(install.InstallError) as e:
                    install.ensure_lupa(py, got, run=run, out=self.lines.append, platform="darwin")
                self.assertIn(want, str(e.exception))

    def test_installed_but_not_loading(self):
        run = FakeRun(self.venv, "darwin", loads=False)
        py, info = install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=self.lines.append)
        with self.assertRaises(install.InstallError) as e:
            install.ensure_lupa(py, info, run=run, out=self.lines.append, platform="darwin")
        self.assertIn("does not load", str(e.exception))
        self.assertIn("dlopen failed", str(e.exception))

    def test_uninstall_removes_only_an_environment(self):
        self.assertEqual(install.remove_venv(self.venv), "absent")
        self.venv.mkdir()
        (self.venv / "keep.txt").write_text("x", encoding="utf-8")
        self.assertEqual(install.remove_venv(self.venv), "absent", "a folder without pyvenv.cfg is never removed")
        (self.venv / "pyvenv.cfg").write_text("home = x\n", encoding="utf-8")
        self.assertEqual(install.remove_venv(self.venv, dry_run=True), "removed")
        self.assertTrue(self.venv.exists())
        self.assertEqual(install.remove_venv(self.venv), "removed")
        self.assertFalse(self.venv.exists())


class Commands(unittest.TestCase):
    """cmd_install / cmd_check against a temp config and a fake subprocess: nothing real is registered."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.dir = Path(self.tmp.name)
        self.venv = self.dir / ".connector-venv"
        self.config = self.dir / install.CONFIG_NAME
        self.lines: list = []

    def args(self, **kw):
        base = dict(config=str(self.config), no_desktop=False, no_code=True, dry_run=False, mod_file=None, check=False)
        base.update(kw)
        return SimpleNamespace(**base)

    def test_lupa_failure_registers_nothing(self):
        run = FakeRun(self.venv, sys.platform, pip=(1, "No matching distribution found for lupa>=2.0"))
        with self.assertRaises(install.InstallError) as e:
            install.cmd_install(self.args(), out=self.lines.append, run=run, venv=self.venv)
        self.assertIn("Nothing was set up", str(e.exception))
        self.assertFalse(self.config.exists(), "no entry is written without lupa")

    def test_main_exits_non_zero_and_says_why(self):
        err = io.StringIO()
        with (
            mock.patch.object(install, "cmd_install", side_effect=install.InstallError("lupa has no wheel")),
            contextlib.redirect_stderr(err),
        ):
            code = install.main(["--config", str(self.config), "--no-code"])
        self.assertEqual(code, 2)
        self.assertIn("The connector is NOT set up.", err.getvalue())
        self.assertIn("lupa has no wheel", err.getvalue())

    def test_install_registers_the_environment_python(self):
        run = FakeRun(self.venv, sys.platform)
        with (
            mock.patch.object(install, "server_starts", return_value=(True, "malediction 1")),
            mock.patch.object(install, "mod_report", return_value=[]),
        ):
            code = install.cmd_install(self.args(), out=self.lines.append, run=run, venv=self.venv)
        self.assertEqual(code, 0)
        got = json.loads(self.config.read_text(encoding="utf-8"))["mcpServers"]["malediction"]
        self.assertEqual(got["command"], str(install.venv_python(self.venv)))
        self.assertEqual(got["args"], [str(install.SERVER)])

    def check(self, run, mods):
        with mock.patch.object(install, "server_starts", return_value=(True, "malediction 1")):
            code = install.cmd_check(self.args(check=True), out=self.lines.append, run=run, venv=self.venv, mods=mods)
        return code, "\n".join(self.lines)

    def test_check_all_right(self):
        run = FakeRun(self.venv, sys.platform, info={**MAC_314, "lupa": "2.8"})
        install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=lambda _l: None)
        install.set_entry(self.config, str(install.venv_python(self.venv)), install.SERVER)
        code, text = self.check(run, [("Workshop mod: /m.json ... the connector can play it", None)])
        self.assertEqual(code, 0, text)
        self.assertIn("lupa: 2.8, loads in the connector's environment", text)
        self.assertNotIn("fix:", text)
        self.assertIn("Everything is set up.", text)

    def test_check_names_each_problem_with_its_fix(self):
        run = FakeRun(
            self.venv, sys.platform, info={**MAC_314, "lupa_error": "ModuleNotFoundError: No module named 'lupa'"}
        )
        install.ensure_venv("/usr/bin/python3", self.venv, run=run, out=lambda _l: None)
        install.set_entry(self.config, "/usr/bin/python3", install.SERVER)
        mods = [("Workshop mod: /m.json: the mod is NEWER than this folder", "git pull, then run  x")]
        code, text = self.check(run, mods)
        self.assertEqual(code, 1)
        self.assertIn("lupa: NOT usable in the connector's environment (ModuleNotFoundError", text)
        self.assertIn("does not use the connector's own environment", text)
        self.assertIn("fix: git pull, then run  x", text)
        self.assertEqual(text.count("    fix: "), 3, text)

    def test_check_without_an_environment(self):
        code, text = self.check(FakeRun(self.venv, sys.platform), [])
        self.assertEqual(code, 1)
        self.assertIn("Connector environment: missing or broken", text)
        self.assertIn("fix: run  ", text)


class ModReport(unittest.TestCase):
    """--check's lines on the Workshop mod file (scripts/agent_bridge/mirror.py does the reading)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.ws = self.home / "Library" / "Tabletop Simulator" / "Mods" / "Workshop"

    def report(self):
        return install.mod_report(env={}, platform="darwin", home=self.home)

    def write(self, script):
        self.ws.mkdir(parents=True, exist_ok=True)
        (self.ws / "3850136294.json").write_text(json.dumps({"LuaScript": script}), encoding="utf-8")

    def script(self, protocol, code="0f0f0f0f0f0f0f0f", body="AgentSnapshot = {}"):
        tail = f"AgentSnapshot.MIRROR_PROTOCOL = {protocol}\n" if protocol is not None else ""
        return f'-- ===== agent_snapshot.lua =====\n{body}\n\nAgentSnapshot.CODE = "{code}"\n{tail}'

    def test_not_found(self):
        ((line, fix),) = self.report()
        self.assertIn("Workshop mod: not found", line)
        self.assertIn("--mod-file", fix)

    def test_same_protocol(self):
        mirror = install._mirror()
        self.write(self.script(mirror.mirror_protocol()))
        ((line, fix),) = self.report()
        self.assertIn(f"mirror protocol {mirror.mirror_protocol()}", line)
        self.assertIn("the connector can play it", line)
        self.assertIsNone(fix)

    def test_newer_and_older(self):
        mirror = install._mirror()
        self.write(self.script(mirror.mirror_protocol() + 1))
        ((line, fix),) = self.report()
        self.assertIn("NEWER", line)
        self.assertIn("git pull", fix)
        self.write(self.script(None, body="AgentSnapshot = {} -- changed"))
        ((line, fix),) = self.report()
        self.assertIn("built before the protocol existed", line)
        self.assertIn("OLDER", line)
        self.assertIn("Steam updates the mod", fix)


if __name__ == "__main__":
    unittest.main()
