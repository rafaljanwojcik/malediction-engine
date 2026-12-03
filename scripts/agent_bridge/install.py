#!/usr/bin/env python3
"""Set up the Claude connector (the Hard opponent) with one command. Standard library only.

    python scripts/agent_bridge/install.py              register the connector with your Claude apps
    python scripts/agent_bridge/install.py --check      show what is set up; change nothing
    python scripts/agent_bridge/install.py --uninstall  remove the connector again

What it does: checks your Python, then adds one entry named "malediction" to the Claude desktop app's config file
(and to Claude Code, when its `claude` command is installed). The entry tells the app to start
scripts/agent_bridge/mcp_server.py from this folder with this Python. Every other entry in the config is kept, and
a copy of the file as it was is saved beside it first (`claude_desktop_config.json.before-malediction`).

Options:
    --with-lupa     also install the optional `lupa` package with pip (the game stalls less while the AI thinks)
    --config PATH   use this desktop config file instead of looking for one
    --no-desktop    leave the desktop app alone
    --no-code       leave Claude Code alone
    --dry-run       say what would change; write nothing
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
SERVER = HERE / "mcp_server.py"
NAME = "malediction"
MIN_PYTHON = (3, 11)
CONFIG_NAME = "claude_desktop_config.json"
BACKUP_SUFFIX = ".before-malediction"


class InstallError(Exception):
    """A problem the person can act on; the message is the whole explanation."""


# ---------------------------------------------------------------- where the desktop app keeps its config


def desktop_config_candidates(env=None, platform=None, home=None) -> list[Path]:
    """Every place a Claude desktop app may keep its config on this system, likeliest first. On Windows the
    packaged (Store) build does not use %APPDATA%\\Claude: it keeps the file under %LOCALAPPDATA%\\Claude-Data."""
    env = os.environ if env is None else env
    platform = sys.platform if platform is None else platform
    home = Path.home() if home is None else Path(home)
    out: list[Path] = []
    if platform.startswith("win"):
        local = env.get("LOCALAPPDATA")
        roaming = env.get("APPDATA")
        if local:
            for pattern in (
                os.path.join(local, "Claude-Data", "claude_*", CONFIG_NAME),
                os.path.join(local, "Packages", "Claude_*", "LocalCache", "Roaming", "Claude", CONFIG_NAME),
            ):
                out.extend(Path(p) for p in sorted(glob.glob(pattern)))
            # A packaged install that has never written its config yet.
            for folder in sorted(glob.glob(os.path.join(local, "Claude-Data", "claude_*"))):
                out.append(Path(folder) / CONFIG_NAME)
        if roaming:
            out.append(Path(roaming) / "Claude" / CONFIG_NAME)
    elif platform == "darwin":
        out.append(home / "Library" / "Application Support" / "Claude" / CONFIG_NAME)
    else:
        base = env.get("XDG_CONFIG_HOME") or str(home / ".config")
        out.append(Path(base) / "Claude" / CONFIG_NAME)
    seen: set[str] = set()
    unique = []
    for p in out:
        key = os.path.normcase(str(p))
        if key not in seen:
            seen.add(key)
            unique.append(p)
    return unique


def find_desktop_configs(candidates: list[Path]) -> list[Path]:
    """The configs to write: every candidate file that exists; when none does, the first candidate whose folder
    exists (the app is installed and has not written a config yet); else nothing (no desktop app found)."""
    existing = [p for p in candidates if p.is_file()]
    if existing:
        return existing
    for p in candidates:
        if p.parent.is_dir():
            return [p]
    return []


# ---------------------------------------------------------------- the config entry


def entry(python: str, server: Path) -> dict:
    return {"command": python, "args": [str(server)]}


def read_config(path: Path) -> dict:
    if not path.is_file():
        return {}
    text = path.read_text(encoding="utf-8-sig")
    if not text.strip():
        return {}
    try:
        data = json.loads(text)
    except json.JSONDecodeError as e:
        raise InstallError(
            f"{path} is not valid JSON ({e.msg}, line {e.lineno}). Nothing was changed. "
            "Open the file in the Claude app (Settings, Developer, Edit Config), fix or empty it, and run this again."
        ) from e
    if not isinstance(data, dict):
        raise InstallError(f"{path} does not hold a JSON object. Nothing was changed.")
    return data


def write_config(path: Path, data: dict) -> None:
    backup = path.with_name(path.name + BACKUP_SUFFIX)
    if path.is_file() and not backup.exists():
        shutil.copyfile(path, backup)
    tmp = path.with_name(path.name + ".tmp-malediction")
    tmp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    os.replace(tmp, path)


def set_entry(path: Path, python: str, server: Path, dry_run: bool = False) -> str:
    """Add or refresh the entry in one config file. Returns 'added', 'updated' or 'unchanged'."""
    data = read_config(path)
    servers = data.get("mcpServers")
    if servers is None:
        servers = {}
    if not isinstance(servers, dict):
        raise InstallError(f'{path}: "mcpServers" is not an object. Nothing was changed.')
    want = entry(python, server)
    have = servers.get(NAME)
    if have == want:
        return "unchanged"
    result = "updated" if have is not None else "added"
    if not dry_run:
        servers[NAME] = want
        data["mcpServers"] = servers
        write_config(path, data)
    return result


def remove_entry(path: Path, dry_run: bool = False) -> str:
    """Remove the entry from one config file. Returns 'removed' or 'absent'."""
    if not path.is_file():
        return "absent"
    data = read_config(path)
    servers = data.get("mcpServers")
    if not isinstance(servers, dict) or NAME not in servers:
        return "absent"
    if not dry_run:
        del servers[NAME]
        write_config(path, data)
    return "removed"


def describe_entry(path: Path) -> str:
    """One line on what a config file holds for the connector."""
    if not path.is_file():
        return "no config file yet"
    have = (read_config(path).get("mcpServers") or {}).get(NAME)
    if not isinstance(have, dict):
        return "no entry"
    command = str(have.get("command", ""))
    args = [str(a) for a in have.get("args") or []]
    notes = []
    if args and not Path(args[0]).is_file():
        notes.append("the script it names does not exist")
    elif args and os.path.normcase(os.path.abspath(args[0])) != os.path.normcase(str(SERVER)):
        notes.append("it names a different copy of the connector than this folder's")
    if command and os.path.isabs(command) and not Path(command).is_file():
        notes.append("the Python it names does not exist")
    tail = " (" + "; ".join(notes) + ")" if notes else ""
    return f"entry present: {command} {' '.join(args)}{tail}"


# ---------------------------------------------------------------- Claude Code


def claude_code_path() -> str | None:
    return shutil.which("claude")


def run_claude(args: list[str], timeout: float = 60.0) -> tuple[int, str]:
    exe = claude_code_path()
    if not exe:
        return 127, "the claude command is not installed"
    try:
        r = subprocess.run(
            [exe, *args], capture_output=True, text=True, timeout=timeout, encoding="utf-8", errors="replace"
        )
    except (OSError, subprocess.TimeoutExpired) as e:
        return 1, str(e)
    return r.returncode, (r.stdout + r.stderr).strip()


def claude_code_add_command(python: str, server: Path) -> list[str]:
    return ["mcp", "add", "--scope", "user", NAME, "--", python, str(server)]


# ---------------------------------------------------------------- checks


def python_ok(version=None) -> bool:
    version = sys.version_info if version is None else version
    return tuple(version[:2]) >= MIN_PYTHON


def has_lupa() -> bool:
    try:
        import lupa  # noqa: F401
    except Exception:
        return False
    return True


def server_starts(python: str, server: Path, timeout: float = 20.0) -> tuple[bool, str]:
    """Start the connector the way the app would, send one MCP `initialize`, read the answer, close it."""
    request = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "protocolVersion": "2025-06-18",
            "capabilities": {},
            "clientInfo": {"name": "installer", "version": "0"},
        },
    }
    try:
        r = subprocess.run(
            [python, str(server)],
            input=json.dumps(request) + "\n",
            capture_output=True,
            text=True,
            timeout=timeout,
            encoding="utf-8",
            errors="replace",
        )
    except subprocess.TimeoutExpired:
        return False, f"no answer within {int(timeout)} s"
    except OSError as e:
        return False, str(e)
    for line in r.stdout.splitlines():
        try:
            answer = json.loads(line)
        except json.JSONDecodeError:
            continue
        info = (answer.get("result") or {}).get("serverInfo") or {}
        if answer.get("id") == 1 and info:
            return True, f"{info.get('name')} {info.get('version')}"
    last = (r.stderr.strip().splitlines() or ["no answer"])[-1]
    return False, last[:200]


# ---------------------------------------------------------------- the three commands

NEXT_STEPS = """
Next:
  1. Quit the Claude app completely and start it again (it reads its config at start).
  2. In Tabletop Simulator: load the mod, switch "Rules engine" on and click "Hard".
  3. In a new chat, ask Claude to play Malediction with you in Tabletop Simulator.
  4. Claude shows a 6-digit pairing code. Type it into the mod's pairing panel, pick the seekers and start.
"""


def targets(args) -> list[Path]:
    if args.config:
        return [Path(args.config)]
    return find_desktop_configs(desktop_config_candidates())


def cmd_check(args, out=print) -> int:
    out(
        f"Python: {sys.version.split()[0]} at {sys.executable}"
        + ("" if python_ok() else "  (too old: 3.11 or newer is needed)")
    )
    out(
        "lupa (optional): "
        + ("installed" if has_lupa() else "not installed; the connector works without it, the game stalls more")
    )
    ok, detail = server_starts(sys.executable, SERVER)
    out("Connector: " + (f"starts ({detail})" if ok else f"DOES NOT START: {detail}"))
    found = targets(args)
    if not found:
        out("Claude desktop app: no config folder found on this computer")
    for path in found:
        try:
            out(f"Claude desktop app: {path}\n    {describe_entry(path)}")
        except InstallError as e:
            out(f"Claude desktop app: {e}")
    if claude_code_path():
        code, text = run_claude(["mcp", "get", NAME], timeout=30)
        out("Claude Code: " + ("entry present" if code == 0 else "no entry"))
        if code == 0 and str(SERVER) not in text:
            out("    it names a different copy of the connector than this folder's")
    else:
        out("Claude Code: not installed (fine if you use the desktop app)")
    return 0 if ok and python_ok() else 1


def cmd_install(args, out=print) -> int:
    if not python_ok():
        raise InstallError(
            f"This is Python {sys.version.split()[0]}; the connector needs 3.11 or newer. "
            "Install a current Python from python.org and run this again with it."
        )
    if not SERVER.is_file():
        raise InstallError(f"{SERVER} is missing. Run this from a complete copy of the repository.")
    python = sys.executable
    did_something = False
    if args.with_lupa and not has_lupa():
        out("Installing lupa with pip ...")
        if not args.dry_run:
            r = subprocess.run([python, "-m", "pip", "install", "lupa>=2.0"], capture_output=True, text=True)
            out(
                "  done"
                if r.returncode == 0
                else "  pip failed; the connector still works without lupa:\n  " + r.stderr.strip()[-300:]
            )
    if not args.no_desktop:
        found = targets(args)
        if not found:
            out(
                "Claude desktop app: not found on this computer (no config folder). Install it, start it once, run this again."
            )
        for path in found:
            result = set_entry(path, python, SERVER, dry_run=args.dry_run)
            out(f"Claude desktop app: {result}  {path}")
            did_something = True
    if not args.no_code and claude_code_path():
        add = claude_code_add_command(python, SERVER)
        if args.dry_run:
            out("Claude Code: would run  claude " + " ".join(add))
        else:
            run_claude(["mcp", "remove", "--scope", "user", NAME], timeout=30)
            code, text = run_claude(add)
            out(
                "Claude Code: registered"
                if code == 0
                else f"Claude Code: could not register ({text[-200:]})\n  run it yourself:  claude " + " ".join(add)
            )
        did_something = True
    if not did_something:
        out("Nothing was set up: neither the Claude desktop app nor Claude Code was found.")
        return 1
    if args.dry_run:
        out("Dry run: nothing was written.")
        return 0
    ok, detail = server_starts(python, SERVER)
    out("Connector: " + (f"starts ({detail})" if ok else f"DOES NOT START: {detail}"))
    if not has_lupa():
        out("Optional: run this again with --with-lupa and the game will stall less while the AI thinks.")
    out(NEXT_STEPS)
    return 0 if ok else 1


def cmd_uninstall(args, out=print) -> int:
    if not args.no_desktop:
        candidates = [Path(args.config)] if args.config else [p for p in desktop_config_candidates() if p.is_file()]
        if not candidates:
            out("Claude desktop app: no config file found")
        for path in candidates:
            out(f"Claude desktop app: {remove_entry(path, dry_run=args.dry_run)}  {path}")
    if not args.no_code and claude_code_path():
        if args.dry_run:
            out(f"Claude Code: would run  claude mcp remove --scope user {NAME}")
        else:
            code, _ = run_claude(["mcp", "remove", "--scope", "user", NAME], timeout=30)
            out("Claude Code: " + ("removed" if code == 0 else "no entry"))
    out(
        "Restart the Claude app for the change to take effect." if not args.dry_run else "Dry run: nothing was written."
    )
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Set up the Claude connector (the Hard opponent).")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="show what is set up; change nothing")
    mode.add_argument("--uninstall", action="store_true", help="remove the connector again")
    parser.add_argument("--with-lupa", action="store_true", help="also install the optional lupa package with pip")
    parser.add_argument("--config", help="use this desktop config file instead of looking for one")
    parser.add_argument("--no-desktop", action="store_true", help="leave the desktop app alone")
    parser.add_argument("--no-code", action="store_true", help="leave Claude Code alone")
    parser.add_argument("--dry-run", action="store_true", help="say what would change; write nothing")
    args = parser.parse_args(argv)
    try:
        if args.check:
            return cmd_check(args)
        if args.uninstall:
            return cmd_uninstall(args)
        return cmd_install(args)
    except InstallError as e:
        print(f"Could not finish: {e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
