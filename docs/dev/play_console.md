# The play console: play one seat by hand against the bot, headless

Built 2026-11-15 (Phase 3L) because the owner asked for the bot's flaws to be found by PLAYING it, not by bot-vs-bot
win rates. It runs the match harness's headless game (`scripts/bot_match/game.lua`) in one long-lived Lua process and
stops whenever the piloted seat owes a decision.

## Use

```bash
# start a game (detached; one process per game directory, anywhere outside the repo)
powershell -NoProfile -Command "Start-Process python -ArgumentList 'scripts/play_console/server.py','<dir>','p1=sigrith:hard','p2=liena:hard','me=player1','seed=31' -WindowStyle Hidden"
# send Lua; the reply is what the chunk printed with p(...)
python scripts/play_console/c.py <dir> "go() show(true) map()"
# stop: create an empty file <dir>/stop
```

Both seats are bot seats mechanically; the piloted seat's decisions are handed to you instead of `Bot.tick`.
`ans()` lists the bot's own ranked answers for the pending decision (label + value), so the console also shows what
the bot at your seat's level WOULD do from your seat (`:hard` above is the code key of the menu's Normal; with no
level a seat runs key `normal`, the old Normal). Every opponent action is logged as `[OPP] <decision> -> <label> <value> (act=<unit>
@(x,z) hp)`.

| Call | Does |
|---|---|
| `go()` | run until the piloted seat owes something (or the game ends); prints the chat since last time |
| `show(full)` / `map()` | the public state (your hand, both sides' units, husks; `full` adds terrain + relic display) / a 1"-grid text map (`#` tall, `+` short, `h` Hazardous, `b` Boosting, `H` husk, letters = units) |
| `pick(n)` / `pl("label text")` | answer with the bot's n-th answer / the first whose label contains the text |
| `send(value)` | answer with any value, e.g. `send({action="move", destination={x,1.1,z}})`, `send({position={x,1.1,z}, staged_idx=1})`, `send({card_name="..."})`, `send("decline")` |
| `act_("unit")`, `mv(x,z[,force])`, `atk("unit")`, `chg("unit")`, `fin()`, `hold("unit")`, `turn("unit", {{x,z},..})` | activate / move (refused when illegal or when it crosses Hazardous, unless forced) / attack / charge / end / activate-and-end / activate, move, end |
| `try({{x,z},..})`, `reachable("unit")` | validate candidate destinations for the active unit / count a unit's legal moves |
| `card("Name")`, `sk("Skill")`, `dist(a,b)`, `U("unit")` | card and skill text, distance (units, husk ids such as `"husk_3"`, or `{x,y,z}` points), unit lookup |
| `equip("Card", "unit")` | at `deploy_equip_select`: drop that item card and equip it on the unit (S108) |
| `C.auto[type] = true` | let the seat's own policy answer that decision type (dice, retaliation and placement are automatic by default) |

## Answer shapes that are not obvious (found by the helpers who played)

- **Cast a spell:** `send({action="spell", card_name="..."})`, then answer each slot prompt (`pick`, or
  `send({target_id=...})` / `send({targets={...}})` / `send({card_name=...})` as `ans()` shows).
- **Initiative / setup bid:** the bare card name, `send("Card Name")`; a `{card_name=}` table is refused. `ans()` may
  offer only "forfeit" / "pass" even when you hold a card. The **setup bid cannot be passed** (rules 3.7 + the
  bidding mechanic: each player bids one card from hand), so `send("pass")` is refused there ("not a card in
  player1's hand"); only the initiative bid takes "pass" / "forfeit".
- **Moves:** prefer `pick(n)` for a listed move. Coordinates are printed to 3 decimals because a rounded destination
  can read "exceeds speed" in `mv` / `try` (they call `Movement.validate_move` directly; the real door clamps).
  `mv()` refuses some Flying moves `try()` accepts: use `send({action="move", destination={x,1.1,z}})`.
- **Unit stats** on a live unit are `unit.stats.spd` / `.rng` / `.acc` / `.def`, not the card's `speed` / `range`.
- **Items:** `ans()` lists only the bot's own equip plan (often just "done"), and `send({card_name=...})` is refused --
  the real door is a card DROP. Use `equip("Card", "unit")` at `deploy_equip_select`: it drops the card (as the bot
  does, `onObjectDrop(nil, card)`) and answers the bearer pick with `{target_id=..., confirmed=true}`.
- **Andravon's Protection / similar card picks:** `ans()` lists the bot's answers only; the HUD shows the whole hand.
  `send({card_name="..."})` is the human's slot click.
- **Granted actions** (Last Wail, Unstoppable Rush): `ans()` is the bot's pick (it never moves a borrowed unit); the
  engine also takes `send({destination={x,1.1,z}})` and `send({action="skill", skill_name=...})`. A charge or a shift
  is not offered by the engine in a granted action at all (finding S108-4).
- **Relic ability** (an active relic the menu lists in `ctx.available_active_relics`, e.g. Everkeep Reliquary's
  swap): `send({action="relic", relic_button="<button_id>"})` with the entry's `button_id` (`"everkeep"`), then
  answer the follow-up prompt it raises (the swap: `send({relic_name="..."})`). `relic_swap`, `button_id`,
  `active_relic` and a bare `relic_name` are all refused. A **legacy ability**: `send({action="legacy",
  legacy_name="..."})` from `ctx.available_legacies`.
- **Refusals:** the engine re-prompts an unrecognised answer at most 3 times in a row and then gives up (no prompt,
  the game is over). After 3 refusals the console sends only an answer of an accepted shape (a listed one, or a
  listed relic / legacy button), prints the accepted shapes and keeps the prompt up; `pick(n)` always goes through.
- **Swift reactions** of the piloted seat are still answered by the bot's own silent chooser (who answers is
  unchanged); the harness record now shows each one as a row of kind `swift` (offered cards, the answer).
- **Thunderous Devastation** is not in `ans()` (the bot does not plan it) but `send({action="spell", ...})` works.
  The attack line's `damage=` is the attack result before Resistance and before Devastate's separate +X.
- `ser()` sorts table keys as text, so a number list prints 1, 10, 11, 2: that is the console, not the game.

## The decision record (S119)

Every answer the piloted seat delivers is appended to `<dir>/decisions.jsonl`, one JSON object per line. It is training
and test data for a later learned policy (`docs/progress/backlog.md` item 2). The bot's own seat is not recorded.

| Field | Content |
|---|---|
| `kind` | `"decision"`, or `"result"` for the last line of a finished game |
| `n`, `seed`, `p1`, `p2`, `me` | row number and the game's arguments |
| `item_kind`, `stage`, `decision` | what was asked: the decision's `type`, `unit_id`, `options`, `context` |
| `position` | `round`, `phase`, `initiative`, `active_unit`, `ap`; `units` (id, owner, card, x, z, hp, max_hp, exhausted, engaged, seeker, attachments, stats); `husks`; `players` (mastery, echo, hand / deck / discard sizes, seeker, legacy; `hand` by name for the piloted seat only) |
| `bot_answers` | the bot's ranked answers at the seat's level for this decision (label, value, point), at most 40 |
| `bot_rank_of_answer` | the rank of the given answer in that list; 0 = not one of the bot's answers |
| `answer` | the answer given (label, value, point) |

The `result` line holds `outcome`, `winner`, `reason`, `round`, `mastery` and the number of decisions. A failed write
never stops the game; it is noted under "refused this chunk".

## The learned-policy record (stage 1)

Besides the S119 record, every console game writes the HARNESS record (`scripts/bot_match/recorder.lua`) to
`<dir>/decisions/game_0.jsonl`, which `scripts/policy/build_table.py <dir>` reads unchanged: for every action-menu
decision of BOTH seats the candidates (offered / raw / wide / the no-move kinds), the features, the unit trail, and
the answer played as `chosen`. Turn it off with `record=0`.

- The piloted seat's rows carry `pilot` (the name given with `pilot=`), the game row `pilot` and `pilot_seat`.
- The pilot's answer is matched to a candidate: its exact answer (`pilot_match` "exact"); else the nearest candidate
  of the same kind within `Recorder.PILOT_TOL` = 0.5" ("near", `pilot_match_inches`); else the pilot's own spot is
  added as a candidate of source `pilot`, its features computed by the same pass as every other ("added"). A charge
  sent as a raw value names its nearest enemy as the target. Other answers map to their no-move kind.
- A pilot who answers without calling `ans()` still gets a full record: the console builds it first, with the bot's
  list computed inside the recorder's memory guard, so asking changes nothing.
- `build_table.py` adds `pilot`, `is_pilot_decision`, `pilot_rank_by_bot` (the place of the pilot's choice in the
  bot's own order of its offered candidates; empty when the bot did not offer it).
- `scripts/policy/imitate.py <dir> [<dir> ...]` ranks the candidates of piloted decisions (LightGBM lambdarank),
  leave-one-game-out, against the bot's first answer and uniform random; it exports a `model.lua` for `--a-policy`.
- **Purity check of the console:** `lua scripts/play_console/replay.lua <root> <work dir> <cmd dir> mode=check
  p1=.. p2=.. me=.. seed=..` replays a game's command files in one deterministic process (record off, off, on) and
  compares every chunk's printed output and every delivered answer of either seat.
- **Replaying a stored game:** `mode=once` plays the command files once at the current tree and writes both records.
  A game replays in step only while the bot still answers as it did (bot changes since the game was played, and the
  per-process string hash, move it off).

## How to pilot a game (for an agent brief)

```bash
# 1. start: one directory per game (outside the repo), seats, the piloted seat, seed, your name
powershell -NoProfile -Command "Start-Process python -ArgumentList 'scripts/play_console/server.py','<dir>','p1=sigrith:hard','p2=liena:hard','me=player1','seed=31','pilot=<model name>' -WindowStyle Hidden"
#    agent vs agent: me=both pilot1=<name of the player1 agent> pilot2=<name of the player2 agent>
# 2. read the board and what is asked
python scripts/play_console/c.py <dir> "go() show(true) map() ans()"
# 3. answer: one of the bot's listed answers, or your own
python scripts/play_console/c.py <dir> "pick(2)"
python scripts/play_console/c.py <dir> "mv(4.5, -3.25)"         # move the active unit (validated first)
python scripts/play_console/c.py <dir> "chg('mauler')"          # charge (the listed charge on that unit)
python scripts/play_console/c.py <dir> "send({action='move', destination={4.5, 1.1, -3.25}})"
# 4. stop: create an empty file <dir>/stop.  The records: <dir>/decisions.jsonl and <dir>/decisions/game_0.jsonl
```

**Two piloted seats (me=both):** the console stops for whichever seat owes the decision and `show()` / `ans()` speak
for that seat (its hand by name, the other's as a size). What is missing for a fair agent-vs-agent game: both agents
share one process and one command queue, so nothing stops an agent from reading the other seat's hand
(`State.players[...]`, `show()` on the other's turn) or answering for it; the two must take turns (no two `c.py`
calls at once: the chunk numbering would collide); and the piloted seats' swift reactions are still answered by the
bot, as for one pilot.

## Limits (state them when reporting a game)

- **You cannot see the board**; `map()` is a 1" grid, obstacles are wider than their cells, and a blind player boxes
  their own units in. Probe with `try` before moving.
- **Swift reactions of the piloted seat are answered by the bot policy** (the engine asks a bot seat silently).
- **Placement answers:** a raw `send({position=..., staged_idx=1})` carries no standee. Since S108 the engine's commit
  door (`Bridge.place_unit`) judges it at the card's real base (`Bridge.modelless_place_radius`), so an overlapping
  point is refused ("would overlap ..."). Before S108 it was judged at 0.75" and accepted, and the two units then
  blocked each other for rounds. (The S103 harness world parks real models, which the bot claims; the old
  `validate_placement` wrapper in `helpers.lua` is gone.)
- A relic carrier's dropped husk appears at the carrier's death position (corrected S113; an older note said (0, 0)).
- **The terrain and husk layout does not depend on `seed`.** Placement is answered by both seats' bot policy
  (`C.auto.placement`), which is deterministic by design (`Bot.noise` is a stable hash of the game state, never
  `math.random`), and the seat's terrain comes from `scripts/bot_match/terrain_fixture.lua`. The seed shuffles decks
  and drives the dice; the same seekers therefore get the same board. For a different board, place the terrain
  yourself (`C.auto.placement = false`) or change the seekers.
- `mv` / `turn` refusals ("INVALID move", "HAZARD move") are repeated under `-- refused this chunk:` at the end of the
  reply, so clearing `C.buf` after a failed move no longer hides it; `mv` also returns `false, reason`.
- A swift played against a spell (a counter, yours or the bot's) prints "<Colour> plays <card> in response to
  <spell>.", and a countered spell prints "<spell> is cancelled" (S113). Before that a bot's Neutralizing Ward made a
  cast look like it did nothing. Damage wards stay unannounced (S85 BOT3-ctl-9); the damage shows them.
- Not replayable (the harness is not): keep notes while you play.
- **`ans()` is the bot's ranked answer list for your seat, not the legal set** (S117). It omits what the policy would
  not do: charges whose door landing is refused, a second channel under Dual Spell when the seat's policy key or echo
  reserve rules it out. `send(...)` reaches the engine directly; trust its refusal, not `ans()`'s silence.
- **Bids are hidden until you answer yours** (S117): the opponent's face-down setup / initiative bid is logged as
  "a face-down bid" and its card is printed with `[revealed]` after your own answer. A pass is shown at once.
- **A `(plan k)` placement may not land at its listed point** (S117): its delivery re-plans at the claimed standee's
  real base (bot `PP.dp_place_answer`). The console says so ("its delivery re-planned ... placed at"); the engine
  places exactly what it is sent. Use `send({position=..., staged_idx=1})` for an exact point.
- `U("polinore")` / `equip("Card", "gateway")` take a unique id prefix or card-name fragment (S117).
