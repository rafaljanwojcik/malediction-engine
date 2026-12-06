#!/usr/bin/env python3
"""Set up the Claude connector (the Hard opponent) with one command. Standard library only.

    python3 scripts/agent_bridge/install.py              set it up (python on Windows); run it again after a git pull
    python3 scripts/agent_bridge/install.py --check      show what is set up, with a fix for anything wrong
    python3 scripts/agent_bridge/install.py --uninstall  remove the connector again

What it does:
  1. makes the connector its own Python environment in this folder (`.connector-venv`, a standard virtual
     environment, so a Python managed by Homebrew, uv or the system works too);
  2. installs `lupa` into it. lupa is REQUIRED: it lets the connector run its own copy of the game's code, so
     Tabletop Simulator does not freeze while the AI takes its turn. If lupa cannot be installed, nothing is set up
     and the reason is printed with what to do;
  3. adds one entry named "malediction" to the Claude desktop app's config file (and to Claude Code, when its
     `claude` command is installed) that starts scripts/agent_bridge/mcp_server.py with that environment's Python.
     Every other entry in the config is kept, and a copy of the file as it was is saved beside it first
     (`claude_desktop_config.json.before-malediction`).

Options:
    --mod-file PATH  the mod or save file the game runs, when Tabletop Simulator keeps its mods somewhere the
                     connector does not look (it looks in the game's usual Mods folders)
    --config PATH    use this desktop config file instead of looking for one
    --no-desktop     leave the desktop app alone
    --no-code        leave Claude Code alone
    --dry-run        say what would change; write nothing
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import platform as _platform
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
SERVER = HERE / "mcp_server.py"
VENV = REPO / ".connector-venv"
NAME = "malediction"
MIN_PYTHON = (3, 11)
CONFIG_NAME = "claude_desktop_config.json"
BACKUP_SUFFIX = ".before-malediction"
LUPA_REQ = "lupa>=2.0"
MOD_FILE_ENV = "MALEDICTION_MOD_FILE"  # mirror.MOD_FILE_ENV


class InstallError(Exception):
    """A problem the person can act on; the message is the whole explanation."""


def py_cmd(platform=None) -> str:
    """How the person starts Python in a terminal on this system."""
    platform = sys.platform if platform is None else platform
    return "python" if platform.startswith("win") else "python3"


def rerun(platform=None) -> str:
    return f"{py_cmd(platform)} scripts/agent_bridge/install.py"


def py312(platform=None) -> str:
    """The installer started with a Python 3.12 (the fix for a Python lupa has no package for)."""
    platform = sys.platform if platform is None else platform
    return ("py -3.12" if platform.startswith("win") else "python3.12") + " scripts/agent_bridge/install.py"


def get_python(platform=None) -> str:
    platform = sys.platform if platform is None else platform
    mac = " (on a Mac: the macOS 64-bit universal2 installer)" if platform == "darwin" else ""
    return (
        f"Install a 64-bit Python 3.12 from https://www.python.org/downloads/{mac} and run the installer again "
        f"with it:  {py312(platform)}"
    )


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


def entry(python: str, server: Path, mod_file: str | None = None) -> dict:
    e = {"command": python, "args": [str(server)]}
    if mod_file:
        e["env"] = {MOD_FILE_ENV: mod_file}
    return e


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


def set_entry(path: Path, python: str, server: Path, dry_run: bool = False, mod_file: str | None = None) -> str:
    """Add or refresh the entry in one config file. Returns 'added', 'updated' or 'unchanged'."""
    data = read_config(path)
    servers = data.get("mcpServers")
    if servers is None:
        servers = {}
    if not isinstance(servers, dict):
        raise InstallError(f'{path}: "mcpServers" is not an object. Nothing was changed.')
    want = entry(python, server, mod_file)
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


def same_path(a: str, b: str) -> bool:
    return os.path.normcase(os.path.abspath(a)) == os.path.normcase(os.path.abspath(b))


def describe_entry(path: Path, want_python: str | None = None) -> tuple[str, str | None]:
    """What a config file holds for the connector: (one line, the fix when it is wrong, else None). With
    `want_python`, an entry that starts another Python than that one is wrong too."""
    fix = f"run  {rerun()}  and restart the Claude app"
    if not path.is_file():
        return "no config file yet", fix
    have = (read_config(path).get("mcpServers") or {}).get(NAME)
    if not isinstance(have, dict):
        return "no entry", fix
    command = str(have.get("command", ""))
    args = [str(a) for a in have.get("args") or []]
    notes = []
    if args and not Path(args[0]).is_file():
        notes.append("the script it names does not exist")
    elif args and not same_path(args[0], str(SERVER)):
        notes.append("it names a different copy of the connector than this folder's")
    if command and os.path.isabs(command) and not Path(command).is_file():
        notes.append("the Python it names does not exist")
    elif want_python and not same_path(command, want_python):
        notes.append("it does not use the connector's own environment (.connector-venv)")
    tail = " (" + "; ".join(notes) + ")" if notes else ""
    return f"entry present: {command} {' '.join(args)}{tail}", (fix if notes else None)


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


def claude_code_add_command(python: str, server: Path, mod_file: str | None = None) -> list[str]:
    env = ["-e", f"{MOD_FILE_ENV}={mod_file}"] if mod_file else []
    return ["mcp", "add", "--scope", "user", NAME, *env, "--", python, str(server)]


# ---------------------------------------------------------------- the connector's own environment


def python_ok(version=None) -> bool:
    version = sys.version_info if version is None else version
    return tuple(version[:2]) >= MIN_PYTHON


def venv_python(venv: Path = VENV, platform=None) -> Path:
    """The environment's Python. Never resolved: on macOS and Linux it is a link to the base Python, and the
    resolved path would run outside the environment (without its lupa)."""
    platform = sys.platform if platform is None else platform
    if platform.startswith("win"):
        return venv / "Scripts" / "python.exe"
    return venv / "bin" / "python"


# Run by the environment's Python: what it is and whether lupa loads in it (mirror.available() imports lupa.lua52).
PROBE = r"""
import json, platform, struct, sys
out = {"version": list(sys.version_info[:3]), "bits": struct.calcsize("P") * 8,
       "impl": platform.python_implementation(), "machine": platform.machine(), "system": platform.system()}
try:
    from lupa import lua52  # noqa: F401
    import lupa
    out["lupa"] = getattr(lupa, "__version__", "?")
except Exception as e:
    out["lupa"] = None
    out["lupa_error"] = (type(e).__name__ + ": " + str(e))[:300]
print(json.dumps(out))
"""


def probe(python, run=subprocess.run) -> dict | None:
    """What a Python is (version, bits, implementation, machine) and whether lupa loads in it; None: it does not
    run."""
    try:
        r = run(
            [str(python), "-c", PROBE],
            capture_output=True,
            text=True,
            timeout=60,
            encoding="utf-8",
            errors="replace",
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        return None
    for line in reversed((r.stdout or "").strip().splitlines()):
        try:
            got = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(got, dict) and "version" in got:
            return got
    return None


def describe_python(info: dict | None) -> str:
    """'Python 3.14.0 (64-bit CPython) on macOS arm64'."""
    if not info:
        return "this Python"
    v = ".".join(str(x) for x in info.get("version", [])[:3])
    system = {"Darwin": "macOS"}.get(info.get("system"), info.get("system") or "")
    return f"Python {v} ({info.get('bits')}-bit {info.get('impl')}) on {system} {info.get('machine')}".strip()


def this_python_info() -> dict:
    return {
        "version": list(sys.version_info[:3]),
        "bits": 64 if sys.maxsize > 2**32 else 32,
        "impl": _platform.python_implementation(),
        "machine": _platform.machine(),
        "system": _platform.system(),
    }


def tail_lines(output: str, n: int = 4) -> str:
    lines = [x for x in output.strip().splitlines() if x.strip()][-n:]
    return "\n    ".join(lines) if lines else "(no output)"


def venv_failure_message(base_info: dict, output: str, platform=None) -> str:
    """Why `python -m venv` failed, and what to do."""
    platform = sys.platform if platform is None else platform
    who = describe_python(base_info)
    low = output.lower()
    head = "The connector's own Python environment (.connector-venv) could not be made. Nothing was set up.\n"
    if "ensurepip" in low or "python3-venv" in low:
        v = ".".join(str(x) for x in base_info.get("version", [])[:2])
        return (
            head + f"{who} has no `venv` support installed. On Debian or Ubuntu run  sudo apt install python3-venv "
            f"python{v}-venv  and run this again:  {rerun(platform)}"
        )
    return head + f"{who} said:\n    {tail_lines(output)}\n{get_python(platform)}"


NETWORK = (
    "could not fetch",
    "connection",
    "temporary failure",
    "network is unreachable",
    "name or service not known",
    "nodename nor servname",
    "proxy",
    "ssl",
)


def lupa_failure_message(info: dict | None, output: str, platform=None) -> str:
    """Why lupa could not be installed or does not load in the environment, and what to do."""
    platform = sys.platform if platform is None else platform
    who = describe_python(info)
    head = (
        "lupa could not be installed, and the connector cannot play without it (Tabletop Simulator would freeze on "
        "every AI turn). Nothing was set up.\n"
    )
    low = output.lower()
    if info and info.get("impl") != "CPython":
        return head + f"lupa needs CPython, and the connector's environment is {who}. {get_python(platform)}"
    if info and info.get("bits") != 64:
        return head + f"lupa needs a 64-bit Python, and the connector's environment is {who}. {get_python(platform)}"
    if "no matching distribution" in low or "could not find a version" in low:
        return head + f"lupa has no ready-made package (wheel) for {who}. {get_python(platform)}"
    if any(k in low for k in NETWORK):
        return (
            head + "pip could not reach the internet (pypi.org) to download lupa:\n    "
            f"{tail_lines(output, 2)}\nCheck the connection (or the proxy) and run this again:  {rerun(platform)}"
        )
    if "no module named pip" in low:
        return head + f"The connector's environment has no pip ({who}). {get_python(platform)}"
    if "importerror" in low or "modulenotfounderror" in low or "does not load" in low:
        return (
            head
            + f"lupa was installed but does not load in {who}:\n    {tail_lines(output, 2)}\n{get_python(platform)}"
        )
    return head + f"pip said (in {who}):\n    {tail_lines(output)}\n{get_python(platform)}"


def _run(run, cmd, timeout):
    try:
        r = run(cmd, capture_output=True, text=True, timeout=timeout, encoding="utf-8", errors="replace")
        return r.returncode, (r.stdout or "") + (r.stderr or "")
    except (OSError, subprocess.SubprocessError) as e:
        return 1, f"{type(e).__name__}: {e}"


def ensure_venv(base: str, venv: Path = VENV, run=subprocess.run, out=print, dry_run=False, platform=None):
    """The environment, made (or made again when broken or too old). Returns (its Python, its probe or None on a
    dry run that would make it). Raises InstallError with the reason and the fix."""
    py = venv_python(venv, platform)
    info = probe(py, run) if py.exists() else None
    if info and python_ok(info["version"]):
        out(f"Connector environment: {venv} ({describe_python(info)})")
        return py, info
    what = "made again (it was broken or too old)" if venv.exists() else "made"
    if dry_run:
        out(f"Connector environment: would be {what}: {venv}")
        return py, None
    out(f"Connector environment: {what}: {venv} ...")
    code, output = _run(run, [base, "-m", "venv", *(["--clear"] if venv.exists() else []), str(venv)], 300)
    info = probe(py, run) if code == 0 else None
    if code != 0 or not info:
        raise InstallError(venv_failure_message(this_python_info(), output, platform))
    if not python_ok(info["version"]):
        raise InstallError(
            f"The connector's environment runs {describe_python(info)}; it needs 3.11 or newer. Nothing was set "
            f"up. {get_python(platform)}"
        )
    return py, info


def ensure_lupa(py: Path, info: dict | None, run=subprocess.run, out=print, dry_run=False, platform=None) -> dict:
    """lupa in the environment, installed when missing (a ready-made package only: nothing is compiled). Returns
    the environment's probe. Raises InstallError (the reason and the fix) when lupa cannot be installed or does not
    load."""
    if info and info.get("lupa"):
        out(f"lupa: {info['lupa']} (loads)")
        return info
    if dry_run:
        out(f"lupa: would be installed with pip into {py}")
        return info or {}
    out("lupa: installing with pip ...")
    cmd = [str(py), "-m", "pip", "install", "--disable-pip-version-check", "--only-binary", "lupa", LUPA_REQ]
    code, output = _run(run, cmd, 600)
    if code != 0:
        raise InstallError(lupa_failure_message(info, output, platform))
    after = probe(py, run)
    if not after or not after.get("lupa"):
        why = (after or {}).get("lupa_error") or "lupa does not load"
        raise InstallError(lupa_failure_message(after or info, "ImportError: " + why, platform))
    out(f"lupa: {after['lupa']} installed (loads)")
    return after


def remove_venv(venv: Path = VENV, dry_run=False) -> str:
    """Remove the environment (only a folder that is a virtual environment). Returns 'removed' or 'absent'."""
    if not (venv / "pyvenv.cfg").is_file():
        return "absent"
    if not dry_run:
        shutil.rmtree(venv)
    return "removed"


# ---------------------------------------------------------------- checks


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


def _mirror():
    if str(HERE) not in sys.path:
        sys.path.insert(0, str(HERE))
    import mirror

    return mirror


def mod_report(env=None, platform=None, home=None) -> list[tuple[str, str | None]]:
    """The Workshop mod files the connector reads the game's code from: [(line, the fix or None)]."""
    mirror = _mirror()
    platform = sys.platform if platform is None else platform
    want = mirror.mirror_protocol()
    files = mirror.mod_file_candidates(env, platform, home)
    if not files:
        dirs = [d / "Workshop" for d in mirror.tts_mods_dirs(env, platform, home)]
        where = ", ".join(str(d) for d in dirs if d.is_dir()) or str(dirs[0])
        return [
            (
                f"Workshop mod: not found (looked in {where})",
                "subscribe to Malediction + Rules Engine on the Steam Workshop and load it once in Tabletop "
                f"Simulator; if the game keeps its mods elsewhere, run  {rerun(platform)} --mod-file "
                "<the mod's .json file>",
            )
        ]
    out: list[tuple[str, str | None]] = []
    for p in files:
        try:
            mc = mirror.read_mod_code(p)
        except Exception as e:
            out.append((f"Workshop mod: {p}: cannot be read ({type(e).__name__})", "load the mod in the game again"))
            continue
        if not mc.code:
            out.append((f"Workshop mod: {p}: no rules engine in it (the official mod alone)", None))
            continue
        src, why = mirror.mod_source(mc)
        proto = "none (built before the protocol existed)" if mc.protocol is None else str(mc.protocol)
        line = f"Workshop mod: {p}\n    code {mc.code}, mirror protocol {proto} (this connector: {want})"
        if src is not None:
            same = ", the same code as this folder" if src.exact else ""
            out.append((f"{line}{same}: the connector can play it", None))
        elif why == "mod_newer":
            out.append((f"{line}: the mod is NEWER than this folder", f"git pull, then run  {rerun(platform)}"))
        else:
            out.append(
                (
                    f"{line}: the mod is OLDER than this folder",
                    "restart Tabletop Simulator so Steam updates the mod, and load it again (if no update comes, "
                    "this folder is ahead of the published mod: wait for its update)",
                )
            )
    return out


# ---------------------------------------------------------------- the three commands

NEXT_STEPS = """
Next:
  1. Quit the Claude app completely and start it again (it reads its config at start).
  2. In Tabletop Simulator: load Malediction + Rules Engine, switch "Rules engine" on and click "Hard".
  3. In a new chat, ask Claude to play Malediction with you in Tabletop Simulator.
  4. Claude shows a 6-digit pairing code. Type it into the mod's pairing panel, pick the seekers and start.
After a `git pull` or a Workshop update of the mod, run this installer again.
"""


def targets(args) -> list[Path]:
    if args.config:
        return [Path(args.config)]
    return find_desktop_configs(desktop_config_candidates())


def cmd_check(args, out=print, run=subprocess.run, venv: Path = VENV, mods=None) -> int:
    """Each part: what it is, and a `fix:` line under anything wrong. Returns 0 when everything is right."""
    problems = 0

    def item(line: str, fix: str | None = None) -> None:
        nonlocal problems
        out(line)
        if fix:
            problems += 1
            out(f"    fix: {fix}")

    item(
        f"Installer's Python: {describe_python(this_python_info())} at {sys.executable}",
        None if python_ok() else get_python(),
    )
    py = venv_python(venv)
    info = probe(py, run) if py.exists() else None
    if info is None:
        item(f"Connector environment: missing or broken ({venv})", f"run  {rerun()}")
    else:
        item(f"Connector environment: {venv} ({describe_python(info)})")
        if info.get("lupa"):
            item(f"lupa: {info['lupa']}, loads in the connector's environment")
        else:
            item(
                f"lupa: NOT usable in the connector's environment ({info.get('lupa_error') or 'not installed'})",
                f"run  {rerun()}  (it installs lupa, or says why it cannot)",
            )
        ok, detail = server_starts(str(py), SERVER)
        item(
            "Connector: " + (f"starts ({detail})" if ok else f"DOES NOT START: {detail}"),
            None if ok else f"run  {rerun()}",
        )
    want = str(py)
    if not args.no_desktop:
        found = targets(args)
        if not found:
            item("Claude desktop app: no config folder found on this computer")
        for path in found:
            try:
                line, fix = describe_entry(path, want)
                item(f"Claude desktop app: {path}\n    {line}", fix)
            except InstallError as e:
                item(f"Claude desktop app: {e}", "fix the file as the message says")
    if not args.no_code:
        if claude_code_path():
            code, text = run_claude(["mcp", "get", NAME], timeout=30)
            if code != 0:
                item("Claude Code: no entry", f"run  {rerun()}")
            elif str(SERVER) not in text or want not in text:
                item("Claude Code: entry present, but not this folder's connector environment", f"run  {rerun()}")
            else:
                item("Claude Code: entry present")
        else:
            item("Claude Code: not installed (fine if you use the desktop app)")
    try:
        for line, fix in mod_report() if mods is None else mods:
            item(line, fix)
    except Exception as e:
        item(f"Workshop mod: could not be checked ({type(e).__name__}: {e})")
    out("Everything is set up." if problems == 0 else f"{problems} thing(s) to fix: see the fix lines above.")
    return 0 if problems == 0 else 1


def cmd_install(args, out=print, run=subprocess.run, venv: Path = VENV) -> int:
    if not python_ok():
        raise InstallError(
            f"This is {describe_python(this_python_info())}; the connector needs 3.11 or newer. {get_python()}"
        )
    if not SERVER.is_file():
        raise InstallError(f"{SERVER} is missing. Run this from a complete copy of the repository.")
    desktop = [] if args.no_desktop else targets(args)
    code_ok = not args.no_code and claude_code_path() is not None
    if not desktop and not code_ok:
        raise InstallError(
            "Neither the Claude desktop app nor Claude Code was found. Install the Claude desktop app, start it "
            f"once, then run this again:  {rerun()}"
        )
    # the environment and lupa first: nothing is registered unless both are there
    py, info = ensure_venv(sys.executable, venv, run=run, out=out, dry_run=args.dry_run)
    ensure_lupa(py, info, run=run, out=out, dry_run=args.dry_run)
    python = str(py)
    mod_file = os.path.abspath(args.mod_file) if args.mod_file else None
    for path in desktop:
        out(f"Claude desktop app: {set_entry(path, python, SERVER, dry_run=args.dry_run, mod_file=mod_file)}  {path}")
    if not args.no_desktop and not desktop:
        out("Claude desktop app: not found on this computer (install it and start it once to use it)")
    if code_ok:
        add = claude_code_add_command(python, SERVER, mod_file)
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
    if args.dry_run:
        out("Dry run: nothing was written.")
        return 0
    ok, detail = server_starts(python, SERVER)
    out("Connector: " + (f"starts ({detail})" if ok else f"DOES NOT START: {detail}"))
    if not ok:
        raise InstallError(f"The connector does not start with {python} ({detail}). Run  {rerun()} --check")
    try:
        for line, fix in mod_report():
            out(line)
            if fix:
                out(f"    fix: {fix}")
    except Exception as e:
        out(f"Workshop mod: could not be checked ({type(e).__name__})")
    out(NEXT_STEPS)
    return 0


def cmd_uninstall(args, out=print, venv: Path = VENV) -> int:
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
    out(f"Connector environment: {remove_venv(venv, dry_run=args.dry_run)}  {venv}")
    out(
        "Restart the Claude app for the change to take effect." if not args.dry_run else "Dry run: nothing was written."
    )
    return 0


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="Set up the Claude connector (the Hard opponent).")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="show what is set up, with a fix for anything wrong")
    mode.add_argument("--uninstall", action="store_true", help="remove the connector and its environment")
    parser.add_argument("--with-lupa", action="store_true", help=argparse.SUPPRESS)  # lupa is always installed now
    parser.add_argument("--mod-file", help="the mod or save file the game runs, if the connector cannot find it")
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
        print(f"\nThe connector is NOT set up.\n{e}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
