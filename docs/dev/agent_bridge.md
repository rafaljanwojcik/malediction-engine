# Agent bridge: a chat agent plays one seat

A chat agent (Claude desktop app or Claude Code, through MCP, on the player's own subscription) plays one seat
and talks about its moves in its own chat window. Stage 1 (this document's present tense): the headless
harness, with the play console as the game side. The TTS mod side is planned below and not built.

**Level names** (decisions.md, 2026-11-20):
- **Easy**: the scripted Lua bot, code key `easy`.
- **Normal**: the scripted Lua bot with code key `hard` (key `normal` is the old Normal, harness only).
- **Hard**: the chat agent playing through the connector (Claude today; in-game text says "the agent" where other providers may plug in later); not a Lua bot.

Sections dated before 2026-11-20 (and the S-D plan's "today's Hard") call the code-key `hard` bot "Hard"; that bot is
today's Normal. The harness opponent and the stalled-seat fallback are the scripted bot, not the Hard level.

## Layers

```
agent (chat app) --MCP stdio--> mcp_server.py --+
pilot (Bash)     --cli.py-----> cli.py serve ---+--> session.py / core.py --> GameAdapter
                                                                            |-- ConsoleAdapter (now): console.lua + bridge.lua
                                                                            '-- HttpAdapter (later): the TTS mod
```

- `scripts/agent_bridge/core.py`: the agent-facing functions (`wait_for_turn`, `act`, `state`, `rules`,
  `handbook`), plan execution, auto-answers, the compact text and its diffs. Transport-independent and
  adapter-independent (unit tests: `tests/test_core.py`, a scripted fake adapter).
- `adapter.py`: the GameAdapter interface (`start`, `decision(timeout)`, `answer(id, code | value)`, `view`,
  `stop`) and ConsoleAdapter (a console process driven by chunk files; `bridge.lua` is the game-side code it
  loads into the console).
- `mcp_server.py`: MCP over stdio, dual-era (legacy `initialize` 2024-11-05 .. 2025-11-25; modern 2026-07-28
  per-request `_meta` and `server/discover`), tools / resources / prompts. Test: `tests/test_mcp.py`.
- `cli.py`: `serve` hosts one game on 127.0.0.1; `wait`, `act`, `state`, `rules`, `handbook`, `summary`,
  `stop` are one HTTP request each. `selftest_game.py` plays a full game through it.
- `HANDBOOK.md` (the briefing) and `DECKS.md` (per-Seeker guides, `decks.py` writes it from the card data).

## Hidden information

The view holds the agent seat's public information only: the opponent's hand and deck as sizes, never a card
or the deck order; a face-down bid only once both bids are shown (the console's helpers hold it back); an
opponent's choice naming a card outside a public play is redacted in the event lines. Spec:
`spec/agent_bridge_view_spec.lua` (the opponent's hand and deck raise on any read of a card). Since the two-agent
work, an opponent's answer naming a card in its hand is redacted even when the value is a bare card-name string
(before, only a `card_name` field triggered it). Two seats: see "Two-agent games" below.

## Two-agent games (harness)

Both seats piloted, each by its own agent through its own connection; the scripted bot plays no seat. One console game
(`console.lua me=both`), `scripts/agent_bridge/two_seats.py` (`TwoSeatGame`, `SeatAdapter`), one `Session` and
`Core` per seat (`session.py two_seat_sessions`).

```
python scripts/agent_bridge/cli.py serve --two-seats --p1-seeker sigrith --p2-seeker thundersteps --seed 3 \
    [--seat-timeout 180] [--pilot1 NAME] [--pilot2 NAME] [--workdir DIR]
# pilot 1 (its own token file only)
python scripts/agent_bridge/cli.py --token-file ~/.malediction_agent_bridge/token_player1 wait
python scripts/agent_bridge/cli.py --token-file ~/.malediction_agent_bridge/token_player1 act "activate M1" "attack E2"
python scripts/agent_bridge/cli.py --token-file ~/.malediction_agent_bridge/token_player1 state
python scripts/agent_bridge/cli.py --token-file ~/.malediction_agent_bridge/token_player1 orders "retaliate always"
python scripts/agent_bridge/cli.py --token-file ~/.malediction_agent_bridge/token_player1 summary   (stop at the end)
# pilot 2: the same commands with token_player2
```

- **One port, one token per seat.** `serve --two-seats` writes `<token file>_player1` and `<token file>_player2`
  (each a fresh `secrets.token_urlsafe(32)`, user-only). The token picks the seat's `Session` (`cli.py token_seat`:
  every token compared in constant time); a body or `args` that names a `seat` is refused (400), and so is
  `start_game`. One port rather than two: one game process and one listener, and a second port would protect nothing
  a token does not (both would sit on 127.0.0.1 with the same Origin / content-type / whitelist checks).
- **Seat separation on the game side.** Every console request names its seat (`SeatAdapter` adds it; the HTTP
  layer never reads one). `bridge.lua AB.call` refuses a seat nobody pilots, and with two piloted seats a request
  without one; `AB.enter_seat` swaps in that seat's own unit codes (each seat's units are M, the other's E), its
  current decision, its event cursor and its standing orders, and `me()` is that seat for the whole request. A
  decision or answer of the other seat's is never shown or accepted (`{"status": "waiting", "who": "opponent"}`;
  "no decision of yours is pending"). The swift-window seat hook and the proactive-swift hook cover every piloted
  seat (`AB.piloted`), so the bot never casts or declines for either.
- **Event lines.** With two piloted seats `helpers.lua` writes an `[OPP]` line for every answer, tagged with the seat
  that gave it (`C.log_seat`); `AB.seat_line` drops a seat's own lines, redacts the other's hidden choices (any
  answer naming a card in the answerer's hand, outside a public play), and drops the hand-naming "Reaction prompts
  are OFF" notice. A bid card and a mulligan choice (keep or redraw) are held until the other seat has answered its
  own; meanwhile it reads a placeholder, and the opponent's hand and deck sizes as dealt. The damage log names units
  by id (`\1uid\1`), so each seat reads its own code.
- **Waiting.** `wait_for_turn` blocks on a condition (not on the console) while the other seat decides and returns
  `{"status": "waiting", "who": "opponent"}` at its timeout; an `act` returns as soon as the opponent is to decide,
  except for a reaction window one of its steps opens mid-activation: it waits for the answer and goes on after a
  decline (a cast or any other answer stops it; round 8, `core.py _through_window`).
- **Seat timeout** (`--seat-timeout S`, default off): a decision left unanswered S seconds while its seat is not
  inside a call is answered by the scripted bot's first answer for that seat (`AB.fallback`, the record's pilot
  `hard_fallback`), counted in the seat's summary (`timeouts`, `timeouts_by_type`) and told in its next reply.
- **Records.** One game folder: `agent_trail_player1.jsonl` / `agent_trail_player2.jsonl`, `summary_<seat>.json`
  (calls, wake-ups, `waiting_s` blocked on the opponent, `deciding_s` the game waited on the seat, timeouts), the
  console's format-3 decision record with each seat's `pilot` (`--pilot1` / `--pilot2`).
- **Staging is public.** A unit is played face up and staged (game_rules.md:122) and the engine announces it to
  both seats ("player2 stages X"); it is not hidden information.

Tests: `tests/test_two_seats.py` (a whole scripted game with every reply of each seat checked against the other's
hand, held bid and held mulligan, the hand-over, off-turn reaction windows; the seat timeout; the HTTP token
separation and one full game through `serve --two-seats` with two pilot threads), and the two-seat case in
`spec/agent_bridge_view_spec.lua`.

Measured (2026-11-19, scripted option-1 pilots, no bot seat):
- Through `serve --two-seats`, seed 11, one pilot thread per seat (long waits of 20 s): the game ends in 94.6 s wall
  (player1 won). player1: 494 calls, 444 wake-ups, 245 acts, 17 auto-answers, 40.1 s waiting for the opponent,
  55.5 s deciding; player2: 303 calls, 252 wake-ups, 149 acts, 16 auto-answers, 55.3 s waiting, 40.2 s deciding;
  no timeouts.
- In process, seed 3, every reply checked (`TestHiddenInformation`): 628 replies (354 / 274), 481 checks of a
  secret card name against a reply, 5 replies while the other seat's bid was held, 1 while its mulligan was held,
  3 reaction windows on the seat that was not active, 15 short waits answered `{"status": "waiting", "who":
  "opponent"}`; no leak. A longer in-process run (seed 3, both pilots polling 0.3 s waits): 1262 calls, 361 s,
  round 9, player1 by relic dominance.
- The seat timeout (`TestSeatTimeout`, 4 s, player2 never calls): 3 fallbacks, each told to player2 in its next
  reply and written to its trail.
- The bridge's Python suite with the two-seat tests: 101 tests in about 7 minutes (the three two-seat games add
  about 4 minutes).

Limits: the console still runs one request at a time, so a long request of one seat (a big view) delays the
other seat's next reply; the opponent's mulligan is hidden only while the console raises the two mulligans one
after the other (it does); a pilot's own `stop` leaves the game for that seat only, the console stops when both have left.

## The planned mod-side protocol (HttpAdapter; built in S156 with changes)

*Built (S156, `docs/progress/phase_4f.md` section 2, which is the protocol as it is now): every route is POST with a
JSON body; the mod listens on nothing and polls `POST /poll` (not `GET /answer`), which returns an answer, a query, an
idle line or a bye; acknowledgements (`/delivered`), query results (`/query_result`) and `/pair_request` are new; the
port is 8766 (the CLI host keeps 8765); there is no timeout and no heartbeat. The text below is the plan, kept.*

The mod reaches a local program with `WebRequest` (verified live by the coordinator: GET and POST with a JSON
body to `http://127.0.0.1:<port>`, 50 to 200 ms, a request held 20 s returns while the game stays
responsive). So the MOD is the HTTP client and the bridge the server; the bridge binds 127.0.0.1 only.

- `POST /hello` `{ game_id, seat, protocol: 1 }` -> `{ ok, agent: "connected" | "none" }`. Once per game.
  One game at a time: a second game id is refused (409) until `POST /bye`.
- `POST /decision` `{ game_id, id, seat, type, unit, ap, prompt, options: [{ code, label, kind, target,
  card, skill, x, z, value }], view: { ... the bridge.lua view shape ... }, events: [ ... ] }` -> `{ ok }`.
  The mod builds `view` and `options` exactly as bridge.lua does (the same Lua, run in the mod); `value` is
  the engine answer the mod delivers for that option.
- `GET /answer?game_id=&id=` long-polls up to 20 s -> `{ status: "answer", code | value }` or
  `{ status: "pending" }` (the mod asks again). The mod delivers the answer, then POSTs the next decision.
- No timeout answer (owner decision 3): an unanswered decision waits. After 90 s the mod offers the player a
  popup to switch the seat to the built-in bot for the rest of the game; nothing answers a prompt automatically
  (see Stage 2 below).
- Reconnect: after a mod reload the mod POSTs `/hello` again with the same `game_id`; the bridge keeps the
  agent's session and re-sends the current decision. After an agent reconnect, `wait_for_turn` returns the
  current decision in full.
- `POST /bye` `{ game_id, result }` ends the game.

### Security (both the CLI host, built, and the mod endpoints, planned)

Any web page open in the player's browser can send requests to 127.0.0.1, and anything an agent or a player
types can reach the game process. So:

- Bind 127.0.0.1 only. Every request carries `Authorization: Bearer <token>`; the token is a fresh
  `secrets.token_urlsafe(32)` per session, compared in constant time. A request with an `Origin` header (a
  browser's) is refused (403), so is a body that is not `Content-Type: application/json` (415), an unknown
  function (400) and a `start_game` argument outside the whitelist (400). Built in `cli.py` (the token lives in
  a file only the user can read; the CLI commands read it); tested in `tests/test_security.py`.
- Pairing the mod (planned, the simplest safe one): the bridge shows a 6-digit pairing code (in the agent's
  chat and on stderr); the player types it into the mod's bridge panel; the mod sends `POST /pair { code }`
  (no token yet) and receives the session token, which it keeps in memory for the game only. A code works
  once, for 5 minutes, and 5 wrong codes end pairing until the bridge is restarted. Every later mod request
  carries the token like the CLI's.
- Data is never code: the console adapter writes each request as a JSON file the fixed chunk
  `p(AB.call_file("<our file>"))` reads (no request text is ever placed in Lua source), and every raw answer
  value is checked against the answer shapes (`adapter.py` `check_value`, and again in `bridge.lua`): a word
  from a short list, or a small table of known fields (numbers finite; ids and card names of safe characters,
  ids of units on the board; points of 2 or 3 numbers). The mod side applies the same check before it delivers
  an answer.

## Stage 2: the mod side (S-A built; S-B engine built, docs/progress/phase_4b.md; S-C built in part, docs/progress/phase_4d.md; S-D built, not yet live, docs/progress/phase_4f.md; S-E planned)

### Decisions (owner, 2026-11-19)

1. **Remote seat flag: approved.** `State.remote_players[pk]` is a second roster next to `State.bot_players`. Physical
   gates (dice, carries, bids, standee moves) keep reading `State.is_bot`; the reads that make a silent choice (swift
   windows, proactive swifts, the bot-only pickers) also ask `State.is_remote` and send the choice to the agent. (A
   monkey-patch like `bridge.lua`'s is not possible in the mod: no `debug.getinfo`, no `io` in TTS.)
2. **The agent plays Blue only** in the first version: approved. Red would need `onBotSeatToggle`,
   `UI_Engine.bot_toggle_label` and `Bot.setup_vs_bot` generalised off `player2`; not planned.
3. **No automatic take-over.** If the agent has not answered, the game waits, however long. After 90 s the mod shows
   a popup: "It seems the agent got stuck. Switch Blue to Normal, so the bot finishes the game automatically?" Yes:
   the seat becomes the built-in bot (level key `hard`, shown as Normal, decision 7) for the rest of the game. No or
   dismiss: keep waiting; the popup may be offered again after another 90 s. The popup also says what to do on the
   chat side: go to the agent's chat and ask it to continue. There is no per-prompt bot answer and no "N timeouts
   switch the seat" rule. This supersedes the "Timeout" and "heartbeat" bullets of "The planned mod-side protocol"
   above (that section is not edited here): no `/heartbeat`, and nothing is answered for the agent.
   A blocked or stalled agent (a permission prompt in its chat app, a lost connection, a model that stopped) is
   exactly the case the popup exists for. The harness's `--seat-timeout` (e.g. 600 s) is a harness setting only;
   the mod has no automatic answer of any kind.
4. **Pairing with a 6-digit code: approved.** The token is never saved (the save JSON is a plain file and saves get
   shared); after a reload the player pairs again and the bridge keeps the agent's session by `game_id`.
5. **No agent lines in the TTS chat.** The agent's own chat window is the single source of commentary; there is no
   `say` field. The briefing prompt tells the agent to ask the player once, at the start, whether they want narration
   (acknowledging and commenting on the player's moves, and describing its own). So every `wait_for_turn` / `act`
   reply carries the opponent's actions since the last view as compact event lines (task 6, the gaps measured there).
6. **Unstoppable Rush and a charge: a charge IS allowed** as the granted action. Task 8; the other grant texts are
   listed there.
8. **(2026-11-20) The granted action, widened.** (a) Last Wail may grant a charge: the same words as Unstoppable Rush,
   "an action that costs up to 2 AP". (b) A **shift** is also allowed as the granted action for the grants worded "an
   action that costs up to 2 AP" (rules 6.5 lists "Shift (2 AP)" as an action). (c) Entrap the Mind ("up to 2 AP to
   perform actions or use its abilities as if it were its own activation") includes a charge and, by the same reading,
   a shift. Grants worded attack or move only are not widened. Recorded in docs/reference/game_rules.md 6.7.
9. **(2026-11-20) Old saves.** A save made against the old Normal bot loads against the new Normal (today's Hard,
   internal key `hard`). No "Classic" label anywhere.
7. **Levels as the player sees them:** Easy = today's Easy; Normal = today's Hard bot; Hard = the agent. Today's
   Normal leaves the menu ("it was just Hard with fewer options"). The internal level keys stay `easy` / `normal` /
   `hard`, so the harness, the specs' level logic, saves and the tuning docs do not churn; only words and the menu's
   wiring change (task 9).

### Grounding: what exists, and what the earlier task list got wrong

- The loop. `Bot.tick` (lua/bot.lua:29698) calls `Bot.next_item` (:29391), which returns a decision the bot owns
  (`Bot.owns`, :355, through `_is_bot` :318) or a turn step (placement, confirm_drop, arbitrate). It then calls
  `Bot.answers(item)` (:18220) and delivers one answer with `Bot._act(item, ans)` (:29623). A refusal is caught by
  `Bot._watch` (it waits `Bot.WATCH_TICKS = 6` ticks, :53). Ticks are `Bot.TICK_SECONDS = 0.5` (:47), scheduled by
  `Bot._schedule` (:29896) before each tick runs.
- The roster is **not saved**. `State.bot_players` (state.lua:230) is a session property, absent from
  `State.serialize` on purpose (state.lua:462-468). `onSave` (main.lua:724) writes `Bot.save_fields()` (bot.lua:30091:
  `vs_bot`, `bot_seats`, `bot_levels`, `bot_flying`) *beside* State (main.lua:730-739), so an Undo cannot rewind who
  drives a seat. `Bot.after_load` (bot.lua:30185) re-arms a vs-Bot game. The remote record rides in
  `Bot.save_fields` / `Bot.after_load`, never in State (also the undo snapshot).
- The vs-Bot menu and the Blue toggle are **engine XML in lua/ui.lua**: `engineVsBotMenu` (ui.lua:857-934; buttons
  `engineVsBotEasyBtn` -> `setupVsBotEasy`, `engineVsBotMenuBtn` "Normal" -> `setupVsBot`, `engineVsBotHardBtn` ->
  `setupVsBotHard`, setup_compat.lua:50-62; the Tutorial button under them) and `engineBotToggle` (ui.lua:95-110,
  `onBotSeatToggle` ui.lua:1887). `mod_extracts/xml_ui.xml` and `scripts/sync_save_xmlui.py` carry only the author's
  base XmlUI and are **not touched**.
- `spec/tts_mock.lua:476-484`: `WebRequest.get` calls back at once with an empty body; `post`, `put`, `custom` never
  call back. Specs of the transport need a scripted fake (a queue of responses, callbacks fired on demand).
- No engine module uses `WebRequest` today (one mention: the author's Deck Importer, setup_compat.lua:87).
  `WebRequest.custom(url, method, download, data, headers, cb)` carries `Authorization` and `Content-Type`.
- `scripts/agent_bridge/bridge.lua` (about 4400 lines) is console-side Lua: `io.open`, `debug.getinfo`
  (`AB.install_seat_hooks`), the console's `C.pending` and `C.log`, and two monkey-patches (`Combat.apply_damage` for
  the `[damage]` lines, `Combat.process_defeat` for Death Throes). It moves into the mod as a module with those parts
  replaced; it cannot be copied verbatim.
- The opponent's actions in the console's EVENTS are the console's own chat lines: `helpers.lua` writes an `[OPP]`
  line for every answer **of the bot seat**. In the mod the opponent is a human whose answers go through
  `UI_Decision.resolve` / `State.resolve_decision` and write no such line, so the mod has no opponent events at all
  until task 6 builds them.
- Corrections to the earlier version of this plan: decision 3's per-item Hard fallback, the "3 timeouts in a row"
  rule, the fallback-level and timeout fields of the pairing panel, the `say` field and its chat line, and the
  "agent left; the bot plays Blue's prompts" line are all removed. `_action_charge_execute` (phases.lua:3318) spends
  `Config.AP_COST_SHIFT`, not `AP_COST_CHARGE`; both are 2 (config.lua:167-168), so it is harmless, but task 8 uses
  `AP_COST_CHARGE`.

### The tasks

Each task lists its engine work, its in-game UI, its specs and its live check. Files under lua/ are the engine's,
files under scripts/agent_bridge/ the bridge's. Live checks follow CLAUDE.md: start through the mod's chain
(`EngineMode.set_enabled(true)`, the menu button, seekers, `onConfirmSeekers()`, poll `setup_ready`,
`State.resolve_decision()`; never `Setup.commit_start_game()` directly), drive the real sequence, read state back and
capture the board and the HUD; then one image to the owner.

**1. Remote seat in the engine (S-B).** *Built (S152) as described in `docs/progress/phase_4b.md`, which supersedes
the bullets below where they differ: no auto list (only dice and the confirm of a carry are physical), the provider
is required, the packet carries no raw context, and the specs are `spec/s152_remote_seat_spec.lua` /
`spec/s152_remote_harness_spec.lua`.*
- Engine: lua/state.lua `State.remote_players = {}` beside :230 (session property, reset like `bot_players`) and
  `State.is_remote(pk)` next to `State.is_bot` (:471). lua/bot.lua `Bot.set_remote(pk, on)` next to `Bot.set_seat`
  (:369): a remote seat is also a bot seat (the physical gates) at level `hard` (the take-over level, task 9). A
  remote branch in `Bot.tick` after `Bot.next_item()` (:29804), before the watchdog (:29810), with `Bot._remote = {
  item, id, sent_at, gen }`. lua/setup.lua `Setup.reset_for_new_game` keeps the remote roster as it keeps
  `bot_players` (setup.lua:955-963).
- Behaviour: a new item whose seat is remote and whose type is not on the auto list (the list core.py auto-answers:
  dice, confirmations, single-answer prompts) is handed once to `Bot.remote_sink(item)`, a pluggable function: the
  console's bridge.lua sets it in S-B, the mod's transport in S-D. The tick then returns "remote" and never runs the
  watchdog on that item. Auto-list items fall through to the normal bot path, so the physical d20 and the carries
  stay the bot's. There is no timeout: the item waits until an answer or a take-over.
- The answer: `Bot.remote_answer(id, code | value)`. A `code` maps to the listed option's own delivery, kept in the
  engine and never sent out; a `value` is checked by the Lua port of `check_value`, then delivered. Both go through
  `Bot._act`. A stale id or a wrong `gen` is ignored. A refusal (the same prompt raised again directly off our answer,
  the watchdog's `_follows_directly` test) is handed to the sink again as the same decision with `refused` and the
  reason; it never falls back to the bot.
- Take-over: `Bot.remote_take_over(pk)` clears the remote flag, keeps the bot seat, sets level `hard`, bumps `gen`
  (a late answer is dropped) and lets the next tick answer the waiting item as the bot. Called only by the popup's
  Yes (task 9) and by the HUD toggle in an agent game.
- Wait clock: `Bot.remote_wait_s()` (seconds the current item has waited), read by the thinking line and the popup.
- Specs (built as spec/s152_remote_seat_spec.lua, a scripted sink): one hand-off per decision; one delivery per answer; a
  die and a confirm never reach the sink; 1000 ticks with no answer deliver nothing and never call `Bot.answers` for
  the item; a bad `value` is never delivered; a stale id is ignored; a refusal re-reaches the sink with its reason;
  `remote_take_over` answers the waiting item once, as the bot, and a late agent answer is then dropped; a human seat
  and a plain bot seat are unchanged (the "never answers a human" fence).
- UI: none in S-B (the thinking line, popup and menu are task 9).

**2. The seat flag at the choice reads (S-B, with task 1).** `State.is_bot` has 37 reads across 15 files. Each read is
either *physical* (stays true for a remote seat) or a *silent choice* (a remote seat must get a prompt). The known
choice reads, all to be classified and each fenced by a spec:
- lua/effects/spells_swift.lua:3632 `local responder_is_bot = ...`, which picks between the silent
  `bot_reaction_chooser` (:4105) and a human seat's `swift_reaction` prompt. It becomes `is_bot and not is_remote`; the
  prompt then belongs to the remote seat and reaches `Bot.next_item`. It must not be skipped by
  `State.swift_prompts_on` (:3633): a remote seat counts as prompts-on (the agent's standing orders decline).
- spells_swift.lua:4746 (proactive swift at a quiet point; the bridge today casts nothing without an order), :2540 /
  :5015 (chain and multi-name branches).
- lua/effects/spells.lua:11062 and :11330 (the bot-ask pickers), lua/effects/legacies.lua:414,
  lua/effects/convoke.lua:378, lua/effects/necrophage.lua:362, lua/effects/pack_spells_b.lua:94.
- Physical (expected unchanged): placement.lua:1705, setup.lua:2108, main.lua:2690 (bid card), bridge.lua:7571 /
  :12152, events.lua:549, main.lua:1263.
- UI-only reads (task 9): ui.lua:1686, :1904, :2096, :2405, :2869.
- The console switches to the flag: `AB.install_seat_hooks` (the `debug.getinfo` source-line hook) is removed and
  bridge.lua sets `State.remote_players` and `Bot.remote_sink` instead. Gate: the headless selftest and the bridge's
  Python suite stay green, and `tests/test_two_seats.py`'s hidden-information checks pass unchanged.
- Specs: one per choice read: for a remote seat the read raises a prompt and calls no `bot_*_chooser`; for a bot
  seat it still calls the chooser.

**3. Pairing and the HTTP transport (S-D; the bridge side may run beside S-B or S-C, no file conflict).**
*Built (S156) as described in `docs/progress/phase_4f.md`, which supersedes the bullets below where they differ:
`cli.py serve --mod` (not `--pair`) and `Session.start_mod_game`; the mod's server port is 8766; two lanes (one held
poll, one post queue), each with one request in flight, rather than one request in flight in all; the endpoints are
POST only, with `/poll`, `/delivered`, `/query_result` and `/pair_request` added; the pairing, Origin, 415, 409 and
token tests are in `tests/test_sd.py` (not `tests/test_security.py`); the specs are `spec/s156_agent_link_spec.lua`.*
- Bridge side: scripts/agent_bridge/cli.py `serve --pair` and a new `http_adapter.py` (HttpAdapter behind the existing
  GameAdapter interface). Endpoints: those of "The planned mod-side protocol" above **without `/heartbeat` and without
  its timeout**, plus `POST /pair`. `GET /answer` (the 20 s long poll) also returns `{ agent_seen_s }` (seconds since
  the agent's last call), so the popup can say whether the agent is connected at all. `POST /bye { reason:
  "switched" }` after a take-over makes the agent's next call return "the player switched Blue to the built-in bot
  (Normal) after N s; the game goes on without you". Tests: tests/test_security.py gains pair-once, the 5-minute
  expiry, 5 wrong tries, Origin 403, non-JSON 415, a second game id 409, a token on every route but `/pair`.
- Mod side: a new lua/agent_link.lua, all `WebRequest` use in one module; 127.0.0.1 only, no host field in any panel.
  The token is a local of the module, never in State, `Bot.save_fields`, chat or HUD. It installs `Bot.remote_sink`
  (POST `/decision` once) and re-issues the long poll from its own callback, never from a tick: at most one request
  in flight. It delivers an answer with `Bot.remote_answer`.
- UI: the pairing panel (task 9).
- Specs (scripted WebRequest fake): request builders (headers present, body JSON); a non-200 or malformed body
  counts as "no answer yet" and never throws; one request in flight over 100 ticks; no request at all before pairing;
  a take-over sends `/bye` once and stops the poll.

**4. (removed: the fallback.)** Nothing answers for the agent; task 1's take-over is the only hand-back, and only on
the player's Yes.

**5. What the mod serialises (S-C).** *Built (S154) as described in `docs/progress/phase_4d.md`, which supersedes
the bullets below where they differ: the view code was moved into `lua/agent_view.lua` (global `AgentView`) and
bridge.lua loads a fresh copy of it; the provider is `AgentView.rows` (`AgentView.install`), the body
`AgentView.payload(packet)` (the packet itself carries no view), the value decoder `AgentView.decode_value`, the queries
`AgentView.query`; a golden comparison with the console's own list replaces the golden file; the module is not yet in
`lua/_build_order.txt` (two source fences need an exemption: phase_4d.md section 2).*
- Engine-side module: a new lua/agent_view.lua, the port of `bridge.lua`'s view and options builders without `io`,
  `debug` or the console's `C`, fed from `State`. bridge.lua then loads the same file from lua/ for the console, so
  both sides share one module. The shape is the one listed under the protocol above, plus the event lines of task 6.
  The hidden-information spec (spec/agent_bridge_view_spec.lua) moves to the module.
- Task 8's charge and shift options are part of the ported options builder.
- `POST /query` (reach, toward, reach_point, place_near, check_move, card) is answered at the next tick, one query per
  tick.
- Cost: the view runs the same path searches as the console. Budget 50 ms per decision, measured live in S-E; over
  budget, the costly lines are built on `/query` only.
- UI: none (data only).
- Specs: the view of a scripted position equals the console view for the same position (golden file from a headless
  game); no opponent card in any field.

**6. Opponent event lines for narration (S-C, in agent_view.lua).** *Built (S154): `AgentView.journal_events(seat)`,
gaps (a)-(j) as phase_4d.md section 1 lists; the decision observer wraps `UI_Decision.resolve` (no
`State.on_decision_resolved` yet: lua/state.lua and an s35 exemption); `on_damage_dealt` carries no source, so the
source is read from `on_damage_about_to_be_dealt`; the console's EVENTS still come from its chat log, and the
narration briefing (HANDBOOK.md, mcp_server.py) is owed.* Measured in the recorded games
scripts/cache/bridge_games/b13..b16 (`agent_trail.jsonl`, the EVENTS sections of the replies) and in `AB.events`,
the `[OPP]` lines and the `[damage]` lines of bridge.lua (3370-3474, 4338-4440). What is there: staging, deploying,
equipping (`player2 equips X on Y (echo: 3)`), the attack line with roll, ACC, DEF, result and damage, retaliation and
free hits, the bid reveal, relic claims (`claim Guardian's Aegis for E1`), mastery gains and the win, spell casts with
their targets, hazard lines. What is missing or unusable for narration:
- **(a) Nothing from a human opponent.** The `[OPP]` lines are the console's record of the *bot* seat's answers
  (helpers.lua). In the mod Red is a human; no line exists. The journal must record each resolved decision of the
  other seat (seat, type, label, redacted as `AB.seat_line` does) at one engine point: a nil-safe observer
  `State.on_decision_resolved` called from `State.resolve_decision`.
- **(b) Moves have no destination.** An enemy activation reads `[OPP] E5 (Vorendal, the Dreadheart): move, move, end`
  (141 such lines in b13..b16); a shift reads `shift`. Fix: from `on_move_resolved` (actions.lua:2663 / :3201,
  phases.lua:2903 / :3613 / :4103, movement.lua:72 / :3768 / :3917): `E5 moved 5.8" to (-2.7,8.5), 2.1" from M2`;
  `shift`, `charge` and forced moves (`pushed 2" by Knockback`) named as such. The human's drag destination comes from
  the same event, not from a chat line.
- **(c) The attack line names units by colour and card name, not by code** (`Blue Deadeye Archer vs Umberland Shade --
  d20=5 ...`), which is ambiguous with two copies on the board (b13 has E2 and E11, both Deadeye Archer), and it does
  not give the health left. Fix: codes on both sides and `M5 8 -> 7 hp`.
- **(d) No defeat line.** None of the four games has one: a unit just vanishes from the unit list. Fix: from
  `on_unit_defeated` (combat.lua:2963): `M5 (Umberland Shade) is defeated by E2`, with the mastery it gave.
- **(e) Damage that is not an attack.** The `[damage]` lines (hazard, spell, splash, Death Throes) were added after
  b13..b16 (none in those trails) and are a console monkey-patch on `Combat.apply_damage`. The mod reads
  `on_damage_dealt` (combat.lua:1530) instead; to be checked that it fires for spell, hazard and splash damage (a spec
  per source).
- **(f) Spells: the cast is there, a swift cast is unverified.** Channels show as `cast Adrenaline Rush,
  action_select_spell_target: target E3`; no opponent swift was cast in b13..b16, so whether a swift reaction reaches
  the events is unmeasured. Fix: one line per `on_spell_played` (spells_swift.lua:2895 / :4270, spells.lua:11592,
  skills.lua:3036): `player1 casts Shield of Andravos (swift) on M3`, its effect lines (damage, push, heal) under it.
- **(g) Noise inside the activation line.** `die_roll: d20 virtual d20`, `relentless_surge: decline`,
  `action_select_spell_slot_card_name: (a hidden choice)`, and the agent's own `Undo no longer available` lines.
  Dropped (the roll is in the attack line; a hidden choice is one word, `(hidden)`).
- **(h) The activation line breaks apart.** When an attack's result line falls between two steps, `AB.opp_line`
  resets and later steps come as loose `[OPP] action_choose_action -> attack M6` lines (95 in b13..b16). Fix: group by
  activation, the result lines indented under it.
- **(i) Deploy without a place.** `player2 deploys Dead-at-Arms` has no position (the agent's own `landed:` line
  does). Fix: the position from the deploy.
- **(j) Claims.** Relic claims are complete; a husk claim (`on_husk_removed`, endgame.lua:267) and `claim deck` (a relic
  drawn from the deck) need plain words: `E3 claims husk_2 and draws a relic`.
- Shape: one line per action, at most 120 characters, codes for units, newest last; a reply after a whole enemy turn
  stays inside the stage-1 reply budget (mean about 300 tokens, measured in "Measured" below).
- Bridge side (same session, no file conflict): HANDBOOK.md and the MCP `briefing` prompt (mcp_server.py) tell the
  agent to ask the player once, at the start, whether they want narration, and how to narrate from the EVENTS lines.
  The console's EVENTS come from the same module, so the headless games show the new lines.
- Specs: a scripted enemy activation (move, attack, defeat) yields the expected lines for the other seat, with codes;
  a human seat's answer (through `State.resolve_decision`) yields its line; no hidden card in any line (the existing
  hidden-information spec extended to the journal); swift, hazard and spell damage each yield a line.

**7. Reload and reconnect (S-E).**
- Engine: lua/bot.lua `Bot.save_fields` / `Bot.after_load` gain `agent = { seat, game_id }`, never the token. lua/main.lua
  `onSave` (:730-739) copies the field like `bot_levels`.
- After load: the seat is re-armed as remote (the physical gates keep working), the thinking line reads "Blue (Agent):
  waiting for pairing", and the pairing panel reopens. The bridge, still running, shows a new code in the agent's
  chat. After pairing, `/hello` with the saved `game_id` re-sends the current decision; a stale id is refused (409). The
  90 s popup applies while unpaired too (Yes switches to Normal as in task 1).
- Specs: a save mid-wait reloads into a re-armed remote seat, re-sends the same decision id after pairing and never
  sends before pairing; a two-human save loads with no remote seat; an agent save never contains the token (scan the
  save fields).

**8. A charge or a shift as the granted action (S-A, self-contained).**

The grant texts, exactly (lua/cards.lua; the same in data/card_database.json), and what each gets:

| Grant | Exact text | Granted charge / shift? |
|---|---|---|
| Unstoppable Rush (channel, cards.lua:7286) | "An ally performs an action or uses an ability that costs up to 2AP." | **Both** (owner rulings, decisions 6 and 8b). One action: the budget 2 is spent by either. |
| Last Wail (skill, cards.lua:8027) | "Whenever a Spirit ally you own is defeated, before removing it from the battlefield, you may have it perform an action that costs up to 2 AP." | **Both** (owner ruling, decision 8a-b). One action. |
| Entrap the Mind (channel, cards.lua:2709) | "Pause the current activation and choose a non-Seeker enemy to control. It can use up to 2 AP to perform actions or use its abilities as if it were its own activation. ..." (the engine's erratum text, legacies.lua:7788, from the FAQ p5 card image: "You may have that unit use up to 2AP to perform actions or use its abilities as if it were its own activation ...") | **Both** (owner ruling, decision 8c). A balance (`ap_balance`), so a charge or a shift is offered only while 2 AP are left: before a move or an attack, never after one. |
| Adrenaline Rush (channel, cards.lua:8) | "An ally performs an action or uses an ability that costs 1AP." | No: a charge and a shift cost 2 (the door's budget check already refuses both). Unchanged. |
| Arcane Mirroring (swift, cards.lua:96) | "After an enemy resolves an action or ability by spending 1 AP, an ally performs that same action or ability." | No (1 AP, the same action). Unchanged. |
| Valorous Command (channel, cards.lua:7325) | "An ally performs an attack." | No (attack only). Unchanged. |
| Battle Cry (skill, cards.lua:7646) | "An ally you own of this unit's rank or lower and within 6 inches performs an attack or a move (once for each ally per activation)." | No (attack or move). Unchanged. |
| Dreadful Command (skill, cards.lua:7868) | "During an ally's activation, whenever you play a damage-dealing spell, a non-Seeker, Fallen ally you own may perform an attack or a move after that spell resolves (once for each ally per activation)." | No (attack or move). Unchanged. |
| Liastrum Stride (channel, cards.lua:3400) | "An ally performs a move without provoking retaliation." | No (move). Unchanged. |
| Command Beast (skill, cards.lua:7744) | "Whenever this unit activates, a basic or elite Beast ally you own within 6 inches may perform a move." | No (move). Unchanged. |
| Divine Retribution (skill, cards.lua:7854) | "... that ally may perform an attack against that enemy." | No (attack). Unchanged. |
| Disembody (swift, cards.lua:2571), Rush of Salvation (swift, :5557) | "... that ally may perform a move without provoking retaliation." / "... another ally may perform a move with twice its SPD ..." | No (move). Unchanged. |
| Sentinel (:8340), Unleash (:8489) | "... it performs a charge against that enemy if able." / "... it may perform a charge if able." | Already charges (the S77 reactive charge, `Phases.reactive_charge`, phases.lua:3830). Unchanged. |

**Shift.** Rules 6.5 (docs/reference/game_rules.md:268): "Shift (2 AP)", listed among the actions beside "6.4 Charge
(2 AP)". The FAQ (docs/reference/faq_july2026.md:994-996, SINGLE MINDED) calls both actions: "Q: Can a unit with this
ability perform actions that are not attack or move (such as a charge or a shift)? A: No." So by the text a shift is
"an action that costs up to 2AP" exactly as a charge is. The owner ruled so on 2026-11-20 (decision 8b): a shift is
built in S-A beside the charge, a second branch of the same shape with its own specs.

Engine work (S-A):
- Two grant flags, `entry.allow_charge = true` and `entry.allow_shift = true`, set by each grant's own text, never
  inferred from the budget: the Unstoppable Rush def (lua/effects/spells.lua:1365-1370) gets both fields, read by the
  `grant_ap_action` resolver (spells.lua:4487-4505) into its entry; Last Wail's entry (lua/effects/legacies.lua:7673-7680)
  and Entrap the Mind's entry (legacies.lua:7940, built by `Legacies.resolve_entrap_the_mind`, called from the spell
  resolver at spells.lua:9416) get both literally. Adrenaline Rush, Arcane Mirroring and every attack / move grant get
  neither. Each grant keeps its own AP budget: Unstoppable Rush and Last Wail a **single** action of up to 2 AP (the
  charge or shift consumes the grant, actions.lua:2879-2880); Entrap the Mind a **balance** (`ap_balance`, spent across
  several actions), so a charge or a shift is legal only while `entry.ap_budget >= 2`, i.e. as its first action, and it
  then spends the whole balance.
- The offer: `Phases._run_granted_ap_action` (phases.lua:11372) adds to the `action_granted_ap_choose` context, per
  `step()` (so Entrap's balance is re-read after each action):
  - `charge_targets` when `entry.allow_charge`, `entry.ap_budget >= Config.AP_COST_CHARGE`, the ally is not Single
    Minded (FAQ above: no charge for a Single Minded unit) and has a speed. The list is
    `Phases.reactive_charge_targets(uid)` (phases.lua:3744: `Movement.validate_charge` passes and
    `Movement.charge_landing_point` finds a landing), each `{ target_id, dest }`, pcall-wrapped like the targets above
    it. For Entrap the "enemies" are the controller's (the unit's `owner` is flipped to the caster, legacies.lua:7942).
  - `can_shift = true` when `entry.allow_shift`, `entry.ap_budget >= Config.AP_COST_SHIFT`, the ally is not Single
    Minded (the same FAQ, "such as a charge or a shift") and has a speed. No destination list: a shift is to any point
    `Movement.validate_shift` accepts.
- The answers, in this order inside the answer branch, both **before** the existing `choice.target_id` (phases.lua:11506)
  and `choice.destination` branches, because a charge answer carries a `target_id` (it would be taken as an attack) and
  a shift answer carries a `destination` (it would be taken as a move):
  - `choice.action == "charge"`: checks the target is in this prompt's `charge_targets` (the painted-target rule of
    `_granted_attack_refusal`), takes `choice.destination` when given (a human's drop, checked by
    `Phases._charge_landing`) or the listed `dest`, and calls the door.
  - `choice.action == "shift"`: needs `can_shift` on this prompt and a destination that passes `Movement.finite_xyz`
    (the move branch's malformed-destination rule, through the same `refuse_answer` / `dest_track` bound), then calls
    the door.
- The door: `Actions.execute_granted_ap_action(uid, sub_action, params)` (actions.lua:2718) gets a `charge` arm and a
  `shift` arm in its cost chain (today both fall to "unsupported sub-action", :2747-2749 and :2855-2857; the comment
  there is rewritten). Each is refused **before the debit** when its flag is missing on the grant, costs
  `Config.AP_COST_CHARGE` / `Config.AP_COST_SHIFT` against `ga.ap_budget` (the shared `cost > ga.ap_budget` gate,
  :2860), and refunds on a refusal (`refund_grant`). The charge itself reuses the reactive charge's movement half
  (`Phases._charge_landing`, `Phases._charge_announce_landing`, `Phases._charge_run`: the engaged enemies' free hits,
  the move and its `on_move_resolved` drain, Overwatch and Hazardous), but its attack is the **granted action attack**
  (the attack branch's own path, labelled "(granted charge)"), not the reactive charge's free attack: a granted charge
  is an action (rules 6.4 step 5), so its attack opens the action-attack windows the granted attack opens today. The
  charger is marked in `Phases._reactive_chargers` for the charge (so `Phases.is_charging` and Brutal Charge read it);
  a non-active ally touches none of the activation's flags. When the grant names the ACTIVE unit itself (the
  "allies" filter allows it), the charge sets `charged_this_activation` (delegated ruling 2026-11-20,
  game_rules.md 6.7: it counts as that unit's charge this activation, and a Frenzied unit is not compelled again);
  `is_charging` is not set (`Phases.is_charging` reads the reactive mark).
- The shift itself: `Phases._action_shift` (phases.lua:3954) is the template but cannot be called as is (it spends the
  active unit's AP with `Actions.spend_ap` at :4028 and re-prompts with `Phases._prompt_action`). Its movement half
  (the SPD clamp, the battlefield-edge pull, the overlap nudge, `Movement.validate_shift`, the straight-line move, the
  shift-line terrain crossing of rules 6.5, `on_move_resolved`) is factored into a shared helper, e.g.
  `Phases._shift_run(uid, dest, done)`, that both callers use; the active shift keeps its spend and its prompts around
  it, byte-for-byte in behaviour (its existing specs stay green unchanged). The granted shift provokes no retaliation
  (rules 6.5) and is labelled "(granted shift)". A refused shift (stacking, an obstacle on the line, out of SPD) snaps
  the standee back and refunds the grant, as a refused granted move does today.
- Last Wail edge: the charge's free hits can bring the spirit to 0 again. Expected: the Last Wail action ends, no
  second Last Wail, no second defeat or mastery (`Legacies._last_wail_active`). A spec pins it; if review finds it
  unsafe, Last Wail ships without `allow_charge` (it keeps `allow_shift`, which provokes nothing) and that is reported.
- Entrap edge: the controlled unit's charge or shift ends with control returned as today (`Legacies._arm_entrap_restore`
  zeroes the budget; a lethal free hit during the charge restores control through its `on_lethal_damage` handler).
- The headless bridge: `granted_options` (scripts/agent_bridge/bridge.lua:2353) lists each charge target as `kind =
  "charge"`, label `charge E2 (Name) landing at (x,z)`, send `{ action = "charge", target_id, destination }`, and,
  when `can_shift`, one `kind = "shift"` option that takes a value `{ action = "shift", destination }` (checked by
  the port of `check_value`, and the console's `shift X,Z` step checks it with `check_move` and a shift flag before
  sending: built in S-A that way, `check_move` is not an agent-facing query today);
  `grant_info` (:2298) and the comment at :2167-2174 stop saying "no charge, no shift"; HANDBOOK.md's grant line says a
  grant worded "an action that costs up to 2 AP" (and Entrap the Mind, as its first action) may charge or shift. core.py
  already maps a `charge E2` step to a `kind = "charge"` option (core.py:851, :1027); a `shift x,z` step is added the
  same way if missing.

UI wiring (S-A, a human seat):
- lua/ui.lua `UI_Decision._show_action_granted_ap_choose` (ui.lua:5395): when `ctx.charge_targets` is not empty,
  btn2 reads "Charge (n)" and the prompt text adds "or Charge". btn2 answers `{ action = "charge_mode" }`; the engine
  re-raises the same prompt with `ctx.charge_mode = true` (not a refusal, no streak count), paints the ally's 2xSPD
  charge circle (the drag charge's own range painter) and red marks on the chargeable enemies; the text reads "drag
  <ally> to charge (n targets), or Back", btn1 Back returns to the plain prompt. The bot and the bridge never send
  `charge_mode`.
- lua/main.lua: the granted drag branch (main.lua:1416, and the mode tests at :1295 / :1722) accepts the mode
  `granted_ap_charge` and resolves `{ action = "charge", destination = drop }`; the target is the one charge target
  the drop lands in melee reach of; several -> a new pick prompt `action_granted_charge_pick` (target buttons), never
  the active unit's `action_charge_pick_target` (its callback runs `_action_charge_execute` for the active unit); none
  -> the standee snaps back and the prompt is re-raised with the reason, as a refused granted move does today.
- Shift for a human: when `ctx.can_shift`, the prompt gains a **"Shift"** button next to "Charge" (text "... or
  Shift"). It answers `{ action = "shift_mode" }`; the engine re-raises the same prompt with `ctx.shift_mode = true`
  (not a refusal, no streak count), paints the ally's SPD circle with the active shift's own range painter, and the
  text reads "drag <ally> to shift (no retaliation), or Back"; btn1 Back returns to the plain prompt. The human picks
  the destination by **dragging the standee**: main.lua's granted drag branch (main.lua:1416, mode tests :1295 /
  :1722) accepts the mode `granted_ap_shift` and resolves `{ action = "shift", destination = drop }`; a refused drop
  snaps back and re-raises with the reason. Without `shift_mode` a drag stays a granted move, as today. The button
  layout (which slot holds Charge, Shift and Back, and what happens with both modes available) is fixed in the build
  against `_show_action_granted_ap_choose`'s real button slots, and captured live. The bot and the bridge never send
  `shift_mode`.
- The bot (lua/bot.lua `_granted_ap_answers_normal`, :14659, and Hard's `H.granted_ap`, :14731): a charge answer per
  `ctx.charge_targets` (engine landing), ranked with the attacks by the same target order (kill first, then lowest
  hp), placed after an attack on the same target (an attack that is already legal costs no free hits) and before the
  moves. A shift answer only where the bot's existing granted-move choice would move an **engaged** ally (the shift
  then reaches the same point within SPD without the free hits, `Movement.validate_shift` passing), else the move
  stands. The bot's existing "a borrowed unit never moves" rule (Entrap) does not apply to a charge (it attacks) and
  does apply to a shift. Per the tuning freeze these are plain legal options, not levers; a harness check (Hard vs
  Hard with and without, seat-swapped) must show them at least neutral, each separately, or that answer does not ship
  (the human and bridge options still do).

Specs (new spec/s151_granted_charge_spec.lua; spec-first, each watched failing):
- Unstoppable Rush on an ally with a valid charge target: `charge_targets` is offered; the charge moves the ally to
  a legal landing, the engaged enemies' free hits come first, the melee attack resolves as a granted action attack
  (its windows open), the grant is consumed and the active unit's AP is unchanged.
- Unstoppable Rush shift: `can_shift` is offered; an engaged ally shifts to a legal point within SPD, **no** free hit
  is rolled, the grant is consumed, the active unit's AP is unchanged; a shift through an obstacle, past SPD or onto
  a base is refused with the grant refunded and still usable.
- Last Wail: charge and shift offered; a free hit that defeats the spirit during the charge ends the action with no
  second Last Wail, defeat or mastery.
- Entrap the Mind: charge and shift offered as the first action; after a 1-AP move or attack neither is offered
  (balance 1) and the door refuses a scripted one before the debit; a charge spends the whole balance and control
  returns; the charge's targets are the controller's enemies.
- Not offered: Adrenaline Rush (budget 1); Arcane Mirroring; Valorous Command, Battle Cry, Dreadful Command, Liastrum
  Stride (attack / move grants); a Single Minded ally (neither); an ally with no valid charge target (no charge, shift
  still offered). The door refuses a scripted `charge` / `shift` on each, before the debit, and the grant stays usable.
- Ordering: a `{ action = "charge", target_id = ... }` answer is never resolved as an attack, and a `{ action =
  "shift", destination = ... }` answer never as a move (a move would roll the free hits the shift must not).
- A target not in `charge_targets` is refused (bounded re-raise), a malformed destination too (charge and shift); a
  refused charge or shift refunds the budget.
- Brutal Charge reads `Phases.is_charging(ally)` true during the granted charge.
- The active shift after the helper split: the existing shift specs pass unchanged.
- UI: the Charge and Shift labels and text with and without targets / `can_shift`; `charge_mode` and `shift_mode`
  re-raise and Back; the drag in `granted_ap_charge` mode resolves a charge, in `granted_ap_shift` a shift, in the plain
  mode a move; a several-target charge drop raises `action_granted_charge_pick`.
- Bot: a grant with no attack but a charge target answers the charge; with an attack on the same target, the attack
  first; an engaged ally the bot would move shifts instead; a borrowed (Entrap) unit never shifts.
- Headless: spec/agent_bridge_view_spec.lua lists the charge and shift options; `tests/test_core.py` plays `charge E2`
  and a shift inside a grant.
- Mutations worth running (each in a full scratchpad copy, per CLAUDE.md; each must turn a spec red): (1) move the charge
  branch after the `target_id` branch; (2) move the shift branch after the `destination` branch; (3) drop each flag
  check in the door separately (charge, shift: Adrenaline Rush and Valorous Command must then go red); (4) write a
  wrong cost (shift cost 1) so Entrap's balance-1 refusal must catch it; (5) set `allow_shift` on a move-only grant
  (Liastrum Stride); (6) the Single Minded term of each offer separately; (7) make the granted shift call the move
  path (the no-free-hit spec must go red); (8) in the active shift after the split, drop the `spend_ap`.

Live verification (S-A, the session owner's): the startup chain as above, Clash vs Bot (today's labels), a seeker whose
deck holds Unstoppable Rush (or the card given to hand with the `!give` helper, scripts/gen_card_spawn_db.py), the
game driven to Red's action phase. Then: cast Unstoppable Rush on an ally out of melee reach of an enemy but within
charge reach; capture the HUD (Charge and Shift buttons) and the board (2xSPD circle after `charge_mode`); drop the
standee by the target through `onObjectDrop` (or scripts/mouse for a real drag); read the ally's position, the
target's health, the grant consumed and the active unit's AP; capture the board after. A second cast on an engaged
ally: `shift_mode`, capture the SPD circle, drag out of engagement, read that no free hit was rolled and the grant was
consumed. Entrap the Mind (given with `!give`): a charge as the controlled unit's first action, control returned
after. The bot side: a Blue Unstoppable Rush with no attack offered, read from the decision record. Stated
limitation: whether the Charge and Shift buttons are discoverable.

**9. Menu, levels, pairing panel, thinking line and the 90 s popup (S-D).**
*Built (S156) as described in `docs/progress/phase_4f.md`, which supersedes the bullets below where they differ:
`Bot.LEVEL_WORDS` keeps a word for `normal` ("Normal", so a harness seat never builds a nil chat line); the
HUD toggle on a paired agent seat opens the popup as a confirm, on an unpaired one the pairing panel; the pairing
panel's Pair runs `Bot.setup_vs_bot(player, "hard")` and `Bot.set_remote` itself (the link's `_on_paired`); the
standee highlight on the decision's unit was not built; docs/release texts are not edited (owed). Live captures:
owed (phase_4f.md section 6).*
- Level words (decisions 7 and 9), the smallest footprint: the keys stay; `Bot.LEVEL_WORDS` (bot.lua:407) becomes `{
  easy = "Easy", hard = "Normal" }`, with no word for `normal` and no "Classic" label anywhere. `normal` is unreachable
  from every player-facing entry (menu, toggle, old saves below); the key stays only for the harness
  (scripts/bot_match.py) and the level-logic specs.
- Menu (lua/ui.lua `engineVsBotMenu`, :899-924): the ids stay. `engineVsBotEasyBtn` "Easy" -> `setupVsBotEasy`
  (unchanged); `engineVsBotMenuBtn` "Normal" -> `setupVsBotHard` (today's Hard bot; tooltip "The standard bot: weighs
  exact odds, mastery and husks"); `engineVsBotHardBtn` "Hard" -> `setupVsAgent` (tooltip "A chat agent plays Blue:
  pair it with the code it shows"). lua/setup_compat.lua: `setupVsAgent(player)` opens the pairing panel; `setupVsBot`
  stays as a global (scripts/trailer/take_setup.lua, lua/engine_mode.lua and old drivers call it) and now starts level
  `hard`, the bot its name says (Normal), so no global a script or a player can reach starts the dropped level; the
  specs that pin `setupVsBot` -> `normal` (s81_bot_driver, s81_bot_fixes, s87_bot_levels) change on purpose.
- HUD toggle (`onBotSeatToggle`, ui.lua:1887): turning Blue into a bot with no level set sets `hard` (shown Normal),
  so the toggle never produces the dropped level. In an agent game the toggle opens the same confirm as the popup
  (Yes = take-over); it never turns an agent seat into a human silently. Labels (`UI_Engine.bot_toggle_label`, :1685):
  "Blue: Bot (Easy)", "Blue: Bot (Normal)", "Blue: Agent (Hard)", "Blue: Agent (Hard, not paired)".
- Pairing panel `engineAgentPanel` (new engine XML in ui.lua): a 6-digit InputField (non-digits ignored), Pair,
  Cancel, and one line: "Start the agent bridge in your chat app and type the code it shows." Pair calls
  `AgentLink.pair(code)`; on success `Bot.setup_vs_bot(player, "hard")` then `Bot.set_remote("player2", true)` and the
  usual chain (seekers, confirm, Start the Game) follows; the chat line "[Agent] paired: the agent plays Blue". A
  wrong code: the reason in the panel ("wrong code, 4 tries left"). The choice is fixed once the game starts.
- Thinking line (`UI_Decision.bot_thinking_text`, ui.lua:2135-2138, painted at :2868-2872): a remote seat reads "Blue
  (Agent) is thinking... 0:42", repainted at most once a second from the tick; after 90 s "Blue (Agent): no answer for
  1:30". The bot's standee highlight is reused for the unit the decision is about.
- The 90 s popup `engineAgentStuck` (new engine XML in ui.lua, outside the decision slot): "It seems the agent got
  stuck (no answer for 1:30). Switch Blue to Normal, so the bot finishes the game automatically? Or go to the agent's
  chat and ask it to continue." When the bridge reports the agent gone (`agent_seen_s` large) the first sentence reads
  "The agent has not called for 2:10." Buttons: "Switch to Normal" -> `Bot.remote_take_over("player2")`, the chat line
  "[Agent] Blue is now played by the bot (Normal) for the rest of the game", `/bye` to the bridge; "Keep waiting" (and
  closing it) -> hidden, offered again 90 s later. An answer arriving while it is open closes it.
- Agent side: the pairing code in the `start_game` / `wait_for_turn` reply; after a take-over, the "switched" reply of
  task 3; after a long wait, the next reply starts "the game waited 2:10 for you".
- Every player-facing level name, to be made consistent (inventory):
  - lua/ui.lua: menu button texts and tooltips (:901-922); `UI_Engine.ABOUT_TEXT` (:1500, "the Easy, Normal and Hard
    buttons start a game against a bot" -> "Easy and Normal start a game against a bot; Hard pairs a chat agent");
    `UI_Engine.bot_level_word` fallback "Normal" (:1679, fine as is); toggle label (:1687); thinking line (:2138); the
    XML comment (:845-846, a comment only).
  - lua/bot.lua: `Bot.LEVEL_WORDS` (:407); the chat lines built from it, "[Bot] Clash vs Bot (<word>)" (:30053-30059) and
    "[Bot] Reloaded a Clash vs Bot game (<word>)" (:30219-30226), follow automatically.
  - lua/tutorial.lua:296 "Try Easy without the tips next, then Normal." stays true (Normal is the next step up);
    :116 names the Easy bot (unchanged).
  - docs/release/workshop_description.md:21-23 (Easy / Normal / Hard descriptions) and docs/release/author_handoff.md:6
    and :15-16: rewritten for Easy / Normal / Hard (agent).
  - scripts/trailer: beats_release.json:705 / :714, story_release.json:748 / :917, story_long.json:846 / :1042,
    beats_promo.json:199 / :215, story_promo.json:225 / :238 / :362, set_promo.py:70-71, chapters_m6.json (the "Hard bot"
    lines name the bot that is now Normal). These describe rendered videos; they change only if a video is re-rendered,
    which is the owner's call. Listed, not edited, in S-D.
  - Internal and unchanged (they name the key, not the label): every "Normal" / "Hard" in bot.lua comments, the
    harness (scripts/bot_match.py), the agent bridge's "Hard bot" (the console opponent and the two-seat fallback), the
    play console, docs/progress and docs/architecture/engine_contracts.md:2462 (gains one line on the word mapping).
  - Specs that pin the words and change with them, on purpose (the level logic in them is unchanged): spec/s87_bot_levels_spec.lua (:128, :136, :166, :318,
    :351, :415-468), spec/s81_bot_driver_spec.lua (:452, :487, :500, :518, :529, :532), spec/s81_bot_fixes_spec.lua (:423,
    :433).
- **A save made with the old Normal.** Today: Normal is stored as absence (`Bot.set_level` writes nil for `normal`,
  bot.lua:426-432), `Bot.save_fields` writes no level for Blue, and `Bot.after_load` (bot.lua:30185-30227) clears
  `Bot._levels`, reads `bot_levels` (nothing for Blue), so Blue reads `normal` and today's Normal bot resumes, announced
  "(Normal)". After task 9, unchanged code would resume the dropped level with no word of its own. Owner decision 9:
  `Bot.after_load` treats a vs-Bot save with no level for a bot seat as `hard` (the new Normal), so the player sees
  "Normal" and the bot that the menu now calls Normal; the reload line says "(Normal)". A save from the HUD toggle
  (also absence) gets the same. An old Hard save loads as `hard` and now reads "Normal" (same bot, new name); an Easy
  save is unchanged. A game saved mid-match against the old Normal therefore resumes a stronger bot; accepted.
- Specs: the three button wirings; the words for each key; the toggle sets `hard` and refuses to drop an agent seat
  silently; the old-Normal save loads as `hard`; the InputField ignores non-digits; the thinking text for a remote
  seat at 0:42 and after 90 s; the popup shows at 90 s, not before, hides on an answer, re-offers 90 s after "Keep
  waiting", and Yes calls `Bot.remote_take_over` once.
- Live (S-D): the startup chain from the menu; captures of the menu (Easy / Normal / Hard), the pairing panel, the
  HUD toggle in its states, the thinking line counting; pairing driven through the panel handler with the code read
  from the bridge's stderr; then a decision left unanswered to 90 s (the bridge's scripted pilot paused): capture the
  popup, press Keep waiting, see it again 90 s later, press Switch to Normal, check the next decision is answered by
  the bot and the chat line is printed. Stated limitations: whether the counting line is noticed, whether 90 s feels
  right.

**10. The whole game live (S-E; the session owner's, through the TTS bridge).**
- A full Clash with Blue as the agent seat, played by `selftest_game.py` pointed at the mod (the scripted option-1
  pilot, not an LLM).
- Probes: the `/decision` count matches the agent-facing decisions; no die or confirm was sent; one request in
  flight; per-decision view time (task 5 budget); the event lines of a whole Red turn, driven by hand through the
  handlers, name every move with its destination, every attack with codes and health, every defeat, cast and claim
  (task 6).
- A reload mid-decision (the onLoad shim recipe): capture "waiting for pairing", re-pair, check the same decision id
  is re-sent.
- Physical cards (review3.md (g) 1): an item destroyed by Caldera's Fist goes to the owner's discard on the table (read
  the pile's object count and capture it); the same for an item on a Reforged copy (no bound GUID,
  phases.lua:5972-5976); for a Hammerhaft's Heritage seat the echo refund equals the item's cost (`on_item_destroyed`,
  legacies.lua:1202). The headless line "could not be moved to ... discard pile" must not appear.
- A swift window on the agent seat arrives as a `swift_reaction` decision and does not cast silently.
- Deck reorders with a real deck (review6 c20): Warding Insight's (and Death's Whisper's) "bottom" choice moves the
  top card to the bottom of BOTH the physical deck and `State.players[pk].deck`; the engine gates the logical move
  on `Bridge.move_deck_top_to_bottom` succeeding, so a deck the mod cannot find, a locked deck or one under 3 cards
  keeps the card on top (the headless console now counts its missing deck as reordered, play_console/console.lua).

### Sessions

- **S-A: the granted charge and shift (task 8), complete in one session.** It does not depend on the agent at all and
  closes as an in-game feature: engine (the `allow_charge` and `allow_shift` flags on Unstoppable Rush, Last Wail and
  Entrap the Mind, the offers, the two answer branches, the door's `charge` and `shift` arms, the shared shift helper),
  the human seat's UI (Charge and Shift buttons, charge and shift modes, the drags, the charge pick prompt), the bot's
  answers, the headless bridge's options and handbook line, the specs and mutations of task 8, the harness neutrality
  check, and the live verification of task 8. Files: lua/effects/spells.lua, lua/effects/legacies.lua, lua/phases.lua,
  lua/actions.lua, lua/ui.lua, lua/main.lua, lua/bot.lua, scripts/agent_bridge/bridge.lua, scripts/agent_bridge/
  HANDBOOK.md, scripts/agent_bridge/core.py (if the shift step is missing), new spec/s151_granted_charge_spec.lua,
  spec/agent_bridge_view_spec.lua, scripts/agent_bridge/tests/test_core.py. Build stages by file conflict: (1) engine +
  specs (spells, legacies, actions, phases); (2) UI (ui.lua, main.lua) and bot (bot.lua) in parallel; (3) the bridge
  files. Then the separate review workflow, the fix round, the independent verifier, the gates, live.
- **S-B: the remote seat in the engine (tasks 1, 2), engine only.** Built (S152). The console's switch to the flag and
  the sink moved to S-C (it needs the shared options builder).
  Gates: stylua, luacheck, busted (+ shuffle), the headless selftest and the bridge's Python suite green. The feature
  is not done; S-C .. S-E are carry-overs in CONTINUE.md.
- **S-C: agent_view.lua and the event journal (tasks 5, 6)**, bridge.lua switched to the shared module, the narration
  briefing in HANDBOOK.md / mcp_server.py. Headless only. *Built in part (S154, `docs/progress/phase_4d.md`): the
  module, the provider, the body, the journal and bridge.lua on the module landed; owed: the console on the engine's
  remote flag (core.py must first answer `proactive_swift_window` and the other prompt types the flag raises), the
  build-order listing (two fence exemptions), the state.lua decision hook, the narration briefing.*
- **S-D: transport, pairing, levels, HUD and the popup (tasks 3, 9)**, lua/agent_link.lua, lua/ui.lua,
  lua/setup_compat.lua, lua/bot.lua (words, toggle level, after_load), the bridge's http_adapter.py; the task 9 live
  captures. *Built (S156, `docs/progress/phase_4f.md`), headless only: the live captures and the live checks of
  section 6 there are owed, and so are mcp_server.py's `start_mod_game` tool and the core.py rendering of a switched
  seat (section 5 there).*
- **S-E: reload and the whole game (tasks 7, 10).** The feature closes here, after the owner's glance at the captures.
- File conflicts: lua/ui.lua is S-A and S-D; lua/bot.lua S-A, S-B, S-D, S-E; scripts/agent_bridge/bridge.lua S-A, S-B,
  S-C. Run S-A .. S-E in order; the bridge-side half of task 3 (http_adapter.py, cli.py, tests) touches no lua/ file
  and may run beside S-B or S-C.

### S-A live check

The build is described in `docs/progress/phase_4a.md`. This is the script the session owner runs, one block per
`python scripts/tts_test_bridge.py exec` call (a reply that is asynchronous is read in the NEXT exec; raise the TTS
window before each exec, `scripts/screenshot_tts.ps1 -Scale 0.1`, or the background throttles it). Where a player's
click or drop exists, the block calls the handler that click calls; `State.resolve_decision` appears only where no
seat control exists. Every capture is taken full and cropped locally.

```lua
-- exec 1: the real start, Clash vs Bot at the Normal bot (code key `hard`). The bot also plays Red's setup
-- (driving_the_game.md 7.bc, "Test shortcut"), so Red reaches its action phase honestly.
EngineMode.set_enabled(true)
State.bot_players.player1 = true
setupVsBotHard(Player.getPlayers()[1])

-- exec 2: Red is Thundersteps (its deck holds Unstoppable Rush: scripts/agent_bridge/DECKS.md), then confirm.
onSeekerRed_thundersteps()
onConfirmSeekers()

-- exec 3 (poll): the unpack is asynchronous. When State.pending_decision.type == "setup_ready":
State.resolve_decision()
```

```lua
-- exec 4 (poll; ONE conditional exec): take Red back only at Red's own unit choice, never in the middle of
-- something the Red bot is answering. Re-run until it returns "red is human".
local d = State.pending_decision
if State.current_phase == "action" and d and d.type == "action_select_unit" and d.player_key == "player1"
    and not Bot._rolling then
    State.bot_players.player1 = nil
    UI_Decision.show(d)
    return "red is human", State.players.player1.hand, State.players.player1.echo
end
return "not yet", State.current_phase, d and d.type, d and d.player_key
```

The card. If "Unstoppable Rush" is not in the hand returned above, the smallest seed is the card itself:
`DebugSpawn.give("Unstoppable Rush", "player1")` (lands asynchronously: read `State.players.player1.hand` in the next
exec). Echo must be at least 4. Say in the handoff whether the card was drawn or given.

```lua
-- exec 5: a Red ally with a charge target (the engine's own offer predicate) and no enemy engaged.
local out = {}
for uid, u in pairs(State.units) do
    if u.owner == "player1" and u.position then
        for eid, e in pairs(State.units) do
            if Movement.is_charge_enemy(u, e) and Movement.charge_door_landing(uid, eid) then
                out[#out + 1] = uid .. " " .. u.card_name .. " -> " .. eid .. " engaged=" ..
                    tostring(Engagement.is_engaged and Engagement.is_engaged(uid))
            end
        end
    end
end
return out
```

If no Red unit has a target, the smallest seed is one standee: `Bridge.move_unit(<ally>, { x, 1.1, z })` to a point
6 to 10 inches from a Blue unit with a clear line (re-run exec 5; say in the handoff that this was seeded).

```lua
-- exec 6: activate a Red unit OTHER than the ally with the unit's own button.
onUnitActivateClick(getObjectFromGUID(State.units["<caster>"].guid), "Red")
```

```lua
-- exec 7: cast Unstoppable Rush by dropping its card from Red's hand on the table, as a player does.
local card = nil
for _, o in ipairs(Player["Red"].getHandObjects()) do
    if o.getName() == "Unstoppable Rush" then card = o end
end
card.setPosition({ 0, 1.5, 0 })
onObjectDrop("Red", card)
-- next exec, at action_select_spell_target: the ally's target button
onSpellTargetClick(getObjectFromGUID(State.units["<ally>"].guid), "Red")
-- next exec: the granted prompt; read what it offers
local d = State.pending_decision
return d.type, d.context.ap_budget, d.context.ap_balance, #(d.context.charge_targets or {}), d.context.can_shift,
    State.current_activation.ap
```

(If the hand object cannot be found by name, the card is a scripted give: say so, and cast with
`UI_Decision.resolve({ action = "spell", card_name = "Unstoppable Rush" })`; driving_the_game.md 4.0.ac.)

Capture 1 (the HUD prompt: "ONE action costing up to 2 AP (the grant ends after it)", "Charge (n)" and "Shift"
beside the text, btn1 "End"): `screenshot_tts.ps1 -Out sa_hud.png`.

```lua
-- exec 8: aim the camera at the ally FIRST (capture 2 is the board BEFORE the charge), then the Charge button.
local host
for _, pl in ipairs(Player.getPlayers()) do if pl.host then host = pl end end
local p = State.units["<ally>"].position
host.lookAt({ position = { p[1], 1, p[3] }, pitch = 65, yaw = 0, distance = 24 })
onToggleChargeMode()
local d = State.pending_decision
return p, Phases._action_mode, d.context.charge_mode, d.context.charge_targets[1].target_id,
    d.context.charge_targets[1].dest
```

Capture 2 (BEFORE: where the ally stands, the white 2xSPD circle, the red marks on the chargeable enemies; the HUD
reads "drag <ally> to charge (n targets) ... or Back", btn1 "Back"): `screenshot_tts.ps1 -Scale 0.5 -Out sa_charge.png`.

```lua
-- exec 9: drop the ally's standee at the listed landing (scripts/mouse can make the same drag for real).
local u = State.units["<ally>"]
local dest = State.pending_decision.context.charge_targets[1].dest
local obj = getObjectFromGUID(u.guid)
obj.setPosition({ dest[1], 1.5, dest[3] })
onObjectDrop("Red", obj)
```

Red's own d20 prompts then come up: roll Red's die the way the game asks (scripts/mouse, or the die prompt's
handler).

```lua
-- exec 10: read the result.
local u, t = State.units["<ally>"], State.units["<target>"]
local ga = nil
for _, g in ipairs(State.current_activation and State.current_activation.granted_actions or {}) do
    if g.unit_id == "<ally>" then ga = g end
end
return u and u.position, t and t.health, ga and ga.consumed, ga and ga.ap_budget, State.current_activation.ap,
    State.pending_decision and State.pending_decision.type
```

Expected: the ally within melee reach of the target, the target's health lower (on a hit), the grant consumed with
budget 0, the active unit's AP unchanged, the prompt back at the caster's `action_choose_action`; the chat has
"<ally> charges <target> (granted charge)." and the roll line labelled "granted charge". Capture 3: the board AFTER,
same camera.

**The shift.** A second Unstoppable Rush needs a second activation (one channel per activation). In Red's next
activation give the card again if needed and cast it (exec 6 and 7) on an ENGAGED ally. Aim the camera at it and
capture BEFORE (where it stands, engaged), then `onToggleShiftMode()` and capture the SPD circle with "drag <ally> to
shift (no retaliation), or Back". Move the standee out of engagement within SPD on a clear line and
`onObjectDrop("Red", obj)`. Read: no free-hit roll line in the chat, the ally's health unchanged, the grant consumed,
the active AP unchanged, the chat line "<ally> shifts (granted shift)."; capture AFTER, same camera. Back: in either
mode `onDecisionBtn1()` returns to the plain prompt with nothing spent.

**Entrap the Mind.** `DebugSpawn.give("Entrap the Mind", "player1")` (6 echo), cast it (exec 7's drop) on a Blue
non-Seeker unit with a chargeable Blue unit in its 2xSPD. Capture BEFORE (the controlled unit and its target, the HUD:
"2 AP to spend across actions, as if its own activation" with Charge and Shift). Then `onToggleChargeMode()` and the
drop of exec 9 on the controlled unit. Read: the charge hit a Blue unit, the controlled unit's `owner` is back to
`player2`, the chat says "[Entrap the Mind] ... returns to its owner". Capture AFTER.

**Last Wail: the offer arrives on the OTHER seat's turn.** Griza's legacy (Ihreniv) holds Last Wail, so this needs a
game with Red = Griza (exec 2 with `onSeekerRed_griza()`), a Red Spirit unit on the table and a Blue attack that
defeats it: the `last_wail` prompt comes to Red during BLUE's activation (the hot seat swaps to Red). Answer Yes with
its button (`onDecisionBtn1()`), and the spirit's granted prompt is Red's while Blue's activation is paused. Capture
the HUD there (the spirit's prompt with Charge / Shift when its targets allow), then charge or shift as above. Read:
the spirit is defeated once after its action, Blue's activation resumes (`State.current_activation.unit_id` is Blue's
attacker again, or the turn hands over if that unit died), one `last_wail` only. Seeding is allowed only for the
Spirit's position (one `Bridge.move_unit`); say so.

The bot side (code key `hard`, the menu's Normal): the bot's granted charge and shift answers ship OFF (`Bot.TUNE.GRANTED_CHARGE` / `GRANTED_SHIFT`),
so a Blue bot never charges or shifts through a grant; nothing to check live.

Stated limitations: whether "Charge (n)" and "Shift" beside the prompt text are discoverable; whether a two-target
drop pick reads well. The bridge's options are headless-only (spec/agent_bridge_view_spec.lua).

## Stage 2: risks and the rule rulings

- **The swift-window seat flag.** If any choice read of task 2 is left on `is_bot`, the bot decides for the agent
  silently. The headless console hid this with a source-line hook (`AB.install_seat_hooks`) that TTS cannot run.
  Mitigation: the task 2 audit, one spec per read (for a remote seat the read raises a prompt and calls no
  `bot_*_chooser`).
- **A game that waits forever.** With no take-over by time (decision 3), a crashed bridge or a closed chat leaves the
  game waiting. The popup is the only exit and must be reachable: it lives outside the decision slot, is re-offered
  every 90 s, and the HUD toggle opens the same confirm. A spec drives 1000 ticks with no answer and checks the popup
  is offered and nothing is answered.
- **The take-over is the one move the player hands to the bot.** It happens only on the player's Yes, is announced in
  the TTS chat and in the agent's next reply, and is final for the game (no switching back to the agent without a new
  game). A late agent answer after it is dropped by `gen`.
- **Reload mid-game.** A reload resets objects and the VM; the token is lost by design (decision 4). The decision
  re-raised by the deferred reload block must be the one re-sent. A piece in the air is handled by
  `Bot._restore_flying` (bot.lua:30144). Risk: the agent answers the pre-reload id; the bridge refuses a stale id (409)
  and re-sends the current decision.
- **WebRequest cost.** One long poll in flight (20 s), no heartbeat; ticks never send. The cost that matters is the
  view in MoonSharp (task 5 budget) and the JSON encode of a ~4 KB body, once per decision; both measured in S-E.
- **Security.** 127.0.0.1 only; a token per session from pairing; one code, 5 minutes, 5 tries; Origin, 415 and
  whitelist refusals kept; the token never in the save, chat or HUD. The mod checks every answer against the options
  it posted (a `code`) or the shape check (a `value`), so a compromised bridge can make only legal moves for its own
  seat. Nothing the agent sends is printed in TTS (no `say`).
- **Event lines leak.** The journal of task 6 is new text built from the other seat's answers; a card chosen from a
  hand must stay redacted exactly as `AB.seat_line` does. The hidden-information spec covers the journal.
- **Level words.** "Normal" now names the bot that was "Hard". Docs, the workshop text and the about panel change
  together in S-D; the rendered trailers keep the old words until re-rendered.
- **The granted charge and shift.** The charge reuses the drag charge's landing checks and the reactive charge's
  movement half; the shift factors the active shift's movement half into a shared helper, which touches a working
  path (its existing specs are the fence). The new parts are the two answer branches' order (before `target_id` and
  `destination`), the attack being the granted action attack, Entrap's balance (a 2-AP action only first), and Last
  Wail's free-hit death. Each has a spec, and the orderings are mutation-checked.
- **Physical-card paths.** The headless line "Feral Gauntlets ... could not be moved to discard" is a console
  artefact (no card objects). Only the live checks of task 10 prove the mod moves the card and refunds Hammerhaft.

**Rule rulings (owner, 2026-11-20; recorded in game_rules.md 6.7).** All three earlier questions were answered yes:
1. **Shift in a grant.** A shift (rules 6.5, "Shift (2 AP)"; FAQ faq_july2026.md:994-996, "such as a charge or a
   shift") counts as "an action that costs up to 2 AP" for Unstoppable Rush and Last Wail.
2. **Entrap the Mind** includes a charge and a shift, within its 2-AP balance.
3. **Last Wail** may grant a charge, the same words as Unstoppable Rush.
No rule question is open for S-A. Grants worded attack or move only stay as they are.

Background (unchanged from the first pass): the engine gives Unstoppable Rush and Last Wail a grant with `ap_budget =
2` (spells.lua:1365-1370, legacies.lua:7673-7680) as a **single** action, not a balance (actions.lua:2868-2880; only
Entrap the Mind's `ap_balance` spends across several). Today `Phases._run_granted_ap_action` (phases.lua:11372)
accepts only `end_granted`, an attack (`choice.target_id`), a move (`choice.destination`) and a skill (`choice.action ==
"skill"`); anything else is refused (:11620-11629, "no branch handles this answer"), and the door says the same
(actions.lua:2747-2749). Rules 6.7 (game_rules.md:302-306): an extra action costs no AP and can be taken while
exhausted; it does not say which actions qualify.

## Round 10 (review7: games v07, v08)

The round-9 principle stands: single engine checks as facts, no forecasts, no hidden information. What changed:

- **Multi-target skills from a plan step (review7 c1, c12; the one severe fault).** `skill Onslaught on E6` made one
  attack for 2 AP. Two paths sent one target: the bot-labelled menu option ("skill Onslaught <uid>") whose
  `then_target` answer was a bare `{target_id}`, and core's own target sub-prompt. The engine's picker
  (`phases.lua _prompt_skill_target`, `multi_target` max 3, repeats allowed) takes `{targets = {E6, E6, E6}}` as one
  answer, as the seat's picker builds it from three clicks. Now: a repeat-allowed skill named with one target sends
  it max times (bridge `answer` and core `_subprompt`); a list (`skill Onslaught on E6, E7`, `skill Spirit Master M5,
  E6`) is sent as written; a different-targets skill (Spirit Master, Sweep: `distinct`, exactly 2) named with one
  target is refused before anything is sent, with the accepted form. The menu option and the target prompt carry
  `multi = {max, min, distinct}`; `odds ... with Onslaught` names the step that makes all three. Spirit Master takes
  its pair in either order (skills.lua: "the resolver sorts out roles"), not "ally first".
- **Bid facts (d5 items 1, 2).** The initiative prompts add `BID FACTS:` (bridge `AB.bid_facts`): your two
  highest-cost cards, the bid cards the enemy has revealed this game (recorded from the engine's
  `on_card_banished`, source "bid": face up, then banished), the enemy's hand size, and within three rounds of the
  Refresh a deck cannot complete, the bids left before it. Staging (or playing) the seat's only highest-cost card adds
  "[staging this lowers your highest bid card from 6 to 5]" to that option (core).
- **Setup bid (d5 item 4).** The setup-bid prompt restates the corner stakes: each corner's husk distances and the
  husks nearer it than the opposite corner.
- **`end all` through the opponent (c6).** Two seats: after each `end` the plan waits for the seat's next decision
  (45 s per call), then compares the seat's units and the enemy's mastery with a snapshot from before the wait
  (defeat, damage, a new engagement, a claim) and stops on any of them, at any prompt that is not a unit choice or
  menu, and before a unit with a legal attack, as before. Past the budget the reply says it is waiting and the next
  `wait_for_turn` goes on in the same round (`end_all_round`); a new `act` or a new round ends it.
- **Reforge and target menus (c3).** The cause was the bridge, not the engine: its target option sent
  `{target_id}` without `confirmed = true`, which `phases.lua` reads as the equip-confirm dialog's cancel and answers
  by re-opening the item picker; that picker then showed only `{"choice":"cancel"}` because the bridge never read
  `context.valid_items`. Now the confirm pickers (Reforge's target, an item's target) send the confirmed shape, the
  item picker lists the discard's attachments, a Reforge target that sends the picker back is REFUSED with the
  engine's line or the rule, and the bot's generic "first target" / "first target (list)" fallbacks are dropped
  wherever the valid targets are listed one by one (Fang of the Damned too).
- **Reaction outcome (c4).** Distract's AT STAKE line gives the damage after it (a critical graze: 1, still lethal
  or not). After any reaction answer the reply says what it left: `AFTER YOUR distract ANSWER: M4 hp 1 -> 0`.
- **AP caps and damage sources (c2, c10).** The ACTIVE line names Draining Presence (an engaged enemy with it).
  Aura damage reaches `Combat.apply_damage` with no context (templates.lua's on_activate auras), so the damage log
  names the sources the engine's own gates allow at that level when the unit activates (Noxious Fumes within 6",
  Dire engaged, its own Decaying); several are listed as "one of".
- **Small ones (c7, c8, d1).** A skill step the bridge marks useless (`useful = false`) or a Heal on a target at full
  health (`full_hp`, by the skill's own target check) is refused before sending (`!` overrides). `rules <unit>`
  gives the printed stats and rank. The `!!! DECK` "since R.." clause names the first round of the unchanged run.
- **Failed plays are private (e).** helpers.lua tags an engine line printed during a seat's answer that names a card
  then in that seat's hand and reads as a refusal ("Target no longer valid for Horned Helmet."); `AB.seat_line`
  shows it to that seat only.
- **Rule change (owner ruling 2026-11-20).** Both decks short at the same Refresh: more mastery wins, equal mastery
  is a draw (it replaces R-S48-1's initiative tiebreak). The deck clock states the rule and both totals; the alarm
  fires when the seat is short strictly first and has not scored for two rounds, or both are short together while
  the seat is not ahead (behind or level). Game over with winner `"draw"` (or none) is "GAME OVER: DRAW" to both
  seats, outcome `draw` in each summary, `draw` in the console's result row, and `serve --two-seats` prints the
  result line when both seats have left. Built against the engine contract (`State.game_result.winner` "draw",
  `reason` "empty_deck"); the tests stub it.
- **Handbook.** One unit per `act`, one `place` per `act`, `STATUS: waiting` after an act; a future bid is not a held
  tiebreak; plan for running out of cards early and turn aggressive early, no stalling (owner instruction); the
  multi-target step forms; the new both-short rule.

Tests: `tests/test_r10.py` (22, fake adapter), `spec/agent_bridge_view_spec.lua` "round 12" (6, a real engine: the
Onslaught picker takes a repeated list and Spirit Master refuses one target; Reforge equips through the bridge's own
options; the bid facts; the corner stakes; Distract, Draining Presence, Noxious Fumes; stats, private lines, Heal),
and the round-9 clock tests moved to the new rule. Core mutations (11, on a copy) each turned the tests red.

## Round 11 (review8: games v09, v10) -- the Lua side

The principle stands. Lua side (`lua/agent_view.lua`, `scripts/agent_bridge/bridge.lua`); core.py's half was another
agent's this round.

- **B1, armed preventions at a pre-damage window.** At the `damage_about_to_be_dealt` swift window the hit has not
  landed and the pipeline has not run. `AB.pending_net` runs the pipeline's own order on the raw amount: the target's
  reductions (`Templates.reduced_for`), each armed one-shot prevention (a ward's `prevention`, Resonant Guard's
  `spell_count`: min(amount, X)), Frailty, an armed floor. The stakes' `damage` / `lethal` / mastery facts are the net.
  `pending` and `pre_damage = true` are new fields, and the AT STAKE tail says "pending: 9, Resonant Guard armed
  prevents 4 -> 5, not lethal (not applied yet: it lands after this window)". The later prompts (Protection's absorb,
  Andravon's Protection) sit inside the pipeline and already carry the net, so they are unchanged.
- **B3, deny per claimer.** `AB.husk_deny` stops only the claims a denier stops. Standing within 1" of the husk (now
  or after its moves) stops every claim; an engagement stops its own claimer only. "M1 (engaged with E7 now) denies
  E7's claim only", "E6's claim unopposed". One claimer keeps the old form ("E5 (charge on M3)"). An exhausted
  non-active unit has no moves and no attack plan (unchanged), so it is never a mover; an engagement it already has is
  a fact.
- **B4, the real source.** The damage's source is recorded where it enters (`AB.note_damage`: the console's
  `Combat.apply_damage` wrap; the mod's journal observer), with the spell resolving at that moment (`AB.spell_frame`:
  the top cast frame of `ResolutionStack`). A spell is `source = "Death's Call (spell, cast by E7)"` (a swift is cast by
  "the enemy" / "you"), with no attacker and no attack count. A granted attacker is named with its grant from the
  engine's own entry (`granted_actions[].door`): "attacker E9 (Dead-at-Arms, Dreadful Command grant)". The `[damage]`
  line and the journal name the spell: "lost 3 health to a spell (Death's Call)".
- **B5.** On every own action menu, `husk_short` lists the facts for a husk the active unit is not in claim range of
  but its AP left reaches along a legal path (`AB.husk_reach`): `{husk, unit, ap, rim, moves, text}`, text 'M3 has 1
  AP; husk_3 is 2.6" away: one more move reaches claim range'. A prompt raised inside an attack (Everkeep's trade,
  `context.step == "attack"`) has `mid_attack = true` and INFO "ATTACK DECLARED: it resolves (the roll, the damage)
  after this answer".
- **B6, B7.** A granted prompt's GRANT line names the grant's door (Relentless Surge, Dreadful Command, Command Beast)
  and only otherwise the last grant source in the lines. An enemy swift cast is an event line ("[swift] Blue casts
  Resonant Guard on E8 (...)"; not twice where the engine already printed "plays X in response to Y"). What an armed
  prevention took off a hit is measured on the engine's pipeline, around that one handler: "[prevent] Resonant Guard
  prevented 4 of 9 damage to M9" (console log; the mod's journal). A declined window and the hand stay hidden.
- **B9.** Dreadful Command's options: "M7 (Stitched Corpse): attack now: E3 (melee); or a move (spd 5")", the
  attacks from `Phases._get_granted_attack_targets` (the granted prompt's own list).
- **Small ones.** A staged entry keeps its number until it is placed (`AB.stage_no`; `res.staged[i].no`; the answer
  still sends the index, and the options keep the index's order: sorting by the new number changed option 1 and
  turned test_console's seed-3 option-1 game red). "destination off the battlefield" adds "(the whole base must end inside x -15..15, z
  -15..15: its base radius is 0.6" at (14.9,0))" in a refusal and in `check_move`. `rules Runefold` is core.py's lookup
  (done there).
- **Build.** `lua/agent_view.lua` is in `lua/_build_order.txt` after `bot.lua`. s63 F1b allows it (trial-point probes,
  restored, no move), and s92 F exempts its three NOISE strings.

**Owed by core.py** (the fields are in the reply now):
1. The AFTER line at a pre-damage window: when the answered prompt's `stakes.pre_damage` is true and the hp did not
   change, say "damage not applied yet: it lands after this window" instead of "(unchanged)".
2. B5's stop: a plan step `end` (or `end all`) right after a `move toward husk_N` step, at a menu whose `husk_short`
   has an entry for husk_N: "STOPPED before step k: <entry.text>", overridable with `end!`. At a reply whose
   decision has `mid_attack`, write "attack declared; it resolves after this answer" in place of "plan done".
3. Stable staged numbers: `_staged_named` must match "(staged N)" against `st["no"]` (fall back to `idx`) and send
   that entry's `idx`. Until then, a "(staged N)" naming a number that is no longer the index is refused as "not
   staged now", never placed wrongly.

Tests: `spec/agent_bridge_view_spec.lua` "round 13" (7, a real engine, seed 7: B1 with the engine landing the same
net, B3, B4, B5, B6 + B7, B9, the small ones) and `spec/s154_agent_view_spec.lua` J7 (the journal's prevention line and
spell name) and V2 (the listing). Against the round-10 bridge (`scripts/cache/bridge_snap_r10`) all 7 are red.
Mutations (15 wrong values, one per fact, on a copy): 15 of 15 red.

### Round 11b: the fix round (two reviews of S-C; core.py's owed half)

- **A hand leak, older than S-C.** `combos <unit>` read the hand of the UNIT'S OWNER: `combos E1` listed the
  opponent's hand spells that could target E1 ("spell on it: <card> (... echo, you have N): <text>"), and `combos`
  with no unit during the opponent's activation defaulted to the opponent's active unit. The code is the round-10
  bridge's, moved unchanged in S-C, so every console game since `combos` was added could show it. Now the hand, the
  menu and the deck guide are read for the viewer's own unit only; an enemy unit gets its printed skills and attack
  odds and "(an enemy unit: its seat's hand and menu are hidden ...)". Audited the same class (a hand, deck,
  staged or bid read whose seat comes from a unit or an argument): `known_spells`, the spell-card list, `view`
  (`me.hand` / `opp` sizes, `active` own-only), `clock` (sizes), `bid_facts`, `stage_info`, `grant_warnings`, the
  `FULL.*` builders (the item's own seat), `kill_plan` / `threats` (the viewer's hand, the enemy's size), the
  Andravon line (the enemy's hand SIZE, public), `place_near` (the viewer's staged); none other leaks. No module read
  of `bid_card`.
- **The journal's hand-gated prompts.** A prompt the engine raises only when the seat holds something, or whose
  answer is a secret choice, makes no line: `proactive_swift_window`, `swift_reaction`, `convoke_fallen`,
  `call_the_fallen` (a pick is its public reveal), `deaths_whisper`, `warding_insight`, `action_use_spelleater`,
  `soul_tethering`. Public reveals by their card text are named: Echo of Sarstan ("search your deck ... and reveal
  it"), Call the Fallen ("reveal it"), Demand Confession's reveal, answer and discard, Chaotic Impulse. A forced
  move (push, pull, swap, teleport) is shown to both seats, the moved unit's own included.
- **Robustness.** Trial-point probes are recorded before each write and put back at every entry point (a CLR
  exception in TTS unwinds past pcall); the body compares each option's label to the packet's; a remote row carries
  no `count_tag` / `accepted` (the bot's counters); the `UI_Decision.resolve` wrapper is marked on the table and calls
  the module loaded now (no stacking on a reload); `install` resets the per-game memories on a new game only.
- **core.py, the three owed items and one more.** The AFTER line at a pre-damage window says "damage not applied yet:
  it lands after this window"; an `end` / `end all` right after `move toward husk_N` stops with the husk_short text
  (`end!` ends anyway); a reply at a `mid_attack` prompt says "attack declared; it resolves after this answer"; a
  "(staged N)" is matched against the entry's `no`; and the menu right after `activate X` must be X's (another
  unit's stops with "X's activation ended; Y is up now").
- **Not changed:** the two-seat console still shows one seat the other's swift-window answer (core.py's
  `_opp_verdict` reads it); `docs/progress/phase_4d.md` section 7.

Tests: `spec/s154_agent_view_spec.lua` P2, Q1, J8-J11, R1, R2 (and F2 / J1 amended, H1 also scanning the query
replies); `scripts/agent_bridge/tests/test_r11b.py` (13). Each new test was red before its fix; 28 wrong-value
mutations on a copy, 28 red. test_console's TestConsoleRound4 is timing-dependent (the console's games are not
deterministic): `docs/progress/phase_4d.md` section 8.

## Round 12: hidden windows stay hidden; console games are reproducible

- **The opponent's hand-gated windows.** An opponent's answer to a prompt the engine raises only when that seat
  holds something, or whose answer is secret (`proactive_swift_window`, `swift_reaction`, `convoke_fallen`,
  `call_the_fallen`, `deaths_whisper`, `warding_insight`, `action_use_spelleater`, `soul_tethering`), reaches the
  other seat in no form: no event line, no "window passed" note, no stop. The `[OPP]` lines are built on the Lua
  side (`play_console/helpers.lua` writes one per answer, `lua/agent_view.lua` `AB.seat_line` / `AB.events` filter
  them), so the drop is there: `AB.HAND_GATED` (the journal's `AV.QUIET` now reads the same table), which also
  covers the opponent's own activation line (its answers are folded in as ", type: label"). core.py's `HAND_GATED` is the
  same set (`seat_events`, applied wherever events come in; test_r12 compares the two). A plan cut by such a window
  goes on when nothing this seat can read happened. That reply is identical to a plan no window cut (test_r12
  compares the two texts). A swift that is cast stops the plan, named by its public line ("Blue plays X in
  response to Y.", "[swift] Blue casts X ..."); the seat's own cast (Red / player1) does not count. "An answer
  with no line stops the plan" (round 8) is reversed: every answer has a line except a hand-gated one, so that
  stop would give the window away. A window not answered in time reads "the opponent is playing (no decision of
  yours within N s)", not "the enemy is still deciding its reaction". A public window (retaliation, absorb,
  Andravon's Protection) is unchanged: its decline is shown and noted.
- **Audit** (every place a seat reads the opponent's decision types or answers): core.py (`_pull`, `_deliver`, the
  routine answers, `_opp_verdict`, `_through_window`, `wait_for_turn`'s waiting JSON, `_end_all_run`'s wait text)
  fixed as above; two_seats.py (the waiting reply is `{"status": "waiting", "who": "opponent"}` for any opponent
  decision; the TIMEOUT line and `seat_summary` are the seat's own; the fallback's `type` / `pending` stay
  internal); bridge.lua (the waiting reply and the "opponent is deciding" error name no type; `opp_acted` only
  gates alarms, which report public harm); session.py (the trail records what the seat read; the referee's full
  record is the console's `decisions/game_0.jsonl`, untouched); cli.py and mcp_server.py relay core's text only.
  Left: the plan's wall-clock pause while the opponent's pilot answers a window, and the handbook line on
  windows (`HANDBOOK.md` line 62, not in this round's files: a hidden window's decline now has no note).
- **Reproducible console games.** The console played differently on two runs of the same seed with the same
  answers. Measured on seed 3 with option 1 throughout: the two runs went apart at decision 276 (an action menu's
  move options), then at the unit-activation order, which changes the game. Three sources: (1) spells.lua builds
  summon ids from `os.clock`; (2) the bot's terrain search stops a slice after `Bot.TERRAIN_SLICE_MS` of CPU time
  (`Bot._clock`); (3) the main one in practice: Lua 5.4 seeds its string hash per process, so `pairs()` visits
  string keys (`State.units` by unit id) in a new order in each run. `Game.set_deterministic` fixes (1) and (2) only:
  the harness's in-process replays never see (3). Now `console.lua det=1` sets `Game.set_deterministic(true)`
  after the engine loads, and installs a `pairs` that visits keys sorted, before the engine loads. The
  `ConsoleAdapter` passes `det=1` by default (`deterministic=False` turns it off). A plain `play_console` session and
  the bot_match harness are unchanged. Cost: about 30% more console time (seed 3: 68 s vs 52 s a game). A replay
  (`replay.lua`) of a det game needs `det=1` too. The harness has the same hash-seed order; its `det=1` is set
  before the engine loads, so there `Bot._clock` is never cleared (game.lua `Game.main`: found here, not changed).

Tests: `scripts/agent_bridge/tests/test_r12.py`, 13 tests: 8 on the Fake adapter, the console argv, the det
mechanism in a console (pairs sorted, a key removed mid-walk skipped, `Bot._clock` nil), the real console's
`AB.events`, and 2 whole-game comparisons gated by `AGENT_BRIDGE_CONSOLE=1`. Red before their fixes: the Fake ones
and the Lua one; both whole-game tests diverged at decision 276. test_r8_core: 6 fixtures amended with their reason
(a swift decline is now hidden; a cast fixture gets its public line). Mutations on a copy: 13 of 15 red. The two
green ones (the raw pairs; no `set_deterministic`) are against the whole-game test, which two runs pass by chance
when the hash seeds happen to agree; the mechanism test turns both red.

## Measured (stage 1, headless)

`python scripts/agent_bridge/selftest_game.py` plays a full game through the CLI with a scripted pilot (the
bot's first listed option at every decision) and prints the wake-ups, auto-answers and view sizes.

Round 3 (seed 3, the scripted option-1 pilot, 252 acts): full view mean 962 / max 1111 tokens, act reply mean
302 / max 672 (round 2: 911 / 1067 and 229 / 594). The rise is item 10: every reply now lists every unit in one
short line and every husk. The biggest replies are a relic claim (every relic with its text) and the first reply
after a whole enemy turn (its events, one line per enemy activation, plus the stats lines of units whose items
changed).

Round 8 (seed 3 selftest): full view mean 1100 / max 1439, act reply mean 351 / max 688.

Round 9 (review6: forecasts cut, flagged moves stop; seed 3 selftest, the scripted pilot answering a stop with
`N!`): full view mean 1150 / max 1540, act reply mean 365 / max 698. The same selftest on the same tree before round
9 measured 1146 / 1498 and 363 / 693 (the engine changed since round 8's 1100 / 1439, so that pair is not the
baseline): the cut lines (RACE expected / kill %, the danger and claim-win warnings) are gone, the facts that
replace them (claims now, units worth the points needed, the deck clock's earlier-after line) and the extra STOPPED
replies keep the totals level, not lower.

Round 10 (review7; seed 3 selftest, 276 acts, player2 by mastery in round 9, 0 refusals, 140 s): full view mean
1186 / max 1549, act reply mean 370 / max 717 (round 9: 1150 / 1540 and 365 / 698; the engine changed in between,
so the pair is not an exact baseline). The additions are the BID FACTS line at bids, the corner stakes at the setup
bid and zone choice, and the multi-target / AP-cap notes where they apply.

Round 4 (seed 3, the same scripted pilot, 284 acts): full view mean 829 / max 1011, act reply mean 287 / max 541.
Every decision of the seat now reaches the agent (terrain and husk placement, mulligan, bids, items, absorbs,
Andravon's Protection, Knockback, retaliation, swift windows, claim order); auto-answers fell to dice,
confirmations and single-answer prompts (23). Reaction wake-ups with standing orders ("absorb if prevents defeat;
absorb if saves 3 on cost 5; andravon if prevents defeat; andravon if saves 3; swift shield of andravos vs any;
reserve 2; retaliate always; push max; claim first") against none: seed 7102 10 -> 0, seed 7140 9 -> 2 (13
answered by the orders in each). The game record of the agent's requests and replies is
`<game folder>/agent_trail.jsonl`; `serve --workdir` sets the folder (default `scripts/cache/bridge_games/<name>/`).

How a swift window reaches a headless agent seat: the console plays the seat as a bot seat (dice, drops and carries
run headless), so `bridge.lua` answers `State.is_bot` with false for that seat at the one read in
`spells_swift.lua` that decides between the bot's silent chooser and a human seat's prompt
(`local responder_is_bot = ...`), found by the source line, not its number. The engine's remote seat (S152,
`docs/progress/phase_4b.md`) does this properly (`State.is_remote`, `State.bot_picks`); the console's move to it is
owed (`docs/progress/phase_4d.md` section 2: the flag raises prompt types core.py does not answer yet).

## Round 12b -- the Python side (review9: games v11, v12)

core.py, the handbook, DECKS.md, mcp_server.py and two small entry points (cli.py `deck`, adapter.py's `deck` query
op). The Lua side's half is its own section.

- **The `!!! DECK` alarm and `end all`** (review9 section 6: `end all!` was the stall tool in three of four stalls).
  The alarm gains the points needed from the totals now: short first, "+N needed before it (40 or more and ahead of
  the enemy's M)" with N = max(40 - mine, theirs - mine + 1); both short, "+N net needed to be ahead there (your gain
  minus the enemy's)" with N = theirs - mine + 1. While the alarm is up, `end all` and `end all!` stop once a round
  at the first unit whose menu still has a legal attack, charge or non-swift cast (`Core._deck_stop`), with the
  alarm, both totals and what is legal; the next `end all!` that round passes. The unit a plain `end` named before
  an `end all` is not stopped.
- **Plans.** A step naming an answer of a prompt that is not open (an auto-resolved last target, "do not distract"
  when no Distract prompt came) reads "step N 'X' not needed: <prompt> did not open" and the plan goes on
  (`_not_needed`: the labels of every non-action prompt seen, plus Distract's; never an action step, a bare number or
  the first step at the shown menu; at a new prompt only when the next step answers it or none is left). `end` then
  `end all[!]` still runs as one (the plain `end` ends this unit even with a legal attack) but is reported as two
  steps, each naming what it ended. After a refused step, or a step not read at the unit's own menu, the reply says
  "M3 is still active with 2 AP; 'end' ends its activation with that AP unused (it stays exhausted this round: no way
  back to the unit choice)": the engine has none (the unit is exhausted at the start of its activation,
  actions.lua `_begin_activation_commit`; game_rules.md 6.1; the move Undo, state.lua, is a different thing and the
  bridge never offers it). A generic refusal ("did not carry it out") lifts the engine's own line from that step's
  events ("the engine said: Frenzied: must charge an enemy first", review9 S1 #161).
- **Answers.** A point (`X,Z`, `at X,Z`, `@(X,Z)`) picks the listed option at that point at any prompt and is sent as
  a destination at position / point / granted-move prompts (review9 B16(1)). A bare number at a prompt the seat was
  not shown is accepted only right after a bare number, when neither prompt is an action menu (Deadly Bargain's two
  menus); each bare-number answer names its prompt ("(at <type>: <prompt>)").
- **Noise.** The idle WARNING names the hand's casts once a round (again when the set changes; the unit's own
  attacks, charges and skills always); "Undo no longer available" is dropped (the bridge has no undo step).
- **Outcomes.** After a plan with a cast or a cancel: `ECHO a -> b (nothing spent | spent N)`, read from the view
  before and after (only when a view was taken after the plan), and "MOVED since this plan began (other than M1):
  E8 (a,b) -> (c,d), now N\" from M1" (rim from the view's active line). The AFTER line of a reaction names the
  absorber's health too when the prompt named one.
- **Private lines (Mind Harvest, review9 E1).** A decision or answer reply's `private` list is shown to that seat
  only ("PRIVATE (your seat only): ..."), never in the summary; an event line "[private <seat>] ..." is kept for that
  seat and dropped for any other (and while the seat is unknown).
- **Helpers.** `threats` appends "ENEMY RANGED REACH (rim to rim, the engine's range): E4 Deadeye Archer 10\" (15\"
  after one move)" when the query reply carries `ranged_reach`. `deck` (CLI `deck`, MCP tool `deck`, both served as
  `state` detail "deck", so session.py needed no change): the Lua `deck` query's cards as a multiset sorted by
  name; "deck: not available (...)" when the game side does not answer it.
- **`end all` harm after the round's last unit** (review9 item 8): harm the enemy did while the seat has no unit
  left in that round (the next decision is a later round, or the game is over) is a line "(meanwhile the enemy:
  ...)", not a stop; every stop with a unit of the round left stays.
- **Minor rows.** Chaotic Impulse's prompt says the echo is paid (B11, FAQ "A: Yes"); prompt lines for Distract
  (it exhausts a unit that has not activated) and Call the Fallen (from your deck); no deck clock after game over
  (B16(10)); "since the start of R_k" only over rounds whose every seen total was the same (B16(11)); core's
  HAND_GATED adds `liastrum_transmuter` (the Lua list has it, review9 S2); the MCP instructions no longer say
  initiative decides a both-short Refresh (the owner ruling of 2026-11-20 made that false).
- **Handbook** (33294 -> 34808 characters): the window line (round 12: a hidden window is never shown), Frenzied
  with its text and the FAQ quotes, deck removal that is not a draw, rim-to-rim RNG and "within N", the whole base
  on the board, front units first in a clump, "not needed" steps, a refused step's state, the alarm's `+N` and the
  `end all` stop, `end` + `end all` reported apart, bare numbers across two menus, point answers at granted moves,
  `ECHO` / `MOVED`, `deck`, banishing gives no mastery; trimmed three repeated play lessons to pay for it.

Wanted from the Lua side (core reads each defensively): the `deck` query (`{"cards": [names | {card, n, type,
cost}]}` for the requesting seat only); `private` (a list of strings) in the caster's decision / answer reply for
Mind Harvest's look at the hand, or an event line "[private <seat>] ..."; `ranged_reach` (`[{id, card, rng,
move_reach}]`) in the `threats` reply.

Tests: `scripts/agent_bridge/tests/test_r12b.py` (34). Amended with their reason: test_r11 (the two-step report),
test_r12 (HAND_GATED has 9). Mutations on a copy (scratchpad r12b_py_mut, wrong values, test_r12b plus the two
amended tests): 29 of 29 red.

## Round 12b -- the Lua side (review9: games v11, v12)

`lua/agent_view.lua`, `scripts/agent_bridge/bridge.lua`, `scripts/play_console/helpers.lua`, one engine observer in
`lua/phases.lua` (`docs/progress/phase_4g.md`). The principle stands: single engine checks as facts.

- **S1, Frenzied / Single Minded.** The action menu keeps only what the engine's door accepts now: each move / shift /
  attack / charge / skill option goes through `Phases.action_gate_refusal`, and the end is dropped while
  `Actions.frenzied_charge_required` holds (`Actions.end_activation` refuses it). Spells, relic and legacy verbs pass,
  as the engine passes them. A dropped option is named with the engine's reason: "NOT OFFERED (the engine refuses them
  now): end activation (Frenzied: must charge an enemy); move toward E9 ... (Frenzied: must charge an enemy first)".
  The FRENZIED line states the gate: it refuses end, move, shift, attack and skills until the charge; it accepts a
  charge, spells (FAQ FRENZIED quoted), relic and legacy actions; the duty goes when no charge is possible.
- **S2.** `liastrum_transmuter` joins `AB.HAND_GATED` (raised only with a spell the discount makes castable; 9 types,
  the same as core.py's). The brief's "the seat's OWN swift_reaction decline line" does not exist: a seat's own
  answers were never its events (`seat_line` drops them); the 88 lines in v12 p1 were the opponent's, dropped by
  round 12.
- **B1, B2, B13.** The `[OPP]` line of a raw-value answer (console `send`: label "me") or the bot's "generic"
  envelope is its public part (`AB.opp_answer_text`, called by helpers.lua): "cast Writhing Pain", "E12 (Fleshripper)
  (for Writhing Pain)", "to (5.0,5.8) (for Cataclysmic Blast)", "decline distract". A card picked from the hand outside a
  public play stays "(a hidden choice)". Revealed by the card text, and named: Rippling Potential's picks, Chaotic
  Impulse's card, Echo of Sarstan and Demand Confession (as the journal). Andravon's Protection's discard stays "(a
  hidden choice)" (the standing behaviour, two specs; whether it is public once discarded is an owner question).
  Every channel cast is a line too: "[spell] Blue casts Writhing Pain (channel) on M12" (the `[swift]` form is
  unchanged, so core.py's SWIFT_CAST is unchanged). A bare "-> generic" reads "-> answered".
- **B3.** `AB.can_cast_next(seat, card)`: the engine's `Spells.can_play_spell` with the seat as caster; with no
  activation of its own running, judged once with an activation of its first unit not yet activated (put back at
  once, and at every entry point by `AB.probe_recover`). The kill plan's "cards in hand (... castable as at your next
  activation (judged for M3))" line now prints between activations. Only the seat's own hand.
- **E1, Mind Harvest.** The caster alone gets the whole hand once, as `[private player1] MIND HARVEST: you look at the
  enemy's hand, R6 (3 cards): ...` in its events (`docs/progress/phase_4g.md`).
- **B6, the deck clock.** No `clock` in the view once the game is over. `AB.short_round` was one Refresh early in
  setup: round 1 has no Refresh (game_sequence.md), so 23 cards are short at R13 in setup as at deploy (the old
  formula said R12; item 6's spec setup arm amended with its reason). `clock.*.deck_takers`: the known effects that take
  cards without a draw ("search your deck", "top card(s) of your deck"). `AB.DECK_TAKE` (Rippling Potential up to 2,
  Echo of Sarstan 1, Duplicate 1, Choice of Brutality 2, Call the Fallen 1, Chaotic Impulse 1) and
  `AB.deck_take_fact`: "DECK: this takes up to 2 cards off your deck (23 -> 21): your first Refresh short moves from R15
  to R14 (the enemy's: R15)", on the menu's cast option, the swift option, the slot / call_the_fallen / echo_of_sarstan
  / chaotic_impulse prompts. A Chaotic Impulse discard is a public line: "[Chaotic Impulse] Red reveals Boar from the
  top of its deck and discards it (not a spell; deck now 12)" (console and journal).
- **B5.** Query `deck` (`AB.own_deck`): the seat's own deck as a sorted multiset, `{cards = [{card, n, type, cost}],
  deck, text}`; the engine's deck list is the decklist minus every card that left it, so it is that subtraction.
  Duplicate with no copy of an ally's card in the deck: the cast option and the target say "(does nothing now: no copy
  of X in your deck ...)" (`useful = false`), by the engine's own search rule (exact name).
- **B4.** The equip select lists only `Phases._get_equip_targets(pk, item, {deploy_phase = true})`'s bearers (no Clumsy
  unit, a free slot). The equip picker's bearer options are `kind = "equip"`, `card`, label "equip X on M2 (card)".
- **B7, B14.** bridge.lua: a spell's point (a blast centre, a deploy point) never reports `moved_to` for the active
  unit; a point that does move the prompt's unit (Telekinesis) reports it when it moved. A move delivered and held by a
  prompt first (an enemy's free hit) reports `move_waiting` ({unit, x, z, to_x, to_z, text: "M13 has not moved yet ...
  waits on a prompt the engine raised first"}), never "moved to" its start. A re-prompted answer's `reason` is the
  engine's own line before the re-prompt ("Telekinesis: ... (the engine asks again)"), not "(table {...})".
  REASON_WORDS add "No valid", "must charge", "may only", "locked into".
- **B8, B10.** The kill plan's ONLY AFTER also holds when the board as it stands gives a step's unit a different plan
  (via, kind or point). `own_blockers`: a blocker that has activated is said so ("M10 has activated this round and
  cannot move before the next one", `boxed = true` when none can move); "move X first" stays for one that can.
- **Position prompts (B16 (3), (4)).** Points the prompt's own check accepts, ring by ring round the unit it moves (1
  to 8"), first; for Cataclysmic Blast each enemy's own spot, most enemies within 3" first.
- **B9, B11, B15.** The Transmuter prompt: "LIASTRUM TRANSMUTER (your Legacy Liena, Who Dreams): ... the spells it lets
  you play now, each 2 echo less: X (5 -> 3 echo); you have N echo; a decline spends nothing ...". Chaotic Impulse: "play
  it now paying its echo (5; you have 4), or it stays on top of your deck" (the engine charges the echo, FAQ; a spell
  not played stays on top, owner ruling 2026-11-15). MASTERY PENDING: a unit with `_defeating` still in State.units has
  its award (`Combat.defeat_mastery`) shown on every prompt until the defeat completes.
- **Small (B16 (7), (14), (18)).** "would stack on another unit" names the bases it would overlap; `combos` with no
  unit takes the seat's first unit not yet activated; Phasing (an item's grant included) is a trait. `threats` adds
  `ranged_reach` ({id, card, rng, move_reach}, rim to rim) for core.py.

Not done: B16 (5) the husk prompt's three bot points, (6) deploy points that collide within one plan, (17) a mirrored
move's free hits; from v13 / v14: the kill plan's hop point with no line of sight, Persist "NOT applied" in its
headline, "no charge: no line of sight" without the blocker, Battle Cry's rank reason, Divine Retribution's damage
source. Rules items: see the round's report (review9 section 7 stands; none ruled here).

Tests: `spec/s157_round12_view_spec.lua` (16: 11 on a small board, 5 on the seed-7 game); `agent_bridge_view_spec`
item 6 amended (setup Refresh). Mutations on a copy (scratchpad r12b_lua_mut, one wrong value per fix): 37 of 37 red
(the first pass had 6 green, each a test that could not see its fix; tightened, then red).

## Round 12c -- the Python side (review9b: games v13, v14)

core.py, the handbook, DECKS.md, mcp_server.py (the `orders` tool text). Facts only; no new advice line.

- **Mirroring the Lua side's round 12b.** Chaotic Impulse's help: played paying its echo, "or it stays on top of your
  deck"; a `liastrum_transmuter` help line. A Frenzied menu without its `end`: an `end` / `end!` step, `end all[!]`
  and `end` + `end all` stop once with "the engine refuses 'end' for M1 now (Frenzied: must charge an enemy)", nothing
  sent, the NOT OFFERED line once (in INFO), no "'end' ends its activation" note (`Core._end_refused`: a `gated` list
  when the Lua side sends one, else the NOT OFFERED text). `move_waiting`: its text is the step's line, never "moved
  to". `useful = false` / `why_not` on a spell option or a spell's target stops once ("cast Duplicate would do nothing
  now: ..."); `!` sends it. The equip picker's `kind = "equip"` options take `M2`, `target M2`, `on M2`, `equip M2`,
  `equip X on M2`, `X on M2` (an item named must match), and a plan's `equip X on M2` answers the picker after the item
  pick. Event forms: `SWIFT_CAST` also reads `[spell] <Seat> casts ...` (an enemy channel inside this seat's activation
  is a Quicken reaction and stops a plan; the seat's own never); `-> decline absorb` reads as a decline, `-> absorb`,
  `-> cast X`, `-> E12 (card) (for X)` as acts (OPP_DECLINED unchanged: it already matched); `[private Red]` is kept
  for player1 as `[private player1]` is (every path goes through `seat_events`; a waiting reply with no seat drops
  it). The clock line names each side's `extra_draws` and `deck_takers` (`[draws: ...; takes off it: ...]`); a DECK
  fact already in INFO or an earlier option is not repeated in OPTION TEXT; MASTERY PENDING stays in INFO only.
- **N9.** A plain `end` after earlier steps stops when the menu now offers an attack, charge, useful skill or cast
  the unit's first menu in this plan did not ("STOPPED before step 2 ('end'): M3 has 1 AP and an earlier step made
  legal: skill Battle Cry on M2 (... 'end!' ends anyway)"); quiet when nothing is new (`_legal_now`, `_newly_legal`).
- **N11.** `swift <card> when <E5 | seeker | carrier | any> activates [and can attack <M3 | seeker | carrier |
  any>]` answers activation-start windows only; `vs` orders answer reaction windows only (a `vs any` no longer casts
  at an activation start). The kind is read defensively (`Orders.trigger_kind`: `trigger` / `window` / `swift_window`
  / the stakes' window / INFO's "window: X", "activat" in any); the activating unit from the Lua side's `activating`
  or `stakes.activation` (`{unit, seeker, carrier, can_attack, can_attack_carrier, can_attack_seeker}`), else the
  last view. A `can attack` condition with no reach data wakes the agent. The `orders` listing tags each swift order
  `[reaction windows]` / `[activation starts]` / `[every window]`.
- **N18.** The Lua side's leave stop ("M6 leaves its engagement: E5 (hit ...) gets a free hit before it moves") is in
  `stops`, so it already stops; core also reads a separate `leaves` field (ids, entries or a text) and never doubles
  the line.
- **N19.** At `turn:placement:*` a point (`X,Z`, `X,Z yaw N`, `terrain at X,Z`, `husk X,Z`, `place X,Z`) picks the
  listed option at it (and its yaw), else is sent as `{destination = {x, z}, yaw}`; the same placement prompt back is
  REFUSED ("the piece was not placed there"). The TERRAIN list shows at each placement prompt when it changed and once
  after placement (the first full view came before any piece was down).
- **Ruling 21** (Andravon's Protection paid: discard and amount public): nothing in core keeps the Lua line out;
  a decline adds nothing beyond the standing public-window note (test only).
- **Small rows.** N20(4) retaliation help names moves, charges, shots, provoking abilities and Counterattack /
  Riposte; N20(6) the new-prompt stop carries the matcher's reason; N20(7) an attack step on a defeated target says so;
  N22 Relentless Surge's help is its text and cost (the "Pays when ..." advice cut).
- **Hidden information (part 3).** `core.lua_hand_gated()` reads `AB.HAND_GATED` from lua/agent_view.lua at import
  (the table, and any later `AB.HAND_GATED.x = true` line; comments skipped); `HAND_GATED` is that set united with
  `HAND_GATED_FALLBACK` (the round-12b nine, used where the Lua file is not beside core). The Lua table now has 11
  (`deploy_equip_select`, `deploy_equip_target`, review9b N3), filtered by core with no Python edit.
- **Remote console seats** (the Lua side's routing of bot-made choices to the agent seat). PROMPT_HELP lines for
  `enforce_balance_discard`, `concurrent_trigger_order`, `concurrent_trigger_side`, `essence_burst`, `soul_sacrifice`,
  `catalyst`, `convoke_fallen`, `necrophage`, `proactive_swift_window`, `demand_confession_discard`,
  `triumvirate_refresh`. Their answers go by option code (the Lua `send` value, "k1" / "player1", never parsed by
  core); a step names an option by its label, or by a bare unit id when exactly one option names that unit.
  `proactive_swift_window` (every quiet point / swift step with a castable swift, now a prompt) is passed by the
  standing orders without waking the agent and with no note, unless a card offered has a `swift <card> at quiet
  points` order; one `QUIET POINTS: castable then and passed for you: X` line names each card once. Core keeps no
  public-answer list (the Lua PUBLIC_OPP has the three new types); the dead `orders proactive` query is left in
  `set_orders` (adapter-owned, harmless).
- **Docs.** DECKS.md: the five "play it early, while the echo is spare" tags (Barter, Gift of Flesh, Mind Harvest,
  Spell Plunder, Hunter's Sense) and Call Spellbound's "When: early" replaced by facts or dropped; the header says a
  shown fact beats a tag hint. DECKS.md is written by decks.py (`WHEN["card_advantage"]`, `WHEN["echo_advantage"]`,
  Call Spellbound's hint): the same change is owed there or a regeneration reverts it. HANDBOOK (36307 -> 36977
  characters): the `when ... activates` orders, the leave stop, Frenzied's refused `end`, the N9 stop, free placement
  points and the terrain list, Hunter's Sense as a deck taker, every move 1 AP, Runefold's "being fixed" line made a
  fact; "Do not play for the opponent's deck to run out: a human does not overdraw" replaced (the Refresh draws are
  not optional); three repeated lines cut to pay for it.

Wanted from the Lua side: a free placement point (`turn:placement:*` with `{destination, yaw}`: `Bot.carry` of the
piece or the next tray husk through the drop door; today bridge.lua `send`s it to `Bot._resolve`, which no placement
takes, so core reports it REFUSED); a spread of legal placement points and a deck fact for a terrain skill (N19); the
`gated` list as a decision field (core reads the INFO text meanwhile).

Tests: `scripts/agent_bridge/tests/test_r12c.py` (50); test_r12 amended with its reason (the hard-coded count of 9
is gone). The 13 Fake-adapter modules: 353 tests green; test_two_seats (a whole console game) did not finish in 40
minutes while the Lua tree was being edited and was stopped (not judged). Mutations on a copy (scratchpad
r12c_p_mut, one wrong value per fix, test_r12c + test_r12's core class + test_r12b): 54 of 54 red. The first pass was worthless and is not
counted: test_r12's console classes cannot start in the copy (no engine), so its baseline was red; after scoping the
run, 2 of 48 were green: a retaliation-help mutation the test could not see (tightened) and the `_subprompt` equip
parse, unreachable (the item picker lists item and bearer together), so removed.

## Round 12c -- the Lua side (view facts) (review9b: games v13, v14)

`lua/agent_view.lua`, `scripts/agent_bridge/bridge.lua`. Single engine checks as facts; no engine file changed.

- **N2, an engaged unit moves away and attacks.** `AB.reach_one` searched "after a move" only for a unit not engaged;
  an engaged unit may move away (rules 6.6: each engaged enemy gets a free hit first). The gate is gone; the free hits
  are the engine's own disengage list (`AB.leave_hits`: `Engagement.get_retaliators(uid, "move" | "charge")`, so a
  Nimble unit draws none). `after_move.free_hits`, `charge_free_hits` and the plan's `free_hits` carry them; every
  consumer names them: `threats` ("E4 melee (after a move (leaving its engagement draws free hits from M5)): ..."),
  the kill plan's step and its `exposed there to`, the RACE attackers, an activation window's attackers. A claimer in
  claim range refused only by the other side's units (engaged with it, or within 1" of the husk: `AB.held_back`) is a
  fact in the view's husks (`held_back`, strings) and in `husks`: "E5 is in claim range of husk_5, held back only by
  M11 (hp 1; E5 can attack it this round)".
- **N3.** `deploy_equip_select` and `deploy_equip_target` join `AB.HAND_GATED` (11 types): the deploy equip step opens
  only with an attachment in hand or a swap (`Phases._prompt_deploy_equip`'s auto-skip). The equip itself is told by
  the engine's "equips" line and the journal's on_item_equipped. The audit of every prompt type is below.
- **N7, N8, carriers.** `AB.carrier_spot`: the husk a carrier leaves where it falls (at its centre: a plain defeat does
  not nudge it), measured as `Endgame.can_claim_relic` measures (`Movement.is_within_position` with the husk's
  radius: rim to rim, 1", line of effect). `husks`: "if carrier M2 falls: a husk at (4.1,-8.8): an enemy claim there
  now DENIED by M1 (0.7" from the husk)" / "NOT denied (nearest yours M1 (1.2" from the husk))". The view's
  `race.me` / `race.opp` gain `carriers` (the other side's carriers, at any total, 40 or more included):
  `{target, worth, penalty, below_win, by, text}`, text "M1 carrier: its defeat gives the enemy +6, you -10 (42 -> 32,
  below 40); a husk at ...: ...; attackable this round by E4 (leaving its engagement draws free hits from M5)".
  core.py renders `text`.
- **N4, N5, N6, the enemy legacy.** `State._legacy_effects` holds the legacy CARD's name, so the old compare with
  "Andravon's Protection" never matched (dead code). `AB.has_legacy` reads it as the bot does (`card_has_skill`). The
  modifiers list Andravon's Protection (its hand size, public) and Divine Retribution; the kill plan adds an
  ANDRAVON'S PROTECTION bound in the PROTECTION line's form (the plan's first N attacks, N = that hand size, each up
  to 3 less). Delegated ruling 21: a PAID Andravon's Protection is public: "[OPP] andravons_protection -> discards
  Answer the Call: prevents 3 of 6 damage to E5 (...)" (`AB.andravon_paid_text`, console and journal); a decline is
  its plain line. Three standing specs kept it hidden (s154 J2, agent_bridge_view_spec "two piloted seats", s157 B16):
  amended with the ruling as the reason. Divine Retribution's damage: "a Divine Retribution attack by E5 (Rogarth)
  (graze, d20 7)", from the engine's own context (source "legacy", `source_unit_id`, `source_context.attack`).
- **N11.** At an `enemy_activation_start` window the stakes are the activating enemy with `mine = false` (no order
  written for a window on the seat's own unit fires) and `stakes.activation` `{unit, card, seeker, carrier,
  can_attack, can_attack_carrier, can_attack_seeker, text}` (the reach check per own unit, into `attacks_note`); the
  decision carries the same as `activating` (`id` for `unit`) and `swift_window = {kind = "activation", unit}`; INFO
  quotes each offered swift's text.
- **N13.** A spell target the spell defeats ("That ally is defeated": Corpse Explosion) that is the active unit: "(M11
  is the active unit: this defeats it, which ends this activation; its 1 AP left are lost; the open grant of M7
  (Dreadful Command) lost; no Dreadful Command grant follows (the engine grants it only while the activation runs))",
  `ends_activation = true` on the option.
- **N14, N18.** With Persist available (the skill, and not exhausted: the handler's own gate) the kill plan's headline
  is "cumulative kill 40% with Persist used on its first lethal damage (96% if its owner does not use it)"
  (`AB.swings_kill_persist`); an exhausted holder reads "Persist (NOT applied: not available: exhausted)". A move or
  a charge of an engaged unit stops: "M6 leaves its engagement: E5 (hit 55% for 5, graze ...) gets a free hit before
  it moves (rules 6.6, refreshed or exhausted; hp 13)", in `stops`, so core.py's existing stop carries it.
- **N15.** Hunter's Sense is a deck taker (`AB.DECK_TAKE`, 1 card; the clock's takers read "top three cards of your
  deck"); its pick prompt lists the top cards from the seat's own look ("the top 3 cards of your deck: Boar, Boar,
  Unmake (the options list each name once); the card says 'Add one to your hand': no decline"). No decline is right:
  the text is imperative and the slot is `mandatory` (spells.lua).
- **N19, placement.** Beside the bot's points the placement options list up to 8 "(spread)" points
  (`AB.placement_spread`: a 4" lattice for terrain at both yaws, 3" for husks, each checked by the engine's own
  `Placement.validate_terrain_placement` / `validate_husk_placement`, picked farthest from every point already
  offered, each re-checked at the bot's settle jitters), before "skip terrain". A free point (core.py sends
  `{destination, yaw}`) is judged the same way and carried as the bot carries its own (`AB.placement_answer`,
  `Bot.carry`); a refused point sends nothing and gives the engine's reason. The placement INFO gives the terrain
  placed so far and, per skill of the piece, the seat's OWN cards (deck, hand, Seeker, Legacy) its text names
  (`AB.terrain_deck_facts`: a skill named in the text, "non-flying" -> Flying, "channels" -> the channel spells).
- **Leftovers.** A line-of-sight refusal names the blockers on the centre line ("(the centre line is blocked by M9
  (...), husk_2)", `Movement.has_los`); a kill-plan move step whose hop point the attack check refuses on the board
  as it stands says so and is ONLY AFTER the earlier steps; Battle Cry's "no valid target" names the failing term per
  candidate (rank, range, once per ally, the user); deploy points of two staged units whose bases overlap say "(its
  base overlaps option 4's: not both)" (`excludes`); a mirrored move names the engaged allies that would draw free
  hits; the mulligan draws 7 - (taken + 1); N10 a skill extender (Battle Cry) counts in COULD lines only through the
  engine's target check, from a source that can still use it; N12 a reopened window says "this damage is already
  prevented"; N17 Caldera's Fist names the damage's source (`DAMAGE_PROMPTS`); N20 (8) Answer the Call's point
  prompt; N21 (9) the free-hit stops quote rules 6.6; the decision carries `gated` (core.py reads it).
- **Not done:** N9, N20 (4), (6), (7), N22 (core.py's, done there); the Caldera's Fist / Answer the Call / Consume
  Carcass picks of N5 (each needs its own text check); N7's line on a carrier's own move reply; N12's engine filter,
  N17's `attacker_id` in the engine's context, N6's roll line (engine files); N20 (1), (5); N21 (1)-(8) except (7).
- **Cost.** An engaged unit now runs the same "move then attack" search as a free one (up to 40 move checks per
  pair, inside the existing distance bound): it grows with the engaged units on the board. The placement spread: at
  most 98 terrain checks (49 points x 2 yaws) or 121 husk checks, plus up to 8 x 5 jitter checks, once per piece
  (memoised by stage, piece and placement count).

Prompt types whose OPENING depends on the seat's hidden cards (the N3 audit, with the gate): `swift_reaction` (a
matching swift in hand), `proactive_swift_window` (a castable swift), `convoke_fallen` / `call_the_fallen` (a deck
match), `liastrum_transmuter` (legacies.lua find_playable), `soul_tethering` (a basic Fallen in hand),
`action_use_spelleater`, `deploy_equip_select` / `deploy_equip_target` (phases.lua `Phases._prompt_deploy_equip`:
"Auto-skip when the player holds zero attachments AND has no swap"); secret answers: `deaths_whisper`,
`warding_insight`. Checked and public: `andravons_protection`, `relentless_surge`, `jinx_discard`,
`enforce_balance_discard` (hand SIZES), `catalyst`, `essence_burst`, `mystic_reverberation`, `runefold_pick` and
`salvage_pick` (discard piles), `necrophage`, `arks_vision` / `hammerhafts_heritage_draw` (deck SIZE),
`action_select_skill_discard_spell` (the skill's use is public).

Tests: `spec/s159_round12c_view_spec.lua` (22, a small board each). Amended with their reason: s154 J2,
agent_bridge_view_spec "two piloted seats", s157 B16 (ruling 21). Mutations on a copy (scratchpad r12c_b_mut, one
wrong value per fix): 46 of 46 red (the first pass had 2 green, the spread's maximin and the trait's skill match, each
a test that could not see its fix; tightened, then red). No cover: the kill-plan hop check, the N13 option tag (its
tail function is covered), N20 (8), the `gated` field, the rules 6.6 quotes.

decks.py (scripts/agent_bridge, generates DECKS.md): the `card_advantage` / `echo_advantage` "play it early" hints are
gone; `CARD_FACT` (Barter, Spell Plunder, Hunter's Sense) and `AP_FACT` (Call Spellbound, in place of "When: early")
give the facts; the header and two combo lines match the hand-edited DECKS.md. A regeneration into a temp file is
byte-identical to DECKS.md (not overwritten).

## Round 12d: after the gates

A gate run after round 12c had one red example and one lint warning; with them, a few known faults.

- **Line of sight, the base variant** (s64 F2 was red): `AB.los_blockers_tail` traced `Movement.has_los` to the
  target's CENTRE, a fact that can disagree with the engine (S64, G32: unit-to-unit LoS is traced to ANY point of the
  target's base). It now calls the engine's own unit-to-unit trace, `Movement.has_los_to_base` (with Pinpoint's opts,
  as `Combat.validate_ranged_attack` and the charge door call it); the blockers it names are the centre line's, and
  only when the whole base is hidden. The hop-point check already used the attack menu's own check
  (`AB.attack_ok_from`). The fence is unchanged. s159 "round 12d. the blocker names...": a Z offset found by the
  engine's predicates where the centre is hidden and a rim point is seen; the tail is "" there.
- **The placement spread offered nothing** past the first piece (the 4" lattice had no legal point; `bd = -1` left
  only (0,0) as a first point). Now a 1" lattice, the bot's exact bounds prefilter (no validator call), then a lazy
  farthest-point pick, roomy candidates first (a centre-and-radius estimate of the gap to the placed pieces, the husks,
  the zones), each checked by the engine with the bot's jitters; a refusal drops its neighbours within 2"; no two
  offered points within 2"; at most `AB.PLACE_SPREAD_CALLS` = 300 validator calls per piece, counted in
  `AB._spread.calls`, the footprint probed once. Spread points are not re-checked when they become options. Seed 3,
  validator calls per piece (taken = {}): terrain 40 / 68 / 55 / 67 / 84 / 105 / 249 / 231 (8, 8, 8, 8, 8, 8, 3, 1
  points), husks 40 / 40 (8, 8). The refusal prints the point with `AB.num` ("(999,999)", not "(999.0,999.0)").
- **adapter.py `yaw`**: `check_value` takes a finite numeric `yaw` in a placement answer only (keys within
  destination / position / yaw, with a point); test_r12e's console test has its expectedFailure marker removed.
- **agent_link.lua**, the verifier's four items (docs/progress/phase_4f.md section 7, "Verifier round"): a 401 once the
  game's last word (a /bye) is queued or sent drops the link instead of re-pairing; the hello 409 count resets with
  `_token_refused`; the reload Cancel's generation bump and the bye-time retry cap now have cover.
- **Engine**: Caldera's Fist's decision context carries `attacker_id`; Price of Devotion's window filter also refuses a
  blow no longer lethal (the ally's live health above it, healed earlier in the same window).

## Round 13 -- the Python side (reviews 10a-10d: games v15-v18)

core.py, cli.py, mcp_server.py, the handbook, decks.py / DECKS.md. Facts only; the Lua side's half is its own section.

- **U1, hidden windows (SEVERE, review10b).** A plan stopped with "the turn passed to the opponent" (or ended
  `STATUS: waiting`) when an answer to a non-action prompt mid-activation (Ark's Vision, Warding Insight, Soul
  Sacrifice) was followed by an opponent quiet-point window, and went on when there was none: the stop told the seat
  the opponent held a castable swift. Cause: `_through_window` waited only after an `action_*` / target prompt, and
  the routine follow-up path only when the plan had seen the unit's menu. Now one rule, from what the seat knows only
  (`Core._next_is_mine`): its own activation still runs after the answer, whatever the prompt type (the menu, the
  unit choice, the game side's `own_activation` when sent, else the last view's active unit); or it answered `I go
  first` (the engine has a `first_activator_declared` window); or it ended an activation while the enemy has no unit
  left this round and it has. Then any opponent decision is waited through (the usual `window_wait_s`), after the
  plan's last step too, and the reply is the one no window gives (test_r13: five byte-for-byte comparisons).
- **U1 audit** (where a reply, a stop, a status or the number of calls could depend on a hidden window):
  fixed: (1) the main step, (2) the last step, (3) a step's target follow-up, (4) the routine follow-up (a plan
  starting at Ark's Vision), (5) `I go first`, (6) an `end` when the enemy has no unit left, (7) the new `end all`
  decline path. Uniform already: `wait_for_turn` (`{"status": "waiting", "who": "opponent"}` for any opponent
  decision), `state` without a decision, the new wait pointer (the seat's own decision id), the deck stop's reach
  queries (own units), `seat_events` (round 12's filter), the alarms (public harm only). Left, timing only: a wait
  lasts as long as the opponent's pilot takes; a woken pilot past `window_wait_s` (50 s) gives "the opponent is
  playing (no decision of yours within 50 s)", the words of any wait, but it can happen only while the opponent holds a
  decision inside this seat's activation, and a public window shows its line afterwards while a hidden one does not;
  the same for `end all`'s 45 s budget. Closing that needs the engine to ask every seat (or a fixed pause): the
  owner's call. Also timing: the opponent's standing orders pass a quiet point only while its pilot is inside a call.
- **Stalling (U8, T3, T8, X9).** The deck-alarm stop fires at the first unit with a scoring attack: a menu attack or
  charge, or an attack after a move (the reach check's `after_move`; the decision's `after_move_attacks` when sent,
  else one `reach` query; 2 AP needed); a cast or a skill alone (Barter, Call to Arms, Pray) never fires it. Its line
  lists every unit of the seat left this round with an attack now, a charge or an attack after a move ("Attacks legal
  this round: M2: charge E1 (Raider) | M3: attack E1 after a move"). The plain `end all` stop also stops for an attack
  after a move (T3). The RACE line renders the Lua side's `attackable`, `net_needed` (left out while the seat's own
  alarm says it) and `held` (units, echo, cards that score nothing at the shared Refresh). HANDBOOK: when behind at
  the shared short Refresh, the enemy reaching 40 earlier is the same result, and what is held then scores nothing.
- **Plans.** U9 / T11: before `activate M3` is sent, a first step `attack / charge / move to reach E4` that the reach
  check (as if activated) refuses, or a later `cast <card>` not in the hand, stops the plan with nothing sent
  (`activate M3!` or the step's `!` sends it). U4: `end all` stops once at a prompt it opened ("a necrophage prompt for
  M13 needs a choice ('end all' at it answers 'decline' and goes on)"), and `end all` sent at an optional prompt
  declines it and goes on. T5 / T12(4): a listed option first everywhere: a label without its bracket
  (`target M9`, `skill Reforge Horned Helmet M6`), and `target M9` is the one listed option naming M9 (a raw list only
  for a multi-target picker or several units). X1: a bare `place X,Z` takes only the named staged unit's listed point,
  else sends the point for it. W3: a step's point answers a position / point / granted-move prompt, once; Cataclysmic
  Blast's damage-order picker is shown (no REFUSED, no NOT CARRIED OUT). W8: a step never answers the same prompt
  type twice (Entrap the Mind's second grant prompt is shown).
- **Orders.** X3: a decline order never lets a unit die silently: a LETHAL hit wakes the agent (any `absorb` /
  `andravon` decline), and a `never` order also wakes it for a relic carrier or the Seeker; `never!` declines every
  one silently; the `orders` reply says so in a NOTE. X8: `swift <card> if lethal | carrier | seeker | dmg>=N` (also
  `or`): that card's reaction windows wake the agent when one condition holds, else they are declined silently (the
  Bombardment splash windows); listed `[reaction windows: asks you when one holds, else declines]`. review10a's
  `swift Curse of Lethargy never`: the orders reply notes that activation starts are windows too, and the first
  decline a round by a `swift X never` order says what it covers.
- **Text.** T10 / U10 / W14: no ECHO line while the cast's own prompts are open (target, slot, Soul Sacrifice,
  Catalyst, Transmuter); the plan that resolves or cancels it gives "ECHO a -> b" from the echo before the cast (its
  sources are not named: that needs the engine's echo events). T12(1): an event line's colour reads "Red (you)" /
  "Blue (enemy)" (the colour kept; the trail records what the seat read). T12(2): "(a claim?)" dropped. B1 / T12(3):
  "-> me X" reads "-> X", a bare "-> me" "-> answered" (the Lua side owns the real fix). W19 / B14: "(table {...})"
  dropped. U15(3): a husk's "nearest" leaves out a side with no distance. U15(4): the TTS chat's "click Skip rest" reads
  "answer 'skip terrain'". W17: "the enemy's window passed" (not "reaction window"). W22 / B16(8): the seat's legacy and
  relic verbs (runefold Twin Flames) are named in the idle WARNING once a round like its casts; a skill with no target
  (Teleport) once a game per unit (U14(2)). W25: no husk stop when another unit of the seat already holds that husk's
  claim. U13: `reach M4` as a step says it is a helper; `activate M3` at M8's menu says to end M8 first. X14: a move
  plan shows `exposed` when the game side sends it.
- **Efficiency.** HUSKS is repeated only while a husk is open or when it changes; a HAND card's text the first time
  it is in the hand (a full state has them all; `rules <card>` repeats one); `wait_for_turn` on the decision the last
  reply showed, with nothing new, is one line; a `state full` identical to the last is one line (`state full!` / MCP
  `force` sends it); the kill plan's two fixed footer lines once a game, never on a plan with no attacker (the Lua
  side does the same now: both are harmless together).
- **Ruling 24.** `deck enemy` (CLI) / MCP `deck` with `side: enemy`: the game side's `deck` query with name "enemy"
  (no new adapter op): "ENEMY DECK LIST (the standard Auric deck as printed, N cards: what it was built from, not
  what is left, its order or its hand): ..."; "enemy deck: not available (...)" otherwise.
- **N15.** decks.py writes no tag-derived "when" hint (WHEN gone); Rebounding Throw's requirement is a "Fact:"; the
  header says the AP skills' `When:` notes are coaching, not rules (they stay: not in this round's brief; an owner
  question). DECKS.md regenerated from decks.py (test_r13 checks they agree).

Wanted from the Lua side (core reads each defensively): `own_activation` (bool) on every decision of the seat;
`after_move_attacks` ([{target, attack_type}]) on the action menu; `race.me.attackable` / `net_needed` / `held`;
the `deck` query with `name = "enemy"` ({seeker, cards: [{card, n, type, cost}]}, or {error} for a custom deck);
`exposed` on the `reach_point` reply.

Tests: `scripts/agent_bridge/tests/test_r13.py` (42). Amended with their reason: test_r12b (the deck stop's line;
a cast alone no longer stops it), test_r12 / test_r12c / test_r8_core (the stop line reads the colours as the seat
does), test_core (HUSKS once none is open). The 12 named modules: 327 tests green (5 skipped). Mutations on a copy
(scratchpad r13p_after, one wrong value per fix): 51 of 51 red (the first pass had 2 green: a routine-path test the
Fake could not reach, and the `target M9` option shadowed by the bracket-less label match; both tightened, then red).

Measured (seed 3 selftest; both runs on the frozen round-12 tree `scripts/cache/bridge_snap_r12`, copied, so the Lua
is the same: the live Lua changed its option order meanwhile, and an option-1 pilot there staged no unit, 21 acts):
290 acts, 0 refusals, the same game and result (lost 16-44, R9); act reply mean 403.2 -> 380.1 tokens, max 1215 -> 1208; full view mean 1275.4 -> 1276.0 (a full state keeps every card text). HANDBOOK 36977 -> 37993 characters (+ the window rule, the end-all stop, the pre-activation stop, the new orders, ECHO, state full!, HAND texts, deck enemy, the race facts; cut: a duplicated cast-stop line, two advice lines, a repeated echo sentence).

## Round 13 -- the Lua side (view) (reviews 10a-10d: games v15-v18)

`lua/agent_view.lua`, `scripts/agent_bridge/bridge.lua`. Single engine checks as facts; no engine file changed.

- **Stalling (U2, X9).** `AB.race_deck_end`: while the seat's clock is against it (`AB.clock`: short first, or both
  short at one Refresh and not ahead) `race.me` carries `decided` ({round, net, text}: "+16 net to be ahead there (+15
  to draw)", the gap to the ENEMY'S total), `net_needed`, `attackable` (every enemy unit the seat's units can attack
  this round by `AB.attack_plan`, any worth: {target, worth, carrier, by = {"M10 charge", ...}}, `attackable_rest` the
  others), `held` ({units, echo, cards, text}: what scores nothing at that Refresh); `race.opp.same_result` when the
  enemy reaching 40 earlier is the same result (short first, or behind). core.py shows them under its own alarm.
- **Carriers (U3, X5).** `AB.carrier_spot` adds `reclaim` (the owner's units in claim range of the husk spot that pass
  Endgame.can_claim_relic's other terms: not engaged, no relic, no Clumsy), `foe` / `foe_nearest` (the other side's
  units there). The carrier text says "the enemy's own claim there: E3 (+10 back at the end phase) unless a unit of
  yours is within 1\" of it then", the race text "if the enemy claims it back: you +7, the enemy -10 +10 (net 0)"; the
  kill plan on a carrier has a CARRIER line with the same, and the plan's units ending within 1" of that husk.
- **Turn order (X4).** `AB.turn_order(seat, uids)` (alternation, Actions.get_next_activating_player; the Frenzied order
  of Actions.can_activate): each kill-plan step after the first says "turn order: N enemy activations before this
  step (k from now); your Frenzied M13 must activate before it". The cumulative % assumes every step's unit is still
  alive and the target still in reach when its turn comes (the plan's note says so). A step of a plan of two or more
  steps that has an enemy activation before it adds "; if M3 falls first: kill N%": the kill chance over the plan's
  swings without that step's (a Spirit Master step names the master and the Spirit: "if M2 or M1 falls first").
- **Absorbers at the cast (T7, U5).** A damage spell's target row names "PROTECTION E3 (Protection 2, hp 16) may absorb
  it (their choice)" (`absorbers`) and Andravon's Protection; the kill plan's cards line too. Rush of Salvation's
  target rows say who can end nearby the defender (`AB.rush_reach`: the card's own position_filter on 12 ring points
  per ally, at most 6 allies: 72 checks). A position prompt whose rings find no legal point offers cancel alone with
  "NO LEGAL POINT FOUND ... a free point is still judged by the engine" (the bot's "battlefield centre" is gone).
  The absorb event: "[OPP] damage_absorb -> E3 absorbs 10 damage of Unmake for E1 (Protection Lv 2)".
- **Wrong facts.** Grant scopes (`AB.EXT_SCOPE`): Hit and Run its bearer ("after a kill"), Rush of Salvation never,
  Last Wail a Spirit, Command Beast / Dreadful Command their subtypes, any "this unit" skill its bearer. Deck takers
  (`AB.DECK_NET`): Barter 0, Rewrite Destiny 0, Call to Arms 1 (`AB.DECK_TAKE`); a text match only as a fallback,
  "(by its text)". Setup: a hand of 0 still draws 7 (`clock.*.opening_draw`). Empower Spell of the active caster
  ("takes 3 of 2+1 (Empower Spell, M1)", the handler's order: after reductions, on damage above 0). Push / pull
  options say where the unit lands and the Hazardous terrain there; the kill plan's move step and the hazard stop name
  both parts ("2 damage as it enters (after the move), and 3 at its next activation start"). `check_move` runs the
  engine's own clamps first (Phases.move_clamp_core: nudge, SPD clamp, edge pull) and judges every stop at the point
  the engine will use (`nudged`, `landing`). The staged-unit line is "no listed point for X: none of the points the
  bridge tried ...", not "NO LEGAL POINT FOUND". `place near` takes the ring point farthest from the nearest enemy and
  says it (`note`); a Frenzied staged unit's point and staging option name the charge duty and the enemies within its
  SPD + 1"; Death Throes facts at a deploy point (`AB.place_dt_note`, only while a Death Throes unit is staged or in
  play). The kill plan's exposure counts its target ("E1 (the target, if it survives)").
- **Prompts.** Ark's Vision: words (`AB.PROMPT_WORDS`, the decision's `prompt`), the skill as `about_text`, the cards
  looked at and the deck fact of a drawn spell. Public slot choices (`AB.slot_public_words`): a mode ("chose: damage
  (you pick up to two of your enemies: 4 damage each)"), an amount, a pick from a face-up pile; a hand or deck pick
  stays hidden. Dilemma's labels for the answering seat say the caster picks the units (and Essence Burst). A used
  Caldera's Fist is public ("destroys Feral Gauntlets on E2: this attack deals 2 fewer damage (5 -> 3);
  Hammerhaft's Heritage: +2 echo [revealed]"); the seat's own prompt names Hammerhaft's refund. "-> me" is gone (bids
  "bids X (2)" after the reveal, push / pull distances, Enforce Balance "discards X", Reforge "picks X from its
  discard"). The engine's re-prompt line drops the raw "(table {...})". A free-hit offer names no attacker and says
  when the target is the seat's own unit under Entrap control (`stakes.controlled`); Entrap's grant is named Entrap
  (its `ap_balance`); a pull's bearer is no absorber. Overwatch's holder prompt: the target, the shot's odds (+2 POW)
  and that the shot takes the holder's activation. The unit pick drops "first unit" and a unit the Frenzied order
  refuses. Option order: fixed by kind, then a natural label order, a giving-up answer (done, done staging, skip,
  pass, decline, cancel, end) always last. An area spell centred on a unit that would hit nothing is `useful = false`
  (`AB.area_does_nothing`). `threats` lists the enemy's shown spells that move a unit (`AB.position_spells`). The
  damage-order pick says every listed unit takes the damage and only the order is chosen (FAQ p17).
- **Ruling 24.** `deck` with `side` or `name` = "enemy" answers `{seeker, standard = true, cards = [{card, n, type,
  cost}], text}` from the host's `AB.standard_deck(pk)`: bridge.lua finds the enemy Seeker's standard box (Game.DECKS);
  the mod's default refuses ("this game does not record whether the enemy plays a standard Seeker deck").
- **Fields core.py reads.** `own_activation` on every decision; `after_move_attacks` [{target, attack_type}] on the
  action menu (AB.reach with the after-move search, the active unit only); `exposed` on `reach_point`.
- **Cost.** An empty kill plan is one line (no cannot-list, no notes). HUSKS and the kill-plan notes are cut by core.py,
  not here (a full view keeps the data). Measured on seed 7, R4 player1's menu, against the round-12 snapshot: the
  view JSON 6682 -> 6682 chars, a kill plan 1533 -> 1678 (+ turn order, the target's exposure); with the clock against
  the seat (decks 6/6, 20-35) the race JSON 1261 -> 2259 (+ the attackable list, decided, held).

Tests: `spec/s161_round13_view_spec.lua` (28). Amended with their reason: s157 B6 (a setup fixture of 23 cards and no
hand stood for an undrawn deck), agent_bridge_view_spec "Hazardous damage" (the stop names both parts). Mutations on a
copy (scratchpad r13v_mut, one wrong value per fix): 66 of 66 red (the first pass had 2 green, the dead "first unit"
shadowed by the option de-duplication and the free-hit offer's fixture with no attacker to fall back on; both fixed).

Round 13, view, after the engine's round (docs/progress/phase_4i.md): the deploy swap (`deploy_equip_select` adds a
`{swap = true}` row while `context.can_swap`; `deploy_swap_source` / `deploy_swap_target` list the engine's units as
`{target_id}` rows naming who carries what, and `{cancel = true}`; both are in AB.HAND_GATED); an attack window raised
by a retaliation, free hit or granted attack names its attacker from the trigger context, with "the attack: E5 melee
(not its activation: ...)" and the hit_scored result; an out-of-turn grant builds its rows with the enemy's activation
running; the Overwatch holder's text reads Templates.overwatch_context (pow_bonus, attack_type, free_hits_first); the
kill plan's Andravon's Protection reads the target's owner through State.owns. No view line names Cursed Resolve. s161
now has 29 examples; 5 more mutations red (one equivalent mutation, the holder read from `holder_id` against
`unit_id`, has no cover: the engine sets both to the same unit).

## Round 14 -- the Lua side (view) (reviews 11a-11d: games v19-v22)

`lua/agent_view.lua` only (bridge.lua unchanged); single engine checks as facts; no engine file changed.

- **V1 (SEVERE), the swift triggers.** `AB.window_triggers(seat, cards)`: the engine's own window list
  (`SpellsSwift.proactive_window_swifts`) asked again with the activation's event records set aside
  (`defeated_allies`, `unit_discarded_this_activation`, put back at once); a card offered only because of them gets
  `trigger = {kind = "own_defeat" | "defeat" | "discard", unit, text}` on its `proactive_swift_window` row (its text
  starts "NOW: ..."), and the decision carries `window_triggers` ([{card, kind, unit, text}], nil when every offered card
  is castable at any quiet moment). In the twelve Seeker decks only three cards are offered through that window with an
  event: Death Undone (own defeat, its target filter), Ravenous Swarm (Quicken: an ally defeated), Consume Carcass
  (Quicken: a unit card discarded).
- **Y1 / V5.** `AB.attack_answers(a, t, kind)`: the free hits an engaged shooter's ranged attack draws
  (`Engagement.get_retaliators(a, "ranged_attack")`) and the target's Counterattack / Riposte where
  `Templates.retaliation_reaches` holds, with LETHAL when their hit damage reaches the attacker's health. `odds` prints
  it in place of "retaliation if it survives" (a plain melee attack prints nothing); every attack row (menu, granted,
  Dreadful Command's ally rows) says "DRAWS: ..." (`answers`, `answers_lethal`) and a free hit or a lethal answer puts a
  `stops` entry on the row (core.py's existing stop; '!' attacks anyway).
- **Hazardous.** Y2: `move toward`, `reach_point` and the menu's move rows judge the crossing on the engine's route
  (`AB.engine_path`: `Movement.validate_move`'s witness path). W27: a unit standing on Hazardous terrain has the trait
  "in Hazardous 3: 3 damage when its next activation starts (hp 2: LETHAL)" (the card: entering or starting its
  activation; never the Refresh).
- **Y3.** `me.legacy = {card, skills = [{name, text}]}` (every skill: Storm's Eye's Brutal Charge); the knockback prompt's
  INFO names the source ("KNOCKBACK 5 of M3, from Brutal Charge (your Legacy Storm's Eye: ...)", an attachment, or the
  unit's own skill: `EffectRegistry.effective_knockback` against the unit's own level).
- **Z2 / Z3, Last Wail.** Its rows: the use first ("last_wail: one action of up to 2 AP, then it is removed"), "decline"
  last; INFO "LAST WAIL ...: M8 (Griza) is DEFEATED (hp 0; +10 mastery to the enemy when it is removed) ..."; the
  decision's `ap` is the Spirit's 2; MASTERY PENDING names it. While it acts the unit reads hp 0 with a DEFEATED trait and
  is left out of the husk and race lines; Last Wail never counts for a husk claim or denial (`AB.NO_CLAIM_EXT`), and in
  threats reads "a dying Spirit may act once before removal".
- **Events.** Z5: every forced move (push, pull, swap, a Place) is one line for both seats, "[moved] M8 (Griza) was
  pushed 2" (0,-2.9) -> (-1.9,-3.5)" (`AB.forced_move_line`, on_move_resolved `forced`). Y10: an opponent's refused step
  and the engine's "Invalid ..." line after it are both left out. Y11 / Z7: a pick naming a unit on the board, and
  Relentless Surge's discard, are public words, never "(a hidden choice)".
- **Labels.** The dead "first option" is dropped beside real answers (setup_bid_choice); deploy_order reads "I deploy
  first" / "the opponent deploys first"; INFO for the end-phase claim order (rules 4.4, the display, husks claimable now)
  and Spell Immunity (names the order `decline spell_immunity always`); a 14.4 order of heals only is `immaterial`
  (decision field; INFO "the order changes nothing"); stat auras name their source in the traits ("acc -2: Aura of Fear
  of E7 (within 6")"); Persist "ready" / "NOT available (exhausted)" for both sides; "the cumulative kill is still 0%"
  in place of "0%, not 0%"; `rules <card>` appends each skill's text.
- **Stakes.** V3: an absorb prompt's stakes carry `absorber_carrier`, `absorber_seeker`, `absorber_hp_after` and the
  note "absorber M2 (RELIC carrier, worth 9) hp 7 -> 4". V4 / Z4: `AB.area_facts` for Corpse Explosion / Heartstab Blast
  names every unit hit (both sides) with its hp after, each push landing (`Movement.forced_move_stop`), and the seat's
  own carriers, Seeker and husk holders; a target row that harms them has `stops`, one that hits nothing is
  `useful = false`; at the menu `grant_warning_targets[card][code]` stops a `cast X on T` step the same way.
- **Deck end (review11d Q2 / Q3 / Q19, under the clock's own condition).** `race.me.alarm = {round, rounds_left, text}`
  (short first, or both short and not ahead, whatever was scored lately: core.py's alarm can read it in place of its
  "not risen for two rounds" gate); `race.me.kills` ([{target, kill, absorbed, text}], the kill plan's cumulative figure
  for the three attackable targets worth most), `race.me.spell_kills` ([text], a damage spell in hand the seat can pay
  for that alone defeats a unit the engine lets it target, with the absorbers), `race.me.reach2` (text, only when
  nothing kills this round: the enemies reached within four moves by path, then attack reach). The undeployed Seeker
  is listed in `held` (Y12).
- **Moves.** Q1: the detour stop adds where the move ends, its straight distance to the goal against now, "NO CLOSER",
  and for an engaged unit the engine's shift check toward the goal. W13 / X13: a refused `check_move` adds the speed,
  the straight and path distances, an own blocker that has activated, and the nearest legal point toward it
  (`AB.toward`; `nearest = {x, z}` on the reply).
- **Exposure.** Q5: the seat's own carrier lines add "COULD be moved first by Telekinesis (seen played: discard)" (the
  enemy's public relocation spells). Q7: Disembody is no move extender. Z1: `opp.known_cards` (and the deploy and menu
  INFO): a card the enemy revealed and left on top of its deck (Chaotic Impulse, Ark's Vision's non-spell), read from
  the engine's public chat lines, "on top of its deck" until its deck shrinks, then "drawn since", gone once seen
  played; beside a known point-area spell "N of your units are within one 3" radius: ...".
- **Cost.** CARRIERS text cut (deniers by code, one reclaim clause, "(net 0 if reclaimed)"): the synthetic mid-game
  board of the measurement (4 carriers, 11 units) 959 -> 755 characters for one seat; each carrier has `key` (denied,
  reclaim, attackable, below the win total) and each open husk `key` (claim yours / theirs / after moves, a denial
  each way, a public effect): core.py can repeat CARRIERS / HUSKS only when the keys change. "seen played: <pile>"
  in place of "seen played (<pile>; a copy may be in its hand)" in every COULD fragment.

Tests: `spec/s162_round14_view_spec.lua` (20). Amended with their reason: s159 N7 / N8, s161 U3 (the compact CARRIERS
wording), agent_bridge_view_spec item 4 ("seen played: banish"). Mutations on a copy (scratchpad r14v_mut, one wrong
value per fix): 41 of 41 red (the first pass had 6 green: Riposte out of reach, LETHAL at exactly its hp, Last Wail
shadowed by the Spirit scope, the dead fallback the headless bot never lists, the carrier key, the Last Wail row order;
each example tightened, then red).

## Round 14 -- the Python side (reviews 11a-11d: games v19-v22)

core.py, cli.py, the handbook, decks.py / DECKS.md (mcp_server.py unchanged: its `rules` / `state` arguments already
pass through). Facts only; the Lua side's half is the section above.

- **V1 (SEVERE), quiet points.** `swift_trigger(o, d)`: a card offered at a `proactive_swift_window` is triggered when
  its option has the Lua `trigger`, the decision's `window_triggers` names it, or (fallback while a Lua side sends
  neither) it is Death Undone / Ravenous Swarm / Consume Carcass or its text says "defeated / entered a discard pile
  (during) this activation". The brief's fallback ("a window right after a defeat or discard event in the seat's own
  event stream") is not buildable: no defeat line reaches the seat's events. A triggered window always wakes the seat
  with a `TRIGGERED` line (unless `swift <card> never` names the card: then passed, and the DID line says so); an
  untriggered one passes silently as before. `QUIET POINTS` names each card once a ROUND (it was once a game).
- **The guard (V2, V3, X3 extended).** `Orders._held_by` for every order kind that declines (swift `never` / `when` /
  `vs` / `if` / `only`, `decline swifts`, `absorb`, `andravon`, `decline <prompt> always`, `legacy <prompt> never`):
  stakes on the seat's own unit that is its relic carrier or Seeker, or a lethal hit, or at an activation start the
  activating unit's reach on a carrier / Seeker (`can_attack_carrier` / `can_attack_seeker`), wake the seat with an
  `ORDER HELD` line naming the order and the facts. An absorb YES by order is held when the absorber is a carrier or
  the Seeker (`absorber_carrier` / `absorber_seeker`, else the view's flags) or is left at or under the same damage
  (`absorber_hp_after`, else hp - damage). A final `!` on any order line keeps it automatic (round 13's `never!` is
  this rule). Interpretation, said loudly: the brief's "or the hit is lethal" is applied to DECLINES; an absorb or a
  swift cast that prevents a lethal hit is not held (otherwise `absorb if prevents defeat` could never act).
  `retaliate`, `push` and `claim` orders lose no unit and are not guarded. The `orders` reply has one GUARD line and
  every order's windows (`[damage_absorb prompts]`, `[soul_tethering prompts]` ...). A cast by order of the last copy
  in hand says so (V13).
- **Plans.** `end all except M1[, M4]` (`END_ALL`, kept while a paused `end all` goes on). A `move toward` / `move to
  reach` advancing under 0.5" at a paid menu stops (a [0AP] free move or a grant does not); toward a husk the unit can
  already claim stops (Q12). A move stop says where the step would land (Y8) and the Lua progress facts (`progress`,
  `shift_alt`, `closer` / `goal_now` / `goal_after`, read when sent; Q1). `I go first` / `defer` never answer
  deploy_order; `I deploy first` / `opponent deploys first` do (V9). A stale bare number names this prompt's form (Y15(4)).
  A generic step (`decline`, `pass`, a number) never answers an unseen prompt whose stakes the guard names (Q4), and
  every step line names the prompt it answered. When the reply's menu is another unit's, auto-activated, it says so.
  `rules Horned Helmet` unquoted (cli `nargs="*"`), a card's skills with their texts (Y14), a glossary term first and a
  bare level-2 heading with its subsections (Z9). `skill Dash` says Dash is the free move (Y13). REVIEW WRONG / brief
  wrong: the "plan done with an `end` left over" (v22 p1) never happened (all four were N9 stops); kept out.
- **Text.** The 40 rule once a game per side where a total first shows 40+ ("the round still has to end ...").
  An enemy swift that stopped the plan and cut the unit's AP: "...; M4 AP 2 -> 1 (an activation gives 2)" (Q13). ECHO
  only for the steps carried out, and a skill-only plan only when the echo changed (Y15(3), Z11). The opponent's
  refused moves and their "Invalid move" lines are left out (Y10 / Z16(2); the Lua side does it too). The bot's
  "first option" / "first unit" fallbacks are hidden (Y9 / V16). "the enemy's window passed: it declined
  (damage_absorb)" names the public prompt (V15(5)). A stop with steps left after the opponent took the decision reads
  "the decision is the opponent's now" (Q16(3), the same words whatever it decides). Help lines: Andravon's Protection
  (any card prevents 3, Q14), the claim order (rules 4.4, V12), Spell Immunity / Soul Tethering / Everkeep with their
  orders (V14, Q9). Auto-answered and said in one line: `concurrent_trigger_order` marked `immaterial` (V11) and the
  claim order when only one side has a claim (review11a (e)).
- **`end all`.** `end all!` declines the optional non-scoring prompts (soul_tethering, everkeep_reliquary, necrophage,
  relentless_surge, liastrum_transmuter, call_the_fallen, catalyst) unless the guard's stakes are on them, said once a
  round per type; a decline sent with `end all` at such a prompt is remembered for the round (Q6).
- **Stalling (Q2, Q3, Q19).** The cause was core.py (`_clock_line`), not Lua: the alarm is now up whenever the seat is
  short first, or behind at a shared short Refresh, whatever it scored lately (level keeps round 11's gate). DECK END
  renders `kills` / per-target `kill`, `spell_kills`, `reach2` (and `two_round`), and "R9: 4 rounds left to score
  (R9-R12)" (from `alarm.rounds_left`, else the short Refresh minus the round).
- **V4.** A cast step whose target option hits the seat's own relic carrier or Seeker (the option's `hits_own`, else its
  "(hits your own units too: ...)" label; the centre ally too) stops at the open target prompt (`!` casts).
- **Handbook (V7 and the sweep).** Changed: the setup-bid advice is gone (the facts: what the winner gets, the corner
  distances in the prompt, every bid card banished); "Every move stops before ... Hazardous ground" (Y5) now says which
  crossings stop; "Spend echo ... more than 10 echo usually means ..." became the fact (held echo scores nothing;
  review11d: 56 unused echo was right for the leader); "Do not end a unit with AP left when one more move ..." dropped
  (advice before the stop's fact). Added: a channel at 0 AP after the last action (rules 6.1, verified), Dash as
  `move [0AP]`, Persist needs an unactivated unit (rules 571), a defeated Seeker returns to its zone (rules 11), the
  guard, triggered quiet points, `end all except`, the orders that quiet Soul Tethering / Everkeep / Spell Immunity,
  the alarm's new condition and the rounds left. Cut repetition (the turn-loop and helper paragraphs, two bid
  paragraphs merged). 38307 -> 36484 characters. DECKS.md (decks.py): Storm's Eye's Brutal Charge text (Y3), the three
  quiet-point cards say when they are offered.
- **Efficiency.** HUSKS and CARRIERS per entry: an entry again only when its facts change (the Lua `key` when sent,
  else the text less points and inch distances); a carrier whose only change is who can attack it shows that clause;
  ENEMIES / YOURS in full at a round's first view, later only the units that changed; the setup prompts' INFO line
  identical to the last one of its type this round is one line; a full state has everything.

Cost per seat-round (bridge reply characters / 4, handbook calls left out; v15-v18: 86 seat-rounds, v19-v22: 60):

| line kind | v15-v18 | v19-v22 | change | after round 14 (replayed rules on the v19-v22 trails) |
|---|---|---|---|---|
| all replies | 9317 | 11109 | +1792 | about 8830 |
| CARRIERS | 555 | 1297 | +743 | 484 |
| HUSKS | 637 | 1319 | +682 | 775 |
| DECK END | 0 | 477 | +477 | (kept; now carries the push facts) |
| EVENTS | 1854 | 2293 | +439 | less the opponent's refused moves |
| ENEMIES / YOURS | 1383 | 1301 | -83 | 372 |
| HAND | 870 | 157 | -713 | (round 13's cut) |

Where the growth came from: the CARRIERS line (round 12e's reclaim / net-0 clauses reprinted whole whenever one
carrier's attackers changed), HUSKS (repeated while any husk was open: 37% exact repeats), the new DECK END line, and
EVENTS (the place-near notes and longer [OPP] lines). Not from new prompt types (the per-decision-type totals are flat)
and not from full views after "STATUS: waiting" (those replies were deltas; their size was the always-printed roster,
husks and carriers). The v19-v22 games were also shorter (setup costs spread over fewer rounds).

Selftest (seed 3, both on the frozen round-13 tree copied, the same Lua): the same game and result (lost 10-42, R4);
calls 119 -> 118 (the claim order auto-answered); act reply mean 433.4 -> 327.7 tokens, max 1120 -> 1097; full view
mean 963 -> 997, max 1250 -> 1310 (the DECK END bracket's rounds left, a full state keeps everything).

Wanted from the Lua side (core reads each defensively, all already named in its section except the first two):
`progress` / `shift_alt` (texts) or `closer`, `goal_now`, `goal_after` on a `toward` / `reach_point` reply whose detour
stops (Q1); `hits_own` ([id or {id, hp, damage}]) on an area-spell target option (V4, the label is the fallback); the
rest as sent: `trigger` / `window_triggers`, `immaterial`, `absorber_carrier` / `absorber_seeker` /
`absorber_hp_after`, `race.me.kills` / `spell_kills` / `reach2` / `alarm`, carrier and husk `key`, `me.legacy`,
`opp.known_cards`.

Tests: `scripts/agent_bridge/tests/test_r14.py` (33). Amended with their reason: test_core (orders listed with their
windows; the roster and husks only when changed; the short-first alarm whatever was scored; the reserve test's
declined Seeker window now held), test_r11 (the behind alarm; the stop's words; the handbook fact line), test_r12c
(the `when` order at a window where E6 can attack a carrier is held), test_r13 (the GUARD line), test_r13b (DECK END's
rounds left). The 15 named modules: 397 tests green (5 skipped); ruff check and format clean. Mutations on a copy
(scratchpad r14p_mut, one wrong value per fix): 52 defined, all red (the first passes had 2 green: `window_triggers`
shadowed by the fallback names, the husk `key` shadowed by the distance-only change; both tightened, then red).

Round 14b, view, for core.py's new readers: a `toward` (also `all`'s first leg) or `reach_point` reply carries
`progress` (text: where it lands, its straight distance to the goal against now, "NO CLOSER"), `shift_alt` (text, an
engaged unit only: the engine's shift check toward the goal), `closer` (bool), `goal_now` / `goal_after` (inches,
centre to centre) -- `AB.progress_facts`, which the detour stop's text also reads; an area-spell target row carries
`hits_own` ([{id, hp, damage}], the seat's own units it would hit, from `AB.area_facts`). `race.me.alarm` is set
whenever the clock is against the seat (short first, or both short and not ahead), whatever it scored lately. Lua cuts
no CARRIERS / HUSKS / roster data from a view: a full `state` keeps every field. s162: 20 examples (2 extended); 5 more
mutations red.

## Round 15 -- the Python side (reviews 12a-12d: games v23-v26)

core.py, cli.py and mcp_server.py (`state terrain`), the handbook, decks.py / DECKS.md. Facts only; Lua fields read
defensively (none of the new ones below is required: without them the old behaviour stands).

- **Item 0, the suite.** Every module of `scripts/agent_bridge/tests` run one at a time (console modules last, with
  `AGENT_BRIDGE_CONSOLE=1`, on a snapshot copy so edits cannot change a running module). Three old failures:
  test_r9's "no alarm after scoring" (round 14 raises the short-first alarm whatever was scored: amended), test_r10's
  `rules` (a skill lookup answered with the parent card printed the parent's text under the skill's name: code fixed,
  and `_with_skills` no longer queries skills the Lua card text already lists after "SKILLS:", which printed every
  skill text twice), test_r8_core's console window test (it wanted a "window passed" line for the opponent's hidden
  swift window, which round 12 deliberately hides: amended to "the plan goes through, silently, to its end"), and
  test_console's Round4 game never finishing within its 400 acts (on the frozen round-14 tree too, cause there not traced;
  with the round-15 Lua a flagged `end` at 0 AP stopped the scripted pilot 267 times: fixed in core). test_two_seats' server game looped on an engine-refused charge pick (fixed
  in core: the refusal is read); it now passes (10 tests, 834 s).
- **Refusals (A3, C2, D2: W13 / X13 / Q11 at last).** `_invalid_stop`: a `check_move` that says `valid: false` stops
  the move or shift BEFORE it is sent with its `reason` (speed, path, blockers, the nearest legal point) and "'move
  X,Z' goes to the nearest legal point"; '!' sends it to the engine anyway. A nearest point equal to the asked one is
  no refusal (B18). A granted destination (a step or a bare point at a granted prompt) asks with `granted = true`
  (adapter.py's query_request forwards it: a two-line addition, said here) and stops only when the reply carries
  `granted` (the grant's distance is not the unit's SPD; the Lua side does not judge grants yet, so no granted stop
  fires today). An engine "Invalid move / shift / charge" line after a step that leaves the unit at its own menu
  (the same AP) is a REFUSED step (a scripted two-seat game looped 650 times on a charge pick the engine refused).
- **Deploy points (A5, A4, D2).** `_place_check` for every typed point, asked with the staged card's `name`: the Lua
  `check_place` `facts` are said; `stops` (or `stop`) and `refused` (the engine's placement check; `valid` false with
  `reason` / `nearest` read too) stop before sending; Hazardous as before. `place <card>@(X,Z)` is accepted, and a
  listed label matches without its overlap bracket (B10).
- **Moves.** D3: `move toward` / `move to reach` at the action menu always take the bridge's route, never the menu's
  option of the same label. D8: the tiny-move stop is `moved <= 0.5` (the Lua figure is rounded: 0.55 read 0.5) or
  a gain toward the goal (`goal_now - goal_after`) under 1" (a quarter of SPD when less) while the goal is out of
  reach. C9: own units that can still move lengthening the route by 2" or more stop the step. NO CLOSER is said on
  every move plan that ends no nearer. A13(2) / C12: a move held on a prompt is settled after the plan from where the
  unit stands (moved, after which prompt when it was the seat's own; refused by the engine, with its line; or still
  waiting, "it goes on after that answer"). C10: a menu offering only sample points says once a round that any point
  within SPD is legal.
- **Stops.** A7: the deck-alarm `end all` stop fires only when `race.me.kills` (a kill figure above 0) or
  `spell_kills` name a kill, and names them; otherwise one line a round, no stop. A10: a spell option marked
  `only_own` is never "newly legal"; a stopped or refused plan ends with "PLAN NOT FINISHED" as its last line. A11:
  the own-defeat stop states the cost (`ends_text`, else the option's text) and comes once a round per card. D7 /
  item 4: the Lua `stops` on the end row (and a decision-level `end_stop`) stop `end` and `end all`; `end!` / `end
  all!` end anyway (the force now reaches `end` steps); never when ending is no choice (0 AP, or the menu's only
  option: a console game looped 267 times on a flagged end at 0 AP). C15: 'I go first' at another prompt names the
  first-activator prompt and its earlier answer this round.
- **Prompts.** B3: options of one non-action prompt printing the same label show their `husk` (else "#k of that
  label"); a bare number or a label shared by such options is refused ('N!' sends it); "... at husk_5" names one (the
  Lua labels now end "at husk_N (x,z)", so this is the fallback). A6: a row marked `auto_answerable` (or a decision
  `only_answer`) is answered and said in one line. C5: `runefold <card>` takes the runefold action (any name in its
  `cards`; another name is refused with the list) and answers its `runefold_pick` with that card. C6: ASKED lines for
  molechs_augury, runefold_pick, pull_decision, persist, used only when the Lua PROMPT_WORDS send no `prompt` (one
  ASKED text, not two). C14(8): repeated STANDING ORDERS DID notes counted.
- **Facts (C7, Z13, D7).** `RACE FACTS:` for a seat the clock is not against: `race.me.trend`, `exposed`, `two_round`,
  `reach2`. The RACE line adds `after_claims` ("after those claims: 34, needs 6"), a defeat counted `with_claims`, and
  the own Seeker's `seeker_risk` text. The header's "to activate this round: you N, enemy M (E3, E4)": `to_activate`
  with `to_activate_units`, else the units on the board not exhausted (action phase). `kill-plan all` (Lua D16)
  passes through.
- **Efficiency (item 6).** TERRAIN once a game in `state full` ("as listed before"), `state terrain` / MCP detail
  "terrain" on request, `state full!` all; DECK END the whole line at a round's first view, then only its changed
  parts, nothing while `race.me.deck_end_key` is unchanged; the deploy prompt's overlap lists become one `OVERLAPS:`
  count line (the round-15 Lua labels no longer carry them; the tag is stripped for an older Lua). The Lua `gain`
  (inches nearer the goal) feeds the tiny-move stop when sent.
- **Rendered by the Lua side's own texts, nothing added here:** `post_damage` / `took` / `hp_before` and
  `death_throes` reach the AT STAKE line through `attacks_note` (`damage` nil is not printed); `decline_last`,
  `sacrifice`, `relocated_reach`, `route_out`, `engaged_with`, carrier `one_attack` and the longer carrier `key` are
  in the option labels / texts and the carrier line; `need_to_pass` is the race `need` core already prints.
- **Not done here, said loudly.** The wait reply "with no summary of the opponent's acts" (brief item 3) does not
  reproduce: in v23-v26 the six waits without EVENTS followed a draw, a deploy-order or a first-activator answer with
  no enemy action in between (the referee found none either). A8 (the opponent's "Place failed" lines) is not filtered:
  a seat's own placement refusal quotes the same engine line, and nothing in the event tells whose it was (a Lua tag
  is needed). D16 (`kill_plan all`) is Lua-side. The brief's "tiny move threshold missed it" cause: the Lua `moved`
  is rounded to 0.1 and the test was a strict `<`; the review's own diagnosis (progress, not distance) is the larger
  half and both are in.

Handbook (36484 -> 36355 characters) and DECKS.md (28989 -> 29382): the refusal stop and nearest point, the routed
`move toward` and its progress / own-blocker stops, typed deploy points with their facts, a unit deployed within 1" of
an enemy is engaged, Ambush in Concealing terrain (FAQ p18), the initiative player's deploy order then first
activator, the alarm stop only for a kill, the game-deciding unit's end stop, `state terrain`, the units-to-activate
count and that a pass spends the unit's one activation, `runefold <card>`, Telekinesis places an enemy that then acts
from there, a unit with no SPD never moves; the alarm's stale "level ... has not risen" clause replaced by S163's
level-is-a-draw; DECK END's two-round reach as the fact to act on when behind with no kill; "Waiting is not standing
still ... the deck clock wins it for you" (a leader told to wait) replaced by "waiting wins only while the enemy
cannot score" and the RACE FACTS line. DECKS: Hunter's Sense's fact (the DECK line says whether the short Refresh
moves), Primal Totem never moves, Ambush in Concealing terrain, Molech's Augury keeps a non-spell on top, Telekinesis
on an unactivated enemy. Cuts to keep it flat: history and advice lines in the play lessons and the scoreless middle.

Selftest (seed 3, ONE game at a time, both on the frozen round-14 tree copied; the after run with this round's core.py, cli.py, mcp_server.py, HANDBOOK / DECKS dropped in, the same Lua): the same game and result (lost 10-42, R4), 118 calls each; act reply mean 348.6 -> 314.6 tokens, max 1097 -> 909; full view mean 1177 -> 917, max 1475 -> 1174 (the terrain block once a game, the deploy overlap lists as one line, DECK END by its changed parts). The before figures differ from round 14's table (327.7 / 997) because this run's frozen tree is round 14's final state, not the round-13 one.

Wanted from the Lua side (core reads each defensively): `check_move` judging a grant when sent `granted = true` and
echoing `granted` in its reply; `check_place` (sent `staged_idx`) with `facts` ([text]), `stop` (true or its reason),
`valid` false with `reason` and `nearest` {x, z}; `race.me.kills[].kill` numeric (0 when none); `only_own` on a spell
menu option every legal target of which hits only the seat's own units; `ends_text` on an `ends_activation` target
row (optional); `husk` on relic_claim options; `only_answer` {code, why}; `race.me.trend` / `exposed` / `two_round`
for the seat ahead too; `me.to_activate` / `opp.to_activate`; `end_stop` (text) on an action menu where ending leaves
a game-deciding unit in reach of an enemy that can defeat it this round; `card` on runefold_pick options; a seat tag
on "Place failed" lines (A8, now done by helpers.lua).
Still wanted after the round-15 Lua side: `check_move` judging a grant (`granted`), `only_own` (A10), `ends_text` (A11).

Tests: `scripts/agent_bridge/tests/test_r15.py` (43). Amended with their reason: test_r9 (alarm whatever scored),
test_r14 (the Fake's parent reply is not a skill text), test_core (the `granted` query field), test_r8_core (the hidden
window stays hidden), test_console (the refused move now stops before sending; the roster delta; round 14's DRAWS
stop on the attack; terrain at the board centre; the seed-3 scripted game reaches no retaliation, on the frozen
round-14 tree too, so that check waits for one). Mutations on a copy (scratchpad r15p_mut, one wrong value per fix):
54 defined, 49 run (5 patterns rewritten since, each covered by a later one), all red (the
first pass had 4 green: the SPD bar, the RACE FACTS gate, terrain once a game, the parent-card skill reply; each test
tightened, then red; also a stale-bytecode trap: same-length mutations need `-B` and no `__pycache__`).

## Round 15 -- the Lua side (reviews 12a-12d: games v23-v26)

`lua/agent_view.lua`, `scripts/play_console/helpers.lua`; the engine half (Spell Immunity against no-target swifts,
Reforge by the caster's rank) is `docs/progress/phase_4j.md`. Single engine checks as facts; nothing hidden.

### The public / private classification of answers (review12b B1 and review12d D1, both SEVERE leaks)

`AB.CHOICE_CLASS` (decision type) and `AB.SLOT_CLASS` (spell, for its mode / number / card_name / item slots) are an
ALLOW-LIST: `AB.opp_answer_text` (the console's [OPP] line) and the journal (`answer_words`, the mod) show an answer to
the other seat only when its type, and for a spell slot its spell, is classified public; anything else reads "(a
hidden choice)" / "(hidden)". `AB.choice_class(ty, ctx)`. `spec/s164_round15_view_spec.lua` scans the engine sources
(every `set_pending_decision` / `enqueue_decision` / `_prompt_spell_slot_choice` type) and every
`Spells.DEFINITIONS` choice slot, and fails on one not classified. "Public" still redacts a hand card's name (the old
`{card_name}` mark); it only stops the default from being "show the label".

On top of it, **a spell's own prompts** (`action_select_spell_*`) make a line only when the answering seat's last menu
step named that cast in the open (`AB._named_cast`, set from `action_choose_action` `{action = "spell"}`); a swift
begun at a hand-gated window, its targets and its cancel make NO line at all (`AB.NO_LINE`, dropped by `seat_line`;
the journal returns nil). The swift is told by its own cast line once it resolves. A cancel is then indistinguishable
from a decline.

| decision type / card | what the other seat may read | the text that justifies it |
|---|---|---|
| action_choose_action, action_select_unit, action_first_activator, charge / granted pickers, spell and skill targets, positions | the step, the unit, the point | on the board |
| action_select_skill_call_spellbound (+ _mode) | the unit | "You may play it ... Otherwise, reveal it" |
| action_select_skill_necromancy, _reforge_item / _target, _discard_spell | the card | from / to the face-up discard; played and equipped |
| action_use_fang | yes / no | "suffer 3 damage to perform a free attack" |
| deployment_zone_choice, deploy_order, deploy_select, deploy_place, setup_bid_choice, die rolls | the answer | seen at the table |
| mulligan | keep / redraw only (no card) | ruling 29: one placeholder until the reader answers |
| setup_bid, initiative bids | the card, after both reveal (the console holds it; the journal never) | rules 3.7 / 4.1: bids are revealed |
| andravons_protection, calderas_fist, damage_absorb, retaliation_offer, overwatch, distract, divine_retribution, dreadful_command, last_wail, persist, knockback / pull, relic_claim, end_phase_claim_order, everkeep_reliquary, spell_immunity, trigger order / side, cleave_attack, sentinel, unleash, command_beast, ability_choice (S200: Stance), catalyst, penance, soul_sacrifice, essence_burst, triumvirate_refresh, choice_of_malady, mystic_reverberation, hammerhafts_heritage_draw, soul_tethering_ally / _skill / _resume | the answer | each effect is seen on the board (delegated ruling 21 for Andravon's) |
| relentless_surge, enforce_balance_discard, jinx_discard | the discarded card | it goes face up |
| salvage_pick, runefold_pick, necrophage | the card | out of / into a face-up pile |
| molechs_augury | the card and top / discard | "reveal the top card of your deck" |
| arks_vision, chaotic_impulse, echo_of_sarstan, demand_confession_* | the revealed card | "reveal" in the text |
| proactive_swift_window, swift_reaction, convoke_fallen, call_the_fallen, deaths_whisper, warding_insight, action_use_spelleater, soul_tethering, liastrum_transmuter, deploy_equip_*, deploy_swap_* | nothing (hand-gated; a Call the Fallen pick by its reveal line) | their mere existence tells the hand or deck |
| spell slot: **Rewrite Destiny** | "arranged the cards it looked at: both back on top" / "1 to the bottom of its deck, 1 back on top" / "both to the bottom" | "Look at the top two cards ... You may place any number of them on the bottom": how many go down is seen, which and the order are not |
| spell slot: **Hunter's Sense, Choice of Brutality** | nothing | the kept card is added to the hand unseen |
| spell slot: Barter, Brewing Fate, Call to Arms, Consume Carcass, Crackling Trap, Dilemma of Fate, Fortune's Favor, Rites of Healing, Triumvirate Liturgy, Ymirian Rage, Liastrum Decimation, Somber Surrender, Rebounding Throw, Shatter, Landshift, Nature's Wrath, Price of Devotion | the answer | a revealed item / an item or relic in play / a husk / a terrain piece / an amount the damage shows / an effect resolved in the open |
| spell slot: Answer the Call, Decree of Valcaris, Dimension Breach, Mind Harvest | the unit card (the hand-card redaction still applies until it is on the board) | the unit is deployed |
| spell slot: Back for More, Deadly Bargain, Death Undone, Spell Plunder, Chaotic Bargain, Convoke, Rippling Potential | the card | a face-up pile, a discard, or "reveal" in the text |
| anything else | nothing | the default |

Open: a channel cast from the MENU and then cancelled at its first target still showed "[OPP] action_choose_action ->
cast X" (the menu line is unchanged; existing specs pin it as public). Raised to the owner below.

### The other items

- **C6 / Z2, Molech's Augury.** Rows "keep it on top of your deck" / "discard it"; `PROMPT_WORDS.molechs_augury`; INFO
  "REVEALED (public): <card> (type, cost), the top card of your deck" with the deck fact; the other seat reads "reveals
  X: kept on top of its deck [revealed]" (journal too), and a kept card is a PUBLIC KNOWN CARD (`AB.note_known_top`).
  PROMPT_WORDS also for runefold_pick, pull_decision, persist, warding_insight (B12), overwatch, hammerhafts_heritage_draw
  and the two Reforge pickers (the trail scan of v23-v26 found raw options only for molechs_augury).
- **B3.** Every relic_claim row ends "at husk_5 (-3,3)" (`o.husk`); INFO `AB.claim_sets`: "CLAIMS BY UNIT ...: M6:
  husk_1 or husk_5; M7: husk_1. M7 can claim only at husk_1 (another of your units claiming husk_1 leaves M7 no claim)".
- **B4.** A `damage_suffered` window: `post_damage`, `took`, `hp_before`, no `damage`, LETHAL only at hp 0; the note
  "M4 took 5: hp 10 -> 5 (it survives; the damage has landed)".
- **C4.** Every AT STAKE of a unit with Death Throes: "if M6 is defeated: Death Throes 4 on YOURS M5 (RELIC carrier, hp
  10), M2 (hp 5); enemy E1 (hp 8)" (`death_throes = true`). **C11**: "within 3" of your Death Throes M6: if M6 is
  defeated: 4 to it (hp 15 -> 11)".
- **B6.** The carrier `key` adds `hp<n>`, `by<codes>`, `one<codes>`; the seat's own carrier text adds "hp 2: ONE attack by
  E7 can defeat it" (`one_attack`, the attack's own odds from where it attacks: `AB.one_attack_kills`);
  `race.me.seeker_risk = {target, by, text}` for the own Seeker.
- **B5.** `AB.own_blockers`: a SPD-0 own unit is never in "with them out of the way"; when only it closes the way:
  `never`, `boxed`, "your own M5 (SPD 0: it never moves) close the way: no route there while it stands (for the game)".
  `AB.route_out(uid)` (8 + 8 engine move checks) on each own row of the unit pick: "route out: only through Hazardous 3"
  or "closed in: no legal move of its SPD ..." (`route_out`). S185: the move check walks round Hazardous terrain when
  a route fits, so the wet case also samples three quarters and half of the SPD (stopping at the first dry point; no
  hazard question without a piece within reach), the fact names the rings sampled, and a move step whose checked path
  still takes Hazardous damage is a danger stop (once per unit per round, `!` sends it; the warning line every time).
- **A5 / D9.** `AB.deploy_point_facts`: listed points add "lands ENGAGED with E6 (0.3" rim)" (`engaged_with`) and a
  `stops` entry when the unit's defeat takes the enemy to 40+ while engaged; `check_place` (a hand-typed point) returns
  `facts` (engaged, the enemies whose moves left and range cover it in a straight line, "its defeat gives the enemy 9:
  31 -> 40 (40 or more)", who chooses the first activator), `engaged`, `reach`, `stops`, `card`, and `refused` (the
  engine's own placement check would refuse it; `ok` keeps its meaning).
- **A4.** A staged Ambush unit gets up to 3 points per Concealing piece, each the engine's placement check, labelled
  "[Ambush: inside Concealing <piece>]"; INFO the rule (FAQ p18). **B10**: the overlap list left the labels; `excludes`
  stays; INFO says once that listed points of different staged units can exclude one another.
- **A1 / A2.** `AB.all_copies_gone(pk, card)`: the copies in the printed standard list (when known, and only when the
  list has the card) against the copies in its discard and banish piles (banish only for a Runefold Acquisition
  seat, which plays its discard's spells; casts are not counted: a spell played from the discard counts again); no
  area fact and no exposure line for a spell that cannot come again. A known top
  card expires on a cast, on its count growing in discard or banish (a bid), or on a shuffle while on top
  (`AB.shuffles`, `Phases._shuffle_deck` observed). The radius text says what it measures.
- **A6.** Price of Devotion's sacrifice rows: "(DEFEATED: +2 to the enemy; SEEKER; RELIC carrier: you -10)"
  (`sacrifice`); the save prompt with one real answer: `auto_answerable = true` on that row.
- **A9 / D4.** Before the action phase the first activator is not chosen: `turn_order.undecided`, the first step says
  "if you go first (you hold initiative ...; 1 more if you defer)". A step whose unit activates earlier than the step
  before it (Frenzied first) says "it activates BEFORE step k ... the board it attacks from may differ"; never a
  negative count. Not done: re-ordering and re-judging the plan's steps in activation order.
- **Y4 / D5.** A unit not yet active with Dash: when no one-move attack spot exists, a Dash leg toward the enemy
  (`AB.reach_spot`) and the attack spot from there (`after_move.dash = {x, z}`).
- **Z13.** `view.me.to_activate` / `view.opp.to_activate` (counts) and `*_units` (codes), in the action phase.
- **C1.** At a spell's position prompt that places an enemy not activated this round (Telekinesis): per listed point
  (first 10) "E3 (not activated this round) from here can attack: M8 (hp 4), M9 (RELIC carrier, hp 5)"
  (`relocated_reach`).
- **C3.** `AB.spell_exposure` adds the highest live Empower Spell among the caster side's units still to activate:
  "(+1 if cast in E1's or E7's activation: Empower Spell)", LETHAL computed with it.
- **C7.** `race.me.trend` = "since R3: you +2, enemy +12" while the enemy outscores the seat over the last 3 rounds;
  for a seat that is ahead, `race.me.reach2` too.
- **C8 / D7.** `race.<side>.need` passes an enemy at 40+ (`need_to_pass`); `after_claims = {mastery, need, claims}`
  with the undenied claims now; `defeats` then include units whose worth meets the need after them (`with_claims`).
  The menu's end row carries a stop when the active unit's defeat takes the enemy to its win total and an enemy can
  attack it this round (`AB.end_stop`).
- **A12 / B9.** `AB.landing_warning`: "ends within 3" of your Death Throes M1: 3 to it if M1 is defeated (hp 10)";
  "leaves husk_1's 1" (0.6" -> 1.1"): it no longer denies or claims it from there".
- **A8 / Y10.** helpers.lua tags "Place failed", "Invalid ..." and "Move pulled onto the battlefield" lines printed
  during a seat's answer as that seat's private lines; `AB.events` still drops the refused [OPP] step (read raw).
- **Wording.** "chooses corner 1" (Y15(2)); "(gets there)" for a 0" left (Z12); "the enemy's 1 revealed bid this game:
  X" (D12); the kill-plan step of an own carrier "(RELIC carrier)" (Q10); `gain` (inches nearer the goal) on toward /
  reach_point / all replies (D8); Liastrum Transmuter's INFO lists only targetable spells, "not now (no valid target):
  ..." (D10); give-up answers last at persist, overwatch, Hammerhaft, knockback / pull (0), retaliation, distract,
  spell_immunity and the exhaust-for prompts (W12 / D11, `decline_last`); the setup bid gets the bid facts (B19).
- **C5.** The runefold menu row: "runefold (from your discard: Liastrum Discharge 4, Liastrum Stride 2, Twin Flames
  3)", `cards` = the names (core.py may accept any of them as the step).
- **D16.** `kill_plan all`: "KILL PLANS (one line per enemy): E1: kill 40% | E2: none of your units can attack it ...".
- **Efficiency.** `race.me.deck_end_key` (the DECK END block's facts) for core.py's diff; the deploy overlap lists out
  of the labels. TERRAIN is core.py's (the view sends terrain only on `full`).
- **C2 (Python's), confirmed:** `check_move` returns `valid = false`, `reason` (with the speed, path and nearest point:
  `AB.refusal_way_out`) and `nearest = {x, z}` for a refused NORMAL move, not only for shifts.

Not done (said so): Z6 ("ONLY AFTER" by the move-to-reach check), V6 (granted-move clamp fact), B7 (Riposte from the
landing), B11, B16, B17, B18, C9 (own blockers before the move), C10 (the generic move line beside samples), C12-C16,
A7, A10, A11, A13, A14, D6's per-ally reason, D13(5)/(6), D14, the exposure part of C7 ("which of its units the
enemy's public ranged reach and spells can damage with no reply").

Cost in TTS (MoonSharp): `AB.route_out` adds up to 16 `Movement.validate_move` per own unit at the unit pick;
`AB.one_attack_kills` one `Bot.attack_profile` per (attacker, own carrier / Seeker) pair per race; `AB.relocated_reach`
one reach context per listed point (capped at 10); the Dash leg one `AB.reach_spot` per out-of-reach enemy of a
Dash unit (deep reach only). Not measured live.

Tests: `spec/s164_round15_view_spec.lua` (24), `spec/s164_spell_immunity_spec.lua` (4, engine). Amended with their
reason: s157 B1/B2/B13 (a spell's prompts after its menu step, D1), s159 N-overlaps (`excludes` only, B10), s161 U7
(the caster's menu step first, D1) and W4 (the Death Throes wording, C11), s162 cost (the carrier key's hp and
attackers, B6), agent_bridge_view_spec item 2 (one revealed bid, D12), s35, skills_spec (two Reforge examples) and
phases_spec (two Reforge examples): Reforge by the caster's rank (phase_4j). Run, each file alone, plain and
`--shuffle`, all green: s164 view 24, s164 immunity 4, s163 15, s162 20, s161 29, s159 24, s157 16, s154 23, s156 65,
s158 14, s64_ca23 47, agent_bridge_view 88, s35 reforge 4, s133 17, s28 immunity dedup 26, spells_swift 128,
spells_swift_cps 19, s28_swift_contract 13, skills 217, phases 373, s100 44, s35_new_game_reset 55, s43_ca50_prompt 39,
s43_ca50_spells 20, s44_tails 31, s50 63. stylua and luacheck (lua/ spec/ scripts/bot_match scripts/play_console
scripts/agent_bridge) 0 / 0. Mutations on a copy (scratchpad r15v_mut, one wrong value per fix): 53 defined, all red
(the first pass had 2 green: the end stop's boundary and the husk-exit distance; both examples tightened, then red).

## Round 15b

`lua/agent_view.lua` only (no engine file, no helpers.lua change). Facts from single engine checks; nothing hidden.

- **Item 1, the charge pick that the engine refused 650 times.** The ENGINE's prompt lists the dead option, for a
  human and the bot alike: `lua/phases.lua:3100-3112` (`Phases._action_charge_drag`) drops a candidate only when
  `Phases._charge_landing` refuses it for line of effect (`land.valid or not land.no_loe`), so a candidate refused as
  off the traced trajectory ("the landing leaves the traced line of sight to X (a charge cannot flank)",
  `lua/movement.lua:2790-2798`) stays in `action_charge_pick_target`; the granted drop's pick
  (`lua/phases.lua:11999-12037`, `action_granted_charge_pick`) filters nothing. The menu's charge row sends
  `{ action = "charge", target_id, destination }` but `Phases._action_execute` (`lua/phases.lua:2296-2298`) passes
  only the destination, so a landing in reach of two enemies always raises the pick. Fixed in the view only:
  `AB.charge_pick_ok(d, c)` (the same `Phases._charge_landing(unit_id, c, destination)` the pick's answer runs) filters
  both pickers' rows; a pick with no accepted candidate lists only `cancel`. The engine and the bot are unchanged.
- **Item 2, `check_move` with `granted = true`.** `AB.grant_check(uid, shift)` reads the seat's pending granted
  prompt (`action_granted_move`, `_choose`, `_ap_choose`, `_attack_target`): another unit's grant, an attack-only
  grant and a shift the grant does not offer (`can_shift`) answer `valid = false` with the reason; else the point is
  judged by the door's own clamps and check (`Phases.move_clamp_core` with the grant's cap, `Movement.validate_move`
  with `Movement.grant_move_opts`, as `Phases._granted_destination` does). A drop past the cap is CLAMPED by the
  engine, not refused: the reply is `valid = true` with `nudged` ("clamped to the grant's 2\"") and `landing`. A
  refusal's way out names "the granted move is at most N\"" and the nearest point within it. No granted tiny-move
  stop (the grant, not AP, pays). Every reply of a judged grant carries `granted = true`; with no granted prompt of
  this seat up the normal check runs and `granted` is absent (core.py then never stops on it).
- **Item 3, `only_own`.** `AB.spell_only_own(seat, card)`: harmful is read only as a numeric `damage` /
  `base_damage` in `Spells.DEFINITIONS` (the definitions carry no harmful / helpful mark; Forced March's
  `damage_and_buff` is a cost on a buff), so debuffs are not flagged and no SKILL row is flagged
  (`APSkills.DEFINITIONS` has no harm mark either; its attack skills target enemies only). The legal targets are the
  engine's (`Phases._unit_slot_synth` + `Phases._get_valid_spell_targets` for the first unit slot, else the def's
  `target_filter`); an enemy under Entrap the Mind is not "own". The menu row gets `only_own = true` and the text
  "(every legal target now is your own unit)".
- **Item 4, the end row's `stops`.** Only while the active unit has AP left AND another row is a real choice (not
  the end, not cancel / decline / a giving-up answer, not `useful = false`).
- **Item 5, Barter.** Card text (`CARD_DB.Barter.ability_text`, checked): "Search your deck for an item and reveal
  it". Barter joins `AB.REVEALED_PICKS`; `AB.slot_public_words` names a revealed deck pick by its card (the line
  reads "Horned Helmet (for Barter)  [revealed]" whatever label the answer carried); the journal tells it too (the
  quiet card_name slot makes a line for a revealed pick; Rippling Potential's picks now reach the journal as well).
  Hunter's Sense / Choice of Brutality stay hidden. Amended: s161 U7 (the Barter pick was pinned hidden).
- **Item 6.** `ends_text` on a spell-target row flagged `ends_activation`: the cost alone, without the brackets.

New / changed fields for the Python side: `granted` (check_move reply), `nudged` / `landing` also for a grant's cap
clamp, `only_own` on spell menu rows, `ends_text` on target rows; `stops` on the end row is now absent at 0 AP or
with no other real option. Removed from the charge pickers: rows the landing check refuses.

Tests: `spec/s165_round15b_view_spec.lua` (7). Amended with their reason: s161 U7 (Barter, card text) and
agent_bridge_view_spec "granted actions" (its granted charge pick pinned a candidate out of charge range, a dead
row; now only cancel). Run, each file alone, plain and `--shuffle`, all green: s165 7, s164 view 24, s161 29, s162
20, s163 15, s159 24, s157 16, s158 14, s154 23, agent_bridge_view 88. stylua and luacheck (lua/ spec/
scripts/bot_match scripts/play_console scripts/agent_bridge) 0 / 0. Mutations on a copy (scratchpad r15b_mut, one
wrong value per fix, s165 + s161 run): 25 defined, baseline green, all red.

## Round 16 -- the Lua side (reviews 13a-13d: games v27-v30)

`lua/agent_view.lua`, `scripts/play_console/helpers.lua`; the engine half (E1 Distract + extra damage, F1 Empower
Spell / Witchcraft "a spell you play", F3 the Augury reveal line, G2's `Spells.trample_victims`) is
`docs/progress/phase_4j.md` "Round 16". Single engine checks as facts; nothing hidden.

**Said loudly, the reviews / brief vs the code.**
- **E4 / F6 / H16 (`kill_plan all` headers only) was NOT a MoonSharp difference.** The games ran in the plain-Lua
  console (Lua 5.4.8, `lua` on PATH). The `all` loop took the LAST line containing "cumulative kill", which is always
  the fixed note "NOT COUNTED in the cumulative kill: ...": `"cumulative kill ([^;]+)"` never matched it (the word is
  followed by ':'), so no figure was ever printed. Reproduced in busted; the reviewer's plain-Lua check used a text
  without that note. Review13c's "D16 held" was wrong too (v29/out/171.txt shows the same headers).
- The brief's E8 "planned" marker lives in the bot's plan-pick labels (bot.lua), so the view strips it in the option
  labels and in `opp_answer_text`; the bot is unchanged.
- review13d H1's "S163 removed level along with 0-0": level is back (outside setup and 0-0 in round 1).

| id | status | what |
|---|---|---|
| E1 view | done | the distract window's `after_reaction` reads the engine's `after_distract` |
| G1 / E5 | done | `AB.activation_damage(uid)`: Decaying, Regeneration, every other unit's on_activate_aura (Dire: engaged with LoE; Noxious Fumes / Bestow Regeneration: range), Hazardous, minus Resistance + Aegis; STATS trait "on activation: Dire of E1 3 (hp 3 -> DEFEATED: +6 to the enemy)"; unit-pick rows `on_activation` (text), `on_activation_lethal`, `stops` when lethal and another unit can be picked; reach / kill plans / DECK END: a unit its activation kills is no attacker ("cannot attack it this round: M5 (on activation ...)"), a step that survives it names it; `race.<side>.certain` [{unit, worth, text}] |
| G3 | done | `units[].skills` (string, every printed + granted skill, levels where printed at more than one level or not 1) |
| E2 | done | `damage_mods`: "Distract of E1 (NOT applied ...)" / "not available: exhausted"; odds "DISTRACT: E1 may exhaust ...: the kill chance if it does: plain X%, with Smite Y%"; kill plan "DISTRACT:" line, `distract_kill`, `conditions` |
| E3 | done | `AB.reach_ctx`: a unit not active engaged with Draining Presence counts 1 AP (reach, kill plans, DECK END); the step says "(AP cap: Draining Presence of E3)"; `plan[].cap` |
| E4 / F6 / H16 | done | `kill_plan` returns `kill` (number) and `conditions`; `all` prints "E2: kill 49% (0% if Protection absorbs)" |
| G2 | done | Trample Through position rows: `text` "passes over: E5 3 (hp 3 -> DEFEATED: +10 to you), M4 3 (YOURS, hp 8 -> 5)", `passes_over` [{unit, damage, defeated}]. Not done: Trample Through in threats / kill plans |
| E6 | done | `AB.sole_denier(uid)`: a STATS trait "M3 is your only denier of 2 husks: if it falls, the enemy's claims then: ... (+20): the enemy 25 -> 50 (40 or more)"; the lethal AT STAKE note + `opens_claims` {gain, from, to}; RACE defeats include a denier whose worth + opened claims meet the need (`opens`) |
| G4 | done | `reach_point`: when no one-move spot exists, the reach route with the free (Dash) leg: `dash` {x, z}, `text`; the active unit with its free move open now gets the same two-leg route in `reach` |
| E8 | done | `AB.strip_planned`: option labels and the other seat's line |
| G10 / F13 / E13 | done | Chaotic Bargain's discard and Consume Carcass's banish "discards X [revealed]" (`AB.PILE_SLOT_PICKS`); runefold_pick "plays from its discard X"; placements "[OPP] placement -> places terrain at 0,11" (helpers.lua). Not done: the Bargain's die value (the answer carries no result) |
| G11 | partly | Overwatch units' pick row: "activating it ends its Overwatch this round (it exhausts)". Not done: Arcane Mirroring's eligible-ally INFO |
| F2 | done | `opp.legacy` {card, skills}; `spell_exposure` names a Runefold enemy's basic / elite discard spell "in its discard: castable from there in its activations, Runefold Acquisition, N echo" (printed + 1), no "may be in its hand" |
| F3 | done | the engine's reveal line (both seats); runefold row `text` "then Molech's Augury reveals your top card: a spell is drawn; DECK: ..." |
| F4 / E12 | done, no spec | the stack refusal gets `AB.refusal_way_out`'s text and `nearest` |
| F7 | done | toward / toward-all and check_move replies for the own Seeker or a carrier: `exposed` (AB.exposed_at) |
| H1 | done | `AB.race_deck_end` fires at level (m <= o) at a shared short Refresh, outside setup and not at 0-0 in round 1; `alarm.level` |
| H2 | done | `race.<side>.decided_at` {round, need = other + 1 - mastery}; defeats listed against that need |
| H5 | done | end row `stops`: "M4 is the last unit that can deny husk_2 this round (claim now by E6: +10 to the enemy)" (`AB.last_denier_stop`) |
| H6 | done | `order_immaterial` reads the engine's "Regeneration — Vorendal" labels (it never matched them) |
| H7 | partly | `me.closed_in` [{id, text}] every action view (AB.route_out, cached per board). Not done: the deploy fact, the closed-in blocker in refusals |
| H8 | done, no spec | a "nearest point" no nearer than where the unit stands is said so, with no `nearest` |
| H10 | done | prof_line (odds, threats): "kills 0% with Persist used (X% if its owner does not use it)" |
| D11 | done | knockback / pull: "no push" / "no pull" listed last; `defer` in DECLINE_LAST |
| D13(5) | done, no spec | nudge / clamp warnings under 0.15" dropped |
| E11 | done, no spec | toward replies for a husk goal: `claim_rim` |
| not done | - | H3 (summed spells), H9, H14 (Ambush at deploy_select), E7, E14 (Pact facts), F8 (`price`), F9, F10, F11, F12, F14-F19 Lua halves, G7 / G9 / G14 (core.py's race / round lines), B7, C13 |
| Python's | - | E9, E10, G5, G6, G8, H4, H11, H12, H15, F5 |

**Fields for core.py:** unit rows `skills`; unit-pick options `on_activation`, `on_activation_lethal`, `stops`;
kill plan `kill`, `conditions`, `distract_kill`, `plan[].cap`; race `certain`, `decided_at`, `defeats[].opens`;
stakes `opens_claims`; trample position options `passes_over`; reach_point `dash`, `text`; toward / check_move
`exposed`; toward `claim_rim`; view `me.closed_in` [{id, text}], `opp.legacy`; `alarm.level`; check_move stack
refusal `nearest`. Not provided: spell rows `price` / `price_why` (F8 not done).

Cost (MoonSharp, not measured live): `AB.activation_damage` per unit per view (STATS) and per reach context (it walks
the on_activate templates against every other unit); `AB.sole_denier` per unit per view (held_back per husk and enemy);
`AB.route_out` per own unit, cached per board.

Rules questions left open: the bot's Distract rule after E1 (it still reads a flat 1); Distract after earlier
reductions (the conversion overwrites them, as before); whether Resistance applies to Dire / Noxious Fumes damage
(the view subtracts it, as apply_damage's pipeline does for every damage).

Tests: `spec/s166_round16_view_spec.lua` (23), `spec/s166_round16_engine_spec.lua` (9). Amended with their reason:
s161 U2 (level at a shared short builds the block again, H1), s162 W27 (the activation-damage trait), s163 L3b (H1),
agent_bridge_view (no push / no pull last, D11; the race's `at_refresh` defeats, H2). Run, each file alone, plain and
`--shuffle`, all green: s166 view 23, s166 engine 9, s165 7, s164 view 24, s164 immunity 4, s163 15, s162 20, s161 29,
s159 24, s157 16, s158 14, s154 23, agent_bridge_view 88, templates 181, skills 217, spells_swift, legacies, s75_f2,
s103, s146_owner_rulings, s69_fix_b, s74_s21, s155, s93_bot_runefold, s81_bot_fixes, s92_bot_prompts, s102_bot_cards.
stylua and luacheck (lua/ spec/ scripts/bot_match scripts/play_console scripts/agent_bridge) 0 / 0. Mutations on a
copy (scratchpad r16v_mut, one wrong value per fix): 46 defined, baseline green; 45 red, 1 equivalent (Distract
holder "is the target itself": Movement.is_within(t, t) is true, so the other branch covers it). The first pass had
8 more green, each fixed: three weak mutations (sole denier, no-push order, Witchcraft's gate: the frame fallback
also catches it) and five weak examples tightened (Focused Blast's extra, the other side's "spell" frame, a trample
victim off the line's centre, the odds' Distract figure, the Runefold price).

## Round 16b

The Lua rest of reviews 13a-13d, `lua/agent_view.lua` only (no engine file touched; `scripts/play_console/helpers.lua`
unchanged). Single engine checks as facts; the seat's own hand only; nothing of the other seat's hand, deck or
choices.

**Said loudly, the brief / reviews vs the code.**
- H9's "charge reason printed twice" is already fixed on the Python side (core.py prints `charge_why` only when `why`
  does not hold it); the Lua `why` keeps its "; no charge: ..." clause.
- G10: the die value IS public: the engine's `on_spell_played` carries Chaotic Bargain's roll as `targets[1]` (the
  roll slot), so the cast line says it. The chat's "rolls a virtual d20" line is dropped as noise, as before.
- C13's CARRIERS wording is applied at the RACE carriers line only: `carrier_spot_text` also feeds the `husks` helper
  ("if carrier M1 falls: husk at ...") and kill plans, which already say "if it falls".
- B7: kill-plan steps had NO retaliation facts at all (only `odds` called `attack_answers`): new, not a fix.

| id | status | what |
|---|---|---|
| H3 | done (narrow, exact as stated) | view `me.spell_sums` [{target, total, hp, worth, kill, decides, steps [{card, damage}], echo, channels, text, left_out (first row), in_deck_end}]: the most damage of the seat's own hand spells on one enemy this round by an exact search over the hand: echo at PRINTED prices, one channel per own unit still to activate (Dual Spell 2; the active unit's played channel counted), swifts free, the engine's target lists (`Phases._get_valid_spell_targets`), the reductions per spell (`AB.spell_damage_on`); Protection absorbers, Spell Immunity, Persist named. Rows only for a kill or a defeat meeting the race need (`need`, `decided_at.need`), at most 3. While the deck-end block is up a 2+-spell kill also joins `race.me.spell_kills` ("together: ...") and `deck_end_key`. Counted: Forced March, Brutal Outburst, Twin Flames, Liastrum Discharge (base 2), Horrific Archery, Unmake, Death's Call. Left out: discounts (Arcane, Spell Focus, Catalyst, Soul Sacrifice), X costs, reaction-only swifts, caster-dependent or slot-walk spells, area spells on a unit / point, Runefold casts, Empower Spell / Witchcraft, Quicken |
| F8 | done | action menu and swift window cast rows: `price` (Spells.get_echo_cost), `price_why` ("2 - 1 Arcane (Starcast Halls under M2)", "- 1 Spell Focus", a free cast, "Catalyst offered at payment: down to N", "the engine's price N" when another modifier applies) |
| H7 | done | deploy_place rows: `closes_in` [codes] + text "closes in your M4 (no legal move once placed here)" (`AB.deploy_closes_in`: a probe base in State.units, `AB.can_leave` before / after); a refused move with no path, or a path longer than the move, appends `AB.own_blockers`' text and "M4 is closed in itself (no legal move now)" |
| F9 | done | `AB.exposed_at` (kill plans, move / toward replies) adds "E6 COULD with Relentless Surge (their Legacy)" (threats' own `reach_with` bound); the plan legend says so |
| H14 | done | deploy_select rows of an Ambush card: "AMBUSH: it may deploy wholly inside Concealing terrain, engaged too (FAQ p18): Deathshroud Mire: 3 of 17 points checked legal now, e.g. (x,z); nearest enemy E3 2.1" rim" (`AB.place_ok_entry`, the deploy door's checks) |
| G11 | done | swift_reaction INFO with Arcane Mirroring in hand at an action_resolved window: "allies of yours that can repeat it now: M2 (exhausted: a granted action still acts), M6" (`Spells.mirror_candidate_ok`) |
| H9 | done | reach rows: `after_move_why` "no move + attack: 18.4" rim to rim > SPD 8 + attack reach 1" (with the free (Dash) move: its two-move bound, or "no attack spot found by path") |
| B7 | done | `AB.attack_answers(a, t, kind, at)`; odds "this attack (made from (x,z), its charge) ... has Riposte"; kill-plan steps "; DRAWS: ..." from the step's spot |
| G10 | done | cast line / journal "(rolled 3: odd: discard a card, then draw 1)" |
| E14 | done | Pact of Demise target rows "(DEFEATED: +4 to the enemy)" / "(+3 to you)", carrier -10 |
| F10 | done | Protection modifier "(twice per activation: Protection 2)"; DECK END kills and `kill_plan all` lead with the absorbed case: "kill 0% while Protection absorbs all it can (96% if it does not)" |
| F11 | done | route out: "every legal one of the 8 sampled moves of its SPD 6", or a third of it, crosses it" |
| F12 | done | a banished card never seen cast: "seen: banished, never cast" (known spells and public extenders) |
| F14 | done | CARRIERS "defeat = the enemy +10 (39 -> 49: 40 or more)" |
| C13 | done | CARRIERS "if it falls, a husk at (x,z): ..." |
| F18 (1) | done | relic verb rows by card: "relic Fang of the Damned (melee) E2" |
| not done | - | E7 (Python did it), F15 / F16 / F19 (Python did them), F17 (lanes a SPD-0 deploy closes: only the no-legal-move fact), F18 (2)-(6) (Python / done earlier), Trample Through in threats / kill plans, the bot's Distract rule |

**Fields for core.py:** view `me.spell_sums` (render `text`; skip rows with `in_deck_end` when the DECK END block is
shown); cast rows `price` / `price_why` (already read); deploy_place rows `closes_in`; reach `after_move_why` (already
read). Everything else is inside existing texts.

Cost (MoonSharp, not measured live): `AB.spell_sums` once per board / hand / echo / activation (cached
`AB._sums_cache`): one target list per counted spell, then per enemy a search over at most (echo+1) x (channels+1)
states per hand card; `AB.deploy_closes_in` per listed deploy point: `AB.can_leave` (first legal of up to 16
validate_move) per own unit within one move of the point, the baseline cached per board (`AB._leave_cache`).

Rules questions left open: none new (Ambush per FAQ p18; Protection per its level text; Chaotic Bargain's roll is
the cast's public slot).

Tests: `spec/s167_round16b_view_spec.lua` (21). One spec amended, with its reason: agent_bridge_view item 4 (a
banished, never-cast Liastrum Stride now reads "seen: banished, never cast", F12). Each file run alone, plain and
`--shuffle`, all green: s167 21, s166 view 23, s166 engine 9, s165 7, s164 view 24, s163 15, s162 20, s161 29, s159 24,
s157 16, s154 23, s158 14, agent_bridge_view 88. stylua and luacheck (lua/ spec/ scripts/bot_match scripts/play_console
scripts/agent_bridge): 0 / 0. Mutations on a copy (scratchpad r16b_mut, one wrong value per fix, s167 run): 28
defined, baseline green, 28 red. Not covered by a mutation: H3's Persist / Protection / Spell Immunity tags, the swift
window price rows, H9's Dash clause, and the B7 kill-plan "DRAWS" line (only `attack_answers(..., at)` is covered).

## Round 16 -- the Python side (reviews 13a-13d: games v27-v30)

core.py, cli.py, the handbook, decks.py / DECKS.md (`scripts/agent_bridge/tests/test_r16.py`, 54). Facts only; every
Lua field read defensively (the old behaviour stands without it). Nothing a seat reads names the other seat's hand,
deck or face-down choices: the new lines (round marker, NOT IN THIS WINDOW, the decline note) read the seat's own hand
and the public board only.

**Said loudly, the brief / reviews vs the code.**
- E9's "dropped silently": the reply went on to the open target prompt (M3, M6, cancel), so nothing was spent; what
  was silent was the dropped "on M4". The per-target rows the menu listed (M3 only) were not the prompt's list (M3,
  M6), so the refusal is made AT the target prompt, not from the menu rows (refusing from the rows would have refused
  a legal M6).
- review13a's E10 "hold for the Seeker only when lethal" covers windows whose damage is not yet known (an attack
  before its roll, a targeting spell): those still hold. The cut is "damage known and not lethal".
- The `end` dropped after steps (brief item 5) loses no call: the `end` is carried out and the rest needs a wait
  anyway. The long text is now once a game, then one clause.
- G7's fix text ("deny husk_2") is advice: only the list is changed.
- F6 / H16 (`kill_plan all`): core passes the Lua text through; the fault was Lua's (its section above).
- The `before` selftest run wrote a game directory into the frozen snapshot (session.py writes beside itself); it
  was deleted after the comparison.

| id | status | what |
|---|---|---|
| G6 / F5 / H12 (ruling 37) | done | challenger ASKED: "A bid COSTS the card: it is banished whether you win or lose; if the holder does not contest, your bid wins"; the holder's too; handbook "win or lose (a bid always costs its card)" |
| G5 | done | `_husk_short_stop` reads the menu state: any `end` / `end all` (first step too) with AP left while `husk_short` names a husk no other own unit can claim; `CLAIM RANGE:` line at every such menu |
| E9 | done | per-target rows only, none for the unit: refused before sending; the plain row sent: its unit-target prompt without the unit is REFUSED with the targets offered (a cast's mode / card slot first keeps the unit waiting) |
| E10 | done | `Orders._stake_facts`: carrier / Seeker facts only when the damage is not known or the hit is lethal (by the flag or hp <= damage); a landed hit that left it alive holds nothing; GUARD line and handbook say it |
| E11 | done | a `move toward husk_N` plan: "it ends in claim range of husk_N (0.7" rim to rim or less)" / "at most N" short of husk_N's claim range" (Lua `claim_rim` exact, else the goal point's 0.6" + the route left, an upper bound) |
| G9 | done | `=== ROUND N (since your last view R(N-1)'s end phase passed: mastery you a -> b, enemy c -> d; relics claimed since; in your hand now, not at your last view: ...) ===` |
| end after steps | done | the long text once a game, then "(the turn passed): send them after your next wait" |
| G7 | done | defeats counted only `with_claims` are left out once the claims reach the win |
| G8 / H15 | done | `end all` with the Lua kill facts saying no kill: one line a round, no stop (the alarm's line only for `end all!`) |
| F19 | done | no legal-attack stop in `end all` at 40+ and ahead with no own carrier |
| F14 | done (core half) | a "denies EX's claim only" clause for a claimer not listed is dropped |
| F15 | done | no "+-3 needed" at 40+: "you are at 43, 40 or more and ahead ... it must still hold at the end of the End Phase" |
| F16 | done | a bridge fact line "(...)" once per reply |
| H1 / H2 | done | `_deck_against`: level at a shared short Refresh counts (not 0-0 in round 1): the alarm "(you are level: a draw as things stand); +1 net needed ... (+0 to draw)" and DECK END; RACE FACTS for a level seat too; the Lua `decided_at` in RACE ("+N net to be ahead", the defeat list counted against it), else core's own clause for a seat ahead |
| H4 | done | a move / shift step at a prompt that is no action menu, grant or position prompt: "a concurrent_trigger_order prompt is open: answer it first (...); nothing was sent" |
| H5 / H6 | Lua | the end row `stops` and `immaterial` are read as before |
| H11 | done | STATUS "(CLI: wait)"; handbook "CLI: each tool is a subcommand (`wait_for_turn` is `wait`)"; `act` one argument per step |
| H13(4) / H13(5) / E15(2) / F18(2) | done | "(no decision pending)"; `clean_nudge` drops a clamp of 0.1" or less or to the same point |
| E5 / G1 | done | unit-pick rows: `on_activation` on the row, its `stops` stop `activate M5` ("M5 is not activated"; `!` sends; never on a one-answer pick); a forced pick says "the unit choice had one answer, so it was activated for you; <its fact>" |
| E7 | done | swift windows: "NOT IN THIS WINDOW: Somber Surrender (in hand and affordable; ... one with no trigger only at quiet points)", once a round per card |
| E8 | done (both sides) | "planned M3" -> "target M3" in labels and [OPP] lines |
| E15(4) / (7) / (9) | done | "an andravons_protection prompt"; `reach` of a unit with no attack is one line; the charge reason once; "-> end activation" |
| G4 | done | the Lua reach_point `dash` route: the free (Dash) leg is sent, then the point |
| G14 | done (core half) | the seat the clock favours: "the enemy's deck comes up short first (R13 Refresh): that Refresh is the enemy's loss unless it reaches 40 and leads at an End Phase before it (it needs 14)" in RACE |
| G13 / F8 | done | after a cast "ECHO 9 -> 9 (net 0 ...)"; cast rows "[1 echo: 2 - 1 Arcane (Starcast Halls under M2)]" from the round-16b `price` / `price_why` |
| H3 / H7 (16b) | rendered | `me.spell_sums`: "SPELLS IN HAND, summed (your own hand): <row texts>", rows `in_deck_end` skipped while DECK END is shown, `left_out` once a game; deploy rows' `closes_in` text through OPTION TEXT (no stop: the point is legal, the fact is said) |
| G12 | done | ingor: Entrap the Mind, Heartstab's push as denial breakers, Bloodfeast Raptor, Chaotic Bargain; handbook: the deniers' line names them and Teleport |
| G3, E6, F2, F7, H7 | rendered | `units[].skills` on STATS, `defeats[].opens` / `at_refresh`, `race.certain`, ENEMY LEGACY, `exposed` on check_move, CLOSED IN |
| efficiency | done | `rules <word>`: the glossary line alone, else 1.5K (`rules <word>!` all); a swift's option text once a game at its windows; a standing-order note at the third swift window declined by hand; STEPS once a game (and full states); the DEPLOYMENT block once while unchanged, the corners left to the zone choice's options; "STATUS: waiting (again)" |
| not done | - | G15 (latency, no fix), G16 (game_rules.md, not this side's), F18(5), H17 (threats text, Lua), all Lua-caused rows (the Lua section above) |

Handbook 36355 -> 36289 bytes, DECKS.md 29382 -> 28678 (the AP "When:" notes that only restated the skill text cut:
Wild Strike, Sweep, Battle Cry, Heal, Teleport, Reforge, Overrun; play-lesson advice lines cut: fliers, Pray, mass
damage, the scripted bot's feeding, the clump, human-hunting, "aim the Scepter").

Selftest (seed 3, one game at a time, the frozen round-15 tree; after: this round's Python dropped in, the same Lua):
the same game (lost 10-42, R4, 118 calls); act reply mean 314.6 -> 315.8 tokens, max 909 -> 999; full view mean
922.3 -> 932.0, max 1174 -> 1177. The setup DEPLOYMENT cut saves about 500 characters on each of three placement
replies; the rise is H1's new level-seat alarm (this game is 10-10 at a shared R13 short Refresh from R2) and the
round markers.

Amended with their reason (the behaviour changed on purpose): test_core (a known non-lethal hit on the Seeker is
declined by the order, E10), test_r13 / test_r14 (the guard examples use an unknown or lethal damage, E10), test_r11b
(another husk's husk_short stops too, G5), test_r15 (the no-kill line's words, G8), test_r9 / test_r10 / test_r11 /
test_r14 (level at a shared short Refresh raises the alarm and DECK END, H1; 0-0 in round 1 still none), test_r11 /
test_r12b (two handbook lines reworded), test_r8_core (its window test's 'end' is 'end!': G5 now stops a plain end while a husk is in claim reach), test_console (the seed-3 game with the round-16 Lua reaches a relic claim, whose row reads "for M5" since round 15, and a lethal Hazardous window between 'move to reach' and its attack: the promise is checked at the landing; it reaches no swift window, checked when one comes; round 15's `race.me.kills` is no forecast field: since H1 it is sent at level too). The last two fail the same way with round 15's Python on the round-16 Lua (a control run): the game path, not core.py. Mutations on a copy (scratchpad r16p_mut, `python -B`, no `__pycache__`, one
wrong value per fix, test_r16 run): 61 defined, baseline green, all red (the first passes had 4 green: the one-answer unit pick, the affordable-swift filter, the spell sums' left-out list
once a game (a delta never repeats it; a full state did), and a key-rename mutation that changed nothing printed;
three examples added and the fourth mutation rewritten to a wrong text, then red). Every module of
scripts/agent_bridge/tests green, one at a time, on a snapshot of the finished tree (round-16 / 16b Lua, this
Python), console modules with AGENT_BRIDGE_CONSOLE=1.

Wanted from the Lua side: nothing more for this round (F8's price and G10's roll came in round 16b).

## Round 17 -- the Lua side (reviews 14a-14d: games v31, v34, v35, v36)

`lua/agent_view.lua`, `scripts/play_console/helpers.lua`; one read-only engine field (`lua/effects/templates.lua`,
`docs/progress/phase_4j.md` "Round 17"). Single engine checks as facts; nothing of the other seat's hand, deck or
choices; no bot behaviour changed.

**Said loudly, the reviews / brief vs the code.**
- **M5's "the G2 block did not run or its pcall failed" was neither:** a LIVE position prompt carries its check
  function (`context.check`), so `FULL.action_select_spell_slot_position` lists the points and `AB.options` returned
  them BEFORE the rows pass (`AB.r15_rows`), which holds the passes-over block. The s166 spec passed because its
  context had no `check`. The same early return also hid every other `r15_rows` fact on live position prompts
  (Telekinesis' relocated reach). Both now run on the FULL rows.
- **J5 (DECK END 100% vs kill_plan 77%): cause NOT found.** Not the enemy's deploys (p2 had sent `done` before
  p1's DECK END) and not a stale reach cache (`kill_plan` resets `AB._rc` per evaluation and restores positions and
  engagement). DECK END kill figures are now printed in the action phase only (the review's fallback).
- **M12 is partly Lua:** the unit-pick row put the activation fact in BOTH `text` and `on_activation`; core.py
  renders both. The row's `text` no longer repeats it.
- **The brief's "hit windows" list:** `attack_declared` and `after_attack_roll` carry no damage (not rolled / not
  scored); only `hit_scored` carries `result` (a hit or a critical hit; the graze path opens no hit window).
  *S258 review: since S258 the three windows open for every attack (skill, card and legacy attacks too; no declared
  window on a same-owner attack). A skill attack's `hit_scored` also carries `extra_damage` (on every result) and
  `hit_extra` (a hit only), the damage added after the window; `AB.prompt_stakes` and `AB.attack_window_result` add
  them (Smite at die 19: "hit for 10; as a graze 8").*
- **Warding Insight was hand-gated, not unclassified:** its trigger is a played spell and the placement is seen at
  a table; it is now public in words, never the card (s154 J8 amended).

| id | status | what |
|---|---|---|
| J1 | done | `AB.prompt_stakes`: at `hit_scored` the damage is `trigger_context.result.damage`, landed through `AB.pending_net` (the pre-damage window's order): `stakes.damage`, `stakes.lethal`, "the hit: 3 -> 3, LETHAL"; the attack line is words (`AB.attack_window_result`): "hit for 3 (roll total 16 vs DEF 12); as a graze it would deal 1 (not lethal)" (`stakes.graze_damage`, `graze_lethal`), "declared (not rolled yet ...)", "rolled 17 (not scored yet)"; never a table |
| M1 / K7 (ruling 40) | done | helpers.lua `act_cast`: a cast walk (the menu's "cast X", then the caster's `action_select_spell_*` answers, a swift's too) is held per seat, the last answer per slot kept; chat lines printed while the walk is open (refusals, re-prompts) and on a cancel are the caster's alone (`C.log_private`); once the walk leaves the caster's spell prompts (a counter window, the resolution, the opponent's own slot) the held lines are pushed; a cancel drops them. The journal (mod side) holds slot lines the same way (`AV.journal_flush_cast` on `on_spell_played`; a cancel or the next menu step drops them) |
| K13(1) / J13 | done | `jinx_discard` "discards X [revealed]" (`AB.PUBLIC_DISCARD_PICKS`); `arks_vision` "reveals X [revealed]" / "decline (nothing revealed)" (the index answer read through `ctx.cards`); `warding_insight` "keeps / puts the card it looked at on top / on the bottom of its deck" (public, never the card; out of HAND_GATED) |
| M3 / M4 / J6 | done | `AB.exposure(uid, x, z)`: the enemy units that can reach the unit, (a) rest of this round (the reach check) and (b) their next activations there (each as refreshed, 2 AP): attacks, summed mean damage after reductions, the swings' joint kill chance (`AB.swings_kill`, exact for those swings), what its defeat costs (worth, carrier -10, opened claims, Death Throes on own units). Cached per board. View `units[].exposure` {text} (own units, action phase); check_move / toward / toward-all replies `exposure` {text} and `exposed` for EVERY unit; threats "SUMMED ..." under each own unit; end row `stops` when either part's mean reaches its hp |
| M3 (pull / push rows) | done | `AB.forced_landing_facts`: "ends engaged with M4: yes / no; from there E2 can attack without moving at its next activation: M1 (hp 8, 2.3" away): 2 ranged attacks" |
| K5 | done | push / pull rows with one landing are one row ("push 2-4"", the shortest distance sent) |
| L1 | done | Hammerhaft's Heritage: `FULL.hammerhafts_heritage_draw` rows "draw" (`AB.deck_take_fact` + "(you then come up short alone ...)" when the draw makes the seat the one short first) / "do not draw"; INFO the same fact. Walked: every engine draw offered as a choice: Ark's Vision and Chaotic Impulse (had it), Triumvirate Liturgy's mode rows (the caster's 2-card draw), Choice of Malady (`CHOICE_INFO`: the CASTER's deck clock after its 3-card draw, to the seat that decides). Draws that are no choice (Trial of Stone, Death's Call, Chaotic Bargain's die, Mockery) carry none |
| J2 | done | RACE at a shared short Refresh with the side ahead (need 0): no "worth 1+" list (only defeats reaching the win total); `race.<side>.ahead` |
| J3 | done | a carrier's -10 counts toward the shared-short need (`defeats[].net` = worth + 10); DECK END's targets ranked by net value, plus any whose defeat alone meets the need ("E3 6 carrier (net +16 of the +13 needed): ...") |
| K8 | done | `race.<side>.defeats[].reaches_win`; `race.me.one_defeat` {text} (mirrored as `race.me.alarm.one_defeat` when the deck alarm is up): "!!! ONE DEFEAT ENDS IT: the enemy needs 2 (38/40): the defeat of any of M5 3, M7 7 takes it to 40 or more; attackable this round: M5 by E2" |
| J5 | partly | cause not found (above); DECK END kill figures only in the action phase |
| M2 | done | ENEMY RANGED REACH `move_reach` = RNG + (moves - 1) x SPD (the attack spends one of the moves' AP) |
| M5 | done | the rows pass runs on FULL position rows; `AB.trample_aim_rows`: for an enemy within SPD + 2" no listed point passes over, points just past it are tried with the prompt's check and `Spells.trample_victims`: a row "point passing over E1", or the first row "NO legal point within its SPD 6 passes over E1 (4.3" away) ..." (`trample_none`) |
| M7 | done | check_move / toward replies: `warning` "ends inside Hazardous 3: 3 now and 3 more when its next activation starts (hp 14 -> 11 -> 8)" (`Bot.hazard_cost`'s move / stay) |
| J4 | done | swift rows `immune` (code) + text "SPELL IMMUNITY: E7 (the attacker) may ignore Disembody: if it does, the hit stays a hit" for the swifts whose affected unit is no target (the engine's `SpellsSwift._affected_unit`: Shifting Winds, Brewing Fate, Disembody, Retribution, Curse of Lethargy, Dreadheart's Presence) |
| J8 | done | the spell_immunity INFO for an attack-acting swift: "Disembody acts on the attack your M7 is making: 'immune' keeps M7's attack as it is (the hit stays a hit)" |
| K1 | done | reach_point's Dash route: both legs through `Movement.validate_move` (the second from the free leg's end); a refused leg returns `error` with the reason (nothing to send). Not done: `plain` (the as-if-activated one-move point) |
| L3 | done | reach_point `kind`, `engaged` [codes at the landing], the other kind's landing `ranged` / `melee` {x, z, engaged}; a unit that can shoot gets the ranged landing when the melee one is engaged and the ranged one is not; `req.kind` asks for one. Not done: the Pull geometry fact on attack rows |
| K2 / L13 | done (K2) | place_near and check_place replies `closes_in` [codes], `closes_self`, `closes_text` (`AB.attach_closes_in`: the own units closed in, and the placed unit's own ways out with the card's stats). L13 is the handbook's (Python) |
| M11 | done (Lua half) | `me.closed_in[].kind` = "closed" / "hazard" (a hazard-only route is not closed in); naming the unit is core's |
| L4 | done | check_move / toward replies `denier_stop` {text, husk}: the move (its AP spent) takes the last own unit able to deny an enemy claim out of deny reach ("... '!' moves anyway") |
| L2 | done | absorb figures as the engine absorbs (FAQ p34): `stakes.absorbed`, `stakes.absorber_hp_after` from damage + `reduced_by`, then the absorber's reductions; the public "[OPP] ... absorbs 4 damage" |
| L5 | done | `units[].skills` print the level in effect (the registry's: Great Shield's bump) |
| L6 | done | odds: a multi-attack skill line says "not legal from where M1 stands (melee; 2 AP of 2; E10 11.6" away)" and gives no kill figure |
| K4 | done | odds for a Spirit at 0 hp at its pending Last Wail or acting through it: computed at 1 health ("is defeated: its Last Wail action ...") |
| M6 | done | swift windows (reaction and proactive): copies of one card are one row, `copies` and "2 copies in hand (one row: the same cast)" |
| K3 | done | initiative bid INFO "AT STAKE (initiative ...): the enemy's units can attack: E7 -> M3 (ranged x2 no move, hp 8); ... \| yours can attack: ..." (`AB.first_strike_facts`, each unit as refreshed, 5 per side, no-move first) |
| M15 | done | CARRIERS for a Seeker: "if it falls it returns to its Seeker zone (it can be deployed again, cost 10)"; `race.<side>.seeker_zone` {card, text} while a Seeker is off the board |
| M16 | done, no spec | the sole-denier line of a carrier denier adds its owner's -10 and the husk its own defeat leaves |
| H13(1) / M17(1) | done | "[OPP] relic_claim -> claim X for E1 ... at husk_4" |
| H13(3) / M17(2) | done | "[OPP] ... move to (-7.8,-13.7)" for a move / shift answer without a destination in its words |
| H17 | done | threats' COULD lines: the pair count and the two nearest pairs |
| M12 | done (Lua half) | see above |
| L11 | done | the printed nearest point is the one the move check accepts (to the hundredth when the rounded one is refused) |
| not done | - | J14 (Writhing Pain in kill plans), K6 (Rush position rows), M8 (reach's hazard route mark), M9, M10, L9, L10, M17(5) (the decision's `unit` at a spell slot: core may read it for the step) |
| Python's | - | J7 / L15 (the short-move stop on `move to reach`), J9, J10, J11, J12, J13(3)/(4), K9, K10, K11, K12, K13(2)/(4), L7, L8, L12, L13, L14, M13, M14, M17(4)/(6), H15 |

**Fields for core.py:** stakes `damage`, `lethal` (now set at hit windows), `graze_damage`, `graze_lethal`,
`absorbed`, `absorber_hp_after`; swift rows `immune`, `copies`; view `units[].exposure` {text}; check_move / toward /
toward-all `exposure` {text}, `exposed` (every unit now), `denier_stop` {text, husk}; reach_point `kind`, `engaged`,
`ranged` / `melee` {x, z, engaged}, `error` for a refused Dash route; place_near / check_place `closes_in`,
`closes_self`, `closes_text`; race `ahead`, `defeats[].net`, `defeats[].reaches_win`, `me.one_defeat` {text} (and
`me.alarm.one_defeat`), `<side>.seeker_zone` {card, text}; `me.closed_in[].kind`; Trample position rows
`trample_none`. Not provided: reach_point `plain`.

Cost (MoonSharp, not measured live): `AB.exposure` per own unit per board (two `AB.attack_plan` per enemy, the
second as refreshed), cached by `AB.board_key`; `AB.denier_move_stop` two husk reads per move check; the
first-strike facts one reach check per pair at a bid prompt.

Rules questions (`docs/progress/phase_4j.md` "Round 17"): Call the Fallen / Liastrum Transmuter never fire after a
spell kill (spell damage credits no killer; the FAQ calls a spell defeat one "I" make); Warding Insight's placement
after Ark's Vision drew the looked-at card; Divine Retribution with Riposte on one prevented graze; Warding
Insight's placement made public by analogy with ruling 34 (text silent on it).

Tests: `spec/s168_round17_view_spec.lua` (30), `spec/s168_round17_engine_spec.lua` (2). Amended with their reason:
s164 B1 and s165 item 5 (the journal holds a cast's slot lines until it is played, ruling 40: `journal_flush_cast`),
s166 F7 (every unit's landing names its attackers, J6), s166 G1 (the activation fact is the row's `on_activation`
only, M12), s157 B16 (the ranged reach after one move, M2), s154 J8 (Warding Insight's placement is public, J13(2)),
agent_bridge_view round 4 odds (Onslaught's figure only where legal: the attacker is put in contact first, L6). Each
file alone, plain and `--shuffle`, all green: s168 view 30, s168 engine 2, s167 21, s166 view 23, s166 engine 9, s165
7, s164 view 24, s164 immunity 4, s163 15, s162 20, s161 29, s159 24, s158 14, s45 16, s157 16, s154 23, s126 31, s110
14, agent_bridge_view 88. stylua and luacheck (lua/ spec/ scripts/bot_match scripts/play_console scripts/agent_bridge)
0 / 0. Mutations on a copy (scratchpad r17v_mut, one wrong value per fix): 59 defined, baseline green, 57 red, 2 green
and equivalent: the cancel line kept in the held walk (the slot it cancels is always answered again before the cast
plays, and the later answer replaces it), and the enqueue-time `reduced_by` (the queue's `revalidate` sets it again
at promotion; the revalidate mutation is red). Not covered: L11 (no spec), M16 (no spec).

## Round 17 -- the Python side (reviews 14a-14d: games v31, v34, v35, v36)

core.py, the handbook, the two-seat tests (`scripts/agent_bridge/tests/test_r17.py`, 68). Facts only; every new Lua
field read defensively (the old behaviour stands without it). Nothing a seat reads names the other seat's hand, deck,
face-down choices or a cast that has not resolved.

**Said loudly, the brief / reviews vs the code.**
- J1's Python half was real too: `if_holds` and the guard read the stakes' `lethal` flag alone at hit windows, and the
  AT STAKE line printed `st['damage']` as given. Core now has ONE test, `stake_lethal` / `stake_damage` (the flag, or
  a known damage at or over the hp; the hit_scored context's `result.damage` as a fallback; never for a
  `post_damage` window, whose hp is the hp after), used by the swift `if` orders, `absorb / andravon if prevents
  defeat`, the GUARD, AT STAKE and the lethal totals line. The old `_stake_facts` compared hp and damage at
  `post_damage` windows too (a survivor at hp 3 after 4 damage read "lethal"); that is gone.
- M1 / K7: two_seats.py broadcasts nothing itself (every reply is built for its seat by the game side); the leak was
  the seat's event stream. The Python filter (`Core._seat_lines`) now holds the other seat's cast step and its slot
  answers until the cast's `[spell]` / `[swift]` line (or a counter's "is cancelled"), drops its refused answers and
  the engine's refusal lines, and drops a cast its caster cancelled entirely, across replies. The round-17 Lua holds
  the walk itself and pushes its steps AFTER the played line; steps of a cast already played pass at once. Wait replies are plain
  text; plan stops read only the filtered lines, so a held cast stops nothing.
- L8's "enemy swifts seen" is the Lua discard + banish list (`AB.revealed_swifts`): a bid card is banished, so it is
  in it by construction. The header now says what the list is ("used (played or bid: in its discard / banish)").
- The brief's "one seat short alone loses whatever the mastery": the handbook's rules line said "a player who cannot
  draw at Refresh loses" without "alone" and "whatever the mastery"; the clock line said "that Refresh loses". Both
  reworded. Review14c's correction of the launch message stands: p1 lost at R12 as the seat short alone.
- Lua removed `warding_insight` from `AB.HAND_GATED` this round (J13(2): the top / bottom answer is public), so
  test_r12's "the Python list is the Lua list" went red; the Python fallback list drops it too.
- M13: the after-the-end WARNING could change nothing; it is dropped with its state (`_idle_check`), not moved before
  the end (the end stops that exist cover the cases the review named: a claim in reach, a newly legal action, the
  Lua `end_stop` for a game-deciding unit).

| id | status | what |
|---|---|---|
| J1 | done (Python half) | `stake_lethal` / `stake_damage` at every window type; AT STAKE "damage 3 (LETHAL)"; `scrub` drops "result table: 0000..." from every reply (act, wait, state, reach, helpers). Tests per window type: hit_scored (result table), damage field + `dmg>=N`, pre-damage, guard decline, `if lethal!`, carrier + lethal, absorb / andravon `if prevents defeat`, a `decline <prompt> always` order |
| J9 | done | NOT UNDERSTOOD adds `NEAREST FORMS:` ('swift X when carrier activates' / 'vs carrier' / 'if carrier'; absorb / retaliate / push / claim / decline forms) |
| M1 / K7 / ruling 40 | done (Python half) | `_seat_lines` (above); test_two_seats' leak check also fails on any `-> cancel (for X)` line and on a slot line "(for X)" with no played line of X in the same reply |
| L8 | done (wording) | header above; the list itself is Lua's |
| M6 / J-(5) | done | rows that differ only by the copy of one card (same card, kind, target, text; no husk, no unit) are one answer: no "(#1 of that label)", the label and the bare number both send; rows that really differ say "name one by its number (1, 2) with '!'", the husk words only for rows with a husk |
| M14 | done | a label with every bracket left out ("claim Reaper's Edge for M2 at husk_1"); a verb then words inside exactly one label of that verb ("stage Bahig"); `place <word> near M3` for a word in one staged name |
| J11 | done | "deploy second" / "I deploy second" = the opponent deploys first; "the opponent deploys second" = I deploy first |
| J10 | done | `cancel` at deploy_swap_target, back at deploy_swap_source: cancelled there too ("the swap is left") |
| L10 | done | "no free legal point next to M3 (...); units of yours with one now: M4 ('place near M4')"; as a later step "STOPPED before step N ('place near M3', at deploy_place): ...", never "does not answer it" |
| M13 | done | dropped (above); handbook line cut |
| L4 | done (Python half) | the Lua move-check `denier_stop` stops a move / toward step through `_stops` ('!' sends) |
| L3 | done (Python half) | `move to reach E2 ranged | melee` asks the Lua reach_point for that kind (`kind`); a melee landing with `engaged` while `ranged` {x, z, engaged: []} exists stops with "'move X,Z' then 'attack E2'"; '!' takes the melee spot |
| K1 | done (Python half) | the Dash leg goes through check_move first; a refusal stops with the reason and the Lua `plain` one-move point |
| L12 | done | `absorb with M10` (that absorber absorbs; the guard still holds a carrier / Seeker / at-or-under absorber) and `absorb never except M10 [M3 ...]` (the others decline; the named ones follow the other absorb rules or wake you) |
| end all! chip (K10, v36 p1 #7) | done | with '!' the enemy's damage / engagements on units that are neither a carrier nor the Seeker are one line ("'end all!' goes on"); a defeat, mastery, or carrier / Seeker damage still stop |
| J12 | done | `move toward X` already at X: "already there (nothing sent; the plan goes on)" |
| J13(4) | done | `end!` then `end all[!]` is the end-then-end-all pair |
| J7 / L15 | done | a `move to reach` step is stopped only by the half-inch rule, not the "under 1\" nearer" rule |
| K2 | done (Python half) | `place near` and a typed point: the Lua `closes_in` (+ `closes_text`) stops the step ('!' places) |
| J2 | done | a side ahead at a shared short Refresh lists only defeats meeting its real need (no "worth 1+ ... enough only to be ahead"); the defeat lists are their own `RACE DEFEATS` line, printed when it changes |
| K8 | done | `race.me.one_defeat.text` as a `!!!` line; defeats with `reaches_win` marked "(40 or more)" |
| M15 | rendered | the Lua `race.<side>.seeker_zone` text as a `SEEKER ZONE:` line; handbook line |
| M11 (Lua `kind`) | rendered | `me.closed_in[]` with `kind` "hazard" goes to its own `ONLY THROUGH HAZARDOUS` line, not CLOSED IN |
| M3 / M4 / J6 | rendered | units[].exposure (own units) as an `EXPOSURE` line, per unit when it changes; check_move / toward `exposure` in the move lines |
| L2 | done (Python half) | the guard's absorber figure uses the Lua `absorbed`; AT STAKE "absorber M10 hp 18 -> 14" from `absorber_hp_after` |
| L7 | done | RACE FACTS for a level seat only at a shared short Refresh |
| L14 | done | the alarm's need adds "(+N after the claims now: you a, the enemy b)" from the race's `after_claims` |
| M11 | done | CLOSED IN prints "M9: closed in: ..." |
| M12 | done | one "on activation:" in the unit-pick row, not again in OPTION TEXT, once in the forced-pick line |
| M17(6) | done | no RACE / RACE DEFEATS once the phase is game_over |
| K9 | done | the CLAIM RANGE text for a husk with an enemy within 1" (the view's `enemy_rim`) says so and makes no stop |
| K12 | done | concurrent_trigger_order where every trigger but one is declined by a standing order: answered in one line |
| K13(2) | done | "concurrent_trigger_order: k1" -> "a trigger order chosen" |
| K13(3) | done | jinx_discard ASKED |
| K13(4) | done | two-seat waits are `STATUS: waiting (the opponent is deciding) ...`, then `(again)`; tests amended |
| K13(5) | done | no deploy facts for a point the placement check refuses |
| H17 | done (Python) | attacker -> target lists of six pairs or more are grouped by target ("E4 by M4, M1, M2, M5; E1 by ..."), lossless |
| handbook (item 7) | done | units block line of sight and paths; one seat short alone LOSES whatever the mastery, both short: more mastery wins, equal is a draw; a defeated Seeker redeploys and may claim the husk where it fell; Spell Immunity on your own swifts (Disembody on an immune attacker's hit, Curse of Lethargy); `place near` can fail; an enemy with 2 AP attacks twice, EXPOSURE sums it; `absorb with` / `except`; `end all!` stops; RACE DEFEATS |
| Lua | - | J3, J4, J5, J8, J13(1)(2)(3), J14, K3, K4, K5, K6, K11, K13(1)(2), L1, L5, L6, L9, L11, M2, M5, M7, M8, M9, M10, M15 (CARRIERS line), M16, M17(1)-(5) |
| H15 | partly | the no-stop line needs the Lua kill facts (`race.me.kills`), sent only while the deck-end block is up; elsewhere the legal-attack stop stands |
| M17(4) | Lua | the BID FACTS history is Lua's text |
| not done | - | M17(5) (the slot prompt's `unit` is the moved ally, a Lua field), J13(1)/(3) (Lua texts), the merged absorb prompt (the engine asks one protector at a time; `absorb with` / `except` is the Python answer) |

**Lua field names read this round** (sent early to the Lua side, all matched there): decision `stakes.damage`,
`stakes.lethal`, `stakes.result.damage` (fallback), `stakes.absorbed`, `stakes.absorber_hp_after`; check_move / toward
`denier_stop` ({text} or text), `exposure` ({text}); reach_point `kind`, `engaged`, `ranged` / `melee` {x, z,
engaged}, `plain` {x, z}, the request's `kind`; place_near / check_place `closes_in`, `closes_self`, `closes_text`;
view `units[].exposure` {text}, `race.me.one_defeat` {text}, `race.*.defeats[].reaches_win`, `me.closed_in` [{id,
text}] as before.

Handbook 36289 -> 36282 bytes (new: line of sight, short alone loses whatever the mastery, the Seeker's redeploy and
its husk, Spell Immunity on your swifts, `place near` failing / closing in, two attacks per enemy and EXPOSURE,
`absorb with` / `except`, `end all!`'s stops, RACE DEFEATS, `move to reach E2 ranged`; cut: the post-end WARNING
line, two play-lesson / scoreless-middle advice lines, the Protection / Phasing / Death Throes advice clauses).
DECKS.md unchanged (28678): it has no deck-end rule wording.

Selftest (seed 3, one game at a time, the frozen round-16 tree; after: this round's Python dropped in, the same Lua):
the same game (lost 10-47, R4, 111 calls); act reply mean 353.2 -> 333.9 tokens, max 1313 -> 1262; full view mean
1176.7 -> 1159.0, max 1621 -> 1562. The game reaches no RACE list, COULD list or two-seat wait, so the larger savings
(J2's RACE list, about 85 KB a game in v31; H17's pair lists, 7.6 KB threats replies; K13(4)'s waits) do not show
in it.

Found by the console run, Lua-caused: with the round-17 Lua the seed-3 game's `move to reach` landing in Hazardous
terrain takes its 3 damage as an answer `alarm`, so the plan stops "the enemy acted against you: M2 took 3 damage"
(the terrain, not the enemy). A control run (round-16 Lua, this Python) keeps the old path. Left for the Lua side:
an own unit's terrain damage is no enemy act.

Amended with their reason (the behaviour changed on purpose): test_console (the promise check accepts that alarm
stop, above), test_core x3, test_r12b, test_r13 (the post-end
WARNING is gone, M13), test_r12 (the two-seat wait line, K13(4)), test_r12c (a cast's slot line stops the plan with
its played line, M1), test_r12e, test_r9 (RACE DEFEATS is its own line, J2), test_two_seats (the plain wait line;
the leak check also fails on a cancelled cast or an unresolved cast's slot line).

Mutations on a copy (scratchpad r17p_mut, `python -B`, no `__pycache__`, one wrong value per fix, test_r17 run): 66
defined, baseline green, 66 red. The first pass had 5 green, each fixed: the swift `if lethal` order and the guard's
lethal flag were shadowed by the guard itself (examples with `if lethal!` and a lethal hit on a carrier added), the
`[revealed]` exclusion by the narrowed cast pattern (a unit-row reveal example added), L10's wording by the first-step
path (a later-step example added), the played-first path by a later row's flush (the example now stops before it).
Two mutations had to be rewritten (their text no longer matched after formatting).

Tests, every module of scripts/agent_bridge/tests one at a time on the finished tree (round-17 Lua and Python),
console modules with AGENT_BRIDGE_CONSOLE=1 (their console-gated tests in r8_core, r12, r12e too): test_core 90,
test_mcp 2, test_r8_core 19, test_r9 14, test_r10 22, test_r11 27, test_r11b 13, test_r12 13, test_r12b 34, test_r12c
50, test_r12d 4, test_r12e 27, test_r13 42, test_r13b 23, test_r14 36, test_r15 43, test_r16 54, test_r17 68,
test_sd 48, test_sd2 15, test_sd3 14, test_security 6, test_console 23, test_two_seats 10: all green. ruff 0.7.0
check and format --check clean.

## Round 17b

Cause: not a round-17 Lua regression. `answer()` (scripts/agent_bridge/bridge.lua, unchanged since round 16) raised every hp loss of an own unit as an alarm once any `[OPP]` line (a pass included) was printed in the answer; round 17's view only changed the seat's path. The console run's stop was the seed-11 game's (not seed-3) free hit pushing M2 into Hazardous: a real enemy act, and its 3 damage was the push's tick, so test_console's amended branch accepts a correct stop (comment corrected, branch kept).
Fix: the damage log judges each damage as it enters (`AB.enemy_caused`: own move or activation-start Hazardous tick, a forced move's tick only with an own spell, an own source unit or spell, an own Death Throes, own Recoil and Decaying are the unit's own side's; Noxious Fumes, Dire and anything unknown stay the enemy's) and keeps the own side's in `AB.self_lost_of`; the alarm says only the enemy's part, a defeat still alarms as before. The view's own unit rows carry `self_lost` (nil when 0) and core.py's two-seat `_acted_against` leaves it out.
Tests: spec/s169_hazard_alarm_spec.lua (12, through a real `answer` request), scripts/agent_bridge/tests/test_r17b.py (4); 13 Lua and 3 Python mutations on a scratchpad copy, all red.


## Round 18 -- the Lua side (reviews 15a-15d: games v37-v40)

`lua/agent_view.lua`, `scripts/play_console/helpers.lua`, `scripts/agent_bridge/bridge.lua`. No engine file changed and
no bot behaviour changed. Every fact comes from a single engine check. Nothing reads the other seat's hand, deck or
choices.

**Where the brief and the reviews misdescribe the code:**
- **"A spell walk is open for this seat (the engine's own state)": the engine keeps no such state.** A walk shows only
  as a pending `action_select_spell_*` prompt of the seat. The steps that lead into it come BEFORE that prompt and are
  other prompts: the menu's `runefold X`, `runefold_pick`, Chaotic Impulse's `play`, a swift window's pick. So the hold
  rests on two engine states:
  - a further prompt of the same seat in the same step;
  - that seat's spell prompt.
  Resolution is the engine's played event, `on_spell_played`.
- **The brief's list of cast starts names several things that cast nothing** (checked in the code):
  - Molech's Augury reveals and draws.
  - Call Spellbound searches for a Spellbound *unit* and deploys it.
  - Necromancy deploys a Fallen unit.
  - Duplicate is a menu cast whose copy is a deploy.
  - Quicken is a timing; it comes through the proactive window.
  - Arcane Mirroring is Mystic Reverberation's `mirror` class: a replay, which fires no `on_spell_played`.
  - Echo of Sarstan is not a replay. It searches for a spell and casts it at once.
  - Spelleater (`action_use_spelleater`) discards a spell for its effect; it is not a cast.
- **review15b R8, "an earlier return in `opp_answer_text` is likely": wrong.** The husk check matched the husk id
  inside the serialised answer value (`{husk_id=husk_2}`), so the husk was never appended. The reader then strips
  every `{...}` group, and the husk vanished with it.
- **The Python contract (agreed by message): the played line comes FIRST.** The game side holds the walk itself, so
  `"... casts X {walk=N played}"` reaches the other seat before its `"... {walk=N}"` step lines.

**The cast starts (every engine door that begins a spell walk), and how each is held.** The source scan in
`spec/s170_round18_view_spec.lua` (`DOORS`) counts these calls per file, outside comments and definitions, and fails
when a door is added or removed:
- `Phases._walk_target_slots`: phases 4, legacies 2, spells 2, spells_swift 3, mystic_reverberation 1.
- `Phases._prompt_spell_target`: phases 5, legacies 2, spells 3, spells_swift 3.
- `Phases._prompt_recall_spell_target`: phases 2.
- `Spells.play_spell`: phases 1, legacies 2, spells 2, spells_swift 2.
- `Events.fire("on_spell_played"`: spells 1, spells_swift 2, skills 1.

| door | engine | the caster's prompts before its first spell prompt | public before the cast |
|---|---|---|---|
| action menu (and a dragged card) | phases.lua `Phases._action_spell` | `action_choose_action` {action = spell} | nothing |
| Runefold Acquisition | `Phases._action_legacy` -> `_prompt_runefold_pick` | menu {action = legacy}, `runefold_pick` | nothing (the discard is public; a cancel leaves it there) |
| Chaotic Impulse | legacies.lua (a deck take raises the target prompt a few frames later) | `chaotic_impulse` "play" | the REVEAL: "reveals X (the top card of its deck)"; on a cancel, the engine's "X was not played -- it stays on top of the deck" |
| reaction swift | spells_swift.lua, the reaction window | `swift_reaction` | nothing (a hidden window) |
| proactive / quiet-point swift (Quicken too) | spells_swift.lua, the proactive window | `proactive_swift_window` | nothing |
| Echo of Sarstan | spells_swift.lua (search, reveal, cast) | `echo_of_sarstan` | the REVEAL: "reveals X (searched from its deck)"; on a cancel, "X was not cast -- it stays in hand" |
| Liastrum Transmuter | legacies.lua (the extra channel) | `liastrum_transmuter` | nothing |
| a spell played from a discard by a skill (Spell Recall) | `Phases._prompt_recall_spell_target` | menu {action = skill}, `action_select_skill_discard_spell` | nothing |
| a cast inside a played cast (Spell Plunder, Rippling Potential) | spells.lua | the outer cast's own walk, played first | the outer cast (played) |
| Mystic Reverberation rewalk (and Arcane Mirroring's mirror) | mystic_reverberation.lua (a replay: no `on_spell_played`) | `mystic_reverberation` | its result line "[Mystic Reverberation] X repeated on Y" |
| a choice inside a played cast's resolution | spells.lua (`_damage_in_caster_order`) | -- | the cast is played: shown |
| a skill's own slot walk (no cast) | `Phases._prompt_skill_slots` (the prompt names the skill) | -- | shown, unmarked |

**How the hold works.** It is the same on both transports:
- the console: helpers.lua `walk_act` / `walk_settle`;
- the mod: the journal's `AV.journal_walk_*`, run around `UI_Decision.resolve`.

The steps:
1. An answer that leaves the same seat with a further prompt of the same step opens a walk. "The same step" means any
   prompt other than the menu, a unit pick, a bid, the mulligan or a deploy prompt.
2. The answer's line is held, with the seat's later answers (the last answer per prompt type).
3. When a spell prompt of the seat is pending, for a spell card (CARD_DB channel or swift; a skill's walk names the
   skill), the walk becomes a CAST walk. From then on:
   - the engine lines of its answers are the seat's alone (refusals, re-prompts, the cancel);
   - so are the lines of the steps that led into it;
   - the public outcome lines stay public: "was not played", "was not cast", "repeated on", "cannot be reverberated",
     and the bridge's [spell] / [swift] / [moved] / [damage] / [prevent] lines.
4. On `on_spell_played` (`AB.spell_cast_line` / `swift_cast_line` call `C.walk_played`; the journal calls
   `AV.journal_walk_played`):
   - the played line ends " {walk=N played}";
   - the held lines follow, each ending " {walk=N}".
5. A cast walk that ends without being played (a cancel, a "No valid targets" abort, a replay) is dropped.
6. A walk that never met a spell prompt is pushed unmarked when it ends.
7. A menu step that ends at once is pushed before its engine lines, as before.

The other seat's slot prompt in a cast (an opponent's choice its card gives it) keeps the walk open. A reader that asks
looks at every walk again (`AB.events`, `AV.journal_events`). `seat_line` and the journal's `render` keep the marker
through the brace strip and the length cut.

| id | status | what |
|---|---|---|
| R1 (SEVERE, ruling 40) | done | the generic hold above; one example per door, each resolved and cancelled (20); the door scan |
| T1 | done | `AB.free_hit_fact(uid, action)`: the engaged enemies' free hits by `Engagement.get_retaliators` (exhausted ones too: rulebook p13, rules_july2026_diff.md row 22), each hit's odds, their joint kill chance and the defeat's price. A skill row whose `APSkills.DEFINITIONS` entry has `provokes_retaliation` (Heal, Curse, Pray, Teleport, Reforge, Necromancy, Call Spellbound, Relocate) gets the fact in its text and a stop `{text, kind = "free_hit"}` when the kill chance is above 0. Moves and charges use the same fact |
| R2 / S1 | done | `AB.exposure_stop`, in `AB.move_stops` (check_move, toward, reach_point, the menu's charge rows; the menu's sample move rows have `no_exposure`): `{text, kind = "exposure"}` when the landing's kill chance is at least 10%, worse than where the unit stands, and the summed mean reaches the hp it arrives with, or the unit is a carrier, the Seeker or a game-ending defeat, or the step spends its last AP. The two parts of the figure (the rest of this round; next round) are judged each on its own (run 5, seed 2: a stand at 5% this round and 99% next hid a landing at 98% this round from a guard that compared the larger of the two): a part stops when it is at least 10% at the landing, more than 5 points above the same part where the unit stands, and the landing is not clearly better (5 points) in the other part, so a move that trades this round's danger for next round's is not stopped. The text names the part ("where it stands now: kill 5% this round") and the mean is that part's. S1: `AB.exposure(uid, x, z, loss)` puts the figures on hp - loss ("hp 5 (8 - 3 as it enters Hazardous)") |
| P3 | done | the end stop needs the summed kill chance at or above `AB.EXPOSURE_STOP_KILL` = 10%; its text says "(together kill N%)". The threshold: under 10% a defeat needs the rarest rolls, and every stop costs a call |
| T2 | done | `AB.multi_attack`: a multi-attack skill whose targets may repeat (Bot.SKILL_MODEL attacks > 1; APSkills multi_target not distinct: Onslaught), legal from where the unit stands with its AP, counts in `AB.attack_plan` (plan `skill`, `n` 3). EXPOSURE, kill plans and DECK END read it ("E3 Onslaught x3"). Sweep (distinct targets) adds nothing on one target |
| R6 | done (a, b, c) | (a) equal halves are one: "this round and their next activations: ..."; (b) a banished card gives no COULD, and one COULD clause names every enemy it could bring in ("E1, E4 COULD with X"); (c) no activation fact for a heal at full health with nothing to offset |
| R3 | done | stakes `protected_hp_after`, `protected_text`: "absorbed: M7 hp 4 -> 1 (3 goes past M2's 1 hp): M7 survives; declined: M7 4 -> 0 DEFEATED (the enemy +6)"; also in `attacks_note` |
| R8 / H13(1) / P11 | done | cause above; judged on the words without the `{...}` groups |
| R12 | done | toward / reach_point `via` {x, z}: the first bend of the engine's own route (`AB.route_via`) |
| P6 | done | an order is immaterial also when every heal's unit (the option's, else the prompt's `unit_id`) is at its maximum and one other trigger remains |
| T5 | done (Python half) | the caster's own "No valid targets for X" line stays in the caster's events (a dropped cast walk keeps its lines private to the caster) |
| T4 | not done | cause not found. Brutal Outburst's buff is unit-bound (`on_compute_stat`, payload.unit_id = the damaged unit), so the profile cannot credit it to the attacker by that path. Needs the v40 n= boards |
| P1, P2, R5 / M10, R7, R9, T3 / P4, T6, T7, T8, J14, S2, S3, S7, S12 | not done | out of time this round (item 1 took the enumeration); listed for the next one |
| T9, T10, R4, R10, R11, M17(6) | Python's | -- |

**Fields for core.py:**
- event strings ending " {walk=N}" or " {walk=N played}";
- `walks_open` (the asking seat's own open cast walks; bridge replies and `view`, absent when empty);
- row and reply `stops` entries `{text, kind}` with kind "free_hit" or "exposure" (still a plain text for the older
  stops);
- toward / reach_point `via` {x, z};
- stakes `protected_hp_after`, `protected_text`;
- `AB.stop_texts(list)`, for Lua readers.

**Size.** A typical action view on a 4 v 4 board (scratchpad `measure_spec.lua`, this tree against
`scripts/cache/bridge_snap_r17`): view JSON 6188 -> 5697 characters, EXPOSURE texts 1273 -> 782.

**Rules questions.** Card text is silent on each; the standing behaviour is kept:
- Whether the destination a provoking skill names is public before its retaliation resolves (review15d rules list 2).
  The hold is for casts; the skill's walk is pushed when it ends, after the free hit.
- Echo of Sarstan's cancelled cast: the engine keeps the card in hand and says so publicly. The text says "reveal it";
  where it then goes is treated as public.

**Tests.** `spec/s170_round18_view_spec.lua` (38).

Amended, each with its reason in a comment:
- s168 M1 (journal) and M1 K7 (console): the hold is keyed on the engine's state after each answer and played by the
  played event;
- s164 D7: reach alone no longer stops;
- s159 N18 and agent_bridge_view: a stop may be `{text, kind}`;
- s167 F12 and agent_bridge_view: a banished card gives no COULD.

Each listed spec alone, plain and `--shuffle`: all green (see the report for the counts). stylua and luacheck 0 / 0.

**Mutations** (scratchpad `r18v_mut`, a full copy, one wrong value each): 49 defined, baseline green, 48 red.
- Each of the ten doors was mutated separately, its lead prompt let through unheld: red.
- The one green is equivalent: Onslaught counted outside melee contact. `AB.multi_attack` already needs the attack
  check from where the unit stands, so only a no-move plan can pass.
- Not covered: the COULD grouping (R6(b)'s second half).

## Round 18b

`lua/agent_view.lua` only (helpers.lua and bridge.lua needed no change). No engine file, no bot behaviour changed.
Public facts only: the seen piles and casts, a card publicly known in hand (AB.known_top), the printed standard list
(ruling 24; `AB.standard_deck` is nil for a custom deck and in the mod).

**Where the brief and the reviews misdescribe the code (reproduced on the v37 boards by replaying the trail's
command files in the snapshot's console):**
- **P1 "(-14.132, 10.076) was legal": false.** The deploy door (`Bridge.place_unit` -> `Bridge.validate_placement`
  with the Kinship's real 1.182" base) refuses it: "standee base not fully inside deployment zone". The bot lists it
  because its fallback (`Bot._zone_fine_points`) checks with `ANCHOR_PLACED_RADIUS` 1.0. A 0.1" grid over the whole
  zone finds NO legal point for that unit at n=40; "none of the points ... passes" was true. Engine / bot side, not
  changed (listed for the owner).
- **P2 "E5 one move from husk_1": false.** Only 3 standing points in claim range are free (Starcast Halls covers the
  rest) and `Movement.validate_move` refuses each: "path blocked by Thrice Murdered -- no path within 6"". "enemy -"
  was right.
- **S7**: the engine's Ark's Vision never re-places a card (legacies.lua: "this effect does not re-place the cards it
  looked at"); a card Rewrite Destiny put on the bottom stays there, though the card text says "place it on top".
  Rules question below.
- **T6's ASKED line and R9's alarm** were already done on the Python side in round 18.

| id | status | what |
|---|---|---|
| S3 | done | kill-plan steps: `AB.kill_step_exposure`: "exposed there to: <reach> (rest of this round: N attacks, kill X%; their next activations there: <by> = M attacks, kill Y%)"; "none this round" when only the next part reaches; plan rows `exposure` (the brief) |
| T8 | partly | carrier / Seeker steps: "; its defeat: the enemy +W, you -10"; a route that crosses Hazardous but lands outside: "it crosses Hazardous terrain on the way: N as it enters". Not done: "without the carrier steps: kill N%" (needs a second plan search) |
| S2 | done | EXPOSURE part: "with Liastrum Stride (seen played): E1 melee x2 after its move, together kill N%": `AB.exposure_conds` (public_extenders kind move, from "seen played", not all copies gone, payable), `AB.moved_plan` (AB.toward, then AB.attack_plan from there). Only when the part has attacks already (an enemy brought in from out of reach stays a COULD line) |
| P4 / T3 (a) | done | view `opp.standard_list` (once a seat, again when it changes): "enemy standard list: N cancels / preventions (2x Ward of Valcaris, ...), M seen played": effects `counter_spell`, `prevent_damage`. Reversion, Resonant Guard and other per-card effects cannot be classed from the definitions: left out |
| P4 (b) | done | trait on an own carrier, sole denier or claimer, once a round per unit: "the enemy's standard list holds (not all seen played): Telekinesis (moves a unit), Unmake (10 damage, any unit)": `AB.list_threats` (a numeric damage or a slot prompt's "N damage", after the unit's reductions, at least its hp; or a unit slot then a position slot). Per-card movers (Amblis Transposition ...) are not decidable: left out |
| T3 (c) | done | EXPOSURE part: "+ Ravenous Swarm (known in its hand: revealed by Chaotic Impulse in R6; 4 dmg to it): together kill N%" |
| P1 | done (Lua) | `check_place` refusal: `nearest` {x, z} (`AB.nearest_place`, 0.25" rings to 8", the same check) and the words; listing: a 0.25" fan over the zone with the real base (`AB.zone_points`) when nothing else is listed; the unlisted note names the base and an engine-listed point the door refuses |
| P2 | done | `AB.husk_reach` retries at the rest of claim range (0.95") when the 0.6" ring has no path; `no_route`; HUSKS: "in distance but no legal path to claim range this round (...): E5 2.8"" |
| S12 | done | a prompt with `pending_damage` (Knockback): stakes `damage` net (`AB.pending_net`), `pending` raw, the steps in the note |
| S7 | done | Ark's Vision info: a looked-at non-spell no longer at its place "is not put on top" |
| T6 | done | `action_select_skill_position` info: any legal point accepted; T1's free-hit fact |
| R7 | done | the [prevent] line after a full prevention: "; Divine Retribution not offered: M2 cannot attack E2 now (reason)" (`AB.retribution_tail`) |
| R9 / L14 | done (Lua half) | race side `defeats_need`: the need the defeat entries were judged against (for the header) |
| J14 | partly | kill plan's Writhing Pain row: "cast first in M4's activation (step 1): cumulative kill N%". Not in SPELLS IN HAND sums |
| R5 / M10 | done | SPELLS IN HAND: no "race need (1)" for a side already ahead at the shared short Refresh; Empower Spell of the active caster counted |
| Runefold menu (two-seat game) | done | the other seat's line for a Runefold menu answer: "runefold (a spell from its discard)" |
| T4 | not done | not reproduced (time) |

**Fields for core.py:** `opp.standard_list`; check_place `nearest` {x, z}; kill-plan rows `exposure`; exposure parts
`conds` [{card, why, kill, unit?}] and `cond_text`, exposure `cost`; race side `defeats_need`; husk_reach `no_route`;
stakes `pending`.

**Rules questions** (text silent or against the engine; standing behaviour kept):
- Ark's Vision "Otherwise, place it on top of your deck": the engine leaves a card moved since it was looked at where
  it is.
- P1: the bot lists a fallback deploy point checked with a 1.0" base; the delivery refuses it for a larger base.

**Tests.** `spec/s171_round18b_view_spec.lua` (16). No older spec amended. Mutations (scratchpad `r18b_mut`, a full copy, one wrong value each): 26 defined, baseline green, 26 red.

## Round 18 -- the Python side (reviews 15a-15d: games v37-v40)

core.py, session.py, cli.py, the handbook, the tests (`scripts/agent_bridge/tests/test_r18.py`, 53; test_two_seats
extended). Facts only; every new Lua field is read defensively (the old behaviour stands without it). Nothing a
seat reads names the other seat's hand, deck, face-down choices or a cast that has not resolved.

**Said loudly, the brief / reviews vs the code.**
- R1 had a third Python cause beyond the two the brief names (`CAST_PART` matching only "cast"; the `[revealed]`
  pass-through, which `test_r17`'s `test_a_revealed_cast_is_not_held` PINNED as public): the round-17 fallback
  flushed a held walk as PUBLIC when a later public step of the same row came ("that cast ended without a line of
  its own"), so a never-played walk could surface. It now drops it, and a new walk of the same seat drops an older
  unplayed one for good (else a later real cast of the same card flushed the stale steps).
- R2 / T1: Python already stopped on a Lua `stops` on any row or check reply (`_match`, `_stops`); the missing part
  was the flag (Lua). Python's part is the owner's "one stop per unit per round for the same reason" and the
  `end!` wording. P3: Python makes no end stop of its own; nothing to remove.
- R11: `wait` already returned at once for a decision already shown ("is the one your last reply showed"); the cost
  was the call itself, so the two-seat act reply now says the next decision needs no wait.
- S4 confirmed: `test_r17`'s K12 fixture used labels no engine prompt prints; re-recorded from the v39 trail.
- Found by the new two-seat casting game (Lua-caused, mitigated in Python): the other seat's Runefold MENU step named
  a card its pick then did not play ("runefold Twin Flames", then Liastrum Stride cast). Every [OPP] runefold menu
  step now reads "runefold (from its discard)"; the pick names the card. The game's other flag was the test's own:
  a card Molech's Augury revealed (public, ruling 39) and the opponent then held; the hand-name check now counts a
  card named by a public reveal line as public for that seat.
- The brief's "`end!` hint when the stopped step is the plan's first": the end stop's tail said "end the step with
  '!' to do it anyway" for an `end`; it now says "'end!' ends it anyway".

| id | status | what |
|---|---|---|
| R1 / ruling 40 (SEVERE) | done (Python half) | `_seat_lines`: (1) the Lua mark rules first: a part or line marked ` {walk=N}` passes only once ` {walk=N played}` was seen (this reply or earlier), else it is held and never shown unless N plays; every mark stripped; no wording passes a marked line. (2) No mark (an older Lua): `WALK_START` holds every verb that starts a cast (`cast X`, `runefold X`, the Runefold pick "plays from its discard X", Chaotic Impulse's "play (revealed: X)"), a `[revealed]` part while a walk is held joins that walk, a new walk or a later public step drops an unplayed one. (3) Chaotic Impulse's reveal stays public as the reveal alone ("[OPP] chaotic_impulse -> reveals X (the top card of its deck)", Lua's own line when it sends it) |
| R1 tests | done | test_r18 (Fake, fast): menu cast, swift slot, Runefold cast, Runefold pick alone, Chaotic Impulse play, refused target, each cancelled and (where it applies) resolved, marked and unmarked, a two-seat wait; one `leaks()` rule: any line naming a never-played cast's card, other than the card-text reveal and the engine's "was not played", fails. test_two_seats: every reply fails on a printed mark or on an [OPP] cast step of ANY verb before its played line; new class `TestHiddenCasts` (Polinore vs In'Gor, seed 4) with a pilot that starts every cast it can (menu, `runefold`, Chaotic Impulse's play, swifts) and cancels every other one at its first slot prompt |
| R2 / T1 | done (Python half) | Lua `stops` ({text, kind} or a text) on moves / toward / reach_point / charge / skill / end rows stop before sending, as before; a danger stop (`kind` exposure / free_hit / provoke / lethal_hit, or by its words) is made once per unit per round per kind, later sent with "(...: stopped once this round already, so sent)"; '!' records nothing. The Lua `end_stop` likewise once per unit per round (S11, P7) |
| P3 | done (nothing to do) | no Python end stop exists without the Lua flag |
| R4 | done | the reply that passes the turn ends "STATUS: the turn passed (the opponent decides now): NEXT call wait_for_turn (CLI: wait); an act before it is refused"; a second act: "Nothing was sent: your last reply passed the turn and the opponent decides now. Call wait_for_turn (CLI: wait), then send this plan." |
| R11 | done | two seats: a plan that ends at this seat's own decision says "plan done; DECISION #N below is yours now: act on it (no wait needed)"; a two-seat wait blocks up to 100 s (`TWO_SEAT_WAIT`; the CLI's `wait` default 100, its HTTP call allows 120 s; a single seat keeps 50) |
| R3 | rendered | AT STAKE "; if absorbed: M7 hp 4 -> 1 (survives)" from the Lua `stakes.protected_hp_after` (or `protected_text`) |
| T5 | done | the caster's "No valid targets for X" line adds "(the cast of X was refused: no valid target for it; X stays in your hand and nothing was spent)"; a reaction answered while the seat's own cast still asks prints "the cast goes on (its next choice is below)" instead of an hp result |
| P1 | done (Python half) | a `done` at deploy_place while "place X@" rows are still listed stops once a round per unit set: "'done' now leaves X unplaced: it goes back to your hand and its echo is refunded" (`done!` sends); a refused typed point already prints the Lua `nearest` |
| R10(1) | done | no "NO CLOSER" on a `move to reach` point |
| R12 | rendered | the Lua toward `via` {x, z, text} as "the way runs via (2.2,-2.4) (east of ...)" in a detour stop; R6(d): no second "would land at" when the Lua stop names the landing |
| first-strike AT STAKE twice | done | once per bid prompt, a `state full` of the same prompt included ("AT STAKE (initiative): as shown for this prompt") |
| T6 | done (Python half) | ASKED for action_select_skill_position: "a listed point, or any point 'at X,Z'"; the free-hit fact on the row is Lua's (T1) |
| T9 | done | a `move toward` whose route own units CLOSE ("close the way ...: move M2 first") stops before sending, unless it ends within one move of the goal |
| T10 | done | no RACE FACTS once the game is over |
| T11(b) | done | "highest X (8, R5), last X (8, R5)" -> "highest and last: X (8, R5)" |
| R9 / P15 | done | the alarm's after-claims clause counts the enemy's claims now too, and the shared-short alarm carries it as a net need ("(+21 after the claims now: you 10, the enemy 30)") |
| S13(e) | done | no `!!! DECK` alarm once the enemy is at 40+ (the 40+ line is the fact) |
| S4 | done | the trigger-order label's "resolve next: " prefix and " — unit [code]" tail go before the order key is matched |
| S5 | done | `reach`: "; no charge: <reason>" |
| S8 | done | labels matched with brackets and inch marks left out on both sides |
| R6 / S13(a)(b) / T11(a) / P12 | done | (scrub, every reply) identical EXPOSURE halves said once ("each of this round and their next activations there: ..." since S273); per-enemy COULD clauses with one card grouped ("E7/E6/E1 COULD with Adrenaline Rush (seen played: discard)"; the slash keeps a plain attacker apart); COULDs whose only seen copy was banished unplayed dropped from an "exposed there to" list while it keeps another entry; R6(c) zero activation effects ("Regeneration +3 (hp 17 -> 17)") left out |
| P4 | done (Python half) | the first view of the game names `deck enemy` once; the list facts on rows are Lua's |
| handbook (item 6) | done | exhausted units retaliate and take free hits (rulebook p13), a melee attack never provokes, Teleport / Heal / Pray provoke, a graze is not a hit; a channel by one unit can grant another an action and an exhausted unit acts on a grant; an initiative tie goes to the challenger (the holder loses initiative and its card); `deck enemy` is public and what it is for; no unit activates while another is active; danger stops once per unit per round; waits and the turn-passed line; the denier line names Telekinesis and Unmake |
| round 18b fields | rendered | `opp.standard_list` kept by `Core._view` from ANY view read (a helper or an order's view cannot swallow it) and printed as its own line when it changes; race side `defeats_need` heads the RACE DEFEATS list ("worth N+"); stakes `pending` as "damage 8 (9 before its reductions)" (S12); check_place `nearest` as before ("'place X,Z' is the nearest point that fits"); the Lua "runefold (a spell from its discard)" kept as is (the fallback rewrites only a menu step that names a card); exposure `cond_text` / `cost`, kill-plan `exposure`, husk `no_route` and the list traits arrive inside the Lua texts and are printed as sent; R3's `protected_text` is said once when the Lua side also puts it in `attacks_note` |
| Lua's | - | R5, R7, R8 (the relic-claim husk: the Lua text, agent_view.lua opp_answer_text), R10(2), S1-S3, S6's label, S7, S9, S10, S12, T2-T4, T7, T8, P2, P4's list facts, P5, P6, P14, R12's `via`, R3's field, the walk marks |
| not done | - | T6's second half (the event that removed a unit shown in the same reply: it comes from the opponent's public window, which the next reply carries) |

**Lua fields read this round** (sent early): event strings ending " {walk=N}" / " {walk=N played}" (`walks_open` is
not read: it lists only the requesting seat's own walks); `stops` entries {text, kind}; `stakes.protected_hp_after`,
`stakes.protected_text`, `stakes.pending`; toward / reach_point `via` {x, z, text}; check_place `nearest` (as before);
`opp.standard_list`; race side `defeats_need`.

Handbook 36282 -> 36271 bytes (new: retaliation and provoking skills, exhausted units, melee never provokes, a graze
is not a hit, grants to exhausted units, the initiative tie, `deck enemy` as public, one active unit, danger stops,
the turn-passed and two-seat wait lines, Telekinesis / Unmake on the denier line; cut: the play-lesson charge advice,
three scoreless-middle push-plan advice bullets, a few words). DECKS.md and decks.py unchanged.

Selftest (seed 3, one game at a time, both on scratchpad copies of the frozen round-17 tree; after: this round's
Python dropped in, the same Lua): the same game (lost 10-47, R4, 111 calls); act reply mean 358.6 -> 359.6 tokens
(the reply as sent; +1: the after-claims clause re-prints the alarm when it changes, the one-time `deck enemy` line),
max 1409 -> 1404; full view mean 1215.7 -> 1226.7 (the one `deck enemy` line), max 1732 -> 1732. The selftest is one
seat against the bot: it reaches no two-seat wait, no COULD list and few EXPOSURE halves.

Recorded trails recomputed offline through this round's scrub (only the scrub-level changes; waits, stops and the
first-strike cut cannot be replayed): v39 player1 (the longest, 374 replies) 475,055 -> 466,718 characters; its top
line types: OPTIONS 33,794 -> 32,525, EXPOSURE 30,361 -> 25,450, INFO 25,921 (unchanged), ASKED 21,034 (unchanged),
ENEMIES 19,039 (unchanged); "exposed there to" lines 11,986 -> 10,153. v39 player2 471,903 -> 460,831 (EXPOSURE
21,821 -> 18,341; "exposed there to" 20,863 -> 13,683). v38 player1 283,017 -> 273,282 (EXPOSURE 28,748 -> 26,368;
"exposed there to" 14,319 -> 8,741). Calls the trails show this round removes: v38 p1 7 + p2 5 second acts (R4: now one
refusal naming the call, the pilot still pays the call), v39 p1 16 / p2 10 "unchanged" waits (R11), and in v39 18
"waiting (again)" replies, which a 100 s wait about halves (not measurable offline).

Amended with their reason (the behaviour changed on purpose): test_r17 `test_a_revealed_cast_is_not_held` (a
`[revealed]` tag no longer passes a cast step, ruling 40) and its K12 fixture (real engine labels, S4); test_two_seats
(the cast-walk check, the casting class, the public-reveal names); test_console (the retaliation option may read
"free hit": the game now reaches it).

Mutations on a copy (scratchpad r18p_mut, `python -B`, no `__pycache__`, one wrong value per fix, test_r18 run): 54
defined, baseline green, 53 red, 1 green and equivalent: the final mark strip in `_seat_lines` (every part is
stripped by `mark()` before it is kept, so the final pass is a safety net only). The first pass had 5 green, each
fixed by an example: a non-[OPP] marked line, the Runefold pick alone (shadowed by the `[revealed]` join), a new walk
dropping the stale one (a later real cast of the same card), the Lua `end_stop` once a round, and one mutation whose
text had changed.

Tests, every module of scripts/agent_bridge/tests one at a time on the finished tree (round-18 / 18b Lua and this
Python), with AGENT_BRIDGE_CONSOLE=1: test_core 90, test_mcp 2, test_r8_core 19, test_r9 14, test_r10 22, test_r11 27, test_r11b 13, test_r12 13, test_r12b 34, test_r12c 50, test_r12d 4, test_r12e 27, test_r13 42, test_r13b 23, test_r14 36, test_r15 43, test_r16 54, test_r17 68, test_r17b 4, test_r18 53, test_sd 48, test_sd2 15, test_sd3 14, test_security 6, test_console 23 (rerun after its amendment), test_two_seats 19 (1 skipped by design: the casting check in the non-casting class): all green. ruff 0.7.0 check and format --check clean.

## Round 18c

A targeted pass on the severe faults of reviews 16b, 16c and 16d (games v42, v43, v44), plus X3 and V2. Files:
`lua/agent_view.lua`, `scripts/play_console/helpers.lua`, `scripts/agent_bridge/core.py`, `HANDBOOK.md`; item 8
(review16a U1, the one engine fix allowed): `lua/movement.lua`, `lua/bot.lua` (docs/progress/phase_4j.md, "S172").
Tests `spec/s172_round18c_spec.lua` (23), `spec/s172b_frenzied_flank_spec.lua` (6),
`scripts/agent_bridge/tests/test_r18c.py` (10); amended: test_core (the orders listing's words), s59 C8 (Frenzied's
"able" now reads every door-accepted landing). bridge.lua needed nothing (it reads helpers' walks).

| id | cause | fix |
|---|---|---|
| X1 (SEVERE) | core.py `Orders.apply` passed every `proactive_swift_window` with no order before any guard | Lua `quiet_guard` on the window (`AB.quiet_guard`: {units, act, carrier_seeker, text}): the seat's Seeker, relic carriers, units whose defeat takes the enemy to 40, sole deniers that the unit activating (the seat's own activation: any enemy still to act) can attack (AB.attack_plan) with that attacker's kill chance at least AB.EXPOSURE_STOP_KILL (10%). core.py wakes the seat on it ("QUIET POINT: ..."), once per (round, activating unit, cards, units). `swift X never` / `decline swifts` still pass it, except the carrier / Seeker guard (ORDER HELD; '!' passes) |
| X2 (SEVERE, ruling 40) | the console and the journal made a walk a cast walk only at an `action_select_spell_*` prompt; Spell Recall's picker is `action_select_skill_discard_spell`; the journal also noted a menu verb ("uses Spell Recall") at once | `CAST_PICKERS` (helpers.lua, `AV.CAST_PICKERS`): a walk whose seat has `action_select_skill_discard_spell` or `runefold_pick` pending is a cast walk at once; the journal's verb line goes through the walk. Python fallback: `WALK_START` takes `skill Spell Recall`, a picker answer joins the held walk |
| X3 / item 7 | the picker rows were the bot's list (its plan, else cancel) | rows from the engine's list in the callback's answer shape: Spell Recall `valid_spells` from either discard ("recall X (from your / the enemy's discard; rank; its targets are asked next)", {choice, from_player}); the same cause also on Necromancy `valid_cards`, Spelleater `valid_spells`, Liastrum Transmuter `playable`; the ONLY line's keys include those lists |
| W1 (SEVERE) | `AB.absorb_suffered` applied the Protection formula to every absorb | `AB.absorb_result` per source, as each engine path does it: Protection (templates.lua) as before; Martyr's Vexillum (legacies.lua) min(damage, hp), no reduction, the rest damage - absorbed. AT STAKE: "hp 1 -> 0 (DEFEATED: the enemy +W, you -10)" and "(Martyr's Vexillum: no reductions apply)"; the protected unit's figure and the public "absorbs N" line from the same result |
| V1 (SEVERE, hand leak) | `concurrent_trigger_order` is public, but Soul Tethering (hand-gated) arms only with a basic Fallen unit in hand | `AB.order_hidden`: a trigger whose `source_id` names a prompt classed gated / hidden (AB.HAND_GATED, AB.CHOICE_CLASS) makes the order lineless for the other seat (console: "(no line)", dropped by seat_line; journal: no line) |
| U1 (SEVERE, engine) | `Movement.can_charge_any` (movement.lua:2948) tried the straight-in landing only; the door and the bridge's charge rows accept other on-trajectory landings | one predicate, `Movement.charge_door_landing_any` (the straight-in landing, else a ring point the landing predicate and the door accept): Frenzied's compulsion, a compelled bot's charges and `AB.charge_landing` read it |
| V2 | `AB.kill_plan` ran inside the view build with the attack-plan memo set, so a later step was never blocked by an earlier one | reproduced (spec); `AB.kill_plan` runs with the memo off and puts it back. Not done: DECK END's tenth-rounded figure (review16b's second cause) |

**Cast doors whose card is chosen at a prompt that is not `action_select_spell_*`:** `action_select_skill_discard_spell`
(Spell Recall), `runefold_pick` (Runefold Acquisition), `chaotic_impulse`, `echo_of_sarstan`, `liastrum_transmuter`,
`swift_reaction`, `proactive_swift_window`, `mystic_reverberation` (a replay). Only the first two follow a menu answer
of the same seat; the others are the first prompt of their step (their answer opens the walk, as round 18), and the
two windows and Liastrum Transmuter are hand-gated anyway. Not made cast pickers: the two swift windows (an absorb
answered just before one would be dropped with it: review16c W7's shape).

**The PUBLIC sweep (V1's shape).** Each public CHOICE_CLASS entry was checked for what arms it. Only the hand size
or public board facts arm the others (Relentless Surge and Andravon's Protection need a card in hand: the hand size is
public). One more found, engine-side and NOT fixable in the bridge: `concurrent_trigger_side` is raised to the
initiative seat when both sides have triggers and lists the other side's (count, labels in the context): a lone Soul
Tethering of the other seat makes the prompt exist. Listed for the owner.

**Wake-ups (X1).** Selftest (seed 3, one game each, the frozen round-18 tree vs this tree): 113 -> 113 (the seat is
never offered a quiet point). v44 replayed (its command files, the recorded bridge, this module beside it): 17 quiet
points, 1 now wakes: n=161 (Griza 2 hp, kill 100%). Without the 10% floor it was 5.

**Hidden information.** The quiet_guard is in the seat's own view only. The other seat's waiting reply is the same
words for every opponent decision; the time a woken pilot takes is the timing limit round 13 U1 already lists.

**Rules question for the owner (W1; the engine not changed).** Martyr's Vexillum: "This unit may absorb damage that
would be dealt to an ally within 3 inches. Damage exceeding this unit's health is dealt to the original target." FAQ
July 2026 p34, PROTECTION + RESISTANCE: "If a unit with Protection also has Resistance, does it reduce the damage it
absorbs? A: Yes." and "If a unit with Protection absorbs damage from a unit with Resistance, does it absorb the
already reduced damage? A: No." The engine's Protection path follows both; its Vexillum path follows neither (the
bearer's Resistance does not reduce, and it absorbs the target's already-reduced figure).

Tests: each listed spec alone, plain and --shuffle, green (s172b 6, the 45 Frenzied / charge / bot specs 4640 cases a
pass; s172 23, s171 16, s170 38, s169 12, s168 30, s167 21, s164
24, s162 20, s161 29, s159 24, s157 16, s154 23, s45 16, agent_bridge_view 88); stylua, luacheck 0 / 0. Python:
test_r18c 10, test_r18 53, test_r17 68, test_core 90 (one assertion amended: the listing's new words), test_r12c 50;
ruff 0.7.0 clean. Last, with AGENT_BRIDGE_CONSOLE=1 on the final tree: test_two_seats 19 (1 skipped by design), test_console 23, test_r9 14, test_r12 13. Mutations (scratchpad `r18c_mut`, a full copy, one wrong value each): 38 defined, baseline green,
37 red; the green one is shadowed: dropping the door's verdict in charge_door_landing_any (the landing predicate
already refuses every point the fixtures try). Selftest after item 8: the same game (114 calls, 10-47).

## Mod-link fixes (LD2) and the mod-link probe

S173. The defects of live drive 2 (docs/progress/phase_4f.md section 9). Until now no test ran the mod's own link Lua
over HTTP: test_sd*.py fake the mod in Python. The probe below does.

### The mod-link probe

- `scripts/agent_bridge/modlink_host.lua`: the headless engine (scripts/bot_match/game.lua) with the mod's own
  lua/agent_view.lua and lua/agent_link.lua, loaded as the TTS build loads them. Blue is a remote seat fed by
  AgentLink's sink, as in TTS. One JSON request per stdin line, one reply line.
- `scripts/agent_bridge/modlink_probe.py`: `ModLinkProbe` starts the bridge (`Session.start_mod_game`, a free
  port), the host, and a driver thread that sends each WebRequest over real HTTP to the ModServer and hands the reply
  back. `Pilot` plays by prompt type: typed terrain and husk points, the bid by name, typed deploy points, 'place near
  M1', a listed reinforcement point by its code, 'move X,Z', 'move toward husk_N', bare numbers, 'end!'.
- `scripts/agent_bridge/tests/test_modlink_probe.py` (AGENT_BRIDGE_CONSOLE=1, about 7 minutes): seed 3, three rounds.
  Pairing, both terrain-order rolls in the events, every command class carried out, none of the live refusals,
  typed deploy points landing with a pool standee, the bid winner asked, a reconnect (the link half of a reload,
  `Bot.after_load(Bot.save_fields(), true)`; `pair`; the new code typed; the waiting decision re-sent and answered).
  Then the same pilot on the console: every class it carries out there is carried out through the link too.
- Stubbed, and only this: `WebRequest.custom` (relayed by the probe); `Bot.setup_vs_bot` while pairing (the menu
  chain cannot run headless; `Game.play_one` starts the game, and the link pairs before `Phases.start_game`, as the
  player pairs before START GAME); the link's timers (they park in the mock, the probe fires them once per second).
  Not covered: a reload of the whole State (only the link half), TTS's physical carries and their timing, a human
  seat.

### The defects

| Item | Reproduced | Cause | Fix | Test |
|---|---|---|---|---|
| LD2-1 | yes, by the probe: typed terrain / husk points ("this step takes an option code"), 'place <unit> X,Z' and 'place near M1' ("this prompt moves a piece"), 'move toward' at a menu with a cast row | lua/bot.lua `RM.answer_raw`: a value at a decision-free step is refused; deploy_place is code-only (`Bot.REMOTE_CODE_ONLY`); a cast row's card capture (`before`) makes the action menu code-only, and the 'move X,Z' form row is listed only when the bot lists no move | `Bot.remote_values` (installed by `AV.install`, dropped by the switch to Normal): `AV.values` turns a free placement point into `AB.placement_answer` (the engine's check, the bot's carry), a deploy point into `AB.place_ok` then `AV.place_deliver` (the standee carried to that point), a move or shift with a point into a plain value. A refusal is the engine check's reason. `yaw` passes `Bot.remote_check_value` beside a point only (adapter.py's rule) | probe; s173 V1-V5 |
| LD2-2 | no (headless the standee's base is the card's); found by reading | the listing checked points with `Bridge.modelless_place_radius` (the card object's base) while the mod's door places a pool standee and measures its own base; rings were added only while fewer than four points were listed | `AB.place_radii`: in the mod the bases of that card's standees on the table. `AV.place_deliver` checks the claimed standee at the point before the engine sees it; a refusal comes back on the same decision with its reason (`Bot.remote_delivery_refused`), the standee goes back. From round 2 up to `AB.RING_LIST` (3) ring points are listed per staged unit | s173 R1-R3 |
| LD2-3 | from the live trail (round 1: twenty typed points for two units no point took) | the prompt said "a free 'place X,Z' is judged by the engine", which invited probing | `AB.find_place` (the zone fan, then rings at rim gaps 0.1" to 0.9", each the door's own check) is listed when it finds a point; when it finds none, the prompt says "NO POINT for X: the deploy check refuses every point of ..." and a typed point for X says "no point takes X now: ..." (check_place `no_point`) | s173 N1 |
| LD2-4 | not reproduced | not found by reading lua/agent_link.lua. The panel opens from `_token_refused` (that text), `after_load`, the toggle and the menu; `_on_paired` always closes it | none | none |
| LD2-5 | the "unchanged" bid: no (headless the bid card's carry always lands); bare numbers: not a link defect; zone / initiative: asked | core.py `_match_step` refuses a bare number as a LATER step of a plan for a prompt not yet shown, on both transports; at a shown prompt it is accepted (live rows 46 and 81) | none | probe (setup_bid_choice asked; bare numbers) |
| LD2-6 | from the trail: game 1 only (Red a human); game 2 had both rolls | a human's d20 resolves through its die waiter (ui.lua `_show_setup_bid_tiebreak_roll`: `Combat.await_player_roll` -> `State.resolve_decision`), never `UI_Decision.resolve`, which the journal watches | `AV.journal_ensure` wraps `Combat.await_player_roll`: a roll-off's d20 answered by a waiter is noted too; one line per decision | s173 D1, D2 |
| LD2-7 | left (needs TTS) | | | |

Tests: s173 11; the agent-view and remote-seat specs (s152, s154, s156-s159, s161-s168, s170-s173, s45, s63,
agent_bridge_view) 649 green before the D2 example was added; luacheck 0 / 0; ruff clean. test_modlink_probe 9 (395 s).
Mutations (scratchpad `modlink_mut`, a full copy, baseline green): 15, each one wrong value, all red; and the probe
with no value provider fails 3 of its 8. Python, on the final tree: test_sd / sd2 / sd3 77; with AGENT_BRIDGE_CONSOLE=1 test_console 23 (1 skipped), test_two_seats 19 (1 skipped), test_r9 14, test_r12 13.

Open: LD2-4 (needs TTS), the "unchanged" first bid of LD2-5 (needs TTS: a bid card's carry that ended without its confirm would read so), LD2-7.

## Regression probes

Two fast probes (about 2 s together, no console, no lua process) so a later change cannot silently break or bloat what
a seat reads. Tool: `scripts/agent_bridge/record_fixtures.py`; tests: `tests/test_recorded_prompts.py` (A),
`tests/test_reply_budget.py` (B); data: `tests/fixtures/` (`recorded_prompts.json.xz` 126 KB, `recorded_golden.json.xz`
93 KB, `reply_budget.json` 8 KB).

- **Where the payloads come from.** The agent trails hold only the rendered replies (`t`, `kind`, `args`, `reply`,
  `seat`, `orders`), never the payload the renderer consumed. The two-seat console games do: every request the bridge
  sent is `<game>/req/<n>.json` and the game side's JSON reply `<game>/out/<n>.txt`. `extract` pairs each seat's
  decision (a `decision` reply, or the `next` of an `answer` reply with that reply's events) with the first `view`
  the seat read after it, once per decision id; a decision answered with no view read (a routine one, a plan's inner
  step) gets the seat's last view. From v41-v44: 241 fixtures, every one of the 63 decision types those games raised
  (2 examples a type, the largest payload and the one adding the most payload shapes, then any step adding a shape
  no kept one has), each with the seat's step before it; plus two whole-seat sequences (v44 player1, v43 player2: the
  decisions the recorded core rendered). live02 is a mod game: it recorded the trail only, so its types are read from
  the reply headers; `relentless_surge` occurs only there and has no fixture. `extract` needs scripts/cache (untracked);
  the tests never read it.
- **The replay.** `TapeAdapter` serves one decision and its view; an answer is taken (the game then "goes on":
  waiting), a query reads as a busy game. Each fixture renders `full` (a fresh Core, two_seat, the fixture's seat) and
  `update` (the step before rendered first); a sequence renders every step through one Core.
- **A: invariants** (listed in the test's docstring): no exception; the decision header; every offered code in
  OPTIONS once and none invented (fold rule: core.DEAD_LABELS rows); an option's AP, echo price and point as the payload
  has them; the seat in the head line and the prompt in ASKED; a full view's unit hp, mastery, echo, deck, the
  enemy's hand size and deck, and AT STAKE's unit, hp, worth and damage; no hidden information (the opponent's hand at
  that moment, from its own recorded view, less any name this seat's payload holds; the bot's `planned E2` marker; an
  opponent's answer to a HAND_GATED prompt; a line private to the other seat; the seat's own private line IS relayed);
  no block line twice in one reply; no Lua table address. Plus the golden text of every fixture and sequence reply,
  failing with a unified diff. The Lua side drops the hidden lines first (no recorded payload holds one), so three
  planted copies of a real payload carry them for the core's own filters; the planted gated answer is a decline, not
  a cast, because `_seat_lines`' cast hold would hide a cast line and shadow the filter under test.
- **B: budgets.** Per decision type (`type_key`: `turn:placement:*` folded) the largest `full` and `update` reply,
  pinned at +10%; per sequence its total and characters per decision shown (v44 player1 1778.6, v43 player2 2101.7;
  tokens ~ chars / 4). A failure names the type, the size when pinned and now.
- **Regenerate** after a deliberate change (goldens and budgets in one go):
  `AGENT_BRIDGE_REGOLD=1 python -m unittest scripts.agent_bridge.tests.test_recorded_prompts` or
  `python scripts/agent_bridge/record_fixtures.py golden`. New recordings: `record_fixtures.py extract [--games ...]`.
  The size table (biggest reply types, line kinds, repeated lines, with shares; today's renderer over the sequences and,
  with the cache, the recorded trails): `record_fixtures.py table`, or `AGENT_BRIDGE_SIZE_TABLE=1` with test B.
  One reply: `record_fixtures.py show <fixture id> [full|update]`.
- **Mutation check** (scratchpad copy `probe_mut`, baseline green, restored green): dropping an option row, an hp
  printed one lower, the HIDDEN_OPP_LINE filter removed, the PRIVATE_LINE filter removed, the PLANNED marker kept, the
  warn / race / active lines of an update doubled, an exception at relic_claim: each turns `test_invariants` red (and
  the goldens; the doubled block and the exception the budgets too).
- **What they cannot see**: act replies (a plan's outcome needs the game side to move) and helper replies (odds,
  kill_plan); the mod adapter's NOTICE lines; events given between decisions (only a decision's own events and its
  answer's are replayed); the two-seat cast hold across replies; a payload shape no recorded game produced; any
  Lua-side change (the payloads are frozen: re-extract after a game-side change). The sequences measure wait-style
  replies of the decisions the recorded core rendered, so their per-step figure is not the trail's (the trail's act
  replies carry plan outcome lines on top).

## Efficiency pass

One general pass for tokens per decision and calls per game, with the same decisions and no fact gone (moved to "on
change", "later" or "on demand"). Files: `scripts/agent_bridge/core.py`, `HANDBOOK.md`; tests
`tests/test_eff.py` (19), amended test_r13b, test_r15, test_r16, test_r18, test_two_seats (below); goldens and budgets regenerated.
No Lua change (no payload field was needed).

| lever | what | measured win |
|---|---|---|
| A. act waits on (two seats) | an `act` whose plan ends with the turn passed (an `end`, an out-of-turn answer, the hidden-window `hide`) waits on for the seat's next decision in the same call (`ACT_CALL_S` 105 s for the whole call: the CLI's HTTP call allows 120); the reply: the plan's lines, then `WAITED (...)` and the decision as a wait renders it. The act's own "call wait_for_turn" words are reworded (`FOLDED_SAYS`). No decision in time: the old STATUS line. A single seat (bot or mod game) is unchanged (its act already waits 50 s). `Core.act_fold_s` (default 100 s; 0 turns it off) is for a driver that plays both seats from ONE thread: there the other seat's turn would never come during the act | trails v41-v44 (8 seats, 2360 non-auto calls): 528 waits followed an act that said "the turn passed" / "waiting" and returned a decision: about 22% of the calls |
| A2. 'end all' waits on | a paused 'end all' that pauses again on the opponent's activations goes on inside the same wait call while its timeout lasts (its own 45 s budget capped by it) | 33 back-to-back "'end all' goes on" waits (v41): 1.4% of the calls |
| A3. PLAN NOT FINISHED | the line names the decision shown above ("DECISION #N above is yours now (no wait needed)") | 33 "unchanged" waits after it in the trails (1.4%) |
| B. reaction prompts defer | at `DEFER_AT` prompts (swift window, absorb, Andravon's Protection, retaliation, distract, ...) inside the enemy's activation (`_out_of_turn`, public facts) EXPOSURE, HUSKS, CARRIERS, RACE DEFEATS, DECK END and DECK CLOCK are not printed; their diff base stays what the seat last SAW (`hold`), so the next other prompt shows the change; a `DEFERRED (...)` line names those that changed. Never deferred: a line with `!!!` (the DECK CLOCK line carries the `!!! DECK` alarm), AT STAKE, RACE, the units, EVENTS, warnings; `state brief` / `state full` print everything | see the table below (with C-F) |
| C. menu EXPOSURE | at the active unit's own menu only its changed EXPOSURE line; the other units whose line changed are named ("changed too: M2, M6 (shown after this menu; 'state brief' now)") and shown at the next reply that is not that menu (same `hold`). Never held: the changed line of a relic carrier or the Seeker whose plain kill chance this round is 10% or more (`_max_kill`, `EXPOSURE_STOP_KILL`; a "with <card>" figure does not count), printed at that menu (run 5, seed 3: a carrier at 99% was held at the last menu before it fell) | |
| D. head line | `head_delta`: the round and phase, then only the parts that changed (a new round / phase, or a part that came or went: the whole line) | |
| E. STATS traits | a unit whose stats are unchanged but whose traits changed: `STATS M6 (stats as before) traits now: ...` (hp, point, flags: the ENEMIES / YOURS line) | |
| F. ASKED help | a prompt type's fixed PROMPT_HELP sentence once a game (keyed by its text); a full state repeats it; the engine's own prompt words (`d.prompt`) always | the action-menu sentence was 57 copies in v43 player2 |
| G. HANDBOOK | 36,281 -> 25,483 bytes (-30%): what a stop, prompt or view line says when it applies is said once and short; every pinned phrase kept; the new reply shape (WAITED, DEFERRED, help once, the menu EXPOSURE) described | about 2,700 tokens less in the front-loaded reading and in every later re-read of it |
| H. DECKS | already per Seeker: `handbook <seeker>` appends only that Seeker's section; the opponent's list is `deck enemy` | nothing to do |

Before / after (record_fixtures.py, the two recorded sequences, every decision rendered through one Core):

| | before | after |
|---|---|---|
| v43 player2, chars per decision (164) | 2101.7 | 1749.3 (-16.8%) |
| v44 player1, chars per decision (72) | 1778.6 | 1563.4 (-12.1%) |
| v43 player2 EXPOSURE share | 21.5% (74.3K) | 17.7% (50.8K) |
| v43 player2 HEAD | 27.4K | 15.3K |
| v43 player2 STATS | 23.5K | 19.3K |
| v43 player2 ASKED | 20.2K (164 lines) | 2.7K (22 lines) |
| reaction prompts v43 player2 (andravons 17, swift 6, absorb 3) | 60.4K | 28.0K |
| HANDBOOK.md | 36,281 bytes | 25,483 bytes |

Calls: from the trail counts, about 24% of a two-seat seat's calls go (A + A2), so a game of ~190 calls for a Sonnet
seat comes to about 145; a call is the whole conversation re-read, so this lever weighs most. Budgets
(`reply_budget.json`) regenerated at the new sizes +10% (sequences 1924.2 / 1719.7 per step).

Tests amended (each deliberate, a line in the test says why): test_r13b (the own-retaliation pair: the act now shows
the next decision; the two cases' equality, the hidden-window guard, kept); test_r15 (the PLAN NOT FINISHED line's
new suffix); test_r16 G6 and test_r18 T6 (the help is read from `state full`: a second plain render of the same
prompt no longer repeats it); test_two_seats TestHiddenInformation (its one-thread driver sets `act_fold_s = 0`; the threaded TestServer pilots keep the fold). No hidden-information or stop assertion was removed.

Mutation check (scratchpad `eff_mut`, a copy of scripts/agent_bridge + lua + data + docs/reference; test_eff and
test_recorded_prompts; baseline and restored green): 27 mutations, each one wrong value, all red: the fold off; the
fold's budget ignoring the call time / `act_fold_s`; the fold losing "the turn passed"; the folded words not reworded; 'end all'
stopping after one pause; the paused line dropped; the deferred diff base moving on; deferral at own-turn prompts; an
alarm deferred; the DEFERRED line not naming EXPOSURE; `state brief` deferring; the menu hold's base moving on; the
menu showing the others / hiding the active unit; the head delta printing unchanged parts / never printing; traits-only
STATS though the stats changed; the help never shown / not in a full state; PLAN NOT FINISHED naming a wrong decision;
and each of the six deferred blocks held at every prompt.

Hidden information: the deferral is decided by the prompt type and public facts; a DEFERRED line names view blocks
only. The fold reads the same for a hidden window and no window (test_r13b's pair is equal under it); the wait it
makes is the timing limit round 13 U1 lists.

Not done: a per-part EXPOSURE delta (simulated 18% of EXPOSURE, ~3% of a reply, more "as before" markers); INFO at
the bid prompts (each a different round); a long poll for `waiting` replies past 100 s (the CLI's 120 s call).

For a check game to look at: a seat that relied on reading the other units' EXPOSURE at its own menu (now named, shown
after the menu); reaction answers made without EXPOSURE / HUSKS on screen (AT STAKE has the hit's facts); whether a
pilot still calls `wait` after a `WAITED` reply; a pilot that forgot a prompt's help (once a game, `state full`).

A held block's diff base keeps the last view's key order (a set's order changed with the hash seed: one golden flipped between runs before that fix).

Runs on the final tree: the fast modules 753 (15 skipped by design; `discover` without the env var does NOT skip test_console, test_two_seats or test_r9, which are console games); with AGENT_BRIDGE_CONSOLE=1: test_console 23 (1 skipped), test_r9 + test_r12 27, test_modlink_probe 9 (382 s), test_two_seats 19 (1 skipped; its CLI game: player1 200 calls, player2 184, 422 s wall); selftest (seed 3, single seat): 114 calls, the same game as round 18c (10-47); ruff 0.7.0 clean.

Speed (two threaded scripted pilots in process, seed 11, the same machine at the same time): fold on 456 s wall, 196 / 181 calls; fold off (`act_fold_s = 0`) 448 s, 196 / 193 calls: no slower. The scripted pilot calls `wait` after every act regardless, so it shows few saved calls; an agent that reads `WAITED` saves the wait.

## Live drive 3 fixes (LD3)

S174. The defects of live drive 3 (docs/progress/phase_4f.md section 10). Files: lua/bot.lua (`_deliver_bid`,
`_bid_finish`, Bot.tick's bid latch, `Bot._remote_step`, `RM.unchanged_reason`), lua/agent_view.lua
(`AB.resonant_guard_fact`, `AB.pending_net`'s `extra`), scripts/agent_bridge/session.py (the reply bound), cli.py
(the client's timeout, the serve lock), http_adapter.py (the query bound and the pending queries). Specs
spec/s174_remote_bid_spec.lua (13), spec/s174_resonant_guard_view_spec.lua (5), spec/s174_agent_reload_spec.lua (4);
spec/s152 T8 amended (the reason's new words); tests/test_ld3.py (13). No bot behaviour change for a non-remote seat,
no rules change.

| Item | Reproduced | Cause | Fix | Test |
|---|---|---|---|---|
| LD3-1 | not the live run itself (headless the carry always lands); every path that ends a remote carry WITHOUT the bid is reproduced in the spec | lua/bot.lua `_deliver_bid`: the carry's exits other than confirmed / resolved / destroyed -- `taken` (another writer moved the card: `Bot._fly`'s `moved_away`, 0.25" tolerance), `abandoned` (Bot.tick's BID_TICK_CAP, 12 ticks with no flight write), `failed` (a throw in the zone event or the confirm), `aborted` (Bot._gen moved) -- unwound the card to the hand and left the decision pending; the remote watchdog (`_remote_step`, WATCH_TICKS) then refused the answer as a bare "unchanged". Also: the confirm with no dialog up bid by name with the card outside the bid slot (never recorded, never banished); a carry whose `Bot._bidding` slot another bid replaced stopped silently, locked in mid-air | `remote_make` (only for a seat remote at the delivery, `b.remote`): on any of those exits, with the same decision pending and the seat still a bot seat, the card goes where a confirmed bid leaves it (face-down at the spot, unlocked, `Bridge.store_bid_card`), then THIS card's dialog is confirmed, else the bid is made by name; `_last_bid` = resolved with `fallback` = the exit; one amber chat line (no card named). A bid that still fails (the bid door throws) is refused with "the bid card's carry ended (X) and the bid failed: ...", the card back in the hand face-up (`_last_bid` failed). The no-dialog confirm stores a remote card first. A replaced remote latch unwinds to the hand. `_remote_step` does not count the watch while `Bot._bidding` is that decision's (Bot.tick's latch already waits first). `RM.unchanged_reason`: never a bare "unchanged" (a bid carry that ended on the decision names its exit; else "unchanged: the answer was carried out, but the same decision was still pending 3 s later"). A seat handed to a human mid-flight unwinds as before | s174_remote_bid B1-B13 |
| LD3-2 | yes (a slow fake core, a server that never answers) | cli.py `call`: `urlopen(timeout=120)` with no handler, so a socket timeout was a traceback. No server-side bound: core.py `_pull` can block twice its timeout (a decision wait, then an auto answer with the same `left`); `_deliver` an answer (50 s default) then `_pull(act_wait_s)` (50 s) per plan step, a plan of n steps n times that; http_adapter `decision` / `answer` / `_ask` each bound only by its own timeout; the serve lock (single seat) and `Session.lock` waited without bound behind a call the client had already given up on | session.py: every call runs on its own thread and is answered by `CALL_BOUND_S` (110 s at first; 75 s since the addendum below) from the request's arrival; past it the reply is one line, `STILL RUNNING: your act call is still being carried out (N s so far ...): call wait for its reply`, and the work goes on; its reply is the next call's (a `wait` returns it as its own reply; any other call returns it first and is not run). A call arriving while one still runs waits within its own bound, then says so. cli.py: the serve lock is acquired within the bound; the client's own timeout (or a cut connection) is one line, never a traceback | test_ld3 TestReplyBound, TestClientTimeout |
| LD3-3 | the cost measured headless; the failure with a fake mod | http_adapter `QUERY_TIMEOUT_S` = 30 s for every query; TTS computes a query inside one frame (lua/agent_link.lua `AL._query`, synchronous in the poll callback) and posts it back behind the poll; a late result was stored for a qid nobody waited on (a leak) and the work was lost | `QUERY_TIMEOUT_S` 75 s (under the reply bound); a query not answered in time reads "the game is still computing this query (N s so far: TTS is slow); ask the same again for its result (the game is not asked twice)" (`still_computing`); the same request asked again with no new decision since, on the same link, waits on the SAME qid, nothing is sent twice; after a new decision or a reconnect it is stale and asked afresh; a late result nobody asks for is dropped | test_ld3 TestSlowQuery |
| LD3-4 | yes (by reading) | the swift row and the window line carried the card's text only; `AB.swift_window` had per-card facts for Arcane Mirroring and the activation-start window only | `AB.resonant_guard_fact` in the window line at `damage_about_to_be_dealt`: "Resonant Guard here: X = 2 (channel and swift cards in your discard): the hit on M3 lands 5 -> 3 with it (it prevents up to 2); you gain 2 echo"; X = 0: "it prevents nothing and gains no echo; the card and its echo are spent". X, the ward's target (the hit's target: SpellsSwift's damage_ward arm), min(amount, X) at priority 2 and the X echo are the resolver's (spells_swift.lua resonant_guard); the landing is `AB.pending_net` with the would-be record added (`extra`) | s174_resonant_guard_view G1-G5 |
| LD3-5 | the mod's half: the restore WORKS headless | not the mod (below) | none (a regression spec) | s174_agent_reload L1, L2 x3 |

**LD3-5.** `onLoad(saved)` restores an agent game. L1 builds the save the way the build does (the official mod's own
Global from mod_extracts/global_script.lua under `EngineMode.author_env`, `EngineMode.install()` over main.lua's
onLoad / onSave) with a REAL JSON encoder and decoder, pairs from the menu, raises Blue's menu in round 3 and calls
`onSave()`. Its top level is `{"engine_mode": {"enabled": true}, "author": "<the author's save string>", "engine":
"<the engine's save string>"}`: `EngineMode.decode_saved` reads `engine_mode.enabled` and hands `engine` to main.lua's
onLoad. L1 then resets the VM as a reload would (the switch back to its default OFF, State.init, the link and the
remote seat's session gone) and calls `onLoad(text)`: the engine switch is ON, round 3, both units, Blue remote,
AgentLink `unpaired` with the same game id, the pairing panel requested, Blue's menu re-raised by Flow, nothing sent
but /pair_request; after a re-pair the hello carries the saved game id and the decision is re-sent (a new
generation). So the live result is the driver's. L2 pins its signature (engine OFF, round 1, no units, the link `off`)
as what onLoad makes of a string that is not the combined save: an empty one (a Save & Play reload hands onLoad "",
and the shim substitutes only for ""), one cut short, or a JSON-quoted copy (`decode_saved` returns false, "", "" for
each). The live save had `bot_remote` and `engine_mode.enabled` true, so the string the shim's onLoad got was not that
save (or never reached it); which of these needs TTS. A true save and load by the owner is still owed.

**S178 (2026-11-24): measured live in TTS, the same code is about 55x slower in MoonSharp** (one `view` 16.9 s at round 2 with 7 units). Cause, the exact speed-up shipped (`AB.vm`), and the slicing / outside-TTS plan: [phase_4l.md](../progress/phase_4l.md).

**Measured (LD3-3, plain Lua 5.4 headless, seed 3, round 3, Blue's action menu, 11 units; min / mean of 3):**
`kill_plan all` 1771 / 2053 ms, `view full` 1104 / 1202 ms, `view` 909 / 1044 ms, `threats` 690 / 737 ms, `husks`
777 / 796 ms. MoonSharp in TTS runs these many times slower (live: a `state full` took 27 s), so one heavy query can
pass the old 30 s. Not made cheaper here (nothing computed differently). The 90 s no-answer popup counts ticks of the
remote item without an ANSWER (`Bot.remote_wait_s`): a query never resets it, and the longer bound changes nothing
there. A query blocks the TTS frame while it is computed (one Lua call in the poll callback); slicing the view build
over frames is the lever if the cost itself must fall.

**What still needs live TTS.** LD3-1: which exit the live bids took (the new amber line "the bid card's carry ended
(X); the bid is made as answered" names it, as does `Bot._last_bid.fallback`), and that the card left face-down at the
spot is revealed and banished with the bid. LD3-2: an act that waits through the bot's activations on a slow TTS
(expect `STILL RUNNING`, then `wait` with the act's reply). LD3-3: `kill-plan all` and `state full` on a slow table
(expect "still computing", then the result on the same ask). LD3-4: the window line in the agent's reply. LD3-5: a
true save and load by the owner (the shim driver cannot show more).

**Runs (final tree).** Specs: s174_remote_bid 13, s174_resonant_guard_view 5, s174_agent_reload 4; s98_bot_fluid 46,
s98_* others 82, s152_remote_seat 87, s152_remote_harness 2, s154 23, s156 65, s163 15, s173 11, agent_bridge_view 88,
bidding 100, s93_bot_mulligan_bid 15, all green; luacheck 0 / 0 (486 files); stylua clean; ruff 0.7.0 clean. Python
fast modules (all but test_console, test_two_seats, test_r9): 766 (15 skipped by design). With AGENT_BRIDGE_CONSOLE=1:
test_modlink_probe + test_r9 + test_r12 36 (974 s), test_two_seats + test_console 42 (2 skipped; 3430 s on a machine
running three other bridge games). Mutations (scratchpad `ld3_mut`, a full copy, baseline green): 31, each one wrong
value, all red (12 + 3 on the bid fallback, the watch and the reasons; 4 on the Resonant Guard fact; 2 on the reload
guard's decode; 5 on the reply bound and the client; 5 on the query bound and the pending queries).

**LD3-2 addendum (a check game on the efficiency build).** Pilots run each CLI call as a shell command under a
120 s tool timeout; an `act` that waits on (105 s) or a `wait` (100 s) plus start-up passed it, a Sonnet pilot
killed a backgrounded `wait`, and every later call of that seat (wait, state brief, summary) queued behind the
killed client's handler. Now:
- (a) `CALL_BOUND_S` = 75 s by default (`AGENT_BRIDGE_CALL_S`, `serve --call-s`, `Session(call_bound_s=)`), and
  the core's own waits end before it with their own replies: `Session._bound_core` caps `max_wait`, `act_fold_s` and
  `end_all_budget_s` at the bound less `WAIT_SLACK_S` (15 s: 60 s) and the act's call budget (`Core.call_s`, read as
  min(`call_s`, `ACT_CALL_S`)) at 67.5 s. The client's own timeout is 100 s (`CLIENT_TIMEOUT_S`), start-up
  included well under the pilot's 120 s. HANDBOOK: "60 s in a two-agent game"; `wait --timeout` defaults to 60.
- (b) A newer call of the same seat never queues behind an older blocked one. It sets the session's release event
  (`Session.interrupt`, wired into the core and its adapter by `_bound_core`); the wait loops read it
  (`GameAdapter.released`: two_seats.py `SeatAdapter.decision` polls every 0.25 s, http_adapter.py `decision`, and
  `answer` (an answer already on its way, nothing re-opened); core.py `_pull`, the paused 'end all' waits). The older
  call ends at once; its caller gets `SUPERSEDED: ...`; its reply is owed to the seat's next wait (as its own reply)
  or act (first, the act not run), and a read-only call (state, summary, queries) runs at once and says a reply is
  owed. A released wait that read nothing (a bare `STATUS: waiting` line) is dropped. The cli serve no longer takes
  a host lock (the session serialises a seat's calls), so the killed client's handler holds nothing.
- (c) The client's own timeout prints one line: `still waiting: the bridge did not answer your wait call within
  100 s (it goes on there): call wait again`.
- Tests: test_ld3 TestKilledClient (a read-only call and a summary not queued behind a blocked wait; a new wait
  superseding the blocked one; a released wait that read something owed to the next wait; a blocked act released and
  its reply owed; the two-seat and the mod adapter's waits released), the bound and cap tests; 21 tests.

## Anti-stall: GAINS and STANDOFF (S174)

A Haiku check game: both seats sent `end all!` every round for six rounds and drew 20-20; one seat made no attack all
game. The owner: "we could be stating what it can gain, not just the risks. And steer it to play actively ...
proactive, and aggressive, and stall/decide not to engage if the risks are too high, or they are strategically
manoeuvring, not to wait out opponent." The first plan (refusing `end all` for the side that must score) was dropped
before it was built; `end all` stays as it was.

- **GAINS** (lua/agent_view.lua `AB.gains`, in the view as `me.gains`; core.py `Core._gains_line`, block `gains`
  after EXPOSURE). Per own unit that can still attack this round (`AB.attack_plan`: the active unit with its AP left,
  the others as if activated), the enemy it alone is most likely to defeat weighted by what the defeat is worth
  (ties: kill, then mean damage): the plan's attacks (kind x n, now / after a move / a charge), the kill chance and
  mean damage from where it attacks (`AB.profile_at`, `AB.swings_of`, `AB.swings_kill`; Persist used when ready, as
  the kill plans read it: the kill plan's own figure for one attacker), the worth (`Combat.defeat_mastery`) and a
  carrier's swing (worth + `RELIC_CARRIER_MASTERY_PENALTY`); then the husks the seat can claim now, reach after
  moves, or whose enemy claim it can deny (the HUSKS facts, own units only). One line, the active unit first:
  `GAINS this round (each unit alone, its best target): M2 (active) charge E3 (carrier) (melee x1, a charge): kill
  12%, mean 1.5 dmg, worth 4, swing 14 (+4 you, -10 the enemy) | M1 attack E1 (melee x2): kill 24%, mean 2.1 dmg,
  worth 6 | husks: claim husk_2 now (M1)`. Shown when it changes; not a deferred block, so it is shown at the unit's
  own menu. Action phase only. Facts only (no advice words).
- **STANDOFF** (`AB.standoff`, `me.standoff.text`, block `standoff`). For EVERY seat, from the 2nd round in a row
  (this one included) with no attack by its units: `STANDOFF: no attack by your units for N rounds (the last in R2 |
  none this game); K rounds to the deck end (the R6 Refresh); as things stand: a draw | you lose | you win (mastery
  you 20, enemy 20); the enemy's attacks this game: 4`. The record is the engine's own attack results
  (`on_attack_result`, `AV.attack_watch_ensure`: its own handler, both transports) per game epoch; module state, so a
  reload counts from the reload's round ("none since R5, a reload"). The deck end and the result: `AB.clock` (the one
  short first loses; both short: the totals). The other seat's attack count is public. Once a round (its text names
  the round count).
- **Wording.** The '!' override of an action stop now reads "end the step with '!' to send it as written" (12 lines
  said "... to do it / move / use it / place it / cast it anyway"); the end overrides ("'end!' ends it anyway") are
  kept (ending is the passive step). HANDBOOK: "to send it as written".
- **HANDBOOK** (26.6 KB, under test_eff's 28 KB): a "How to play" paragraph at the top in the owner's terms (play
  proactively and aggressively, make something happen every round, contest husks, trade when the trade is fair, go
  for carriers and the Seeker when the swing is there, hold back only when the risk is really too high or to
  manoeuvre for a better attack next round, never to wait the opponent out; a human plays the other seat; a draw is a
  failure; echo and cards unspent score nothing; GAINS and STANDOFF named); in the deck race "When you must score, a
  low-odds attack that risks little beats a certain draw"; the 75 s bound and `still waiting`.
- **Cost.** View build, plain Lua headless (seed 3, round 3, Blue's menu, 11 units, 3 GAINS entries; mean of 3):
  `view full` 927 -> 960 ms (+33 ms, +3.6%); the attack plans are the view's memo, the profiles are new. Reply size
  (the recorded sequences, whose frozen payloads carry the husks but no `me.gains`, so only the husk part shows):
  v43 player2 1749.3 -> 1862 chars a reply (+6.4%), v44 player1 1563.4 -> 1583 (+1.3%); budgets and goldens
  regenerated (`AGENT_BRIDGE_REGOLD=1`). A live game with attack entries will add more: one entry is ~90 chars.
- Tests: spec/s174_gains_spec.lua (6: one attacker's kill chance equals the kill plan's step 1, the worth the
  engine's; a carrier's swing; the best target; none outside the action phase; the standoff's threshold, both seats'
  counts, the last round; the result as things stand and the view's fields), tests/test_stall.py (8: the line's
  figures and order, the husk part (own units only), rendered beside the view and again only when changed at the own
  menu, no payload no line, the stop wording, the HANDBOOK). Amended deliberately: test_r15 (the place stop's new
  words), test_r18 (the HANDBOOK's 60 s).
- Not done: GAINS reads one unit alone (no cumulative plan: `kill-plan` has that) and no spell; the frozen probes
  cannot show the attack part (re-extract after a recorded game on this build).

- **PLAY line** (the owner: "add this direction for the model in the decision tool ... so that this preference does
  not get lost"): ONE fixed line, the deliberate exception to "no advice in replies" (GAINS and STANDOFF stay facts):
  `PLAY: be proactive and aggressive: make something happen this round; hold back only when the risk is really too
  high or to set up a better attack, never to wait the opponent out` (core.py `PLAY_LINE`, `Core._play_line`, just
  above the decision). Printed (a) in the first reply of each round that is not setup and not a reaction prompt
  (DEFER_AT or out of turn), (b) at the seat's unit action menu while the seat has not attacked this round (the view's
  `me.last_attack_round`, the attack record) and GAINS lists an attack or a claim, once per activation. Not under the
  help-once rule. The same sentence is in mcp_server.py's `wait_for_turn` and `act` tool descriptions. Cost (the
  recorded sequences, regenerated): v43 player2 46 lines, 8,188 chars, 2.6% of the replies (1862 -> 1912 chars a
  reply), v44 player1 8 lines, 1.2% (1583 -> 1603); the frozen payloads have no attack record, so (b) counts every menu
  with a husk part as "no attack yet": an upper figure. Tests: test_stall TestPlayLine (a, b, not at a reaction
  prompt, not in setup, one line, in both tool descriptions); spec/s174_gains S2 (the view's last attack round).
- Mutations (scratchpad `ld3_mut`, refreshed copy, baseline green), the additions: 10 on LD3-2 (a)-(c) (the 110 s
  bound back, no release, either adapter's wait ignoring it, a bare released wait owed, every released wait dropped,
  the core waits not capped, the client line, a superseded caller handed the reply, the client timeout at 120), 6 on
  the GAINS / STANDOFF rendering, 8 on AB.gains / AB.standoff / the attack record (one attack not the plan's, no
  carrier penalty, the standoff from round 1, the attack counted for the other seat, level read as a win, the worth
  off by one, the best target by kill alone (G5 added for it: it was green before), gains outside the action phase),
  7 on the PLAY line: 31, all red.
- The mod-link probe's pilot (modlink_probe.py `Pilot.choose`) moves only with AP left: it typed 'move toward
  husk_N' whenever a reply named a husk, the GAINS line now names husks at a 0-AP menu too, and the engine's refusal
  of that move ("reraised", the probe's live-drive-2 class) read as a link refusal. Seen, not fixed here: a typed move
  at 0 AP is refused only as "reraised" with no reason (the remote seat's re-raise path names no engine reason).
- Runs on the final tree (with the additions): Python fast modules 786 (15 skipped); with AGENT_BRIDGE_CONSOLE=1
  test_modlink_probe + test_r9 + test_r12 36 (the probe red once on the pilot's 0-AP move, above; the probe alone
  again after the pilot change: 9 OK, 279 s), test_two_seats + test_console 42 (2 skipped; 3265 s, the two-seat CLI
  game 200 / 186 calls); specs s174_gains 7, s174 others 22, agent_bridge_view 88, s154 23, s152 87, s156 65, s159 24,
  s162 20, s163 15, s170 38, s172 23, s173 11, s98_bot_fluid 46; luacheck 0 / 0 (487 files), stylua, ruff clean.

## Anti-passivity round 2 (S175)

Two agent-vs-agent Sigrith mirrors went passive: no attack from round 3 (one game) or round 4 (the other) to the
deck end. The side ahead sat on its lead; the side behind read STANDOFF "you lose" every round and still sent
`end all`, because every attack showed a low kill chance. The owner: "The bot is supposed to play, even if its highly
likely it will loose and engine shows it small chances of success. Sometimes RNG works in your favour, sometimes good
spell or combo appears in your hand, sometimes oponent makes mistake. Thats the whole point of the game". Steering,
not refusals: every new stop is overridden with `!`.

What the brief got wrong about the code: GAINS was NOT silent at 0% kill. `AB.gains` keeps each unit's best target
whatever its kill chance, so GAINS (and the PLAY line at a menu, which read "GAINS is in the view") already showed
whenever any unit could attack. GAINS is empty only when no unit can attack this round at all. The real gap was the
`end all` branch "no kill plan or spell defeats a unit this round: no stop", and nothing said how to get into range.

- **BEST SHOTS** (lua/agent_view.lua `AB.shot_rows`, `AB.best_shots`; view `me.best_shots`; core.py
  `Core._best_shots_line`, block `best_shots`, deferred at reaction prompts). `AB.shot_rows` is GAINS' own pair walk,
  moved out of `AB.gains` (which now takes the rows, so one walk feeds both; the figures are the same). It adds the
  chance one attack hits (a hit or a critical hit of the profile). The top 3 by kill chance x worth (a carrier's
  swing), then mean damage, then hit chance, kill 0% included:
  `BEST SHOTS this round (your top attacks by kill chance x worth, then mean damage; low odds included): M1 attack E1
  (melee x1, after a move): hit 45% an attack, mean 1.8 dmg, kill 0%, worth 9 if killed, kill x worth 0`. With no
  legal attack for any unit that can still act: `BEST SHOTS: no attack is legal for any of your units this round; the
  closest: M2 is 14.3" (rim to rim) from E1 (speed 5, 2 moves this round)`. Nothing when no own unit can act. Board
  facts only. The text avoids the word "expected", which round 9 removed (test_r9).
- **Deck-end standing** (`AB.deck_end_standing`, view `me.standing`): STANDOFF's own reading (the one short first
  loses; both short: the totals), else the mastery totals now. `AB.standoff` uses it.
- **PLAY line**: the first reply of every round (as before) and every unit menu, once per activation, while the seat
  has not attacked this round and BEST SHOTS lists an attack (a GAINS line still counts, so a husk claim does too).
  "Attacked" is the view's `me.last_attack_round` or an attack or charge this seat sent since that view
  (`attack_sent_round`, set in `_deliver`). A second sentence follows, by the standing: `You lose (or draw) at the deck
  end as it stands: waiting loses for certain, a low-odds attack does not. Dice, a new card or an enemy mistake can
  turn it.` or `Do not sit on your lead: press it. Waiting the opponent out is not playing.` (`PLAY_BEHIND`,
  `PLAY_AHEAD`). The act and wait_for_turn tool descriptions add: "Low odds are no reason to pass (dice, a new card or
  an enemy mistake can turn an attack; waiting turns nothing), and a lead is pressed, not sat on."
- **Passive-round stop** (`Core._passive_stop`): a plain `end all`, and a plain `end` of the seat's last unit not yet
  activated (`_last_unit`: every other own unit exhausted in the last view), stop once a round while the seat has made
  no attack this round and BEST SHOTS lists an attack by a unit still to act (exhausted units' and units this `end all`
  ended are left out; the `end` stop counts only that unit's own shots). The stop lists them, then `'end all!' ends
  every unit anyway ('end!' this one)` / `'end!' ends it anyway`. Not made at 40+ and ahead (`_won_now`). Round 1 gets
  no special case: with nothing in reach BEST SHOTS lists no attack, so no stop. The old no-kill line now says why no
  stop is made (your units attacked, the stop was made already, or no BEST SHOTS).
- **Exposure stops** (`AB.losing_risk_words`, in `AB.exposure_stop`): on a charge, or a move made to attack (a `move
  to reach` landing, `o.attack`, or a move with a melee target), while the seat does not win at the deck end, one
  more sentence after the facts: `You are losing as it stands; this risk may be worth taking ('!' sends it).` (S187:
  when the standing there is a draw, `The game is level as it stands; ...` instead; the first was shown at 20 to 20.) Plain
  moves are unchanged.
- **HANDBOOK** (27.0 KB, under 28 KB): "How to play" gives the five points (play every round; low odds are no reason
  to pass; press a lead; hold back only for a real risk to a key unit this turn or a set-up for next activation; a
  deck-out with no fighting fails both seats) and names BEST SHOTS and the stop. "The side that may wait" became "The
  side ahead presses its lead".
- **Reply size** (the recorded sequences, regenerated with `AGENT_BRIDGE_REGOLD=1`; their frozen payloads carry no
  `me.best_shots` or `me.standing`, so only the PLAY sentence shows; it is read from the mastery totals there): v43
  player2 1912 -> 1942 chars a reply (+1.6%; PLAY 8,188 -> 13,134 chars, 46 lines), v44 player1 1603 -> 1618
  (+0.9%). A live game adds one BEST SHOTS line (about 130 chars an entry) when it changes.
- Bot behaviour (lua/bot.lua) is unchanged; AB.gains' entries are unchanged (s174 G1-G5 green).
- Tests: spec/s175_best_shots_spec.lua (9: kill-0 shot listed with the GAINS figures; top three by kill x worth then
  mean; the closest pair rim to rim, exhausted units left out; the view's fields; the standing; the words on charge,
  move to attack, melee-target move, not a plain move, not when winning; the exposure stop; reach_point, melee and
  ranged), tests/test_stall2.py (17). Mutations (scratchpad copy): 14 Lua, 11 Python, all red. Amended: test_r16 (the no-kill line's new reason).
- Runs on the final tree: Python fast modules 808 OK (6 skipped; every module but test_console, test_two_seats,
  test_modlink_probe); specs s175_best_shots 9, s174_gains 7, s174 others 22, agent_bridge_view 88 and every other
  spec reading agent_view (31 files, all green); luacheck 0 / 0 (488 files), stylua, ruff clean.

## The mirror: the view built outside TTS (S178)

Why: one board description is one Lua call in MoonSharp and froze TTS about 10 s per agent decision.
Record and numbers: `docs/progress/phase_4l.md`.

| Piece | File | Job |
|---|---|---|
| Capture | `lua/agent_snapshot.lua` (`SN`) | function index, freeze, encode steps, finish; ship rules (`SN.RECORD_FIELDS`, `SN.cast_public`, `SN.unruled`); write-back shapes (`SN.SHAPES`, `WB_CHECK`) |
| Link | `lua/agent_link.lua` (`AL`) | `/snapshot` post, reply decode (`AL.decode_async`), chain registry (`AL._chain`, `AL._chain_end`, `AL._new_gen`), handover (`AL._bot_decides`, `AL.BOT_REASONS`), timers (`AgentLink.perf_report()`) |
| Rows as data | `lua/agent_view.lua`, `lua/bot.lua` | `AgentView.rows_from_data`, `Bot.recipe_checked`, `Bot.RECIPE_ARGS`, `Bot.RECIPE_AT` |
| Outside build | `scripts/agent_bridge/mirror.py`, `mirror_host.lua`, `lua52_host.py` | loads the snapshot into a Lua state, runs the same view code, answers queries |
| Adapter | `scripts/agent_bridge/http_adapter.py` | routes, VM token and epoch checks, numbered answers, refusal attribution, mirror on / off |

Rules for anyone changing it:
- **A new field in a shipped table ships nothing until it has a rule.** Add it to `SN.RECORD_FIELDS` (or
  leave it withheld). The chained games and the mod-link probe fail on an unruled field.
- **A new write-back needs a shape** in `SN.SHAPES` with its required fields and string checks.
- **A memory the view consumes once must be consumed in TTS too.** Modes: "take" (a private line: the
  write-back names the lines told, TTS removes exactly those, a per-capture ledger makes repeats harmless)
  and "clear" (a known deck-top: names the entry, TTS forgets it only on a match). Neither can set a value.
- **No number that moves on the opponent's silent prompt may ship**: `State._decision_resolve_count` does
  not ship (the outside build sets its own), a stale capture gives its serial back, a cancelled walk of the
  other seat gives its walk id back, timers name only the agent seat's decision types.
- **The number the agent reads is the bridge's own** (S180-B): `Core._shown_no` counts what that seat was shown.
  Protocol ids (answers, acks, gen) are never shown. Any new text that names a decision goes through
  `Core._shown_ids`. "REFUSED" is decided from the seat's own answers (`Bot._remote.own`), never from
  `State._decision_resolve_count`.
- **Link protocol is 2** (`AL.PROTOCOL`; acks matched by epoch, id, gen and answer number). A protocol-1
  mod is matched the old way.
- **A new recipe needs a place** in `Bot.RECIPE_AT` and argument shapes in `Bot.RECIPE_ARGS`.
- **A new frame-continued step goes through `AL._later` / `AL._chain`.** A bare `Wait.*` fails the census
  spec. Busy marks are written only by the chain functions.
- **Anything listed in the text must not follow `pairs` order.** Sort it in the view; prove it with a
  reversed-order chained game (`mdet=rev`).
- **No weak tables.** Empty memos explicitly.
- **Performance changes must be exact**: byte-identical text against the in-TTS control.
- The bridge needs `lupa` (LuaJIT). It is required (owner ruling 2026-12-05): without it no TTS game starts,
  and a hello whose game the bridge cannot mirror is refused with 401 and a `refused` sentence the mod shows on its
  pairing panel (`HttpAdapter._refuse_hello`), so the mod never builds an agent decision itself.
  `AGENT_BRIDGE_ALLOW_SLOW=1` (developers and tests) restores the old fall-back.
- **Past `AL.MIRROR_FAIL_CAP` failed builds in a row the seat pauses** (`AL._mirror_pause`): the bridge is told
  (`/decided_by_bot` with `paused`), the link is dropped and the pairing panel and the chat show
  `AL.MIRROR_PAUSE_LINE`; a new pairing starts the count again. The mod builds the decisions itself instead only
  when the bridge's hello said `mirror.slow_ok` (`AGENT_BRIDGE_ALLOW_SLOW=1`).
- The engine code the mirror runs is the game's: `mirror.SourceResolver` takes this repository's code when its
  stamp is the hello's, else the modules of the installed Workshop mod whose `AgentSnapshot.CODE` is the hello's
  (`build_lua.split_built_script`; `MALEDICTION_MOD_FILE` names a save or built script first), on this repository's
  host and mock, when the mod names the same `MIRROR_PROTOCOL` or reproduces its stamp exactly.
- **The mirror is a sandbox** (`mirror.py` `_BOOT`, `_new_runtime`): see decisions.md. A host change that a module
  needs a host-only function for must hand it over explicitly; never put `io`, `os`, `load` or `debug` back into the
  globals. `tests/test_mod_source.py` `Sandbox` plants a hostile module and checks every escape is blocked.

Proof tools (kept with the bridge): `scripts/agent_bridge/modlink_probe.py` (the mod's real Lua against the
real bridge, plans and typed values driven). Specs: `spec/s178_*`. Bridge tests: `test_mirror.py`,
`test_r4.py` to `test_r8.py`, `test_s178_r9.py`.

Live check after an agent game: `AgentLink.perf_report()` and `AgentLink.stats` through `exec`.

## Live game live_setup_g1 (2026-12-06): fixes

Evidence: `scripts/cache/bridge_games/live_setup_g1/` in the main checkout (Opus on Blue against the Normal bot, 7
rounds). Tests: `scripts/agent_bridge/tests/test_live_g1.py`, `spec/s194_live_g1_view_spec.lua`,
`spec/s156_agent_link_spec.lua` section G.

- **An answer handed to the mod is never re-opened at a deadline** (`HttpAdapter._await_answer`). Fix round B3 used to
  re-open the decision when an answer served to a poll had no ack by the call's deadline ("not confirmed ... open
  again"). A frozen or backgrounded TTS looks the same, and there the game had taken the answer, so the agent's second
  answer was stale (#48, #60, #78). Now the answer stays out, the reply says "handed to the TTS mod; the game has not
  confirmed it yet", and the next wait brings its outcome. A refusal that comes after the call returned re-opens the
  decision with a NOTICE (`HttpAdapter._late_refusal`). live_setup_g2 had both halves: answers the game took late
  (the resend refused "no longer pending" / "stale decision id") and answers that never acted (resending worked).
  For the second half the old code recorded nothing: once B3 cleared the answer, a later ack of it was dropped
  unrecorded, so a lost reply and a late refusal cannot be told apart from the markers. Both are now visible: a lost
  reply is re-sent (below), a refusal is said with the mod's reason.
- **A lost poll reply is found by the mod's own word.** Every `/poll` names `got`, the sequence number of the last
  answer a poll reply brought on this link (0 after a hello; `AL.got_seq`). A served, unacknowledged answer whose
  number is not `got` is handed out again in that poll's reply; the mod drops a copy it already has (it would refuse
  the second and the refusal would read as the answer's outcome). A mod that sends no `got` (an older one) is never
  sent a second copy. No protocol bump: the field is optional both ways.
- **Reach spots past an obstacle** (`AB.attack_spot`): a candidate whose base stands on a terrain obstacle is refused
  before the engine check (`Movement.base_obstacle_reason`, the move check's own first clause) and no longer uses
  one of the 40 capped checks; when the 1" grid finds no spot, the move disk is searched again in half-inch rings and
  on its rim. Outputs where the first pass found a spot are unchanged.
- **Boosting in two-move reach** (`AB.boost_allowance`, `AB.route_legs(..., boost)`): a later move may start on a
  Boosting piece (+2 SPD, read by the engine's stat where the unit stands), so husk reach (`AB.husk_reach`,
  `AB.reach_spot`) searches that far and walks each leg with the SPD where it starts.
- **Text**: a reach row whose spot needs the free (Dash) leg first says "after the free move (Dash) to (x,z), then a
  move to ..."; the MOVES line is said once a round per unit and per kind of move (free, paid) and names
  `move to reach <enemy>`; `end all` names a unit the unit choice's only answer activated before ending it; a
  tagged attack's roll line (Divine Retribution, Tempest Scepter) carries the tag in EVENTS as in the game log.
- **A danger stop is once a round per landing** (`Core._stop_texts`): the key is (round, unit, kind, the stop's own
  "at (x,z)"). In live_setup_g2 R5 a stop of 'move to reach E3' at (-8,3.7) let the different step 'charge E1'
  (landing (-10,0.2), next-round kill 10% -> 83%) through as "stopped once this round already".
- **The mod's timers are wall clock** (`AL._clock` is `os.time()`, fractional in TTS). The outliers (g1: encode
  8.9 s, freeze 4.0 s, answer 15.4 s; g2 with TTS in front: tick.other 9.8 s, encode 4.8 s, freeze 3.8 s, answer
  5.2 s, and `poll.reply` 5.6 s for an IDLE reply) are spread over every step kind, including steps that do almost no
  work, while the averages stay at 20-190 ms and an encode step stops at its 12 ms budget every 25 entries. That
  reads as whole-VM pauses landing inside whatever step runs (a host or garbage-collection stall), not a slow path in
  `agent_snapshot.lua`; it is not proven, and nothing was changed for it. Open in docs/TODO.md.

## Live game live_g3 (2026-12-06): a slow game

Evidence: `scripts/cache/bridge_games/live_g3/` in the main checkout (Opus on Blue/Auric against Normal on Red/Griza,
lost 21-43 in round 8). In setup and deploy TTS made no request at all for 78-91 s at a time (the Normal bot's own
thinking; an accepted cost, decisions.md "Dead ends"). Tests: `scripts/agent_bridge/tests/test_live_g3.py`,
`spec/s195_live_g3_combos_spec.lua`.

- **A plan pauses when the game is slow; it never says the opponent decides** (`Core._act` tail, `Core._resume`,
  `HttpAdapter.answer_pending`). A staging plan (#11, #12) read "STOPPED before step 2: the decision is the opponent's
  now" and dropped its other steps, and the next wait showed the seat's own deploy_select. The act's wait had been
  released by the agent's next call after STILL RUNNING; at #12 the answer was out unconfirmed, at #11 it had been
  confirmed 1 s before and the next decision came 40 s later. Now, when a single-seat plan's step leaves no decision
  (the answer not confirmed: `answer_pending`; or confirmed with no decision yet, the step not an `end`), the reply
  says `PAUSED before step N: the game has not confirmed step N-1 ...` (or "went through, and the game has not shown
  your next decision yet"), lists the steps as `NOT CARRIED OUT YET`, and keeps them (`Core.paused_plan`). The next
  `wait_for_turn` that gets this seat's decision carries them out (`RESUMED: ...`, the act's own reply, steps
  numbered from 1), with the checks a plan's next step has: the same link, the same round, the same unit's activation
  (an `action_select_unit`, or another unit's menu, drops it), no new alarm, and the next step answering the prompt
  by name (a bare number never). Else `PAUSED PLAN DROPPED: <why>; NOT CARRIED OUT (k): ...` in EVENTS and the
  decision as usual. A decision re-opened by a late refusal is never resumed on. An `act` while paused sends nothing
  and says the steps are kept; a wait before the confirmation reads `STATUS: waiting for the game to confirm your
  answer` (or `waiting for your next decision`), never "the opponent is playing". Steps after an unconfirmed `end` are
  dropped as before, with the true reason. Two seats keep the old words (their adapter says who decides). The
  session's markers record a resumed plan's answers as `by: bridge` (the call was a wait).
- **The re-pair hint is for a mod that is gone** (`HttpAdapter._silence_note`, `MOD_GONE_S`). "not heard from the TTS
  mod for 1:26 ... the player may need to pair again" came at 3 poll holds (60 s) during a normal slow confirm. Now
  180 s with no request at all, and 360 s while an answer of the agent is out (TTS is busy with it).
- **`combos` checks the whole cast** (`AB.combos`, `AB.spell_has_targets(seat, def, first)`). It listed "spell on it:
  Rebounding Throw" for M6 (Auric, RNG 0, Feral Gauntlets) from the card's first filter ("allies") alone, while the
  action menu said NOT OFFERED and the cast was refused. The engine is right by its standing rule (slot 2:
  `Combat.validate_ranged_attack`, RNG above 0 and line of sight within min(RNG, 6) inches; spells.lua, S31 fix round
  F17); the line now walks the later slots with the unit as the first answer and says `spell on it, not now: <card>
  (<the slot's empty_reason>)`. Amended by the owner's ruling of 2026-12-06 (docs/decisions.md): an RNG 0
  thrower now throws within the card's 6 inches, so M6 is listed; the whole-cast check stays (a printed '-' RNG
  thrower reads "not now").
- **Hammerhaft's Heritage in deployment**: the draws came after `done`, which the agent read as late. The engine is
  right (FAQ WILL OF THE FORGE: "After all cards have been played (meaning, after staging)"; `Phases._deploy_player_done`
  -> `Legacies.flush_deploy_hammerhaft`). The deploy equip prompt's INFO now says so for a seat with the legacy.
- **A move pushed on the way stops the plan** (`Core._pushed_on_move`; found on PR #35's setup boards,
  `test_console.TestConsoleRound3` seed 11). 'move to reach E7!' planned a 2.7" move to (-1.1,8.3); leaving the
  engagement drew a Cabra Mauler free hit whose Knockback pushed M1 1" to (1.5,8), where the engine ends the move
  (phases.lua `was_force_moved`, by design since 2026-05-26), and the plan went on to 'attack E7!', refused "out of
  range by 2.5"". The reach planner's distance was right (it names the free hits: "leaving its engagement draws free
  hits"); the plan ignored the push because an alarm at the unit's own menu never stops a plan. Now a move step whose
  mover has a `[moved] <unit> ... was pushed / was pulled` line in its events stops before the next step: "STOPPED
  before step N: the enemy acted against you: <alarms>; M1 was pushed during this move ...". A free hit with no push
  keeps the landing and the plan goes on as before.
- **A Dash leg is the rounded point the move check takes** (`AB.rounded_leg`; PR #35's boards,
  `test_console.TestConsoleRound3` seed 3). Reach promised M5 an attack after its free (Dash) move, and 'move to reach
  E2!' stopped "the free move (Dash) leg to (-1.2,5.8) is refused by the move check (exceeds speed)" while the menu's
  own free move offered (-1.2,6). The leg (`AB.toward`) ends at full SPD and was stored rounded to 0.1 (`r1`), the
  form core.py sends; a rounded point can lie past the SPD. Now the leg is the rounded point walked back toward the
  unit 0.1" at a time (up to 0.5") until `Movement.validate_move` takes it, and the paid leg is searched from there.
  Spec: `spec/s195_live_g3_combos_spec.lua` (12 bearings; k=0 failed before).
- **A forced step's added legs keep its '!'** (`Core._match_step`, 'move to reach' / 'move toward ... all'). With the
  Dash leg fixed, the seed-3 'move to reach E2!' went on to its second leg, added as a plain 'move -2.3,3.2', which
  stopped on an EXPOSURE stop the agent's '!' had overridden (and named it "step 2", the agent's 'attack E2!' being
  step 2). The added legs now carry the step's '!'.
- **'place near' avoids a point that boxes in an own unit** (`AB.place_near`; PR #35's boards, seed 11
  `test_place_near_lands_next_to_the_unit`, reached once the push stop above changed that game's path). It took the
  point farthest from the enemy, then the step stopped "closes in your M1 (no legal move once placed here)" while
  other points next to M1 boxed in nothing. Now, per ring, the points are tried farthest first and the first that
  boxes in no unit of the seat (`AB.deploy_closes_in`, the placed unit included) is taken; when every point does, the
  farthest is given with the words, as before. Points that box in nothing are picked exactly as before.

## Griza comparison fixes (fix round 4, 2026-12-19)

From the 40-game Griza comparison (arms b3p / h3p / b3a / h3a, `scripts/cache/seeker_runs/griza`). Tests:
`tests/test_fix4.py`.

- **The per-Seeker layer is off by default** (owner decision: per-Seeker hints and the guide / round card did not
  change the agent's play). `AGENT_BRIDGE_STRATEGY=1`, `serve --strategy` or `mcp_server.py --strategy` turns it on;
  `--no-strategy` / `AGENT_BRIDGE_NO_STRATEGY` are accepted and change nothing. General hints stay on. `summary` has
  `layers` (`general_hints`, `seeker_layer`). Details: `docs/dev/agent_hints.md`.
- **heal_burst named Deadly Bargain as a heal** (5 pilots). Cause: `data/card_effect_tags.json` tags `heal` on cards
  that return a unit from the discard (Deadly Bargain, Death Undone, Countess Morrida); the hint read the tag alone.
  `core.heals_on_cast` now needs the tag AND printed text where a unit recovers health.
- **pact_line's net left out an own carrier's -10** (h3p_s6); the guide and DECKS.md said "each side gains the other's
  cost (unverified)". Both now say each defeat scores as usual, and a carrier on either side costs its owner 10.
- **one_defeat_to_40**: any unit whose defeat reaches the win total (not only the cheapest); the own-loss fact is
  exempt from the round caps (`DECISIVE_HINTS`); a `deploy_place` prompt whose option text says the placed unit's
  defeat takes the enemy to 40 fires it too (h3p_s8 R8).
- **Orders**: `swift <card> if lethal | dmg>=N` is refused for a card whose only window is the attack's declaration
  (Rush of Salvation, Shifting Winds: the damage is not known there), naming `vs` / `if carrier | seeker`. A plan's
  `do not ...` step that is word for word one of an unseen prompt's labels (`do not ignore`) is no longer a generic
  step. `activate X` followed by `skill Spirit Master on S, T` stops before activating when the view says S is not
  engaged with T. A `move toward husk_N` stop says the distance is centre to centre and where the landing stands
  against the claim range. `summary` says what `acts` / `steps` / `wakeups` / `auto_answers` count.
- **Caldera's Fist in the replies** (the Lua S272 fields): BEST SHOTS / GAINS rows' `fist` / `kill_nofist` print
  "kill X% with Caldera's Fist used (N items on E1; Y% if not)"; the AT STAKE head says "(LETHAL if Caldera's Fist is
  used)" from `fist_lethal`, and the guard wakes the agent for it; `protected_hp_after_fist` goes into the absorb
  figure and stops an absorb order when the absorb saves the unit only without the Fist.
- **AFTER lines**: an answer followed by another unit's Last Wail inside the attack (b3a_s4) says "not settled yet"
  (and that the Fist may still add 2); a Distract answer's later hits in the same events (a spell's `[damage]` line, a
  second attack line) are said apart from the distracted attack (h3p_s8, b3a_s10).
- **ECHO across a Refresh**: a plan whose cast ended the round splits the cast's cost from the change after it
  (h3a_s8: "ECHO 4 -> 2 (spent 2: Pact of Demise), then 2 -> 12 (+10 after the cast: ...)").
- **EXPOSURE's second half** reads "next round (their next activations) there:" (rewritten in `scrub`, after
  `EXPO_HALVES`, which still reads the Lua words); goldens and reply budgets regenerated (the label only).
- **GAINS rows' `leaves_husk` and `rend_left_out`** (second view pass): a row whose move takes its unit off a husk it
  alone holds back ends "; its move leaves husk_6 to the enemy's claim (E2, E9): +10 at the end phase (the enemy 5 ->
  15)"; a row whose shown kill % leaves Rend out says "Rend 3 counted only there" in the bracket with the plain
  figure. The Distract / swift-window series sentence (AB.more_attacks) reaches the reply whole at each attack; core.py
  reads no attack count from it.

## Distract outcomes, conditional Resistance, Pact of Demise targets, move points and quiet-point wakes (2026-12-20)

From the Griza run 4 triage (arms b4p / l4p). Tests: `tests/test_griza4_triage.py`; specs
`spec/s273_view_griza4_spec.lua`, `spec/s273_dilemma_order_spec.lua`.

- **A target the Pact of Demise defeats anyway** (Lua `AB.pact_doomed`): while a Pact of Demise resolves (its frame
  on the ResolutionStack, the ally's defeat under way, its Last Wail included), the enemy it takes is counted as a
  pending defeat by RACE and by YOUR WIN BY DEFEATS (`AB.win_defeats` now reads RACE's totals, says "(the defeats
  still resolving counted)" when they differ from the raw totals, and offers no unit whose defeat is already under
  way as a way to win; both read `AB.pending_defeats`). Shot rows, GAINS, BEST SHOTS and `reach`'s look shots on
  that enemy carry `doomed` (rows: a text, with `v` and `ev` 0; look shots: true). core.py appends "; Pact of Demise
  defeats E1 anyway: attacking it gains nothing" to the GAINS, BEST SHOTS and `reach` lines; the passive-round stop,
  the PLAY line's trigger and `proxy_attack` ignore such rows. The cast's targets come from `AgentView.pact_cast`
  (`AB.note_pact`, from `on_spell_played`); it ships in the snapshot as public (a cast and its targets are
  announced), so the mirror, which sees no event, reads the same targets. It is not saved: a view rebuilt after a
  reload reads the board instead (the one enemy of the ally's rank or lower engaged with it), and only while the one
  ally in its Last Wail has not yet acted in it (asked about it, or at its grant's menu with the grant unused). Two
  such allies, two such enemies, or an ally that has acted (or whose defeat runs on): nothing is doomed. An enemy in
  its own Last Wail is not doomed either: it is already a pending defeat, counted once.
- **A defeat still resolving** (l4p s12 L89): RACE counts every unit whose defeat is under way (`_defeating`: the
  Last Wail is over, the mastery not yet paid) besides the units in a Last Wail, and the Pact's enemy. RACE's pending
  part says "with the pending Last Wail defeat counted: ..." when every one of them is a Last Wail, else "with the
  pending defeats counted (still resolving): ...". RACE DEFEATS lists no unit already counted there.
- **The `pact_line` note** names the Spirit's best Last Wail shot only on a target other than the pair's enemy (the
  Pact defeats that one anyway); with no other target it says "acts once first (Last Wail, up to 2 AP)" alone.
- **The point of a plan after a move**: shot rows, GAINS and BEST SHOTS carry `move_x` / `move_z` on a `via` "move"
  row (the attacker's point, or a Spirit Master's master's). core.py prints "(melee x2, after a move to (12.3,4.5))"
  in GAINS and BEST SHOTS and "(after a move to (12.3,4.5))" in the `proxy_attack` note. Rows without these fields
  print as before.
- **Husk denial by a charge or a move** (`AB.husk_deny`, l4p s15 R5 L103): a charge or move denies a claim only
  where the engine's Engagement reads the unit engaged with the claimer at its landing (Endgame.can_claim_relic
  refuses a claim by an engaged unit). A Reach charge that stops within its Reach but out of engagement (Epher,
  Reach 3, with no base contact free) denies nothing.
- **`threats <unit>`** builds that unit's side only. The other side's section is not built, and the reply says so:
  "ENEMY UNITS: not shown for one named unit ('threats' alone shows them)" (or "YOUR UNITS: ..." for an enemy unit),
  never "no unit can be attacked" for units it did not look at.
- **EXPOSURE's two parts are two figures, never a sum**: one part shown for two identical parts reads "each of this
  round and their next activations: ..." (a kill-plan step's landing: "each of ... there: ..."), and the note on
  enemies counted on several units ends "this round and their next activations are two figures, not a sum; heals,
  Protection between them left out". core.py's own merge of two identical halves (`_halves`, a rounded figure the Lua
  did not merge) uses the same "each of" words, then the "next round (their next activations)" label.
- **Husk denial by a charge from an engagement** (`AB.husk_deny`): whether a charger still holds the claimers it is
  engaged with now is read at the charge door's own landing, the point its engagement with the charged claimer is
  read at, not at the plan's rounded copy (spec 3c: the rounded point kept an engagement the real landing leaves).
- **A spell's cost is paid before the opponent chooses** (Dilemma of Fate; rules 7.3: spend the echo, then declare
  targets): a slot the other seat answers, or one that reveals a hidden pile (`Phases.slot_commits_cast`), is asked
  only after the payment; the walk waits in `Phases._deferred_walks` (closures: never shipped in a snapshot) and
  resumes from that slot once paid, every later prompt compelled. The caster can no longer see the choice and then
  cancel for free. S276 (owner, 2026-12-21): a look at the caster's own deck top and a die roll are held the same
  way, and the walk resumes only after the spell-played reactions and the counter window (a countered cast asks
  nobody); the cast line (`on_spell_played`) now comes at payment for every cast, so the line below is for an
  older game side.
- **Distract AFTER line** (b4p s6 L92 "M3 hp 3 -> 0 (lost 3)" after "it survives at 2"): the answered attack's roll
  line comes in the reply BEFORE the prompt, so every attack line on the unit in the answer's events is a LATER attack
  (`_after_split`; the b3a_s10 reading of fix round 4 took the first of them for the distracted hit, wrongly). The
  line starts with the distracted hit's own figure from the stakes (`after_reaction.damage`), names each later hit
  with its result, says a hit on a card another unit shares with that doubt, and a defeated unit is split too:
  `M3 hp 3 -> 0 (the distracted hit: 1 (a critical graze); then, in these events: 6 from a later attack (a critical
  hit))`.
- **Half-health Resistance** (Helm of Wrath, l4p s25 L36): when a unit's only Resistance is an attachment's whose
  printed text makes it "active only when unit's health is lower than or equal than half HP", the roll line's tail is
  `Resistance N applies` only when the unit's hp in the last view plus every heal of its card since that view (a
  `[heal]` line) is at half or less, `Resistance N off: above half health (Helm of Wrath)` when that hp less every
  damage rolled or dealt to its card since that view (roll lines and `[damage]` lines) is still above half, else
  `Resistance N applies only at or below half health (Helm of Wrath)`. The order holds because the console's game
  moves only inside a `decision` or `answer` request, whose reply carries every line logged up to its end: a view
  (also the one read when a plan ends with the turn passed) includes every line already delivered, and every line
  after it happened after it. The TTS mod's journal prints no `damage=` roll line, so no tail is written there.
- **`reach` husk line**: "(via (X,Z))" was the END of the last move (AB.reach_spot's last leg); it reads `first move
  to (x1,z1), the last ends at (X,Z)` from the view's `this_round.first` {x, z} (each move's end point is in
  `this_round.legs`), or `the last move ends at (X,Z): not a point for the first move` for a view without it.
- **Quiet points and damage with no roll** (b4p s18 L97): a quiet point the orders would pass wakes the seat (once per
  round, activating unit, cards and units; `swift X never` / `decline swifts` still pass) when the seat's Seeker or a
  relic carrier, alive at half health or less and not in a Last Wail, can be defeated this round by damage with no
  attack roll by `threats.unit_facts` (the no_roll class's lethal sources with a known amount; Persist not ready).
  Read from the last view and the enemy's public piles; the `deck enemy` read is its own (the hints' `_low_deck` cache
  is not touched), and the line names no lookup. The wake reads the public `deck enemy` answer whether or not the
  lookups switch is on, by intent: it is public information both arms can already ask for.
- **Notes**: `swift <card> never` on a card whose only window is an attack's declaration no longer says "activation
  starts included"; an order's cast of the last copy says a cancel at its next prompt keeps the card and the order.
- **`rules` without an apostrophe**: `rules Martyrs Vexillum` finds Martyr's Vexillum (a shell breaks on the
  apostrophe); `names_starting` ignores apostrophes too.

## Defeat figures: the husk a defeat leaves, damage with no roll, forced movement on a lone denier (2026-12-20)

From the Griza run 4 pilots' reports (`docs/dev/seeker_guides_framework.md`, "Griza, run 4"): dying carriers' husks
claimed in the same End Phase, Twin Flames / Liastrum Discharge finishing a low carrier at range, Knockback taking a
lone denier off its husk. Each is a fact on a line the reply already has, in its own figures. Tests:
`tests/test_defeat_figures.py` (real states: the recorded views and the game side's own `deck enemy` answers of
b4p_s18, b4p_s19, b4p_s10, b4p_s5, b4p_s24 and l4p_s19, in `tests/fixtures/defeat_figures_real.json.xz`); spec
`spec/s275_view_defeat_figures_spec.lua` (A6 and A7: every unit of l4p_s21's view 236).

- **The husk an own carrier's defeat leaves** (Lua `AB.husk_left`, `AB.husk_left_words`): who of the enemy can claim
  it at this round's End Phase, read by the view's own end-phase claim reads on a stand-in husk at the carrier's
  point, with the carrier taken off the board (its base and engagements gone, as after its removal): each enemy's
  `AB.husk_reach` (Endgame.can_claim_relic now, or its moves left along a legal path to claim range), then
  `AB.husk_deny` on those claimers (the carrier's side standing within 1" or engaging them).
  - Relic carriers only: a defeated Seeker that carries no relic leaves nothing to claim (the engine spawns a husk
    only for a relic: `Combat.lose_relic_on_defeat` calls `Endgame.spawn_husk` when the unit carries one; a Seeker
    returns to its Seeker zone).
  - A claim is denied only when the carrier's side can stop EVERY claimer, each by its own unit (`AB.deny_options`:
    a unit makes one of its `husk_deny` entries; a charge or a move-and-engage, the "one of these" entries, stops one
    claimer; standing within 1" of the husk stops them all). Else every claimer is named: `E1 or E2 can claim it this
    End Phase (+10) (M3 cannot deny them all)`. A denied claim reads `... unless M4 denies it` (one unit is enough;
    several that each could are joined by "or") or `... unless M3 and M4 deny them` (it takes both). A unit engaged
    with several claimers now holds them all, and one more with a charge or a move-and-engage that keeps those
    engagements where it lands (the engine's Engagement at the landing; spec A7b). The search is exact and bounded: a
    branch whose units left cannot stop as many claimers as are left is dropped, and past `AB.HUSK_COVER_CAP` (2,000)
    steps it stops and the words say `(M2 and M3 may not deny them all)` (spec A12).
  - On EXPOSURE, the kill figure's attackers spend their AP on it (its plan uses the AP left, as the kill % assumes:
    "if every listed enemy spends these attacks on it"): such an enemy claims only from where its attacks leave it
    (its point, or the plan's landing after a move or a charge; the deny read takes it there). One the kill does not
    need (the others' attacks alone kill at 10% or more) may walk there instead, named with the others' kill chance
    alone: `E1 (instead of attacking: the kill is then 36%)`. A ranged attacker that needs both shots from 10" away is
    not named (spec A8: Farsight Ambusher).
  - An enemy whose activation a Last Wail paused counts by its AP left at its speed, a straight-line bound the words
    say: `E1 (by straight-line distance, with its paused activation's AP left)`.
  - Everything is put back, and an abort is covered: in TTS a CLR exception can unwind past the read's pcall, so the
    read records what it writes first (`AB._husk_probe`: the stand-in husk in `State.husks`, the carrier it takes off
    the board, the memos it replaces; the attackers it puts at their landings are probe points) and every entry
    point's `AB.probe_recover` puts them back (the stand-in cannot live outside `State.husks`: `Endgame.can_claim_relic`
    reads it there).
  - EXPOSURE's `its defeat:` ends `, and the husk it leaves: E2 can claim it this End Phase (+10): swing 25` (swing:
    the worth, the owner's -10 floored at its mastery, the claims its defeat opens, the husk's
    `Config.RELIC_CLAIM_MASTERY_BONUS`; a floored loss is said, `swing 15 (you lose only 3 at your mastery)`, so the
    swing adds up from the printed terms) when all of these hold: the unit is a relic carrier, its kill chance this
    round is `AB.EXPOSURE_STOP_KILL` (10%) or more, and the claim is open (above). Where the unit stands the clause is
    read with the line; at a planned (probed) point (S341 step 12 R8: a stop at a charge's landing said "the game is
    level" where the husk it leaves took the enemy to 40) it is left pending (`_husk_lazy`) and read only where a
    reply shows it, a raised exposure stop (`AB.exposure_husk`), as reading it at every probed point cost 4-5x the
    exposure read (REVIEW12 L3). The swing is said only when the claim is open without any claimer that walks instead of
    attacking (it then goes with the kill % as printed); a claim open only through such claimers ends at `(+10)`, with
    the lower kill chance in their words (spec A11: two Farsight Ambushers, 99% together, 36% each alone). A Spirit whose defeat opens a Last Wail (`AB.wail_on_defeat`, the engine's own condition:
    the owner's Last Wail handler or Legacy skill, a Spirit subtype or Umberland Lantern's `spirit_type`, no offer made
    for the defeat under way, no other Last Wail live) reads `the husk it leaves where it stands (its Last Wail may
    move it first)`. The row carries the text only (no row field). A claim the seat can still deny, and a defeat at
    under 10%, are left out: with them the clause was on most carrier activations of the run-4 games (see Measured
    below). One held claim is said all the same: when the deniers that hold it are themselves at 10% or more this
    round (every one of alternative deniers; any one of deniers needed together), the clause reads `... unless M3
    denies it (M3 is itself at kill 99% this round)`, with no swing (run 5, seed 3: the only denier was at 100% and
    the enemy claimed the husk). The denier's figure is its own EXPOSURE (the same cached read; a unit being read is
    not read again, and nothing is cached while such a read is under way), so it may count attackers the carrier's
    figure counts too.
- **A relic carrier's Last Wail**: at the offer, the use option's text says a move, charge or shift moves where its
  husk drops, and the decline's says who can claim it where it stands; at the Last Wail action menu the INFO line says
  the husk drops where the action leaves it, and each move and charge option (its own point) and `end the grant`
  carry `its husk drops there: E3 can claim it this End Phase (+10)` (the same readings and words as above; when two
  or more points read the same, the words come off the options and the INFO line says them once: `at every move and
  charge point [and where it stands] alike: ...`),
  `... unless M2 denies it`, or `no enemy reaches its claim range this round by its moves now` (with a public effect
  that would get one there: `E5 with Liastrum Stride`). Never "safe": a card the view cannot see may still get an
  enemy there.
- **Damage with no roll beside the kill %** (core.py `_no_roll_tails`, on the quiet-point wake's read
  `_no_roll_risks`, both `threats.unit_facts`' no_roll class): for the seat's Seeker and relic carriers at half health
  or less, not in a Last Wail, with a lethal source of known amount (the enemy's echo covers it, the unit's defences
  and the card's limits do not stop it, Persist not ready), the unit's EXPOSURE line ends `; not in the kill %: Twin
  Flames (3) could finish it with no roll (+1 more)` (one source named, the rest counted); a unit no attack reaches
  gets its own entry, `M1: no attack reaches it, but Twin Flames (3) could finish it with no roll`.
  - The saves threats.py works out and the view does not measure are stated (`Core._nr_cond`): an ally's absorb
    (`saved_by`) `... with no roll unless M5 stays within 1"`, an area Resistance (`area_saves`) `unless it stays
    within 1" of M2`, Shielded (`shield_only`) `unless its Shielded 2 holds`, `(or another save)` when there are more.
    A source nothing saves it from is named first. The quiet-point wake names its sources the same way.
  - Once per unit per round unless the fact changes (`_nr_said`, set when the line is printed; the line printed again
    without it reads as unchanged, and a said "no attack reaches it" entry keeps its view key, so it is no "no enemy
    reach now" and no DEFERRED). A full view (`state full`) and a reconnect's full view carry the tails again.
  - On whatever the lookups switch says (public information either arm can ask for). Its trigger: `deck enemy` is
    read only while such a unit stands at half health or less, once per round and enemy public state, and the hints'
    and the lookups' read (`_enemy_piles`) reuses that answer, so a reply asks once. Not to be confused with the LOW
    HEALTH hint, which says only that the enemy still has such cards (no health or defence judged, inside the hints'
    round caps).
- **Forced movement on a lone denier** (core.py `_forced_tail`): an own unit's `only denier` trait (`AB.sole_denier`)
  ends `; forced movement can take it off: E4 Knockback 5` when an enemy unit that pushes or pulls on a hit can attack
  it this round (its EXPOSURE line's "this round" part names that enemy; a ranged attacker for a pull on a ranged hit),
  else `; forced movement may take it off: Amblis Transposition` for a source the view cannot place (a card the enemy
  may play, a position condition). From `threats.unit_facts`' forced class (in play, its Legacy, its deck less what is
  seen and its discard reuse; Heavy and an exhausted holder judged there); a unit card still in its deck is not counted
  (it does not attack this round). Nothing without the enemy's piles. `threats.sources` table entries carry `where`
  (the segment: "Knockback 5") for the name. Its own trigger, apart from the no-roll one: `deck enemy` is read when
  one of the seat's units carries an "only denier" trait in the view (the same one answer per round and public state),
  whatever the units' health and the lookups switch.
- **Byte-identical**: with no own Seeker or carrier at half health or less and no own "only denier" trait, the reply
  is byte-identical and nothing is asked (`test_c_has_its_own_trigger`, `test_nothing_at_risk_is_byte_identical...`).
- **Reply size**: a menu carrying the husk clause in its longest form, the no-roll tail and the forced-movement tail
  at once stays inside the `action_choose_action` budget (`test_reply_budget.TestDefeatFiguresBudget`: 6,610 of
  13,835 characters full, 2,265 of 12,854 for the update), and the three add at most 880 characters to the full
  reply and 550 to the update against the same reply without them (measured 728 and 404), so a clause that grows by
  a few hundred characters goes red.
- **Measured** on the 50 run-4 games (b4p / l4p, 1,017 own activations): the stored views and `deck enemy` answers
  replayed through the new core.py (the no-roll and forced-movement tails), and the console games replayed
  deterministically with the new view on the run's own engine (the husk words; all 9,476 answers of the 50 replays
  matched the recorded games). The husk clause on EXPOSURE: 72 prints in 20 games (1.4 a game, at most 12 in one),
  where the first draft, which also named claims the seat could still deny and defeats under 10%, printed 1,036
  (about one per own activation: noise, so tightened to the open claim at 10% or more this round). The Last Wail
  texts: on 85 of the 183 Last Wail offers and action menus (the carriers'). The no-roll tail: 42 prints in 25 games
  (0.8 a game, at most 4), 10 of them the "no attack reaches it" entry. The forced-movement tail: 64 prints in 22
  games (1.3 a game), 40 "can" (a Knockback or Pull holder that can attack the denier) and 24 "may" (Amblis
  Transposition); counting a unit card still in the enemy's deck added 16 prints and was dropped. The view's cost:
  three games replayed with and without these additions took the same CPU (135.6 / 134.8 s, 70.5 / 69.9 s, 94.1 /
  94.2 s). These figures predate the review's two fix rounds (the matching of deniers to claimers, the attackers' AP,
  the stated saves, the said entry kept; then the kill chance of a claimer that walks instead and the swing only
  beside a claim that goes with the printed kill %, a present engagement with one more charge, the bounded search):
  not measured again.

## Run 5's faults: what the pilots were told wrongly or too late (2026-12-21)

Ten games of Hard's Griza against the Normal bot's Polinore (run 5) and the pilots' reports named these; each was traced in
the records before it was changed. The figures' own changes are written where the figures are described (the kill
plan's turn order, `AB.exposure_stop`, menu EXPOSURE, "Defeat figures" above).

- **Kill plan.** The cumulative % assumed every step's unit alive at its turn. The note says so now, and a later
  step adds "; if M3 falls first: kill N%" (seed 6: a plan read 98% whose last step's unit was at 99% to fall
  before it).
- **A held claim whose denier is itself falling** is said in EXPOSURE (seed 3), and a carrier's or the Seeker's
  changed line at 10% or more is no longer held back at another unit's menu.
- **The exposure stop** judges this round and next round each on its own (seed 2: a plain move landed at 98% with
  no stop).
- **Spirit Master.** The target prompt says the Spirit must have the enemy in melee reach with the master's
  abilities (a Spirit's own Reach does not count); the combos sheet says the same for Griza (1 inch). The
  one-step form the view suggests has a comma, `skill Spirit Master on M1, E9`, and `step_targets` also reads
  the list without one. A step whose named targets leave its own target prompt open replies `STOPPED at step N's
  target (...)`, not "plan done".
- **Echo after a cast that pays before its cast line** (Dilemma of Fate, Mind Harvest: the opponent chooses
  first). `Core._paid_before_line`: when echo fell, only `activate` steps came before the cast, the open decision
  names the card and no other cast line of the seat is in the window, the line reads `ECHO 6 -> 3 (spent 3:
  Dilemma of Fate)` and nothing is left pending (it read "spent 3 by the steps before the cast", then
  "ECHO 3 -> 3 (net 0)").
- **A declined Distract** reads "the answered hit: N before its reductions (...)", not "the distracted hit".
- **Last Wail menu.** Husk words that are the same at every move and charge point are said once on the INFO line.
- **Deploy points that exclude each other.** One line under OPTIONS names each clashing pair once: `NOT TOGETHER
  (bases overlap): 1 with 4,16,20; 2 with 16,18,20` (`not_together_line`; cut at 300 characters with "(+N more
  pairs)"). On the 26 recorded run-5 deploy menus the line is 70 to 315 characters (mean 189). The old `OVERLAPS:`
  line and its label pattern, dead since round 15, are removed.
- **Not faults.** Fang of the Damned's heal after a Distract (the owner's ruling: a hit reduced by Distract is
  still a hit); the grazes in the kill % (an exact distribution over the result classes).

The orientation hint `melee_vs_ranged` that came from the same games is in `agent_hints.md`.

## The faults of four sets: Griza run 6, Londriel, Auric twice (2026-12-22)

Forty pilot reports triaged against the game records: 29 faults and 35 gaps fixed, in `lua/agent_view.lua`,
`core.py`, the handbook and deck guide, and three engine message texts. Nothing changes what the engine does or how
the scripted bots play. Built by three agents on separate files, reviewed by three others (35 findings, all
fixed), then checked by a verifier that put each defect back on a copy of the repo.

- **Caldera's Fist.** The prompt says "your legacy" on the seat's own attacks. Its stakes add the Rend due after
  the hit (`st.rend`, and `st.rend_lethal` when only the Rend makes it lethal; `st.lethal` is the hit alone), and an
  option that destroys the attacker's only source of Rend or Relentless says so. An unprefixed option is the
  attacker's item only when the attacker is the prompt seat's own unit.
- **Dash.** A unit with its free move open is credited with the move and two attacks in reach, kill plans and
  exposure. The two-leg `move to reach` judges both legs before sending the free one, and the second leg carries
  the reach target, so the plan no longer spends the free move and then stops.
- **Stops.** The "ends engaged: free hit" stop is dropped only for the moving unit's own melee attack on that enemy
  when it keeps the AP for it. A typed point at a granted move gets the same checks as a listed one, without the
  free-hit stop when the grant forbids retaliation. A cast that names its targets in the step now meets the target
  row's stops.
- **Two-target casts.** `cast Rebounding Throw on M2, E1` answers each single-target prompt in order. A prompt that
  takes several targets at once (Lua marks it `multi`) still gets them together.
- **Typed forms.** `skill Pray 3` finds Pray. Grant reach rows are labelled `move to reach E1 melee` and are
  selected by their `reach_target` and `reach_kind` fields.
- **Figures.** A damage-preventing ward counts against the active enemy's first swing only. Spell Strike is kept
  for free hits and retaliations in the current activation and left out for a later one. Rend is not claimed on
  retaliations or free hits. The deck clock says win or lose at 40 and ahead; Call to Arms with no item in the deck
  takes nothing.
- **Messages.** A spell cancelled under Reversion says the card returns to its owner's hand. Rush of Salvation's
  absorb line says the figure is before the absorber's own reductions.
- **Guides.** The deck guide writes a levelled skill as "Pray (level 3; 1 AP)". The handbook gains one line each on
  items, the charge, Decaying and the exposure stop; its byte cap is 28,450.
- **Names.** The start line reads "against the Normal bot"; the connector's own text says "the built-in bot" where
  it said "the Hard bot".
- **Not built.** Warding Insight when Ark's Vision draws the card it looked at: the engine places the next top card;
  the owner has not ruled.

Tests: `spec/s278_view_faults_spec.lua`, `s278_view_gaps_spec.lua`, `s278_view_review_spec.lua`,
`s279_message_text_spec.lua`; `tests/test_faults7.py`, `test_faults7_review.py`, `test_faults7_docs.py`. The
recorded goldens were re-recorded (`record_fixtures.py golden`); only the 24 NOT OFFERED lines changed.

## The faults of the Griza baseline on the fixed build (2026-12-22)

Run 7 (Griza against the Normal bot's Polinore, seeds 1-10) triaged against the game records, and three reports from
later games checked. Text and plan handling only: nothing changes what the engine does or how the built-in bot plays.

- **F2, the no-roll entry.** Was: a 1-hp carrier's "no roll" tail said on its attack line silenced the bare "M1: no
  attack reaches it" that replaced that line after a move. Now: the entry keeps ", but Liastrum Discharge (2) could
  finish it with no roll" (said once per form, round and fact).
- **F3b, the Arcane discount.** Was: Liastrum Discharge's printed 3 against the enemy's echo 2, so no warning; it was
  cast for 2 on Starcast Halls. Now: a channel counts 1 cheaper while an enemy unit still to activate can stand on
  Arcane terrain (the full view's terrain is kept), said as "if cast on Arcane terrain (E4 can reach Starcast
  Halls)".
- **F4, the quiet-point guard.** Was: it woke only for an attacker with a 10% kill chance of its own, so Griza went
  13 -> 0 with Somber Surrender passed. Now, in an enemy activation, the Seeker or a relic carrier is at stake when
  it has lost health since that activation began (any damage, any source, even from a unit that cannot attack it:
  the view's damage record now notes the unit whose activation was under way, `AB.lost_this_activation`), or when
  it is at half health or less and the unit activating can attack it, or at the 10% bar as before. In the seat's
  own activation: when the enemies still to act together reach 10% this round. The first version woke for any
  Seeker or carrier the unit activating could attack, at any chance (the review: an estimated 26 to 36 wakes over
  the ten games, against 2); `s172_round18c_spec.lua`'s full-health Seeker under 10% holds nothing again. It covers
  b7p_s7 R8 (Griza hit 13 -> 9 -> 6 -> 3) and l9p_s16 (the two Liastrum Discharges hit her in that activation).
  Re-estimated on the ten games' records (the game record's `uact` and `dmg` rows; reach by a straight-line bound,
  so an upper bound): 23 wakes, about 13 from the damage rule and 10 from the half-health rule, plus the 10% bar's
  2. The half-health rule wakes once per enemy activation while the unit stays low (b7p_s3 R6: Griza at 7/14,
  five activations in a row).
- **F6, ranged reach.** Was: "10" (10" after one move)" for an activated shooter. Now: "(exhausted: no move this
  round)", or "(no move before its attack this round)".
- **F7, Last Wail moves.** Was: a unit acting through its Last Wail was stopped for leaving a husk's 1" and shown its
  landing exposure. Now: neither, since it is removed right after the action.
- **F16, the board edge.** Was: "the straight line is blocked: destination off the battlefield" for a goal inside
  the board. Now: "the goal point puts the base over the board edge (base 1.2")".
- **F17b, the detour stop.** Was: the progress clause said twice. Now: once.
- **F25, Distract after-lines.** Was: "4 from a later attack" for the attack whose own reaction prompt was open in
  the same reply. Now: that attack's damage is not counted until it lands. The open prompt holds the last attack
  line back only when it is a distract or damage_absorb prompt on that unit, or a swift reaction at an attack's own
  hit_scored / damage_about_to_be_dealt window on it (the stakes name its attacker), and never when the stakes name
  a source (a spell's damage). The first version held it back for any `swift_reaction` naming the unit, so damage
  that had landed was dropped: Retribution's damage_suffered window, an attack_declared window before the next
  attack's roll, a spell's damage window.
- **Gap 1, a blind `!`.** Was: a `move toward ...!` sent before any stop was shown walked a 1-hp carrier round a
  26.4" detour to 16.3" from the goal (12.4" before). Now: such a step stops once when it ends farther from the goal
  in a straight line, with the stops the `!` overrode; the same step sent again goes. The stop says "no stop was
  shown for this 'move toward' this round" (it said "written before any stop was shown", false when a stop had been
  shown for another form of the same goal, a plain `move X,Z`).
- **Gap 3a, summed no-roll damage.** Was: only one lethal source was named. Now: when none is lethal alone, "up to N
  damage (Liastrum Discharge x2 from its discard, its echo 8)": the copies its discard reuse reaches, within its echo
  and one channel per activation it has left (rules 7.1; the unit active now counts while the view says it has
  played no channel this activation, the new `channel_played` on its row). The Arcane discount counts for at most
  one channel per enemy unit still to act that can reach Arcane terrain (the first version gave it to every channel
  once any one unit could: with one piece only E4 reached it said "up to 5" where one copy, 3, is the most). **The
  recorded case is NOT caught:** b7p_s4 R5's damage came from casts out of the enemy's hand, which is hidden and
  never summed; at that state the sum gives one discard copy (2, +1 Empower Spell = 3 against her 5) and says
  nothing. What it does catch: copies the enemy can replay from its discard (Runefold Acquisition) that together,
  within its echo and its channels left, reach the unit's health.
- **Gap 11, HUSKS.** Was: "nearest: you 1"" for a unit just outside deny range. Now: "you 1.04" (not within 1":
  denies nothing)", or "no line of effect: denies nothing"; no note when another unit of the seat's is within 1"
  with line of effect (it denies).
- **Gap 14, the swap source list.** Was: units left out with no reason. Now: "NOT LISTED: M1 (already swapped Feral
  Gauntlets this deploy phase) (rules 4.2: each attachment may be swapped once per deploy phase)".
- **Gap 26, Pact of Demise.** Was: the target named the enemy's reclaimers only. Now: it adds "none of yours can deny
  it" or "M2 could still move within 1" of it to deny it"; a unit within 1" with no line of effect is said so ("M3
  within 1" of it with no line of effect and no move left", or "(within 1" now, no line of effect: it must move)"),
  never "none within 1"".
- **Report a (b9p_s16), the second channel.** Was: "cast Dilemma of Fate (costs 3, echo 0)" after the first Dilemma
  was paid with Soul Sacrifice. The engine refused it for the one channel per activation (rules 7.1; Somber
  Surrender, a swift, was not cast in that activation). Now: the engine's own reason, "already played a channel this
  activation". A card the engine allows that the menu still does not offer gets one line ("the engine allows it now,
  but this menu does not offer it"); one with no target now keeps its own NOT OFFERED line, never an echo price.
- **Not faults.** Items 9, 10, 12, 13, 15, 17a, 19a, 20, 21, 22, 29, 31, 32, 33, 34, 37, 40, 44 and 45 of the
  triage (the replies said it, or the rule says so). Item 38: the kill plan's 70% is two units' swings together
  (M2 8.5 + M3 8.2 mean on hp 16), where GAINS shows each unit alone.
- **For the owner.** Report c (p8g_s5): the agent's reaction spell killed the attacker in the swift window, and the
  attack's damage still landed. The FAQ (WILL OF THE FORGE follow-up: an attacking unit that is defeated deals no
  damage; REBOUNDING THROW: a defeated attacker's attack does not resolve) says it should not. The engine was not
  changed then; S284 (owner, 2026-12-23) changed it: such an attack now deals no damage (`Combat.attacker_fallen`,
  `docs/decisions.md`). Item 41 (Last Wail on Griza herself) is a rules question too.

Tests: `spec/s281_view_faults8_spec.lua` (F4, gap 11 and gap 26 on the recorded positions of b7p_s7 R8, b7p_s6 R4
and b7p_s3 R7; the header says which cases stand on invented positions); `tests/test_faults8.py` with
`tests/fixtures/faults8_real.json.xz` (the recorded views, `deck enemy` answers and move replies).
`s172_round18c_spec.lua`'s X1 case is back to the original (a full-health Seeker under 10% holds nothing).

Fix round (review, same day): F25's swift windows, gap 3a's Arcane count and the active unit's channel, F4 narrowed
(above), the gap 3a bullet made honest, and the review's test gaps closed: F7's two exposure filters, hand copies
never summed (the old case could not fail), swifts not discounted by Arcane, Arcane inside the sum, F25's prompt
type and unit checks, item a's engine-valid guard, gap 26's moves-left and Last Wail exclusions, F6's active unit
(exhausted by the engine at its activation start, yet with AP left it can still move before its attack: not
labelled exhausted). The review's mutation list, run again on a copy with its texts moved to the fixed lines, plus
this round's own: every row red. `HANDBOOK.md`'s quiet-point sentence says the narrowed rule (bytes kept under its
cap by shortening a few other phrases of that bullet). The recorded goldens were re-recorded after the round and
came out byte-identical: they replay `wait` replies with a busy game, so none of these paths is reached.

## The husk forecast counts units that can still move in (2026-12-23)

What was wrong: the RACE line's "after those claims: N" counted only the units that can claim a husk now. The units
the HUSKS line lists as "in claim range after moves" entered no total. In three recorded games of the Griza run 10
the enemy moved a second unit to a husk in the same round and claimed twice: forecast 31, End Phase 41 (game over);
forecast 36, End Phase 56 (a denier fell first, then two claims); forecast 20, End Phase 30. The line also printed
one unit against two husks under "+10 each" ("husk_1 by E4; husk_5 by E4"), though a claim equips the relic and a
relic carrier cannot claim, so one unit claims one husk; the line contradicted its own total.

What the line shows now:

- A unit that is the only claimer now of two or more husks is said once: "husk_1 or husk_5 by E4 (one claim)".
  Every other shape keeps its wording.
- After "after those claims: N, needs M": "; if units in claim range after moves also claim: up to N2" (for your
  side "if your units ..."), printed on its own when no claim is open now. It is shown only when the units in claim
  range after moves add a claim to the claimers now (a deniable claimer now counts on both sides of that
  comparison), and never at setup, in the End Phase or once the game is over (the view's phases `setup`,
  `end_phase`, `game_over`; `deploy`, `refresh` and `action` show it).
- " (40 or more: the game can end this End Phase)" follows when N2 is 40 or more and strictly above the other side's
  total now (its total as the "after those claims" figure bases it, pending defeats counted). It is never compared
  with the other side's own optimistic figure, so both sides can carry it at once: either could end the game.
- The figure is the side's total plus 10 for each claim in the largest matching of units to open husks, one unit per
  husk, over the claimers now and the units in claim range after moves, every open husk counted (one with no claimer
  now, one deniable now). It is an upper bound: it ignores denial and what the unit's owner chooses to do. Pending
  defeats (a Last Wail) are counted as the "after those claims" figure counts them.
- Left out of it: a unit with no moves left whose only refusal is no line of effect to the husk (it cannot claim
  whatever happens), and, on your own side only, your units at a husk that an enemy unit stands within 1" of now
  (the HUSKS line names that denier). The enemy's side stays a full upper bound. The HUSKS line's "in claim range
  after moves" list is unchanged.
- The last-round claims note ("the most you can claim: ..., the enemy: ...") counts the units in claim range after
  moves at a husk that also has a claimer now, from the same lists, so it agrees with RACE (b10p_s28: the enemy 2,
  not 1). It still leaves out a claim now that can be denied, as it did before.

On the three recorded boards: enemy up to 41 with the 40 warning; up to 30; up to 46 (two open husks, so at most two
claims; the 56 came from the denier's defeat first, which this figure does not forecast). On the third board your own
side shows no figure: your only unit that could reach a husk would reach husk_6, where the enemy's unit stands now.

`lua/agent_view.lua`: `husks()` adds `could_mine` / `could_theirs` (the mixed `could` stays); `AB.race` adds
`after_moves = { mastery, need, claims }` per side. `scripts/agent_bridge/core.py`: `_race_line` renders both and
`_hint_last_round_claims` reads the same lists. The STATS "only denier" text (`AB.sole_denier`) is a separate Lua
helper and keeps its wording. Tests: `spec/s282_race_after_moves_spec.lua` (the three boards rebuilt from the
recorded positions, terrain left out; the header says what else differs) and
`scripts/agent_bridge/tests/test_race_after_moves.py` (the recorded race fields).

## The table narrates what the agent is doing (2026-12-23)

While the Hard opponent decides, the thinking line on the table says what it is doing, in place of the plain
"Blue (Agent) is thinking... 0:12": for example "Blue (Agent) is weighing an attack... 0:12".

**Planning** at the start of a game (in a TTS game with the plan on: under the planning step's heading, below) reads,
in the order measured on 8 recorded games: "is checking its notes from earlier games" (`lessons`, about 5 to 7 s in;
true also when the matchup has no notes yet), "is studying both decks" (`plan material`, about 7 to 10 s in, shown at
least 2 s), then the setup plan's line (`setup_write`) from the moment the material is read at the planning step
until `plan setup` is stored, then one chat line "Blue (Agent) has its setup plan." and the line goes on to the next
activity (or the plain line). The game plan, at the first deploy decision, reads as `plan_write`, and once stored
gets its own chat line, "Blue (Agent) has its game plan." (once a game, `AL.game_plan_told`); the round check
from R2 as `plan_check`; an amend or a rule change as `plan_amend` (the words are in `AL.NARRATION`).

- **The connector** keeps one activity key, set as each command of the agent arrives (`session.activity_of`, called
  from `Session._locked_call`, the one path of the CLI and MCP calls), with the time it was set:

  | key | set by |
  |---|---|
  | `decks` | `plan material`, `deck` (`state` detail `deck` / `deck enemy`) |
  | `lessons` | `lessons` (a read) |
  | `setup_write` | `plan setup <fields>`; and when a `plan material` call returns at the planning step (after `decks` has gone out in a reply) |
  | `plan_write` | `plan game <fields>`; and when a `plan material` call returns anywhere else |
  | `plan_read` | `plan`, `plan setup` / `plan game` with no fields |
  | `plan_check` | `plan keep`, or an act whose leading steps are `plan keep` only; a `wait` or an `act` whose reply holds the round check block (`GAME PLAN CHECK (`) |
  | `plan_amend` | `plan amend <field>: <text>`, `plan rule ...`, or an act whose leading plan steps include one of them |
  | `board` | `state`; a `wait` or an `act` whose call handed the agent a decision (set after it returns) |
  | `attack` | `odds`, `kill-plan` |
  | `threats` | `threats` |
  | `distances` | `reach` |
  | `husks` | `husks` |
  | `card` | `rules <card, skill or relic name>` (the card text lookup), `combos` |
  | `rules` | `rules <anything else>`, `handbook` |
  | `move` | `act`, `plan skip` |

  Any other command sets none. The key is kept and sent only on the agent's turn: a decision of its seat open (the
  adapter's `cur_open`) or its answer on its way (`_in_flight`); a lookup on the player's turn sets nothing, and the
  last key is dropped when the turn ends. Every `/poll` reply but a bye then carries `activity` {key, age_s}, and
  `plan_done: true` once, in the first reply after the setup plan is stored, with `plan_stage` `setup` (once per plan
  book: a new game's book may say it again; it also ends `setup_write`). The game plan, once stored, is told as
  `plan_stage` `game` alone (an older mod ignores it). A held poll returns early, as an idle reply, when a new activity is
  set, at most once a second (`ACTIVITY_GAP_S`); it leaves the loop only while nothing is queued, so an answer or a
  query is never lost or sent twice, and the `got` re-send, the write-backs and `moved_on` work as before. A post of
  another Lua VM and a link before pairing get none of it; a new game starts without the old activity.
- **The mod**: the words live in one table, `AL.NARRATION` in `lua/agent_link.lua`; edit them there.

Three limits:

1. **No game content.** The key is one of the fixed words (`ACTIVITY_KEYS` in `http_adapter.py`; anything else
   is dropped): never a unit, a target, a card name or any text.
2. **Two seconds.** An activity is shown for 12 seconds after it was set (the age the connector sent plus the time
   since the reply arrived; over 1,313 recorded calls the median gap between the agent's commands is 6.5 s, p90 12 s).
   The setup plan's and the game plan's lines stay until another key replaces them, `plan_done` arrives, or 90
   seconds pass
   (`AL.NARRATION_STICKY_S`). A line, once shown, stays at least 2 seconds before another replaces it, and only the
   latest waiting activity follows it.
3. **The plain line is the fallback.** No fresh activity, an unknown key, an older connector (no `activity`) or an
   older mod (it ignores the field) all give the plain "is thinking..." line. The not-paired, bridge-lost, no-answer
   and game-over lines keep their priority, and the clock counts the whole wait as before.

The "has its setup plan." line is sent at most once: the flag goes out in one poll reply, and a reply lost on the
network is not sent again. The mod's memory of it (`AL.plan_told`, by game id) is not saved with the game; after a
load the connector does not send it again for the same plan, so the line does not repeat.

Tests: `spec/s283_agent_narration_spec.lua`, `scripts/agent_bridge/tests/test_narration.py`.

## December 2026 FAQ, batch 2: view text (S289)

What the agent's view says differently (`lua/agent_view.lua`; rulings in `docs/decisions.md`):

- **A counter window** (`swift_reaction`, window `spell_play`): "THE ENEMY IS CASTING <spell> (<type>, <cost>); its
  targets are not shown in this window" -- the window's context carries no targets (FAQ pp27-29); they are still
  chosen before the payment.
- **Last Wail**: the DEFEATED trait and the `last_wail` prompt say a retaliation never defeats the Spirit again: "a
  free hit BEFORE its action ... leaves it at 1 health and it finishes the action and its attack"; a free hit on a
  Spirit acting through Last Wail is never LETHAL in an attack's answers (FAQ p26).
- **Rend**: no Rend is "due after" a hit any more (`AB.rend_due` and its readers are gone); a Rend is inside the second hit's damage
  (`AB.rend_in_hit`, from the attack result's `riders`), the defence model reduces it with the hit, and a Caldera's
  Fist option on the only Rend item says "the Rend N in this hit's damage is lost with it" (ATTACK p12).
- **A redirected attack**: the declared window's state reads "REDIRECTED onto this target by Shifting Winds ... a
  Shifting Winds of yours may redirect it again, 6 inches from this target" (FAQ p30).
- **Two new swift steps**: "the enemy's channel is paid and past its counter window, before it resolves" and "an enemy
  declared a charge, before it moves; a charge you make impossible ends" (For Hate's Sake, FAQ p25).

## December 2026 FAQ, batch 3: the ordering prompt and view text (S290)

- **New prompt `defeat_effect_order`** (FAQ p51: one defeat triggered your effect and the enemy's, you hold the
  initiative): two rows, each saying what the order means -- "Back for More first: your Back for More window opens
  first (the unit you bring back stands in the defeated unit's place when the enemy's Death Throes then deals its
  damage)" / "Death Throes first: ...", or the Liastrum Transmuter / Last Wail pair; the answer is the seat whose
  effect goes first. Hand-gated (`AB.HAND_GATED`, `scripts/agent_bridge/core.py` `HAND_GATED_FALLBACK`): the opponent's
  answer is never told. ASKED text in `core.py`.
- **Trample Through**: the "NO legal point ... passes over" note names the resolver's swept-base test (a unit counts
  when the shifting base crosses any part of its base), no longer a 0.5" line (batch 1, FAQ p32).

### The planning step (2026-12-23)

Owner, 2026-12-23: "The terrain placement prompt should not show up if we're waiting for the agent to write the
plan, it should go into agent planning its move immediately. It should also say above a general 'Agent is preparing
its game plan, please wait' or something like that, during entire planning phase."

With the connector's game plan on, the agent plans in a step of its own at the start of the game, before anyone's
first prompt. Until it ends the human has nothing to answer.

- **When.** After Start the Game (`setup_ready`), when both decks are loaded: `Phases.start_game` asks
  `AgentLink.begin_planning` just before it enters placement (the terrain-order roll). The step is one decision of
  the agent's seat, type `agent_plan` (`AL.PLAN_STEP`); its continuation enters placement. A reload re-raises Start
  the Game as before (Flow class C), and the step is not saved.
- **Only when the connector has the plan on.** Every `/hello` reply of a connector with the plan on says
  `game_plan: true` (`HttpAdapter.plan_on`, set by `Session.start_mod_game` from the Core's switch). With the plan
  off, or an older connector that says nothing (any value but `true` counts as off), no step is raised and the game
  starts exactly as before. No step either when the link is not paired at Start, when the seat is no longer the
  agent's, or when this game's "has its setup plan" line was already said (`AL.plan_told`).
- **What the player sees.** The prompt bar shows two lines:

  ```
  Blue (Agent) is preparing its setup plan, please wait
  writing its setup plan... 0:12
  ```

  The second line is the agent's usual line without the seat and without the leading "is" (owner, 2026-12-23: under
  the heading "is ..." read as a broken sentence): the narration with the clock, or "thinking... 0:03", "the agent
  bridge is not answering (0:40)", "no answer for 1:30") without the seat named again. The HUD hint line shows the
  heading alone (never "is placing terrain"; after Switch to Normal it no longer names the agent). The turn strip reads
  Blue's turn (`agent_plan` is in `UI_Engine.TURN_OWNER_TYPES`, as the mulligan). No button. Before it, the human's
  Start the Game prompt says so when Start will raise the step (`AgentLink.planning_wanted`): "SETUP READY — Decks
  loaded. Start the Game: Blue (Agent) prepares its setup plan first, then you roll for terrain order." (short enough
  for the bar's two lines: the first wording was cut off in the live check; unchanged in every other game). The bar is global XmlUI with no seat restriction
  (`visibility` ""), so in an online game every seat sees the same two lines. After the step the agent's turns read
  the one-line narration again.
- **What the agent sees.** Its first decision is `agent_plan`, handed by `wait_for_turn` like any decision (the CLI
  pilot and the MCP tools alike; `wait_for_turn` keeps its meaning). Each time it is shown it carries
  `game_plan.setup_step_line` (2026-12-24: the step is the SETUP plan's; the game plan comes at the agent's first
  deploy decision of R1, below):

  ```
  GAME PLAN: the game waits for your setup plan: nobody plays until it is stored. Read `lessons`, then `plan
  material`, then write it in one command: `plan setup` and one field a line (bid: max <N>, corner:, r1:; terrain:,
  husks: optional); the game starts once it is stored (then call wait). `plan skip` starts it without one.
  ```

  (one line; "`lessons`, then" only with the lessons on). A second `wait` while the step is open replies with that
  line alone (never "answer it with act"), or the stored line below once the plan is stored. `plan skip` outside
  the step replies "plan skip: no planning step is open now (there is one only at the start of a TTS game, before
  anyone's first prompt)."; `plan` usage lists `plan skip`. Its one option is never answered for the agent
  (`core.NEVER_AUTO`; the mod sends it unmarked, and a body marked `forced` would not be answered either). An `act` on it sends nothing and replies
  `game_plan.SETUP_STEP_ACT_STOP` ("GAME PLAN: nothing was sent: the game starts once your setup plan is stored
  (`plan setup` ...) or skipped (`plan skip`); then call wait."). `plan skip` answers the step with its option (an
  act: the reply is the next decision) and skips the setup plan only; it does not count as the setup plan's first
  act stop. With the setup plan stored, both reply `game_plan.SETUP_STEP_DONE_LINE` ("GAME PLAN: your setup plan is
  stored: the game starts now; call wait.").
- **How it ends.**
  1. The setup plan stored (2026-12-24; before, the third part): `Session._narrate_after` calls
     `HttpAdapter.note_plan_done` as before. It also closes the
     step on the connector's side (the agent's next wait waits for its next decision) and remembers the game whose
     plan is stored. The next poll reply carries `plan_done`; the mod says "Blue (Agent) has its setup plan." once
     and answers the step ("start"), and placement begins. While the step is up, each `/poll` says `planning: true`;
     a connector with this game's plan stored says `plan_done` again, so a lost reply does not leave the step up. A
     step sent again after the plan is stored (a re-send, a re-pairing) is not opened for the agent; `plan_done` is
     said again. A step handed to a Core whose plan is already complete (a connector started again) tells the table
     again too, only for the wait or act that handed it or while it is the open decision: a plain wait later says
     nothing (it would wake the mod's held poll each time).
  2. `plan skip`: the agent's answer, delivered as any answer.
  3. No `plan_done` for 90 s: the "Keep waiting / Switch to Normal" popup, with its own first sentence ("Blue
     (Agent) is still preparing its setup plan (1:30).", then the usual two choices). "Keep waiting"
     offers it again 90 s later; "Switch to Normal" hands the seat to the Normal bot, whose answer to `agent_plan` is
     "start" (`Bot.GENERIC`), and the game goes on.
  4. A lost link: the existing handling (the second line says the bridge is not answering; the popup at 90 s). A
     refused token forgets the connector's switch (`AL.plan_on`); a re-pairing whose hello says the plan is off ends
     the step at once and the game starts (the agent plays from its first real decision).
  5. The mirror cannot build the step: the built-in bot takes it, as any decision the bridge could not build, and
     the game starts without a plan.

  Left as is: a reply that carries both `plan_done` and the agent's `plan skip` answer ends the step on `plan_done`
  and the answer is then refused as no longer pending (rare; the game starts either way). A reload after the step,
  with Start pressed before pairing again, starts the game without the step; the agent's Core keeps its plan.
- **Headless games and `--two-seats`.** There is no table and no `AgentLink` link in a headless game (the play
  console, `serve --two-seats`): `begin_planning` raises nothing, and recorded games are byte-identical. There each
  seat plans at its first decision as before. The mod has one agent seat (`AL.SEAT`), so a TTS game with two agent
  seats does not exist yet; the connector side keys on the decision type alone and needs no change for a second seat.

Tests: `spec/s285_agent_planning_step_spec.lua`, `scripts/agent_bridge/tests/test_planning_step.py`.

## The faults of runs 10 and 11 (2026-12-23)

Griza runs 10 and 11 (the pilot reports triaged against the game records). Text and plan handling, plus one engine
ruling (Warding Insight, below); nothing changes how the built-in bot plays.

- **Events cut with no mark (items 5a, 13).** Was: only the last 25 event lines, so after a long enemy turn the
  answered attack's own roll, deaths and hits were gone. Now: past 25 lines, 25 are kept, chosen by rank and the latest
  first within a rank: defeats, claims, relics and mastery (an enemy answer line only for those); your own bridge notes
  ("(place at 3,4)", "(move to reach ...: ... AP)"); the lines about your units (by code, or by card in a roll or cast
  line) and your own actions; then the others. A first line says "(N of these M event lines not shown (25 kept, chosen
  in this order ...): 'state events' lists them all)" (a new `state` detail: the whole of the last EVENTS block).
- **A later graze quoted at its rolled damage (item 5b).** Was: "2 from a later attack (a graze)" for a graze Phasing
  made 0. Now: the damage dealt is quoted, with what reduced it when the line says it ("3 from a later attack (a hit;
  rolled 4, 3 after Shielded)"); a hit reduced to 0 is no later damage.
- **"answer 'skip terrain' to confirm" (item 8).** Was: said whenever the opponent skipped, though the option is
  listed only when no piece of yours fits. Now: said only when the decision lists it; else "'skip terrain' is not
  listed: a piece of yours still fits, so place a piece to continue".
- **The on-activation heal preview (item 11).** Was: "hp 2 -> 4" for Griza with Tear of Gold (the heal was 2 -> 5).
  Now: each heal goes through the engine's own heal pipeline (`on_heal_amount`, where Empower Healing and any other
  bonus add), the bonus named ("+2 (+1 Empower Healing)").
- **Rush of Salvation (item 4).** Was: offered when no ally could land; "nearby" never defined; landing rows silent on
  engagement. Now: not listed only when the card's own ally check (slot 1's candidate filter, which refuses only on
  proof: beyond twice its SPD plus the nearby slack, no SPD, or boxed in by bases, `Spells._rush_enclosed`) refuses
  every ally ("NOT LISTED (castable, but of no use now): cast Rush of Salvation (no ally of yours can end nearby M5
  ...)"); when the view's probe (rings round the defender and the engine's landing sample) finds no point but some ally
  is not proven out, the cast stays listed and its row says "the view's probe found no landing point nearby M5 ... the
  cast is legal and the drop's full search decides"; the landing prompt says
  "nearby = within 1" of the defender, rim to rim, and in line of effect" and the ally's 2x SPD; each landing row
  says "(ends engaged with the attacker E3)" or "(not engaged with the attacker E3)".
- **A win line that cannot happen this round (item 10).** Was: "YOUR WIN BY CLAIMS ... with E1 10 Seeker -> you 40
  (E1 not attackable this round)". Now: a claims-plus-defeat line needs an attack on that unit this round, and its
  heading is "YOUR WIN BY CLAIMS PLUS A DEFEAT". A defeat line keeps S189's listing of a defeat no unit can attack this
  round ("(E1 not attackable this round)"); when no listed defeat can be attacked this round (and no claim line is
  listed), its heading is "YOUR WIN BY DEFEATS IN A LATER ROUND (none of these can be attacked this round)".
- **'move to reach' spending the free move and a paid one (item 14).** Was: both legs sent, then a 2-AP skill was not
  legal. Now: the AP of each leg and the AP left are said ("the free (Dash) leg 0 AP, then a move 1 AP: 2 AP -> 1
  left"); a later step of the plan whose cost (the menu's own, or the engine's flat costs) no longer fits stops it
  before anything is sent ('!' sends it).
- **Last Wail (item 12).** Was: retreat rows for a unit removed right after; "charge E2 (no line of sight to target)".
  Now: no retreat rows unless it carries a relic; a refused charge names the blockers on the centre line.
- **Standing order on a swift with no window (item 9).** Was: 'swift Somber Surrender if lethal' accepted, never able
  to fire. Now: refused for every swift with no reaction window in the engine's own definition (`SpellsSwift.
  is_reaction_only` false: no `timing.window`, or a proactive one such as `any_time`: Body Harvest, Brutal Outburst,
  Chimer Improvement, Death Undone, Drown in Oblivion, Endless Rage, Enforce Balance, Ritual of the Bloodfruit, Somber
  Surrender), naming 'swift <card> at quiet points'. The list is `AB.QUIET_SWIFTS` in `lua/agent_view.lua`, read by
  core.py (`lua_quiet_swifts`) and compared with the engine by `spec/s291_faults9_review_spec.lua`.
- **EXPOSURE's mastery (item 7).** Was: "behind on mastery, 25 to 29" beside RACE's 15 to 32 with a defeat pending.
  Now: RACE's figures, said so ("15 to 32 with the pending defeats counted, as in RACE (now 25 to 29)"). The Lua
  side's risk words beside a step ("You are behind on mastery, A to B ...", `AB.losing_risk_words`, `AB.behind_words`)
  read the same figures (`AB.race_mastery`): "25 to 32 (with the pending defeats counted, as in RACE; now 25 to 29)".
- **Small gaps (items 1, 6, 15).** "destination overlaps obstacle Astarian Pathways" now names the block ("the tall
  block @(0.8,0.1) r1.8 of Astarian Pathways (only its tall and short blocks are obstacles, not the whole piece)"; the
  tail is left out for a piece whose block is its whole footprint) and a
  refused 'move to reach' gives the nearest legal point toward the target within the move; "to activate this round:
  you 0" beside an active unit says "(besides M3, active now)"; Spell Recall's menu row says "(one of 6 spells it can
  recall now: ...; its next prompt asks which)", counting distinct names (one spell in both discards is one).
- **Warding Insight after Ark's Vision (owner ruling).** Was: when Ark's Vision drew the card looked at, Warding
  Insight showed the next card. Now: it stops there, with a log line; a revealed card that is not drawn is still placed
  top or bottom. The ruling named Warding Insight only: Death's Whisper keeps showing the new top card (open for the
  owner, with Molech's Augury and Chaotic Impulse). `docs/decisions.md`.

Tests: `scripts/agent_bridge/tests/test_faults9.py` (the recorded shapes in `tests/fixtures/faults9_real.json`),
`spec/s287_faults8_view_spec.lua`, `spec/s286_warding_insight_after_arks_vision_spec.lua`; the review's fix round:
`scripts/agent_bridge/tests/test_faults9_review.py`, `spec/s291_faults9_review_spec.lua`.

## The faults of the 72-game ring (S292, 2026-12-24)

Seventy-two Hard-against-Hard games (plan seat against control seat, twelve pairings) gave 144 pilot reports with
215 distinct entries. Six verifiers checked each against the code: about a third were real faults, a third text
gaps, a third correct behaviour. What changed, by place:

- **The handbook is smaller and part of it moved.** `HANDBOOK.md` is about 23 KB (was 28 KB). Six blocks of command
  syntax are constants in `core.py` (`HELP_ORDERS`, `HELP_DEPLOY`, `HELP_ITEMS`, `HELP_GRANT`, `HELP_TARGETS`,
  `HELP_END_ALL`), each shown once at the first prompt that needs it (the deploy block at the first deploy prompt
  of any kind) and again in a new game. Sections whose heading is followed by `<!-- live-only -->` are left out of
  the handbook of a headless two-seat game (`handbook_text(live=False)`, set in `session.py` for `TwoSeatGame`
  only); a live game and the MCP resource keep them, with the marker lines stripped. The assembled reply stays
  under 29,000 characters for every Seeker (`tests/test_s292_handbook.py`): a Claude Code pilot's shell shows at
  most 30,000 characters of one command's output, and every handbook reply of the ring was longer.
- **Plan steps.** A step's units never go to a slot prompt (an item, a mode, a number); a card name falls back only
  to cast rows; `swift X if ...` orders are read at activation starts too; `orders` arguments are joined with
  newlines only when one holds a space; a bare point at the action menu is refused with the `move X,Z` form; a
  `done` written ahead stops at an item step raised by the placing; `immune` and `ignore` answer either Spell
  Immunity label.
- **Moves.** `move toward husk_N` sends the first move of the route the HUSKS line counted (`plan_first` in the
  view's reply, with that point's own stops and exposure), so the two cannot disagree; the half-inch stop is
  skipped for a move that enters claim range or reaches its goal; a typed point within 0.05 inch of a listed option
  is checked at the option's exact point; "no route" and "no attack spot" give their cause; the Hazardous check
  uses the real base radius; a boxed-in check tries the unit's speed, 6, 2 and a third of its speed.
- **Odds and facts.** Martyr's Vexillum is an absorber in the odds (no limit, 3 inches; a unit with Protection too
  is one pool); a Single Minded unit is never planned a charge, a shift or an attack after a move; effects that end
  with the current activation are set aside for a later attacker and for the "next" exposure; shot rows carry the
  reprisals they draw (`DRAWS:`); cast, draw and discard rows carry the deck fact and stop a plan when the seat
  would run short alone or loses at once; the win-by-defeats list has a 5% floor; the after-roll swift step shows
  the roll.
- **Records.** `mine_games.py` keeps the events of the game-over decision and orders a late claim before the view
  that already shows it, so the mastery ledger reconciles. `bridge.lua` matches a standard deck by its Seeker, so
  the Morrida and Liena lists are no longer shown as imported.
- **Rulings** made on the way are in `docs/decisions.md` ("Owner rulings of 2026-12-24").
- **Left out, with the reason:** the own Seeker's last hit sometimes has no damage line (cause not found); a
  Relentless Surge discard with no legal move gets no warning (a 0-inch move is legal).

## The game plan rework: two plans, the round check, the rules (2026-12-24)

The owner's decisions of 2026-12-24 (docs/decisions.md, "The agent's game plan: two plans, the round check and the
rules"). What core.py does with the plan book (`game_plan.PlanBook`, kept on `Core.plan` and in `PLAN_STATE`); the
plans' fields and checks are in docs/dev/agent_game_plan.md, the rule forms in `plan_rules.py`.

- **The sheet, every seat.** The seat's first decision reply of a game carries `YOUR SEEKER'S SHEET (once a game;
  combos shows it again):` and its Seeker's COMBOS.json sheet, for every agent seat whatever its switches (plan,
  lessons, lookups; `Core._sheet_lines`). `combos sheet` shows it at any time, for any seat; bare `combos` answers as
  before the rework: with the lookups off, the game side's answer (the active unit's spells, skills, relic and legacy
  verbs); with the lookups on, the sheet (the old answer when the Seeker has none). A re-paired connector of the same game
  does not show it again (`sheet_said` in PLAN_STATE). The recorded fixture views name no Seeker, so the golden replies
  and the reply budgets did not change.
- **The setup plan** at the seat's first decision: headless, the start line (`SETUP_START_LINE`) at
  `turn:placement:terrain_1` and ONE stop of the first act (`SETUP_FIRST_ACT_STOP`; a forced step goes); in TTS, the
  planning step (`agent_plan`) shows `setup_step_line` and ends on `plan setup` stored or `plan skip`.
- **The game plan** at the seat's first R1 `deploy_order` / `deploy_select`: the start line (`GAME_START_LINE`) and
  ONE stop of the first act there (`GAME_FIRST_ACT_STOP`). A Core made later in the game shows `GAME_LATE_LINE` once
  and never stops. A Core first made during R1 setup or deploy after the seat's first decision (a connector started
  again, nothing carried) shows the start lines as they fall due but stops no act (`_past_first_decision`). In the TTS
  planning step, `plan game` is refused while no setup plan is stored (`SETUP_STEP_GAME`). A game plan written in a
  round is first checked in the next.
- **The round check** from R2, at the seat's first decision of the round that is not a reaction inside the enemy's
  activation (`DEFER_AT`): the block starting `GAME PLAN CHECK (` (`game_plan.check_block` against the last snapshot).
  An act with no plan answer while it is open is stopped ONCE a round (`CHECK_STOP`, nothing sent); the same act
  again goes through, recorded `keep {how: implicit}`, its reply starting with `CHECK_IMPLICIT`. The check is also
  answered by an amend, a rule set or off, a whole new `plan game`, and the change limit: a fourth change in the
  round changes nothing and closes the check as a keep (`keep {how: limit}`), so the next act is not stopped.
- **The `plan` command and the act's leading steps.** `plan` (the book), `plan help` (every form), `plan material
  [mine|enemy|threats|table]`, `plan skip`; every other form goes to `PlanBook.apply`: `plan setup` / `plan game` (one
  field a line), `plan keep`, `plan amend <field>: <text>`, `plan rule <n>: <rule>`, `plan rule <n> off`. An act's
  leading steps of those forms (`act ["plan keep", "pass the bid"]`) are applied first, each with its reply line, and
  an act of plan steps alone sends nothing. A refused plan step (an amend with no anchor, the fourth change of a
  round, a rule that does not parse) stops the act: none of its game steps is sent; the reply ends with
  `PLAN_STEP_REFUSED` (`NOT SENT: a plan step of this act was refused (its reason is above), so the act's game steps
  were not sent; fix the plan step, or send the act without it`), and it answers no check (the change limit's closes
  it as a keep). `plan keep` counts only while a round check is open (otherwise `NO_CHECK_KEEP`, `plan keep: no
  check is open (nothing to answer)`, nothing counted or recorded). The old `plan write <part>` is answered with the new forms.
- **The rule stops** (`Core._match` around `_match_core`; `_note_landing` from `_stops`, `_place_check`): before a
  step is sent its facts are built (`_step_facts`: a stage, a cast, an item, a payment with health, a bid, a relic
  claim, a charge or move row, an 'end', or the landing a toward / check_move / reach / check_place reply gave) and
  checked against the rules in force (`plan_rules.check_all`); the Lua `rule_facts` op is asked for a move or a
  charge step whose unit is the subject of a rule of forms 3 to 6, and only when one of those rules is of form 3 or
  6, or the step is a charge (or a rerouted move) whose facts have no `exposed` (`Core._rule_landing_facts`). The first breach of a rule in a round stops the step (`STOPPED at step N ('...'): PLAN RULE
  n ("..."): ...`; '!' does not skip it); the same step sent again goes (`rule_override`), a later breach that round is
  sent with `(plan rule n broken again at '...': stopped once this round already, so sent)` (`rule_again`). The
  nudges are keyed on the rule's text (`plan_rules.Nudges`, kept as `plan_nudges` in PLAN_STATE), so a renumbered or
  replaced rule is a rule of its own. A focus rule (form 7) is judged when the activation ends (an 'end', or the step
  that spends the unit's last AP: `_focus_facts`) or at a step that attacks another enemy, never at the act's start.
  The echo rule (form 1) does not see a paid skill (Fervor's echo is chosen at a later amount prompt; the skill
  option carries no cost). A rule whose name matches no card while a deck list is not known is stored with
  `rule n stored, but cannot be checked: ...` in the reply. The setup plan's `bid: max N` (rule
  0) is checked at the setup bid only. With no rule written nothing is asked and nothing changes.
- **The record.** Trail rows of kind `plan` with an `event` (spec 2.10: `start` with the parts, `setup_write`,
  `game_write`, `refused`, `check_shown`, `check_stop`, `keep`, `amend`, `rule_set`, `rule_off`, `rule_nudge`,
  `rule_override` with `nudge_decision`, `rule_again`, `first_act_stop` with its kind), and one row with the call's
  own text (`text`, `stored`, no `event`); the summary's `game_plan` block (`PlanBook.summary` plus
  `first_act_stopped` and `parts`). Lessons writes record `checked` and `refused_claim`, and store `opponent`
  (`agent` in a two-seat game, `human` in a mod game); a card fact the card data contradicts is refused as
  `lessons write: REFUSED: <the claim>; nothing stored`.
- **The hidden ablation switch** `AGENT_BRIDGE_PLAN_PARTS=setup,game,check,rules` (any subset; default all) turns
  plan parts off for later 2x2 runs. The two-seat flags are unchanged: the control seat has no plan and no lessons,
  the plan seat both.
- **The handbook** keeps the short plan and lessons help (`game_plan.help_text`; the full forms are `plan help` and
  `lessons help`, which answers with `LESSONS_HELP`). Every Seeker
  stays under 29,000 characters headless and live, plan and lessons on and off (measured: worst 28,299, jonru live
  with both on).

Tests: `scripts/agent_bridge/tests/test_plan_wiring.py` (the hooks on recorded shapes; a real two-seat game),
`test_planning_step.py`, `test_s292_handbook.py`, `test_game_plan.py`.

## The opponent style (S3, the Decks screen, 2026-12-27)

Against Hard the Decks screen offers three styles for the agent's half (S407: Base, Strategist (Malediction Stats), Strategist (Male Lab pick)). The mod tells the connector which one per
game; the connector no longer needs a restart with other flags to change how the agent plays.

- **Route.** `POST /setup` `{game_id, style, seeker, deck: {kind, name}}` (S409: a built counter's deck has more
  fields, below) (`http_adapter.HttpAdapter._r_setup`),
  token and game id as every authenticated route (401 without the token, 409 for another game). Reply
  `{ok, style, game_plan}`: the style played and whether the game plan runs (the mod's planning step). An unknown
  style is answered 400 with `style: "official"` and `error`, and official is played: the game goes on.
- **The Deck Workshop's built counter (S409, owner 2026-12-29; docs/decisions.md "Hard on a built counter").** The
  Workshop answer's `counter.uses` ({card: line}, one line of at most 140 characters for every card the counter adds
  to its base list, refused when one is missing or names a card not added) goes to the mod with the counter
  (`workshop.answer_for_mod`, whose `name` / `kind` are the base list's). At READY the mod's `/setup` deck is then
  `{kind: "custom", name: "Built counter", built: true, cards: {card: n}, base: {kind, name}, uses: {card: line},
  why: [line]}` with the style `DecksUI.counter_style` picks (built on a Malediction Stats list: `mstats`; on a
  top-ranked list that is the Male Lab pick: `malelab`; on another: `strategist`; a ready-made top-ranked pick is now
  `malelab` too). `_r_setup` keeps the new fields only when `built` is true; `core.counter_of` checks them (30 to 50
  cards, 1 to 3 copies; texts made plain and bounded; the base list looked up by name for what was added and taken
  out) and `resolve_style` notes the BUILT list whatever the style (`deck_switch` = `{seeker, name: "Built counter",
  cards, source, counter}`), so the handbook's deck block, the plan's own list and the notes read the real 30-40 cards.
  The reply adds `counter: true`; a built counter sent and refused (an unknown Seeker, a list that is not a deck, a
  card name that is not a deck card or holds a control character) `counter: false`, and the mod then plays Base
  with an honest chat line (no field at all: an older connector, "update the connector"). The agent reads `core.counter_brief_lines`, the COUNTER BRIEF (the base list, the
  why-lines, each added card with its use line, the cards taken out; suggestions, never orders), in the handbook's
  deck block and once in its first decision reply, and `Core._counter_lines` adds "COUNTER CARD IN HAND: <card>:
  <line> ..." once each time a card with a line comes into its hand (the opening hand counts after its mulligan);
  the marks are plan state (`Core.PLAN_STATE`, carried by a re-pairing, reset by a new game). The style NOTICE's label
  says the deck is the built counter (`style_label(name, counter=True)`). An older connector never answers `counter`:
  the mod then posts `official` with `{kind, name}`, today's message, and says so once in chat. An older mod sends no
  cards: today's behaviour. The save keeps the counter (`setup_counter`, a JSON text) for a reload.
- **Mapping: ONE table**, `core.STYLES` (labels in `core.STYLE_LABELS` and `core.style_label`, the resolution in
  `core.resolve_style`). Each row is an evaluation arm's treated seat as `eval_pairs.serve_args` gives it (owner,
  2026-12-28), and `test_style_setup.TestArms` checks the handbook byte for byte against the arm's:
  - `official`: the released Hard default: no plan, notes or lookups, the host's deck guide, the combo sheet and the
    `threats` / `combos` commands as released.
  - `strategist`: the `community_plan` (cpr) arm WITHOUT its community content: game plan, lessons and lookups on,
    the tuned deck guide (`--game-plan-seat X --lessons-seat X --lookups-seat X --guide-seat both`), community off.
    The arm also read the frozen notes store (`--notes-file`). **No notes store ships with the connector**
    (`scripts/build_mcpb.py` bundles only `notes_community.json`, which is community content and not read here), and
    `mcp_server.py` has no notes option: a player's connector shows notes only when `AGENT_BRIDGE_NOTES_FILE` names a
    store. So on a player's connector the Strategist plays without notes, and its label says so
    (`style_label`: "Strategist (game plan and lookups; no notes: nothing from earlier games is shown)"; the Decks
    screen's icon reads "plans ahead, uses lookups"). Nor does the connector learn from a player's games: `lessons write`
    keeps a report in the game folder for an offline review and never shows it in a later game, and only
    `mine_lessons.py`, run by hand, makes a notes store. The plan's copy check reads the same tuned
    section the handbook shows.
    (S407: no longer offered by the mod; kept for an older mod that sends it.)
  - `malelab` (S407, owner 2026-12-29, "Strategist (Male Lab pick)"): the `community_plan_deck` (cpd) arm: game plan,
    lessons and lookups on, the tuned deck guide, the community mode `plan` (the community notes store
    `notes_community.json` ships), content set `community`, and the Male Lab pick noted (`deck.kind` `malelab`,
    `core.malelab_entry`: `malelab_decks.json` names the list and the file it is read from, community_decks.json or
    ranked_decks.json; the handbook gets the list itself as `deck_entry`).
  - `mstats` (S407, "Strategist (Malediction Stats)"; was the csd arm): the same switches with the content set
    `mstats` (`core.content_path`: HANDBOOK_MSTATS.md, DECKS_MSTATS.md, COMBOS_MSTATS.json, MSTATS_PLAN.json,
    MATCHUPS_MSTATS.json, notes_mstats.json, each falling back to its community file while missing) and the Seeker's
    first Malediction Stats list noted (`deck.kind` `community`). An older mod's `mstats` gets this style on the list
    it loaded. The eval arm is `mstats_plan_deck` (mpd: cpd with `--content-set mstats`; kept in the harness, not
    run: the owner wants no comparison of the two, 2026-12-29), and
    `test_style_setup.TestArms` checks the two Strategists' handbooks byte for byte against cpd and mpd;
    `test_s407_styles.TestBaseFloor` that neither is barer than the Base seat for any Seeker.
  The content set is the style's (`Core.set_style` calls `core.set_content_set`), else the host's
  `AGENT_BRIDGE_CONTENT_SET` (`serve --content-set`). Change the table after the evaluation games; nothing else names
  the switches.
- **With the process flags.** No `/setup` (an older mod): the flags given at start (`--game-plan`, `--lessons`,
  `--lookups`, `--community`) decide, byte for byte as before. A `/setup` REPLACES them (and the deck note, the guide
  and the sheet; `tuned` None leaves `--released-guides` in force) for its game, whatever the flags say: `official` on
  a connector started with `--game-plan --lookups` serves the released handbook and tool list. **A new game forgets
  it:** a hello that does not resume the link's game calls `Session.forget_style` (the adapter's `on_new_game`
  hook), which keeps a style sent for that same game id (the TTS game re-paired on a new adapter) and drops any
  other, so a game whose `/setup` never arrives plays the process flags, never the previous game's style; that
  hello's `game_plan` already says so. Every other flag (`--strategy`, `--released-guides`, `--hints-off`,
  `--lessons-file`, `--record-why`) stays the process's.
- **Where it lands.** `Session.apply_style` (the adapter's `on_setup` hook, on the link's thread) keeps the style on
  the session with its game id and calls `Core.set_style`: `plan_switch`, `lessons_switch`, `lookups`,
  `community_switch`, `deck_switch`, `guide_switch` and `sheet_on`, every one stated (a two-seat seat keeps its own
  guide and sheet). The style is in `KEEP_ACROSS_GAMES` and is set again on the new Core of a later
  `start_mod_game`. The adapter's `plan_on` follows, so a later hello's `game_plan` agrees. `seat_handbook_kw` reads
  the style (`style_handbook_kw`), except on a two-seat seat with its own switches.
- **The agent is told.** `mcp_server.py` builds the tool list, the handbook resource, the briefing prompt and the
  decks resource from the current style (`tools_for(record_why, switches)`, `handbook_file_text(text, switches)`,
  `decks_text(community, tuned)`). Its capability says `tools.listChanged: true`; the first tool reply after a style
  changed what the agent follows starts with one `NOTICE: the player picked the <label> style ...` line (tools added
  and gone, "call handbook again") and, when the tool list changed, the client is first sent
  `notifications/tools/list_changed`. A style that changes nothing for this connector (official on a plain one) says
  nothing. The single-seat `cli.py serve --mod` host follows the style too (`check_request(..., style)`: plan,
  lessons and the lookups' commands).
- **The mod's half.** `AgentLink.send_setup(style, seeker_key, deck)` (`lua/agent_link.lua`) keeps the style as the
  one wanted for THIS game (`AL.game_id`) and posts it until the connector answers: at once when the hello is done,
  else after the next hello; a post with no answer within `SETUP_TIMEOUT_S` (6 s), or status 0, 409 or 5xx, is
  tried again `SETUP_TRIES` (4) times `SETUP_RETRY_S` (3 s) apart, then reported failed (one chat line) and tried
  every `SETUP_SLOW_S` (20 s); every later hello of the game sends it again (a re-pairing, a reload, a restarted
  connector). A later call for the same game replaces it (Setup's box-deck fallback). The reply's `game_plan` sets
  `AL.plan_on`; a 400 plays the reply's style with one chat line; an older connector (404) keeps the defaults, with
  one chat line per game for a style other than official; a 401 opens the pairing panel. **`AgentLink.setup_settled()`**
  returns `"none" | "pending" | "ok" | "failed"` (and why): the Decks screen holds START THE GAME while it says
  pending (bounded by `DecksUI.STYLE_WAIT_S`, with a visible line). **The save:** `AgentLink.save_fields()` (scalars
  `setup_style`, `setup_seeker`, `setup_deck_kind`, `setup_deck_name`) rides in the bot_remote record, and
  `AgentLink.after_load` wants the style again, so a reloaded game sends it after its pairing. **The UI hook:**
  `AgentLink.on_hard_style_ready(style, seeker_key, deck)`, called by the Decks screen when the Hard opponent's half
  is Ready.
- **One pairing per session (owner, 2026-12-28).** The token outlives the analyser and a finished agent game: the
  end's `/bye`, answered, keeps it (`AL._park`: no game, no hello, no pump), and the menu's Hard on a paired link
  starts the game at once on it (`AL.reuse_start`: no panel, no code). The Deck Analyser opens without the panel on a
  paired link (`AnalyserUI.start`). A kept token the connector no longer knows (401) or with no connector answering
  (status 0) opens the pairing panel at the game's first hello. A link still in a game is never reused; a reload
  pairs again, as before.
- **Limits.** A style that reaches the connector only after Start (the slow retries) changes the agent's tools and
  handbook from then on, but the planning step does not open (it is decided at Start).

Tests: `scripts/agent_bridge/tests/test_style_setup.py`, `spec/s3_agent_setup_style_spec.lua`.

## The built-counter game's faults (S411, 2026-12-30)

What the agent reads changed in five places (docs/decisions.md "Hard faults from the built-counter game"):

- **COUNTER BRIEF and COUNTER CARD IN HAND.** Each added card reads `<card> (+n, k in your deck): CARD TEXT: "<the
  card's printed text>" | BUILDER'S NOTE: <use line>` (a unit with no text of its own: `CARD: unit, cost N, skills
  ...`); the reminder ends "where it disagrees with the card text, the card text rules". The why-lines are introduced
  as what the builder told the player about the player's own deck. The plan material's hidden-list sentence names
  the brief when one is there.
- **Terrain slot options** (`FULL.action_select_spell_slot_card_name`, any option whose value is a terrain piece's
  guid): `text` = "on this piece: enemy <code> <card> hp N, ...; yours ..." or "on this piece: no unit"
  (`AB.terrain_occupants_text`, by `Terrain.is_on_terrain`).
- **Trigger-order rows** read "resolve next: <ability> - <unit's card> [<code>]" (an ASCII dash,
  `AB.trigger_row_label`); `Orders.trigger_key` reads any one-character separator, "?" included. The em dash was lost
  between the mod and the connector (the snapshot's trip); other non-ASCII engine text is open to the same loss, and
  escaping it in the mod's encoders waits for a live check.
- **Relentless Surge INFO** gains "; its 3" move brings husk_N into claim range this round, to claim or to deny,
  where its own moves do not reach: husk_N (X" short of claim range after its own moves)" (`AB.surge_husks`); the
  connector's own straight-line husk band (`Core._surge_husk_bound`, S402) is gone.
- **A decision the built-in bot took for the seat** is a private line of that seat's next events: "[private
  <seat>] the built-in bot answered this decision of yours (<type>): <answer>" (`AV.note_bot_answer`).
