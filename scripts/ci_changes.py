"""Which test suites a change needs (the `changes` job of .github/workflows/ci.yml).

    python scripts/ci_changes.py BASE HEAD     # the files changed between BASE's merge base and HEAD
    python scripts/ci_changes.py --files a b   # these files

Prints `lua=true|false` and `python=true|false`, and appends them to $GITHUB_OUTPUT when it is set.

Conservative by design: anything not on the lists below runs both suites, and so does any error.
- Prose only (docs/ outside docs/reference/, the root's *.md, LICENSE, NOTICE): neither suite. The connector reads
  docs/reference/game_rules.md, so docs/reference/ counts as code.
- The connector's Python only (*.py under scripts/agent_bridge/, and its tests' non-Lua files): the Python suite.
  The Lua specs load the connector's .lua files and DECKS.md, so those count as engine code.
- Everything else (lua/, spec/, any other script, the workflow, a fixture, ...): both suites.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys

ROOT_PROSE = {"LICENSE", "NOTICE"}


def is_prose(path: str) -> bool:
    if path.startswith("docs/"):
        return not path.startswith("docs/reference/")
    return "/" not in path and (path.endswith(".md") or path in ROOT_PROSE)


def is_connector_python(path: str) -> bool:
    if not path.startswith("scripts/agent_bridge/") or path.endswith(".lua"):
        return False
    return path.endswith(".py") or path.startswith("scripts/agent_bridge/tests/")


def decide(files: list[str]) -> dict[str, bool]:
    if not files:  # nothing to compare against (or a failed diff): run everything
        return {"lua": True, "python": True}
    code = [f for f in files if not is_prose(f)]
    engine = [f for f in code if not is_connector_python(f)]
    return {"lua": bool(engine), "python": bool(code)}


def changed(base: str, head: str) -> list[str]:
    out = subprocess.run(
        ["git", "diff", "--name-only", "--no-renames", f"{base}...{head}"],
        capture_output=True,
        text=True,
        check=True,
    )
    return [line.strip() for line in out.stdout.splitlines() if line.strip()]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("refs", nargs="*", help="BASE HEAD")
    ap.add_argument("--files", nargs="*", default=None, help="the changed files, instead of BASE HEAD")
    args = ap.parse_args()

    files: list[str] = []
    if args.files is not None:
        files = args.files
    elif len(args.refs) == 2 and all(args.refs):
        try:
            files = changed(*args.refs)
        except (OSError, subprocess.CalledProcessError) as e:
            print(f"git diff failed ({e}): running every suite")
    for f in files:
        print(f"changed: {f}")
    result = decide(files)
    lines = [f"{k}={'true' if v else 'false'}" for k, v in result.items()]
    print("\n".join(lines))
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as fh:
            fh.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
