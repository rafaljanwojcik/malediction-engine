"""The Claude Desktop extension's builder (scripts/build_mcpb.py): what goes into the bundle (the server and exactly
what it reads, never saves, mods, caches, tests or secrets), that the manifest agrees with the server, that the bundle
is self-contained (its code stamp is the repository's; the server answers initialize and tools/list from a copy of
the bundle alone), and the extension's own fix texts.

    python -m unittest discover -s scripts/agent_bridge/tests -p "test_build_mcpb.py" -v
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
REPO = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(REPO / "scripts"))
import build_mcpb as B  # noqa: E402
import mirror as MP  # noqa: E402


class Files(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = B.staged_files()
        cls.names = [dst for _, dst in cls.files]

    def test_the_server_and_what_it_reads(self):
        for need in (
            "manifest.json",
            "pyproject.toml",
            "icon.png",
            "LICENSE",
            "NOTICE",
            B.ENTRY_POINT,
            "scripts/agent_bridge/session.py",
            "scripts/agent_bridge/core.py",
            "scripts/agent_bridge/http_adapter.py",
            "scripts/agent_bridge/mirror.py",
            "scripts/agent_bridge/mirror_host.lua",
            "scripts/agent_bridge/HANDBOOK.md",
            "scripts/agent_bridge/DECKS.md",
            "scripts/agent_bridge/DECKS_TUNED.md",
            "scripts/agent_bridge/STRATEGY.json",
            "scripts/build_lua.py",
            "spec/tts_mock.lua",
            "lua/_build_order.txt",
            "lua/agent_view.lua",
            "docs/reference/game_rules.md",
            "data/card_database.json",
            # the lookups (docs/dev/agent_lookups.md): threats.py reads card_database.json and skill_taxonomy.json,
            # combos.py COMBOS.json and card_database.json
            "scripts/agent_bridge/threats.py",
            "scripts/agent_bridge/combos.py",
            "scripts/agent_bridge/COMBOS.json",
            "data/skill_taxonomy.json",
        ):
            self.assertIn(need, self.names, need)

    def test_every_module_the_mirror_boots(self):
        for rel in MP.mirror_files(REPO):
            self.assertIn("lua/" + rel, self.names, rel)

    def test_every_module_the_server_imports(self):
        local = {p.stem for p in HERE.glob("*.py")}
        shipped = {Path(n).stem for n in self.names if n.startswith("scripts/agent_bridge/") and n.endswith(".py")}
        for name in sorted(shipped):
            text = (HERE / f"{name}.py").read_text(encoding="utf-8")
            for other in local - shipped:
                # (the lazy forms too: core loads the lookups' modules with _lookup_module / importlib)
                for form in (
                    f"import {other}\n",
                    f"from {other} import",
                    f"import {other} as",
                    f'_lookup_module("{other}")',
                    f'import_module("{other}")',
                ):
                    self.assertNotIn(form, text, f"{name}.py imports {other}.py, which the bundle does not hold")

    # AMENDED S399: the Deck Workshop's files, and every data file a shipped module names (core.resolve_style read
    # community_decks.json, which the bundle did not ship: the mstats style's deck list was silently dropped)
    def test_the_workshop_files(self):
        for need in (
            "scripts/agent_bridge/workshop.py",
            "scripts/agent_bridge/WORKSHOP_GUIDE.md",
            "scripts/agent_bridge/DECK_BUILDING.md",
            "scripts/agent_bridge/COUNTER_RULES.json",
            "scripts/agent_bridge/MATCHUPS_COMMUNITY.json",
            "scripts/agent_bridge/community_decks.json",
            "scripts/agent_bridge/ranked_decks.json",
            "data/seeker_sigils.json",
            "data/seeker_matchups.json",
            "data/card_effect_tags.json",
        ):
            self.assertIn(need, self.names, need)

    def test_every_data_file_a_shipped_module_names(self):
        """A path a shipped module builds from its folder or the repository root (HERE / "x.json", ROOT / "data" /
        "x.json", Path(__file__).resolve().parent / "x.json", data / "x.json") to a file the repository holds is in the
        bundle. A file the repository does not hold (a local cache) is not asked for."""
        import re

        rx = re.compile(r'\b(HERE|ROOT|data|parent)\s*((?:/\s*"[^"]+"\s*)+)')
        base = {"HERE": "scripts/agent_bridge", "parent": "scripts/agent_bridge", "ROOT": "", "data": "data"}
        named = set()
        for n in self.names:
            if not (n.startswith("scripts/agent_bridge/") and n.endswith(".py")):
                continue
            for m in rx.finditer((REPO / n).read_text(encoding="utf-8")):
                rel = "/".join(x for x in [base[m.group(1)], *re.findall(r'"([^"]+)"', m.group(2))] if x)
                if re.search(r"\.(json|md|txt|lua)$", rel) and (REPO / rel).is_file():
                    named.add(rel)
        self.assertIn("scripts/agent_bridge/community_decks.json", named)  # the scan sees core.py's constant
        self.assertEqual(sorted(named - set(self.names)), [])

    def test_nothing_forbidden(self):
        self.assertEqual([n for n in self.names if B.forbidden(n)], [])
        for n in self.names:
            self.assertFalse(n.startswith(("Saves/", "Mods/", "dist/", "build/", "mod_extracts/")), n)
            self.assertNotIn("/tests/", n)
            self.assertNotIn("/cache/", n)
        B.check_files(self.files)

    def test_the_guard_refuses(self):
        for bad in (
            "Saves/TS_Save_1.json",
            "Mods/Workshop/3850136294.json",
            "scripts/cache/bridge_games/g1/markers.jsonl",
            "scripts/agent_bridge/__pycache__/core.cpython-312.pyc",
            "scripts/agent_bridge/tests/test_core.py",
            ".env",
            ".env.local",
            ".connector-venv/pyvenv.cfg",
            ".venv/Lib/site-packages/lupa/__init__.py",
            "claude_desktop_config.json",
            "claude_desktop_config.json.before-malediction",
            "secrets.json",
            "api_token.txt",
            "dist/malediction.mcpb",
        ):
            self.assertIsNotNone(B.forbidden(bad), bad)
            with self.assertRaises(B.BuildError):
                B.check_files([(Path(), bad)])

    def test_sorted_and_unique(self):
        self.assertEqual(self.names, sorted(set(self.names)))

    def test_a_missing_source_stops_the_build(self):
        with tempfile.TemporaryDirectory() as tmp, self.assertRaises(B.BuildError):
            B.staged_files(Path(tmp))

    def test_the_male_lab_pick_and_the_mstats_set_ship(self):
        """S407: malelab_decks.json always; every Malediction Stats content file the repository holds."""
        self.assertIn("scripts/agent_bridge/malelab_decks.json", self.names)
        for name in sorted(n for n in os.listdir(HERE) if n in core_mstats_files()):
            self.assertIn("scripts/agent_bridge/" + name, self.names, name)

    def test_the_mstats_files_are_optional(self):
        """S407: a repository without the *_MSTATS.* files builds (they are left out), one with a stray one ships it."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for src, _dst in B.staged_files():
                if src.name in core_mstats_files():
                    continue
                p = root / src.resolve().relative_to(REPO.resolve())
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(src.read_bytes())
            names = [d for _, d in B.staged_files(root)]
            self.assertEqual([], [n for n in names if Path(n).name in core_mstats_files()])
            (root / "scripts/agent_bridge/DECKS_MSTATS.md").write_text("## x\n", encoding="utf-8")
            names = [d for _, d in B.staged_files(root)]
            self.assertIn("scripts/agent_bridge/DECKS_MSTATS.md", names)


def core_mstats_files() -> set:
    """The Malediction Stats content set's file names (core.CONTENT_SET_FILES' values)."""
    import core as C

    return set(C.CONTENT_SET_FILES.values())


class PlanModules(unittest.TestCase):
    """(2026-12-24, the plan rework: spec 2.12) the game plan's two new modules ship with the server: core loads
    plan_rules.py, game_plan.py loads card_facts.py. Read from the list itself, so this holds before they exist."""

    def test_both_are_in_the_server_files(self):
        for rel in ("scripts/agent_bridge/plan_rules.py", "scripts/agent_bridge/card_facts.py"):
            self.assertIn(rel, B.SERVER_FILES, rel)
            self.assertEqual(1, B.SERVER_FILES.count(rel), rel)

    def test_beside_the_game_plan(self):
        i = B.SERVER_FILES.index("scripts/agent_bridge/game_plan.py")
        self.assertEqual(
            ("scripts/agent_bridge/plan_rules.py", "scripts/agent_bridge/card_facts.py"), B.SERVER_FILES[i + 1 : i + 3]
        )


class Manifest(unittest.TestCase):
    def setUp(self):
        self.manifest = B.load_manifest()
        self.files = B.staged_files()
        self.tools = B.server_tool_names()

    def test_agrees_with_the_server(self):
        B.check_manifest(self.manifest, self.files, self.tools)
        self.assertEqual([t["name"] for t in self.manifest["tools"]], self.tools)

    def test_a_tool_list_out_of_step_fails(self):
        m = json.loads(json.dumps(self.manifest))
        m["tools"] = m["tools"][:-1]
        with self.assertRaises(B.BuildError):
            B.check_manifest(m, self.files, self.tools)

    def test_the_uv_server(self):
        s = self.manifest["server"]
        self.assertEqual((self.manifest["manifest_version"], s["type"]), ("0.4", "uv"))
        self.assertEqual(s["mcp_config"]["args"], ["run", "--directory", "${__dirname}", B.ENTRY_POINT])
        self.assertEqual(s["mcp_config"]["env"], {MP.MOD_FILE_ENV: "${user_config.mod_file}"})
        self.assertEqual(self.manifest["compatibility"]["platforms"], ["win32", "darwin"])

    def test_lupa_is_required_and_never_compiled(self):
        text = (REPO / "packaging" / "mcpb" / "pyproject.toml").read_text(encoding="utf-8")
        self.assertIn('"lupa>=2.0"', text)
        self.assertIn('no-build-package = ["lupa"]', text)
        self.assertNotIn("[build-system]", text)


class Bundle(unittest.TestCase):
    """Stage and pack into a temporary folder (no uv.lock: no network in the tests)."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.dir = Path(cls.tmp.name)
        cls.staging = cls.dir / "mcpb"
        B.stage(B.staged_files(), cls.staging, B.load_manifest())

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_the_code_stamp_is_the_repositorys(self):
        self.assertEqual(MP.code_stamp(self.staging), MP.code_stamp(REPO))

    def test_pack_is_a_zip_with_the_manifest_at_its_root_and_the_same_bytes_twice(self):
        a, b = self.dir / "a.mcpb", self.dir / "b.mcpb"
        names = B.pack(self.staging, a)
        B.pack(self.staging, b)
        self.assertEqual(a.read_bytes(), b.read_bytes())
        with zipfile.ZipFile(a) as z:
            self.assertEqual(sorted(z.namelist()), names)
            self.assertIn("manifest.json", names)
            self.assertEqual(json.loads(z.read("manifest.json"))["name"], "malediction")
        self.assertEqual(names, [dst for _, dst in B.staged_files()])

    def test_the_server_starts_from_the_bundle_alone(self):
        msgs = [
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "rules", "arguments": {}}},
        ]
        env = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
        r = subprocess.run(
            [sys.executable, "-I", str(self.staging / B.ENTRY_POINT)],
            input="".join(json.dumps(m) + "\n" for m in msgs),
            capture_output=True,
            text=True,
            encoding="utf-8",
            cwd=self.dir,
            env=env,
            timeout=120,
        )
        got = {m["id"]: m for m in map(json.loads, r.stdout.splitlines())}
        self.assertEqual(got[1]["result"]["serverInfo"]["name"], "malediction-agent-bridge", r.stderr[-500:])
        self.assertEqual([t["name"] for t in got[2]["result"]["tools"]], B.server_tool_names())
        self.assertIn("Rule sections", got[3]["result"]["content"][0]["text"])

    def test_the_lookups_answer_from_the_bundle_alone(self):
        """The switch on, the lookups load from the staged bundle (never the repository) and answer what they answer
        in the repository: `threats`, `threats <unit>`, `combos`, the handbook's lookups section. The input is a real
        recorded view and its `deck enemy` answer (tests/fixtures/strategy_real.json.xz, case "low")."""
        import lzma

        case = json.loads(lzma.decompress((HERE / "tests" / "fixtures" / "strategy_real.json.xz").read_bytes()))["low"]
        script = (
            "import json, sys\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import core, threats, combos\n"
            "from adapter import GameAdapter\n"
            "case = json.loads(sys.stdin.read())\n"
            "class A(GameAdapter):\n"
            "    def start(self): pass\n"
            "    def stop(self): pass\n"
            "    def decision(self, timeout_s=50.0): return {'status': 'waiting'}\n"
            "    def answer(self, *a, **k): return {}\n"
            "    def view(self, active=None, full=False): return case['view']\n"
            "    def query(self, op, **kw):\n"
            "        return case['deck_enemy'] if op == 'deck' else {'text': 'GAME SIDE ' + op}\n"
            "c = core.Core(A())\n"
            "c._view_lines(case['view'])\n"
            "print(json.dumps({'files': [threats.__file__, combos.__file__, core.__file__],\n"
            "    'on': c.lookups, 'threats': c.helper('threats', 'deck'), 'unit': c.helper('threats', 'M4'),\n"
            "    'combos': c.helper('combos'), 'handbook': core.lookups_help() in core.handbook_text('griza')}))\n"
        )
        env = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}
        env["AGENT_BRIDGE_LOOKUPS"] = "1"
        r = subprocess.run(
            [sys.executable, "-I", "-c", script, str(self.staging / "scripts" / "agent_bridge")],
            input=json.dumps(case),
            capture_output=True,
            text=True,
            encoding="utf-8",
            cwd=self.dir,
            env=env,
            timeout=120,
        )
        self.assertEqual(r.returncode, 0, r.stderr[-1500:])
        got = json.loads(r.stdout.strip().splitlines()[-1])
        for f in got["files"]:
            self.assertTrue(Path(f).resolve().is_relative_to(self.staging.resolve()), f)
        self.assertTrue(got["on"])
        self.assertTrue(got["handbook"])
        import combos
        import threats

        self.assertEqual(got["threats"], threats.profile_text(case["deck_enemy"], case["view"]))
        self.assertEqual(got["unit"], threats.unit_text("M4", case["deck_enemy"], case["view"]) + "\nGAME SIDE threats")
        self.assertEqual(got["combos"], combos.sheet("griza") or "GAME SIDE combos")
        self.assertIn("damage without a roll", got["threats"])

    def test_the_bundle_knows_it_is_the_extension(self):
        self.assertTrue(MP.is_extension(self.staging))
        self.assertFalse(MP.is_extension(REPO))


class ExtensionTexts(unittest.TestCase):
    """The fixes the extension's player is given name the extension file, never git or the installer."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        root = Path(self.tmp.name)
        (root / "manifest.json").write_text("{}", encoding="utf-8")
        patcher = mock.patch.object(MP, "ROOT", root)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_no_git_and_no_installer(self):
        texts = [MP.mismatch_note(w, "/m.json", ["/w"], "darwin") for w in ("mod_newer", "mod_older", "no_mod_file")]
        texts += [MP.mismatch_note("other_code", "/m.json", platform="win32"), MP.paused_note("win32")]
        texts += [MP.lupa_missing_note("/x/python", "darwin")]
        texts += [MP.refusal_line(w) for w in ("mod_newer", "mod_older", "no_mod_file", "other_code", "no_lupa")]
        for t in texts:
            self.assertNotIn("git pull", t)
            self.assertNotIn("install.py", t)
            self.assertNotIn("repository", t)
        self.assertIn(MP.EXTENSION_FILE, MP.mismatch_note("mod_newer", platform="darwin"))
        self.assertIn("Mod file", MP.mismatch_note("no_mod_file", looked=["/w"], platform="win32"))
        self.assertIn("malediction.mcpb", MP.lupa_missing_note("/x/python", "darwin"))

    def test_panel_lines_stay_short(self):
        for why in ("mod_newer", "mod_older", "no_mod_file", "other_code", "no_stamp", "no_lupa"):
            line = MP.refusal_line(why)
            self.assertTrue(line.startswith("The AI connector cannot play: "), why)
            self.assertLess(len(line), 200, why)

    def test_an_empty_mod_file_setting_is_ignored(self):
        with tempfile.TemporaryDirectory() as home:
            env = {MP.MOD_FILE_ENV: "${user_config.mod_file}"}
            self.assertEqual(MP.mod_file_candidates(env, "darwin", home), [])
            self.assertEqual(MP.mod_file_candidates({MP.MOD_FILE_ENV: ""}, "darwin", home), [])
            self.assertEqual(
                MP.mod_file_candidates({MP.MOD_FILE_ENV: "/x/m.json"}, "darwin", home), [Path("/x/m.json")]
            )


class WindowsHelper(unittest.TestCase):
    """packaging/windows/Install-on-Windows.cmd: the Windows Claude app registers no file type (owner's test,
    2026-12-07), so the helper hands the bundle beside it to the app by the app's launch name."""

    def test_it_opens_the_bundle_beside_it_with_the_apps_launch_name(self):
        raw = B.WINDOWS_HELPER.read_bytes()
        text = raw.decode("ascii")
        self.assertIn('set "BUNDLE=%~dp0' + B.BUNDLE_NAME + '"', text)
        self.assertIn('start "" claude-desktop.exe "%BUNDLE%"', text)
        self.assertIn("https://github.com/rafaljanwojcik/malediction-engine/releases", text)

    def test_windows_line_endings(self):
        raw = B.WINDOWS_HELPER.read_bytes()
        self.assertGreater(raw.count(b"\r\n"), 10)
        self.assertEqual(raw.count(b"\n"), raw.count(b"\r\n"))

    @unittest.skipUnless(os.name == "nt", "cmd.exe is Windows only")
    def test_without_the_bundle_it_says_so_and_fails(self):
        with tempfile.TemporaryDirectory() as d:
            helper = Path(d) / B.WINDOWS_HELPER.name
            helper.write_bytes(B.WINDOWS_HELPER.read_bytes())
            r = subprocess.run(["cmd", "/c", str(helper)], input="\n", capture_output=True, text=True, timeout=60)
            self.assertEqual(r.returncode, 1)
            self.assertIn("malediction.mcpb was not found next to this file", r.stdout)


if __name__ == "__main__":
    unittest.main()
