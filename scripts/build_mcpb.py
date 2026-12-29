#!/usr/bin/env python3
"""Build the Claude Desktop extension (MCP Bundle, .mcpb) of the Malediction connector. Standard library only.

    python scripts/build_mcpb.py                 dist/malediction.mcpb (stage, lock, check, pack)
    python scripts/build_mcpb.py --list          print the files the bundle holds, build nothing
    python scripts/build_mcpb.py --validate      also run the official checker: npx -y @anthropic-ai/mcpb validate

The bundle is the connector exactly as scripts/agent_bridge/install.py sets it up, without the repository around
it: the server (scripts/agent_bridge), the mirror's host and mock, the engine modules the mirror boots (lua/, the
same bytes, so the bundle's code stamp is the repository's), build_lua.py (the mirror reads its build order and
stamp from it), the rules and card data the tools read, and the headless harness's Lua (start_game). Nothing else:
no saves, mods, caches, tests or secrets (FORBIDDEN, checked on every build).

It is a "uv" bundle (manifest_version 0.4, packaging/mcpb/): the Claude app installs it with its own uv (`uv sync`
in the extension's folder: a .venv with lupa, and a Python when the computer has none that fits) and starts it
with `uv run`. lupa is required, as for install.py. A uv.lock made here (with `uv lock`, when uv is installed) pins
lupa and its hashes; without it the app's uv resolves lupa itself at install.

Output: dist/malediction.mcpb (dist/ is not tracked) and the staging folder dist/mcpb/ it was packed from.
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PACKAGING = ROOT / "packaging" / "mcpb"
DIST = ROOT / "dist"
WINDOWS_HELPER = ROOT / "packaging" / "windows" / "Install-on-Windows.cmd"
BUNDLE_NAME = "malediction.mcpb"
ENTRY_POINT = "scripts/agent_bridge/mcp_server.py"

# (repository path, path in the bundle); a directory rule is (folder, glob) and keeps its place in the tree
PACKAGING_FILES = (
    ("packaging/mcpb/manifest.json", "manifest.json"),
    ("packaging/mcpb/pyproject.toml", "pyproject.toml"),
    ("docs/img/logo.png", "icon.png"),  # the project's own logo (Malediction Engine Lab), GPL like the code
    ("LICENSE", "LICENSE"),
    ("NOTICE", "NOTICE"),
)
SERVER_FILES = (
    # the MCP server and what it imports (mcp_server -> session -> core, adapter; http_adapter, mirror and two_seats
    # on demand)
    "scripts/agent_bridge/mcp_server.py",
    "scripts/agent_bridge/session.py",
    "scripts/agent_bridge/core.py",
    "scripts/agent_bridge/adapter.py",
    "scripts/agent_bridge/http_adapter.py",
    "scripts/agent_bridge/mirror.py",
    "scripts/agent_bridge/two_seats.py",
    # the lookups (docs/dev/agent_lookups.md; core loads them when the switch is on): threats.py reads
    # data/card_database.json and data/skill_taxonomy.json (below), combos.py its COMBOS.json and the card database
    "scripts/agent_bridge/threats.py",
    "scripts/agent_bridge/combos.py",
    "scripts/agent_bridge/COMBOS.json",
    # the game plan and the lessons (docs/dev/agent_game_plan.md; core loads it when a switch is on)
    "scripts/agent_bridge/game_plan.py",
    # (2026-12-24, the plan rework) the plan's rules (core loads them) and the card facts the plan and the lessons
    # check (game_plan loads them)
    "scripts/agent_bridge/plan_rules.py",
    "scripts/agent_bridge/card_facts.py",
    # (S298) the mined notes at plan time (core loads notes_view; notes_view imports mine_lessons, which reads the
    # card database, the skill taxonomy and the effect tags below)
    "scripts/agent_bridge/notes_view.py",
    "scripts/agent_bridge/mine_lessons.py",
    # the mirror's host (build_lua.MIRROR_EXTRA) and the harness's bridge chunk
    "scripts/agent_bridge/mirror_host.lua",
    "scripts/agent_bridge/bridge.lua",
    # what the AI reads (handbook, resources) and the connector's own README
    "scripts/agent_bridge/HANDBOOK.md",
    "scripts/agent_bridge/DECKS.md",
    # the tuned deck guides (core._deck_section; read by default since 2026-12-26)
    "scripts/agent_bridge/DECKS_TUNED.md",
    # the community advice (core.community_parts; read only while AGENT_BRIDGE_COMMUNITY is on)
    "scripts/agent_bridge/HANDBOOK_COMMUNITY.md",
    # (Step 12) the community content's loaders and setup block (core.community_plan_parts, core.community_data) and
    # the four files the `plan` community mode reads (a seat's own mode: --community-seat X --community-mode plan)
    "scripts/agent_bridge/community_content.py",
    "scripts/agent_bridge/COMMUNITY_PLAN.json",
    "scripts/agent_bridge/COMBOS_COMMUNITY.json",
    "scripts/agent_bridge/MATCHUPS_COMMUNITY.json",
    "scripts/agent_bridge/notes_community.json",
    "scripts/agent_bridge/STRATEGY.json",  # the strategy layer (core.strategy_of; decks.py writes it)
    # (S399) the community and the ranked deck lists: core.resolve_style and two_seats read community_decks.json (a
    # missing file silently drops the mstats style's deck list); ranked_decks.json, the Decks screen's fourth option's
    # lists, for the Workshop's candidates
    "scripts/agent_bridge/community_decks.json",
    "scripts/agent_bridge/ranked_decks.json",
    # (S407) the Male Lab pick per Seeker: the deck the Strategist (Male Lab) style notes (core.malelab_entry)
    "scripts/agent_bridge/malelab_decks.json",
    # (S399) the Deck Workshop (mcp_server's workshop tool, http_adapter's /workshop routes): workshop.py and what it
    # reads (the card data above, the effect tags, MATCHUPS_COMMUNITY.json, and these)
    "scripts/agent_bridge/workshop.py",
    "scripts/agent_bridge/WORKSHOP_GUIDE.md",
    "scripts/agent_bridge/DECK_BUILDING.md",
    "scripts/agent_bridge/COUNTER_RULES.json",
    "data/seeker_sigils.json",
    "data/seeker_matchups.json",
    "scripts/agent_bridge/README.md",
    # the mirror reads the build order, DEV_MODULES, MIRROR_PROTOCOL and the stamp from it
    "scripts/build_lua.py",
    # the TTS mock the mirror boots on (build_lua.MIRROR_EXTRA)
    "spec/tts_mock.lua",
    # the rules tool, the name lookup (core.py) and the bot's card tags (scripts/bot_match/intent.lua)
    "docs/reference/game_rules.md",
    "data/card_database.json",
    "data/skill_taxonomy.json",
    "data/relic_card_id_to_name.json",
    "data/card_effect_tags.json",
    # the headless practice game (start_game): the play console and the headless bot match it runs
    "scripts/play_console/console.lua",
    "scripts/play_console/helpers.lua",
    "scripts/play_console/shapes.lua",
    "scripts/play_console/map.lua",
)
SERVER_DIRS = (
    ("lua", "*.lua"),  # the engine modules (the mirror boots them in lua/_build_order.txt's order)
    ("scripts/bot_match", "*.lua"),
)
SERVER_EXTRA = ("lua/_build_order.txt",)
# shipped when the repository holds them (core reads each only when present): the community mode's Seeker sections
OPTIONAL_FILES = ("scripts/agent_bridge/DECKS_COMMUNITY.md",)
# (S407) shipped when the repository holds them, by pattern: the Malediction Stats content set (core.content_path reads
# each in place of its community file when present; a missing one falls back, so the build never fails on one)
OPTIONAL_GLOBS = (
    ("scripts/agent_bridge", "*_MSTATS.*"),
    ("scripts/agent_bridge", "MSTATS_*.json"),
    ("scripts/agent_bridge", "notes_mstats.json"),
)

# never in a bundle: a path part or a file name matching one of these fails the build
FORBIDDEN_PARTS = (
    "Saves",
    "Mods",
    "cache",
    "__pycache__",
    ".git",
    ".venv",
    ".connector-venv",
    "dist",
    "build",
    "tests",
    "node_modules",
)
FORBIDDEN_NAMES = (
    "*.pyc",
    ".env",
    ".env.*",
    "*.mcpb",
    "*.dxt",
    "*secret*",
    "*token*",
    "*.pem",
    "*.key",
    "claude_desktop_config.json*",
    "*.log",
    "*.jsonl",
)

# a fixed time for every zip entry: two builds of the same files are the same bytes
ZIP_TIME = (2026, 1, 1, 0, 0, 0)


class BuildError(Exception):
    """A problem the builder reports and stops on."""


def staged_files(root: Path = ROOT) -> list[tuple[Path, str]]:
    """Every file of the bundle: [(source path, path in the bundle)], sorted by bundle path. Raises BuildError for a
    source that is missing."""
    root = Path(root)
    out: dict[str, Path] = {}
    for src, dst in PACKAGING_FILES:
        out[dst] = root / src
    for rel in SERVER_FILES + SERVER_EXTRA:
        out[rel] = root / rel
    for rel in OPTIONAL_FILES:
        if (root / rel).is_file():
            out[rel] = root / rel
    for folder, pattern in OPTIONAL_GLOBS:
        base = root / folder
        for p in sorted(base.glob(pattern)) if base.is_dir() else []:
            if p.is_file():
                out[p.relative_to(root).as_posix()] = p
    for folder, pattern in SERVER_DIRS:
        base = root / folder
        if not base.is_dir():
            raise BuildError(f"{base} is missing")
        for p in sorted(base.rglob(pattern)):
            if p.is_file():
                out[p.relative_to(root).as_posix()] = p
    missing = [str(p) for p in out.values() if not p.is_file()]
    if missing:
        raise BuildError("missing from the repository: " + ", ".join(missing))
    return sorted(((src, dst) for dst, src in out.items()), key=lambda x: x[1])


def forbidden(rel: str) -> str | None:
    """Why a bundle path may not be shipped, or None."""
    parts = rel.split("/")
    for part in parts[:-1]:
        if part in FORBIDDEN_PARTS:
            return f"folder {part!r}"
    name = parts[-1]
    for pat in FORBIDDEN_NAMES:
        if fnmatch.fnmatch(name.lower(), pat):
            return f"file name {pat!r}"
    return None


def check_files(files: list[tuple[Path, str]]) -> None:
    bad = [f"{dst} ({why})" for _, dst in files if (why := forbidden(dst))]
    if bad:
        raise BuildError("files that must never be in the bundle: " + ", ".join(bad))


def server_tool_names(root: Path = ROOT) -> list[str]:
    """The tools the MCP server serves (mcp_server.TOOLS), in order."""
    here = str(Path(root) / "scripts" / "agent_bridge")
    if here not in sys.path:
        sys.path.insert(0, here)
    import mcp_server

    return [t["name"] for t in mcp_server.TOOLS]


def load_manifest(root: Path = ROOT) -> dict:
    return json.loads((Path(root) / "packaging" / "mcpb" / "manifest.json").read_text(encoding="utf-8"))


def check_manifest(manifest: dict, files: list[tuple[Path, str]], tools: list[str]) -> None:
    """The manifest agrees with the server and the staged files."""
    problems = []
    if manifest.get("manifest_version") != "0.4":
        problems.append("manifest_version is not 0.4 (the first version with the uv server type)")
    server = manifest.get("server") or {}
    if server.get("type") != "uv":
        problems.append('server.type is not "uv"')
    if server.get("entry_point") != ENTRY_POINT:
        problems.append(f"server.entry_point is not {ENTRY_POINT}")
    args = (server.get("mcp_config") or {}).get("args") or []
    if ENTRY_POINT not in args or "${__dirname}" not in args:
        problems.append("server.mcp_config.args must run the entry point in ${__dirname}")
    names = [t.get("name") for t in manifest.get("tools") or []]
    if names != tools:
        problems.append(f"tools {names} are not the server's {tools}")
    shipped = {dst for _, dst in files}
    for need in (ENTRY_POINT, "pyproject.toml", manifest.get("icon") or "icon.png"):
        if need not in shipped:
            problems.append(f"{need} is not in the bundle")
    if problems:
        raise BuildError("manifest: " + "; ".join(problems))


def stage(files: list[tuple[Path, str]], into: Path, manifest: dict) -> None:
    """Copy the files into a fresh folder (bytes as they are), the manifest as given."""
    if into.exists():
        shutil.rmtree(into)
    into.mkdir(parents=True)
    for src, dst in files:
        target = into / dst
        target.parent.mkdir(parents=True, exist_ok=True)
        if dst == "manifest.json":
            target.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        else:
            shutil.copyfile(src, target)


def lock(staging: Path, uv: str) -> None:
    """uv.lock for the bundle's pyproject (lupa and its hashes, for every platform the lock is asked to cover)."""
    r = subprocess.run([uv, "lock", "--directory", str(staging)], capture_output=True, text=True)
    if r.returncode != 0:
        raise BuildError("uv lock failed:\n" + (r.stdout + r.stderr).strip()[-2000:])


def bundle_entries(staging: Path) -> list[str]:
    return sorted(p.relative_to(staging).as_posix() for p in staging.rglob("*") if p.is_file())


def pack(staging: Path, out: Path) -> list[str]:
    """Zip the staging folder (an .mcpb is a zip with manifest.json at its root). Same files, same bytes."""
    names = bundle_entries(staging)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for name in names:
            info = zipfile.ZipInfo(name, ZIP_TIME)
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            z.writestr(info, (staging / name).read_bytes())
    tmp.replace(out)
    return names


def validate_with_mcpb(staging: Path) -> str:
    """The official checker (Node's npx): `mcpb validate` on the staged manifest."""
    npx = shutil.which("npx")
    if not npx:
        raise BuildError("npx (Node.js) is not installed: the official checker cannot run")
    r = subprocess.run(
        [npx, "-y", "@anthropic-ai/mcpb", "validate", str(staging / "manifest.json")],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    text = (r.stdout + r.stderr).strip()
    if r.returncode != 0:
        raise BuildError("mcpb validate failed:\n" + text[-2000:])
    return text


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Build the Claude Desktop extension (dist/malediction.mcpb).")
    ap.add_argument("--list", action="store_true", help="print the bundle's files and stop")
    ap.add_argument("--version", help="the extension's version (default: packaging/mcpb/manifest.json's)")
    ap.add_argument("--out", default=str(DIST / BUNDLE_NAME), help="where to write the bundle")
    ap.add_argument("--uv", default=shutil.which("uv"), help="the uv that writes uv.lock (default: uv on PATH)")
    ap.add_argument("--no-lock", action="store_true", help="ship no uv.lock (the app's uv resolves lupa itself)")
    ap.add_argument("--validate", action="store_true", help="also run npx -y @anthropic-ai/mcpb validate")
    args = ap.parse_args(argv)
    try:
        files = staged_files()
        check_files(files)
        manifest = load_manifest()
        if args.version:
            manifest["version"] = args.version
        check_manifest(manifest, files, server_tool_names())
        if args.list:
            for _, dst in files:
                print(dst)
            return 0
        out = Path(args.out).resolve()
        staging = out.parent / "mcpb"
        stage(files, staging, manifest)
        if args.no_lock:
            print("uv.lock: none (--no-lock)")
        elif args.uv:
            lock(staging, args.uv)
            print("uv.lock: written")
        else:
            print("uv.lock: none (uv is not installed; the app's uv resolves lupa at install)")
        if args.validate:
            print(validate_with_mcpb(staging))
        names = pack(staging, out)
        check_files([(Path(), n) for n in names])
        size = out.stat().st_size
        print(f"{out}: {len(names)} files, {size / 1024:.0f} KB (version {manifest['version']})")
        # the Windows Claude app registers no file type: the helper beside the bundle opens it in the app
        helper = out.parent / WINDOWS_HELPER.name
        shutil.copyfile(WINDOWS_HELPER, helper)
        print(f"{helper}: the Windows helper (ship it beside the bundle)")
    except BuildError as e:
        print(f"build_mcpb: {e}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
