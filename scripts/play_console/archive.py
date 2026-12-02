"""archive.py SRC DEST: keep a play-test directory's records.

Copies NOTES.md, the decision records (decisions.jsonl) and the command files (cmd/) of every game under SRC to DEST,
keeping the layout. The outputs (out/) are left behind: they can be rebuilt by replaying cmd/ against the same tree.
"""

import shutil
import sys
from pathlib import Path

KEEP_NAMES = {"NOTES.md", "decisions.jsonl"}


def main() -> None:
    src, dest = Path(sys.argv[1]), Path(sys.argv[2])
    n = 0
    for p in src.rglob("*"):
        if not p.is_file():
            continue
        rel = p.relative_to(src)
        if p.name in KEEP_NAMES or p.name.startswith("raw_") or "cmd" in rel.parts[:-1]:
            out = dest / rel
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(p, out)
            n += 1
    print(f"{n} files -> {dest}")


if __name__ == "__main__":
    main()
