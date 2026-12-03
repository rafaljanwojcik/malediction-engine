"""The connector installer (install.py): where it looks for the Claude desktop app's config, and that it adds,
refreshes and removes its one entry without touching anything else in the file.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_install.py" -v
"""

from __future__ import annotations

import json
import sys
import tempfile
import unittest
from pathlib import Path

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
        self.assertEqual(install.describe_entry(self.path), "no config file yet")
        self.path.write_text("{}", encoding="utf-8")
        self.assertEqual(install.describe_entry(self.path), "no entry")
        install.set_entry(self.path, sys.executable, install.SERVER)
        line = install.describe_entry(self.path)
        self.assertTrue(line.startswith("entry present"), line)
        self.assertNotIn("(", line.split("mcp_server.py")[-1], "this folder's own entry has no warning")
        install.set_entry(self.path, sys.executable, Path(self.tmp.name) / "gone.py")
        self.assertIn("does not exist", install.describe_entry(self.path))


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


if __name__ == "__main__":
    unittest.main()
