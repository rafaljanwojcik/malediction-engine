# CLAUDE.md

Guidance for Claude Code (claude.ai/code) and other coding agents working in this repository. Humans: start with
`README.md` and `CONTRIBUTING.md`; this file repeats their rules in the form an agent needs.

## What this is

A fanmade rules engine, bots and a Claude connector for the Malediction mod on Tabletop Simulator (TTS).

- `lua/`: the engine, the bots (`bot.lua`) and the mod-side half of the connector (`agent_*.lua`).
- `spec/`: busted specs; the TTS API is mocked in `spec/tts_mock.lua`.
- `mod_extracts/`: the official mod's own scripts and UI, unchanged. Never edit, format or lint them.
- `scripts/`: build, the bridge to a running game, headless bot matches, the play console, the connector
  (`scripts/agent_bridge/`).
- `docs/`: `docs/index.md` is the table of contents. Read `docs/architecture/game_sequence.md` and
  `docs/dev/driving_the_game.md` before driving a live game.

## Constraints of the platform

- **Lua 5.2 in a sandbox (MoonSharp):** no `require`, no file I/O, no `os`. Modules are global tables;
  `scripts/build_lua.py` joins the files of `lua/_build_order.txt` into one script.
- **MoonSharp is not PUC Lua.** Known differences that specs cannot see: `table.remove(t, 1)` on an empty table
  throws; a bare `local x` inside a loop can hold a stale value (write `local x = nil`); a call that returns nothing
  is "void" (capture with `{f()}`); `table.unpack` with `type()` misbehaves (use varargs).
- **TTS objects die.** Cache GUIDs, not object handles; only `isDestroyed()` and `getGUID()` are safe on a dead handle.
- **The author's Global script ships unchanged beside the engine.** With the rules engine off, the official mod's
  code runs untouched.

## Open work and decisions

- Read `docs/TODO.md` first: it is the one list of open work, carry-overs and open questions, with the current
  state on top. Every pull request updates it: remove what it finished, add what it left undone or found.
- Read `docs/decisions.md` before changing a rule or a design choice: it holds rulings and deliberate choices
  whose reason is not visible in the code.
- Level names: menu Easy and Normal are scripted Lua bots (Normal runs code key `hard`); menu Hard is the chat agent
  through the connector (Claude today). Never call the code-key `hard` bot "Hard" in text a reader takes as current
  (glossary in `docs/TODO.md`).
- Keep docs slim: no session diary. What a later reader needs goes into TODO, decisions, or the page it belongs to.

## Workflow

1. For anything multi-step or cross-module, plan first and agree the plan with the person you work for.
2. New behaviour is spec-first: write the failing spec, watch it fail, then implement.
3. A change to what a player sees or does is not done until the in-game wiring exists (button, prompt, HUD) and
   you have driven it in a live game. Engine code with green specs alone is half a feature.
4. Update the docs that describe what you changed, and `docs/index.md` when you add, move or remove a page.

## Checks, in this order

```bash
stylua lua/ spec/
luacheck lua/ spec/ scripts/bot_match scripts/play_console scripts/agent_bridge
python scripts/busted_parallel.py
python scripts/busted_parallel.py --shuffle
python scripts/build_lua.py --build-dir
uvx ruff@0.7.0 check scripts
uvx ruff@0.7.0 format --check scripts
```

- Run the formatter after editing Lua: some editing tools write CRLF.
- When engine code uses a TTS API function that `.luacheckrc` does not know, add it there; do not suppress the warning.
- A single `busted` process is the reference when a result looks order-dependent.

### Mutation checks

When you claim a fix has regression cover, prove it by reverting the fix in a **full copy** of the tree (`lua/`,
`spec/`, `.busted`, `mod_extracts/`, `scripts/`) and watching a spec go red. Do not use `busted --lpath` for this:
specs that `require("lua.X")` never see the sandbox, so a reverted fix reads green. Confirm the copy reproduces the
green baseline before mutating, and check what your mutation actually changed.

## Testing in a live game

```bash
python scripts/tts_test_bridge.py check_connection
python scripts/build_lua.py --build-dir
python scripts/tts_test_bridge.py push --script build/global.lua
python scripts/tts_test_bridge.py run_test all --timeout 600
python scripts/tts_test_bridge.py exec "<lua>"
powershell -ExecutionPolicy Bypass -File scripts/screenshot_tts.ps1 -Scale 0.5 -Out board.png
```

- **Start a game the way a player does.** Game mode, seekers, the Decks screen, start: each step places objects no
  later step will. Never call `Setup.commit_start_game()` directly; it produces a state no player can reach, and
  every symptom of that state then looks like an engine defect.

  ```lua
  EngineMode.set_enabled(true)
  setupVeteran(Player.getPlayers()[1], "", "startPrecon")   -- Clash (Standard Duel)
  onSeekerRed_sigrith(); onSeekerBlue_thundersteps(); onConfirmSeekers()   -- opens the Decks screen
  onConfirmDecks()   -- every human half Ready on its current pick (box decks unless an icon was clicked)
  -- in a later exec, once State.pending_decision.type == "setup_ready" and DecksUI.stage == "start":
  onDecksStart()     -- the big START THE GAME button (State.resolve_decision() also works)
  ```

  With the engine on, `onConfirmSeekers()` unpacks nothing: the unpack, the pile labels and the HUD's values start
  at the Decks screen's confirm (`Setup.confirm_decks`), and the HUD itself shows only at Start. A poll for
  `setup_ready` without `onConfirmDecks()` (or the halves' READY buttons) never ends. Lessons, the tutorial and
  a seat on `none` keep the old path (no Decks screen). Details: `docs/dev/driving_the_game.md` Step 0.

- **Drive the real sequence to the phase you need; seed only the thing under test.** A test that builds its own
  starting state cannot validate how that state is normally produced.
- **Buttons are global functions.** Fire the same global the button calls (`onDecisionBtn1`, `onUnitTargetClick`,
  `onObjectDrop`, ...).
- **Check both state and screen.** Read live state out of the VM, and take a screenshot of what the player sees.
  They fail differently. Before reporting something you see as a bug, ask how a player would have reached that state.
- A backgrounded TTS throttles script execution: raise its window before each exec.
- `UI.getAttribute` reads the XML-declared value, not the runtime one, and `setAttribute` is asynchronous.

## Rules

Authority, highest first: card text, then the official rulebook and FAQ in `docs/reference/`, then rulings recorded
in the docs. Do not state or change a rule without reading the text. When the text is silent, keep the standing
behaviour and ask.

## Hidden information

Nothing a seat reads may contain the opponent's hand, the deck order, a face-down bid or a secret choice. This
covers prompts, logs, and everything the connector sends to an AI opponent. The connector's text for the AI states
facts only: nothing false, stale or internal.

## Code style

- `local` by default. Globals only for TTS callbacks and the engine's module tables, whitelisted in `.luacheckrc`.
- Four-space indents, double quotes, no semicolons (StyLua). No pipe-lambda syntax.
- LuaLS annotations (`---@param`, `---@return`) on public functions.
- Never commit code that fails luacheck or the specs.

## Git

- Small commits with the measured results in the message.
- Do not commit saves, mod files, cached assets, media or API keys.
