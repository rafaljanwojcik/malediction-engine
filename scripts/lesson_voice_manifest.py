"""The Lessons' narration manifest (S251).

    python scripts/lesson_voice_manifest.py
    python scripts/lesson_voice_manifest.py --out some/where.json

Loads the lesson runner and its chapters headlessly (scripts/lesson_voice_export.lua,
with the same plain Lua busted runs on) and writes scripts/cache/lesson_voice_manifest.json:
a list of {key, chapter, step, beat, text}, one row per clip. `text` is what the clip
says: a step's `say` beside its caption in lua/lessons/*.lua (else its title and
caption), a watched beat's `say`, and the lesson's own lines (watch, your turn, the
answers it gives for the player). Make one <key>.mp3 per row, host them, and set
Lesson.AUDIO_BASE in lua/lesson.lua to the folder's URL.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
EXPORTER = ROOT / "scripts" / "lesson_voice_export.lua"
DEFAULT_OUT = ROOT / "scripts" / "cache" / "lesson_voice_manifest.json"


def find_lua() -> str:
    """LESSON_VOICE_LUA, else the first of lua, lua5.4 .. lua5.1 on PATH."""
    env = os.environ.get("LESSON_VOICE_LUA")
    if env:
        return env
    for name in ("lua", "lua5.4", "lua5.3", "lua5.2", "lua5.1"):
        hit = shutil.which(name)
        if hit:
            return hit
    raise SystemExit("no Lua interpreter on PATH (tried lua, lua5.4 .. lua5.1); set LESSON_VOICE_LUA")


def _int_or_none(s: str) -> int | None:
    return int(s) if s != "" else None


def export_rows(lua: str) -> list[dict]:
    out = subprocess.run(
        [lua, str(EXPORTER)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if out.returncode != 0:
        raise SystemExit(f"the exporter failed ({out.returncode}):\n{out.stderr}")
    rows = []
    for line in out.stdout.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t", 4)
        if len(parts) != 5:
            raise SystemExit(f"bad exporter line: {line!r}")
        key, chapter, step, beat, text = parts
        rows.append(
            {
                "key": key,
                "chapter": _int_or_none(chapter),
                "step": step or None,
                "beat": _int_or_none(beat),
                "text": text,
            }
        )
    return rows


def check(rows: list[dict]) -> None:
    seen = set()
    for r in rows:
        if r["key"] in seen:
            raise SystemExit(f"duplicate voice key: {r['key']}")
        seen.add(r["key"])
        if not r["text"].strip():
            raise SystemExit(f"empty narration: {r['key']}")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT, help="where to write the manifest")
    args = ap.parse_args(argv)
    rows = export_rows(find_lua())
    check(rows)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(rows, f, indent=2, ensure_ascii=False)
        f.write("\n")
    words = sum(len(r["text"].split()) for r in rows)
    print(f"{len(rows)} lines, {words} words -> {args.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
