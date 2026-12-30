# The Claude connector (experimental)

Lets an AI model play one seat of a Malediction game through its own chat window: the Hard opponent in the mod.

It is unofficial, it is not an Anthropic product, and it is the youngest part of this project. Expect rough edges.

## How it fits together

```
Claude app  <-- MCP (stdio) -->  mcp_server.py  <-- 127.0.0.1:8766 -->  the mod in Tabletop Simulator
```

- `mcp_server.py` is a small local program the Claude app starts. It needs the Python standard library and lupa
  (a Lua runtime for Python), which runs the game's own rules code outside Tabletop Simulator so the game does not
  freeze while the AI thinks.
- The mod connects to it on your own machine. Nothing leaves your computer except what your chat app sends to its
  model, which is the text of the game as that seat sees it.
- The AI sees only what a player in its seat could see: never your hand, the deck order, a face-down bid or a
  secret choice.

## Single-file install (Claude Desktop extension)

For the Claude desktop app on Windows or macOS, without a terminal, Python or git:

1. Download `malediction.mcpb` from the [releases page](https://github.com/rafaljanwojcik/malediction-engine/releases);
   on Windows also download `Install-on-Windows.cmd` into the same folder.
2. Open it with the Claude app:
   - **macOS:** double-click `malediction.mcpb` (tested by the owner, 2026-12-06).
   - **Windows:** double-click `Install-on-Windows.cmd` (Windows may ask whether to run it). A double-click on the
     `.mcpb` does nothing there, because the Windows app registers no file type; the helper hands the file to the
     app. By hand: Win+R, `claude-desktop.exe "%USERPROFILE%\Downloads\malediction.mcpb"` (tested by the owner,
     2026-12-07).
3. Click **Install** on the screen the app shows. The first install fetches what the connector needs (lupa, and a
   Python when the computer has none that fits), so it needs the internet and may take a minute or two.
4. Quit the Claude app completely and start it again, then play as below.

You do not have to reinstall after every update of the Workshop mod: the connector reads the game's code from the
mod on your computer. Reinstall when the game says the connector is out of date (the pairing is refused and Claude
tells you), by installing the newest `malediction.mcpb` the same way; it replaces the old one. A newer file may also
play a little better, because Claude's notes on the cards come with it.
If Tabletop Simulator keeps its mods outside its usual folders, choose the mod's `.json` file under the extension's
**Mod file** setting.

The extension is the same connector as the one below: it runs on your computer, reads the game's code from the
Workshop mod and needs lupa. It is a "uv" extension (Claude Desktop sets up its Python with its own copy of uv).
Developers build it with `python scripts/build_mcpb.py` (writes `dist/malediction.mcpb`; `--validate` runs the
official `mcpb validate` too); its manifest and Python project are in `packaging/mcpb/`.

## Setup from the repository

You need:

- **Python 3.11 or newer, 64-bit** ([python.org](https://www.python.org/downloads/); 3.12 is a safe choice). On a
  Mac the command is `python3`, and the `python3` that comes with macOS may be too old: install one from python.org
  (or Homebrew). On Windows the command is `python`.
- **git**, and a copy of this repository made with it (first time only):

  ```
  git clone https://github.com/rafaljanwojcik/malediction-engine.git
  ```

Then, in a terminal opened in the repository's folder:

```
git pull
python3 scripts/agent_bridge/install.py
```

(`python` instead of `python3` on Windows.) Then quit the Claude app completely and start it again.

**Or let Claude Code set it up.** Paste this into the Code tab of the Claude desktop app, or into Claude Code in a
terminal:

> Set up the Malediction connector from https://github.com/rafaljanwojcik/malediction-engine (clone it if needed,
> run scripts/agent_bridge/install.py, fix any problem it reports), then tell me to restart the Claude app.

**Do this again when the game says the connector is out of date** (`git pull`, the installer, restart the Claude
app): the connector reads the game's code from the mod on your computer, so most mod updates need nothing from you.

What the installer does:

1. Makes the connector its own Python environment in the repository folder (`.connector-venv`). Nothing is
   installed into your system's Python, so a Python from Homebrew, uv or your Linux distribution works too.
2. Installs **lupa** into it. lupa is **required**: it lets the connector run its own copy of the game's rules, so
   Tabletop Simulator does not freeze while the AI takes its turn. If lupa cannot be installed (no ready-made
   package for your Python, no internet), the installer stops, sets up nothing, and says why and what to do
   (usually: install Python 3.12 from python.org and run the installer with it).
3. Registers the connector with the Claude desktop app, and with Claude Code when that is installed: one entry
   named `malediction` in `claude_desktop_config.json`. Every other entry is kept, and the file as it was is saved
   beside it as `claude_desktop_config.json.before-malediction`.

Running it again is safe: it only changes what is missing or out of date.

- `python3 scripts/agent_bridge/install.py --check` shows each part (the environment, lupa, the registration, the
  Workshop mod it found and whether its version matches), with a `fix:` line under anything wrong. It changes
  nothing.
- `python3 scripts/agent_bridge/install.py --uninstall` removes the registration and the environment.
- `--mod-file PATH` names the mod file when Tabletop Simulator keeps its mods somewhere the connector does not look
  (it looks in `Documents/My Games/Tabletop Simulator/Mods` on Windows, `~/Library/Tabletop Simulator/Mods` on a
  Mac, `~/.local/share/Tabletop Simulator/Mods` on Linux, and the Steam install folder).

If you move or delete the repository folder later, run the installer again from the new place (or `--uninstall`).

### When the connector cannot play

The connector refuses a game it cannot run its own copy of, rather than let Tabletop Simulator freeze on every AI
turn. The pairing panel in the game says so, and Claude tells you why and what to do. The usual fixes:

- *the mod is newer than the connector's copy of the repository*: `git pull`, run the installer, restart the Claude
  app;
- *the connector's copy is newer than the mod*: restart Tabletop Simulator so Steam updates the mod, load it again
  and start a new game;
- *lupa is missing*: run the installer again (it says what stops it).

<details>
<summary>Doing it by hand</summary>

Make a virtual environment, install lupa into it, and register that environment's Python:

```
python3 -m venv .connector-venv
.connector-venv/bin/python -m pip install "lupa>=2.0"        # .connector-venv\Scripts\python.exe on Windows
claude mcp add --scope user malediction -- /path/to/repo/.connector-venv/bin/python /path/to/repo/scripts/agent_bridge/mcp_server.py
```

For the desktop app: Settings, Developer, Edit Config, and add the same command and script under `mcpServers`
as `"malediction": {"command": "...", "args": ["..."]}`. Restart the app afterwards.

</details>

## Playing

1. In Tabletop Simulator, load the mod, switch **Rules engine** on and click **Hard**.
2. In a new chat, ask Claude to play Malediction **with you in Tabletop Simulator**. (Without those words it may
   start a headless practice game against the built-in bot instead.) Say how you want it to play if you care:
   aggressive, careful, talkative, quiet.
3. Claude shows a 6-digit pairing code. Type it into the mod's pairing panel. Claude sees the pairing by itself;
   you do not have to go back to the chat.
4. Pick the seekers and start the game. You are Red; the AI plays Blue.

On the Decks screen the AI's half offers its style for the game (S407, owner's decision 2026-12-29): **Base** (wire
name `official`: the box deck, everything below off), **Strategist (Malediction Stats)** (`mstats`: the game plan, the
lookups and the community notes, playing the Seeker's first Malediction Stats list with only their guidelines, the
`*_MSTATS.*` files; `core.content_path`) or **Strategist (Male Lab pick)** (`malelab`: the same, playing the Male Lab
pick, `malelab_decks.json`, with our community advice continuously tuned on AI vs AI games). An older mod's `mstats`
gets the Malediction Stats Strategist on the same list; its `strategist` keeps the box-deck Strategist. The mod sends the choice to the connector (`POST /setup`); it replaces the `--game-plan`, `--lessons`,
`--lookups` and `--community` flags for that game, and the AI is told its tools and handbook changed. The mapping is one
table, `core.STYLES` (`docs/dev/agent_bridge.md`, "The opponent style").

A Deck Workshop test game against the counter Claude built (S409) plays it as a Strategist on that very list: Claude's
Workshop answer gives a `uses` line for every card the counter adds, and in the game the AI reads a COUNTER BRIEF in its
handbook (what the counter aims at, each added card and when to use it, what went out; suggestions only) and is
reminded of a card's line once when the card comes into its hand. An older connector plays it with the Base style.

## Other entry points

- `cli.py`: the same functions from a terminal (`serve`, `wait`, `act`, `state`, ...). `selftest_game.py` plays a
  whole headless game through it.
- `HANDBOOK.md` and `DECKS.md`: what the AI is given to read.
- `DECKS_TUNED.md`: the DECKS.md sections of eight Seekers with a block of combos and how to carry
  them out (suggestions); read instead of DECKS.md for those Seekers by default. `AGENT_BRIDGE_TUNED_GUIDES=0`,
  `serve --released-guides` or `mcp_server.py --released-guides` turns it off (`docs/dev/agent_game_plan.md`).
- `HANDBOOK_COMMUNITY.md` (and `DECKS_COMMUNITY.md`, per Seeker): advice from the Malediction Stats and Seekers of
  the Malediction community material, stacked on what the AI reads today (the tuned guide stays), for an
  evaluation: OFF by default; `AGENT_BRIDGE_COMMUNITY=general` (or `seeker`), `serve --community general|seeker` or
  `mcp_server.py --community general|seeker` turns it on; per seat `serve --two-seats --community-seat
  p1|p2|both|none --community-mode general|seeker|plan` (`docs/dev/agent_game_plan.md`, "The community advice").
  The `plan` mode (a seat's own only; not a host switch) puts the community content into the seat's game plan,
  lookups and notes instead: `COMMUNITY_PLAN.json` (a seeded starting plan and short round lines),
  `COMBOS_COMMUNITY.json` (plays after the `combos` sheet), `MATCHUPS_COMMUNITY.json` (a trailer on `threats deck`)
  and `notes_community.json` (notes beside the mined ones), checked by `community_content.py`; all suggestions
  (`docs/dev/agent_game_plan.md`, "The plan mode"). Its eval arm is `eval_pairs.py design --arm community_plan`.
- `STRATEGY.json` (written by `decks.py`): per-Seeker strategy notes (a round card, the full notes in
  `handbook <seeker>`, the per-Seeker hints): OFF by default; `AGENT_BRIDGE_STRATEGY=1`, `serve --strategy` or
  `mcp_server.py --strategy` turns them on (`--no-strategy`, the old switch, is accepted and changes nothing).
- Hints (short factual lines a reply may carry: risks and the deck's plays): `docs/dev/agent_hints.md`.
  `audit_hints.py` replays recorded games through them; `capture_fixtures.py` captures the real views their tests use.
- Lookups (`threats deck`: what the enemy's cards can still do, by effect class, from the printed card text;
  `threats <your unit>`: what could punish it this round; both in `threats.py`; `combos`: a short sheet for the Seeker
  played, in `combos.py`; a pointer line naming `threats <your unit>`): OFF by default; `AGENT_BRIDGE_LOOKUPS=1`,
  `serve --lookups` or `mcp_server.py --lookups` turns them on. The old `threats` and `combos` answers stay as they
  were either way. `docs/dev/agent_lookups.md`; `audit_hints.py --pointer` measures the pointer.
- `tests/`: `python -m unittest discover -s scripts/agent_bridge/tests -p "test_*.py"`.
- Developers only: `AGENT_BRIDGE_ALLOW_SLOW=1` lets a game start without the mirror (the mod then builds the AI's
  decisions itself, slowly), and `MALEDICTION_MOD_FILE` names the save or built `global.lua` to read the game's code
  from. A build you push with `tts_test_bridge.py` is mirrored from this folder's own code.

Design and history: `docs/dev/agent_bridge.md`. Ways a player without Python could install it (the desktop
extension above is the one built): `docs/dev/agent_distribution_options.md`.
