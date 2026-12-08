# Contributing

Thanks for looking. This is a fan project built in spare time; small, focused pull requests are the easiest to take.

## What you need

- Python 3.11 or newer.
- Lua 5.4 with [busted](https://lunarmodules.github.io/busted/) and
  [luacheck](https://github.com/lunarmodules/luacheck) (both through LuaRocks).
- [StyLua](https://github.com/JohnnyMorganz/StyLua).
- For live testing only: Tabletop Simulator and the mod.

The build, the tests and the bot matches need no Python packages. The connector needs `lupa` (players get it from
`scripts/agent_bridge/install.py`, which makes its own environment, `.connector-venv`); its tests that run the
mirror are skipped without it. Optional groups in `pyproject.toml`:

| Group | For |
|---|---|
| `connector` | `lupa`: required by the connector; it builds the AI's view of the board outside the game, so the game does not freeze while the AI thinks |
| `editors` | the card editor and the terrain region editor (Streamlit) |
| `cards` | rebuilding the card ID map from card images |

Install one with `uv sync --extra connector` (or `pip install lupa`).

## The engine runs inside Tabletop Simulator

That shapes the code, so it is worth knowing before you read it:

- **Lua 5.2, sandboxed** (MoonSharp): no `require`, no file I/O, no `os`. Every module is a global table, and
  `scripts/build_lua.py` joins the files listed in `lua/_build_order.txt` into one script.
- **The official mod's own Global script is shipped unchanged beside the engine** (`mod_extracts/global_script.lua`).
  With the rules engine switched off, the author's code runs untouched. Do not edit anything under `mod_extracts/`.
- **The tests run outside the game** against a mock of the Tabletop Simulator API (`spec/tts_mock.lua`). The mock is
  good but it is not the game: a change to anything a player sees also needs a look in a live game.

`docs/index.md` is the table of contents. Good first reads: `docs/architecture/game_sequence.md` (the order of a
game and which prompt is raised when), `docs/architecture/engine_contracts.md`, `docs/reference/game_rules.md`.

## Checks a change must pass

Run them from the repo root, in this order:

```bash
stylua lua/ spec/
luacheck lua/ spec/ scripts/bot_match scripts/play_console scripts/agent_bridge
python scripts/busted_parallel.py
python scripts/busted_parallel.py --shuffle
python scripts/build_lua.py --build-dir
uvx ruff@0.7.0 check scripts
uvx ruff@0.7.0 format --check scripts
python scripts/unittest_parallel.py
```

`busted_parallel.py` splits the suite across your cores (about six minutes on four). A shuffled pass prints its seed;
`--seed N` replays it. Plain `busted` in one process is the reference when a result looks order-dependent.

`unittest_parallel.py` does the same for the connector's tests (`scripts/agent_bridge/tests`), about 22 minutes on
four cores against about 55 in one process. The unit of work is a test class, so a class that plays a whole console
game runs its `setUpClass` once, as under `unittest discover`. It balances the workers by the class timings of your
last run (`scripts/cache/unittest_timings.json`, untracked, written after every run), prints the failure blocks of any
worker that failed, exits non-zero, and checks that every discovered test ran. `python scripts/unittest_parallel.py
test_r12 test_console.TestConsole` runs only those modules or classes; `--fast` skips the thirteen classes that play
seeded console games (nearly all of the suite's time; they still run on every pull request) and `--slow` runs only
those; `--list` shows the split. `python -m unittest discover -s scripts/agent_bridge/tests -p "test_*.py"` in one
process stays the reference.

`pre-commit install` runs the formatter and the linters on every commit.

### On GitHub

GitHub runs the same checks on every pull request, except the in-game suite, which needs the game itself. The busted
suite runs as eight parallel jobs (the plain and the shuffled pass, four slices each: `lua plain i/4`, `lua shuffled
i/4`), the connector's tests as four (`python shard i/4`), plus a lint job per language. The required checks are `lua`
and `python`: small jobs that pass only when every job of their suite passed. A pull request that changes only prose (`docs/` outside `docs/reference/`, the top-level `*.md`, `LICENSE`, `NOTICE`) skips both
suites, and one that changes only the connector's Python skips the Lua suite (`scripts/ci_changes.py` decides; it runs
everything when unsure). Every job computes the same slices from the committed `scripts/test_timings.json`; a failing
slice replays locally with the same option, for example `python scripts/busted_parallel.py --shard 2/4 --shuffle
--seed 123` (the seed is in the job's log) or `python scripts/unittest_parallel.py --shard 3/4`. The timings file only
balances the slices; after adding slow tests, refresh it with `python scripts/busted_parallel.py --record-timings`,
`python scripts/busted_parallel.py --save-ci-timings`, a full `python scripts/unittest_parallel.py` and
`python scripts/unittest_parallel.py --save-ci-timings`.

## Testing in a live game

1. Start Tabletop Simulator and load the mod.
2. `python scripts/build_lua.py --build-dir` writes `build/global.lua` and `build/global.xml`.
3. `python scripts/tts_test_bridge.py push --script build/global.lua` reloads the game with your build.
4. `python scripts/tts_test_bridge.py run_test all --timeout 600` runs the in-game suite;
   `python scripts/tts_test_bridge.py exec "<lua>"` runs a snippet and prints its result.

Start a game the way a player does (game mode, seekers, confirm, start): the steps place objects no later step will.
`docs/dev/driving_the_game.md` has the programmatic driver for each step and the traps.

Adding a card, a skill or a Seeker deck: `docs/dev/adding_cards.md` lists what must be touched and which specs
guard it. Its section "The live check of a card" is the default way to check one in the
game: a short set-up scenario on top of a real game, not a whole game by hand.

A few maintainer tools read the game's own files and expect this checkout to sit inside Tabletop Simulator's data
folder (`Documents/My Games/Tabletop Simulator`): `gen_card_spawn_db.py`, `build_card_id_map.py`,
`extract_terrain_textures.py`, `extract_card_samples.py`, `catalog_objects.py`, `sync_save_xmlui.py`. You do not
need them for ordinary changes. The mod patchers (`fix_*.py`, `disable_standee_hp_clicks.py`) and
`make_release.py` take the mod file as an argument; `docs/dev/mod_patches.md` is the runbook for a new version of
the official mod.

## The connector's mirror protocol

The connector runs the engine modules of the player's installed mod (split out of its Global script) on its own
`scripts/agent_bridge/mirror_host.lua` and `spec/tts_mock.lua`. Both sides name `MIRROR_PROTOCOL`
(`scripts/build_lua.py`, written into every build next to `AgentSnapshot.CODE`); a connector refuses a mod with
another protocol. Bump it when a change to the host, the mock or the snapshot format means an older mod can no longer
be mirrored by the new host, or the reverse. `scripts/agent_bridge/tests/test_mod_source.py` pins the host's hash
to the protocol, so a change to the host asks for that decision.

## Rules questions

The order of authority is: card text, then the official rulebook and FAQ (`docs/reference/`), then rulings recorded
in the docs. When the text is silent, keep the standing behaviour and open an issue rather than deciding it in code.

## Code style

- `local` by default; globals only for Tabletop Simulator callbacks and the engine's module tables (whitelisted in
  `.luacheckrc`).
- Four-space indents, double quotes, no semicolons (StyLua enforces it). No pipe-lambda syntax.
- Type annotations (`---@param`, `---@return`) on public functions.
- New behaviour comes with a spec that failed before the change.

## Hidden information

Nothing a seat reads may contain the opponent's hand, the deck order, a face-down bid or a secret choice. That holds
for prompts, logs, and everything the connector sends to an AI opponent.

## Licence

By contributing you agree that your contribution is licensed under the GPL-3.0, like the rest of the code (see
`LICENSE` and `NOTICE`).
