# Driving the game programmatically

> **Level names.** Bot sections written before 2026-11-20 (S87-S156) use "Normal" / "Hard" for the code keys
> `normal` / `hard`; today the menu's Normal runs key `hard` and the menu's Hard is Claude through the connector (§7.bf).

**Two audiences, one mechanism.**

1. **Now — live testing.** Set a scenario up by playing the *real* sequence rather than seeding
   state, so the test exercises how state is actually produced. S23 shipped two production bugs that
   every one of 66 in-TTS scenarios missed for exactly this reason.
2. **Later — the Stage 3 bot.** The bot must execute player actions through the same engine a human
   drives. This document is its grounding.

Those two needs are **not** the same, and the difference is the point of §7. A test driver may paper
over a gap by hand-placing a model or picking a plausible position; a bot may not. Every call below
is marked with which standard it meets.

Sequence and rules reconciliation live in `docs/architecture/game_sequence.md`. Read that first —
this document assumes you know *what* the steps are. Divergences the engine plays **deliberately** —
accepted rulings, deferred mechanics, and the scripted-door asymmetries §7 keeps pointing at — are
recorded in `docs/architecture/deferred_interactions.md`.

---

## 1. The mechanism

```bash
python scripts/tts_test_bridge.py exec "<lua>"
```

**And you can SEE the game, not only query it:**

```bash
powershell -ExecutionPolicy Bypass -File "scripts/screenshot_tts.ps1" -Crop "1180,80,760,200" -Out hud.png
```

then `Read` the PNG. `scripts/screenshot_tts.ps1` raises the TTS window, reads its rect and captures
it — no plugin (the Chrome tools only reach browser tabs). `-Crop "x,y,w,h"` and `-Scale 0.5` keep
the file small: a full 1920x1080 window is ~3 MB, the HUD prompt panel is ~95 KB.

🔴 **TTS has to be the foreground window.** Windows refuses `SetForegroundWindow` from a background
process and the refusal is **silent**, so a naive capture returns whatever *was* on top — a
confident wrong answer. The script escalates, then verifies with `GetForegroundWindow` and
**hard-errors rather than capturing the wrong window**. If it errors, ask the user to click TTS once
and re-run with `-NoActivate`. Background capture via `PrintWindow` is not available: TTS is a
Unity/DirectX surface.

**Verify what you can see before asking the user anything visual.** What stays theirs is taste,
readability, discoverability, whether a hand-off is *noticed*, and a final sign-off. Set the camera
through the bridge before capturing, or the shot is not repeatable — at a tilted camera the far half
of the board is foreshortened enough to hide overlay geometry that is genuinely rendering. Report
what you see; never report that it "looks fine".

Two quirks that cost real time:

- **`print()` does not surface. `return <string>` does.** Build one string and return it.
- **A runtime error reports the line within the submitted chunk, and every line before it has
  already run.** A failure partway through is a partially-applied change, not a no-op.

⚠️ `push_and_test` reloads the pristine save and destroys any game in progress. Ask first.

⚠️ **After a recording, two leftovers turn the in-game suite red with no code fault (S189, 2026-11-30).**
- The host sits at Grey (the recording's neutral seat): `getSeatedPlayers()` is empty and 22 seat hand-off tests
  read `nil`. Seat the host first: `Player.getPlayers()[1]:changeColor("Red")`.
- The push did not bring the pristine table back: the finished game (units, terrain, round 9) was there again after
  every push, and `movement.los_clear` plus three tests that need an empty board failed. Check with one exec
  (`State.round`, the unit count, `#getAllObjects()`; pristine is round 1, no units, about 191 objects). The cure
  is Games > Save & Load > tile "1" (`TS_Save_1`) > Load, which real clicks can do (`scripts/mouse/click.ps1`;
  capture the list and read the tile first).

---

## 2. The driver table

Verified against a live game on 2026-08-07 by driving setup → action phase end to end,
**re-driven 2026-08-08/09** after the S25 setup reorder, and **re-driven 2026-08-14 (S27) through the
mod's own startup chain** after that session's precon-bag route was found to be a workaround for a
self-inflicted problem (Step 0). The rows are in the order a real game now raises them, from the main
menu.

### Step 0 — start the game the way a player does. This is not optional.

🔴 **Do NOT call `Setup.commit_start_game()` directly.** The mod's startup chain — game mode → seeker
selection → confirm → Start the Game — is **not decoration**, and skipping it produces a state no
player can reach: **the engine HUD is never shown, the decks are never unpacked, and the mod's own
menu panels are still on screen.** Every symptom of that state then reads as an engine defect.
**The shortcut cost most of S27**, which recorded three findings that were simply false and had to be
retracted. The headline one — "🔴🔴 the engine HUD does not render at all", written up as the lead of
`docs/progress/phase_2n.md` — was wrong: **the HUD renders fine.** Every probe in that investigation
("forced active + red + MiddleCenter and nothing renders", the reverse-order test, the base/engine
split) was measuring the self-inflicted state. The other two are retracted immediately below.

**Since 2026-12-27 Confirm Seekers opens the Decks screen** (`lua/decks_ui.lua`; owner's design in
`docs/decisions.md`, "The Decks screen ..."). `onConfirmSeekers()` → `Setup.open_decks()` only hides the seeker
panel and opens `engineDecksPanel` (`DecksUI.stage == "choose"`); **nothing is unpacked yet**. The Decks confirm,
`Setup.confirm_decks(choices)` (run by the last READY, or by `onConfirmDecks()`), does what the direct call skips:

1. records each seat's `State.players[pk].deck_source` (`kind` official / community / custom, `name`, `seeker`);
2. `UI_Engine.update()` (the HUD's values; the HUD itself stays hidden) and `Bridge.spawn_pile_labels()`;
3. `Setup.unpack_deck_box(guid, colour, cb, progress, opts)` per seat — **the real deck source**; a community or
   custom list replaces the box's deck (`DeckBuild.replace_box_deck`) and the models are topped up — raising
   `setup_ready` only once every seat is done (`DecksUI.stage` then reads `"start"`);
4. at Start, `Setup.commit_start_game` → `Setup.reveal_board()`: the Decks panel goes, **the engine HUD appears
   here** (`UI_Engine.show()`) and PLAY AGAIN with it.

`Setup.confirm_seeker_selection()` (the pre-2026-12-27 confirm: HUD, labels and unpack at once) still runs when
`Setup.decks_screen_wanted()` is false: a lesson, the tutorial, the engine switched off, or a seat on `none`.

From the Decks confirm until `setup_ready` the loading bar runs **inside the Decks panel** (`Loading.begin("decks",
…, "decks")`: `engineDecksLoadBar` / `engineDecksLoadHint`), not in the full-screen overlay. The old flow and onLoad
with the engine on (until the XML is in) still use the full-screen **loading overlay** (`lua/loading.lua`, id
`engineLoadingOverlay`), which covers the screen and blocks clicks. Neither blocks `exec` calls. `Loading.shown` /
`Loading.kind` / `Loading.percent` read its state; a capture taken while it is up shows the dim, not the table. If
the Decks loading never finishes, its failsafe (`Setup._decks_load_timed_out`) takes the panel down, shows the board
and raises `setup_ready` for the HUD's own Start the Game prompt (one chat line, `DecksUI.TIMEOUT_WAY_ON`).
Against Hard that prompt is held, as the panel's button is, while `DecksUI.style_holds_start()` (at most
`DecksUI.STYLE_WAIT_S`); a driver's `State.resolve_decision()` is not held.

```lua
-- exec 1 — choose the game mode (a mod XmlUI button handler).
-- S95: the Rules engine switch is OFF by default (the official mod), and with it
-- off setupVeteran runs the AUTHOR's hand-played Clash. Turn it on first.
EngineMode.set_enabled(true)
-- setupVeteran = "Clash (Standard Duel)", the 1v1 mode the engine expects.
-- Others: setupAllegiance, setupNemesis, setupDominion, setupPrecon.
-- Dismisses mainMenu and raises the SELECT YOUR SEEKERS panel.
setupVeteran(Player.getPlayers()[1], "", "startPrecon")

-- exec 2 — one seeker per seat, then confirm. Keys: sigrith auric thundersteps
-- ingor nartak vorendal morrida polinore londriel jonru griza liena
-- (an old driver's "none" still exists: that seat skips the Decks screen and
-- uses the mod's Deck Importer; the seeker panel no longer shows its tile).
-- onSeekerRed_<key>() / onSeekerBlue_<key>() -> Setup.select_seeker(side, key)
onSeekerRed_sigrith()
onSeekerBlue_thundersteps()
onConfirmSeekers()          -- -> Setup.open_decks() -> DecksUI.open: the Decks screen

-- exec 3 — the Decks screen. Optionally pick a deck per half first (as the icon
-- buttons do): DecksUI.choose("blue", "mstats") (keys official | malelab | mstats |
-- custom; a Hard opponent's half: style_official | style_malelab | style_mstats), or
-- the button globals onDecksIcon_Blue_2(player) and so on (S407: slot 2 Malediction Stats,
-- slot 3 Male Lab pick; a Hard half: 2 Strategist (Malediction Stats), 3 Strategist (Male Lab pick)). Then every human half
-- Ready on its current pick (a custom pick with no deck loaded plays Official).
-- S407: a half OPENS on the recommended option (DecksUI.DEFAULT_ORDER: Male Lab pick, else
-- Malediction Stats, else the box deck; a Hard half: Strategist (Male Lab pick)), so a driver
-- that needs the box deck must say so: DecksUI.choose("red", "official").
onConfirmDecks()            -- -> DecksUI.confirm_all() -> Setup.confirm_decks(choices)
-- Read DecksUI.stage afterwards, not the return value: "loading" means the unpack
-- started. (onConfirmDecks returns false when a seat change already confirmed
-- the decks, e.g. both seats bots.)

-- exec 4 — SEPARATE exec: the unpack is ASYNCHRONOUS, so poll for it.
-- Wait for State.pending_decision.type == "setup_ready" (DecksUI.stage reads
-- "start"). Set Bidding._die_roll_fn here if you want a deterministic terrain
-- roll. Then press the big START THE GAME button:
onDecksStart()              -- -> UI_Decision.resolve("start_game") -> Setup.commit_start_game()
-- (State.resolve_decision() works too; Setup.reveal_board runs either way. Online,
-- pass a seat's Player: onDecksStart({ color = "Red" }); a spectator is refused.)
```

🔴 **A poll for `setup_ready` straight after `onConfirmSeekers()` never ends** while the engine is on: the Decks
screen waits for its READY and nothing unpacks. That broke the release smoke test and the terrain-fixture capture
until both were given the Decks step (`scripts/workshop_release.py` `SMOKE_DECKS_LUA`,
`scripts/capture_terrain_fixture.py` `DECKS_LUA`; `spec/s354_driver_sequences_spec.lua` runs their Lua against the
engine). A driver should fail fast when `DecksUI.stage` stays `"choose"`, as both now do. The exec 3 / exec 4 lines
were written from the code and the specs (s351, s352, s354); the 2026-08-14 readings below are of the old confirm.

Verified end to end 2026-08-14 from a clean push:

| Reading | Value |
|---|---|
| `State.players.player1.deck` / `.player2.deck` | **30** / **30**, from `unpack_deck_box` |
| seeker card + legacy card | recorded, per seat |
| echo | **25** each |
| `State.husk_tray` | **4** — captured automatically; no husk repositioning needed |
| `State.placement.stage` | `"terrain_1"` |
| Engine HUD | rendering — `Round: 1` / `Phase: SETUP` / `P1 Turn`, the echo/mastery row, and the sub-state hint `"Drag a terrain piece from your tray onto the battlefield, or click Skip rest"` |

That hint line is incidentally the first **visual** confirmation that S27's sub-state hint work (C#8)
is correct — it had only ever been asserted against state before.

#### Which seeker to pick — the seat determines what you can test

**Measured 2026-08-15 (S28)** by walking each seeker deck box's nested `ContainedObjects` in the
live VM and resolving CardIDs through `CARD_ID_MAP`. **This map existed nowhere before.**
Two of the ten seats are the *only* route to a whole feature, so picking `sigrith`/`thundersteps`
out of habit can make a feature untestable.

| seeker key | legacy | terrain (5 identical pieces) |
|---|---|---|
| sigrith | Andravon | Astarian Pathways |
| auric | Will of the Forge | Astarian Pathways |
| griza | Ihreniv | Astarian Pathways |
| thundersteps | Storm's Eye | Noxious Fleshgarden |
| ingor | Effigy of Chaos | Noxious Fleshgarden |
| liena | Liena, Who Dreams | Noxious Fleshgarden |
| nartak | Guise of the Videre | Astarian Pathways (the same five tokens as auric's; added 2026-12-08, Nar'Tak stage 15) |
| londriel | Ark of Lamentation | Starcast Halls |
| morrida | Soul-Stitcher | Starcast Halls |
| **polinore** | **Runefold Gauntlet** | Starcast Halls |
| **vorendal** | Heartlock | **Deathshroud Mire** |
| jonru | Malwat Cauldron | Deathshroud Mire (the same five tokens as vorendal's; added 2026-12-09, Mad Jonru stage 13) |

- 🔑 **`polinore` is the ONLY seat that can reach Runefold Acquisition** — `Runefold Gauntlet`
  carries `Runefold Acquisition (L1)` and `Molech's Augury (L1)`.
- 🔑 **`vorendal` and `jonru` are the only seats that can put Concealing terrain on the table.** `Deathshroud
  Mire` is the only card in `CARD_DB` with the `Concealing` skill, and those two boxes carry it (jonru since
  2026-12-09). Vorendal's deck ALSO carries the Ambush bearers — `Duskwood Prowler` ×2,
  `Sestinar, the Silent`, and the `Shadow Shroud` attachment ×2 — so it is the one seat where an
  Ambush unit and Concealing terrain can meet.

➡️ **`Red = vorendal, Blue = polinore` covers both in one driven game.**

Verified on the real chain: driving those two gave `legacy1 = Heartlock`,
`legacy2 = Runefold Gauntlet`, and Red's opening hand held `Duskwood Prowler`,
`Sestinar, the Silent` and `Shadow Shroud`.

⚠️ **`Shadow Shroud` grants Ambush by ATTACHMENT**, and equip happens *after* placement, so an
attachment-granted Ambush can never fire at deploy time. That is a real card in a real deck, not a
hypothetical.

#### Note: the precon bags work, but they are not the path

The mod carries four **precon bags** — `Throne Precon Bag`, `Primal Precon Bag`, `Spheres Precon
Bag`, `Fallen Precon Bag` — each holding a complete playable set (a 30-card `<Faction> Deck`, the
seeker card, the legacy card, the terrain bag, a d20, the unit standees). `bag.takeObject{...}` per
entry followed by `Setup.populate_decks_from_table()` (`setup.lua:974`) does produce real decks
without seeding anything into `State`; measured 2026-08-14 as `Order Deck` (30) / `Primal Deck` (30),
echo 25 each.

**It is still the wrong route.** It was invented in S27 only to work around the broken driver above,
and it was written up as "a real game is drivable with no Deck Importer needed" — true in isolation,
misleading as a recommendation. The deck source in a real game is `Setup.unpack_deck_box`, driven by
the seeker selection in Step 0. Use Step 0.

Two facts worth keeping if you ever genuinely need the bags: **`zone_of` is z-ONLY**
(`setup.lua:729-736` — `z < -5` is player1, `z > 5` is player2, x is never consulted), so assets can
be parked at x = −24..−36 clear of the battlefield and still be attributed to the right seat; and the
route **does not position the table furniture**, because it reaches past the two steps that do.
`SETUP_OBJECTS` is applied by `Setup.start_standard()` (`setup.lua:175`), which is what the **game-mode
button** calls — relic deck, initiative token, both Mastery Trackers and **all four husks** are clones
it places. `ASSET_POSITIONS` is applied by `Setup.unpack_deck_box()` (`setup.lua:1106`), the
seeker-confirm step, and covers that seat's own deck/seeker/legacy/terrain slots. Skip either and the
corresponding objects are simply not on the table.

#### 🔻 Retracted: "on a fresh mod, placement can never leave the husk stage"

**That was wrong, and it was an artefact of the skipped startup chain.** The claim was that all four
husks ship off-table at x = −151, outside `Placement.discover_husks`'s `|x| < 50 and |z| < 50` window,
so `capture_husk_tray` never runs and `auto_place_husks` can never succeed. On the **proper** chain
the husks are on the table by the time placement activates, `Placement.capture_husk_tray` captures all
four automatically, and no manual repositioning is needed — measured `State.husk_tray` = **4**. There
is no husk trap, and the manual `Placement.capture_husk_tray(Placement.discover_husks())` "fix" this
section used to prescribe is not needed. The x = −151 reading was real; the conclusion drawn from it
was not, because placement was being reached on a path no player takes.

**The mechanism, read off the source rather than inferred.** `SETUP_OBJECTS` (`setup.lua:14`) is
applied by `Setup.start_standard()` — the **game-mode button**, step 1 of the chain above — and it
**clones** the four husk sources (`f47c55`, `191117`, `80dd5a`, `689cd5`) onto the table at
(−20, 1.05, −2.5 / 0 / 2.5 / 5). A driver that reaches past that button clones nothing, so the only
objects named `Husk` in the world are the **sources**, parked off-table at x = −151 — which is exactly
what `Placement.discover_husks`'s `|x| < 50 and |z| < 50` window exists to exclude. That filter has
been documented since `phase_2h.md`'s live census ("Husk template `191117` (−151, 1.69, −2) —
off-table source — filter out"), and a live census in that same session found the four **clones** at
(−20, 2.78, −2.5 / 0 / 2.5 / 5), on the table. **S27 measured the sources and reported them as the
game's husks.** The ±50 window is not a bug to fix; it is the thing keeping the sources out of the tray.

One line survives, as a debugging note: **`Placement.auto_place_husks()` reports failure by *return
value*** — `false, "expected 4 husks in tray, found 0"` (`placement.lua:2336`) — rather than throwing,
so a bare `pcall` around it reads `ok = true` on a failure. Check the returned boolean.

#### The setup order that actually worked, 2026-08-14

The full per-step table is below; this is the shorter list of what only shows up when you actually
run it, plus the direct calls used instead of going through `State.resolve_decision`.

| Step | Driver | Note |
|---|---|---|
| Start (mode → seekers → confirm → Decks screen → `onConfirmDecks()` → `setup_ready`) | **Step 0 above.** Never `Setup.commit_start_game()` on its own | ends in `placement.stage = "terrain_1"`, `State.phase = nil` |
| Deterministic terrain roll | set `Bidding._die_roll_fn` **before** resolving `setup_ready` | bypasses both d20 prompts entirely |
| Terrain | `Placement.request_skip('player1')` then `('player2')` | **both** `skip_request` flags are required (`placement.lua:2257`); the observed run reached `husks` after one call, which means the other seat was already flagged. Poll `State.placement.stage`, do not count calls |
| Husks | `Placement.auto_place_husks()` | places all four and jumps to `done` in **one** call — it is not per-husk, and repeat calls in the same exec do nothing |
| Mulligan | `onDecisionBtn1({ color = 'Red' })`, then `… 'Blue'` | hand 0 → 7 for each seat as it resolves |
| Setup bid | wait for `State.pending_decision.type == "setup_bid"` | player1 first |

🔴 **`State.phase` does not exist — the field is `State.current_phase`** (`state.lua:37`). S27
recorded this as "`State.phase` stays `nil` for the whole of setup", which is true and reads as
though it fills in afterwards. It does not: `State.phase` is never written anywhere in the engine, so
it is `nil` in every phase of the game, forever. A driver waiting on it waits for something nobody
assigns.

`current_phase` is not a substitute during setup either. It is initialised to `"setup"`
(`state.lua:37`) and `Phases.advance()` refuses to leave that value until
`State.placement.stage == "done"` (`phases.lua:428`), so it is a *constant* across the whole of
terrain and husk placement. **Poll `State.placement.stage` and `State.pending_decision.type`.**

⚠️ **Placement runs on a different channel.** Terrain and husks raise no decisions at all — only
`State.placement.pending_drop` + `Events.fire("on_pending_drop")`. Between the TERRAIN ORDER roll and
the mulligan there is no `State.pending_decision` to wait on; a driver that polls for one hangs.

| Step | Driver | Standard |
|---|---|---|
| Start the Game (`setup_ready`) | `onDecksStart()` (the Decks panel's START THE GAME) or `State.resolve_decision()` — **only after the Step 0 chain**, never as a substitute for it | ✅ |
| **TERRAIN ORDER roll** (`setup_bid_tiebreak_roll`, raised **twice**) | `State.resolve_decision(<number>)` | ✅ |
| Terrain | `Placement.request_skip('player1')` + `…('player2')` | ⚠️ skips, does not place |
| Husks | `Placement.auto_place_husks()` | ⚠️ preset positions |
| Mulligan | `onDecisionBtn1({color='Red'})` — btn1 keep, btn2 mulligan | ✅ |
| Setup bid | `State.resolve_decision('<Card Name>')` — a **card-name string** | ⚠️ bypasses the drag |
| Bid reward (`setup_bid_choice`) | `onDecisionBtn1({color=…})` — btn1 zone, btn2 initiative | ✅ |
| Deployment corner | `onChooseDeploymentZone_N(nil, '<Colour>')`, N ∈ 1..4 | ✅ |
| **Who deploys first** (`deploy_order`) | `onDecisionBtn1(…)` = "I go first", `onDecisionBtn2(…)` = opponent | ✅ |
| Stage a unit | `State.resolve_decision({card_name='…'})` — echo debited immediately | ⚠️ bypasses the drag |
| Finish staging | `State.resolve_decision('done_staging')` | ✅ |
| Place a unit | `State.resolve_decision({staged_idx=1, position={x,y,z}, standee_obj=obj})` | ⚠️ position chosen by hand |
| Equip sub-phase (`deploy_equip_select`) | btn1 = `"done"`; **btn2 opens the attachment swap** | ✅ |
| Swap pickers (`deploy_swap_source` → `deploy_swap_target`) | `onUnitTargetClick(<standee obj>)`; btn1 = cancel | ✅ |
| **Who activates first** (`action_first_activator`) | `onDecisionBtn1(…)` = "I go first", `onDecisionBtn2(…)` = Defer | ✅ |
| Activate a unit | click the model's `onUnitActivateClick` button, or drive the `action_select_unit` decision | ✅ |

`standee_obj` may be **nil** — the unit is then logically real and physically invisible.

Four notes on the new rows:

- **The TERRAIN ORDER roll is now the first prompt of the game**, and it is raised once per player.
  It is not a new decision type: `Bidding.roll_off` raises `setup_bid_tiebreak_roll` and the terrain
  roll is distinguished from a setup-bid tiebreak by `context.label == "TERRAIN ORDER"` alone. In
  play, `Combat.await_player_roll` supplies the value from a physical d20;
  `State.resolve_decision(<number>)` short-circuits that. For a *deterministic* run set
  **`Bidding._die_roll_fn`** instead — `roll_off` calls it twice and bypasses the prompt flow
  entirely, so no seat handoff and no roll detection are involved.
- **`deploy_order` and `action_first_activator` share one two-button envelope**, and both are
  remapped at render time from the live initiative holder (`UI_Decision._show_deploy_order` /
  `_show_action_first_activator`). Drive them by clicking, not by copying the literals out of
  `DECISION_BTN_CHOICES` — those are only the player1-has-initiative case. On `action_first_activator`,
  btn2 ("Defer") is read as *the opponent goes first*; it writes
  `State.activation_order.first_activator` and deliberately leaves `last_player` nil, so the Seize
  the Initiative swift window still opens.
- **The deploy-phase attachment swap** is reached from `deploy_equip_select`'s btn2, which is only
  rendered when `context.can_swap`. It then runs `deploy_swap_source` → `deploy_swap_target`, both
  answered by per-unit Target buttons (`onUnitTargetClick` → `{ target_id }`). Cancel on the target
  picker steps *back* to the source picker, not out of the flow.
- The **standee claim** and **card binding** primitives are covered below.

#### Two facts that bite once you are past setup — measured live, S35

Both are cheap to state and both cost a debugging round when they were not.

- 🔴 **ONE channel per activation.** `Spells.can_play_spell` refuses a second channel while
  `State.current_activation.channel_played` is true ("already played a channel this activation"), and
  `Spells.play_spell` calls it **first**, before the undo snapshot and before any echo is deducted —
  so the refusal is **pre-charge and silent**: it comes back only as the returned
  `{ valid = false, reason = … }`, nothing is printed, nothing is spent, and a driver that ignores the
  return value sees a card that "did nothing". Casting two channels in one driven activation is
  therefore not a scenario; it is a broken scenario that looks like a broken card. **Give each cast
  its own activation**, or clear the flag deliberately. The gate is not absolute — **Dual Spell**
  allows a second when the first came from hand and fewer than two have been played
  (`channels_played_from_hand`) — so "it worked once" is not counter-evidence. §4 has the companion
  trap: the slot walk asks *every* slot before this gate runs, so a doomed second cast still
  interrogates a seat.
- **`Engagement.update()` after any repositioning by fiat.** `Engagement.is_engaged` /
  `is_engaged_with` / `get_engaged_enemies` all read the cached `Engagement._engaged_pairs` table, and
  `Engagement.update()` is the only thing that recomputes it. Writing `unit.position` directly — which
  is how a seeded scenario places units — leaves the cache describing the *old* board, so `is_engaged`
  answers false for two models standing on top of each other — and `get_retaliators` /
  `check_retaliation` return the same stale answer, because they are `get_engaged_enemies` with the
  skill exemptions in front. Call `Engagement.update()` in the same exec, before asserting anything.

### The best worked example in the tree

`spec/setup_order_spec.lua` drives the whole chain — roll → terrain → husks → mulligan → setup bid →
corner → deploy — as an executable, with both `Bidding` and `Placement` loaded so the module
hand-offs are real. Read it before writing a new driver; it is shorter than re-deriving the order.
Its header is also honest about what a green run does **not** prove: it calls
`Placement.on_drop_terrain` / `on_drop_husk` directly, so nothing downstream of `main.lua`'s
`onObjectDrop` dispatch is covered; `ui.lua` and `bridge.lua` are not loaded at all; and the d20
window has zero width because the auto-resolver answers synchronously.

### Getting a model onto the table

**Setup does place standees.** The old claim here — "no standee is ever placed by setup", because the
precon bags have no `Models` sub-bag — was measured false on 2026-08-08. The `Models` sub-bag exists
in every Seeker Deck bag (e.g. `9672f9` under "Auric Seeker Deck", 15 children), `Setup.place_models`
runs, and a real two-seeker unpack leaves **27** models on the table. Each gets an `origin:x,y,z`
GMNote recording its tray slot — the integration point `Bridge.return_standee_to_origin` sends it
back to.

Two paths still have no model source at all: **Deck Importer and Skip-seekers never call
`unpack_deck_box`** (both only on the old path since 2026-12-27; the Decks screen's Custom deck unpacks the
Seeker's box and tops the models up from the pool). `Bridge.take_standee_from_pool(card_name, owner, cb)` covers them, sourcing from
the top-level Miniature Pool (`Config.GUIDS.miniature_pool` = `9cd3b2`, 132 minis) and writing the
same `origin:` GMNote.

🔴 **The type filter was the real blocker, and it is fixed.** Every standee in the game reports live
`obj.type == "Generic"` — a full table census read `Custom_Model = 0`, `Generic = 83`. The old
`STANDEE_OBJECT_TYPES = { Custom_Model, Figurine }` therefore matched *nothing*,
`Bridge._resolve_standee` returned nil for every model in the game, and **`claim_standee_for_card`
had never once succeeded in this engine's history**. The earlier belief that the minis were
`Custom_Model` came from reading the save JSON's `Name` field; in TTS the save-format `Name` and the
runtime `obj.type` are different things.

A blanket widen to `Generic` would have been worse than the bug: husks and deploy-zone markers are
`Generic` too, and grabbing one as a unit's model is a corrupted board. The admission is therefore
split across two layers. `Bridge.is_standee_object` gates on type plus a **name deny-list**
(`Bridge.NON_STANDEE_NAMES` → "Husk"; `Bridge.NON_STANDEE_NAME_PATTERNS` → `"Deploy Zone$"`, both
matched after the `" <digits>"` duplicate suffix is stripped). The claim scan then adds the
name→card match (`Bridge.standee_name_matches`) and excludes anything already spoken for — units,
husks, the husk tray and `State.terrain_pieces`. Live: **31 standees accepted, 8/8 husks and 4/4
deploy-zone markers rejected.**

Live-confirmed end to end on 2026-08-09:

- `Bridge.claim_standee_for_card("Twinblades Skirmisher", "player1", pos, cb)` →
  `true, "21a55e", "Twinblades Skirmisher 3"`.
- ⚠️ **The callback's second argument is a GUID *string*, not an object** — this cost a live round
  trip. Signature: `cb(success, guid, detail)`. `Bridge.take_standee_from_pool` is the one that hands
  back an object, and it is the **fourth** argument: `cb(success, guid, name, obj)`.
- The claimed model kept its `origin:16.500,1.100,-17.000` GMNote and its bar initialised to 10/10.
- `Combat.apply_damage("probe1", 4, {})` → engine 6/10, **bar 6/10**. That closes the S24 report
  ("Herald took 4 retaliation damage, engine 18 → 14, model still read 18/18").
- `Bridge.return_standee_to_origin("21a55e")` settled the model at exactly (16.5, 1.0, −17.0).

🔻 **Answered 2026-08-10 — do not re-ask.** This used to read "not yet confirmed, and only a human
can": whether a *claimed* model's facing reads right, whether a claimed model is distinguishable
from an unclaimed one, and whether the reserve grid reads sensibly. The user checked all three at
the table and they passed. The standing list of what genuinely still needs a human is
[`live_verification_debt.md`](live_verification_debt.md).

Taking a mini by hand still works and is still the quickest way to get an arbitrary model out:

```lua
local pool = getObjectFromGUID('9cd3b2')        -- Config.GUIDS.miniature_pool
local obj = pool.takeObject({ guid = '<mini guid>', position = {x, 2.0, z}, smooth = false })
obj.setPosition({ x, 1.1, z })
obj.setRotation({ 0, yaw, 0 })                  -- Bridge.STANDEE_FACING_Y: p1=0, p2=180
```

`takeObject` with `smooth = false` returns a usable object in the **same** exec — but read the
one-frame script trap in §4 before you touch its HP bar.

The rest of the physical-binding surface, for completeness:
`Bridge.take_card_to_deployed_area(player_key, card_name, source, cb)` parks a summoned unit's
physical card in the owner's deployed-card row and is what sets `unit.card_guid`;
`HudCompat.read_health(obj)` / `HudCompat.set_health(obj, current, max)` / `HudCompat.resync_health()`
are the HP-bar read, exact-delta write, and board-wide repair-and-report.

---

## 3. Geometry you need to place anything

- `Config.DEPLOYMENT_CORNERS` = (±**15**, 0.95, ±15); zone arc radius **6**. ⚠️ These were ±15.7
  until S26 — a centre 0.7″ diagonally *outside* the mat, so every zone was ~0.7″ too small on each
  edge. Anything you read that assumes 15.7 predates 2026-08-10.
- `Config.BATTLEFIELD_BOUNDS` x/z ∈ [−15, 15]. The mat is **square, 30×30, centred on the origin**.
  Do NOT trust `getBounds()` on the "Battlefield" object (`0476b1`): it reports 39.88 in x because
  its bounds include the card racks off to +x (bounds centre x = +4.94, x spanning [−15.00, 24.88]).
  The −x and −z edges at −15 are real; the +x one is not.
- Valid, used live: p1 zone 2 → `(-13.5, 1.1, 13.5)`; p2 zone 3 → `(13.5, 1.1, -13.5)`.
- 🔴 **The corner itself is not a legal placement, and the refusal message points at the wrong
  number.** Measured 2026-08-17: `Bridge.place_unit(pk, idx, { -15, 1.1, -15 })` returns
  `valid = false, reason = "standee base not fully inside deployment zone"`. A `DEPLOYMENT_CORNERS`
  entry is the **outer** corner of the mat, so what actually refuses it is the *board-edge* half of
  `_full_base_in_zone` (`bridge.lua`) and not the arc: the centre must sit **at least one base
  radius inside every `BATTLEFIELD_BOUNDS` edge** *and* within `6 − base_radius` of the corner.
  Move ~2″ inboard and both tests pass — **(−13, −13) and (13, 13) each succeeded first try**.
- ⚠️ **Search with `Bridge.validate_placement`, commit with `Bridge.place_unit`.** They share the
  predicate, but `place_unit` **consumes the staged entry** on success, so probing for a legal spot
  with it costs you a unit the moment you guess right. There is no `Placement.validate_placement`
  (that name has never existed); the placement-side validators are
  `Placement.validate_terrain_placement` and `Placement.validate_husk_placement`.
- **The printed arc on the board texture is 6.32″, not 6.00″** — fitted at 155 px/inch in all four
  corners, spread ±0.02″, centred exactly on the mat corner. Ruled 2026-08-10: **the rules win, the
  engine stays at 6.00″**, so the drawn overlay sits ~0.32″ *inside* the printed line on purpose. It
  shows where a drop is actually refused. Do not chase the art.

🔑 **Base radius has three values, and CLAIMING A MODEL CHANGES THE MEASUREMENT without moving
anything.** This cost a live round trip on 2026-08-10.

| Model | Base radius |
|---|---|
| Seeker-deck standee | **0.591** (bounds 1.181 wide) |
| Miniature Pool mini | 0.885 (bounds 1.77 wide) |
| Engine fallback (`guid_<uid>`, no object) | 0.75 |

Two units 2.2″ apart centre-to-centre are **within** 1″ rim-to-rim while logical-only (0.75 → gap
0.70) and **outside** it once real seeker standees are claimed (0.591 → gap 1.018). Position your
fixtures *after* claiming, or against the radius you will actually have.
- Placement spacing, for driving terrain and husks: `Placement.MIN_TERRAIN_SPACING` = **3"**,
  edge-to-edge (`Geometry.polygon_min_distance`). `Placement.HUSK_HUSK_DISTANCE` = **10"** rim-to-rim,
  i.e. `Placement.husk_min_center_distance()` = **10.8"** centre-to-centre at
  `HUSK_BASE_RADIUS` 0.4. A husk must also sit fully inside `BATTLEFIELD_BOUNDS` and clear of every
  deployment zone at `zone_radius + HUSK_BASE_RADIUS`.

Always confirm with `Bridge.validate_placement(pk, pos, obj) -> ok, reason`,
`Placement.validate_terrain_placement(fp)` or `Placement.validate_husk_placement(pos)` rather than
trusting the arithmetic.

---

## 4. Traps that will silently corrupt a scenario

### 🔴 4.0 — Traps that make the engine look broken when it is not

#### The live world is NOT your edited JSON — Save & Play pushes scripts, not object state

**Added 2026-09-05 (S34 pre-work), settled at byte level.** The bridge's push is External-Editor
`Save & Play` (messageID 1): it carries the Global script (+UI) and TTS reloads its own current
game around them. **Out-of-band edits to the save/mod JSON — patcher runs, ported objects —
reach the live world only when TTS loads the file fresh from disk.** Measured: the live
Miniature Pool held 156 standees with the UNPATCHED `ModifyMaxHealth` body while the same
object in BOTH files was byte-verified patched (and the same world simultaneously showed
post-patch pack-bag ids, so provenance can be *mixed*, not merely stale). Every offline check
was green; the ModIntegrity banner fired anyway, purely on stale in-memory scripts.

Rules: verify mod-side patches against the FILES plus a fresh from-disk load, never a driven
session's world; and never conclude a patch regressed from a banner inside a driven session —
compare the file's bytes first.

#### `setLuaScript` does not restart an object's VM; `obj.call` on a missing function silently no-ops

**Added 2026-09-05 (S34 pre-work), measured driving the importer.** `obj.setLuaScript(src)`
updates the TEXT (`getLuaScript` returns it) but a top-level `reloadBeacon = 42` appended that
way never executed — the running instance keeps the old chunk. `obj.reload()` after it makes
the new script live (globals reset; inline any values the new code needs — `setVar`s die with
the old instance). Meanwhile `obj.call("missingFn")` returns quietly (no throw, no print), so a
trampoline that never took effect looks exactly like one that ran and did nothing. Beacon it.

Related: cards sitting in a player's TTS **hand** are invisible to `getAllObjects()` — probe
`State.players[pk].hand` or capture the screen instead of concluding a give/spawn failed.

#### `setPositionSmooth` on an object that is ALREADY smooth-moving is silently refused

**Added 2026-09-05 (S34 Stage H), measured live.** TTS refuses a `setPositionSmooth` while the
object's previous smooth move is still in flight — no throw, no print, the second move just never
happens. Measured: the position walk's accept-path snap-home (smooth, to the anchor's logical
position) was still gliding when the Telekinesis resolver issued its own `setPositionSmooth(dest)`;
the resolver's move was swallowed and the standee ended HOME while `unit.position` said destination —
a physical/logical desync on the SUCCESS path that every busted spec missed, because the mock happily
queues both. The engine-side fix: any snap that something else will move *after* must be an instant
`setPosition` (the walk's accept snap is; the terminal snaps stay smooth). The driver-side lesson:
after any sequence that issues two moves on one object in one frame, read the position back in a
LATER exec and compare against the logical value before believing either.

#### The board looks EMPTY after a driven deploy — the placement shortcut binds a model, it does not move one

**Added 2026-08-16 (S30), measured live while taking a screenshot for the user.** Drive a deploy
through the §8.6 shortcut

```lua
State.resolve_decision({ staged_idx = 1, position = { -13.75, 1.1, -13.75 },
                         standee_obj = getObjectFromGUID("<standee guid>") })
```

and everything the engine reports is correct: the unit exists, `unit.position` is the drop point, and
`unit.guid` is the standee's GUID. **The model is still in its tray.** Read it back and you get
`Thundersteps guid=b74532 obj=(-26.5, 1.0, 22.0)` — the tray slot, 30″ from where the engine believes
the unit is standing.

**This is not a defect.** `Bridge.place_unit` never repositions a standee, and it should not: in the
real flow the player has *already physically dragged* the model to that spot, and the drag is what
produced the drop event in the first place. The shortcut skips the drag, so nothing ever moves the
model. `standee_obj` is read for its **GUID and name only** (`getGUID` / `getName`).

Why it is in this section rather than §7: a screenshot taken after a driven deploy shows an **empty
battlefield with both warbands still in their trays**, which reads exactly like "the standee layer is
broken" — the same false headline shape as S27's HUD claim. It is not. Sync the models yourself
before capturing anything:

```lua
for uid, u in pairs(State.units) do
    if u.guid and u.position then Bridge.move_unit(uid, u.position) end
end
```

⚠️ Note the asymmetry with the `standee_obj = nil` case documented in §8.6. Both leave the board
looking wrong, but for opposite reasons — nil means *no model was ever claimed* (logical-only unit,
no Target button can render), while a real `standee_obj` means the model **is** bound and merely
parked. Only the second is fixable with `Bridge.move_unit`.

#### The camera commands do nothing — the host is seated as **Blue**

**Added 2026-08-16 (S30).** `Config.CAMERA` names `yaw_player1` first and `setup.lua` calls
`Player[player_color].lookAt`, which makes `Player["Red"]` the obvious thing to reach for. On this
machine the host is **Blue**: `Player.getPlayers()` returns one entry, `Blue`, with `host = true`.
`Player["Red"].lookAt(...)` returns cleanly and changes **nothing on screen**, so a capture silently
uses whatever view the user last left — and two identical screenshots in a row look like a broken
screenshot script rather than a camera call aimed at an empty seat.

Read the seat, never assume it:

```lua
local host
for _, pl in ipairs(Player.getPlayers()) do if pl.host then host = pl end end
host.lookAt({ position = { 0, 1, 0 }, pitch = 72, yaw = 180, distance = 44 })
```

`yaw = 180` orients the view from player2's corner; `yaw = 0` from player1's. Deployment zones sit at
opposite corners of a 30×30 mat, so any framing that shows both warbands is wide — `distance = 44`,
`pitch = 72` fits the whole mat with the husks legible.

#### `onObjectEnterZone` fired in the SAME exec as the lift — the bid never registers

**Added 2026-08-16 (S29), measured live.** This is a *different* trap from the same-position one
below, and it bites first. §8.10's EXEC 7 shows the lift and the zone-enter in one block:

```lua
card.setPosition({ lift_x, 2.0, 0 })
onObjectEnterZone(zone, card)          -- ⚠️ same exec
```

Run verbatim and **nothing happens**: `State.pending_decision` stays `setup_bid`, the seat never
advances, and **nothing is printed**. `onObjectEnterZone` resolves the card through
`Bridge.detect_zone_card`, which returns nil while the card is still registered in the hand zone —
and the handler's nil branch is a **deliberate silent return** (a comment there explains why:
engine-animated cards clip through the shared bid zone and surfacing "Unrecognized card" would be
noise). So a driver gets the same silence as a legitimate non-event.

**Split it into three execs**, one per line: lift · zone-enter · confirm. Diagnose it by calling
`Bridge.detect_zone_card(zone_guid, card)` directly in a later exec — it returns the real card name
and owner once the move has landed, which tells you the failure was timing and not detection.

**And note the confirm is a direct UI prompt, like placement** — `show_bid_confirm` does not go
through `State.set_pending_decision`, so `pending_decision` still reads `setup_bid` after a
successful zone-enter. Poll for the *next* decision (`setup_bid_choice`), never for a confirm.

#### The standee base radius is ~1.15″, not 0.75″ — guessed placements get refused silently

**Added 2026-08-16 (S29), measured live.** `Bridge.validate_placement` refused two units 2.24″ apart
with `would overlap deployed_deadeye_archer_1 (rim-to-rim -0.05")`, so the combined radii are ≈2.29″.
It also refuses a centre placed within about a base-radius of the deployment arc **or of the mat
edge** — `standee base not fully inside deployment zone` at x = −15 on a ±15 mat.

Do not guess coordinates. **Search:**

```lua
local found
for x = -14.5, -9, 0.25 do
    for z = -14.5, -9, 0.25 do
        if not found and Bridge.validate_placement("player1", { x, 1.1, z }, nil) then
            found = { x, z }
        end
    end
end
State.resolve_decision({ staged_idx = 1, position = { found[1], 1.1, found[2] } })
```

`validate_placement` returns `ok, reason` — print the reason rather than retrying, it names the
blocking unit and the rim-to-rim shortfall.

⚠️ **A refused placement leaves the unit STAGED and the prompt unchanged** (`deploy_place`, same
seat). It looks identical to "the call did nothing". Poll
`#State.deploy_state.staged[<pk>]` to tell them apart.

#### A file-local read from a bridge `exec` is empty, and that is not a defect

**Added 2026-08-16 (S29).** `BID_DECISION_TYPES` (`main.lua`) and `CARD_PICK_TYPES` (`ui.lua`) are
`local` to their chunk. A probe like `for k in pairs(BID_DECISION_TYPES)` returns **nothing** while
the real handler in the same file reads them perfectly. An empty probe result here is a **scope
artefact**. Test such gates *behaviourally* — drive the global and read the state change — or probe
an exported accessor.

#### Both bid cards lifted to the same position — the setup chain stalls with no error

**Added 2026-08-15 (S28), measured live.** §8.10's EXEC 7 lifts the setup-bid card clear of the
hand zone. If you use one position for both seats — the shape this file used to print,
`card.setPosition({ 0, 2.0, 0 })` — the two cards land on the same point and TTS **auto-groups
them into a Deck**:

```
Deck/add0d7 @(0.0,1.1,0.0) n=2
```

The bid then **resolves correctly** — hands 7→6 each, one banish each, `State.initiative` set —
but **`setup_bid_choice` is never raised**, leaving `State.pending_decision = nil` and
`State.deploy_state = false`, with **no error printed anywhere**. It reads exactly like the engine
dropping a decision.

**How to tell it is you and not the engine**, in order:
1. `UI_Decision.show({ type = "setup_bid_choice", player_key = "player1", context = { options = { "deployment_zone", "initiative" } } })` — if it returns **`true`**, the panel renders fine and
   the stall is not a render refusal.
2. Sweep for a `Deck` near the drop point:
   `for _,o in ipairs(getAllObjects()) do local p=o.getPosition() ... end` — a `Deck` with
   `getQuantity() == 2` where you put two cards is the answer.

**Fix:** offset the lift per seat (`-3` and `+3` work). Anything more than about an inch apart.

This is the same hazard the engine itself is written around — two coincident **unlocked** Cards
merge — so it is worth internalising: *any* driver that positions two cards should give them
different positions, not just this one.

#### The cast "did nothing" — and the OPPONENT was interrogated first

**Added 2026-08-17 (S31), measured live.** A driven channel cast returned with the target's HP
unchanged, the echo unspent and the card still in hand — after the engine had raised a prompt at the
**other seat** and had it answered. It reads like a walk that composed a spell and then dropped it.
It is not.

**The order is: walk every slot, THEN check whether the cast is legal.** `Spells.can_play_spell`
refuses a second **channel** in one activation (`effects/spells.lua`, *"already played a channel this
activation"*) and is called from inside `Spells.play_spell` — i.e. *after* `Phases._walk_target_slots`
has finished asking. So every slot of a doomed cast is still asked, including a slot carrying
`answered_by = "opponent"`. Measured: a second Dilemma of Fate in one activation made **player2**
answer a mode prompt for a cast that could never happen.

**Before reporting an engine defect, read `State.current_activation.channel_played`.** If it is
`true` the refusal is the rule, not a bug. The gate is not absolute — a unit with **Dual Spell** gets
a second channel provided the first came from hand and fewer than two have been played
(`channels_played_from_hand`) — so "it worked once" is not counter-evidence.

The walk does no engine work until the last slot resolves, so nothing is spent by the wasted
interrogation. What it costs is a **seat handoff and an answered prompt that changed nothing**, which
is a real annoyance in play — it is **register row B-5, OPEN**
(`docs/architecture/deferred_interactions.md`), not a curiosity.


These do not corrupt the scenario. They corrupt the **conclusion**, and that is more expensive:
every symptom points at engine code that is fine, so the session spends itself investigating a
non-defect. S27 lost most of a session to exactly this and published three false findings.

- **A driver that skips the mod's own UI chain produces states no player can reach.** This is the
  whole class, and Step 0 is the instance that cost the most: calling `Setup.commit_start_game()`
  directly skips `UI_Engine.show()`, the deck-box unpack and the pile labels — so the HUD is hidden,
  the decks are empty and the mod's menus are still up, and each of those presents separately as an
  engine defect. Two S27 "discoveries" (HUD never renders; husks ship off-table so placement is
  stuck) were nothing but this one mistake seen from two angles.
- **Ask how a player would reach the state you are looking at, before you report anything about it.**
  If the answer is "they could not", the defect is in the driver. This is a cheap question and it
  would have saved the session.
- **A screenshot of an unreachable state is not evidence.** It is a truthful capture of a state that
  does not exist in play. Reachability first, then the capture, then the claim.
- **`UI.getXml()` returns a COMPACTED document.** TTS strips comments and indentation on read, so the
  save's 18708-char XmlUI reads back as **13237**. That 5471-char gap is formatting, **not
  truncation** — do not conclude the XML was cut off from a length comparison. Count ids or read
  attributes instead. (This is the one durable fact salvaged from the false HUD investigation.)
- **Failure by return value, not by throw.** `Placement.auto_place_husks()` returns `false, reason`
  (`placement.lua:2336`), so a `pcall` around it reports `ok = true` and the driver sails on. Read
  the boolean, not the pcall.
- **`setPositionSmooth` has not arrived by the time your exec returns.** Every engine mover that
  animates — `Bridge.return_standee_to_origin`, `_park_deployed_card`, `Placement.on_drop_husk`'s
  legal-position nudge (`placement.lua:2078`) — is still in flight when the chunk finishes, so a
  same-exec `getPosition()` reads the OLD coordinates. S27 recorded a card as "never moved" on
  exactly this. **Read positions in a LATER exec**, and when the physical position is the assertion,
  say which exec it came from. Engine truth (`State.units[uid].position`) is synchronous and is
  usually the reading you actually wanted.

#### 4.0.x — A scripted deploy left the unit's card in the HAND ZONE (pre-S40), and everything measured relative to it measured the hand zone

Added 2026-09-14 (S40), the day audit item CA-45 (dock) was retracted. `Bridge.place_unit` parks the unit's
card in the deployed-card row with `_park_deployed_card(card, target, rot, lift_first)`, and until S40
passed `lift_first = false` — correct for a drag, whose card is already on the mat, and silently
wrong for a card still inside the hand zone, which TTS re-lays out in the hand the moment a smooth
move is issued. So every scripted deploy in S27–S39 left the unit's card in the hand bar, locked, at
(x, 3.70, −28). Three S39 measurements of "the deployed-card row at |z| = 28" were measurements of
player1's hand zone (centre (0, 5, −28), scale (15, 7, 6)), and an attachment docked 2.5″ behind such
a card was docked *inside the hand zone* and laid out as a hand card. **Nothing was wrong with the
dock.** Fixed: `place_unit` lifts first when `_card_is_in_seat_hand` says the card is hand-owned.

How to tell you are in this trap: a "deployed" card whose y is ~3.7 and whose |z| is 28 while
`Bridge.DEPLOYED_CARD_POSITIONS` says the row is at |z| = 19.5, y = 1.05. Read the hand zone's
position and scale (`getObjectFromGUID(Bridge._hand_zone_guids[pk])`) before believing any geometry
near it.

#### 4.0.y — A card drawn in the SAME exec is still sitting at the deck home, and a 3→1 drain reads as headless

Added 2026-09-14 (S41), from the live drive that found it. Two traps, one root:

**A by-name draw's card spawns AT THE DECK HOME and glides.** `Bridge.draw_card` takes with
`position = <hand zone>` and TTS's default `smooth`, so the card appears at the deck (y ≈ 1.0, distance
0.00 from the home — inside the lone-Card scan's y-band) and animates to the hand zone over ~30
frames. Eight `Bridge.draw_card` calls followed in the same exec by a deck take on the collapsed deck
left eight resting-height Cards at the home; the lone-Card scan picked one of them, the name check
refused, and the take was repaired to the top. `isSmoothMoving()` reads **true** on such a card from
the very frame of the take until it lands, **false** on the resting lone card — that is the filter
the engine uses now. If you drive a draw and a take in one exec and a take "cannot find" a card the
engine says is on top, this is why; split them across execs or expect the smooth-moving skip.

**A deck drained to one card is a `Card`, not a `Deck`, and `Phases.shuffle_deck_if_synced` reads that
as headless.** The guarded shuffle compares the engine list against `Bridge.deck_card_names`, which
answers nothing for a lone Card, so a tutor's terminal shuffle on a one-card deck takes the logical
arm. Pre-existing; now common in drives because the last card is finally mirrored.

**And a stale prompt from a seeded activation queues every legacy prompt behind it.** Beginning an
activation with `Actions.begin_activation` while `action_first_activator` is still pending leaves that
prompt orphaned; a Chaotic Impulse raised during a later defeat is `enqueue_decision`'d BEHIND it and
never renders. A real defeat happens inside an action with nothing pending. Resolve or clear the
orphan before triggering reactions.

#### 4.0.z — A driven unit with no standee is DESTROYED card-first on defeat, and a seeded `apply_damage` parks its reactions behind the open action prompt

Added 2026-09-15 (S42), from the live drive of the deck→dock take, the attachment discard and
Andravon's Protection. Four traps and one measurement:

**`standee_obj = nil` makes `unit.guid` alias `unit.card_guid`, and the defeat path destroys the
CARD.** `Combat.process_defeat` calls `Bridge.return_standee_to_origin(unit.guid)`, whose last resort
is `destroyObject`. A unit placed with the driver shortcut and no standee has `guid == card_guid`
(measured: `guid=c1453f card_guid=c1453f`), so the "model" it removes is the unit card: after the
defeat the card was not a loose object, not a row in any Deck (scanned every Deck by row GUID) and
not in the hand zone, while its name sat in the logical discard. A seat always drops a standee, so
this cannot happen in play. Bind a standee (§2, "Getting a model onto the table") before defeating a
driven unit if the card's fate is under test — the attachment's card is unaffected (it moved to the
pile correctly; that was the thing under test).

**A seeded `Combat.apply_damage(..., on_complete)` while an action prompt is OPEN never completes.**
Andravon's Protection (and every enqueue-shaped reaction) `enqueue_decision`s behind the live prompt,
so the damage drain suspends with `on_complete` unfired and `State._decision_queue` holding the
reaction. Ending the activation raised the other seat's `action_select_unit` instead of promoting it
(the trailing drain only runs when a resolve leaves the slot EMPTY). `State.clear_pending_decision()`
followed by `State._drain_decision_queue()` promoted it. In the real attack path the action prompt is
already gone when damage drains — the same prompt raised inline through `Actions.perform_attack`
seconds earlier. Seed damage only with nothing pending, or drive the attack.

**A scripted cast leaves the spell card in the hand zone.** `UI_Decision.resolve({action="spell"})`
never arms `Bridge.capture_spell_drop` (no drag), so the cast card stays in the seat's hand zone and
the discard pile stays empty. The seat drags; the capture fires. Not a defect; do not report the
empty pile.

**Scripted resolves do not redraw the HUD.** A prompt answered with `State.resolve_decision` stays on
screen until the next prompt renders — a capture after a scripted answer shows the OLD prompt with
`State.pending_decision == nil`. Read state, or capture only after a prompt the engine raised itself.

**Twenty `takeObject`s to one spot auto-group into a Deck**, and `EffectRegistry.unequip_attachment_at`
used as a seed fires the item-destroyed echo (Hammerhaft's Heritage: +2). Book both.

**Measured, and worth keeping: `putObject` is SYNCHRONOUS in `getData()`.** On a 23-row box, take one
row (22), `putObject` it back and read `getData()` in the same exec: 23 rows, the put GUID present,
`getQuantity()` 23. A "the box is one frame behind the engine after a putObject" premise is false —
S42's Task C reasoned a `Bridge.draw_card` hazard from it that does not occur.

#### 4.0.aa — Four driver facts from the S43 drive (a real game, rounds 1–3), none of them engine defects

Added 2026-09-17 (S43), from driving the Hammerhaft "may draw" prompt through deploy equip, Barter,
Call to Arms, a real defeat and Reforge.

**A round-2+ placement is a REINFORCEMENT and must land within 1" rim-to-rim of a friendly unit.**
`State.resolve_decision({ staged_idx, position })` in round 2 refused `(11, 1.1, 11)` beside a
Skirmisher at `(13, 13)` with *"Place failed: no valid reinforcement anchor nearby (closest … rim-to-rim
2.66" — need 1.00" or less)"*, and `(13, 1.1, 11)` (2" centre-to-centre) passed. The corner test from
round 1 (§8.10 EXEC 9) does not apply after round 1. Capture the chat around a refused resolve — wrap
`printToAll` in the same exec — rather than guessing at the reason from a nil return.

**The activation's swift window EATS a scripted action envelope.** Activating a unit whose opponent
holds a reactive swift raises `swift_reaction` first; a `UI_Decision.resolve({ action = "attack" })`
sent then is consumed AS THE WINDOW'S ANSWER (declined) and the action prompt appears afterwards
with nothing done. Read `State.pending_decision.type` after every activate; answer the window (or
`"decline"` it) before the action.

**An attack envelope carries its target inline, and defaults to MELEE.** `{ action = "attack" }`
alone prints *"Attack failed: target not found"*; `{ action = "attack", target_id = uid }` with a
range-6 unit 5" away printed *"target out of melee range"*. Seed the target adjacent for a melee
kill, or drive the ranged shape the seat's Target button sends.

**The bridge's Python printer crashes on non-ASCII chat.** A captured chat line holding `→` raised
`UnicodeEncodeError: 'charmap'` in `tts_test_bridge.py`'s result print — AFTER the Lua ran, so the
action happened and only the reading was lost. Run the bridge with `PYTHONIOENCODING=utf-8`, or
`gsub("[\128-\255]", "?")` captured text before returning it. And a chat capture that ends in `}`
alone is the same crash's other face: the JSON pretty-printer choked, re-read the state.

Also measured, for D-18: **`group({card_a, card_b})` returns the new Deck in the SAME frame**, type
`Deck`, quantity 2, with a **fresh GUID** (885e03 — neither card's), and both source card objects
resolve to nil from that frame on. A caller that needs the regrouped deck's GUID reads it off
`group()`'s return value; nothing needs a frame wait.

#### 4.0.ab — Four driver facts from the S44 drives (three real games), none of them engine defects

Added 2026-09-25 (S44), from driving D-18, CA-51/52/53, the activation guard and the two live-found
freezes.

**Equipping a card in the SAME exec as the `takeObject` that produced it throws a CLR "Value cannot
be null — Parameter name: key".** The one-frame no-script window (§4 above) reaches the registry's
dock arm; the identical `EffectRegistry.equip_attachment(uid, name, guid, { reason = "transfer" })`
one exec later landed. Take in one exec, bind in the next.

**A relic-carrier defeat needs a FREE husk, and the honest path frees one.** All four husks are on
the board from setup; a real relic claim returns its husk to the tray. A seeded relic (no claim)
defeated with all four on the board hits `Endgame.spawn_husk`'s "no free husk in tray … No husk
spawned and the relic was NOT returned to the deck" abort. **Corrected in S45 (CA-56 closed,
R-S45-2): NOTHING MOVES on the abort.** The husk spawn runs first and the physical return is
dispatched only when it handed back an id, so the relic card stays at the dock, the physical deck is
unchanged, and a second amber `[Combat]` line says the relic is out of play until a husk is freed
and warns against moving it by hand. (Until S45 this paragraph said the physical return had already
happened — it had, and it no longer does.) The advice is unchanged and is now the whole workaround:
free a husk with `Endgame.remove_husk("husk_1")` **before** the defeat.

**Deadly Bargain's optional slots auto-skip when there is nothing to pick.** With no unit in the
discard and no Spirit in hand the walk resolves straight after the ally target; do not wait for a
second prompt.

**A collapsed box, built honestly:** drain the deck with real `Phases.draw_card` calls in batches
of five per exec (the drawn cards glide; §4.0.y), then move the last non-item cards to the hand
(logical insert + `deck.takeObject` to the hand zone) so the box is a lone Card of the item you
want. After a Barter swap on it, `getObjectFromGUID(<formed deck guid>)` is nil and the returned
card is the lone Card at the deck home a frame later — the tutored take re-collapsed the
two-card deck; that is the normal outcome, not a failed regroup.

Also measured: `Endgame.remove_husk` returns true and the standee goes home; the new husk spawned
by a banish renders WITHOUT the yellow ring the three setup husks carry (a visual difference nobody
has ruled on); and `DebugSpawn.give(name, "player1")` is callable directly (the `!give` chat
command's own entry) — 🔻 **corrected S45:** it lands ASYNCHRONOUSLY. A hand read in the same exec as the
give did not show the card; the next exec did (§4.0.ac). The S44 "same exec" reading was wrong.

#### 4.0.ac — Seven driver facts from the S45 drives (two real games), one of them not yet ruled

Added 2026-09-26 (S45), from driving CA-55/56/57 and the Decree of Valcaris freeze: a relic claim
off the display, a self-Decree on the active unit, and both arms of a relic-carrier defeat.

🔴 **Relic cards have EMPTY Nicknames — `getName()` is not how you identify one.** Every relic card
in the mod returns `""`; the name lives in `getData().CardID` and resolves through
`Config.map_card_id(data.CardID, data.CustomDeck)`. That is a driver fact and it was also the whole
of CA-57: `Bridge.discover_relic_display` scanned by name and found zero cards in every game, so
`State.relic_display_guids` was always `{}`. It is populated as of S45 — and a display claim needs
it, because that map is where the claim gets the card to dock.

**Claim from the display through the two globals the seat clicks, in this order:**
`onClaimUnitClick(standee_obj)` (arms the claim for the unit whose standee is adjacent to a husk),
then `onRelicDisplayClick(getObjectFromGUID(State.relic_display_guids[relic_name]))`. **The refill
is asynchronous** — read `unit.relic_card_guid`, `State.relic_display` and the slot bindings in the
NEXT exec, not the one that clicked.

**`Bridge.standee_name_matches` takes the standee's NAME STRING, not the object** (`bridge.lua`,
`standee_name_matches(standee_name, card_name)`). To find an unclaimed standee for a seeded unit:
filter `getAllObjects()` by `Bridge.is_standee_object(obj)`, then by
`Bridge.standee_name_matches(obj.getName(), card_name)`, then by *not already being any unit's*
`guid`; `setPosition` it where you want it and pass it as `standee_obj`. Passing the object where a
name is expected fails silently — the predicate simply never matches.

**A spell cast via `UI_Decision.resolve({ action = "spell", … })` leaves its physical card in the
hand zone.** There was no `onObjectDrop`, so `Bridge.capture_spell_drop` never captured a card and
the discard move has nothing to move: the physical hand reads one card MORE than the engine's hand
per scripted cast. Measured again this session; it is the same driver artefact §7 records for S40,
not a card-stranding defect.

**`DebugSpawn.give(name, player_key)` lands ASYNCHRONOUSLY — read the hand in the next exec.**
⚠️ §4.0.ab above says it "lands the card logically and in the hand zone in the same exec", measured
in S44; the S45 drive read the hand empty on the line after the call and correct one exec later.
Treat the same-exec read as unreliable and poll, the way every other take in this file is polled.

**A replacement unit deployed MID-ROUND was not offered an activation that round.** After a Decree
of Valcaris the deployed Cabra Mauler read `exhausted = false` and the phase advanced past it
without ever offering it. **Ruled S46 (R-S46-2): correct.** A spell summon enters play EXHAUSTED
by default (`_deploy_unit` sets `exhausted = opts.exhausted ~= false`), so a Decree replacement is
never offered an activation in the round it arrives, and the ACTIVATED plate on it is right.
Register row L-2 in `deferred_interactions.md` is closed. A scenario that needs the replacement to
act must wait for the next round's refresh.

**Decree of Valcaris needs two answers through two different doors:**
`UI_Decision.resolve({ target_id = <ally_uid> })` for the ally, then
`State.resolve_decision({ card_name = <replacement> })` for the replacement. The first is the spell
walk's slot; the second is an ordinary pending decision raised after it. Read
`State.pending_decision.type` between the two rather than assuming one door answers both.

#### 4.0.ad — The S46 drives: two games in one VM, four object-lifecycle measurements, and a Demanifest

Added 2026-09-26 (S46), from driving CA-7 (the physical teardown) as a class and Demanifest's
physical half: game 1 to round 4 with a claimed display relic, PLAY AGAIN, game 2 through the mod's
chain, then Demanifest on an item carrier and on two relic carriers.

**Four measurements that decide how any code may touch a TTS object handle** (a d20 source `c3961f`
cloned, a mini `759f37` taken from and returned to the Miniature Pool):

| # | Measured | Answer |
|---|---|---|
| m1 | accessors on a handle whose object was DESTROYED in an earlier frame | `isDestroyed()` → true and `getGUID()` → the old GUID are SAFE inside `pcall`; **`getPosition()` is a CLR NullReferenceException that BYPASSES `pcall` and aborts the whole call**; `getObjectFromGUID(old)` → nil |
| m2 | `clone()` handle's `getGUID()` in the SAME exec | already the clone's NEW GUID (`7ce490`, `148e07`), not the source's |
| m3 | the SAME frame after `destroyObject(x)` | `x` is already ABSENT from `getAllObjects()`, `getObjectFromGUID` → nil, `isDestroyed()` → true, and `getPosition()` STILL ANSWERS — the NRE is a later-frame hazard only |
| m5 | `isDestroyed()` on a fresh pool take, a fresh deck take and a fresh clone in the same exec | false for all three — a deferred tail may gate on it |
| m4 | `putObject` into the LOCKED Miniature Pool `9cd3b2` | it WORKS (qty 155 → 156, the GUID in `pool.getObjects()`, `isDestroyed()` true at once); SAME frame the bagged handle is still listed and `getPosition()` answers (mid-flight); NEXT frame it is unlisted, unresolvable, `getGUID()` safe, `getPosition()` the NRE |
| m6 (S47) | `deck.putObject(card)` on an UNLOCKED player deck | **the bag's semantics exactly** — returns the deck, `isDestroyed()` true at once, still listed and resolvable for the rest of the frame, gone next frame. **On a LOCKED deck it is a silent no-op**: returns nil, the quantity does not move, the card stays alive on the table (`pcall` reads ok) — unlike the locked BAG. Unlock → put → relock merges. |

m3 was re-measured on a FULLY SPAWNED clone destroyed in a later exec (86 → 85 in the same call) — it is not a not-yet-spawned artefact.

The rule that follows, and that `Setup.teardown_previous_game` obeys: **off a stored handle read only
`isDestroyed()` / `getGUID()`; re-resolve with `getObjectFromGUID`; call anything else only on the
freshly resolved object.** A deferred `Wait` tail that captured a handle must re-resolve by GUID
before it touches it (`state.lua`, the epoch block, says so since S46).

**The two-game driver.** Game 1: Step 0 (§2) → `onDecisionBtn1()` → one real terrain drop
(`obj.setPosition` + `setRotation` + `onObjectDrop("Red", obj)` + `onDecisionBtn1({color="Red"})`),
skip the rest → `onAutoHusksClick()` → mulligan → two bids → reward/zone/order → one unit per seat
with `card_obj` AND `standee_obj` → action. **Then `confirmPlayAgain()`** — that is the teardown —
and Step 0 again. Measured on the S46 build: game 1 held 213 objects (relic deck clone + four display
cards + a docked relic + two deployed-row cards + two banish cards + a terrain piece + husks + hands
+ standees); `confirmPlayAgain` left **85** = the pristine 80 + the four pile labels (kept on
purpose) + one pristine Custom_Model at x = −47 that was never a derivative. Game 2 at `setup_ready`:
four FRESH display bindings at x = −17, `Bridge.discover_relic_display()` = 4 with no over-count
beacon, `State.husk_tray` = 4 (eight objects named Husk in the world: four at x = −20 and the four
sources at x = −151), decks 30/30. The off-table sources (`05485f` qty 15, `9cd3b2` qty 156, the
d20s at x = 145, the husk sources) never moved.

⚠️ **`Config.GUIDS.relic_deck_active` is NIL between games** (the teardown clears it; the hard-coded
`"d45407"` default in `config.lua` is a stale save GUID). Read it only after `start_standard`.

⚠️ **A relic card's GUID COMES BACK in game 2.** Trapjaw Chain was `bb87d6` docked under the
Revenant in game 1 and `bb87d6` in game 2's display. Cards inside the relic template deck carry fixed
GUIDs in the save; a clone keeps them unless they collide, so once the game-1 copy is destroyed the
game-2 copy reuses the GUID. A driver that caches a relic card GUID across a PLAY AGAIN will resolve
the wrong game's card and never know. Same holds for Umbral Cloak `38311f` (S45 and S46 both saw it).

**Five driver facts from the game-2 drive:**

- **The dealt hand cards have EMPTY Nicknames too** — not only relics (§4.0.ac). Find a hand card
  by `Config.map_card_id(getData().CardID, getData().CustomDeck)`, never by `getName()`. The bid
  driver in §8.10 EXEC 7 needs that resolver.
- **`State.placement.turn` is a NUMBER (1/2), not a player key**, and `State.terrain_trays` is
  keyed `player1`/`player2`. `"player" .. State.placement.turn` is the tray key.
- **The relic claim needs the standee's RIM within 1″ of the husk's RIM**, and the rim uses the
  model's `getBounds()` half-width (0.885″ for the Armored Revenant), not the 0.75″ fallback.
  A Revenant at 2.40″ centre-to-centre from a husk read `rim = 1.118` and was refused; 2.12″ passed.
  `Endgame.can_claim_relic(uid, husk_id)` returns a `{ valid, reason }` TABLE — read `.valid`.
- **`relentless_surge` (Thundersteps) is answered with btn1 = Decline**, not btn2. It is a
  card-pick panel: `DECISION_BTN_CHOICES.relentless_surge = { "decline" }`.
- **One channel per activation.** A second `Demanifest` from the same activation is refused with
  "already played a channel this activation" — the cast is not spent, the prompt returns to
  `action_choose_action`. End the activation and cast next round.

**Demanifest, driven (R-S46-3):** on the Knight of Astaris carrying a deploy-equipped Great Shield
(the ACTIVE unit): the Knight card AND the Great Shield card settled in Red's hand zone at z = −28
one exec later (a `setPositionSmooth`; the same-exec read still shows the dock). On a relic carrier
with all four husks on the board (a seeded relic — the seed skipped the claim that frees a husk) the
ABORT arm fired exactly as R-S46-4 says: nothing moved, two beacons, the relic card left at the dock.
With a husk freed (`Endgame.remove_husk`) and Spelleater Mask seeded on the Priest, a self-Demanifest
raised **Spelleater Mask's own `spell_immunity` prompt** (`{ ignore = false }` lets the spell
through), then: relic deck 11 → 12 with the Mask the LAST row logically and physically, `husk_5` at
(−13, −11) — one 2″ ring step off the vacated (−13, −13) — mastery unchanged, activation nil,
hand-off to Blue.

#### 4.0.ae — The S47 drive: the first two-game session to a WIN, and the PLAY AGAIN button pair

Added 2026-09-27 (S47). Game 1 to a mastery win, `playAgain()` → `confirmPlayAgain()`, game 2
through the chain to a second win. Full account: `docs/progress/phase_2ai.md` §5.

**How to reach game over in a drive.** Play the round out; during the LAST activation of the round
set `State.players.player1.mastery = 40` and end it with `onDecisionBtn1()`. `Phases.advance` runs
the real end phase (`Endgame.process_end_phase` → `check_win_conditions` → `declare_winner`), which
sets `State.game_result`, `current_phase = "game_over"`, fires `on_game_over` (the overlay) and
prints `player1 wins! (mastery)`. Do not call `declare_winner` yourself — the end phase is the thing
under test. `check_win_conditions` needs `m1 > m2`; a tie at 40+ is no winner.

**The PLAY AGAIN pair.** `playAgain()` opens the confirm (`playAgainConfirm`, Yes = `confirmPlayAgain`,
No = `cancelPlayAgain`). Since S47 it hides `gameOverOverlay` first — before that the confirm was
drawn UNDER the overlay (both centred, the engine XML appended after the mod's) and the button
looked dead. `confirmPlayAgain()` is the teardown; hook `printToAll` in the same exec to catch the
`[Setup] Teardown …` beacon. **Count objects one exec later**: S47 read 208 → 122 in the reset's
exec and 85 the next (the pristine 80 + four pile labels + one pristine model, as in S46).

**What the second game's first roll looks like.** The dice are `start_standard` clones, so game 1's
d20s are destroyed by the teardown and `Bridge.get_player_die`'s GUID cache misses and rescans:
game 1 rolled blue `486ece`, game 2 rolled blue `2f6009`, both through `die.randomize()` +
`Combat._on_die_settled(die)` + the `Wait.condition(resting)` poll to the waiter. The overlay also
came back for the second win — ONE `on_game_over` handler across both games.

**Driver facts from this drive:**

- **Clone GUIDs come back in game 2 beyond relic cards**: the terrain piece (`9f377f`) and the
  Cabra Mauler standee (`19e7b7`) had the same GUIDs in both games. Never cache across a reset.
- **`knockback_decision` is not answered by `onDecisionBtn1`** — it is the distance panel:
  `onKnockbackBtn<N>Click(player)` or `UI_Decision.resolve(N)` with N = 0 (decline) .. 5.
- **`andravons_protection` (Sigrith) is a btn1 prompt** that fires on every hit against Red.
- **The setup bid's release poller only arms under a physical drag** (`held_by_color`); a driven
  `onObjectEnterZone` never queues it, so its dead-handle cover is `spec/s47_pollers_spec.lua`.
- **A melee declared at 3.25″ is refused with the AP intact** (pending returns to
  `action_choose_action`, `ap` unchanged) — safe to probe, no `Phases._prompt_action` needed.
- **Positions**: pass `{ x=, y=, z= }` to the deploy place; an `{x,y,z}` array is stored verbatim
  (the engine's `_get_xz` reads both, so nothing breaks, but the shapes then coexist).
- **Unit stats keys are `spd` / `rng` / `hp`**, and the live field is `health`, not `hp`.
- **Round 1 can raise `end_phase_claim_order`** the moment a unit ends near a husk; btn1 then
  `relic_claim` btn1 = Pass.

#### 4.0.af — The S48 drive: a deck-out through the REAL refresh, and what game over now closes

Added 2026-09-27 (S48). One game through the mod's chain (Red = sigrith, Blue = thundersteps), one
unit per seat, two rounds played to the end phase, and a refresh deck-out declared by the real
`Phases.advance` → `_do_refresh` path. Full account: `docs/progress/phase_2aj.md` §5.

**How to reach a deck-out in a drive.** During the LAST activation of a round set
`State.players.player2.deck = {}` (the one stated seed — the physical deck box stays where it is;
say so) and end the activation with `UI_Decision.resolve({ action = "end" })`. Both seats done →
`Phases.advance()` → end phase (no claim possible with the units far from the husks, so it resolves
without a prompt) → round N+1 → `_do_refresh` → player1 draws 2 → player2's first draw declares
the loss. Read back: `State.game_result = { winner = "player1", reason = "empty_deck" }`,
`current_phase = "game_over"`, `pending_decision = nil`, `current_activation = nil`,
`#_decision_queue = 0`, one `on_game_over`, no `[State]` beacon, player2's hand unchanged. Hook the
counters in the exec BEFORE the seed (an `on_game_over` listener and a `printToAll` wrapper), and
restore `printToAll` afterwards — `reset_for_new_game` restores the event bus but not a wrapped
global.

**What the seat sees.** The HUD strip `Round: 3 | Phase: GAME OVER`, the hint *The game has ended.
Dismiss the overlay to review the final board*, the overlay *Player 1 Wins! / Opponent's deck is
empty*, NO prompt panel in the UpperRight slot and no lit bid zone — before S48 the
`initiative_bid_challenger` prompt sat there beside the overlay with the zone lit. (The strip still
reads `P1 Turn` at game over; cosmetic, not in scope.)

**The round-1 end phase does not stop for you.** With no unit near a husk, `process_end_phase`
finds no valid claim and calls its callback straight into `advance()` → refresh → the round-2 bid.
If the seed was meant for round 1's refresh, it has to be in place BEFORE the last activation ends;
S48 missed that window and played round 2 instead (`"pass"` on the bid, `done_staging` on both
`deploy_select` prompts, `onDecisionBtn1()` on `deploy_equip_select`).

**Driver facts from this drive:**

- **Without `Bidding._die_roll_fn`, EXEC 3 raises the real `setup_bid_tiebreak_roll` prompt** for
  each seat in turn (`context.roll_for`), and it resolves with the VALUE:
  `State.resolve_decision(18)` then `State.resolve_decision(7)`. `onDecisionBtn1` does nothing to it
  (it has no button), and `Combat._die_override` is not consumed by it either.
- **The setup-bid reveal has a pause:** `pending` reads nil in the exec that confirms the second
  bid and `setup_bid_choice` one exec later.
- **`deploy_order` btn1 as the initiative holder gave the OPPONENT the first deploy** — poll
  `pending.player_key`, do not assume.
- **The first placement of a seat flips straight to the other seat's `deploy_select`**; the
  `deploy_equip_select` prompt comes once per seat at the end of the deploy phase.
- **The mid-action door (Trial of Stone / Chaotic Bargain / Death's Call) was NOT driven live** —
  its cover is the busted end-to-end (Chaotic Bargain, even roll, one-card deck) and the
  `_prompt_activate` / `_action_activate` / `_action_after_activation` / `_action_execute` gates
  each go red alone under mutation.

#### 4.0.ag — The S49 drive: a bot-seat game through two chains, and the inline bid without a UI stall

Added 2026-09-27 (S49). Same game shape as §4.0.af with `State.bot_players.player2 = true` set
BEFORE Step 0, then PLAY AGAIN and the chain again without re-marking. Full account:
`docs/progress/phase_2ak.md` §5.

**Driver facts from this drive:**

- **Hand cards have EMPTY nicknames.** `Player[color].getHandObjects()` finds the seat's cards, but
  `getName()` is `""` on all of them; resolve with `Config.map_card_id(o.getData().CardID)` and
  match against `State.players[pk].hand` (the relic-card rule of S45 CA-57 applies to every card).
- **A legal deploy position comes from the ZONE, not the seat.** Read `State.deployment_zone[pk]`
  (1–4) into `Config.DEPLOYMENT_CORNERS` and go ~2″ inboard (`±13, ±13`); the seat's corner is
  whichever the bid winner chose, and its opponent's is the OPPOSITE one. A guessed corner is
  refused silently (`units` stays 0, `deploy_place` stays pending) and the reason is a chat line.
- **`deployment_zone_choice` is the prompt type** after `setup_bid_choice`'s zone reward, not
  `deployment_zone_select`; `onChooseDeploymentZone_1(nil, color)` answers it for the PENDING seat.
- **No `deploy_equip_select` prompt is raised when neither hand holds an attachment**: the second
  placement flips straight to `action_first_activator`.
- **Relentless Surge fires for ANY unit Thundersteps' seat activates** (`relentless_surge`, btn1 =
  decline), not only for the seeker.
- **To pass the bid inline WITHOUT stalling the real flow, make the resolver uninstall itself:**
  `State._decision_auto_resolver = function(d) if d.type == "initiative_bid_challenger" then
  State._decision_auto_resolver = nil return "pass" end return nil end`. While a resolver is
  installed EVERY raise resolves inline through `callback(choice)` — even when it returns nil — so a
  resolver that stays installed answers the nested `deploy_order` with nil (→ the initiative
  holder's default) and then cascades into `deploy_select` with nothing to say. Uninstalling inside
  the answer lets the nested advance's `deploy_order` reach the real UI path and render.
- **Two polls after the unpack starts** (`onConfirmSeekers()` then; `onConfirmDecks()` since 2026-12-27): the first
  exec after it timed out at 5 s in both games (the unpack is busy), the second read `setup_ready`. Use `--timeout 30`.

#### 4.0.ah — The S50 drives: two games, the undo narrowing and the grant doors, five driver facts

Added 2026-10-03 (S50). Game 1 (sigrith/thundersteps, Stage 1 build) drove CA-12 both ways and
CA-11 on a real Adrenaline Rush; game 2 (griza/thundersteps, final build) drove the undo
narrowing, Spirit Master from the seat, and the claim-order strip. Full account:
`docs/progress/phase_2al.md` §5. Driver facts, none of them engine defects:

- **A seeded unit needs the engine's SHORT stat keys.** `State.add_test_unit{ stats = … }` must get
  `{ acc, pow = "h/g", rng, spd, def, hp }`; what I passed from `Bridge._map_card_stats` carried no
  `spd`, so the unit's move was refused `Invalid move: null speed stat` and its attack `target out
  of melee range`. Spirit Master still worked, because the resolver uses the CASTER's stats.
- **Seed bases do not overlap.** Two standees 1.1″ apart read as `path blocked by <unit>` on the
  next move *(S80: a blocked chord now curves round when a detour fits SPD; overlapping seeds still refuse a
  landing on the other base)* — the base radius is ~1.15″, so centres need ≥ 2.3″; and `Engagement` is base
  CONTACT, so a re-seat to 2.55″ read `engaged=false`.
- **`tts_test_bridge.py exec` prints crash on `→`** in a chat capture under the default Windows
  code page (`UnicodeEncodeError … cp1250`); the exec itself completed. Set
  `PYTHONIOENCODING=utf-8` in the caller, or `gsub("[\128-\255]+", "?")` the captured lines.
- **The chat panel may be collapsed in a capture** (it was, after the Spirit Master picker). Spy
  `printToAll` inside the exec that fires the action; do not rely on the capture for chat.
- **The seeker card is NOT in `getHandObjects()`**; it sits at the seeker zone slot. Stage it for
  deploy by scanning `getAllObjects()` for the `Card` whose `Config.map_card_id(getData().CardID)`
  equals `State.players[pk].seeker_card` (it was `07a11b` for Griza) and passing it as `card_obj`.
- **Claim range is strict**: a unit 1.07″ rim-to-rim from a husk is "too far" (threshold 1.00), so
  the end phase skips the claim-order prompt entirely and goes to the round-2 bid — `process_end_
  phase` prints the per-pair table when that happens.

#### 4.0.ai — The S51 drives: the opening shuffle, Endless Rage's payoff, a merged-discard Back for More, and the initiative token

Added 2026-10-03 (S51). Two games (sigrith/thundersteps, terrain skipped, husks auto). Full
account: `docs/progress/phase_2am.md` §5. Driver facts, none of them engine defects:

- **Measure a shuffle by GUID order, not by chat.** `Phases.shuffle_deck_if_synced` prints NOTHING on
  success (only the refusal prints, in pink). Record each Deck's `getObjects()[i].guid` list at
  `setup_ready` and compare after the deal: the remaining cards' relative order changes and the seven
  drawn are neither the old top-7 nor bottom-7. `getObjects()[i].name` is the TYPE ("Card"), not the
  card — main-deck cards, like relics, have empty nicknames (`Config.map_card_id(getData().CardID,
  getData().CustomDeck)` resolves them).
- **The Endless Rage caster must be the seat that is ALREADY done.** Under alternation the opponent's
  single activation always falls between a two-unit seat's two, so "Blue holds Endless Rage, Blue has
  two units" never reaches the defect. Shape that does: Red (1 unit) activates and ends → Blue
  activates → the `action_phase_any` window opens at Red → Endless Rage on Red's own exhausted unit →
  Blue ends → Red's picker. There was no `enemy_activation_start` prompt first (Red held no card for
  it) — the window you get is the one whose card you hold. *S79 (R28-h): Endless Rage left `action_phase_any`;
  the same shape now reaches it through `proactive_swift_window` at Blue's first menu (§7.ba), which is how the
  in-TTS `s51.endless_rage_reactivates` drives it.*
- **A Relentless Surge legacy prompt (Thundersteps) opens AFTER the reactions**, at Blue's activation
  start; its "Decline" is btn1 on that prompt, not btn2.
- **The scripted `deploy_place` answer BINDS a standee but does not MOVE it.** Passing `standee_obj`
  binds `unit.guid` (the Activate button then paints on it) while the model stays in its reserve
  slot — a real drop has it in place already. `obj.setPosition(unit position)` before a capture, or
  the board reads as empty.
- **A unit's hit points are `unit.health`**, not `hp` (setting `hp = 1` does nothing).
- **Placement refuses a base not FULLY inside the deployment arc** ("standee base not fully inside
  deployment zone"): (14, 9.5) is 5.6 from corner (15, 15) with radius 6 and still fails; (13.5, 11.5)
  passes.
- **A merged discard Deck for Back for More**: `!give unit <Fallen>` + `!give unit <other>` into the
  hand, pull both from the logical hand into `player.discard`, then `Bridge.move_card_to_discard(pk,
  guid)` for each — TTS merges the cards landing on the pile into one Deck (n = 3 with the cast
  Endless Rage already there). A relic for the victim: `relic_deck.takeObject`, name by CardID,
  `EffectRegistry.equip_attachment(uid, name, guid, { reason = "play" })`, then
  `Bridge.attach_relic_to_unit(guid, uid)`. **Also free a husk** (`Endgame.remove_husk(id)`) or give the relic through
  `Endgame.claim_relic`: with all four husks on the board a lost relic cannot go back to the deck (the husk spawn
  aborts), and the card is left lying on the table, which reads like a defect and is not (2026-12-09).
- **A MoonSharp void return kills `type(r)` in the same exec** (`bad argument #1 to 'type'`) — the
  attack still executed. Read the result in a second exec.
- **Each hand-off flips the viewer's seat AND the camera**, so the holder's tracker line is at the
  TOP of every initiative-token capture; the die beside the token tells you which line it is (red
  die = Red's line).
- **The initiative token is a dark round tile on a black table** — low contrast at half scale; crop
  the tracker line at 2× before concluding it is missing, and read `Bridge.find_initiative_token()
  .getPosition()` first.
- **The per-round bid can be raised by hand** (`Bidding.start_initiative_bid(cb)`) from any phase for a
  token/HUD check; the HUD hint line then stays the current phase's (a seed artefact), and the
  `INITIATIVE DEFENSE` prompt stays painted after the forfeit because the seeded callback advances
  nothing. State it as a seed.

#### 4.0.aj — The S52 drives: free hits on a charge and a skill, the forfeit offer, the eligibility filter

Added 2026-10-03 (S52). Three games (sigrith/thundersteps, terrain skipped, husks auto); positions
were seeded mid-board with `Bridge.move_unit` + `Engagement.update()` on top of an honest deploy.
Full account: `docs/progress/phase_2an.md` §3. Driver facts, none of them engine defects:

- **A free hit is now TWO decisions.** `retaliation_offer` at the retaliator's seat (btn1 Retaliate
  → `{retaliate=true}`, btn2 Forfeit → `{retaliate=false}`; a bare `false` also forfeits; `nil`
  swings), THEN `die_roll` at the same seat. `Combat._die_override` skips BOTH. Every exec driver
  written before S52 that waited for a `die_roll` after a provoke must now answer the offer first,
  and ten busted examples that stub `Combat.roll_die` needed exactly that one line.
- **A charge provokes before it moves.** After `UI_Decision.resolve({ action = "charge", … })` the
  charger is still at its origin while the opponent's prompt is live; read its position AFTER the
  die resolves and the (possibly interposed) damage-prevention prompts clear.
- **Sigrith's Andravos' Protection prompt interposes on every hit a Sigrith unit takes** (P1, prevent
  N by discarding); btn1 declines. Budget for it between the die and the damage.
- **There is no "miss".** Below DEF is a graze for `pow_graze` (`combat.lua:316`), so a d20 of 2 or 3
  still deals damage; "a miss" in an older driver is a graze.
- **Base radius on these models is 0.59"**, so two centres 2.2" apart are NOT engaged (rim 1.02");
  2.0" is. Read `Bridge.rim_distance_inches(a, b)` before assuming adjacency.
- **A unit parked in the straight-line band refuses the charge** (*"could not draw straight line to
  the point you chose (blocked by …)"*) — move your leftovers off the line.
- **`UI_Decision.resolve` returns a MoonSharp void**: `tostring(r)` in the same exec throws "value
  expected". Read state in the next line, not the return.
- **Bridge output with chat arrows (`→`) needs `PYTHONIOENCODING=utf-8`** on the Python side, or the
  exec prints a `charmap` traceback after the Lua already ran.
- **`EffectRegistry.grant_skill(uid, { skill_name, source_id, level, source_type })` /
  `ungrant_skill(uid, source_id)`** is the clean way to put Ranged Only on a real unit for an
  eligibility probe and take it off again.
- **`State._decision_auto_resolver` nests two inline levels per retaliator now** (offer, then die);
  the depth cap is still far away for any realistic chain.

#### 4.0.ak — The S53 drives: the null-stat picker, Shatter's mastery, a Rites nat 1, a Heart defeat

Added 2026-10-03 (S53). Four games (sigrith/thundersteps, terrain skipped, husks auto), one per
stage; before/after on each. Full account: `docs/progress/phase_2ao.md`. Driver facts, none of
them engine defects:

- **Hand cards have EMPTY nicknames.** `getName()` on a physical hand card is `""`; resolve by
  `Config.map_card_id(obj.getData().CardID, obj.getData().CustomDeck)` (the same resolver the
  bridge uses). A driver matching by name stages nothing and says "card not in hand".
- **A driven `deploy_place` with `standee_obj = nil` binds a pool model but leaves it AT THE POOL**
  (measured: the Raider's standee sat at (14, 1, 19.5) while the unit read (-13, -13)).
  `Bridge.move_unit(uid, pos)` moves the model to the logical position. §4.0's "the board looks
  EMPTY" trap, re-measured.
- **The spell target answer is `{ targets = { uid } }` or `{ target_id = uid }`** (the engine accepts
  both; S82 correction — §7 below shows `{ target_id }`). A `{ unit_id = … }` envelope is taken as
  a cancel and silently returns to the action menu with echo untouched.
- **One resolve per exec across the select-unit → choose-action boundary.** `UI_Decision.resolve
  ({unit_id=…})` followed in the NEXT exec by `resolve({action="end"})` or `resolve({action=
  "spell", …})` was dropped twice this session — the choose-action prompt was not up yet. Read
  `State.pending_decision.type == "action_choose_action"` before the second resolve.
- **A seat with no deployed unit at the start of the action phase is skipped, and hot-seat lets
  you activate its seeded unit under the OTHER seat's turn** — `{first="player1"}` left
  `State.active_player = player2`, `{unit_id="s53_ar"}` opened P1's unit anyway, and the cast then
  read P2's hand ("Cannot cast Shatter: card not in hand"). Deploy a real unit for the seat you
  will drive, or check `State.active_player` before seeding.
- **"Already played a channel this activation"** refuses a second channel; a new activation is
  needed. **Ending the last un-exhausted unit's activation ENDS THE ROUND** (→
  `initiative_bid_challenger`; `State.resolve_decision("pass")` → `deploy_order` → `done_staging`
  per seat → equip btn1 → `action_first_activator`).
- **`DebugSpawn.give` lands in the PHYSICAL hand one exec later**, and `Spells.can_play_spell`
  reads the LOGICAL hand of `State.active_player` — both must agree before a cast.
- **An exec-local `printToAll = function …` does NOT shadow the global** (the exec runs in its own
  env). Wrap `_G.printToAll` to capture chat lines; restore it in the same exec.
- **`Player.lookAt` works from the Red seat** (`pl.lookAt({position=…, pitch=55, yaw=0,
  distance=14})`), contrary to §4.0's "camera commands do nothing" note, which was measured with
  the host seated Blue.
- **Thundersteps' `relentless_surge` fires on EVERY unit its seat activates** (btn1 = Decline), and
  Sigrith's `andravons_protection` on every hit a Sigrith unit takes — a P2 attack on a P1 unit
  raises `swift_reaction` (P1; `State.resolve_decision("decline")`) THEN `andravons_protection`
  (btn1) before the damage lands. Budget three prompts between the die and the defeat.
- **A relic seeded with `equip_attachment(uid, "Everlasting Heart", nil, {reason="transfer"})`
  registers the Heart's legacy handler** (registry.lua's relic-name hook) — the honest way to arm a
  Heart carrier without a claim. Its husk spawn then ABORTS ("no free husk in tray") because no
  husk was freed by a claim: CA-56's arm, expected.
- **Bridge output with `→` needs `PYTHONIOENCODING=utf-8`** (re-measured: the Lua ran, Python
  threw `charmap` on the way out).

#### 4.0.al — The S54 drives: the redirect picker before and after, a pushed shooter

Added 2026-10-03 (S54). Two games (sigrith/thundersteps, terrain skipped, husks auto), one on the
S53 build for the BEFORE capture and one on the S54 build. Full account: `docs/progress/phase_2ap.md`.
Driver facts, none of them engine defects:

- **Shortest honest route to an attack, as exec'd this session:** Step 0 (three execs) →
  `State.resolve_decision(15)` and `(7)` for the two TERRAIN ORDER rolls → `Placement.request_skip`
  ×2 → `Placement.auto_place_husks()` → `onDecisionBtn1({color=…})` ×2 at `mulligan` →
  `State.resolve_decision("<card>")` ×2 at `setup_bid` (**equal-cost bids raise
  `setup_bid_tiebreak_roll` twice** — answer with numbers) → `setup_bid_choice` btn1 →
  `onChooseDeploymentZone_1(nil, "Red")` at `deployment_zone_choice` (the other seat is assigned the
  opposite corner with no prompt) → `deploy_order` btn1 → `{card_name=…}` ×N, `"done_staging"`,
  `{staged_idx=1, position=…, standee_obj=nil}` ×N per seat → `deploy_equip_select` btn1 ×2 →
  `action_first_activator` (btn2 = Defer hands the first activation to the other seat) →
  `{unit_id=…}` → `{action="attack", target_id=…, attack_type="ranged"}`. Deployment corners are
  `Config.DEPLOYMENT_CORNERS[Bridge._zone_id_for(pk)]`, radius 6; a position ~2.5–4" inside the
  corner is accepted.
- **A headless deploy binds NO standee** (`unit.guid = "guid_deployed_…"`, `getObjectFromGUID` nil).
  `Bridge.claim_standee_for_card(card_name, owner, pos, cb)` binds a real one: `cb(success, guid,
  detail)` fires synchronously and the claim moves the model to `pos`. **Its return is a MoonSharp
  void** — `tostring(Bridge.claim_standee_for_card(...))` throws "value expected" and aborts the exec
  mid-loop (one claim landed, three did not). Set `unit.guid` in the callback.
- **Reload is real:** a Citadel Crossbowman's second ranged attack in one activation is refused
  ("Reload: only one ranged attack per activation") with the AP refunded. The drive cleared
  `State.current_activation.ranged_attacks` to shoot twice — a seeded condition, say so.
- **The HUD hand-off re-seats the camera.** Every `Hand-off: Red -> Blue` line comes with the view
  jumping to the other seat's default; `Player.lookAt` in the exec BEFORE the capture, every time.
- **Between a free hit and the shot there are up to four prompts:** `retaliation_offer` (P2 btn1),
  `die_roll` (P2), `knockback_decision` (P2, `State.resolve_decision(5)`), then on the shooter's
  side `damage_absorb` (the Knight's Protection — btn2 declines) and `andravons_protection` (btn1),
  THEN the shooter's `die_roll`. Each is a separate exec.
- **The swift picker's painted list is in `State.pending_decision.context.valid_targets`** — read it
  before the capture; the Target buttons are painted from exactly that list.
- **Read the picker's state with the opponent's units as a player would see them:** the "before"
  capture shows a Target button on a unit visibly OUTSIDE the attacker's white range ring, which is
  what the player would have noticed. State said `2 valid`; the ring said one.

#### 4.0.am — The S55 drives: Rush of Salvation before and after, and an absorber's defeat

Added 2026-10-04 (S55). Two games on the §4.0.al route (sigrith / thundersteps, terrain skipped,
husks auto, Blue defers, Red activates its shooter), one on the S54 build for the BEFORE capture and
one on the S55 build. Full account: `docs/progress/phase_2aq.md`. Driver facts, none of them engine
defects:

- **The deploy drop must be inside the corner's radius 6 AND clear of the other standee**: a drop at
  (−12, −9) for corner (−15, −15) is 6.7 out and is silently re-prompted (`deploy_place` stays
  pending with `staged = 1`); (−10, −14) landed.
- **`setup_bid_choice` may already be gone by the time the next exec probes** — the second bid's
  probe read `pending=nil` and the following `onDecisionBtn1` still advanced to
  `deployment_zone_choice`. Probe once more before concluding a prompt was skipped.
- **An equip prompt (`deploy_equip_select`) appears only when the deploying hand holds an
  attachment** — game 1's hands held none and the chain went straight to `action_first_activator`.
- **The absorber's run is a straight-line MOVE** *(superseded S80, G46: the run may now curve within 2×SPD;
  the refusal below now needs no detour to fit)*: a Rush destination whose segment sweeps another
  base is refused by the position filter (`"not a legal move (path blocked by D)"`) and the drop
  re-prompts. The honest check is the perpendicular distance from the segment to the other base's
  centre, not the crossing point — the spec's first Winds-then-Rush geometry got that wrong.
- **To tell which unit was rolled against from the chat alone, give the absorber a different DEF**
  (`State.units[id].stats.def = 16`, seeded, say so): BEFORE read `vs Cabra Mauler … vs def=16 →
  graze`, AFTER `vs Tarok Beast … vs def=11 → hit` followed by `Cabra Mauler absorbs 5 damage for
  Tarok Beast (Rush of Salvation)`.
- **A chat-capture wrapper installed in two execs doubles its own lines** (`printToAll = function …
  orig(...)` wrapping the previous wrapper). Install once per game, or read `_S55_LOG` from the
  first install only.
- **The hand-off re-seats the camera** (§4.0.al): the absorber-death capture came out from Red's
  side of the table because the Blue → Red hand-off ran between the roll and the screenshot.

#### 4.0.an — The S56 drives: a dead attachment at the deploy door, before and after

Added 2026-10-04 (S56). Two games on the §4.0.al route (sigrith / thundersteps, terrain skipped, husks
auto, mulligans kept, bids with no tie), one on the S55 build (`db08a1b`) for the BEFORE capture and one
on the S56 build. Full account: `docs/progress/phase_2ar.md`. Driver facts, none of them engine defects:

- **The deploying seat's hand must hold an attachment BEFORE it places** (§4.0.am's trap, met again):
  game 1's Red placed its Knight with a hand of units and spells, `_prompt_deploy_equip` auto-skipped
  and the chain went to Blue's `deploy_select`. Blue carried the test cards instead — the seat does not
  matter for the feature. Game 2 gave Red the cards at its `deploy_select`, before staging.
- **`DebugSpawn.give("<card>", pk)` is the physical seed**: it spawns the face-up card above the seat's
  hand zone AND appends to the logical hand in its own spawn callback, so no `State.players[pk].hand`
  edit is needed. Both cards were in the hand (logical and physical) within ~4 s.
- **The spawned cards have EMPTY Nicknames** — like every relic (`project_relic_cards_empty_nicknames`);
  find them by `o.getData().CardID` (90600 Expiatrine Scourge, 90700 Oskarite Blade), not `getName()`,
  which returns `""`.
- **The drop door is `Phases._deploy_equip_drop(pk, card_name, card_obj)`**, exactly as
  `main.lua`'s `_handle_deploy_equip_drop` calls it; then `deploy_equip_target` is answered with
  `State.resolve_decision({ target_id = <uid>, confirmed = true })` — the Equip-confirm dialog's shape.
- **A headless deploy binds NO standee** (§4.0.al), so the docked card sits at the unit's dock offset
  beside an empty spot: the Blade at (−11, 0.9, −15.5) for a Priest at (−11, 1, −13).
- **The chat panel fades**; a capture two seconds after the line finds it gone. Re-fire the (idempotent)
  refusal and capture in the same second, or read the `printToAll` wrapper (`_S56_LOG`, installed ONCE
  per game — §4.0.am's double-wrap trap).

#### 4.0.ao — The S57 drives: Arcane Mirroring before and after, on all three kinds

Added 2026-10-04 (S57). Three games on the §4.0.al route (sigrith / thundersteps, terrain skipped,
husks auto, mulligans kept, unequal bids), one on the S56 build (built from `git archive HEAD` into the
scratchpad, so the working tree stayed untouched while reviewers read it) for the BEFORE capture and
two on the S57 build. Full account: `docs/progress/phase_2as.md`. Driver facts, none of them engine
defects:

- 🔴 **TTS in the BACKGROUND throttles Lua past the bridge's timeout.** Every `exec` runs an implicit
  5 s health check first; with the TTS window behind the terminal the Lua side answered 5–20 s late, the
  health check timed out as *"Lua execution failed … (No response within 5.0s)"*, and the NEXT exec got
  the PREVIOUS exec's print (replies one behind). `--timeout` on exec does not touch the health check.
  The fix is a foreground raise before each exec — `scripts/screenshot_tts.ps1 -Scale 0.1` does it as a
  side effect (the session wrapped that in a one-line `x.sh`). The symptom looks exactly like a hung VM
  and is not one: `check_connection` keeps answering because it is TCP-level.
- **`Placement.request_skip(player)` takes "player1" / "player2"** — two bare calls flag the same seat
  twice and nothing advances (`stage` stays `terrain_1`, no prompt).
- **The bid card leaves the hand**: staging the unit you bid with prints *"Stage failed: card not in
  hand"*; read the hands AFTER the bid.
- **A deploy drop too close to the corner's other standee is silently re-prompted** (`deploy_place`
  stays pending with one fewer staged): (12, 9) and (12, 10) beside a Commander at (11, 12) were refused,
  (13, 13) landed.
- **The Boneclaw Raider's first move is FREE** (Dash): AP stayed 2 and, correctly, no window opened on
  either build. The second move is the paid one.
- **A Relentless Surge offer precedes the Raider's menu** (`relentless_surge/player2`) and is declined
  with `State.resolve_decision(nil)` — `onDecisionBtn2` is not its handler.
- **The attack trigger is preceded by Sigrith's legacy prompt** (`andravons_protection/player1`,
  btn1), as §4.0.al recorded; the window opens after it.
- **The exec result print chokes on a "→" in a captured chat line** (`UnicodeEncodeError` on the
  Python side) — the exec ran; read the state again without the raw log, or `gsub` non-ASCII first.
- **The attack cluster was SEEDED** (`Bridge.move_unit` to (0,0) / (0,2) / (2.5,2.5) / (1.5,1), the
  Beast's HP to 3 / the Mauler's to 4 so a Heal shows) — say so; everything else was reached honestly.
- **What each capture shows (scratchpad):** `before_move_half.png` (S56: `Boneclaw Raider | AP: 1/2`,
  P1 holding the card with 14 echo, P2's menu back, no offer); `after_move_offer_hud.png` (*"P2 Blue —
  SWIFT REACTION — Valcarist Priest finished a move (2 available) — Pass"*); `final_move_prompt_hud.png`
  (*"ARCANE MIRRORING — Cabra Mauler — drag to destination — Decline"*); `after_move_done_hud.png` (P1's
  menu back with NO Undo Last button); `after_heal_offer_hud.png` (*"… Valcarist Priest used Heal (1
  available)"*); `final_skill_prompt_hud.png` (*"ARCANE MIRRORING — Cabra Mauler — Heal — pick a target
  (1 valid) — Cancel"*); `after_attack_offer_hud.png` (*"P1 Red — SWIFT REACTION — Boneclaw Raider
  finished a melee attack on Valcarist Priest"*); `after_attack_pick_hud.png` (*"ARCANE MIRRORING —
  Warfront Commander (2 valid)"*); `after_attack_die_hud.png` (*"ARCANE MIRRORING — Red: roll your d20
  (Warfront Commander → Tarok Beast)"*).

#### 4.0.ap — The S58 drives: Answer the Call's deploy point before and after

Added 2026-10-04 (S58). The BEFORE capture came from S57's leftover game on the S57 build (the Priest
mid-activation; the Mauler moved beside it with `Bridge.move_unit` and the two cards given with
`DebugSpawn.give` — all three seeded, said so); the AFTER game ran the §4.0.al route on the S58 build
(sigrith / thundersteps, terrain skipped, husks auto, mulligans kept, Knight / Raider bids, Blue zone 1,
Red deploys Priest + Crossbowman, Blue Mauler + Ambusher, Red activates the Crossbowman). Full account:
`docs/progress/phase_2at.md`. Driver facts, none of them engine defects:

- **`exec` prints the RETURN value, not `print()` output** — `return 'x=' .. tostring(x)`; a `print`
  reads back as `nil`. (The bridge wraps the code in an IIFE and prints `__exec_t[1]`.)
- **The spell door from the menu is `State.resolve_decision({ action = "spell", card_name = … })`** —
  what the card DRAG resolves (main.lua `_handle_action_card_drop`); a bare `{ action = "spell" }` is
  ignored and the menu stays up. It opens `action_select_spell_slot_card_name` → `{ card_name }` →
  `action_select_spell_target` → `{ target_id }` → `action_select_spell_slot_position` →
  `{ destination }`.
- **Engagement is not reachable in the first activation** (corners 30" apart, SPD 6): the AFTER drive
  moved the Mauler to 2" from the Priest with `Bridge.move_unit` + `Engagement.update()` (seeded).
- **A deploy drop 5.39" from the corner is silently re-prompted** — `_full_base_in_zone` needs centre ≤
  6 − 0.75 = 5.25"; (−12, −11) landed, (−13, −10) did not.
- **The first AFTER drop at (−11, −10.8) was refused "overlaps Citadel Crossbowman's base"** — 1" from
  the Crossbowman at (−12, −11): the NEW clause, captured as a bonus; the clear point (−13.2, −13)
  deployed. Read `_G._S58_LOG` (the `printToAll` wrapper, installed once per VM) with non-ASCII `gsub`'d
  before concatenating.
- **The claimed Revenant standee reads `Bridge.get_base_radius` = 1.309"**, not the 1.15" of the
  Priest-class standees — standee sizes differ by model (§7.af b).
- **What each capture shows (scratchpad):** `before_prompt_hud.png` (S57: *"P1 Red — Answer the Call
  (within reinforcement range of the ally) — drag Valcarist Priest to the destination — Cancel"*, echo
  21); `before_refusal_half.png` (the chat: *"Answer the Call: not within reinforcement range of the
  ally … re-prompting"* for the 2.2" drop); `after_prompt_hud.png` (S58, same prompt, echo 18);
  `after_overlap_half.png` (*"Answer the Call: the destination overlaps Citadel Crossbowman's base …
  re-prompting"*, slot still up); `after_deployed_half.png` (the Revenant's standee with its 12/12 bar
  and ACTIVATED label in Red's corner, `P1 Echo: 11`, the Crossbowman's menu back).

#### 4.0.aq — The S59 drives: a Hazardous rim-only overlap and a rim-clipping charge landing, before and after

Added 2026-10-10 (S59). Two full games through the mod's chain, BOTH with terrain placed for real
(the first time a drive has done so): Red's largest Astarian Pathways (Boosting, two tall blocks) at
the board centre, Blue's largest Noxious Fleshgardens (Hazardous 3) at (0, 10.5), the rest skipped,
husks auto. BEFORE on the S58 build (sigrith / thundersteps; Red Crossbowman + Revenant, Blue Primal
Totem), AFTER on S59 (Blue Mauler, Red Priest + Herald). Probe positions were seeded with
`Bridge.move_unit` next to the pieces (corners are 30" away), said so. Full account:
`docs/progress/phase_2au.md`. Driver facts, none of them engine defects:

- **Terrain placement from a tray is driveable in ONE exec per seat:** `obj.setPosition({x, 1.10, z})`,
  `obj.setRotation({0, 0, 0})`, `onObjectDrop(colour, obj)`, then `onDecisionBtn1({ color = colour })`
  while `State.placement.pending_drop` is set — and the turn passes synchronously, so Red's drop + confirm
  and Blue's drop + confirm ran in a single exec.
- **The size-order rule bites a driver first:** "place your largest remaining terrain piece first" —
  tray slot keys (`terrain_1..5`) do NOT encode size. Ask `Placement.check_size_order(guid)` over the seat's
  `State.terrain_trays[pk]` entries and drop the first that passes.
- **A terrain piece's footprint is the CARD polygon, not the tile bounds.** The Noxious tile measures
  5.54 × 7.05 but its footprint reaches x = −4.89 at z 9.45–10.7, and its three tall regions sit well
  inside it. Read `Terrain._ensure_footprint(entry).polygons[1]` and `_ensure_region_footprint(region)`
  from the VM before choosing a point; a unit parked at (−5.27, 10.5) was ON the piece at the OLD 0.4"
  radius and took the activation-start tick before any move.
- **Pick probe points with the VM's own oracles, not by hand:** a grid over
  `Geometry.circle_overlaps_footprint(c, r, fp)` at the two radii plus `Movement.validate_move` found 40
  start/dest pairs; for the charge, `Terrain.circle_overlaps_region`, `Movement.has_clear_charge_path`
  and `Movement.validate_charge` over a grid found 96 landings. Hand-picked numbers were wrong twice.
- **All three claimed standees read `Bridge.get_base_radius` = 1.531"** this session (S58's read
  1.309", S52's 0.59") — the pool model decides; never assume a radius, read it.
- **The Hazardous slot is per (piece, unit) per activation:** a unit that took the activation-start tick
  will not tick again on a move in the same activation. The BEFORE drive cleared
  `State.current_activation.hazardous_applied = {}` by hand (a seed, said so); the AFTER drive started
  OFF the piece and needed no seed.
- **The `on_move_resolved` tick lands behind a `swift_reaction` window, then (for a Sigrith unit)
  `andravons_protection`:** HP reads unchanged until both are answered (`State.resolve_decision
  ("decline")`, then `onDecisionBtn1({ color = "Red" })`). ~~The tick prints no chat line.~~ *Since S63 (G31)
  every tick prints one deep-amber line: "<card> crosses | enters | starts its activation on <piece> —
  Hazardous N".*
- **Staging two cards, `done_staging` and TWO placements in ONE exec worked** (Priest at (12.5, 12.5),
  Herald at (10.1, 13.8), distinct names and models) — the S30 "one placement per exec" trap in §2's
  EXEC 9 did not reproduce on this build. Keep polling `#State.deploy_state.staged[pk]` if a run says
  otherwise.
- **Two 1.531" bases do not both fit a 6" deployment arc at the measured radius** (the second drop was
  refused "would overlap … rim-to-rim −0.70"" eight times): place the second with `standee_obj = nil`
  (the door then measures 0.75") at ≤ 5.25" from the corner, e.g. (±10.1, ±13.8).
- **A seat hand-off swaps the host's camera** (the AFTER charge capture is from Blue's side); re-aim
  with `Player.getPlayers()[1].lookAt{…}` in the exec BEFORE the capture, every time.
- **`PYTHONIOENCODING=utf-8` on every exec that may print a combat line** — the `→` in "d20=20 + acc=0
  = 20 vs def=3 → crit_hit" killed the Python print AFTER the Lua had run (the charge went through and
  had to be re-read).
- **What each capture shows (scratchpad):** `before_hazard_half.png` / `before_hazard_hud.png` (S58: the
  activated Crossbowman's base on the Noxious tile's lower-left edge, `AP: 1/2`, HP 5 → 5, no tick);
  `after_hazard_half.png` / `after_hazard_chat.png` (S59: the Priest on the same edge, `hp=5/8` after the
  reaction prompts, from 8); `before_charge_half.png` (S58: the Revenant's ACTIVATED label at the
  Astarian piece's left red-striped block, state `base_inside_region=true`, `AP: 0/2`, Totem 2/8);
  `after_charge_half.png` / `after_charge_chat.png` (S59: *"Invalid charge: destination overlaps obstacle
  Astarian Pathways"* in red, `Cabra Mauler | AP: 2/2`, the P2 menu back with Charge / Shift / End).

#### 4.0.ar — The S60 drives: a flyer's charge over a model, a flyer's move onto a block, a walker skirting a wall, before and after

Added 2026-10-10 (S60). Two full games through the mod's chain on the §4.0.aq route (sigrith /
thundersteps; Red's Astarian Pathways at the centre, Blue's Noxious at (0, 10.5); husks auto; Red deploys
first from corner 4, Blue from corner 1), BEFORE on the S59 build (Revenant + Priest / Mauler + Totem),
AFTER on S60 (Revenant + Crossbowman / Raider + Ambusher). Flying was SEEDED on the two Red units
(`EffectRegistry.grant_skill`, said so); positions seeded with `Bridge.move_unit`. Full account:
`docs/progress/phase_2av.md`. Driver facts, none of them engine defects:

- **The standee radius is the pool model's, and it differs by game: 0.591" and 0.886" this session**
  (S59 read 1.531" on every claim). Grid-search with the radius you READ; the S59 corridor plan was dead
  on arrival because no pool model is wider than the 2.50" gap. Histogram over every standee object:
  `0.591 ×18, 0.886 ×14, 1.181 ×1`.
- **The Astarian regions live (rotation 0 at the centre):** east block x [1.19, 4.35] z [−0.72, 0.99];
  west block x [−4.36, −1.31] z [−0.65, 0.98]; the corridor between them is 2.50" wide along z. The Noxious
  piece at (0, 10.5) has three tall regions, none closer than ~3" to another.
- **Selecting a Thundersteps unit raises `relentless_surge` BEFORE the action menu**, and a
  `{ action = … }` table sent into it is swallowed as a decline (the unit then sits at the action menu with
  its AP intact); `onDecisionBtn2` does NOT clear it. Send the action payload a second time from
  `action_choose_action`.
- **A deploy_place loop that reads `#State.deploy_state.staged[pk]` after the LAST placement throws** —
  `deploy_state` is torn down the moment both seats are done; the placements had landed.
- **`setup_bid_choice` is async after the second bid** (the reveal pause): the same idempotent exec,
  called twice, carried the chain through bid choice → zone → deploy order.
- **Seeded Flying through `EffectRegistry.grant_skill(uid, { source_id, skill_name = "Flying", level = 1,
  source_type = "attachment", owner })`** reads back `has_skill == 1` and drives `Movement.is_flying`.
- **The probe points, both games:** L1 flyer at (−10, −8), blocker at (−7, −8), target at (−1, −8),
  landing (−3, −8) (rim gap 0.52"); L2 flyer at (4, −4.5) → (2.5, −1.0) (rim 0.28" inside the east block,
  centre outside); L3 walker at (−6, −1.2) → (0, −1.2) (closest approach to the west block 0.546" <
  0.591"; the centre line clear).
- **What each capture shows (scratchpad):** `s60_before_L1_half.png` (S59: the activated Revenant unmoved
  at `AP: 2/2`, the Mauler on its line; the refusal line read from the log wrapper, the chat panel was
  closed), `s60_after_L1_half.png` (S60: the Revenant beside the Ambusher's *Target* button, `6/10`,
  `AP: 0/2`, the Raider behind it, the hit line in the chat); `s60_before_L3_half.png` (S59: the
  activated Mauler sitting between the two red-striped blocks, `AP: 1/2`), `s60_after_L3_half.png` (S60:
  the activated Raider still left of the west block, `AP: 2/2`); `s60_before_L2_half.png` (S59: the
  activated Priest standing ON the east block, `AP: 1/2`, the Mauler's *Target* beside it),
  `s60_after_L2_half.png` (S60: the Crossbowman at its origin, `AP: 2/2`, both red *Invalid move* lines in
  the chat).

#### 4.0.as — The S61 drives: a move, a charge and a round-2 reinforcement at the battlefield edge, before and after

Added 2026-10-11 (S61). Two full games through the mod's chain on the §4.0.aq route (sigrith /
thundersteps; Red's Astarian Pathways at the centre, Blue's Noxious at (0, 10.5); husks auto; Red zone 1,
Blue zone 4, Blue deploys first), BEFORE on the S60 build (the VM had just reloaded the mod — no push
needed), AFTER on S61 (`push_and_test` 123/123 first). Both games deployed the Thundersteps seeker for Blue
(its hand drew no unit in game 1) and a Citadel Crossbowman for Red; positions seeded with
`Bridge.move_unit`. Full account: `docs/progress/phase_2aw.md`. Driver facts, none of them engine defects:

- **Answer `relentless_surge` with `State.resolve_decision("decline")`.** `onDecisionBtn2` does not clear
  it (S60 said so) and a clearing loop placed inside the unit-select branch never runs when the prompt is
  already up from a previous exec; a bare decline resolves it to `action_choose_action` with the AP intact.
- **Equal tiebreak rolls loop.** Two cost-2 setup bids tie; answering both `setup_bid_tiebreak_roll`
  prompts with the same number ties again, forever. Use differing rolls (15 / 7). The first tiebreak prompt
  arrives ASYNC after the second bid (rerun the idempotent exec), like the bid choice.
- **`deploy_equip_select` is absent when neither hand holds an attachment** — the action phase opened
  straight from the last placement in game 2.
- **The standee radii this session:** Thundersteps 1.181", Crossbowman / Knight / Commander 0.591"
  (histogram the pool before designing — S60's rule holds).
- **Reaching round 2 from the action phase** is one idempotent loop: `{ action = "end" }` per activation,
  `action_select_unit` → the next un-exhausted unit, `initiative_bid_challenger` → `"pass"`, `deploy_order` →
  btn1, `deploy_select` → stage the seeker + `"done_staging"`, `deploy_place` → `{ staged_idx = 1, position }`.
  No claims were possible (husks ≥ 7.8" rim from every unit), so the end phase printed its per-pair table
  and went straight to the bid.
- **A reinforcement anchor must be UNENGAGED**: the Crossbowman at base contact with its charge target was
  skipped and the refusal named the 15"-away Commander; the second attempt anchored on the Commander / the
  Knight at (10.1, 13.8). The driven placement path (`State.resolve_decision`) passes no `standee_obj`, so the
  placed radius is the 0.75" fallback and there is no clamp on that path.
- **The probe points, both games:** L1 Thundersteps at (13.5, −6) → drop 1 (14.5, −6) (overhang 0.68"),
  drop 2 (14.1, −6) (0.28"); L2 Crossbowman at (10, −6) charging Thundersteps (at 14.10 on S60, at 13.82 on
  S61 after its pull) to the landing (15.0, −3.9) (overhang 0.59"; approach to the target 1.59" / 1.48"
  against the 1.27" target clause; rim to target 0.51" / 0.64"); L3 Sigrith reinforced at (10.1, 15.2)
  beside the anchor at (10.1, 13.8) (0.95" over); L4 `validate_shift(Crossbowman, Thundersteps.position)`.
- **What each capture shows (scratchpad):** `s61_before_L1_half.png` (S60: the activated Thundersteps at
  x = 14.1 with its red base past the mat border, `AP: 0/2`), `s61_after_L1_half.png` (S61: the same unit at
  13.82 with the base on the edge, `AP: 1/2`, *Invalid move: destination off the battlefield* then *Move
  pulled onto the battlefield* in the log panel); `s61_before_L2_half.png` (S60: the Crossbowman's small base
  past the border beside the Thundersteps *Target* button, `17/20`, `AP: 0/2`), `s61_after_L2_half.png`
  (S61: the Crossbowman at its origin, `AP: 2/2`, *Invalid charge: destination off the battlefield* in the
  chat); `s61_before_L3_half.png` (S60, round 2: Sigrith's standee half over the north border beside the
  Commander), `s61_after_L3_half.png` (S61, round 2: the Knight alone at the edge, the PLACING prompt still
  up, *Place failed: standee base not fully on the battlefield* in the chat).

#### 4.0.at — The S62 drives: a knockback into a husk and into the edge, before and after

Added 2026-10-11 (S62). BEFORE on the S61 build in the VM's leftover round-2 game (no push needed), AFTER on
S62 in a fresh game through the whole chain (§4.0.aq route: Astarian Pathways at the centre, Noxious at
(0, 10.5), husks auto, Red zone 1 / Blue zone 4, Blue deploys first; Red's hand this time held a Valcarist
Priest, so Red deployed Sigrith + the Priest). Full account: `docs/progress/phase_2ax.md`. Driver facts:

- **The Knockback door is a logically equipped Horned Helmet, not Brutal Charge.** The plan assumed the
  Thundersteps seat's legacy grants Knockback 5 on a charge; its legacy is **Storm's Eye** (`State._legacy_effects`
  read live). `EffectRegistry.equip_attachment(uid, "Horned Helmet")` on the activated unit gives Knockback 4
  with no physical card — the one seeded condition, stated. Then a plain attack: `{ action = "attack",
  target_id = T }` after a move to rim 0.3" (`validate_melee_attack` first), `Combat._die_override = 20`.
- **The prompts a knockback attack raises, in order** (settle loop): `knockback_decision` (answer with the
  bare integer, `State.resolve_decision(4)`), then `swift_reaction` × 2 and `andravons_protection` × 2 on the
  Red side (Sigrith's legacy) — btn1 / decline each. `KB_PAUSE = true` in the exec leaves the knockback prompt
  up for a HUD capture; the next exec resumes from `knockback_decision`.
- **The push line is `away from the attacker`, through the centres**: Thundersteps at (12.37, −6) pushing
  Sigrith at (10, −6) sends it west along z = −6 — husk_2 at (6, −6) is on the line. Design the board so the
  bystander you want IS on that line and nothing else is within `r + r_other` of it (the Crossbowman / Priest
  parked at (10, −9.5)).
- **Radii this session:** Thundersteps 1.181", Sigrith's standee 0.886", the Priest / husks 0.591". A unit
  without a claimed standee reads the 0.75" fallback (the S61 Sigrith) — claim before the push if the capture
  must show the base (`Bridge.claim_standee_for_card`; the claimed HP bar is fresh, not synced).
- **The oracle:** on the AFTER build `Movement.forced_move_stop(T, 1, 0, 4)` predicted 1.451" to x = 13.818
  (edge) before the attack; the push landed at 13.818.
- **Probe points, both games:** L1 Sigrith at (10, −6) pushed 4" west from the attacker at 12.23 / 12.37
  (S61 → (6.00, −6) on husk_2; S62 → (7.477, −6)); L2 Thundersteps at 12.23 / 12.37 pushed 4" east by the
  Knight / the Priest at rim 0.3" (S61 → 15.00, base 1.18" over; S62 → 13.818); L4 `teleport_unit(probe,
  {50, 1, 50})` (S61 clamped to (15, 15); S62 refused), and onto a model (S62 refused with the id).
- **What each capture shows (scratchpad):** `s62_before_L1_half.png` (S61: Sigrith's claimed standee, 18/18
  bar, sitting ON the dark husk oval at (6, −6); the Knight ACTIVATED at the centre), `s62_after_L1_half.png`
  (S62: Sigrith 4/18 beside the husk, Thundersteps ACTIVATED 20/20, the cyan *pushed 2.5" of 4"* line in the
  log panel), `s62_before_L2_half.png` (S61: the Thundersteps red base straddling the east border, 13/20),
  `s62_after_L2_half.png` (S62: the base inside the border beside the *Target* button, 15/20),
  `s62_after_L2_prompt_hud.png` (the unchanged prompt text: *"may push Thundersteps up to 4" — pick a distance
  or Decline"*).

#### 4.0.au — The S63 drives: a move across a Hazardous piece, a shift across it, before and after

Added 2026-10-11 (S63). BEFORE on the S62 build in the VM's leftover round-1 game (terrain already placed, no
push), AFTER on S63 in a fresh game through the whole chain (§4.0.aq route; Blue won the initiative and the
first-activator prompt was answered with btn2 — `{ first = other_pk }` — so Red's Priest activated first; the
deploy script preferred the Valcarist Priest over the Knight by card name). Full account:
`docs/progress/phase_2ay.md`. Driver facts:

- **Pick the chord from the footprint, not the tile:** the Noxious footprint's southern lobe has a flat bottom
  edge at z = 6.95 between x −0.89 and 0.86 and no tall region below z = 7.89, so a 0.591" base along z = 7.2
  crosses the piece and clears the regions. Oracles on the live build before the drive:
  `Terrain.segment_crosses_terrain(A, B, entry)`, `Geometry.circle_overlaps_footprint` at both ends,
  `Terrain.band_blocked_by_region(A, B, r, {tall=true, short=true})`, `Movement.validate_move` evaluated with the
  unit temporarily at A, and on S63 `Terrain.base_path_enters_terrain(A, B, r, entry)`. The chord
  (−2.9, 7.2) → (3.0, 7.2) is 5.9" of the Priest's SPD 6.
- **A move is driven as the drop's answer:** `State.resolve_decision({ action = "move", destination = B })`
  on `action_choose_action`, then settle `swift_reaction` / `andravons_protection` with `State.resolve_decision
  ("decline")` (both accept it on this build). The shift: `{ action = "shift", destination = B }` (2 AP).
- **The hazard line is read through a `printToAll` wrapper** (`_S63_LOG`): the chat panel was not open in the
  captures.
- **An activation hand-off resets the host camera to the table view** — re-aim with `lookAt` in the exec
  BEFORE every capture (the first L2 capture was the whole table at 0.5 scale).
- **A shift's endpoint is judged against models:** Sigrith's L2 destination at (2.5, 6.5) was refused
  "destination overlaps deployed_valcarist_priest_3" until the Priest was parked away (`Bridge.move_unit`).
- **What each capture shows (scratchpad):** `s63_before_L1_start_half.png` / `s63_before_L1_half.png` (S62: the
  ACTIVATED Priest at the piece's south-west corner, then beyond its south-east, 8/8 both, `AP: 1/2` → `0/2`);
  `s63_after_L1_start_half.png` / `s63_after_L1_half.png` (S63: the same two points, the bar 8/8 → 5/8,
  `AP: 2/2` → `1/2`); `s63_after_L2_half.png` (S63: Sigrith beyond the piece at 18/18 after the shift,
  `AP: 0/2`).

#### 4.0.av — The S64 drives: a melee attack around a tall corner, a move away from a corner-engaged enemy, before and after

Added 2026-10-11 (S64). BEFORE on the S63 build and AFTER on S64, each a fresh game through the whole chain
(§4.0.aq route; Red's Astarian Pathways at the centre, Blue's Noxious at (0, 10.5); Red deployed Sigrith + a
Knight of Astaris, Blue its seeker; the Knight activated first — in the AFTER game Blue won the initiative and
handed the first activation over with btn2). Full account: `docs/progress/phase_2az.md`. Driver facts:

- **A corner pair is found by a grid over the oracles, not by eye:** `Terrain.circle_overlaps_region(pos, r,
  {tall=true, short=true})` false for both bases, the rim distance from the two measured radii within 1",
  `Movement.has_loe(A, B).clear` FALSE on the centre line, and — on a build without the tracer — a 32-sample loop
  over the target's rim through `Movement.has_loe` counting the clear samples (`s64_p2_corner.lua`: 28
  candidates around the east block's north-west corner; the pick (0.6, 0.1) / (2.0, 2.2) has 16 visible).
  On S64 `Movement.has_loe_to_base(A, B, r_B, {guids}).via` names the rim point that cleared.
- **The Target buttons are painted when `action_choose_action` is raised** (`Phases._prompt_action` →
  `Phases._get_valid_attack_targets` → `Bridge.show_attack_target_buttons`), so after parking standees with
  `Bridge.move_unit` re-raise the prompt before the capture, or the buttons show the PREVIOUS geometry.
- **An attack from the seat is `State.resolve_decision({ action = "attack", target_id = B, attack_type = "melee" })`**
  on `action_choose_action` — the same payload `onUnitTargetClick` composes. It raises a `die_roll` decision
  for the attacker's seat that MUST be answered with a NUMBER (`State.resolve_decision(15)`), or set
  `Combat._die_override` first: answering it with a string throws inside the callback (*"[decision callback
  failed] … attempt to perform arithmetic on a string value"*), the AP is already spent, the pending slot is
  cleared and nothing else moves — re-raise the prompt and fire again (S64 restored the AP by hand, a seed).
- **A free hit is a `retaliation_offer` decision for the OTHER seat** (btn1 Retaliate / btn2 Forfeit), raised
  synchronously by the move's answer BEFORE the mover moves; the roll is a `die_roll` for that seat; Sigrith's
  seat then sees `andravons_protection` for the damaged ally. The HUD shows the P2 badge and the sentence
  *"FREE HIT: Thundersteps may hit Knight of Astaris. Retaliate?"*.
- **Timing is readable with `os.clock()` in the VM** (MoonSharp exposes it): 100 calls of the tracer on the
  corner pair 3.6 ms each, a fully walled target 8.4 ms, a clear line 0.26 ms.
- **What each capture shows (scratchpad):** `s64_before_L1_half.png` (S63: the ACTIVATED Knight in the central
  channel, Thundersteps north of the east block at 20/20, `AP: 2/2`, no Target button) /
  `s64_after_L1_half.png` (S64: the red **Target** label on Thundersteps) / `s64_after_L2_hud.png` (the P2 Blue
  FREE HIT prompt, `Knight of Astaris | AP: 0/2`).

#### 4.0.aw — The S65 drives: a shot through a screening unit, a Pinpoint shot through a unit and through a husk, before and after

Added 2026-10-11 (S65). BEFORE on the S64 build and AFTER on S65, each a fresh game through the whole chain
(§4.0.aq route with **Blue = Polinore, Prime Archivist** — `onSeekerBlue_polinore()` — a seeker that carries
Pinpoint and RNG 12; Red = Sigrith; Red's Astarian Pathways at the centre, Blue's **Starcast Halls** at
(0, 10.5) — a Polinore deck's terrain is not Noxious, the tray guid differs: `52e03b`). Full account:
`docs/progress/phase_2ba.md`. Driver facts:

- **A line of fire clear of every region: z = −5.** Astarian Pathways spans z −3.5..3.5 and Starcast Halls sits
  north; the three probe points (−5, −5) / (−1, −5) / (3, −5) (or (−4, −5) / (−0.5, −5) / (3, −5) for a 6"-RNG
  shooter) hold a shooter, a screen and a target with no region on any rim line, so the only blockers are
  models. Check the screen covers EVERY rim line of the target before trusting a refusal: from P at x = xP the
  lines to the target's rim pass x = xS within `|dz| <= r_T * (xS − xP) / (xT − xP)` (0.45" for a 0.886" target
  at 3 from a shooter at −5 with the screen at −1) — the screen's radius must exceed it. On the S65 build
  `Movement.has_los_to_base(P, T, r_T, {guids}).blockers[1].id` names the screen; on S64 nothing does.
- **The bid can spend the unit you wanted to deploy.** The bid script bids each hand's FIRST card; in the AFTER
  game that was Red's Valcarist Priest (the only non-Pinpoint shooter in hand). Read the hands at the mulligan
  step (`s65_e8_hands.lua` prints `rng`) and pick a bid card that is not the unit under test — or, as S65 did,
  find the same role in the other seat's hand (Blue's Momentum Weaver, RNG 10). `s65_deploy.lua` takes
  `PREFER_PK` so either seat can stage an extra unit.
- **A husk is parked by moving its State entry AND its object** (`State.husks[id].position`, then
  `setLock(false)` / `setPosition` / `setLock(true)` on the standee) — `Bridge.move_unit` is for units. The four
  placed husks measure 0.591" (standee-measured); a husk with no standee reads the logical 0.4".
- **To put a seat's second unit on the table you walk two activations:** end the first unit's activation with
  `State.resolve_decision({ action = "end" })` (the End Activation button's payload), let the other seat select
  its unit (`action_select_unit` → `{ unit_id = ... }`), end that, and the first seat's `action_select_unit`
  comes round (`s65_b0_next.lua`). Every activation leaves the unit exhausted — read `exh` before choosing the
  shooter for the next capture.
- **Timing with the model layer** (`os.clock`, 100 calls, 3 units + 4 husks): a clear centre line 0.55 ms; a
  screened target 22 ms (33 traces, each a model loop plus the region scan); the model-blind `has_loe_to_base`
  0.22 ms. A target paint with five screened enemies costs ~110 ms once; the range test runs first.
- **What each capture shows (scratchpad):** `s65_before_L3_half.png` (S64: the Priest ACTIVATED, Sigrith on the
  line, Polinore with the red **Target** label) / `s65_after_L3_half.png` (S65: the Weaver ACTIVATED, Polinore on
  the line, Sigrith with NO label); `s65_before_L2_half.png` / `s65_after_L2_half.png` (a husk on the line: the
  Priest labelled on S64, Sigrith unlabelled on S65); `s65_after_L1_half.png` (S65: the Weaver on the line,
  Sigrith labelled — Pinpoint).

### 4.0.ax — Equipping through the deploy drop door; a crit with real offers; the concurrent-trigger prompt (S66)

**The equip door is a DROP, not a decision answer.** During `deploy_equip_select` the real path is `onObjectDrop
(colour, card_obj)` with the card positioned over the battlefield → `_handle_deploy_equip_drop` → the
`deploy_equip_target` picker (Target buttons) → the Equip button's payload `{ target_id, confirmed = true }` via
`State.resolve_decision`. `DebugSpawn.give("Great Shield", "player1")` seeds the card into the hand ZONE and the
logical hand (async: find the spawned object by `Bridge.detect_zone_card(nil, obj)` one exec later; `getNickname`
is not a method on these cards). Answering `deploy_equip_select` with `{ card_name = ... }` falls off the end (the
2026-08-09 trap above). Each equip raised Auric's `hammerhafts_heritage_draw` (`{ draw = false }` declines). Relics
cannot be given (`CARD_SPAWN_DB` holds attachments, channels and swifts). Driver: `s66_equip_drop.lua`.

**A crit with real offers.** `Combat._die_override` suppresses every offer (G16), so to SEE a retaliation offer or
the §14.4 side prompt, leave it unset and answer `die_roll` with a NUMBER (20 = a crit). Caldera's Fist is offered to
the defender's seat first ("decline"). The order of what follows is the finding: S65 raised `retaliation_offer`
before Devastate's damage; S66 raises `concurrent_trigger_side` at the INITIATIVE seat first, and `onDecisionBtn1`
("Mine first") / `onDecisionBtn2` ("Theirs first") answer it from the seat. Driver: `s66_g3_fire.lua` with
`STOP_AT = "concurrent_trigger_side"` to capture the HUD.

**The initiative seat is decided by the setup bid**, so two games of the same chain can put the side prompt at
different seats (Red in the BEFORE game, Blue in the AFTER): read `State.initiative` before deciding which button is
"the attacker's side".

**The hands differ per game**: the bid script spends each hand's LAST card now (`s66_e9_bids.lua`), so the first
cards stay for deploy; read the hands first (`s65_e8_hands.lua`).

### 4.0.ay — Driving the S28–S35 doors from the harness; a bridge push does not keep the Global's state (S67)

Twenty-six harness scenarios now drive the slot walk, the slot kinds, the reaction windows, the reset, Runefold and
Ambush deploy from inside the VM. What four builders had to learn to write them, so the next harness pass does not:

- **Where a block can go.** The harness's file-local wrappers are scoped to their `if … then` blocks: at the
  splice point used in S67 (right after `s21ui_stub`) `s21ui_env`, `s21ui_unit` and `s21ui_stub` are in scope but
  `s21_env`, `s21_unit`, `s21_activate`, `persist_env` and `s21ui_activate` are not (their blocks close at ~:1427 /
  ~:2133, or open later). A block copies what it needs under its own prefix and wraps itself in `do … end` (the
  200-local cap). A **new harness file is not an option** — six fence specs treat every other build-order file as
  production (`s43_ca50_fence_spec`'s exact `HARNESS` path and equip census, `s35_prestage3_spec`, `s51`, s45, s63, s64).
- **No HUD button casts a spell.** The only door from the seat is `onObjectDrop(colour, card)` with a duck-typed card
  (`getGUID`, `getName`, `getPosition`, `setPositionSmooth`, `type = "Card"`; `main.lua` `_handle_action_card_drop`).
  The walk's unit slot is answered by **`onSpellTargetClick`** — `onUnitTargetClick` silently ignores
  `action_select_spell_target`. Spell Recall enters from the skills panel and then the discard picker
  (`onDiscardPickBtnNClick`, answer `{ choice, from_player }`), not through `_prompt_recall_spell_target` directly.
- **Under busted `State._on_pending_decision` is nil** (only `main.lua`'s `onLoad` wires it), so a scenario that drives
  buttons installs a copy of the hook in its local spec and falls back to `UI_Decision.show` when nil; in TTS the real
  hook renders. `_G.UI` and `_G.Player` can be shadowed by tables for a scenario's duration in the live VM — measured
  by the 158 / 158 run; the s37 sweep's proxy technique generalises.
- **Who holds the card.** Fortune's Favor's `after_attack_roll` goes to the DEFENDER's owner; Arcane Mirroring is held
  by the actor's ENEMY and the mirrored attack is made by that side's ally against its pick; a plundered Shatter ends in
  the opponent's banish pile; Telekinesis snaps the standee home instantly at accept and then moves it smoothly from
  the resolver; the free-position marker is removed with `destroyObject` by reference only.
- **`s21ui_env`'s `Events.reset()` drops the bridge's `on_spell_resolved` listener**, so "the card goes to the discard
  on resolve" is not covered by a drop-driven scenario; assert the engine's discard list instead.
- **A bridge push resets the Global's script state.** Sentinel: `State.round = 7` → `push` → `State.round = 1`; the
  on-disk save's `LuaScriptState` is empty, and `onSave()` by exec does serialise the live round. `mod_patches.md`'s
  "Save & Play reloads the in-memory state" is true of the table OBJECTS only for a game loaded from your own save (S68, §4.0.az: in a workshop-mod session the objects reset too), and never of the engine state. 🔴 **S68: the
  copy-the-save driver this line used to give does NOT work** — Save & Play always hands `onLoad` an empty string; use
  the shim in §4.0.az. A plain re-push is a fresh game, which is why every `push_and_test` lands on a clean table.

### 4.0.az — A mid-game reload through the bridge, and why a re-push is never one (S68)

**Measured S68, both halves.** (1) A bridge Save & Play hands Global `onLoad` `saved_data == ""` **always** — a
hooked `onLoad` read type string, length 0, with the on-disk save's `LuaScriptState` empty AND with it holding a live
`onSave()` (round 7 → 1 either way). `tts_test_bridge._load_script` never reads `LuaScriptState` at all. So S67's
"write `onSave()` into a copy of the save and push the copy" **cannot** work. (2) When TTS has the **Workshop mod**
loaded (the owner's normal state), every push prints *"Error: cannot commit save changes to a workshop mod, create your
own save"* and reloads the **pristine mod objects** — an empty table, everything back in bags. §4.0.ay's "true of the
table OBJECTS" holds only for a game loaded from a save of your own.

**The driver that works (S68).** Capture the state, then Save & Play the built script with a shim appended that feeds
it to the real `onLoad`:

```python
state = ex("return onSave()")                     # after driving the game to the point under test
shim = ("
local __s68_state = [======[" + state + "]======]
"
        "local __s68_onLoad = onLoad
"
        "function onLoad(s) if s == nil or s == \"\" then s = __s68_state end return __s68_onLoad(s) end
")
TTSBridge().save_and_play(save["LuaScript"] + shim, ui=save["XmlUI"])   # then wait ~4 s
```

That is a fresh VM, the real `onLoad`, the real 5-frame block and the real `State._on_pending_decision` render, with
the captured state. What it is NOT: the world is the pristine mod, so standees, cards and their bound affordances
(attack-target buttons, deploy anchors) are absent — those cannot be validated through the bridge; a true save → load
needs a human (save the game to a slot of your own in TTS, then load it). The S68 driver scripts (`drive_full.py`
Step 0 → setup → deploy with adaptive bids and unit picks, `act.lua`, `reload.py`) follow this shape.

**Three driver facts from the S68 drives.** The opening hand is a fresh shuffle every push, so a bid or stage keyed on
a card NAME breaks on the next run — pick the cheapest non-unit card for the bid (distinct costs, or the tie-break
roll-off recurses) and the cheapest deployable unit; hand-zone cards have EMPTY nicknames, so resolve them through
`Config.map_card_id(getData().CardID, CustomDeck)`; and after the first seat's last placement the NEXT prompt may be
the other seat's `deploy_select` (no equip step when nothing can be equipped), so press equip-done only when
`deploy_equip_select` is pending for that seat — a blind `onDecisionBtn1` answers the other seat's staging and it
deploys nothing.

### 4.0.ba — Casting a spell from a driver, and reading an effect across a reload (S69)

**Cast through the menu's spell door, never a bare `Spells.play_spell` while the menu is up.** Measured S69: with
`action_choose_action` pending, a direct `Spells.play_spell("player1", "Forced March", { id })` passed its checks (echo
spent, `channel_played` set, one ResolutionStack frame) and then sat forever — its own prompts
(`andravons_protection` here) were QUEUED behind the still-pending menu, `pending_decision` stayed the menu, and the
resolver never ran. The door resolves the menu first: `State.resolve_decision({ action = "spell", card_name = … })` →
`action_select_spell_target` → `{ target_id }` → then decline whatever reaction prompts arrive (`swift_reaction`,
`andravons_protection`, `damage_absorb` → `State.resolve_decision("decline")`). Targeting your own seeker with a
damaging spell raises its own protection prompts; seed the card into `State.players[pk].hand` and raise echo first.

**Reading an activation effect.** `Combat.effective_stat(uid, "spd")` (Forced March +3), a probe
`Combat.apply_damage(uid, 1)` on a Writhing Pain target (3 lost = +2 frailty), and the two lists —
`#State.activation_spell_effects` (the serialized records, G37) and `#Spells._activation_effects` (the VM sids). After
the §4.0.az shim reload both must read the same as before it; after `State.resolve_decision({ action = "end" })` both
are 0 and the stat is back to base. The SPD itself is not visible on the pristine post-reload table (no standee, so no
move ring) — read it. Scripts: scratchpad `s69/fm_drive.py`, `s69/wp_drive.py`, after `drive_full.py action`
(whose last deploy step can throw when Blue's second card differs; the game still reaches the action phase).

### 4.0.bb — Driving a WRONG-seat drop or click, and why the ordinary table never shows the gate (S70, B-7)

Every standee door (`onObjectDrop` → `_handle_action_unit_drop` / `_handle_place_model_drop`) and the two unit
buttons (`onUnitActivateClick`, `onUnitTargetClick`) gate on the colour TTS passes as the first argument, through
main.lua's `_drop_owner_ok` — the mirror of the HUD's `_prompt_owner_ok`. **The gate cannot bite on the ordinary
driving table:** hot seat is the default (`State.hot_seat ~= false` falls open), and a prompt owner whose colour
nobody occupies falls open too. To see it:

```lua
-- Online, both colours occupied. The real Player table only has the one human; stand one in (what the harness
-- s67c / s70 scenarios do). Put it back afterwards — Player is a global the rest of the VM reads.
S70_PLAYER0 = Player
Player = setmetatable({}, { __index = function(_, color) return { color = color, seated = (color == "Red" or color == "Blue") } end })
State.set_hot_seat(false)
-- The wrong seat lets go of Red's active standee 2 inches away (the colour is what TTS would pass for a Blue drag).
local so = getObjectFromGUID(State.units[red].guid)
local p = so.getPosition()
so.setPosition({ p.x + 2, p.y, p.z })
onObjectDrop("Blue", so)          -- ignored: menu still pending, standee sent home, one amber line
onObjectDrop("Red", so)           -- the owner's drop resolves (if the destination is legal -- see below)
Player = S70_PLAYER0
State.set_hot_seat(true)
```

Measured S70 on the final build, a real game at Red's action menu, the owner seated Red: the Blue drop left
`action_choose_action` pending, the unit at its square, and printed `That unit is Red's to move — the drag was
ignored.`; the Red drop moved Sigrith and spent 1 AP, silently.

Two driver traps met on the way: **(1) pick the destination with the engine's oracle** — `act.lua` parks the Blue
totem 2.4" from Red's seeker in a board corner, so the obvious `x + 2` landed on the Revenant's base ("would stack")
and `x - 2` was off the battlefield; grid-search `Movement.validate_move(uid, cand)` and drop at the first legal
point. **(2) an early `return` inside the exec skips the restore** — write the Player / hot-seat restore as the
LAST line of a separate exec, or a refused probe leaves the VM online with a stub Player.

**The card drop doors are NOT gated and that is deliberate:** a card is authenticated by the hand it came from
(`Bridge.detect_zone_card` resolves the owner; the action card drop refuses an owner that is not the prompt's
seat), so a wrong-seat card drag is already refused for a different reason.

### The rest of §4 — traps that corrupt the scenario itself

🔴 **A mini taken from the Miniature Pool has no live script for one frame.** Measured in TTS on
2026-08-08, in two consecutive execs against the *same* object:

```lua
-- exec 1: take it, read it immediately
local obj = pool.takeObject({ guid = g, ... })
HudCompat.read_health(obj)   --> nil, nil
-- exec 2: read the same object a moment later
HudCompat.read_health(obj)   --> 8, 8
```

`Bag.takeObject` hands back a genuinely usable object — it resolves by GUID, enumerates in
`getAllObjects`, and answers every **native** accessor (`getPosition`, `setRotation`, `getGMNotes`).

⚠️ **Two live runs disagree about the GUID half of that sentence, and neither has been re-tested.**
The 2026-08-08 measurement above took a **mini out of the Miniature Pool bag** and
`getObjectFromGUID` resolved it in the same exec. The 2026-08-14 (S27) run took **cards out of a
precon bag** and recorded the opposite: the returned object was not resolvable by GUID for a frame
and had to be re-found by position in a later exec. The plausible reconciliation is that these are
different object classes on different code paths (`Custom_Model` mini vs `Card`, and a card
additionally gets re-parented by whatever zone it lands in) — but that is a hypothesis, **not a
measurement**, and nobody has run the differential. Until someone does: **hold the GUID you asked
for, and if the resolve comes back nil, re-resolve in a later exec rather than concluding the take
failed.** The `obj.call` gap below is separate and is confirmed on both runs.

What is missing, on both runs, is the per-model Lua script, so `obj.call` answers nothing. Every HP-bar read and
write in this engine goes through `obj.call` (`HudCompat.read_health`, `.modify_health`,
`.reset_health`), so for one frame a freshly-taken mini has no bar at all. This is **not** a
scriptless-model problem: all 132 pool minis carry a 16,230-character `LuaScript`. A model that has
been **resident** on the table answers immediately — `Twinblades Skirmisher 3` (`21a55e`), sitting in
a tray after seeker unpacking, read 10/10 at once. A synchronous scenario body cannot wait the frame
out, so borrow a resident model rather than taking a fresh one whenever the bar is the subject of an
assertion.

🔴 **FIVE drops in the setup flow raise a CONFIRM that the driver must answer** — this used to say
three, and the two it omitted are the two that bite hardest. A drop that looks accepted on the table
is *not* committed until it is confirmed — `State.terrain_pieces` stays empty, the turn does not
advance, and it reads exactly like a rejected drop.

| Drop | Confirm | Guard predicate |
|---|---|---|
| Terrain piece / husk | `Placement.confirm_pending()` | `UI_Decision._placement_pending` |
| Bid card | `UI_Decision.resolve_bid_confirm("confirm")` (`ui.lua:2675`) | `is_bid_confirm_active()` |
| **Deploy unit CARD** | `UI_Decision.resolve_deploy_confirm("confirm")` (`ui.lua:2927`) | `is_deploy_confirm_active()` |
| Deploy standee | `UI_Decision.resolve_place_confirm("confirm")` (`ui.lua:2797`) | `is_place_confirm_active()` |
| **Attachment equip** | `UI_Decision.resolve_equip_confirm("confirm")` (`ui.lua:2905`) | `is_equip_confirm_active()` |

All five are checked by `onDecisionBtn1` **before** it consults `DECISION_BTN_CHOICES`, in that order
(`ui.lua:4834-4865`) — so any latched confirm swallows a click you meant for the prompt underneath.
§8.2.5 has the one-liner that prints all six predicates at once. And note
**`Placement.cancel_pending()` does not clear `UI_Decision._placement_pending`** — the latched UI
confirm then silently swallows your next `onDecisionBtn1`. `auto_place_husks` nils the same field
directly and has the same gap.

🔴 **`setPosition` without a rotation locks a TILTED piece.** A terrain piece placed
programmatically settled at `rot = (1.6, 353.2, 3.8)` and `confirm_pending` locked it there; a third
of it sat below the mat plane (bounds y 0.829 vs mat top 1.150) and the mat clipped it — which reads
as "part of the piece is cut off". A hand-drop lands flat at `(0, y, 0)` because TTS's drop-snap
levels it; a teleport does not. Set rotation and y explicitly (`y = 1.10` for terrain), or hand the
drag to a human.

🔴 **Answer shapes are exact, and a wrong one used to freeze the phase.** Two callbacks were caught
live: `deploy_equip_select` accepts only `{ swap = true }` or `"done"`, and `action_choose_action`
accepts only a table, `"end"` or `"undo"` — where the table is dispatched to `_action_execute`, whose
own chain must recognise `choice.action`. Since S26 an unrecognised answer re-prompts with a beacon
naming the type and payload instead of freezing, and the re-prompt is bounded (a per-type consecutive
cap, plus a depth guard in `State.set_pending_decision` for the inline auto-resolver path). Before
that it left `pending_decision == nil` with an empty queue and no output. **Equipping from hand is
not driven through the decision at all** — it is `Phases._deploy_equip_drop(pk, card_name, card_obj)`.

🔴 **A card still inside a TTS hand zone CANNOT be moved by script, and the failure is silent.**
Measured 2026-08-14: a unit staged while its card was still in the hand zone was parked by
`Bridge.place_unit` — `_park_deployed_card` demonstrably ran, the card came back `locked = true` —
and the card never moved. It stayed at (−4.57, 3.80, −28.00), the hand zone, at hand-layout height.
TTS's hand auto-arrange intercepts `setPositionSmooth`; `_park_deployed_card` takes a `lift_first`
argument that escapes it with an instant `setPosition` first, and `place_unit` passes **false**
(`bridge.lua:4976`) — correctly, because in real play the drag out of hand is what produced the drop
event, so the card is already clear by then.

**A driver (or a bot) must physically lift the card out of the hand zone before staging it.** Note
what a swallowed park costs: `place_unit` books the slot in `Bridge._deployed_card_slots` regardless
(`bridge.lua:4982`), so slot 0 is booked to a card sitting in the hand zone and is burned for that
unit's whole life — the row then starts at slot 1.

🔴 **`deploy_equip_target` requires `{ target_id = …, confirmed = true }`.** Answering with
`{ target_id = … }` alone falls through to the defensive fallback at the tail of the callback
(`phases.lua:5554-5557`), which returns the card to hand and re-prompts — which reads exactly like a
silent engine failure and is not one. It is the documented two-step: `onUnitTargetClick` opens the
equip-confirm dialog **without** resolving, so `pending_decision` stays alive.

That fallback goes through `Bridge.return_bid_card_to_hand`, i.e. it puts the card **back into the
hand zone**. A second drop that re-finds the card at its old position therefore gets `nil` and equips
UNBOUND — which produced a false "Stage B is broken" reading for several minutes. Combined with the
rule above: **locate cards by GUID or CardID, never by position, and lift the card out of the hand
zone before every drop.**

🔻 **RETRACTED — "the physical hand and the logical hand can hold different cards" was a driver
artefact, and the retraction is the lesson.** This slot used to record a 2026-08-14 measurement in
which Red's `State.players.player1.hand` and the seven cards in Red's hand zone shared exactly one
name, and called it "a live divergence, not a driver artifact". It was measured on S27's **retracted
precon-bag route** — the same broken driver that produced the false "the engine HUD never renders"
headline. Re-measured on the proper Step 0 chain (`phase_2o.md` §11, cross-checked against
`phase_2n.md` §8): **the two hands match exactly, 7/7.** Nothing here needs investigating.

⚠️ **The re-run trap, which is what made the false reading plausible.** `getName()` on those cards
returns `""` — they carry no Nickname — so a name-by-name comparison shows seven blanks against seven
logical names and reads as *total* divergence. Resolve a physical hand card through
`Bridge.detect_zone_card` or its CardID, never `getName()`.

**`State.husks` is keyed by id, not an array** — `#State.husks` reads 0 on a perfectly full table.
Count with `pairs`.

**`Events.on` does not dedupe on `source_id`.** Registering a legacy a player already holds (e.g.
`Legacies._register_andravons_protection("player1")` when their seeker already granted it) produces
two handlers and two prompts for one event. Check
`Events._handlers['on_damage_about_to_be_dealt']` first, and `Events.off(source_id)` to undo.

**`UI.getAttribute` reads the XML-DECLARED value, not the runtime one.** `engineHud` returns `nil`
for `active` while the HUD is visibly on screen. Never use it to decide whether a panel is showing —
capture the screen (§1) or test behaviourally. And note the converse in §4.0: a capture only settles
the question if the state in it is reachable.

**`Placement.drops_open()` is the readiness predicate — `stage ~= "done"` is not.** Both
`Placement.reset()` and `set_terrain_count()` write a terrain stage, and `Placement.activate()` calls
both *before* the asynchronous TERRAIN ORDER roll. So between `activate()` and `Placement.start()`
the stage reads `terrain_1` while nobody has yet won the right to place anything. A drop in that
window used to land physically on the mat and never enter `State.terrain_pieces` — invisible to every
later spacing, keep-out and line-of-sight check. Gate on `Placement.drops_open()`.

**Hands are empty during placement.** Under the S25 order the opening hand is dealt *after* terrain,
so a driver that reads or seeds `State.players[pk].hand` between the TERRAIN ORDER roll and the
mulligan is working on an empty list. Measured live: `p1hand = 0` during placement, `7` immediately
after.

**`State.deployment_zone` exists in two shapes in the wild** — the per-player table
`{ player1 = N, player2 = M }` and a legacy bare integer from a pre-S25 save. `Bridge._zone_id_for(pk)`
is the only safe reader: it handles both, and for the legacy form it takes player1 as the recorder and
gives player2 the diagonal opposite. Reading `State.deployment_zone` directly against a legacy save
either hard-errors or hands both armies the same corner.

**Stat shape.** A deployed unit carries `{acc, def, hp, pow="5/3", rng, spd}`; CARD_DB carries
`{accuracy, defense, health, power_hit, power_graze, range, speed}`. `State.add_test_unit` defaults
to the **runtime** shape, so `stats = CARD_DB[name].stats` produces a unit combat misreads — with no
error. Convert:

```lua
stats = Bridge._map_card_stats(CARD_DB[name])
```

**Die override.** `Combat._die_override` is the **value**; `Combat._die_override_persist` is a
**boolean** meaning "don't clear after one use". Setting only `_die_override_persist = 20` does
nothing, because the gate in both `Combat.roll_die` and `Combat.await_player_roll` is
`if Combat._die_override`. It does **not** reach the TERRAIN ORDER roll-off when
`Bidding._die_roll_fn` is set — that hook bypasses the prompt flow, and therefore `Combat`, entirely.

**Skills must be registered, not just listed.** Putting `skills` on a unit does not make them fire:

```lua
local uid = State.add_test_unit({ … , skills = CARD_DB[name].skills })
EffectRegistry.register_unit_skills(uid)     -- REQUIRED
```

Verify with `Events._handlers['on_unit_defeated']` — entries carry `source_id` like
`jinx_tragedy_of_greed:Jinx`, with fields `{fn, source_id, priority, description}`.

---

### 4.0.bc — Driving a skill attack into a Counterattack bearer; the §14.4 prompts off the converted emitters (S71, D-22)

**The skill door from the seat, by answer shape.** `action_first_activator` → `{ first = "<pk>" }` (the initiative
seat may hand the first activation to the other seat — the cheapest way to get the unit you want activated first);
`action_select_unit` → `{ unit_id }`; `action_choose_action` → `{ action = "skill", skill_name = "<DISPLAY name>" }` —
🔴 **the display name ("Smite", "Wild Strike"), not the resolver key**: `"wild_strike"` falls through
`_unrecognised_answer` and silently re-raises the menu (measured S71 — the menu came back and nothing else moved);
`action_select_skill_target` → `{ target_id }`; `die_roll` → a NUMBER. Park the attacker with the real melee oracle,
not a guessed offset: set `State.units[a].position` next to the defender, `Engagement.update()`, and keep the first
offset where `Combat.validate_melee_attack(a, d).valid` (dx = 1.6 for two standard bases), then
`getObjectFromGUID(a.guid).setPosition(...)` so the board matches. Driver: `s71/skill_attack.py` (generic: attacker
seat, skill name, die).

**What sits between the die and the thing under test.** A seat holding a damage swift (Shield of Andravos) gets a
`swift_reaction` (`window_type = damage_about_to_be_dealt`) BEFORE the damage, then Andravon's Protection's own
`andravons_protection` offer; both decline with `{}`. Only then does the hit land and the post-hit chain run. The
S70 build (BEFORE) returned straight to the attacker's `action_choose_action` — Wild Strike into a Counterattack
bearer, Sigrith 18 → 13, the attacker untouched, no offer. The S71 build (AFTER) raised `retaliation_offer` at the
defender's seat (`kind = retaliation`, Auric vs Sigrith), `onDecisionBtn1` → the retaliation `die_roll` at that seat →
the swift windows again for the retaliation's damage → back to the attacker's menu at AP 0.

**🔴 `Combat._die_override` suppresses every offer (G16) — in the HARNESS too.** `s71.smite_counterattack` first
asserted the offer with the override set: the retaliation swung (the HP assertion passed) and no `retaliation_offer`
was ever raised. Answer `die_roll` entries with a number from the auto-resolver instead; `{}` accepts the offer.

**The activation-start side prompt (Stage 3).** `drive_regen.py` prefers a Regeneration unit for Red and a Noxious
Fumes unit for Blue at deploy, but the deployable set is the drawn hand and neither bearer came up in two games; the
driver then grants the ONE skill onto a deployed non-seeker unit (`EffectRegistry.grant_skill(uid, { skill_name,
source_id, level })`) and says so — a stated seed, as is the HP set to the lethal boundary (2). Park within 6" by the
oracle `Movement.is_within(fumes, regen, 6)`, hand the first activation to the bearer's seat, answer
`action_select_unit` → the click raises `concurrent_trigger_side` at the INITIATIVE seat with
`context.sides = {{ player_key, labels }, …}` and `context.event = "on_activation_start"`, nothing applied yet (HP still
2). `onDecisionBtn1` ("Mine first" from the initiative seat) → the heal lands (4), then the Fumes damage opens the
victim seat's `damage_about_to_be_dealt` swift window and Andravon's Protection before it lands (2), then
`action_choose_action` at AP 2/2. The HUD's second button reads "Theirs / first" on two lines at this label length
(S66 measured ~10 characters per button; it is legible, recorded). Driver: `s71/regen_steps.py` + `settle.py`.

**Observed once, not reproduced:** after a `push_and_test` followed by a fresh push and the full startup chain, the
first capture of the action phase showed the WHOLE engine HUD inactive (no round bar, no reactions button, no prompt)
while `UI.getXml()` held every id and `State.pending_decision` was the offer. `UI_Engine.show(); UI_Engine.update();
State._on_pending_decision(State.pending_decision)` brought it all back in one exec. The only `UI_Engine.hide()` caller
is `confirmPlayAgain`. If a capture shows no HUD at all, re-show before concluding anything about rendering.

### 4.0.bd — Driving a Rush run into Overwatch, a Storm's Eye charge, and the griza seat's cast-cost prompts (S72)

**Answer shapes learned the hard way.** A NUMBER slot (`action_select_spell_slot_number`, Somber Surrender's "how
much damage?") takes `{ card_name = <value> }` — the value travels in the same envelope as every other slot pick; a
bare number is an unrecognised answer and CANCELS the cast (the menu came back, echo untouched). A POSITION slot
(`action_select_spell_slot_position`, Rush of Salvation's landing) takes `{ destination = { x, y, z } }`. The
`overwatch` offer takes `{ overwatch = true | false }`; `knockback_decision` a bare integer (the distance).

**Probe the card's own filter before answering a position slot.** `Spells.DEFINITIONS[name].target_slots[2]
.position_filter(dest, { absorber }, nil, pk, trigger_ctx)` returns `true` or `false, reason`; grid-search a ring
around the defender with it. *S92: prefer the live decision's `State.pending_decision.context.check(dest)` → `ok,
reason` (or `Phases.spell_position_check(slot, dest, answers, per_slot, pk, trigger_context)`; for a skill point
`Phases.skill_position_check(uid, skill, dest)`): it runs EXACTLY the checks the walk will run on that answer — the
bounds envelope included — bound to the walk's real answers, and never mutates (`answer_protocol.md` §7, G48).* Two refusals met: a landing whose base edge crosses the ±15 battlefield bound
("destination off the battlefield" — the unit's base radius counts, so −14.6 is out) and every chord that sweeps a
base ("path blocked by …" — CA-15's straight-line path test; a curved run is refused. *S80: superseded — a blocked
chord is now answered by a curve within the bound, and the refusal reads `… -- no path within N"`*). The deploy placement has the
same shape: `Bridge.validate_placement(pk, pos, standee)` returns `false, "standee base not fully inside deployment
zone"` at the zone's edge — grid-search inward (the driver's last placement needed `(13.5, 10.5)` in zone 1).

**A charge from a driver:** `{ action = "charge", destination = <point beside the target> }` on the action menu;
with one adjacent candidate the engine skips `action_charge_pick_target` and goes straight to `die_roll`. Pick the
point with BOTH oracles — `Movement.validate_move(uid, dest, { max_inches })` for the lane and, with the unit
temporarily moved there, `Combat.validate_melee_attack(uid, target)` — a corner crowded with bases refuses most of
the ring.

**What the S72 build shows from a seat.** Rush's run with an unexhausted enemy Overwatch holder in its trigger band
of the landing (S72: 6"; *S96: within 1" or within the holder's effective RNG, rim-to-rim — 10" for the printed
Arcane Sentinel; a melee holder with no RNG triggers only within 1"*): `overwatch` at the holder's seat BEFORE the attack's `die_roll` ("Tarok Beast may exhaust for a free attack
on Griza, Lingering Wound?"); the S71 build went straight to the roll. A MELEE holder 4" from the landing is offered
and, on Yes, fires no shot and is not exhausted — Overwatch's reach rule, pre-existing; use a ranged holder to see
the shot. *(S96: a melee holder with no RNG is no longer offered at 4" at all — only within 1", where it can reach.)* A charging ally of a Storm's Eye owner: `knockback_decision` (`max_inches = 5`) at the charger's seat after
the hit; the S71 build landed the hit with no prompt. A push stops on contact with a neighbouring base (G30), so a
crowded corner shows a 0.1" slide.

**Seeds a reactive swift needs.** A card inserted into `State.players[pk].hand` is enough for the `swift_reaction`
window (the logical hand is what the reaction scan reads); no physical card is needed to answer through
`State.resolve_decision`. `EffectRegistry.grant_skill(uid, { skill_name = "Overwatch", source_id, level })` seeds a
holder. The same logical-hand seed works for a CHANNEL cast through the menu door (`{ action = "spell", card_name }` →
`action_select_spell_target` → `{ target_id }`): the door reads the logical hand and the cast resolves without a
physical card. Scripts: scratchpad `s72/drive_full.py <tag>` (thundersteps vs griza), `s72/drive_resume.py` (from the
setup bid), `s72/finish_deploy.py` (whatever deploy step is pending, with the placement grid-search), `s72/step.py
probe | resolve "<lua>" | lua "<body>"`.

**The griza seat's cast-cost prompts (S72 Stage B).** Griza active, a heal cast from the menu: the target pick resolves
into `soul_sacrifice` at her owner's seat with NOTHING spent (echo and HP unchanged until the answer) — answer
`{ sacrifice = true }` (she takes the cost, echo untouched) or `{ sacrifice = false }` (echo; with too little echo the
button reads "Cancel cast" and the cast is refused, the card staying in hand). Essence Burst then runs at the spell's
resolution: one enemy engaged with a healed ally is struck with no prompt; two or more raise `essence_burst` at the
legacy owner's seat — answer `{ card_name = <enemy unit id> }` from `context.entries` (anything else takes the first
sorted). Two driver facts met on the way: the engine HUD came up INACTIVE after `push_and_test` + a fresh push for the
second session running (`UI_Engine.show(); UI_Engine.update(); State._on_pending_decision(State.pending_decision)`
restores it — re-show before concluding anything about a missing panel), and Blue's setup bid once failed on a
transient hand-object read (`Player[colour].getHandObjects()` a frame too early) — `drive_resume.py` retries it.

### 4.0.be — Driving Mystic Reverberation from the liena seat (S73)

**Step 0 with liena:** `onSeekerRed_liena()` — the box's seeker card is **Kar-Mamok** (the `liena` label names the
legacy card, Liena, Who Dreams). The precon carries Trample Through ×2, Trial of Stone ×2, Mind Harvest ×2, Arcane
Mirroring ×2 and Rippling Potential; a deal without Trample Through was seeded into the LOGICAL hand
(`table.insert(State.players.player1.hand, "Trample Through")` — the menu door reads the logical hand, §4.0.bd).

**Pick a MOBILE ally to deploy beside Kar-Mamok.** Arcane Sentinel has no `stats.speed` (the stationary sentinel), so
it is never a Trample Through mover and never a substitute; the S73 driver deploys the cheapest unit with a speed.

**Trap — a Frenzied ally blocks the activation SILENTLY.** Paxos Gorehorn is Frenzied: `{ unit_id = <Kar-Mamok> }` on
`action_select_unit` was refused with only a chat line ("Cannot activate: Frenzied allies must activate first") and
the same prompt re-raised — to a driver it reads as "the answer did nothing". Capture `printToAll` around the
`resolve_decision` to see the reason; activate and end the Frenzied unit first. A side prompt can also sit in front
of the menu (Primal Totem's `relentless_surge`): `{ action = "end" }` answers THAT, not the menu — probe before ending.

**The sequence:** activate Kar-Mamok (exhausted from activation start) → `{ action = "spell", card_name = "Trample
Through" }` → `{ target_id = <Kar-Mamok> }` → `{ destination = {x, 1.1, z} }` (grid-search `target_slots[2]
.position_filter(dest, { mover }, nil, pk, nil)`) → `mystic_reverberation` at the owner's seat, `context.entries` =
the legal substitutes within 6" rim-to-rim → `{ card_name = <unit id> }` (or `"decline"`) → for a re-walked spell the
OTHER slots are asked again for the substitute (Trample Through: `action_select_spell_slot_position` with
`context.unit_id` = the substitute; grid-search with the substitute as the mover) → the substitute's effect lands, the
echo is NOT charged again, the card reaches the discard after the drain, back to the action menu.
Scripts: scratchpad `s73/live/drive_full.py <tag>` (liena vs thundersteps), `finish_deploy.py`, `step.py`.

### 4.0.bf — Driving Necrophage from the griza seat (S74)

- **The seat.** `onSeekerRed_griza()`. The griza box holds Barrow Defiler; `drive_full.py`'s Red pick forces it (`s74/live/drive_full.py`). The deploy still hits the transient nil `deployable`, and `finish_deploy.py` finishes it.
- **The discard is empty in round 1.** A unit card only reaches a discard through a defeat or a discard effect. To test Necrophage in round 1, seed one card name into a discard pile: `table.insert(State.players.player2.discard, "Spirit Shaman")`.
  - A LOGICAL seed has no physical card, so the banish prints `[Necrophage] the physical card <name> was not found in the discard -- move it to the banish pile by hand.`. That is expected, and it is the miss-warning path. *(S92: the banish is retried first — immediately, +1 s, +1 s — so the line prints ~2 s later, and it also raises an attention `retry_failed`, the 10 s "Table check" HUD hint; §7.bg.)*
- **The answers.**
  1. `{ first = "player1" }`, then `{ unit_id = "deployed_barrow_defiler_<n>" }`. The `necrophage` prompt comes up at once, with entries `{ label = "Spirit Shaman (opponent's discard)", name = "player2|Spirit Shaman" }`.
  2. Answer with the seat's own slot click, `onSwiftReactionBtn1Click(Player["Red"])`, or with `State.resolve_decision({ card_name = "player2|Spirit Shaman" })`. Decline is `"decline"`.
  3. The menu then lists the copied AP skills under `available_skills` (Battle Cry 1, Heal 2), and the HUD shows a "Skills (2)" button.
  4. `{ action = "end" }` removes the copies.
- **Probe the skills through `u.skills`, not `EffectRegistry.has_skill`.** The latter takes a unit id, not the unit table, so passing the table reads false.

## 5. Reading live state

```lua
State.pending_decision          -- {type, player_key, context, callback}
State._decision_queue           -- queued entries
State.current_activation        -- {unit_id, ap, …}
State.placement                 -- {stage, turn, first_turn, skip_request, pending_drop, completed}
State.activation_order          -- {first_activator, last_player, …}
Events._handlers['<event>']     -- {fn, source_id, priority, description}
obj.getButtons()                -- {click_function, label, position, width, height, font_size}
Placement.drops_open()          -- is the drop channel live? (§4)
Bridge._zone_id_for(pk)         -- deployment zone, both storage shapes (§4)
Bridge.is_standee_object(obj)   -- would the claim scan even consider this object?
HudCompat.resync_health()       -- -> synced, drifted, unresolved
Bridge.validate_placement(pk, pos, obj)
Combat.validate_melee_attack(a, b)   -- NOT validate_attack; that does not exist
```

`HudCompat.resync_health()` is the triage call worth knowing: `drifted > 0` means bars had gone stale
and have now been repaired; `unresolved > 0` means those units have **no reachable HP bar at all** —
no object, no model script, or a `unit.guid` pointing at a card rather than a model — which no HUD
fix can repair.

A change-detector that emits only on transition is far more useful than polling by hand — poll a
one-line summary every ~6s and print on change.

---

## 6. Scenario discipline

The rule (from `CLAUDE.md`): **you build the scenario, the user only clicks.** Concretely:

1. Drive the real sequence to the phase you need — do not seed a phase you could have reached.
2. **Verify preconditions before handing over.** Confirm the attack validates, the target is in
   range, the handler is registered. A scenario that cannot trigger wastes a round-trip and looks
   like a bug.
3. Fire the trigger, then say *exactly* which button to click and what to expect.
4. Read the result out of the live VM; do not ask for a copy-paste of anything you can fetch.
5. **Clean up and say what you left behind**: return minis, remove sandbox units, unregister
   handlers, clear `Combat._die_override*` and `Bidding._die_roll_fn`. A standee you *claimed* goes
   back via `Bridge.release_claimed_standee(guid)`, which restores the exact spot the model stood on
   before the claim moved it (S98: the claim FLIES the model to its spot over ~1 s; set
   `Bridge.STANDEE_CLAIM_FLIGHT_S = 0` in a check that reads the model's position in the same exec). Prefer it to `Bridge.return_standee_to_origin`, whose last resort
   when a model has no `origin:` GMNote and cannot be bagged is `destroyObject` — the mod ships a
   finite number of each model. (`release_claimed_standee` falls back to `return_standee_to_origin`
   only when it holds no record of the claim.)

Design the assertion so it can only pass for the right reason. For a "which card was discarded"
test, seed a hand where the *chosen* card differs from the *last* card — otherwise the old
take-the-last-card behaviour passes your test too.

---

## 7. The bot delta — what a bot needs that this does not give it

Everything in §2 marked ⚠️ is a place where **I substitute judgement a bot does not have**. Recorded
so the Stage 3 scope is honest. **None of this is built, and none of it should be built yet.**

📓 **The decision record is `docs/architecture/deferred_interactions.md`** — the register of accepted
divergences, deferred mechanics, scripted-door asymmetries and coverage gaps. When a row below says a
behaviour was *ruled* rather than *fixed*, that is where the ruling and its reasoning live; this
section says what a bot has to do about it.

Three rows changed in S25 (**Terrain**, **Husks**, **Models**) and are annotated rather than deleted —
what closed, and how, is itself the finding. **S27 moved two more**: `unit.card_guid == nil` narrowed
now that `place_unit` parks the card, and **Unbound attachment** is a new row because attachments now
carry GUIDs at all. Separately: the new turn-order prompts (`deploy_order`, `action_first_activator`)
and the two deploy swap pickers are genuine button decisions with no drag component, so they need no
entry here — they are bot-drivable today.

**S29 adds a whole new surface: the multi-slot answer protocol** (contract:
`docs/architecture/answer_protocol.md`). Three things there are *bot-specific*, because a
programmatic driver reaches states a human click cannot:

- **An empty pick.** `onDecisionBtn1` refuses a zero-length submission, so no human can send
  `{ targets = {} }`. A bot can, and until S29 that cast a half-composed spell at full echo. The
  guard now treats it as a cancellation — but it is the only thing standing between a bot and a
  silent full-price no-op, so a bot must not rely on it to mean "nothing happened".
- **A duplicate pick.** The seat's multi-target picker rejects a repeat click on an already-selected
  unit. A bot calling `Spells.play_spell` directly can pass the same unit id twice, and
  `Rites of Healing` does **not** de-duplicate — it would heal one ally twice.
- **`context.card_name` is a CARD_DB key on every raiser of `action_select_spell_target`**, and the
  per-slot human label lives in `context.prompt`. A bot keying off `card_name` is safe; one keying
  off the rendered prompt string is not.

Also bot-relevant: the reactive-swift callback already accepts a `targets` field that **no human
seat ever fills** (the HUD slot click sends `card_name` alone), so that channel is live for a
scripted caller today.

**S30 adds two more, and both are cases where the BOT gets the WORSE answer than a human.** S30
routed all six seat-reachable cast doors through the slot walk, so a human answering any of them now
composes every slot. Two scripted paths bypass the walk entirely and were left as they were:

- 🔴 **Echo of Sarstan's scripted short-circuit** (`effects/spells_swift.lua`, the
  `if targets[2] then cast({ targets[2] }) … end` branch above the prompt block). It wraps a single
  scalar into a one-element array and casts directly. For a multi-slot def that array is short by
  every slot after the first. So a bot resolving Echo of Sarstan with `targets = {"Shatter", "e1"}`
  deals Shatter's 2 damage and the target **keeps its item**, while a human answering the same card
  is asked both slots and the item is destroyed. Same card, two rules, decided by *who is answering*.
- 🔴 **Doors 7 and 8: `spell_plunder` and `rippling_potential`.** Both resolvers nest
  `Spells.play_spell(player_key, <card>, spell_targets, …)` with a caller-supplied slice of their own
  `targets` array and consult neither `target_slots` nor `target_filter`. No seat can reach them
  today because their own defs declare no target shape — but a bot calling the resolver directly can,
  and gets the pre-S30 behaviour. See `docs/architecture/answer_protocol.md` §5.

The general form, worth stating once: **the walk is a property of the DOOR, not of the def.** Any
caller that hands `Spells.play_spell` a targets array it built itself has opted out of the protocol,
and a bot is the caller most likely to do that.

**S31 adds five rows — the answer shapes a DRIVER reaches and a seat cannot, plus what closed.**

- 🔴 **`{ targets = {} }` on a unit slot is a CANCELLATION, not a skip.** It is a skip only when the
  slot declares `optional`; otherwise `on_targets` sees `#picked == 0` and calls `abort(nil)`
  (`phases.lua`, the walk's unit branch). So a bot "skipping" a slot this way silently aborts the
  entire cast — no echo spent, no card played, and **nothing printed naming the slot that did it**,
  because a cancellation is deliberately not an engine failure.
- 🔴 **`mode`, `item` and `card_name` slots cannot be skipped at all.** All three route through
  `Phases._prompt_spell_slot_choice`, whose only non-pick branch is `opts.on_cancel` → the walk's
  abort, and which **never consults `slot.optional`**. An optional list slot skips itself only when
  its option list comes back EMPTY (`accept({})` *before* the raise). Once one legal option exists,
  the answer space is exactly "pick one" or "cancel the cast" — there is no third value.
- **`mandatory = true` refuses the decline, and the refusal is bounded.** `_bounded_reraise` re-raises
  the same prompt for up to `MAX_UNRECOGNISED_REPROMPTS` = **3** consecutive rejections of that
  decision type, then prints an amber line and falls through to the ordinary cancel. Two things a bot
  must encode: the loop **terminates** (it is not a hard "must answer"), and the counter is **per
  decision type and consecutive**, so alternating between a decline and a garbage envelope spends one
  shared budget rather than two.
- **A `swift_reaction` answered with a name-less envelope used to livelock** — 24 re-raises with the
  caller's continuation never firing. **Closed**: a nil `chosen_swift` now delivers
  `{ responded = false }` and the window's caller continues. The bare string `"pass"` was a second
  shape of the same class (it threw on a nil `chosen_def`) and is also closed. Neither shape is
  producible by a button; both are producible by a driver, a replay and a bot.
- **Doors 7 and 8 closed in S31**, so the S30 bullet above about `spell_plunder` /
  `rippling_potential` handing a bot the pre-S30 behaviour is **superseded**: both resolvers now walk
  the INNER card's slots. The *general form* in that bullet is untouched — any caller that hands
  `Spells.play_spell` an array it built itself has still opted out of the protocol.
- **Door 9 closed in S32**, so *all nine* doors walk. What replaced it as the gate is the EMITTER:
  eight of the eleven timing windows are still bare two-argument calls and have never opened at a
  table (§8.7.2). A bot must not read "the def has slots" as "the card is reachable" — and as of
  S33 it must also not read "the window opens" as "the card delivers": `SpellsSwift.SUPPRESSED_REACTIONS`
  names the cards that are deliberately never offered.


| Gap | What I do | What a bot needs |
|---|---|---|
| **Physical drags** (bid, staging, terrain, husks) | Call the decision directly with a chosen value | Either a real drop simulation, or an engine-blessed "logical drop" entry point per drag. Today the bypass and the drag can diverge, and nothing checks that they agree. |
| **Terrain** | `request_skip` both players — placing *nothing* | *(S85: built for the bot — BOT3-n..p/r/y, §7.be: it searches legal points with the engine's own validator and carries each piece through `onObjectPickUp` / `onObjectDrop`; a test driver may still skip.)* Real placement: pick pieces, respect the 3" rim rule (`Placement.MIN_TERRAIN_SPACING`) and the four 6" corner keep-outs, handle the confirm dialog. The size ordering **is** now enforced — `Placement.check_size_order` refuses a piece smaller than the largest still unplaced in your own tray, compared on measured area with a 0.30 relative tie band — so a bot gets told "no" rather than silently playing an illegal order. It fails **open** on tray entries with no measured size. |
| **Husks** | `auto_place_husks()` — 4 preset positions | *(S85: built for the bot — BOT3-q/r, §7.be: carried like a hand toward a planned corner, and the deployment corner is chosen by the husk layout.)* Real positions. The engine now checks battlefield bounds (`Placement.validate_husk_placement` → "must be fully on battlefield", rim-aware at `HUSK_BASE_RADIUS` 0.4"), blocks *short* obstacles as well as tall, and enforces husk spacing rim-to-rim (`Placement.husk_min_center_distance()` = 10 + 2×0.4 = **10.8" centre-to-centre**). So the bounds hazard is closed; picking *good* positions is still all on the bot. |
| **Positions** | Hand-picked, then `validate_placement` | Enumerate the legal region. There is no "give me valid placements" API; validation is a predicate, not a generator. |
| **Distance** | Call `Movement.is_within` and take its word | Same — and this is a rule, not a convenience. **"Within N inches" is never a position comparison a bot may compute for itself.** `Movement.is_within` delegates to `Bridge.within_rim`, which subtracts **both** base radii (~1.5" on a default pair at `FALLBACK_BASE_RADIUS_INCHES` 0.75, more on real bases — a measured pool mini is ≈0.885). A bot that compares centre distances refuses legal plays, silently, and always in the "too strict" direction. Use `Movement.is_within` / `is_within_position`, and `Movement.rim_distance_position` when you need the number itself. |
| **Legal action space** | I know what I set up | An enumerator: which units may activate, what each may do, which targets are legal, what is affordable. Scattered across `Bridge.get_deployable_cards`, `Movement.validate_*`, `Combat.validate_*`, `APSkills.DEFINITIONS`. **Nothing composes them.** *(Built since S81/S82: `Bot.legal_actions`, `Bot.castable_spells`, `Bot.SKILL_KINDS` — §7.bc, §7.bd.)* |
| **Hammerhaft's Heritage "may draw"** (`hammerhafts_heritage_draw`, S43) | `State.resolve_decision({ draw = true })` / `{ draw = false }` (btn1 Draw / btn2 Decline); it is LIVE the moment a `play` equip returns — deploy equip, Barter, Call to Arms, Reforge — with the flow's own next prompt QUEUED behind it | One more prompt type to answer, and a real decision: `context.item_name` names the item, `#State.players[pk].deck` is what Draw spends (the engine refuses to raise it on an empty deck, so a bot never has to defend against a deck-out here). A bot that ignores the slot and sends the flow's answer will be re-prompted, not frozen — but the offer is then the thing it answered |
| **Reading the prompt** | Read `State.pending_decision.type` and know what it means | A machine-readable contract per decision type: accepted answer shapes and their meaning. `DECISION_BTN_CHOICES` (`ui.lua`) is the closest thing and is incomplete — `setup_bid` has no entry because it is drag-only, `setup_bid_tiebreak_roll` has none because the physical die *is* the input, and `deploy_order` / `action_first_activator` carry only placeholder literals that `_show_*` rewrites at render time from the live initiative holder. |
| **A refused activation** | Read the reason and move on | `Actions.begin_activation` can return `{ valid = false, seized = true }` — meaning the opponent bought Seize the Initiative in the swift window and **the round's first activation has already been handed away**. That is a reason to re-ask whose turn it is, not to retry the same unit. A retry loop here spins. |
| **Models** | `claim_standee_for_card`, or take from the pool by GUID | Mostly closed (§2): the claim path works, and `take_standee_from_pool` covers Deck-Importer games. Two residual facts a bot must encode — **the claim is asynchronous and may fail**, and a failed claim is a *supported* outcome that leaves a logical-only unit with a synthetic `guid = "guid_<uid>"`. Invisible units are still playable; they just cannot be watched. |
| **Summoning** | Fire it and read the result later | **A summon is a multi-step commit and two of the steps are async.** `Spells._claim_summoned_standee` and `Spells._bind_summoned_card` are fire-and-forget: reading `unit.guid` or `unit.card_guid` on the next line gets the synthetic placeholder and `nil` respectively. Both may never arrive at all. A bot must treat the model and the card as *eventually* bound, and must not gate anything on their arrival. |
| **`unit.card_guid == nil`** | Ignore it — the unit plays fine | It is legal and playable, and it **silently disables three things**: relic claiming, banish, and moving the card to discard on defeat (`Combat.process_defeat`'s `move_card_to_*` calls all return immediately on nil). Before S25 this was the state of *every* summoned unit, so a Fallen unit raised out of the discard could be raised again forever off a card that never left the battlefield. **S27 moved where the nil comes from.** `Bridge.place_unit` now *parks* the card in the owner's deployed row as well as renaming it, so a normally deployed unit has a `card_guid` **and** a card physically in the row; before S27 only summoned units reached the row and every other deployed card stayed wherever it was dragged. What still produces nil is staging with **no card object** — precisely what the ⚠️ `State.resolve_decision({card_name = …})` bypass in §2 does, since `Bridge.stage_unit` reads the GUID off `card_obj` (`bridge.lua:4341-4349`). A bot driving through that bypass manufactures the nil case for itself. |
| **Unbound attachment** (`attachment_guids[i] == ""`) | Not previously representable — attachments were names only | S27 gave every attachment a physical binding: `unit.attachment_guids` is **dense and parallel** to `unit.attachments`, `""` meaning unbound, read through `EffectRegistry.attachment_guid(unit, i)` (which converts `""` back to nil) and written through `EffectRegistry.equip_attachment`'s third argument or `EffectRegistry.bind_attachment_guid(unit_id, index, guid)`. **A bot must never write `unit.attachment_guids[i]` directly**, because a hole does not fail loudly. Measured in the live VM 2026-08-14: `JSON.encode{ [1]="Great Shield", [3]="Iron Blade" }` is `'["Great Shield",null,"Iron Blade"]'` — an **array with a null**, not an object — and after `JSON.decode` `#` reads **1** and `ipairs` visits **1**. The list survives the save looking plausible and silently truncating at the first hole; `endgame.lua` counts relics with `ipairs(unit.attachments)`, so a hole changes **who wins**. `spec/tts_mock.lua` stubs `JSON.encode` to `"{}"`, so no busted spec can catch this — the guarantee has to come from the writers. |
| **Timing model** | Wait a beat and re-read | **Physical moves are smooth; engine state is instant.** The return-on-defeat path uses `setPositionSmooth` (`Bridge.return_standee_to_origin`), so `obj.getPosition()` reads stale for roughly half a second after a kill — observed while driving, not measured precisely; treat the number as an order of magnitude. Rotation, GMNotes and `getObjectFromGUID`-resolvability are synchronous. Engine truth (`State.units[uid].position`) is always current — prefer it, and read the physical object only when the physical object is the question. Note the separate one-frame `obj.call` gap in §4, which is a different mechanism. |
| **Reward signal** | n/a | Not designed. `State.players[pk].mastery` (40 to win) is the obvious terminal; shaping is an open question. |
| **The responder of a reaction** | Construct a trigger whose derivation lands on the seat I want | 🔴 **A bot cannot elect to react.** `check_timing_window` DERIVES the responder from the window type and scans exactly one hand; there is no "hold priority", no stack to respond into, and no way to answer on the other seat's behalf. The bot's whole reactive agency is: be offered a list, and answer or pass. It also cannot see a window it was not offered — including one suppressed because it held no live card. |
| **Reaction prompts on/off** | `onSwiftPromptsToggle(Player[colour])` or `UI_Engine.toggle_swift_prompts(pk)` | S32's `State.players[pk].swift_prompts` is a **per-seat convenience switch, not a game rule**, and a bot seat with it off is silently never asked — the window closes as a decline and the notice goes to a chat nobody is reading. A bot must ensure its own seat is ON (`State.swift_prompts_on(pk)`) before concluding that a card is unreachable. *(S85, BOT3-ctl-9: superseded for a bot seat — the engine ignores the toggle there, and never prints the notice for it; §7.be.)* ⚠️ The HUD button flips the CLICKING seat only, and in hot seat that is whichever colour the single human currently occupies — so reaching the other seat's setting from the UI waits for a hand-off. The engine entry point takes a `player_key` and has no such constraint. |
| **A reaction that would do nothing** | Trust the offered list | `SpellsSwift.is_reaction_live` already filters slot-1 candidates, so an offered card is answerable *at the moment it was offered*. It is not a promise: the walk recomputes when the picker opens, and between the two a Death Throes drain can move the board. A bot must treat an empty picker as a legal outcome, not an engine fault. |
| **Reload** | I never reload mid-game | ⚠️ **Updated — a mid-setup reload no longer strands the game.** S25 fixed the placement case (`Placement.rehydrate_after_reload`) and S27 closed the last two (S27-D2 terrain handlers, S27-D4 the stranded bid card); `game_sequence.md` §4 is the current account. What remains is a *recovery a bot must know how to perform*: the button that resumes a half-finished placement is the HUD's **"Start the Game"**, which does not look like a resume, and the engine expects it to be pressed. |
| **A `position` slot** (S34) | Resolve `{ destination = {x, y, z} }`, or a real `onObjectDrop` of the anchor's standee | The scripted resolve bypasses the DRAG but not the filter: `position_filter` still runs and a refused destination re-prompts (bounded at 3 — the fourth consecutive rejection cancels the cast, and at a reaction closes the window as a decline, so a bot looping the same bad point loses the opportunity, not the game). Two payload doors stay open for a scripted caller only: `Phases._action_spell(responder, "Rush of Salvation", nil)` during an open window walks with **nil trigger_context**, and both Rush filters then fall OPEN (any destination passes; the resolver still no-ops — full-price nothing). And door 9's full-targets shape skips the walk entirely: `rush_absorb` with a **nil destination** absorbs WITHOUT moving — the "finishes nearby" clause is never checked. Neither is reachable from a seat. *S92: the live decision carries `context.check(dest) → ok, reason` (the exact checks the walk runs on that answer), so a driver or bot can judge a point before sending it (§7.bg, G48).* |
| **A `roll` slot** (S34 G) | `Combat._die_override` before the window answer, or settle the seat's tinted d20 | The rolled value is BOTH the positional answer and the engine's `trigger_context.extra_die_value` stash, and **the stash outranks the payload** (§9) — a driver scripting `targets = { 20, "new" }` through door 9's full-targets shape gets its 20 honoured only because no walk ran to stash anything; after a WALKED cast the resolver consumes and CLEARS the stash, so a scripted second cast on the chain re-check gets its own named die, not a stale one. A nil/non-number die answer is a loud cancellation (nothing spent), not a skip. Somber Surrender's distinctness ("ANOTHER ally") is enforced at BOTH the slot and the resolver, so the composed-payload door can no longer same-ally it. |
| **`after_attack_roll`'s scope** (S34 G; *both halves superseded*) | n/a | *S257/S258 (owner ruling 2026-12-16): both seats are asked, the defender's first, then the attacker's (`timing.any_seat` cards: Fortune's Favor, Brewing Fate), and the three attack windows open for every attack: retaliations, free hits, granted and free attacks, skill attacks, card attacks (Trial of Stone, Rebounding Throw, Divine Retribution, each Tempest Scepter path attack). A same-owner attack opens no declared window (both declared cards say "As an opponent declares").* |
| **A FREE `position` slot** (S35 D — `kind = "position"`, `free = true`; Cataclysmic Blast, Dimension Breach, Mind Harvest) | Resolve `{ destination = {x, y, z} }` — the same answer shape as the anchored variant | **The bot answers identically; what differs is that there is nothing to drag.** With no anchor unit the engine spawns a neutral **target marker** at the battlefield centre (`Phases._walk_target_slots`' free fork: clone of `Config.GUIDS.deployment_flag_template`, `BlockSquare` fallback, tinted for the answering seat, unlocked) and the seat drags *that*. Three things a bot must encode: (1) **on the scripted path no marker is spawned at all** — `spawn_marker` returns nil whenever `State._decision_auto_resolver` is set, so a headless or auto-resolved run sees zero spawn calls and must not wait for an object; (2) the physical door in `main.lua` matches the marker **by NAME** (`MALEDICTION_TARGET_MARKER`, duplicate-suffix stripped) and **never by guid** — a TTS clone initially reports the SOURCE object's guid — plus the spell mode, the live decision type, and not-being-a-registered-unit; (3) when `State.hot_seat` is false and a human is seated at the owed colour, `_drop_owner_ok` (main.lua's deliberate mirror of `ui.lua`'s `_prompt_owner_ok`) **ignores a wrong-seat drop** — the marker goes home to the centre, one amber line prints, and the decision survives for the seat that owes it. Nothing refuses; a bot polling for a state change after a wrong-seat drag waits forever. ~~🔴 And the scripted path is NOT bounds-checked~~ **Closed S62 (register B-17, G30):** `dimension_breach` and `mind_harvest` refuse a point whose BASE (headless radius) is not fully on the battlefield on the scripted path too — one amber line, nothing charged, nothing stolen — and their slots carry the same clause as a `position_filter`, so the seat is re-asked. The walk's own clause is still the centre ± 0.5"; the card clause is stricter. |
| **An OPPONENT-routed COMPELLED slot** (S35 D — Mind Harvest's `answered_by = "opponent"` + `mandatory = true` free position) | Answer at the routed seat; there is no Cancel to click | **The first slot in the engine where the seat that must answer is the seat that wants the cast to fail** — and the ruling is that stalling does not work. A decline is an answer: it re-raises, bounded by the shared per-type consecutive cap (`MAX_UNRECOGNISED_REPROMPTS` = 3), and exhausting the cap **FORFEITS to the battlefield centre** (`forfeit_to_default` → `accept({{0, 1, 0}})`) rather than aborting. **The cast is NOT annulled** — the compelled seat loses the *choice of placement*, not the caster the spell, and a loud red line says so. A bot on the compelled side gains nothing by refusing; a bot on the casting side must not treat four refusals as a cancellation. Ruling and reasoning: `deferred_interactions.md`. |
| **The `peek` card source** (S35 B — `{ kind = "card_name", source = "peek", peek_count = N }`; Hunter's Sense, Choice of Brutality, Rewrite Destiny) | Read the options the walk paints, or name a card off `Phases._peek_top` myself | **A source, not a new kind, and it is the CASTER's own deck only.** The walk paints the deduped top N via `Phases._peek_top(pk, N)`; `source_owner = "opponent"` is **refused by name** (an opponent-deck peek is an information leak with no printed card behind it), and a `peek_count` that faults, is not a number, is NaN or is < 1 aborts loudly rather than reading as an empty deck. What a bot must encode is the *resolver* half: since S35 Stage C, `hunters_sense`, `choice_of_brutality` and `rewrite_destiny` **re-peek and validate BEFORE any removal**, so a scripted name that is not in the window is refused with a printed line and the deck is untouched — it is no longer silently mis-filed (the old Rewrite Destiny shape removed two cards and put none back). Note the re-peek is a second read: the walk contract ("no engine work until the last slot") is what keeps the two identical, and `on_cards_peeked` is deliberately **not** fired from walk peeks. |
| **`reveal_hidden`** (S35 B — the hand-browse exemption; Mind Harvest) | n/a — I read the opponent's hand out of `State` whenever I want | **A bot browsing the opponent's hand is PUBLICLY ANNOUNCED, once, and cannot do it quietly.** The hidden-pile refusal in the walk stands for everything else; `reveal_hidden` is the single argued exemption, and it is guarded three ways: HAND-only (a deck slot stays refused even with the flag set), CASTER-answered only, and the announcement (`"<looker> is looking at <shown>'s hand (<card>)"`) prints **before** enumeration, so an empty window still announces. A bot that reads `State.players[opponent].hand` directly instead of going through the slot gets the information with no announcement — an asymmetry the register files under the scripted door, not a licence to use it. |
| **A relic claim from the DISPLAY** (S45, `CA-57`) | `onClaimUnitClick(standee)` then `onRelicDisplayClick(getObjectFromGUID(State.relic_display_guids[name]))`, and read the result one exec later | **Executable and observable for the first time.** Until S45 `State.relic_display_guids` was empty in every game — every relic card's Nickname is `""` and discovery scanned `getName()` — so a display claim equipped the relic, awarded the mastery and returned the husk while the card never moved and **nothing printed**: a bot's world model and the table diverged silently on the first claim of the game, and `claim_relic` returned `true`. Now the bindings exist, `unit.relic_card_guid` is bound, the vacated display index is refilled **at the same index** in both the logical list and the physical slots, and an unbound claim prints an `[Endgame]` beacon instead of passing in silence. Two things a bot must still encode: the attach and the refill are **async** (poll, or hang the read off the next decision), and a render-time `Bridge.discover_relic_display` no longer rewrites `State.relic_display` / `State.relic_deck` — the logical sync is setup-only — so **answering prompts programmatically while cards are still in flight no longer rewrites engine state underneath the bot**, which it did until S45. |
| **Reachability of a move** (S80, CA-15 / G46) | Grid-search `Movement.validate_move` and take `#path >= 3` as a curve | `Movement.find_move_path(uid, dest, opts)` is the API, and `validate_move` is the full check (chord first, else the witness path). Both are **sound, not complete**: a route within 5% of its bound, or through a gap tighter than the 0.5" lattice, may be refused. **Cost:** ≈ 50 ms + 1.5 ms an expansion under MoonSharp, capped at 600 per call (`Movement._last_path_stats`), so a bot sampling the SPD disc must budget it. **The engine picks the route**: Hazard-free first, otherwise the shortest; a bot cannot ask for a different way round. Capped grants: `Movement.grant_move_opts(uid, cap)`. Animation: `Bridge.move_standee_along` walks the legs, and a newer move of the same standee supersedes the walk; engine state is instant, so the standee lags behind it. |

Two structural notes for whoever scopes Stage 3:

- **`State.hot_seat` is not the bot flag.** Since S24 it means *"there is one human at the table"* and
  is recomputed on every load and seat change, so a hand-set value does not stick. The old
  `phase_2h.md` plan said to flip it for bot play; that is now wrong, and the two readings are
  opposites. Bot play needs its own predicate.
- **The harness pins hot-seat mode** for its own scenarios (it drives both seats from one keyboard).
  A bot occupying a real second seat is a different configuration and is not what any current
  in-TTS scenario exercises.

---

**S37 adds four rows, and all four are about ASYNCHRONY the engine's own return values hide.** A
bot that reads deck state immediately after a deck operation will read a lie, and none of these is
visible from the resolver's return value.

- 🔴 **A deck operation is not finished when its call returns.** `takeObject` removes the card
  synchronously; TTS's *physics* merges it back a frame or more later. So immediately after a
  Rewrite Destiny the physical deck is genuinely 1-2 cards SHORT, and
  `Bridge._resolve_deck(pk).getData().ContainedObjects` will say so. Measured live: four arms driven
  in one exec read the deck at 30 → 29 → 28 → 27, and it was back at 30 one exec later with nothing
  wrong. **A bot must not treat a short read as a defect, and must not chain a second deck operation
  on the assumption the first has landed.** One operation, then let a frame pass.
- 🔴 **`performed = true` means ISSUED, not LANDED** — for every one of `move_deck_top_to_bottom`,
  `move_deck_second_to_bottom`, `move_deck_top_two_to_bottom` and `swap_deck_top_two`. The contract is
  deliberately that of `move_deck_top_to_bottom` (bridge.lua), and it is the weaker of the two
  guarantees in this area: `Phases.mirror_deck_takes_to_hand`'s `on_done(success)` genuinely means
  *landed*, because it rides the take's own callback. Same module, near-identical language, different
  promises.
- 🔴 **Rewrite Destiny's `both_bottom` leaves the bottom two cards in an order PHYSICS chose.** The
  printed card fixes no order between them (*"place any number of them on the bottom of your deck"*),
  so the engine reconciles to whatever happened rather than insisting. A bot that predicts the
  post-cast deck order will be right about every card except those two, and only until
  `Phases.settle_deck_reorder` runs ~60 frames later. Read the deck after the settle, not before.
- 🔴 **Rewrite Destiny is a printed no-op below its floor, at full echo cost, and the picker cannot
  warn.** `both_top_swap` / `bottom_first` need 3 cards, `both_bottom` needs 4; the def's `options`
  function has no access to the physical deck, so it paints arrangements that will refuse. A bot
  should check the deck size itself before choosing an arm, because the engine will charge it 2 echo
  to be told no. (Identity arrangements — `both_top`/`top` at any size, `bottom_second`/`both_bottom`
  on two cards, anything on one — are short-circuited and do succeed.)

**S38 adds three rows, and all three are bot-only observables — Stage 3 has a standing claim on
every one.**

- 🔴 **BARTER'S FIVE REFUSAL ARMS ARE SCRIPTED-DOOR-ONLY. A bot is the only caller that reaches them,
  and three of the five say NOTHING.** Measured gate by gate: the picker's slot-1 pile enumeration
  excludes "not in your deck", its `card_filter` excludes "not an item", slot 2's `owned_allies` scan
  excludes both "no such ally" and "that ally is not yours" (one gate, two arms), and its
  `_barter_swap_plan` candidate filter excludes "the bearer cannot take the item". A seat clicking
  through the card always terminates at the bottom of the resolver instead. So `Spells.play_spell`
  with a targets array is the *only* door to those five lines — which is exactly the door a bot uses,
  and the reason each arm now prints its own tagged beacon. **A bot must read the chat beacon to tell
  the three silent refusals apart; there is no return value and no state change that distinguishes
  them.**
- 🔴 **A "SUCCESSFUL" BARTER LEAVES THE TWO DECKS DIVERGENT IN BOTH DIRECTIONS AT EQUAL TOTALS, and
  nothing announces it.** That is CA-41, and S38 measured its exact shape on a live 30-card deck: the
  returned item is in the engine's deck and in **no** deck box, while the tutored item is out of the
  engine's deck and still **in** the box. Counts stay 30/30, so a bot checking
  `Bridge.deck_card_count` sees perfect health. **A bot that models the deck must compare NAMES, not
  counts** — `Bridge.deck_card_names` is the accessor — and must expect the engine's list and the box
  to disagree after any Barter swap until CA-41 lands.
- 🔴 **A REFUSED SHUFFLE IS NOW A REAL OUTCOME, and the card still says "Shuffle your deck".**
  `Phases.shuffle_deck_if_synced` returns `false` and shuffles nothing when the two decks disagree —
  deliberately, because resyncing from a diverged box **deletes** the logical-only card and
  **duplicates** the physical-only one. A bot that assumes deck order was randomised after a refused
  Barter or a no-item Call to Arms will keep stale order knowledge that is, in that one case,
  actually still correct. Cheap to detect: the beacon names the caller and the gap. The inverse also
  holds and is the more dangerous half — **`true` means "issued", not "the box is now readable"**: if
  the box becomes unreadable between the guard's read and `Bridge.shuffle_deck`'s own resync, that
  primitive falls back to an independent logical Fisher-Yates and the guard still reports `true`.

Also bot-relevant, and cheaper to know than to rediscover: **`Echo of Sarstan`'s free cast is now
asynchronous.** It runs inside the physical take's completion callback, so a driver that fires Echo
and reads hand/deck state on the next line sees the reveal but not the cast. Worse for a bot than for
a human: with a real (deferred) take the cast — and any target picker it raises — runs *outside* the
decision drain that started it.

**S39 adds four rows. The first RETIRES the middle S38 row above; the rest are new, and three of the
four are things only a programmatic driver can see.**

- ✅ **RETIRED — "a successful Barter leaves the two decks divergent at equal totals".** CA-41 is
  closed. Both cards move for real now, so after a swap `Bridge.deck_card_names` and
  `State.players[pk].deck` agree **element-wise** once the take's completion has run. The advice to
  compare NAMES rather than counts stands on its own merits and is still the right habit; the
  divergence it was written for no longer exists. Measured live on a real 30-card deck: 23 vs 23,
  element-wise identical, terminal shuffle performed.
- 🔴 **THE SWAP'S RESULT IS NOT VISIBLE ON THE LINE AFTER THE CAST, AND THE INTERMEDIATE STATE LOOKS
  LIKE A BUG.** `Spells.play_spell` returns while the physical take is still in flight: TTS fires
  `takeObject`'s `callback_function` on a LATER FRAME, and the terminal shuffle — with its
  element-wise resync — runs from inside it. Measured in the same live probe: **immediately** after
  the cast the two decks compared `elementwise = false` and `shuffled = false`; one exec later, both
  `true`. A bot that asserts deck agreement synchronously after a Barter will read a divergence that
  is about to resolve itself. **Poll, or hang the assertion off the next decision.**
- 🔴 **AN UNBOUND ITEM MAKES BARTER REFUSE THE SWAP OUTRIGHT, and the refusal is a full no-op that
  still costs the cast.** An attachment put on a unit by a **two-arg** `EffectRegistry.equip_attachment`
  has no `attachment_guids` entry, so there is no card to return to the box; Barter restores the
  bearer and prints *"could not be returned to your deck -- the swap is off"* rather than
  half-mirroring. A bot planning a Barter should check
  `EffectRegistry.attachment_guid(unit, i) ~= nil` on the intended bearer **first** — the engine
  offers no other signal, and the picker does not filter on it.
- 🔴 **THE TUTORED CARD IS THE ONE JUST RETURNED, whenever the two share a name.**
  `Bridge.move_attachment_card_to_deck` inserts at the **TOP** of the box (that is
  `_reinsert_taken_card_into_deck`'s live-verified `putObject` behaviour), and
  `take_deck_card_to_attachment_slot` matches the **first** row by name — so swapping a Great Shield
  for another Great Shield hands the bearer back the very card it gave up, with a *different* copy
  left in the box. Measured live. Harmless by construction (identical names are interchangeable, and
  both decks still agree), but a bot that tracks card **identity** rather than card **name** will see
  a swap that moved nothing, and a bot asserting "the bound GUID changed" will be wrong.

🔴 **RETRACTED in S40 — the paragraph that stood here blamed the dock geometry (audit CA-45, the dock entry) for an
attachment card "sliding back to the row". It was the DRIVER.** A scripted deploy hands
`Bridge.place_unit` a card that never left the hand bar, and the park did not lift it first, so the
card stayed **inside the hand zone** at (x, 3.70, −28), locked — the "|z| = 28 row" S39 measured IS
the hand zone (player1's spans x ±7.5, y 1.5–8.5, z −31..−25). The dock 2.5″ behind such a card is
inside the zone too, and the hand laid the attachment out as a hand card. With the unit card genuinely
in the deployed row, an instant `setPosition` to `_compute_attachment_target` rests **exactly** on
target (dz = 0.00, `resting = true`). `place_unit` lifts hand-owned cards first since S40, so the
scripted path now parks like a drag does. **The lesson is §4.0's, not §7's: reachability before
capture — three careful measurements of a state no player can reach.**

**S40 adds five rows.** CA-46 is closed — every "draw a card" EFFECT now moves the real card — and
the closing changed one primitive's shape, which a bot reading the table must know about.

- 🔴 **DRAWS ARE BY NAME NOW, NOT BY POSITION.** `Bridge.draw_card` pops the engine's `deck[1]` and
  takes the box's first row *of that name* by GUID. Inside a resolver's window the two orders may
  legitimately differ (Barter after `_remove_from_deck`, Call to Arms after its reveal loop, the
  swap branch after its top-vs-bottom return) and the take still deals the card the engine recorded.
  A bot that models the box as "the engine's list in order" is wrong inside those windows and right
  again after the terminal shuffle's resync. When the box holds NO card of that name — only possible
  after someone else diverged the decks — the top card is dealt and an amber `[Bridge]` line names
  the divergence. Measured: twenty consecutive by-name draws on a real deck, zero beacons.
- 🔴 **A DRAW EFFECT'S PHYSICAL CARD LANDS A FRAME LATER, like every take.** `Phases.draw_card`
  returns the card name synchronously and the hand zone gains the object on `takeObject`'s
  callback. A bot counting hand-zone objects on the same line as a Chaotic Bargain will be short by
  the number of draws. Same shape as S39's Barter row; same remedy (poll, or hang the assertion off
  the next decision).
- 🔴 **A SCRIPTED CAST LEAVES THE SPELL'S PHYSICAL CARD IN THE HAND BAR.** `UI_Decision.resolve({
  action = "spell", ... })` skips `onObjectDrop`, so `Bridge.capture_spell_drop` never captured a
  card object and the discard move has nothing to move. Measured every time this session: after each
  cast the physical hand read one card MORE than the engine's hand, and the extra card was the spell.
  The engine's hand is right; the table is one card behind. A bot that spawns its own card (or plays
  from a real hand) must move the spent card itself, or stop reconciling hand-zone counts against
  `State.players[pk].hand` — those two disagree by exactly the number of scripted casts.
- 🔴 **A SCRIPTED DEPLOY OR EQUIP FROM THE HAND NOW PARKS THE CARD WHERE A DRAG WOULD.** Before S40
  both stayed in the hand bar, locked (the retraction above): the unit card on `place_unit`, and the
  attachment card on `Bridge.move_card_to_attachment_slot` — measured *after* the unit-card fix, the
  scripted deploy-equip's Great Shield still rested at (4.38, 4.10, −28) inside the zone while its
  dock was (−14, 0.91, −22). Both now read the seat's hand ZONE object list and lift a hand-owned
  card instantly before the smooth move (`_card_is_in_seat_hand`). Measured for the bot case: with
  the human seated Blue and a card in Red's zone, `Player["Red"].getHandObjects()` answers 1 too,
  so an unseated colour is not blind — the zone read is chosen for independence from seating and
  from the `Player` userdata, not out of necessity. A drag is unaffected. A bot reading "where is
  my unit's card / my item's card" gets the row and the dock for the first time.
- 🔴 **THE LAST CARD OF A DECK IS A `Card`, NOT A `Deck`, AND ONLY THE DRAW KNOWS IT.** TTS collapses
  a one-card Deck into a bare Card with a NEW GUID; `Bridge._resolve_deck` answers nil from then on.
  `Bridge.draw_card` scans the deck home for that Card (name-checked) and moves it — measured: the
  lone card left the home for the hand zone with no beacon. **Every other deck primitive still
  answers "no deck object"**: `Bridge.take_deck_card_to_hand` (Convoke, Echo, Call to Arms' hand
  branch), `Bridge.deck_card_names`, `Phases.shuffle_deck_if_synced`'s comparison. A bot tutoring
  from a one-card deck gets the headless arm — logical move, nothing on the table — and should
  expect that until the audit's follow-up to CA-46 lands. **→ CLOSED in S41 for every by-name take**
  (the core and both mirror wrappers; `deck_card_names` / `shuffle_deck_if_synced` still read a lone
  Card as headless — see §4.0.y).

**S41 adds four rows.** CA-47 and CA-49 are closed — Choice of Brutality and the four legacy deck
exits move the real card — and the last card is reachable for every by-name take.

- 🔴 **EVERY MIRRORED CARD LANDS A FRAME LATER, AND SOME PROMPTS NOW DO TOO.** Choice of Brutality,
  Molech's Augury's spell branch and Chaotic Impulse's play branch complete inside `takeObject`'s
  callback. Chaotic Impulse's TARGET PROMPT is therefore raised one frame after the Play answer
  (measured: `pending_decision` nil on the line after `onDecisionBtn1`, `action_select_spell_target`
  on the next poll). A bot that answers Play and reads the next prompt on the same line sees nothing;
  poll, or hang the read off the next decision. Every take has a 5 s per-take backstop, so a chain
  that never comes back still completes — with a beacon, and with the card repaired to the top.
- 🔴 **THE NO-SHUFFLE MIRROR KEEPS ORDER, AND ITS REPAIR IS TO THE TOP.** `Phases.mirror_deck_takes_no_
  shuffle` takes in peek order and never shuffles; a failed take's card goes back on **top** in its
  original relative order, and `on_card_discarded` fires only for a discard that physically happened.
  A bot may read `deck[1]` immediately after any of the five sites and trust it. The older
  `mirror_deck_takes_to_hand` still ends in a shuffle (Convoke, Echo, Hunter's Sense, Call to Arms).
- **`Bridge.pile_card_names(pk, "discard" | "banish")` reads the physical piles** — a loose Card or a
  merged Deck within 1.4 per axis of the pile position, unordered. It is what the live probes read
  and what a bot reconciling `State.players[pk].discard` against the table should read; the two
  disagree by exactly the number of scripted casts (S40's row above) and defeated test units.
- 🔴 **A BOT'S FREE CAST MUST ARM THE CAPTURE ITSELF, AND MUST NOT CLOBBER AN OUTER ONE.** A cast
  that did not come from `onObjectDrop` has no `_pending_spell_drop`; Chaotic Impulse arms
  `Bridge.capture_spell_drop(guid, pk, name)` with its take's GUID so the resolution files the card,
  and snapshots/restores the slot because an outer dragged cast may own it. A bot spawning its own
  card and calling `Spells.play_spell` needs the same two moves or its card stays where it spawned.

### 7.w — Undo is a misclick affordance, and every composed answer is checked (S50)

| The driver does | A bot would need |
|---|---|
| presses "Undo Last" after a move and reads the standee back (S50) | to know that **undo is not a rewind primitive**. Since S50 (R-S50-1, CA-10) it exists only while the live state differs from the move's snapshot by that move's own footprint; anything else — a spell, a swift, a skill, an attack, a free hit, a hazard tick, a reaction prompt — withdraws it. A 1-ply lookahead that executes a candidate and rewinds is therefore impossible through this door; it needs a dry-run model (a `State.serialize()` copy evaluated off-line, never `pop_undo`). **S88–S89 (M4):** Hard uses such a model without any copy — `Bot.attack_profile` reads `{preview = true}` stats and classifies the d20 faces; nothing is executed (§7.bf). `UI_Decision.resolve("undo")` on a dirty snapshot answers `{ valid=false, reason="Only a move can be undone…", path="<first foreign path>" }` — key on `valid`, read `path` only for diagnostics |
| answers a granted prompt with whatever shape it likes (S50) | the exact vocabulary: `action_granted_ap_choose` takes `"end_granted"`, `{ target_id, attack_type = "melee"|"ranged" }` (a PAINTED pair), `{ destination = {x,y,z} }` (finite), or `{ action = "skill", skill_name }` where `APSkills.grant_refusal(def, budget)` says nil AND the ally owns the skill (register D-19). Every other answer is PRINTED (`[decision] action_granted_ap_choose: … — re-prompting`), counted on one streak of `MAX_UNRECOGNISED_REPROMPTS` (3), and at the bound the grant CLOSES (`entry.closed`, the door refuses it). A misdropped drag never counts; a run of EXACT-identical refused destinations does; a sender that perturbs an invalid destination every time is re-prompted forever by design. `Actions.execute_granted_ap_action` refuses before the debit: unsupported sub-action (shift), unknown `attack_type`, unowned/refused skill, targets outside the picker's own list, a non-finite destination, a closed grant — all `valid=false` with the grant untouched |
| composes targets on the action prompt (`{ action="skill", skill_name, targets }`) | NOT to: since S50 the choose prompt forwards no targets; a skill or spell always opens its own picker, and the picker refuses an id outside `context.valid_targets`, a wrong count (`min_targets`/`max_targets`) or a repeat when `distinct` (`not a valid target` / `wrong number of targets` / `repeats a target`), bounded; the normal picker's give-up joins the choose prompt's streak. Spirit Master is two clicks (proxy then enemy, either order) through the same accumulator |
| answers `relic_claim`, a bid, or `deployment_zone_choice` with a composed table | the real shapes: `relic_claim` → `{ unit_id, husk_id, source = { type="display", relic_name } | { type="deck" } }` from the prompt's OWN `claimable` list, or `{ pass=true }` / `"pass"` / nil (a number no longer throws; a bad claim re-prompts, bounded, then passes); bids → a card name IN THAT SEAT'S HAND or `"pass"` / `"forfeit"` where legal (an unheld name re-prompts; `setup_bid` and `deployment_zone_choice` are compulsory and re-prompt without a bound); a seeker card dropped in the bid zone is refused and sent home |
| reads refusal text | to key on `valid == false` and the prompt that is up, never on reason substrings: the Actions door reports a budget miss as `sub-action cost exceeds AP budget`, the prompt as `over budget`; at budget 1 a 2-AP picker skill reads `needs a picker` at the door and `over budget` on the answer |

### 7.y — Initiative is state, a refresh is an offer, a dock is a frame late (S51)

- **A bot reads `State.initiative` and `State.initiative_assigned`, never the token.** The token
  and the HUD `[INIT]` marker are projections of the one writer (`Bidding.set_initiative`, contract
  G13); before the setup bid resolves `initiative_assigned` is false and the seeded `"player1"` is
  not a holder. `on_initiative_changed` is the event to subscribe to, and a forced setup-bid event
  may carry `old_holder == new_holder`.
- **After an un-exhaust, re-query `Actions.can_activate` when the current activation ends.** The
  `_done` flags are derived from live state each call (CA-33), so "not this player's turn" after an
  Endless Rage means "wait one activation", exactly as in ordinary alternation; a bot that counts
  remaining activations over `State.units` now agrees with `get_next_activating_player`.
- **A summoned unit's card binds on a later frame when its source is a merged Deck** (contract
  G14): `unit.card_guid` is nil in the same tick as the cast, and any physical act anchored on the
  card (a relic dock) lands only once `on_card_bound` fires. The ENGINE state (attachments,
  `State.units`) is final immediately — a bot's world model never needs to wait, but a bot that
  watches the table must.
- **The opening seven come from a shuffled deck** (contract G15) — a self-play loop on imported decks
  no longer sees the decklist order every game; a refusal line means that seat is unshuffled.

### 7.z — Retaliation is a choice, and the retaliator list is rules-true (S52)

- **The per-retaliator accept/decline is the `retaliation_offer` decision, not a field on the
  list.** `Engagement.check_retaliation(uid, action)` still returns `{retaliators, has_retaliators}`
  with no per-entry choice; the engine asks the retaliator's seat one `retaliation_offer` at a time,
  in list order, and a bot answers each (`{retaliate=false}` or a bare `false` to forfeit; anything
  else swings — contract G16). A planner that enumerates "decline the free hit" enumerates over the
  offers it will be asked, and it can read the list first to know how many are coming.
- **The list is now what the engine executes.** `get_retaliators` filters through
  `validate_melee_attack` (G17), so a bot pricing a withdrawal from a Ranged Only or null-stat unit
  with that predicate gets the same answer the executor gives — CA-27's query/execute divergence is
  gone. `check_retaliation(uid, "charge")` and `(uid, "skill")` are real triggers now (CA-13/24/25).
- **Charge legality includes melee eligibility** (`Movement.validate_charge` refuses `cannot charge:
  …` before any AP is spent), so a bot's charge enumerator should call it rather than checking SPD
  and range itself.
- **A charge's expected value changed in the bot's favour of accuracy:** retaliation resolves BEFORE
  the move, the charger can die en route (activation ends, seat hands off), and a Knockback free hit
  interrupts the charge with the AP spent (R-S52-1). Forward simulation and `check_retaliation`
  agree again.
- **Delta a bot still carries:** nothing tells it the *opponent's* likely answer to the offer; a
  bot modelling the opponent must assume "swing" (the rules' default) unless the kill would splash
  the retaliator (Death Throes), the one case where forfeit is strictly right.

### 7.aa — Two kinds of "cannot shoot", mastery that moves outside defeats, and a bonus read (S53)

- **A refusal now tells a bot WHY, and the two reasons differ in kind.** `Combat.ranged_eligibility
  (uid)` → `"unit has no ranged stats"` means NEVER (a printed-null RNG/ACC/POW; no item, skill or
  spell can change it — do not search for a buff) vs `"no ranged capability"` means NOT NOW (rng ≤ 0
  today; Hunter's Bow's Range 3 would open it). `melee_eligibility` is the twin. A planner that
  reads `unit.stats.rng` sees 0 in both cases; it must read `Combat.printed_stat_is_null` /
  `has_ranged_stats` (G18).
- **Mastery moves outside defeats.** Every `destroy`-reason item event pays the item's owner's
  opponent `echo_cost` (Shatter, Caldera's Fist, your OWN item) — so a bot valuing a Shatter adds
  +cost to its mastery, and a bot spending Caldera's Fist subtracts it. `defeat` and `banish`
  (Deadly Bargain's un-received kit) move nothing (G19). Everlasting Heart's return pays unit +
  kit (G21). Mastery is still only CHECKED at end phase.
- **A bot forecasting an attack reads `bonus_damage`, not the pows.** `Combat.preview_attack` is
  the entry point (it reports the bonus and leaves Rites' latch up); `result.bonus_damage` is the
  channel; crit_graze = 1 + bonus. POW modifiers live on `pow_mod` (once on a crit). A Spirit
  Master proxy swing uses the MASTER's `pow_mod`/`bonus_damage` (G20).
- **The picker validates range; `APSkills.use_skill` does not re-check it** (pre-existing, found
  S53). A bot calling `use_skill` directly bypasses every skill's range limit, including Heal's
  new null-RNG refusal — drive through the picker's `is_valid_target`, or validate yourself.
- **Delta register additions:** (a) the test driver seeds a unit's HP / readiness
  (`exhausted=false`) to reach a state; a bot reaches it by play. (b) The driver equips a relic by
  `equip_attachment(...,{reason="transfer"})`; a bot claims it off a husk at end phase, which also
  frees the husk the Heart later needs. (c) The driver un-collapses nothing: chat lines were read
  by wrapping `_G.printToAll`; a bot reads `State` and the event bus, never chat.

### 7.ab — Redirects are enumerated by geometry, and a pushed shooter's forecast does not change (S54)

- **`Combat.validate_attack_geometry(attacker, target, "melee"|"ranged", opts)` is the bot's
  "could A hit X from here" primitive** (G22): range (Reach / effective RNG), LoE or LoS with
  Pinpoint, Obscuring with Veilpiercer; no ownership clause; refuses an unknown `attack_type`, a
  missing unit and a self-target with a reason string. `validate_ranged_attack` /
  `validate_melee_attack` are that plus the enemy and eligibility clauses. To enumerate Shifting
  Winds' legal redirects, run the card's own `candidate_filter` with the real trigger context — it
  is the 6" ring from the ORIGINAL target plus geometry for the attacker, any owner — and never
  guess from the ring alone.
- **A scripted swift answer that names an illegal target is refused SILENTLY, after the echo.**
  `State.resolve_decision({ card_name = "Shifting Winds", targets = { uid } })` skips the walk
  (`spells_swift.lua` door 9's `choice.targets` slice); the resolver's restated clause then drops
  `new_target_id`, the 2 echo stay spent, the card is discarded, the attack proceeds on the original
  target and nothing is printed. That is the resolver-side convention for every restated clause
  (Rush's `absorber_id == defender_id`, Trample's bounds) — S54 widened the set for this card. A
  bot must run the filter itself before composing the answer, or answer through the walk.
- **R-S54-1 means a bot's attack forecast is final at declaration.** A ranged-while-engaged shot is
  validated once; a free hit's Knockback that pushes the shooter out of range or LoS does NOT cancel
  it (rules-literal §17 step 5). A bot deciding whether to shoot while engaged weighs the free hit's
  damage, not a lost action. Contrast the charge: a pushed charger's charge IS interrupted (R-S52-1).
- **Rush's absorber was a full retarget until S55** (absorber's DEF, absorber's reactions). Ruled
  in S55 (R-S55-1, G23): the absorber takes the DAMAGE only — see §7.ac.
- **Delta register additions:** (a) the driver reset `State.current_activation.ranged_attacks = 0`
  to let a Reload unit shoot twice in one activation; a bot gets one shot per activation. (b) The
  driver bound standees after a headless deploy with `Bridge.claim_standee_for_card` (callback
  `(success, guid, detail)` — fires synchronously, and the function's own return is a MoonSharp
  void, so never `tostring()` it); a bot's deploy binds through `deploy_place` with a real
  `standee_obj`. (c) The driver seeded Shifting Winds into the logical hand by name; a bot draws it.

### 7.ac — Rush of Salvation is a damage reassignment, not a retarget (S55)

- **A bot forecasting an attack into a Rush applies the ROLL to the defender and the DAMAGE to the
  absorber** (G23): `Combat.preview_attack(attacker, defender, kind, die)` is the right forecast —
  the defender's DEF, the defender's Counterattack / Riposte, Knockback on the defender — and then
  `absorb = min(damage, absorber.health)` lands on the absorber through its OWN Resistance /
  Shielded, `damage − absorb` on the defender through the defender's. Neither portion can be
  Protection- or Vexillum-absorbed again. Devastate / Rend extra damage follows the base damage onto
  the absorber (R-S55-1d, owner to confirm). Rend's "second hit against the same enemy" counter still
  counts the DEFENDER.
- **A kill of the absorber is a kill by this attack** (`killer_id` = attacker; mastery; Cleave / Hit
  and Run read `defeated`), but Pull reads `defender_defeated` and Cleave's "nearby" reads
  `defeated_nearby` — a bot weighing a Rush response should know the absorber's death still hands
  the attacker those triggers only when the body fell within 1".
- **The context keys a driver / bot reads after `attack_declared`:** `damage_absorber_id` +
  `absorb_for_id` (Rush), `new_target_id` (Shifting Winds only). The window's chain re-check lets the
  SAME seat play both in one window: Winds then Rush absorbs for the NEW target (the card reads
  `new_target_id or target_id`); Rush then Winds drops the absorb with one chat line (R-S55-1c) — a
  bot that wants both should play Winds first.
- **Delta register additions:** (a) the driver seeded the absorber's DEF to 16 so the roll line
  would show which unit was rolled against — a bot reads `result.def` against the defender's
  `effective_stat("def")`; (b) the driver reset `ranged_attacks` / AP for the second shot (Reload
  is real) and set the absorber's HP by hand — a bot gets one shot and the HP the game gives it;
  (c) the driver installed a `printToAll` wrapper to capture chat and doubled its own lines by
  wrapping twice across execs — a bot reads `on_attack_resolved` / `on_unit_defeated`, not chat.

### 7.ad — An attachment the engine cannot honour is refused, and `has_skill` is honest for what an item grants (S56, G24)

- **The legality query for an item is `EffectRegistry.attachment_implementation(card)`** →
  `{ dead, missing, granted }`, and `Phases._get_equip_targets(pk, item)` → `{}, reason` for a dead
  one. A bot that enumerates deploy-phase equips, Reforge items or Barter picks asks it FIRST; a dead
  card is not a legal play anywhere (deploy drop and Reforge refuse pre-charge; Barter's picker never
  offers it; Call to Arms puts it in the hand). `EffectRegistry.UNIMPLEMENTED_SKILLS` /
  `BUILTIN_SKILLS` / `is_skill_implemented(name)` answer the per-skill question — whether a printed
  name DOES anything — which `has_skill` cannot.
- **`has_skill(u, name)` is now honest for every ATTACHMENT-granted skill** (a partial card grants only
  what works -- since S76 every attachment is live, Expiatrine Scourge included) but NOT for a unit's own printed dead
  skills (none since S77 — every printed skill has code). A bot forecasting with a
  printed name still cross-checks `is_skill_implemented`.
- **Reforge on the scripted door refuses AFTER the engagement free hits** (`provokes_retaliation`):
  the AP comes back, the discard is untouched, but the free hits have landed. `attachment_implementation`
  before `use_skill`, never after.
- **Barter's scripted resolver refuses post-charge** (the spell's 1 echo is spent, one `[Barter]` line,
  the item stays in the deck, the deck is shuffled) — its picker is the only pre-charge point, and a bot
  naming a dead item has walked past it.
- **Delta register additions:** (a) the driver seeded the two cards with `DebugSpawn.give` — a bot
  draws what the deck gives it and finds dead cards in its hand by `attachment_implementation`; (b) the
  driver found the physical cards by CardID because their Nicknames are empty — a bot never touches the
  physical card at this door (`_deploy_equip_drop` accepts `card_obj = nil`); (c) the driver read the
  refusal from a `printToAll` wrapper — a bot reads the prompt re-raised unchanged (`deploy_equip_select`
  again, `#State._decision_queue == 0`) and the unchanged echo, not chat.

### 7.ae — Arcane Mirroring is a reaction whose ANSWER is a second prompt on the caster's own seat (S57, G25)

- **The trigger is any of three windows the bot's opponent opens**: `action_resolved` with
  `action_type = "attack"` (+ `attack_type`), `"move"`, or `"skill"` (+ `skill_name`, `level`), always
  with `ap_cost == 1` — a free attack / move (0) or a charge (2) never opens it. A bot deciding whether
  to answer reads the trigger, then asks `Spells.mirror_candidate_ok(ally_id, ctx)` per ally — the
  exact predicate the picker paints by and the resolver re-checks at resolution.
- **Answering is a chain of THREE prompts, all on the caster's seat:** `swift_reaction` →
  `{ card_name = "Arcane Mirroring" }`; `action_select_spell_target` ("Which ally repeats that
  action?") → `{ target_id = <ally> }` (echo is charged HERE, after the ally pick); then the mirror's own
  prompt — `action_granted_attack_target` (`{ target_id, attack_type }` from the painted list, which
  holds only the mirrored type; then a `die_roll` on the caster's seat, reason `arcane_mirroring`),
  `action_granted_move` (`{ destination }`; the ally's SPD clamp, leaving-engagement free hits and
  Overwatch apply), or `action_granted_ap_skill_target` (`{ target_id }` / `{ targets }` for the lent
  skill). "decline" / "cancel" on the mirror prompt ends the swift with the echo spent.
- **A lent skill needs no `has_skill`**: the entry carries `lent_skill = { name, level }` and the two
  gates (`execute_granted_ap_action`, `use_skill_from_grant`) honour it for that name. A bot forecasting
  the mirror uses the ENEMY's level, not the ally's. The lendable set is the ten 1-AP skills minus
  Curse / Pray / Battle Cry / Spell Focus (`APSkills.grant_refusal`); on those triggers the card is
  simply not offered.
- **The chain re-check offers a SECOND copy against the same trigger** (`swift_reaction` again after
  the first mirror completes) — a bot holding two must decide twice; `State.resolve_decision(nil)`
  passes.
- **Delta register additions:** (a) the driver found TTS in the BACKGROUND throttles Lua past the
  bridge's 5 s implicit health-check timeout — every exec needed a foreground raise first (§4.0.ao); a
  bot inside the VM has no such problem; (b) the driver seeded the attack cluster with `Bridge.move_unit`
  and the Beast's HP — a bot reaches adjacency by moving and heals what is actually hurt; (c) the driver
  answered the mirror's prompts with composed tables — a seat answers by clicking painted Target
  buttons / dragging the ally, and those physical doors do NOT check the clicker's seat (G25 residual 6);
  (d) the driver read the lent level off `trigger_context.level` — a bot reads the same field.

### 7.af — Reinforcement legality is ONE callable predicate, and Answer the Call's point has two clauses (S58, G26)

- **`Movement.validate_reinforcement(position, owner, placed_radius)` is the legality query a bot can
  call** for a round-2+ deploy point — the exact function the deploy door runs (the bridge file-local
  only reads the standee's radius and delegates). Rim-to-rim; it returns `closest_uid` / `closest_rim`
  on a RIM refusal, so a bot that wants a legal point moves toward that anchor by `closest_rim - 1`
  *(S61: a point whose base is off the battlefield is refused FIRST, with neither field — §7.ai)*. Until
  S58 the callable function measured centres and the door's rule was unreachable from a script.
- **Answer the Call's point is judged by `Spells._answer_the_call_point_ok(ally_id, dest)`** — the same
  helper both doors run, so a bot can pre-check a destination before answering
  `action_select_spell_slot_position` with `{ destination = {x, y, z} }`: (1) rim-to-rim ≤ 1" of the
  ENGAGED ally (`Movement.is_within_position`, both bases off); (2) no overlap with any unit or husk
  (`Bridge.worst_overlap(dest, radius, nil)`). The legal band on the live table is an annulus about 1"
  wide around the ally, starting where the two bases touch.
- **Delta register additions:** (a) the driver answered the position slot with a composed
  `{ destination }` — a seat DRAGS the ally's standee and the drop door reads the drop point; the
  anchored slot draws NO ring, so a human finds the annulus by the refusal line and a bot by the helper;
  (b) the driver's units were headless (no standee → every radius 0.75"), so the estimate for the
  summoned unit's base was 0.75" while the claimed standee read 1.309" — a bot in a real game has real
  standees on both sides and the estimate is the ally's measured base; (c) the driver seeded engagement
  with `Bridge.move_unit` (corners are 30" apart; no first-activation move reaches) — a bot earns it.

### 7.ag — Base size is ONE callable read, and a charge's landing is ONE callable predicate (S59, G27)

- **`Movement.base_radius_of(unit_id_or_entity)` is the one number a bot should use for a base** —
  the standee's measured radius through Bridge's cache (1.531" on every model claimed this session),
  the same number every geometric predicate in the engine now reads (terrain skills included). A bot
  that assumes 0.75" or 0.4" will be wrong about engagement, terrain and landings by up to 1.1".
- **A charge's legality is TWO calls:** `Movement.validate_charge(uid, target)` (eligibility, 2×SPD rim
  range, LoS, not engaged) and `Movement.validate_charge_destination(uid, target, dest)` (the straight
  line to the landing, and the base-vs-region overlap at it). The executor runs exactly these — after
  `Bridge.clamp_to_no_overlap` has nudged `dest` — so a point both accept lands. `can_charge_any` is
  the composed "is any charge possible" for Frenzied.
- **Delta register additions:** (a) the executor NUDGES before it judges (a drop overlapping the
  target by ≤ 0.5" is pushed away first); a bot answering `{ action = "charge", destination }` should
  pre-nudge the same way or expect the landing it gets to differ from the one it sent by up to 0.5";
  (b) terrain is now "on" by the real rim — a bot's own board model must use the card FOOTPRINT polygon
  (§4.0.aq), not the tile bounds, or its "on terrain" answers will disagree with the engine's near every
  edge; (c) regions are still tested against the centre line on the way (CA-16) and the base only at
  the destination — the two sides of a charge path answer different questions, and the bot's path
  planner must not assume a clear centre line means a clear base; (d) the driver seeded probe positions
  with `Bridge.move_unit` and cleared one Hazardous dedup slot by hand — a bot earns both.
  *(S60: (c) is superseded — regions are tested against the swept base on the way too, §7.ah.)*

### 7.ah — Flying, the charge target and the band are all inside the two charge calls (S60, G28)

- **A flyer's legality is the same two calls, and nothing else changes for the bot:** `validate_charge`
  still wants LoS; `validate_charge_destination` skips the path sweep for a flyer but keeps the region
  check at the landing, the target clause and (new) a model-at-landing check. A bot that enumerates
  landings for a flyer should expect "over anything, onto nothing".
- **The target clause is for every charger:** the closest approach of the target's centre to the
  origin→landing segment must be ≥ `r_c + r_t − 0.5"`. A landing beside the target at base contact passes;
  a landing through or past it reads *"cannot end a charge through or behind the target"*. A bot that
  plans a far-side landing must route around (two actions), the engine will not.
- **The band means a straight capsule, not a path:** `validate_move` refuses a destination whose straight
  capsule clips a block corner even where a curved route exists (§6.2 allows curves; the engine does not
  plan them). *Superseded S80 (G46, §7.bb): the engine now plans them — the capsule judges each segment of
  the witness path `Movement.find_move_path` returns.* A bot's reachability map must use the capsule test (or `Terrain.band_blocked_by_region`
  directly) — a clear centre line is no longer a clear move, and a terrain refusal now names the card.
- **Delta register additions:** (a) Flying was SEEDED (`EffectRegistry.grant_skill`) — a bot gets it from
  the card or an attachment; (b) `relentless_surge` sits between unit selection and the action menu for
  a Thundersteps seat; the bot's action payload must be sent AFTER that prompt resolves, not into it;
  (c) the band's "origin base already clipping a region" exemption is a leniency the bot can rely on
  only to LEAVE a region, never to cross one; (d) a bot that wants the corridor case must read the
  standee radius first — this session no model was wider than the gap.

### 7.ai — The edge is strict in every predicate and lenient at the doors; a shift's endpoint is judged (S61, G29)

- **`Movement.base_in_bounds(pos, radius)` is the one edge test a bot needs** — the base fully inside
  `Config.BATTLEFIELD_BOUNDS`, so a legal destination has its centre at most `15 − radius` on each axis
  (13.819 for the 1.181" Thundersteps standee, 14.409 for a 0.591" one). It is a clause of
  `validate_move` (flyers too), `validate_shift`, `validate_charge_destination` (clause 0),
  `validate_reinforcement` (before the anchor scan — that refusal has NO `closest_uid`), Trample Through
  and `Spells._answer_the_call_point_ok`. Reasons: *"destination off the battlefield"*, *"standee base not
  fully on the battlefield"*.
- **The doors pull ≤ 0.5" in; the predicates do not.** `Movement.clamp_base_to_bounds(pos, radius, 0.5)`
  is what `_apply_move_clamps`, `_action_shift`, `_action_charge_execute` and the round-2+ UI place-confirm
  run before the overlap nudge. A composed `{ action = "move", destination }` answer gets the pull (it goes
  through `_apply_move_clamps`); a composed reinforcement `State.resolve_decision({ staged_idx, position })`
  does NOT (no clamp on that path) and its placed radius is the 0.75" fallback when `standee_obj` is nil —
  measured both ways this session. A bot should aim at `edge − radius` and not count on the pull.
- **A charge's final point is re-judged for reach and 2×SPD** after the pull and the nudge, before AP:
  a wider charger pulled in beside a narrower target can end out of melee reach (*"the landing is out of
  melee reach of …"*) and a charger whose origin overhangs the edge can exceed 2×SPD after the pull. A
  bot's landing enumerator must apply the pull and the nudge, THEN test reach — or aim inside the edge.
- **`validate_shift` judges its endpoint against models and husks now** (`position_blocked_by_model`),
  the line stays unit-blind (S-8). Trample Through's filter answers the same way, so a bot can pre-check a
  trample destination with `validate_shift(ally, dest)` minus the line clause.
- **Delta register additions:** (a) the driver reached round 2 by ending every activation, passing the
  `initiative_bid_challenger` and placing a seeker as the reinforcement — a bot earns round 2; (b) the
  driver's L3 point was chosen beside an UNENGAGED anchor after the first attempt picked an engaged one
  (the Crossbowman at base contact with its charge target) and the refusal named a 15" anchor instead —
  a bot reads `closest_uid` only on a rim refusal; (c) the driver answered `relentless_surge` with
  `State.resolve_decision("decline")` — a bot on a Thundersteps seat must answer that prompt before its
  action payload (§4.0.as); (d) the charge-reach re-check, Trample's endpoint and Answer the Call's bounds
  were pinned by specs, not driven live.

### 7.aj — A push ends where the engine says, not where the answer says; a Place is refused, not clamped (S62, G30)

- **`Movement.forced_move_stop(uid, dir_x, dir_z, max, opts)` is the bot's oracle for a knockback / pull.**
  An answer of N to `knockback_decision` / `pull_decision` moves UP TO N: the slide stops at the first unit,
  husk, tall / short region or the battlefield edge (`blocker_kind`), backed off 0.001", and the result /
  the `on_move_resolved` payload carry `moved_inches`, `stopped_by`, `stopped_kind`. A blocked-at-0 push
  writes nothing and fires nothing but the prompt still resolves and the attack goes on. The panel paints
  Decline + 1..N regardless (owner's choice) — do not read the button count as the reach.
  *S93: the engine now CLAMPS any answer to `0..max_inches` for every seat (M6-ctl-3); a bot at code key `normal` / `hard` picks the
  distance from this oracle's stop point (§7.bh).*
- **A model already overlapping the mover is free to be left and a wall to be pushed against:** the
  attacker in base contact is never the blocker of its own knockback; a unit touching a bystander on the far
  side is blocked at 0. A region the rim already clips may not be clipped deeper (the "no deeper" rule,
  NOT G28's centre-line rule — a bot judging a MOVE uses the band, a PUSH the stop).
- **A Place (`teleport_unit`: the Teleport skill, Telekinesis) is refused without room** — `{ moved = false,
  reason }` with the move predicates' wording; the seat door re-asks (snap home, no count), Telekinesis'
  filter refuses before the echo; the Teleport door also pulls a ≤ 0.5" edge overhang in first (G29). A bot
  pre-checks with `Movement.place_point_ok(uid, dest)`.
- **A Swap needs room both ways** (`Movement.swap_fit_ok(a, b)`): Amblis' slot 2 and Swap Spellbound's
  picker never offer an unfit pair; a scripted unfit pair is refused with the reason (Amblis prints it; Swap
  Spellbound returns it and refunds the AP).
- **The three scripted deploy points read the base now** (B-17 closed): Dimension Breach / Mind Harvest refuse
  a point whose base (headless 0.75") is not fully on the battlefield on both paths; Back for More deploys at
  the nearest in-bounds point. A bot aims at `edge − 0.75` for those two; a wider standee can still overhang
  (recorded).
- **Delta register additions:** (a) the driver seeded Knockback with a logical Horned Helmet — a bot gets it
  only by playing the card or by a legacy that grants it; (b) the driver paused the knockback prompt for a
  capture — a bot answers it in the same drain; (c) Heartstab Blast's victims are pushed farthest-first — a
  bot predicting the board applies the pushes in that order; (d) the Teleport door, Swap Spellbound,
  Telekinesis, Amblis, the concave-region rule and the B-17 points were pinned by specs, not driven.

### 7.ak — A move that crosses Hazardous terrain ticks; a shift, a Place and a Swap are hops; every move event says where it came from (S63, G31)

- **`Terrain.base_path_enters_terrain(from, to, r, entry)` is the bot's oracle for "will this move tick"**, over
  every `State.terrain_pieces` entry with Hazardous, with the ledger
  `State.current_activation.hazardous_applied[guid .. ":" .. unit_id]` read first (once per piece per unit
  per activation; outside an activation every entry lands). The swept base is what counts — the chord and the
  real base radius — not the centre line; a rim dragged across a corner ticks.
- **A SHIFT never ticks mid-path (R-S63-1)**, nor does Trample Through, a teleport or a swap: they tick only
  where they land. A knockback / pull answer of N may cross a piece on the way and ticks for it.
- **The `on_move_resolved` payload carries `origin` and `traversal` ("base" | "none")** on every production
  emitter — a bot's record of what was swept; a bare payload is judged at the landing point only.
- **A swap fires two forced events now** (`force_type = "swap"`); Overwatch wakes on neither (a bot modelling
  Overwatch exposure ignores a swap). *Amended S72 (S-20 CLOSED): Rush of Salvation's run is a draining, non-forced
  move — Overwatch IS offered on it before the attack's roll, so a bot weighing a Rush response prices the enemy
  Overwatch holders within 6" of the landing (§7.at).* *Amended S96: the band is within 1" or within the holder's
  effective RNG (`_overwatch_in_band`, `lua/effects/templates.lua`), no longer a flat 6".*
- **A chat line accompanies every tick** — *"<card> crosses | enters | starts its activation on <piece> —
  Hazardous N"* in a deep amber distinct from the refusal amber.
- **Delta register additions:** (a) the driver parked the mover at the chord's origin with `Bridge.move_unit` —
  a bot gets there by moving; (b) the driver read the hazard line through a `printToAll` wrapper — a bot reads
  the HP delta and the ledger; (c) the swaps, Rush of Salvation, the interrupted granted move and the drain
  hand-off were pinned by specs, not driven.

### 7.al — Engagement is a distance read; "can I hit it" is the any-point trace (S64, G32)

- **`Engagement.is_engaged(uid)` / `is_engaged_with(a, b)` mean within 1" rim-to-rim and nothing else** —
  a bot that modelled engagement as "adjacent AND in line of effect" over-counted its free moves around every
  tall corner (and under-counted the free hits it could take). Reinforcement anchors, husk claims, the equip
  door, Frenzied's must-charge and the Dire / Draining Presence auras all read this set.
- **"Can I melee / shoot / charge it" is `Combat.validate_melee_attack` / `validate_ranged_attack` /
  `Movement.validate_charge`**, whose geometry is `Movement.has_loe_to_base` / `has_los_to_base(from, to,
  Movement.base_radius_of(to), {guids})`: the centre line first, else 32 points on the target's rim; the
  result's `via` is the rim point that cleared. A sliver narrower than 1/32 of the rim reads blocked.
- **Only four sites trace to a base**; a move or shift destination is still a centre line to a POINT (Tier Z;
  since S80 a move's centre line is judged per segment of its witness path, G46 — the shift is unchanged),
  and Obscuring is still a centre line against the piece. A bot planning a step that ends in view of a
  target must not assume the any-point rule for the path.
- **A free hit is offered only where the retaliator could melee the mover** — across a solid wall none;
  around a corner yes (`Engagement.get_retaliators` filters through `validate_melee_attack`).
- **Cost:** a blocked centre line costs up to 33 traces; the range test runs first, so only targets in range pay
  (measured live in S64: `docs/progress/phase_2az.md` §7).

### 7.am — Units and husks screen line of sight; Pinpoint prices; the charge oracle is model-aware (S65, G33)

- **`Movement.has_los(from, to, {guids}, opts)` sees models now** — every unit and husk base disc the line
  passes through, read from State (no physics, no tags). `blockers[i]` is `{ kind = "unit" | "husk", id, name }`
  for a model and the terrain entry for a region. A bot that modelled ranged legality as "range + no tall
  region on the chord" was playing a game without screens: body-blocking a relic carrier and breaking an
  opponent's screen are real moves since S65, and every positioning weight learned before it was learned on a
  board where they did not exist.
- **`Combat.validate_ranged_attack` prices a screen and prices Pinpoint**: with Pinpoint a unit screen is
  ignored, a husk never is. `Movement.validate_charge` is model-aware at declaration and carries Pinpoint too,
  but the WALK is still `has_clear_charge_path`'s question — a Pinpoint walker declares through a friendly
  screen and is refused by the path; a Pinpoint flyer charges over. Call both, as `can_charge_any` does.
- **Melee, the engaged-aura LoE, the move's destination line and the shift line are model-blind** (§9.1: units
  and husks block LoS, not LoE; a shift passes over models) — a bot must not reuse `has_los` for them.
- **Overwatch offers on distance alone** and validates the shot only when the holder accepts: a screened mover
  draws the offer, and accepting it prints *"Overwatch: no legal attack — X is not spent"*. A bot should run
  `validate_ranged_attack` / `validate_melee_attack` before accepting.
- **Tempest Scepter's bearer has Pinpoint** (the relic's own skill), so its "each unit through which line of
  sight was traced" is the centre line's units; when a tall region blocks the centre line and a rim sample
  clears, the handler still scans the centre line (recorded residual, G33).
- **Range-keyed auras ignore LoE** (D-20, owner ruling S65): Noxious Fumes ticks and Bestow Regeneration heals
  through a wall.
- **Cost:** a screened target costs ~22 ms per validation (33 model-aware traces); the range test runs first.

### 7.an — Same-name abilities collapse; every event has a readable order; two new decision types (S66, G34 / G35)

- **A second copy of a skill is worth its excess level only.** `Combat.effective_stat` folds §5 / §13 itself
  (`StatMods.contribute`, per-name max); `EffectRegistry.has_skill` is the highest copy; a Templates handler fires
  only for the primary entry. A bot valuing an item must subtract what the bearer already prints under the same name;
  two emitters' auras of one name on a recipient count once; two casts of one buff spell count once.
- **The resolution order on any event is deterministic**: `Events._sorted_handlers(event)` — priority, the initiative
  seat, the other seat, unowned, registration sequence. A planner can read it instead of guessing the tie-break; a
  replay gets the same order after a reload.
- **Two decision types a bot must answer.** `concurrent_trigger_side` (at the initiative seat): `context.sides[1]` is
  its own side, `[2]` the opponent's, each with `labels`; answer a seat key (`context.other_player` to let the
  opponent go first; anything else keeps itself first). `concurrent_trigger_order` (at the owner of two or more
  triggers): `context.options[i] = { value, label, source_id }`; answer `{ card_name = value }` for the trigger to
  resolve next, repeated `context.steps` times; `"default"` keeps the rest in sorted order. A bot seat
  (`State.is_bot`) is never asked and gets the sorted order — a bot that wants to choose must register as a seat that
  answers.
- **The order matters where a kill is in the balance**: Devastate vs the defender's Counterattack (the attacker's side
  first kills before the swing), Death Throes vs the killer's Call the Fallen. On the emitters without a continuations
  drain (register D-22) the sorted order stands and no prompt comes.
- **Driver delta:** the harness and specs answer with `State._decision_auto_resolver`; a live seat answers with the
  two HUD buttons or a card-pick slot (`onSwiftReactionBtnNClick` → `{ card_name = key }`).

### 7.ao — The harness now reaches the S28–S35 doors; a reload will settle, not resume (S67)

- **Bot grounding from the 26 scenarios.** Each one is an executable recipe for a door a bot must open: the drop that
  casts a spell, the card-pick answer to a mode / item / card_name slot (`{ card_name = … }`), the More sentinel on a
  paginated `card_name` picker, a `position` slot answered by a standee drop (an out-of-range drop re-raises, in range
  resolves), a `roll` slot answered with a NUMBER, a `number` slot at its lethal maximum, the peek / arrangement
  answers, `onLegacyBtn1Click` for a legacy's own panel. The driver-vs-bot delta is unchanged in kind: a bot answers
  through `State.resolve_decision` with the same shapes; the scenarios show the shape and the oracle per door.
- **Reload (D-21 design).** When built, a reload inside a prompt will come back at the owner's step re-derived from
  State: class A / A\* prompts are re-raised by the owner's entry function; class B prompts (a die mid-attack, an
  offer, a swift window, a defeat trigger, every slot-walk step) are DECLINED and the engine settles to the menu or the
  hand-off. A bot therefore never resumes a prompt across a reload — it re-reads `State.pending_decision` after load
  and treats a class-B loss (recorded in the `flow` record's `class`) as a declined window. The one refund: an attack
  abandoned mid-roll gets its AP back, as the engine's own refusal of that prompt does (to confirm with the owner).

### 7.ap — A reload re-raises one prompt; what a bot reads to learn what it lost (S68, G36)

- After any `onLoad` the bot polls `State.pending_decision` (and the queue) and re-derives its step from State plus
  that slot. It must never re-issue its pre-reload answer: the prompt in front of it may be the same one (class A), an
  EARLIER one with nothing spent (A\*), or the action menu after an abandoned action (B).
- What it lost is in the saved record, `flow.pending.class` / `.type` (read it from the `onSave()` JSON it was handed,
  or from the chat line): an attack roll refunds as a refusal does (paid +1 AP; charge and free attack 0); a skipped
  Persist / Protection / pre-damage hit (no damage applied); a door-driven grant (Relentless Surge, Dreadful Command,
  Arcane Mirroring) marked skipped and announced; a closed reaction window that does NOT resume the opponent's action;
  Last Wail's remaining AP; kill credit; on a mid-defeat sweep every `on_unit_defeated` trigger.
- **Driver vs bot delta:** a test driver can capture `onSave()` by exec and reload through the shim (§4.0.az); a bot
  cannot reload at all. For the bot, G36 is only robustness to a human host's reload. `State.hot_seat` is still not
  the bot flag.

### 7.aq — What survives a reload of an activation, and when an activation's effects end (S69, G37)

- Activation-scoped effects (channel buffs, frailty, Ward / Diehard, Rites, Thunderous, Resonant Guard, Reversion,
  Soul Tethering's copy) are now in State (`State.activation_spell_effects`) — a bot reads them there instead of
  inferring them from a `printToAll` it may have missed, and they survive a host's reload.
- They end at the activation's end on EVERY route: the End button, the active unit's defeat, return-to-hand, unravel,
  Last Wail's parent dying. A bot that cached "my unit has +3 SPD this activation" must drop it when
  `State.current_activation` goes nil, whatever ended it. Entrap the Mind's control also returns then.
- Trapjaw Chain fires only for its bearer's own Pull onto a not-yet-engaged enemy — a bot planning a pull combo can
  read `was_engaged_with_puller` semantics from the pre-move geometry (`Movement.is_nearby`).
- **Driver vs bot delta:** the driver seeds the card into the hand and raises echo; a bot plays from its real hand.
  Both cast through the same door (`{ action = "spell", card_name }`).

### 7.ar — The physical answer channel is seat-gated; a bot never drags (S70, B-7)

- A bot answers through `State.resolve_decision` / the HUD globals, never through `onObjectDrop` or a unit button,
  so the S70 gate is invisible to it — but it changes what the bot's OPPONENT can do: online, with the human seated
  at their colour, the human can no longer drag the bot's unit (or click Activate / Target on the bot's prompt) and
  answer for it. Before S70 the standee doors resolved whoever's prompt was pending.
- The gate's owner is `pending_decision.player_key`, the same seat the HUD paints the badge for. ~~The fall-open arms
  are the bot's: a seat whose colour nobody occupies (the bot's seat) falls OPEN, so a human may still answer a
  bot-owned prompt by drag — S31's ruling (tightening deadlocks the prompt).~~ **Superseded S81 (BOT-l):** a coloured
  click or drag on a prompt owned by a ROSTER bot seat is refused in every mode, hot seat included, and the HUD shows
  "Blue (Bot) is thinking..." with no buttons; the escape hatch for a stuck bot is the HUD "Blue: Bot / Human" toggle,
  not a drag. **`State.hot_seat` is still NOT the bot flag** (`State.bot_players` is); ~~a bot game is hot seat OFF
  with one human seated~~ a human-vs-bot game IS hot seat (one human seated — `Bridge.detect_hot_seat`), which is
  why the S81 bot arms sit before the hot-seat fall-open in `_prompt_owner_ok` / `_drop_owner_ok`.
- **Driver vs bot delta:** the driver fakes two seated humans with a `Player` stub (§4.0.bb) to make the gate bite;
  a bot game never needs that — the gate's job in a bot game is to keep the HUMAN from answering the bot's prompts by
  accident, and the bot's own answers never pass through it.

### 7.x — A multi-game loop (S46)

A Stage-3 loop that plays game after game in one VM has a real boundary now: `confirmPlayAgain()`
(or `Setup.reset_for_new_game()` from a bot) tears the previous game down physically and logically,
and Step 0 runs again. What the test driver papers over and a bot would need:

| The driver does | A bot would need |
|---|---|
| calls `confirmPlayAgain()` and immediately runs Step 0 in the next exec | to WAIT one frame after the reset before cloning anything: destroyed objects are unlisted at once (m3) but a bagged mini is still listed for the rest of the frame (m4) |
| re-reads every GUID it uses after the reset | the same — every cached object GUID is dead after the teardown, and a relic card GUID can COME BACK on the next game's clone (§4.0.ad) |
| reads `Config.GUIDS.relic_deck_active` only after `start_standard` | the same; it is nil between games |
| ignores the `[Setup] Teardown of the previous game: …` beacon | to read the per-sweep counts as the reset's receipt — noting they count the teardown's OWN sweeps only (on the S46 build a game at the mulligan printed relics=5 clones=58 cards=7 and the object count fell by 70 in that exec and by 37 more in the reset's later steps) (a non-zero `standees_bagged` on a game with no pool minis, or `relics=0` after a game that had a display, means the teardown missed something) |
| answers `knockback_decision` with `UI_Decision.resolve(0)` | the distance panel's shape (`onKnockbackBtn0..5Click`), because the generic `onDecisionBtn1` does not resolve it (S47) |
| reaches game over by seeding `mastery = 40` at a real last activation, then `playAgain()` → `confirmPlayAgain()` | to WIN honestly, and to treat the overlay as cosmetic: `State.game_result` + `current_phase == "game_over"` are the signal; PLAY AGAIN takes the overlay down itself since S47 (§4.0.ae) |
| reads `State.game_result` after a driven deck-out and stops (S48) | an INVOLUNTARY termination has the same terminal: since S48 (contract G11) `State.game_result` is the terminal on BOTH channels — the decision slot and queue are empty, the activation is nil, and every later raise is refused silently (one `[State] … refused: game over` beacon per game). A bot's loop is `while not State.game_result do answer(State.pending_decision) end`; "no pending decision and no result" is a freeze to report, never a state to wait in. Before S48 a deck-out at refresh left a live `initiative_bid_challenger` beside the overlay and a mid-action deck-out re-raised `action_select_unit` forever for a caller that answered directly. When BOTH decks are short at refresh nobody draws and the initiative holder wins (R-S48-1). When only player2's is short, player1 draws FIRST (per-player order) and the result lands on player2's draw, so a bot reading hand sizes sees one hand grow before the game ends. |
| marks `State.bot_players.player2 = true` ONCE, before Step 0 of game 1, and never again (S49) | the same, and nothing more: since S49 (CA-5) `Setup.reset_for_new_game` carries the roster across its `State.init()` and `TestRunner._execute` carries it across every scenario, so the RP-9 seat guard stays armed for game 2, 3, … in one VM. Only a save RELOAD (onLoad → `State.init`) clears it — a bot that reloads the save re-marks. Measured: two chains in one VM, the human seated Red throughout, zero `Hand-off:` lines. `State.hot_seat` is still NOT the bot flag |
| passes the bid inline with a self-uninstalling `_decision_auto_resolver` and reads `[end_phase>refresh, refresh>deploy]` off a phase-change spy (S49) | to rely on `on_phase_change` firing ONCE per transition, in order, BEFORE the phase's automation (CA-4, contract G11's phase-change note): a bot that answers the bid in the same frame drives a nested `Phases.advance` from inside `_do_refresh`, and before S49 the outer frame then announced `("end_phase","deploy")` a second time and the deploy entry listener rebuilt `State.deploy_state` — staged cards already paid for were discarded. The same capture-once rule now gates the endgame step, so a whole round answered inline no longer runs `process_end_phase` twice. A bot's phase listener therefore sees `refresh` entry with the PRE-refresh state (echo, exhaustion, hand) |

### 7.as — Every attack emitter drains; the bot's standing answer to the §14.4 prompts (S71, D-22)

- **A skill attack provokes Counterattack / Riposte now.** Until S71 the seven skill-attack resolvers and the
  granted-AP attack fired `on_attack_resolved` with no `retaliators` / `continuations` list, so the defender's
  Counterattack queued onto a list nobody read. A bot planning a Wild Strike / Smite / Onslaught / Sweep / Overwhelm /
  Bombardment / Spirit Master attack, or an Adrenaline Rush attack by an ally, must now price the defender's
  retaliation exactly as it does for a basic attack. *Since S145 the free attacks are answered too (card text;
  `Actions._resolve_free_attack`), so R-13 no longer stands; a retaliation is still never answered in turn.*
- **Rend counts the attacker's own melee hits**, across every emitter (`Actions.melee_hits_by(attacker, target)`); a
  granted ally's hit is never the activated unit's second and vice versa. Liastrum Discharge's count stays shared.
- **The §14.4 prompts now reach every attack emitter and the three kinds that used to act inline.** New prompts a bot
  WILL be asked: `concurrent_trigger_order` at its own seat whenever its attacker carries Energy Drain + Recoil (or
  Devastate + Recoil, …) and scores a damaging hit; `concurrent_trigger_order` on a kill by an Essence Binder bearer
  while it owns Liastrum Transmuter and holds a channel / swift; `concurrent_trigger_side` whenever its trigger and the
  opponent's land on one fire (Energy Drain vs the defender's Counterattack: at 1 HP the heal-first side keeps the
  attacker alive).
- **The bot's standing answer is the sorted order** (`Events._sorted_handlers`: its side first when it holds
  initiative, its triggers in registration order), because `State.is_bot(seat)` skips the prompts for it. Two measured
  costs of that policy, recorded rather than fixed: (1) in a live game legacies register at setup and unit skills at
  deploy, so the DEFAULT puts Liastrum Transmuter before Essence Binder — a bot (or a refused prompt) loses the echo for
  the discount where before S71 it always counted; (2) an Energy Drain attacker at 1 HP facing a Counterattack dies
  under "theirs first", which a bot never chooses. A bot that wants the choice answers the two decision types through
  `State.resolve_decision` with §7.an's shapes; Stage 3 lifts the `is_bot` gate in `_choose_concurrent_order` when it
  does. Nothing else in the engine reads the roster for these prompts.

### 7.at — Overwatch answers a Rush run; Storm's Eye's Knockback; the cast-cost prompts (S72)

- **A Rush of Salvation response now exposes the absorber to Overwatch.** A bot weighing a Rush answer prices
  every unexhausted enemy Overwatch holder in its trigger band of the landing — *S96: within 1" ("nearby") or within
  the holder's EFFECTIVE RNG, rim-to-rim (`Movement.is_within`, the same metric as `validate_ranged_attack`); it was
  a flat 6" before; a printed-null RNG leaves only the 1" band* (the offer comes BEFORE the attack's roll; a
  ranged holder's hit lands on the absorber first, and a lethal shot — or a lethal crossing tick — leaves nobody to
  absorb, so the attack lands on the defender as if the card had not been played). The attacker itself is never a
  holder (exhausted from activation start). A bot HOLDING Overwatch answers `overwatch` with `{ overwatch = true |
  false }` at its own seat when the opponent's absorber lands in reach.
- **Storm's Eye's Knockback 5 while charging is real now.** A thundersteps bot's charge evaluation gains the push
  (`knockback_decision`, answer a distance 0..5 at the charger's seat; a push stops on contact — G30); an opponent
  modelling a thundersteps charge must price the displacement. The +2 POW half was always there.
- **A move that resolves inside a swift window can now end the activation mid-chain** (the Overwatch shot kills a
  Death Throes absorber whose AoE kills the attacker): the engine finishes the swift, cancels the attack ("attacker no
  longer exists") and hands off once — a bot's turn loop sees the ordinary hand-off, nothing special.
- The register's premise for S-20 — "an inline Overwatch prompt would take the slot from the reaction" — was wrong;
  the swift's decision is cleared before its resolver runs. A bot should not infer decision-slot rules from the
  register's prose; `engine_contracts.md` G1/G2 and `flow.lua`'s census are the source.
- **Soul Sacrifice (Griza) is a payment choice at cast time** (contract G38): a `soul_sacrifice` decision at the
  caster's seat during Griza's own activation, before anything is spent — `{ sacrifice = true }` pays with her health
  (a direct write, no windows), anything else pays echo. A cast echo cannot cover is LEGAL while she could pay, so a
  bot's legal-action set widens during her activation. ~~**A bot seat is never asked:** it pays echo when it can afford
  it and sacrifices when it cannot (the cast was legal; a refusal would lie to the planner) — so a bot that does not
  want to bleed Griza must not propose casts it cannot afford.~~ *S92: a DRIVEN bot is asked for its own menu channel
  cast with no reaction window open (`Spells.bot_may_ask`) and answers by policy (sacrifice only when echo is short or
  would break the reserve, and Griza keeps 2 health); a swift, a cast inside a window or an undriven bot seat keeps the
  automatic rule above (§7.bg).* A seat that wants the choice answers the type through
  `State.resolve_decision`.
- **Essence Burst (Ihreniv) fires once per spell at resolution, off the PRINTED cost:** a bot forecasting a heal by the
  Ihreniv seat adds `printed_cost` damage to one enemy engaged with a healed ally (its choice when two or more — the
  `essence_burst` decision, `{ card_name = <enemy id> }`; a bot owner takes the first sorted enemy, never asked), through
  the normal damage pipeline (Protection / wards answer; no killer credited). A heal that touches no engaged ally
  bursts nothing; a pre-paid heal (Liastrum, Runefold, Spell Recall) still bursts.

### 7.au — Mystic Reverberation (S73, contract G39)

- **An exhausted Kar-Mamok turns every basic / elite spell its owner resolves on it into two.** A bot forecasting a
  cast on (or through) Kar-Mamok while it is exhausted adds the repeat on the best legal substitute within 6"
  rim-to-rim: Class 1 spells repeat on the substitute outright; Trial of Stone / Trample Through re-ask their other
  slots for the substitute (a NEW destination; the same defender, which the substitute must be able to melee);
  Ravenous Swarm / Consume Carcass / Dilemma of Fate repeat only the bearer's part at the PRINTED amount; an AoE victim
  repeats as the printed damage to the substitute (no push; ANY unit within 6", an enemy included — there is no slot to filter by); an AoE centred on Kar-Mamok repeats around the
  substitute. Player-level clauses (Resonant Guard's and Gift of Flesh's echo) never repeat — the substitute gets the
  shield / the effect only; Rush of Salvation, Shifting Winds, Price of Devotion, Somber Surrender, Disembody, Barter,
  Call to Arms and Answer the Call are refused with a chat line. Arcane Mirroring offers no substitute once its own
  timing filter fails (the attacker died). The "repeated on" chat line prints only after a repeat actually ran.
- **The repeat is free and is not a cast:** no echo, no `on_spell_played`, no counter window, no `on_spell_resolved` —
  so it never chains Essence Burst, Dreadful Command, Warding Insight or another Mystic Reverberation.
- **"Exhausted" is read at resolution** — a Second Wind that refreshes Kar-Mamok does not reverberate.
- ~~**A bot seat is never asked — it declines.** That is the driver-vs-bot delta: a bot that wants the repeat must answer
  `mystic_reverberation` itself through `State.resolve_decision({ card_name = <uid> })`; the engine will not choose a
  substitute for it.~~ *S92 (M5-ctl-3): built — a driven bot seat is asked and answers through `Bot.tick` (harmful →
  an enemy substitute, heal → a damaged own unit); an undriven bot seat still declines (§7.bg).*

### 7.av — Necrophage and the S-21 cost fixes (S74, contracts G38 / G40)

- ~~**Necrophage is a bot no-op.** A bot seat's Defiler is never queued or asked; it declines. A bot that wants the copy must answer `necrophage` itself with `{ card_name = "<owner>|<card>" }`. Choosing among the candidates (which card's skills are worth an activation) is pure Stage 3 judgement.~~ *S92: built — a driven bot's Defiler is queued when `Necrophage.bot_would_pick` says it would pick (so a bot decline never raises `concurrent_trigger_side` at the human) and answers the best copy; an undriven bot seat is not queued (§7.bg).*
- **Spell Focus is one spell, its owner's.** A bot forecasting costs must apply the discount only to the Focus seat's first cast this activation, through any door.
- **Liastrum Transmuter** costs `max(0, real cost - 2)`, stacking with Focus and terrain.
- **The cast-cost reserve.** A bot casting Dimension Breach or Answer the Call is refused before paying when echo cannot cover the spell plus the unit, unless Griza can sacrifice. When echo cannot cover both, the engine sacrifices for the bot automatically. *(S92: only when the bot cannot be asked — a swift, an open window, an undriven seat; its own menu cast raises `soul_sacrifice` for it, §7.bg.)*
- **"Cancel cast" is not a failure.** A cancelled cast returns reason `cancelled`, distinct from `insufficient echo`.

### 7.aw — The pack passives, batch 1 (S75, contract G41)

- **Arcane Precision is +X Accuracy** (S211, Mad Jonru stage 0; S75 to S210 gave +X RNG, which made Thaumite Mercenary a shooter it is not). A bot must recompute the bearer's ACC from its OWN discard (channel and swift cards) every time it forecasts a roll; RNG is untouched, so a printed-0 Thaumite stays melee only.
- **Expertise:** +1 POW per equipped attachment, relics included, on `pow_mod`.
- **Aura of Swarm:** `has_skill(ally, "Swarm")` does NOT report the aura's Swarm. Forecast it from `StatMods` or from position: within 6" of Irynia and Aratan.
- **Clean Strike removes the natural-1 penalty.** It also makes Thunderous Devastation upgrade a natural 1.
- **Mockery taxes every enemy graze within 6" by 2 echo.** A bot attacking near a Masarin Deathsinger should prefer hits, and weigh the critical-graze draw it gives the opponent.
- **Repelled pushes Athan 4" back** on every ranged attack. Counterattack and Riposte re-check reach when they resolve, so ordering the push first (§14.4) dodges a melee Counterattack: a real ordering choice for a bot.
- **Seeding pack units in a live drive:** the mod has no standees for them. Build their stats with `Bridge._map_card_stats`; raw CARD_DB stats read as null RNG. Remove the seeds before `run_test`, or `consistency.no_ghost_units` fails.

### 7.ax — The pack action skills and Penance, batch 2 (S76, contract G42)

- **The six AP skills go through `APSkills.use_skill(unit_id, name, target)`** like the others. Focused Blast and Feign Opening take one enemy id; Overrun takes a destination point; Relocate a point within 12" (centre travel); Fervor and Soul Tithe walk a slot picker (Fervor: amount 1..min(2, echo), then the target; Soul Tithe: the ally, then 1..3). A bot answers each slot through the same decision the seat does; an empty answer returns to the action menu.
- **Fervor with 0 echo is not offered** (`can_use_skill` refuses before AP). Feign Opening needs an enemy that can retaliate AND that this unit can attack.
- **Penance is a second decision before the die** (`penance`, at the bearer owner's seat; answer `{amount=n}`). ~~A bot is never asked and always declines — a bot that WANTS to pay needs its own answer path (bot delta).~~ *S92: built — a driven bot is asked and pays the least amount that makes a likely kill while the bearer keeps 2 health; an undriven bot seat declines.* The prompt still appears under `Combat._die_override`, so a driver forcing a die must answer it first.
- **A ranged skill attack provokes now** (SA-a): forecast the engaged enemies' free hits before Focused Blast, Overwhelm or Bombardment, as for a basic ranged shot.
- **Focused Blast needs line of sight**: in the live drive the first target spot had none. Grid-search target spots with `APSkills.skill_attack_type` (it returns nil without LoS).
- **Live driver:** `s76/live/bid.lua` falls back to any non-unit card when the bidder holds none at the opponent's cost.

### 7.ay — The last five pack skills, batch 3 (S77, contract G43)

- **Five new prompts, all at the BEARER's seat, three of them during the opponent's turn:** `sentinel` (`{charge=true|false}`, after an enemy attack resolves), `unleash` (`{card_name=<enemy id>}` — the pick is the yes), `command_beast` (`{card_name=<ally id>}`, then the usual granted-move drag), `catalyst` (`{exhaust=true|false}`, before any echo is paid), `convoke_fallen` (`{card_name=<deck card>}` or decline). ~~A bot is never asked and always declines (and a bot's spell affordability is NOT widened by Catalyst) — a bot that wants these needs its own answer path.~~ *S92 (M5-ctl-3): built — a driven bot seat is asked all five and answers through `Bot.tick`, on the opponent's turn too (Sentinel / Unleash: a likely kill or an idle bearer; Command Beast: the granted-move ranking; Catalyst: exhaust a bearer that is idle or when the discount is needed; Convoke: the costliest card), and Catalyst DOES widen a driven bot's affordability (`catalyst_min_cost`), on its own menu cast only (`Spells.bot_may_ask`). An undriven bot seat still declines (§7.bg).*
- **Forecasting:** a bot must treat an enemy Gilded Sentries / Discordant Voice that is ready as a charge threat at the moment it attacks, and a ready Liastrum Accumulator near the active unit as −2 on the opponent's cast.
- **The reactive charge's landing is engine-computed**; a bot cannot choose it. It opens no swift reaction window (RC-e); S146: its roll does open the after-roll proactive swift step (`Combat.after_roll_offer`, a human seat holding Brutal Outburst).
- **Live driver:** a spell cast through the menu door (`{action="spell", card_name=…}`) walks the slot prompts first, then `catalyst`, then `soul_sacrifice` (`{sacrifice=false}`), then pays; since S273 / S276 a slot that asks the opponent, shows a hidden hand, looks at the deck top or rolls a die (Dilemma of Fate: the OPPONENT answers `{card_name="heal"|"damage"}`, then the target) is asked after the payment and the counter window. Place a Sentinel bearer with `Phases.reactive_charge_able` as the oracle. Relentless Surge (Storm's Eye) is answered `{}` to decline.

### 7.az — The twelve pack spells, batch 4 (S78, contract G44)

- **Answer shapes:** Liastrum Decimation walks target `{target_id=}` then the X `{card_name=<number>}` (a paged CHOOSE AMOUNT panel; the max counts Soul Sacrifice), then `soul_sacrifice`. Demand Confession: `demand_confession_reveal` at the caster (`{card_name=}` or `"decline"`), `demand_confession_answer` at the OPPONENT (`{card_name=}` or `"decline"`), `demand_confession_discard` at the caster over the opponent's whole hand. Choice of Malady asks the TARGET's owner. Landshift is offered in `first_activator_declared` to either seat (two passes).
- **Bot delta:** ~~a bot is never asked; optional choices decline, mandatory ones take the first sorted option. So a bot's Demand Confession always fizzles (it never reveals), and a bot targeted by Choice of Malady always hands the caster three cards.~~ *S92 (M5-ctl-3 / -6): a driven bot is asked the optional ones — Demand Confession reveal (the costliest) and answer (always), Salvage (always), Choice of Malady (exhaust an idle target) — so neither cast is wasted any more; the mandatory ones (the discard pick, Triumvirate refresh) still take the first sorted option, and an undriven bot seat keeps the old declines.* X and Ymirian Rage's relic are slots — a bot supplies them in `targets`.
- **Driver trap:** a card seeded into `State.players[pk].hand` can be overwritten by a hand re-sync from the physical cards between execs (seen on Blue after a Relentless Surge decline). Seed and cast in ONE exec. Relentless Surge's granted move declines with `"decline"`.
- **Pack spells have no physical cards in the precon boxes** — seeded casts are logical; disclose them.

### 7.ba — The opponent's quiet-point swift window (S79, R-28, contract G45)

- **Where it appears:** at the NON-active seat, before each of the active player's `action_choose_action` menus (`Phases._prompt_action`), including the first one of an activation. Drive an activation as usual; if the other seat holds a castable proactive swift, `State.pending_decision.type` reads `proactive_swift_window` (`player_key` = the other seat, `context.available_swifts`) where you expected the menu.
- **Answer shapes:** `{card_name=<swift>}`, then the card's own target prompts at the caster's seat (e.g. `{target_id=}`), or `"pass"` / `nil` to Pass. After a cast the SAME seat is asked again; the menu follows a Pass. Enforce Balance's `enforce_balance_discard` (at the opponent of the caster) takes `{card_name=}` or `{auto=true}`.
- **A Pass holds until the state changes** (R28-f, `act._quiet_pass_fp`): re-raising the menu with nothing resolved does not re-ask. After a successful Undo it does.
- **Driver traps:** with the window up, a scripted standee drop snaps back and the active seat's card drop is homed — answer the window first. Seed the other seat's card and drive the activation in ONE exec (the §7.az hand re-sync trap).
- **Bot delta:** the window is never offered to a bot seat, so a bot never casts on the opponent's turn — a bot that should needs its own offer path. Enforce Balance auto-picks the first sorted card for a bot opponent. `check_timing_window` still raises `swift_reaction` at a bot seat, unlike every other offer (pre-S79; recorded, not fixed). *(S85: both superseded — the bot is asked silently at the quiet point and in every reaction window; §7.be.)*
- **Live recipe (S79):** Step 0 chain, Red Griza vs Blue Thundersteps; Red takes the first activation; seed Drown in Oblivion into Blue's hand; activate Tragedy of Greed → the window at player2 → answer `{card_name="Drown in Oblivion"}` → Red's hand 5 → 4, Blue's echo 13 → 11, Red's menu at AP 2/2.

### 7.bb — Curved movement pathing (S80, CA-15, contract G46)

- **Nothing new to answer.** A move is still the `action_choose_action` answer `{action="move", destination={x,y,z}}`, or the standee drop. Since S80, a destination whose chord is blocked is accepted when a curve fits SPD, and the engine picks the route. `Movement.validate_move(uid, dest)` returns `{valid, reason, path, path_inches}`, and `#path >= 3` means it curved.
- **Finding a probe destination (VM oracle):**
  1. Grid-search `Movement.validate_move` around a blocker for `valid and #path >= 3`. That gives a destination the chord cannot reach but a curve can.
  2. Read `Movement._last_path_stats` (`expansions`, `cap_hit`, `passes`) straight after the call.
  3. The S80 point: Griza at (−13, −13), Disgraced Kinship at (−13.5, −10.5), destination (−12.5, −8.0). Chord 5.02", witness 5.91", 15 expansions.
- **Driving it as the drop:**
  1. Set the standee to the destination.
  2. In the same exec, `State.resolve_decision({action="move", destination=…})`.
  3. The engine sends the standee back to the first waypoint, and it walks the legs (`Bridge.move_standee_along`).
  4. Poll `getObjectFromGUID(guid).getPosition()` across a few execs to watch it. `isSmoothMoving()` reads true right after each leg starts.
  5. Undo (`onDecisionBtn2` from the active seat) supersedes the walk (V-1), and the standee goes back to the origin and stays there.
- **Timing a search under MoonSharp:** TTS has no `os.clock`. Run the call 20× in one exec and 1× in another, and divide the difference in bridge round-trip time. S80 measured about 50 ms fixed + 1.5 ms per expansion (15 expansions ≈ 58–80 ms, 539 ≈ 825 ms).
- 🔴 **Driver trap — the deploy driver does not move the standees.** `drive_full` + `finish_deploy` resolve the placements logically. The physical standees stay off-board (S80: x = 24) while `State.units[*].position` says they are deployed. Before any capture or path walk, sync each deployed standee to its engine position (`getObjectFromGUID(u.guid).setPosition(u.position)`), which is what the players' drops would have done. Disclose the sync. If you skip it, the walk starts from x = 24 and the capture shows an empty corner.
- **Camera:** `Player.getPlayers()[1].lookAt({position={-13,0,-10.5}, pitch=55, yaw=90, distance=13})`. An overhead pitch shows standees edge-on.
- **Bot delta:**
  - `Movement.find_move_path(uid, dest, {max_inches, grid_inches, node_cap, exclude, skip_chord, avoid_hazards})` is the reachability oracle. `validate_move` is the full legality check.
  - A capped grant is bounded by `Movement.grant_move_opts(uid, cap)`.
  - The payload's `path` is the record of where the base went.
  - The bot cannot choose the route (ruling Q3).
  - Each search is up to 600 expansions (~1 s worst case), so budget a destination sweep.
  - The overlay still draws the SPD circle, not the reachable set.

### 7.bc — The bot exists: Clash vs Bot (S81, Stage 3 milestone 1, contract G47)

The register above was the specification for this; `lua/bot.lua` is the first consumer. What changed for a driver:

- **Starting a vs-bot game:** `setupVsBot(Player.getPlayers()[1])` (the engine button "Clash vs Bot (you are Red)"
  under the mod menu) marks `State.bot_players.player2`, starts the loop and runs `Setup.start_standard()` — then
  Step 0 continues exactly as for Clash: pick Red's seeker, `onConfirmSeekers()` (the bot's seeker is auto-picked,
  one chat line), then the Decks screen (2026-12-27): Red sets both halves (the bot's half offers Official and
  Malediction Stats, no Custom) and presses READY, or a driver calls `onConfirmDecks()`; Red answers `setup_ready`
  (`onDecksStart()`).
- **Bot-vs-bot soak (the unattended test):** `State.bot_players.player1 = true` BEFORE `setupVsBot(...)`, then
  `onConfirmSeekers()` (no human half: the Decks screen confirms both box decks at once, and the bot answers
  `setup_ready`); touch nothing and poll `State.game_result`. A seat made a bot AFTER `onConfirmSeekers()` (the
  release smoke test's `Bot.set_seat("player1", true)`) is followed by the screen at once: `Bot.set_seat` calls
  `DecksUI.repaint`, which re-reads the roles and confirms when no human half is left. S81: a whole game in 819 s live, no stuck line.
  **Test shortcut used in S81:** let the bot do Red's setup too, then `State.bot_players.player1 = nil` at the action
  phase to take Red back — and call `UI_Decision.show(State.pending_decision)` after, or the HUD keeps the stale
  "Red (Bot) is thinking..." paint (the HUD toggle repaints on its own; a bare roster write does not).
- **What to read:** `Bot._last_action` (label/type/seat of the last answer), `Bot._watch.stuck` / `Bot._stuck_noted`
  (the key the watchdog gave up on; S82 correction — there is no `Bot._stuck`) — each also prints one red `[Bot] stuck on <type>` line naming the HUD toggle), `Bot._last_sample` (move-sampler
  cost: calls, expansions, kept), `Bot.next_item()` (what the bot would act on now).
- **Driver traps:**
  - Two bridge clients at once swap replies. One loop at a time.
  - Red's swift windows want `onDecisionBtn2` (Pass); `onDecisionBtn1` on `swift_reaction` does nothing useful.
  - The terrain-order roll is a decision: Red answers `State.resolve_decision(<1..20>)`; the bot rolls its own.
- **Bot delta, now BUILT (was "nothing composes them"):** `Bot.activatable_units(pk)`, `Bot.legal_actions(uid)`,
  `Bot.sample_moves(uid, goal)` (≤ 10 `validate_move` calls, stops before a call that could exceed 900 expansions),
  `Bot.husk_points(n)`, `Bot.deploy_points(pk, n, standee)`. Every answer the bot gives is listed per type in
  `Bot.SPECIFIC` / `Bot.GENERIC`, and `spec/s81_bot_census_spec.lua` fences them against `Flow.CLASS` both ways.
- **Still a gap (milestone 2+):** ~~no spells, AP skills~~ (built in S82, §7.bd); ~~no legacies or relic actives~~ (S93: built, §7.bh);
  ~~every optional reaction is declined~~ (S92: the optional prompts are answered, §7.bg); ~~terrain is skipped~~ (S85: placed by carry, §7.be); the policy is greedy, not a search.

### 7.bd — The bot rolls real dice, casts spells, uses AP skills (S82, Stage 3 milestone 2, contract G47)

- **Dice (BOT2-a):** a bot seat tosses its own tinted d20 (`Bridge.get_player_die`) from a fixed spot per seat
  (`Bot.DIE_SPOTS`, the setup home lifted 1.5") with `die.randomize()`, then reads `getValue()` once the die rests.
  **Measured:** a scripted `randomize()` does NOT fire `onObjectRandomize`, so no engine waiter answers it; the bot
  resolves the decision itself, identity-guarded. While the die flies `Bot.tick()` returns `"rolling"`
  (`Bot._rolling`). Read `Bot._last_roll` (`{pk, value, physical, why}`); `physical = false` means the virtual
  fallback fired and its chat line says why.
  **S96 heal:** with no table die of the seat's tint, `get_player_die` clones the locked storage source to
  `Bridge.DIE_SPOTS`, unlocked, records it in `Bridge._healed_dice`, and prints "[Engine] Red's d20 was missing from
  the table; a fresh one was placed." If the clone fails it returns nil, uncached, and the bot falls back to the virtual
  d20. It never returns the locked source. A new game's teardown destroys every healed die.
  **Delta:** a human seat never reaches the heal; a human whose die vanished has nothing to roll.
- **Spells (BOT2-b/c/d):** `Bot.castable_spells(pk, uid)` lists what the bot would cast now (own hand only);
  `Bot.SPELL_EXCLUDED` names every deliberately excluded card with its reason. The cast is the drag's menu answer
  `{action="spell", card_name}` with `Bridge.capture_spell_drop` armed in the answer's `before`; each slot prompt is
  answered from its context, and only when the prompt belongs to the bot's own plan (`Bot._cast_plan`) or is
  `mandatory` (F-7) — a non-menu walk (Liastrum Transmuter, Chaotic Impulse) opened at a bot seat gets the decline.
  *(S92: those two are now answered — the bot plays them when the card is castable, live and its plan is armed; and
  a position slot is answered from the plan's checked points, not the centre — §7.bg.)*
- **Skills (BOT2-e):** `Bot.SKILL_KINDS` (15; *16 with S85's Battle Cry, 19 since S92 — Teleport / Overrun / Relocate, kind `"point"`*) is the included set; `{action="skill", skill_name=<display name>}`.
- **Compelled slots (BOT2-f):** a slot routed TO the bot by the opponent's cast (Dilemma of Fate, Mind Harvest) is
  answered with a legal option at once — M1's decline annulled the human's Dilemma. *(S276, owner 2026-12-21: a
  bot at code key `normal` or `hard` (the menu's Normal) answers a human's or an agent's Dilemma (an agent's seat is a remote seat on the bot
  roster: `State.is_remote`) with the option that helps the caster less, `Bot.dilemma_order`; Easy and a built-in
  bot's own cast keep the first option.)*
- **Soak recipe:** pick spell-rich seekers explicitly — `onSeekerRed_morrida(); onSeekerBlue_polinore()` before
  `onConfirmSeekers()` (and `onConfirmDecks()` when a human half is left). With random seekers both S82 decks drew
  only excluded spells and the bot cast nothing.

### 7.be — The bot drives granted actions, places its own terrain and husks, and reacts silently (S85, Stage 3 milestone 3, contracts G47 / G45)

- **Granted actions (BOT3-a..m):** the bot answers every granted prompt through its own door —
  `action_granted_attack_target` (a painted pair), `action_granted_move` (`Bot.granted_moves(uid, {max_inches})`),
  `action_granted_choose`, `action_granted_ap_choose` (ONE sub-action; the grant is not a balance),
  `action_granted_ap_skill_target`, and the yes of `relentless_surge` (a dead-card discard), `dreadful_command` (an ally
  unit id) and `last_wail`. It now casts Valorous Command, Liastrum Stride, Adrenaline Rush, Unstoppable Rush and Entrap
  the Mind, and uses Battle Cry. **Do not reuse `Bot.legal_actions` for a granted unit**: it returns `{end}` for a unit
  that is not active. A controlled (Entrapped / Last Wail) unit only attacks; it is never moved or healed.
- **Engine change a driver will see:** a granted-AP move (Adrenaline / Unstoppable Rush, Entrap, Last Wail) out of
  engagement now draws the free hits (BOT3-ctl-2), like a granted move always did; a Knockback free hit ends it at the
  push spot ("Granted move interrupted").
- **Seeding grants (S85 soak):** at the action phase append the five cards to each hand and add echo
  (`State.players[pk].hand[#h+1] = "Valorous Command"` …, `echo + 25`) — stated as seeded in the handoff.
- **Placement (BOT3-n..z):** on its terrain turn the bot searches (`Bot.tick` → `"searching"`; S98: a `Wait.frames`
  driver advances it every frame, ≤ `TERRAIN_FRAME_BUDGET` = 40 validator calls a frame, one slice per tick where
  frames run inline), then carries the piece (`"carrying"`): pickup paints the rings, then a `Bot._fly` flight timed by
  `Time.time` (lift 0.3 s, travel 0.9 s, lower 0.3 s, locked), a settle, then `onObjectDrop`; the confirm comes one pace
  later. Husks are carried the same way toward `Bot.planned_corner(pk)`. S98 live: search ≤ 0.5 s except the odd last
  piece (4.5 s), carry ~2 s, a full placement cycle ~5 s. The bid card is flown face-down to `Bot.bid_spot` and shown
  `Bot.BID_SHOW_S` before the confirm (`"bidding"`); while any standee moves the tick answers `"animating"`.
- **What to read live:**
  - `Bot._last_terrain_search` — `{calls, kept, slices, done, candidates, prefiltered}` of the last search. A
    `kept = 0` with `done = true` means the piece fits nowhere and the bot will skip (permanently).
  - `Bot._carrying` — `{guid, pk, colour, token, target, yaw, ticks, phase}` while a piece is in the bot's hand;
    `Bot._last_carry.outcome` afterwards (`accepted` / `refused` / `destroyed` / `failed` / `drift` / `aborted` /
    `abandoned`).
  - `Placement._keepout_visible` — true from pickup to confirm.
- **Placement traps a driver now hits (engine, every seat):**
  - **On a bot seat's placement turn, a coloured drop is refused** and sent home with one line, even the bot's own
    piece. A colourless (script) `onObjectDrop` passes the seat gate — but do not race the bot's carry.
  - **A second drop is refused** while another piece's drop is pending ("already waiting"): confirm or withdraw the
    first. Re-dropping the pending piece itself just moves it.
  - **Dragging a pending piece back off the mat (to its tray) withdraws the drop** ("Placement withdrawn: …").
  - **A confirm can re-judge or cancel.** If the pending piece is more than 0.5" from the drop (or a terrain piece is
    turned more than 3°), Confirm re-validates it strictly where it rests: legal → registered there ("Placement
    confirmed where the piece came to rest."); illegal, still moving, off the mat or destroyed → cancelled, piece home,
    the turn stays. A driver that moves a mock or real object between drop and confirm must expect this; a mock that
    reports (0, 0, 0) after a drop at (5, 0) now cancels (the S85 `setup_order_spec` fixture fix).
- **Reactions and the quiet point (BOT3-r..w in the reactions sense, BOT3-ctl-7..11):** a bot seat is never prompted.
  *(S92: still true for the windows and their payments — `Spells.bot_may_ask` keeps a bot's Catalyst / Soul Sacrifice
  prompt to its own menu channel cast; OUTSIDE the windows a driven bot is now prompted for the optional prompts, §7.bg.)*
  `_check_timing_window_once` asks `SpellsSwift.bot_reaction_chooser` (`Bot.reaction_choice`) and the quiet point asks
  `SpellsSwift.bot_proactive_chooser` (`Bot._proactive_hook`), both in the same frame. The bot plays a ward only
  against a lethal hit it saves, a counter only against an enemy spell costing ≥ 4, and at the quiet point a kill or a
  heal; everything else is a silent decline.
- **How to observe a bot reaction live — it raises NO decision.** `State.pending_decision` stays nil and the HUD shows
  no "thinking" banner; only an actual cast's chat line and card move are visible. Wrap the hooks in an exec to log
  them (S85 `live/seed_reactions.lua`):
  ```lua
  local rc = SpellsSwift.bot_reaction_chooser
  SpellsSwift.bot_reaction_chooser = function(seat, ctx)
      local name = rc(seat, ctx)  -- ctx = {window_type, trigger_context, available_swifts}
      -- log seat, ctx.window_type, name here
      return name
  end
  local pc = SpellsSwift.bot_proactive_chooser
  SpellsSwift.bot_proactive_chooser = function(seat, ctx)
      local name, fin = pc(seat, ctx)  -- KEEP fin: it drops the bot's cast plan
      return name, fin
  end
  ```
  ⚠️ The proactive hook returns TWO values; a wrapper that returns only `name` leaves `Bot._cast_plan` armed after the
  cast (the S85 soak's wrapper did). Wrap once per VM (a guard global), or a second exec wraps the wrapper.
  `SpellsSwift.free_copies(pk, name)` tells you whether a copy is castable now (hand minus the seat's in-flight
  frames); a second, identical card name in `available_swifts` means a second free copy, not a duplicate. Reversion
  returns a countered card to its caster's hand, so the same card can be cast twice in one game with one copy.
- 🔴 **Trap: a bot seat no longer stalls on a swift window when its driver is off.** Before S85 a stopped driver
  (`Bot.stop`, a `TestRunner` scenario, a roster set without `Bot.start`) left `swift_reaction` pending at the bot
  seat; now both hooks return nil unless `Bot._running`, so the window closes as a decline in the same frame and the
  interrupted action continues. A driver that waited for that prompt to seed or answer by hand will never see it —
  take the bot off the roster (`State.bot_players[pk] = nil`) to get the human prompt back. The Reactions toggle no
  longer silences a bot seat either (BOT3-ctl-9).
- **Seeding reactions (S85 soak):** at the action phase append Ward of Valcaris, Shield of Andravos, Diehard, Runefold
  Ward, Neutralizing Ward, Reversion and Brutal Outburst to each hand and add 30 echo — stated as seeded.
- **Bot delta:** the register's **Terrain** and **Husks** rows are now built for the bot (annotated above), and the
  reaction rows' "a bot is handed a window" is now answered silently. Still a gap: every reaction other than a lethal
  ward or a cost-≥ 4 counter is declined; ~~position-slot spells, Soul Sacrifice / Catalyst payments, Soul Tethering,
  the engine-gated optional prompts (M5)~~ (S92: built, §7.bg); ~~legacies and relic actives~~ (S93: built, §7.bh); ~~a lookahead policy (M4)~~ (S88–S89: Hard is a
  one-ply analytic evaluator over preview reads, not a search — §7.bf).

### 7.bf — Bot difficulty levels, the headless match harness, timing a bot tick (S87–S91, Stage 3 milestone 4, contract G47)

- **Setting levels.** Since S156 (stage 2 S-D, owner decision 7) the vs-Bot menu's three buttons are **Easy**
  (`setupVsBotEasy`, level key `easy`), **Normal** (`setupVsBotHard`, level key `hard`: the bot that was called Hard)
  and **Hard** (`setupVsAgent`: a chat agent plays Blue, §7.bm); then Step 0 as before. The old global `setupVsBot`
  also starts level `hard` now; no menu button or global starts the key `normal` any more (it survives for harness
  seats only). `Bot.setup_vs_bot(player, level)` **overwrites `player2`'s level** (key `normal` when omitted), so in a
  driver:
  - Blue's level: use the matching button, or `Bot.set_level("player2", "easy")` AFTER `setupVsBot(...)`.
  - Red's level in a bot-vs-bot soak: `Bot.set_level("player1", "hard")` before or after `setupVsBot(...)` — only
    `player2` is rewritten there. Mark the roster as before (`State.bot_players.player1 = true`).
  - What clears levels: the plain Clash button (`Bot.on_standard_mode`) and **every load** (`Bot.after_load`; a vs-Bot
    save then puts its own `bot_levels` back; an old save with no level stored loads as `hard`). `Bot.start` does
    not. Read with `Bot.level(pk)`; the words are `Bot.level_word(pk)`: key `hard` reads **Normal**, so the HUD toggle
    shows "Blue: Bot (Normal)" and the banner "Blue (Bot, Normal) is thinking..." for it ("Blue: Bot (Easy)" for easy).
  - Proof a level actually ran: `Bot._level_hits[pk]` (`{[tag] = count}`, bumped by every non-Normal branch).
- **The headless harness** (no TTS, no bridge):
  `python scripts/bot_match.py --a normal --b easy --games 200 --seed N --workers 4` — seat-swapped pairs on real
  decks and the live-captured terrain; prints the Wilson 95 % CI, binomial p and **BAR MET only when the lower bound
  ≥ 0.70**; health counts (stuck / capped / error / timeout) with traces under `scripts/cache/bot_match/`.
  `--selftest`, `--no-terrain`, `--seekers`, `--by-seeker` exist. ~150 s wall for 200 games on 4 workers.
  - 🔴 **Not replayable.** Lua's string-hash randomisation changes `pairs()` order between processes, so a seed
    governs the distribution, not the game: the same seed re-run varies by about ±2 games in 200. Never quote a
    harness number without its CI; a lever within ±3.5 points is noise.
  - The worker calls `Phases.start_game()` directly (M4-ctl-3) — fine headless, **never in live driving** (Step 0).
  - An `a ≠ b` run refuses a verdict when the canary shows the non-Normal side never branched.
  - Ablate a Hard switch with `Bot.HARD.OFF.<name> = true` (11 names listed at `Bot.HARD`); it is empty in play.
- **Timing a bot tick in the VM.** `os.clock` works in TTS's MoonSharp. Wrap `Bot.tick` once per VM (`Bot._on_timer` calls
  `pcall(Bot.tick)` through the table field, so the wrapper is picked up), guarded so a second exec does not wrap the wrapper:
  ```lua
  if not _G.__soak_wrapped then
    _G.__soak_wrapped = true
    local orig = Bot.tick
    _G.__soak = { n = 0, max = {}, nodec_max = 0 }
    Bot.tick = function(...)
      local d = State.pending_decision
      local c0 = os.clock()
      local r = { orig(...) }            -- keep the return ("searching", "carrying", ...) for callers
      local ms = (os.clock() - c0) * 1000
      -- per-level max when d, else the no-decision max (placement search / carry ticks)
      return r[1]
    end
  end
  ```
  Measured S89–S90: Hard's slowest decision 1.2–1.5 s, Normal's 1.5–1.6 s.
- **The staged terrain search** (S90). On its terrain turn the bot's ticks go: probe (`Geometry.probe_footprint`,
  **~1.3 s, one indivisible call**, ~1200 `Physics.cast`) → coarse lattice → fine lattice → validation slices of at most
  `TERRAIN_VALIDATION_BUDGET` (150) calls or `Bot.TERRAIN_SLICE_MS` (120 ms of `Bot._clock`). So the worst
  no-decision tick a driver should expect is the probe (~1.4 s measured), and an exhaustive no-spot search is ~55 short
  ticks (~30 s of `"searching"`). A spec stubs `Bot._clock`, never the `os` global. The engine re-probes every terrain
  drop in `Placement._handle_drop` (human drops too) — not the bot's cost. *S92: the probe is cached per piece per game
  (G48), so only a piece's FIRST probe costs ~1.3 s; a re-drop, the bot's search and `_repend_where_it_rests` re-pose
  the cached footprint (§7.bg).*
- **Trap: `EffectRegistry.has_skill` returns the skill's LEVEL (a number) or `false`, never `true`.** A check written
  `has_skill(uid, "Reload") == true` is always false — that is how the bot offered a second ranged shot under Reload in
  34 / 200 harness games (fixed S89). Test truthiness.
- ~~**Trap: a charge landing can validate and still have no line of effect to the target** ("Charge attack failed: no
  line of effect" after 2 AP are spent). The bot's `_charge_door_ok` now checks `Movement.has_loe_to_base` from the
  final landing (S91, every level); the engine's drag-charge door does not, so a human or scripted charge still can.~~
  *S92 (M5-own-1): fixed in the engine — `Movement.validate_charge_destination` clause 5 refuses the landing for every
  seat ("Invalid charge: no line of effect to <card> from the landing", no AP, snap back); the bot's own trace is gone
  (§7.bg).*
- **Bot delta:** the register's lookahead row (Undo is not a rewind) is answered by a model, not by rewinding: Hard's
  `Bot.attack_profile` classifies each d20 face from `{preview = true}` stat reads and never executes a candidate.
  Still a gap: no search beyond one ply; positional conditionals read at current positions; interactive mitigation
  (Protection, Distract, Persist), uncast swifts and splash are not modelled.

### 7.bg — Attentions, the charge LoE refusal, the probe cache, and the bot's new answers (S92, Stage 3 milestone 5, contracts G47 / G48)

- **Reading an attention** (RP-10, G48). Every "move it by hand" line now also raises `State.note_attention`. Read
  `State._attention_count` (monotonic — compare it before and after a drive; nothing clears it), `State._attention_last`
  (`{source, card, seat, class, believed, count}`) and `State._attention_log` (the last 10). `class` is `retry_failed`
  (a physical move retried three times — immediately, +1 s, +1 s — and still missed), `desync` (State and the table
  disagree, nothing retries) or `gave_up` (a decision give-up; `State._decision_gave_up*` as before). A retried miss is
  now reported **~2 s after** the effect resolved, not in the same exec — poll across execs.
- **Raising one from a driver** (to check the HUD or the bot's line): `State.note_attention({ source = "Driver", card =
  "Ward of Valcaris", class = "desync", believed = "in Red's discard pile" })`. It never throws and never rides a save.
  `State.on_attention` is the push hook (one function, a session property State.init keeps — the harness installs
  its own, so wrap rather than overwrite it in a live VM).
- **The HUD hint.** For 10 s (`UI_Engine.ATTENTION_HINT_SECONDS`) the hint line reads "Table check: <card> — <believed>"
  ("Engine check: …" for a give-up), at most 64 glyphs (`ATTENTION_HINT_MAX`; the card trimmed first). It then clears
  and the phase hint repaints. `State._attention_hint` is the text while it shows. Capture it inside the 10 s; a
  `UI.getAttribute` read is one exec late (`setAttribute` is async). A give-up of reason `clobbered` (another prompt
  took the slot) stays off the HUD on purpose.
- **The player charge refusal** (M5-own-1). A drag charge whose landing has no line of effect to the target prints
  "Invalid charge: no line of effect to <card> from the landing", snaps the standee back, spends no AP and re-prompts
  — the same refusal arm as every illegal charge drop. Oracle: `Movement.validate_charge_destination(uid, tid,
  dest).no_loe == true`. With two adjacent candidates, the pick prompt lists only those with a LoE-legal landing. A
  Frenzied unit whose only charges are no-LoE is not compelled (`Movement.can_charge_any` false) and may End.
  Probe point for a live capture: grid-search the predicate behind a thin tall wall (S64's `A_WALLED` shape).
- **The probe cache** (M5-own-2). `Geometry.probe_footprint(guid)` raycasts once per piece per game; later calls
  re-pose the stored shape with zero `Physics.cast`. Read `Geometry._footprint_cache[guid]` (`{sig, fp}`); a rescale or
  a model change changes `sig` and re-probes. Not cached: a piece tilted > 5°, a piece still loading its model.
  `Geometry.clear_footprint_cache()` empties it (`Placement.start()` does, every new game). A spec or a timing probe
  that wants the ~1.3 s cold cost must clear it first.
- **New bot answers to expect live** (G47 S92). At a bot seat, a driven bot now answers: the position slot of
  Cataclysmic Blast, Telekinesis, Trample Through, Dimension Breach and Answer the Call (from its plan's checked points
  — no centre guess); `action_select_skill_position` for Teleport / Overrun / Relocate; `soul_sacrifice` and `catalyst`
  on its own menu cast; `soul_tethering` / `_ally` / `_skill`; and the optional prompts (penance, sentinel, unleash,
  command_beast, convoke_fallen, necrophage, mystic_reverberation, salvage_pick, demand_confession_reveal / _answer,
  choice_of_malady, persist — always yes — damage_absorb, overwatch, distract, spell_immunity, divine_retribution,
  hammerhafts_heritage_draw, call_the_fallen, andravons_protection, calderas_fist, chaotic_impulse,
  liastrum_transmuter, the top / bottom picks). Several of these are raised at the bot seat **on the human's turn**
  (Sentinel, Overwatch, Protection …): the HUD shows the "thinking" banner for a tick or two before the bot answers.
- **What to read.** `Bot._answer_counts` (`{[tag] = n}` — each new answer delivered), `Bot._position_uses[pk][name]`
  (position answers sent, once per plan) and `Bot._position_resolved[pk][name]` (the cast / skill then resolved, from
  `on_spell_played` / `on_skill_used`), `Bot._cast_plan.point_plan` / `Bot._skill_plan` (the ranked points and which
  were tried), `Bot._attention_seen` (the last attention count the bot has reported). A new `retry_failed` / `desync`
  attention in a bot game prints one `[Bot] table check: <card> -- the engine believes <believed> (<class>). The bot
  keeps playing.` line; the bot does not stop.
- 🔴 **Trap: a driver that ticks the bot without `Bot.start` gets the UNDRIVEN behaviour.** The engine decides whether
  to prompt a bot seat by `State.bot_answers(pk)` = roster AND `State._bot_driving`, and `_bot_driving` is written only
  by `State.set_bot_driving` — `Bot.start` (true) and `Bot.stop` (false). A driver that marks `State.bot_players` and
  calls `Bot.tick()` by hand (or runs a `TestRunner` scenario with the loop stopped) sees every lifted prompt
  auto-declined (`State.bot_undriven`), the old pre-S92 behaviour — no Sentinel prompt, no Penance, Necrophage never
  queued, the automatic Soul Sacrifice payment. Call `Bot.start()` (or `State.set_bot_driving(true)` for a one-off
  probe, and put it back). `_bot_driving` survives `State.init` (a session property) and is never saved.
- **Payments inside a window stay automatic.** A bot is never prompted in a reaction window: `Spells.bot_may_ask(pk,
  card)` is true only for a driven bot's CHANNEL cast with `SpellsSwift.open_reaction_window()` nil. A swift ward the
  bot casts mid-window pays echo (no Catalyst, no sacrifice prompt), exactly as in S85.
- **Harness.** `python scripts/bot_match.py …` now prints "position casts / point skills: sent … resolved …", "new
  answers delivered (S92): …" and the attention total with the part beyond the headless sources. The fake world has no
  cards on the table, so some sources raise by construction and are reported apart: `HEADLESS_ATTENTION` = Relic claim,
  Relic return, Defeat, Necrophage, Caldera's Fist, Everlasting Heart, Deadly Bargain, Consume Carcass; the red lines
  `HEADLESS_RED` (Call the Fallen's "no deck object for") and `HEADLESS_RED_DOCK` (the dock-discard / banish misses,
  M5-ctl-8) are not health failures. A new headless-only source goes on these lists with a comment, never silently.
- **Bot delta:** the register's position-spell, Soul Sacrifice / Catalyst, Soul Tethering and optional-prompt gaps are
  closed. Still a gap: ~~legacies' and relic actives~~ (S93, §7.bh); Mind Harvest (its value is the opponent's hidden hand); Rush of
  Salvation and Landshift (reaction-only position slots); ~~knockback / pull distances (always 0)~~ (S93, §7.bh); class (b) attentions
  (the bot names them and plays on); the point-skill planners are rarely exercised (Teleport only on Umbral Cloak; the
  harness decks carry no Overrun / Relocate / Breach units).

### 7.bh — The bot uses its whole deck: items, relic / legacy verbs, push distances, the silent picks (S93, Stage 3 milestone 6, contract G47)

- **Relic / legacy verbs (M6-ctl-1).** A driver (or the bot) uses a relic active by resolving
  `State.resolve_decision({ action = "relic", relic_button = "fang_melee" })` on `action_choose_action`; the ids are
  the live `ActiveRelics.get_available(uid)` entries' `button_id`. Runefold: `{ action = "legacy", legacy_name =
  "Runefold Acquisition" }`. The HUD (`onRelicBtnNClick`, `onLegacyBtn1Click`) resolves the same verbs. An unknown
  id is refused with an amber line and the menu is raised again as a NEW decision — read `State.pending_decision`
  again, never the old handle.
- **Items at deploy (every level).** `Bot.equip_plan(pk)` lists `{item, target_id, score}`; the bot drops the card
  (`onObjectDrop(nil, card)`), clicks the standee and confirms. Live chat: "player2 equips <item> on <unit>".
  `Bot._answer_counts.m6_equip_<level>`. Hard spends only echo above its cheapest unit card in hand (M6-S4-1).
- **Push / pull.** Code keys `normal` / `hard` answer `knockback_decision` / `pull_decision` with the whole-inch distance (0..5)
  that scores best at `Movement.forced_move_stop`'s stop point (`Bot.M6_FORCED`: husk 10, reach 1, reach-kill 6,
  free an ally 3, ranged left engaged 2). The engine clamps any answer to `0..max_inches` for every seat.
- **The silent picks** (`Legacies.bot_essence_target`, `SpellsSwift.bot_enforce_discard`, `Events.bot_trigger_order`)
  are asked only while `State.bot_answers(pk)`; a test that never `Bot.start`s sees the old sorted defaults.
- **Counters count on acceptance** (`m6_relic:<name>`, `m6_runefold`, `m6_spell_recall`, `m6_reforge`,
  `m6_necromancy`, `m6_claim_other`, `m6_bid_<role>_<level>`, `m6_mulligan_<level>`, `m6_push`, `m6_pull`,
  `m6_*_diff`). A refused answer is not counted; M5's tags still count on delivery.
- **Seeding a relic for a live check:** `EffectRegistry.equip_attachment(uid, "Fang of the Damned")` on a bot unit
  at the action phase (S93 soak 3); say so in the handoff — it is a seeded condition.
- 🔴 **Trap (fixed S93): a game could not be SAVED after a Hazardous terrain check.** Terrain's `_blob_footprints`
  cache (S63) is a mixed table and TTS's JSON refuses it: `onSave` threw "cannot access field noKeyConversion of
  userdata<LuaObject>" on every autosave. The headless harness never saves, so 2000 harness games missed it and the
  first live soak found it. `State.serialize` now drops the cache. **A live soak should call `pcall(onSave)` in its
  poll** — soak 2 did, 51 / 51 true.
- **Trap (fixed S93): Frenzied could compel a charge no landing satisfied.** The "able to charge" test used a looser
  landing predicate than the charge door (an ally base touching a charger 1.02" from its target), so End was refused
  forever. `Movement.can_charge_any` now asks the door (`Movement.charge_door_landing`).
- **Harness method (S93):** same-seed runs share 50–70 % of their games, so a lever is judged by PAIRED gained / lost
  game counts against a run of the unchanged code, not by the headline rate. A 200-game Wilson lower bound of 72 needs
  ~78.5 %; two 200-game rates differ by noise of ~4 points.
- **Bot delta:** the register's relic-active, legacy, push-distance, mulligan, initiative-bid and silent-pick gaps are
  closed. Still a gap: Call / Swap Spellbound (excluded); Mind Harvest; Rush of Salvation / Landshift; class (b)
  attentions; key `hard`'s seeker-specific objective play (Griza / Liena lose most of key `hard`'s games against key
  `normal`).

### 7.bi — The move route preview: the drop's answer, before the drop (S97)

A human who lifts their activated unit in Move mode, or the granted ally of a granted move, now sees the route the
drop would take, drawn live (green / red / amber / grey, plus the HUD hint). See `docs/progress/phase_3i.md` §2.
- **Driving it:**
  1. `onObjectPickUp(color, standee)`.
  2. Carry it with `setPosition`.
  3. Read `Bridge._move_preview.result` (state / path / path_inches / max_inches / reason) and `.text` in a LATER exec.
  4. Finish with `onObjectDrop(color, standee)`.

  A scripted carry is never "held", and the preview does not need it to be.
- **Bot delta:** none needed, because a bot never lifts a standee. The parts are public, and a bot or a test asks the same
  questions directly:
  - `Phases.move_clamp_core(uid, dest, max_inches)`: the drop's clamps, with no side effects;
  - `Phases.action_gate_refusal(uid, action)`: Frenzied and Single Minded;
  - `Phases.move_ap_refusal()`: AP and the free move;
  - `Movement.validate_move(uid, dest, { no_search = true })` for a cheap check;
  - `{ node_cap = n }` for a bounded curve search.

### 7.bj — A charge or a shift as the granted action (S151, stage 2 session S-A)

Unstoppable Rush, Last Wail and Entrap the Mind (its first action) may charge or shift (owner ruling 2026-11-20,
game_rules.md 6.7; build in `docs/progress/phase_4a.md`). How to drive each from a script, and the delta:

- **The offer** is on the live `action_granted_ap_choose`: `context.charge_targets` (`{ target_id, dest }`, every enemy
  `Movement.charge_door_landing` accepts, with that landing) and `context.can_shift`. `context.ap_balance` is true only
  for Entrap the Mind (the prompt then re-raises with the AP left); every other grant ends after one action.
- **A charge:** `State.resolve_decision({ action = "charge", target_id = <id> })` (the engine landing), or with
  `destination = {x, y, z}` (a drop; clamped to 2xSPD). Destination only: the engine picks the one listed target in
  melee reach of it; two or more raise `action_granted_charge_pick` (answer `{ target_id }` or `"cancel"`).
- **A shift:** `State.resolve_decision({ action = "shift", destination = {x, y, z} })`. No free hits (6.5).
- **What a player's seat calls:** `onToggleChargeMode()` / `onToggleShiftMode()` (the "Charge (n)" / "Shift" buttons
  beside the granted prompt's text; they answer `charge_mode` / `shift_mode`, and the prompt comes back in that drag
  mode), `onDecisionBtn1()` (Back in a mode, End otherwise), the standee drop through `onObjectDrop(color, obj)`, a
  red mark in charge mode through `onUnitTargetClick(obj, color)`.
- **Traps:** a refused well-formed charge / shift (landing out of reach, obstacle on the line) is refunded and
  re-raised without counting, but the SAME answer refused a fourth time in one grant closes it. A drop while the pick
  is up is snapped back and ignored. A charge through a grant on the ACTIVE unit itself counts as its charge this
  activation (`charged_this_activation`, Frenzied discharged).
- **Bot delta:** the bot's answers (code key `hard`, the menu's Normal) exist (`granted charge <id>` with the engine landing, `granted shift`) but ship
  OFF (`Bot.TUNE.GRANTED_CHARGE` / `GRANTED_SHIFT` false, keys `granted_charge` / `granted_shift`): a bot seat never
  sends a granted charge or shift today. The test driver needs nothing the bot lacks: both send the same answer
  tables; only the mode toggles and the drag are seat-only, and the engine never needs them (a `{ action = "charge" }`
  answer works in any mode).

### 7.bk — A remote seat: a chat agent decides for a bot seat (S152, stage 2 session S-B)

Engine only; built in `docs/progress/phase_4b.md` (the audit of every `is_bot` read is there). How to drive it:

- **Arm:** `Bot.set_remote("player2", true)` (Blue only; Red is refused). The seat becomes a bot seat at level `hard`
  with Blue's vs-Bot mode on; `State.is_bot` stays true (dice, carries, drops, the click and camera guards), and
  `State.bot_picks` is false, so every silent bot pick (reactions, the quiet point, step swifts, Soul Sacrifice,
  Catalyst, Essence Burst, Enforce Balance, Convoke, Necrophage, Demand Confession, Triumvirate, the 14.4 order and side
  question) raises the human seat's prompt instead.
- **Receive:** `Bot.set_remote_sink(function(packet) ... end)` and `Bot.set_remote_options(fn(item) -> rows)` (both
  required: nothing is sent without either). Each item Blue owes that is not physical arrives once as `{ id, gen, seat,
  kind, type, stage, unit_id, options = { { code, label, kind, target, card, skill, x, z, value } }, refused, reason,
  refusals, final, stale_answer }`: copies only, never the decision's live context.
- **Answer:** `Bot.remote_answer(packet.id, packet.gen, { code = "2" })` or `{ value = "decline" }` /
  `{ value = { target_id = "<uid>" } }`; returns `ok, reason`, never throws. A die or the confirm of a carry never
  arrives (the bot does them).
- **Hand back:** `Bot.remote_take_over("player2")`: the bot plays Blue at `hard` for the rest of the game; one event
  `on_remote_seat_taken_over`.
- **Headless at scale:** `python scripts/bot_match.py --games N --a hard --b hard --b-remote` (and `--a-scripted` /
  `--b-scripted`); the summary's VIOLATIONS count is every bot chooser that fired for the remote seat (must be 0).
- **Traps:** a refused answer (bad shape, no such option, the same prompt raised again, nothing changed after
  `Bot.WATCH_TICKS` ticks) re-sends the same decision with `refused = true`; at `Bot.REMOTE_REFUSAL_CAP` it is `final`
  and only the take-over moves the game. A turn step (terrain / husk placement, arbitrate) and any prompt whose
  delivery carries a piece (`Bot.REMOTE_CODE_ONLY`: deploy place, bids, equips, swaps, the zone choice, push / pull,
  or a row with its own delivery) take codes only. A reload drops the sink (re-attach it) and bumps the generation: a
  pre-reload id or gen is stale. Disarming the seat (`Bot.set_seat(pk, false)`, the plain Clash button, any vs-Bot
  start) clears the flag; the HUD toggle on an agent seat is the take-over.
- **Bot delta:** the remote seat IS the delta made explicit: the physical half of a bot seat with the choices handed
  out. What a test driver papers over that an agent would need: the option list (S-C's view module), the value path
  for turn steps, and a reason text richer than the refusal word (the engine's chat line for a refused move).

### 7.bl — The agent seat's view, options and journal in the engine (S154, stage 2 session S-C)

Built in `docs/progress/phase_4d.md`. `lua/agent_view.lua` (global `AgentView`) is the headless console's view code,
moved, so the mod and the console show the agent the same text. How to drive it:

- **Install:** after `Bot.set_remote("player2", true)`, `AgentView.install("player2")` (the provider
  `AgentView.rows` and the journal). A packet's options are then the console's options, same order, same codes.
- **Read:** `AgentView.payload(packet)` in the sink: the decision text, the options with the packet's codes, the
  seat's view, and `events` (the journal since the last body). `AgentView.query({ op = "toward", unit = "M1",
  target = "E2" })` and the other console ops answer the agent's questions.
- **Answer:** codes as packet codes; a raw value through `AgentView.decode_value` (codes to unit ids) before
  `Bot.remote_answer`. A form option (`move X,Z`, `shift X,Z`) refuses its code and takes a value of its action, also
  at a menu the bot's spell row made code-only.
- **Traps:** the module is not in the build order yet (two source fences, phase_4d.md section 2); the journal sees
  nothing before its first `install` / `rows` after an Events reset; unit codes are not saved (a reload renumbers).
  Loading `scripts/agent_bridge/bridge.lua` replaces the global `AgentView` with a fresh copy (each load is fresh).
- **Bot delta:** the delivery mapping is the delta between the console and the table: the console answers a deploy
  point, a staging, a bid or a cast by value (no card or standee exists headless); the mod's rows carry the piece
  (`AgentView.place_deliver`, `stage_deliver`, `Bot._deliver_bid`, the cast capture, the equip drop). Each is
  unit-tested with spies; none is verified live yet (S-E).

### 7.bm — Pairing the agent seat and driving it by exec (S156, stage 2 session S-D)

Built in `docs/progress/phase_4f.md`. `lua/agent_link.lua` (global `AgentLink`) is the mod's only `WebRequest` user:
it posts each decision to the agent bridge on `http://127.0.0.1:8766` and long-polls for the answer. Not yet run
live; what follows is the driver as built and spec'd (`spec/s156_agent_link_spec.lua`).

- **The bridge first:** `python scripts/agent_bridge/cli.py serve --mod` (or `Session.start_mod_game()` from the MCP
  host, once mcp_server.py calls it). It prints `PAIRING CODE nnnnnn` on stdout and stderr and in the agent's next
  reply. `cli.py pair` issues a fresh code.
- **The menu, by exec:** Step 0 as usual up to the menu (`EngineMode.set_enabled(true)`), then the buttons' globals:
  `setupVsAgent(Player.getPlayers()[1])` (the Hard button: opens `engineAgentPanel`, asks the bridge for a code with
  `/pair_request`), `onAgentCodeChanged(nil, "123456")` (the InputField; non-digits dropped, six kept), `onAgentPair(nil)`
  (the Pair button: `POST /pair`). On success the link runs `Bot.setup_vs_bot(player, "hard")` (the chain's
  `Setup.start_standard`), `Bot.set_remote("player2", true)`, then `/hello`, `AgentView.install("player2")` and
  `Bot.set_remote_sink(AgentLink.sink)`; then the usual seekers / `onConfirmSeekers()`, the Decks screen (the
  agent's half shows the three STYLE icons, `DecksUI.choose("blue", "style_strategist")` and so on; Red's READY or
  `onConfirmDecks()` posts the style to the connector, `AgentLink.on_hard_style_ready`) / `setup_ready`. START THE
  GAME is held while `DecksUI.style_state()` reads `"pending"` (at most `DecksUI.STYLE_WAIT_S`, 20 s; then it is
  offered with a line saying the style was not taken).
  `onAgentCancel(nil)` closes the panel and drops the link (at the menu nothing was armed; a `/pair` in flight is
  dropped too). Fix round: the pairing refuses to start the game if another menu start ran meanwhile (the game
  epoch moved); another vs-Bot start, the plain Clash button or the engine switch cancels a pending agent start;
  the start turns the engine on itself. With two players seated the agent's panels and the agent toggle take Red's
  clicks only (`AgentLink.may_act`). After the end's `/bye` (or a switch's) the link is `off`: Hard pairs again.
- **Read state:** `AgentLink.state` (`off`, `unpaired`, `pairing`, `paired`, `lost`), `AgentLink.paired()`,
  `AgentLink.game_id`, `AgentLink.stats` (requests, polls, posts, answers, queries, refused), `#AgentLink.queue`,
  `AgentLink.poll_busy`, `AgentLink.reason` (the panel's line), `Bot.remote_status()` / `Bot.remote_wait_s()`.
  The token is a file-local of agent_link.lua: there is no way to read it from an exec, by design.
- **The 90 s popup:** shown by the 1 s pump (`AgentLink.pump()`) once `AgentLink.wait_s() >= 90` (the engine's
  `Bot.remote_wait_s()` minus the wait at the agent's last answer to the same item: an answer, refused or carried out,
  restarts the clock);
  `onAgentStuckWait(nil)` (Keep waiting: again 90 s later) and `onAgentStuckSwitch(nil)` (Switch to Normal:
  `Bot.remote_take_over("player2")`, one `/bye switched`, the poll stops). `onBotSeatToggle()` on an agent seat opens
  the same popup as a confirm (paired) or the pairing panel (not paired); it never switches by itself.
- **Faster than 90 s:** to capture the popup without waiting, set `Bot._remote.cur.ticks = 180` (90 s at 0.5 s per
  tick) and call `AgentLink.pump()`; the thinking line reads `Blue (Agent): no answer for 1:30`.
- **A reload:** `Bot.after_load` drops the token (`AgentLink.reset`) and, for an agent save, calls
  `AgentLink.after_load(bot_remote)`: state `unpaired`, the panel opens 60 frames later, `/pair_request` asks for a new
  code; nothing else is sent before Pair. After Pair, `/hello` carries the saved `bot_remote.game_id` and the
  waiting decision is re-sent with a new generation. A 401 or a poll reply `bye` (the bridge stopped) also drops the
  token and opens the panel with the reason.
- **Traps:** the mod port is fixed (8766, no host field anywhere); a bridge started after the panel opened has no
  live code until `/pair_request` or `cli.py pair`; a wrong code costs one of five tries, after which the bridge
  refuses every pairing until it restarts; the specs' `WebRequest` is a scripted fake (each request waits for an
  explicit reply), so whether TTS keeps a 20 s poll and a post in flight together is a live check (phase_4f.md).
- **Bot delta:** none new: the link only moves the packets S-B and S-C defined. What a driver can skip that a player
  cannot: typing the code (the InputField's `onValueChanged` is called directly) and seeing the popup (its text is
  set through `UI.setAttribute`, read it from the capture).
- **Measured live (live drive 1, 2026-11-21; phase_4f.md "Live drive 1"):** TTS's `WebRequest.custom` behaves as
  `AgentLink._read` assumes. A **refused connection** (no bridge on 8766) calls back with no response code: read as
  status 0, the panel's "no agent bridge answers on this computer" line (requests 2: `/pair_request` and `/pair`).
  A **4xx body reaches `text`**: the bridge's 403 `{tries_left}` became "wrong code, 4 tries left". **Two requests in
  flight together** (a held 20 s `/poll` and a `/decision` or `/delivered` post) both complete, and the game stays
  responsive meanwhile. Not yet driven: a reload mid-decision, the bridge stopped and restarted, a second agent game
  in one session, the cancel race, the popup on a real unit decision, a whole game.
- **What the HUD shows for the agent seat (S163, after that drive):** the badge reads `P2 Blue (Agent)` (`(Bot)`
  after a switch); the thinking line `Blue (Agent) is thinking... m:ss` shows only while Blue owes the step (its
  decision, or its own placement turn), never on Red's turn, and is replaced by the engine's own prompt the moment
  Blue is switched to the bot or the game ends; the setup hint reads `Blue (Agent) is placing terrain` / `... a husk`
  on Blue's turn. A remote seat's terrain-order (or tied-bid) d20 is rolled by the bot's door (a die is not a
  choice): chat shows `[Bot] Blue (Agent) rolls its d20 (TERRAIN ORDER): N` and `TERRAIN ORDER — Blue rolled N`,
  and the agent's events read `player2 (Blue) rolled N for terrain order` (Red's roll likewise).

### 7.bn — The Decks screen: what a driver papers over, what a bot needs (2026-12-27)

The Decks screen (`lua/decks_ui.lua`, design in `docs/decisions.md`) sits between Confirm Seekers and the unpack.
It is **panel state, not a decision**: nothing is raised while it waits (`DecksUI.stage == "choose"`), so a bot
loop that only answers `State.pending_decision` never sees it, and a driver that polls for a decision hangs.

- **A bot never presses anything here.** A bot or agent half is not a human half: it has no READY, and the human
  sets its deck (Easy / Normal: Official Box Deck, Malediction Stats or Male Lab pick, no Custom; the Hard agent: one of three STYLES). With
  no human half at all (bot against bot) `DecksUI.open` confirms at once with the defaults (both box decks, the
  agent's style Base, key `official`). So the unattended bot-vs-bot soak needs no Decks call, and the bot needs no Decks
  answer. Its first decision is still `setup_ready`, which it answers (`start_game`) only when it owns it:
  `State.setup_ready_owner()` names Red unless Red is a bot seat and Blue is not ("no bot or agent reveals the
  board for a human", owner 2026-12-27).
- **What a driver papers over:** `onConfirmDecks()` (`DecksUI.confirm_all`) Readies every human half on its
  current pick, i.e. it plays the human's READY clicks, and a Custom pick with no deck loaded plays Official
  instead of refusing. A real player cannot Ready an empty Custom half.
- **A seat that changes hands while the screen is up.** The halves' roles are read at open; `DecksUI.repaint()`
  re-reads them (the HUD's bot-seat toggle calls it through `UI_Engine.decks_follow_roster`, and every Decks
  click re-reads stale roles first, `DecksUI._fresh`), and when no human half is left it confirms. `Bot.set_seat`
  calls `DecksUI.repaint` too, so a bare `Bot.set_seat(pk, true)` from a driver repaints the screen (and confirms it
  when that left no human half); `scripts/workshop_release.py`'s `onConfirmDecks()` only while
  `DecksUI.stage == "choose"` still works either way.
- **The Hard agent's style** travels to the connector at the confirm (`AgentLink.on_hard_style_ready(style, seeker,
  deck)`, a `/setup` post), not at pairing. START THE GAME is held while `DecksUI.style_state()` reads
  `"pending"` (at most `DecksUI.STYLE_WAIT_S`, 20 s). A list that cannot be built falls back to the box deck, and the
  agent is told the deck it really plays (a second `on_hard_style_ready` from `Setup._replace_deck_if_asked`).
- **The deck a seat plays** is `State.players[pk].deck_source` (`kind` official / community / custom, `name`,
  `seeker`; saved). A custom list's cards are not recorded there (the agent's mirror reads `State.players`); the
  physical deck is what the setup scan reads, as before. Nothing in `lua/bot.lua` reads `deck_source`: the bot
  plays whatever deck the scan finds.
- **The headless harness skips the screen on purpose** (`scripts/bot_match/game.lua` loads `deck_build` but not
  `decks_ui`, so `Setup.decks_screen_wanted()` is false there): a harness game seeds its decks directly and never
  exercises this path. Only a live game or a spec (s351, s352, s354) does.

## 8. The UI action reference — every entry point, phase by phase

### 8.1 The rule, and what breaking it cost

🔴 **Call the GLOBAL that the button or the TTS event calls. Never the internal engine function.**

The globals are the contract. The internals are not — they are the second half of a call, and the
first half is where the UI side effects live. `Setup.commit_start_game()` advances the engine
perfectly well, and skipping the confirm (`Setup.confirm_decks()` since 2026-12-27; `Setup.confirm_seeker_selection()`
before, and still on the old path) skips `Bridge.spawn_pile_labels()` and `Setup.unpack_deck_box()`, and skipping
Start's `Setup.reveal_board()` skips `UI_Engine.show()` — so the HUD is
hidden, both decks are empty and the mod's menus are still up. **That one substitution cost most of
S27 and produced three written-up findings that were all false** (§4.0, Step 0). Everything below is
named at the layer a player actually touches.

Two corollaries that follow from the same rule and are easy to miss:

- **`UI_Decision.resolve(choice)` (`ui.lua:1672`) is the button's resolver;
  `State.resolve_decision(choice)` (`state.lua:815`) is the engine's.** The former calls
  `UI_Decision.hide()`, clears both bid-zone highlights and calls `Bridge.clear_unit_buttons()`
  *before* forwarding to the latter. Drive through `State.resolve_decision` and the engine advances
  correctly while stale Target buttons stay painted on standees and the previous prompt's panel is
  never torn down. It is not wrong, but the table will not match the state — and the next screenshot
  you take will show buttons for a decision that no longer exists. 📖
- **`onDecisionBtn1()` with no argument is safe in hot-seat and only in hot-seat.** The gate is
  `_prompt_owner_ok` (`ui.lua:1054`), which returns `true` immediately when `State.hot_seat ~= false`.
  In online play (`hot_seat == false`) a click whose colour does not match the prompt owner is
  silently dropped, so pass `{ color = "Red" }` / `{ color = "Blue" }` matching
  `UI_Decision.get_seat_badge()`'s seat. 📖

**Confidence markers used in every table below.** A future session must be able to tell these apart:

| Mark | Meaning |
|---|---|
| ✅ **VERIFIED LIVE** | driven against the running game on 2026-08-14 (S27) and the result observed |
| 📖 **READ IN SOURCE** | the global exists at the cited file:line and the path was traced by reading it — **not executed** |
| ❓ **UNVERIFIED** | named in source but the behaviour, the answer shape, or the reachability is a guess. Treat as a lead, not an API |

⚠️ **These are not §2's marks.** §2's driver table uses ✅ / ⚠️ on a different axis entirely — *does this row meet the bot standard, or am I substituting judgement a bot does not have* (§7). A row can be ✅ there and 📖 here, or the reverse. In §8 the marks say one thing only: **was this executed against a live game, or only read.**

Every row cites a file:line. If something you need is not here, it is not because it was omitted for
brevity — it is because it was not found. Say so in the handoff rather than inventing a plausible
name; a catalogue entry that nil-indexes is worse than a gap, because the next session blames the
engine.

### 8.2 The global registry

#### 8.2.1 TTS engine events — `lua/main.lua`

These are called by TTS itself, not by a button. Driving one *is* simulating the physical act.

| Global | Line | Fires when | Notes |
|---|---|---|---|
| `onLoad(saved_data)` | `main.lua:118` | save loads | installs the XmlUI (`UI.setXml` at `main.lua:196`, base XML + `UI_Engine.get_xml()` + `UI_Decision.get_xml()`) 📖 |
| `onSave()` | `main.lua:498` | TTS autosaves | `JSON.encode(State.serialize())` 📖 |
| `onChat(message, player)` | `main.lua:507` | any chat line | routes to `DebugOverlay.handle_chat`; returns `false` to swallow the line. This is the `!give` hook 📖 |
| `onObjectPickUp(colour, obj)` | `main.lua:853` | a player lifts anything | caches pickup position for the deploy-phase snap-back 📖 |
| `onObjectDrop(colour, obj)` | `main.lua:955` | a player releases anything | **the single busiest entry point in the game** — see §8.2.6. ⚠️ The S27 run drove the *skip* path, never a drop; its own row 5b says so 📖 |
| `onObjectRandomize(obj, colour)` | `main.lua:1036` | right-click → Randomize | → `Combat._on_die_settled` (§8.8) 📖 |
| `onObjectEnterZone(zone, obj)` | `main.lua:1635` | an object enters a scripting zone | **this is the bid**, and nothing else uses it (§8.5) ✅ |
| `onPlayerChangeColor(colour)` | `ui.lua:1316` | seat change | recomputes `State.hot_seat` 📖 |
| `onPlayerConnect(player)` | `ui.lua:1324` | join | same 📖 |
| `onPlayerDisconnect(player)` | `ui.lua:1332` | leave | same 📖 |

#### 8.2.2 The mod's own menu — `lua/setup_compat.lua`

> 🔴 **Superseded by S95 (2026-11-08); the table below is pre-S95.** The author's Global now ships verbatim beside the engine, and `EngineMode` (`lua/engine_mode.lua`, routing table `EngineMode.ROUTES`) decides who answers each of these names:
> - With the **Rules engine switch off** (the default), every name runs the author's real code: Allegiance, Nemesis, Dominion, Precon and Intro are real modes again, and `setupVeteran` is the author's hand-played Clash.
> - With it **on**, `setupVeteran`, the deck spawners, the play-again trio and `onObjectEnterZone` go to the engine.
> - A non-Clash mode button turns the switch off first.
> - A driver must call `EngineMode.set_enabled(true)` before `setupVeteran`.
>
> The record is in `docs/progress/phase_3g.md`.

These 21 names + `onPreconSelection` are **exactly** the set the mod's base XmlUI references; read
straight out of `Saves/TS_Save_1.json`'s 18,708-char `XmlUI` field, so the list is complete by
construction rather than by grep luck. They are defined by **our** engine, not by the mod — the mod
supplies the XML, `setup_compat.lua` supplies the Lua.

🔴 **Only three of them do anything.** `setupVeteran` is the whole game-mode surface:

| Global | Line | What it does |
|---|---|---|
| `setupVeteran(...)` | `setup_compat.lua:48` | → `Setup.start_standard()` (`setup.lua:175`). **The only working game mode.** Its parameters are ignored entirely — the signature is `function setupVeteran()`, so `setupVeteran(Player.getPlayers()[1], "", "startPrecon")` and `setupVeteran()` are the same call ✅ |
| `showDeckSpawner(player)` | `setup_compat.lua:92` | → `Setup.show_deck_spawner(player.color)`; needs a real `player` with `.color` 📖 |
| `hideSplash` / `closeMainMenuMenu` / `hideTooltip` / `cancelPlayAgain` / `cancelSoloPlay` | `10` / `14` / `18` / `108` / `116` | pure `UI.hide`/`UI.setAttribute` panel dismissal 📖 |
| `setupAllegiance` `setupNemesis` `setupDominion` `setupPrecon` `setupIntroCheck` `preconSelection` `endRound` `nextDialogBox` `skipDialogBox` `confirmSoloPlay` `learnRules` `learnTTS` | `52` `56` `64` `68` `40` `44` `80` `84` `88` `112` `121` `125` | **stubs.** Each calls `_stub(name)` (`setup_compat.lua:36`), which prints `"[Engine] <name> — not yet implemented"` in amber and returns. They change no state ✅ (read in source; the amber line is the whole behaviour) |
| 🔴 `playAgain` `confirmPlayAgain` | `129` `145` | **NO LONGER STUBS — as of S35 (2026-09-06) these are real and `confirmPlayAgain` DESTROYS THE GAME IN PROGRESS.** `playAgain()` opens the confirm dialog; `confirmPlayAgain()` calls `Setup.reset_for_new_game()`, hides the engine HUD and re-shows `mainMenu`. **Do not call either to probe that the bridge reaches a global** — the standard "call the ✅ no-ops once to confirm inertness" bootstrap fires this one, it returns cleanly with a *green* chat line, and every unit id you were holding is now dangling. Audit row `CA-9` |
| `onPreconSelection()` | `setup_compat.lua:72` | deliberate no-op (dropdown `onValueChanged`) 📖 |

⚠️ **Correction to the S27 verified table**, which listed "Also `setupAllegiance`, `setupNemesis`,
`setupDominion`, `setupPrecon`" beside `setupVeteran` as though they were alternative modes. They are
not modes; they are stubs. A driver that calls `setupPrecon()` gets an amber chat line and a main
menu that never goes away, and the *next* step (`onSeekerRed_*`) then appears to fail. `setupDominion`
is a real mod feature (3–4 player free-for-all, added by the 2026-08-02 Workshop update) that this
1v1 engine deliberately does not implement.

#### 8.2.3 The seeker panel — `lua/setup.lua`

The panel is XML built at runtime by `Setup.init_ui()` (`setup.lua:560`; the `onClick=` literals are at
`setup.lua:615`, `:628`, `:652`, `:662`, `:676`). ⚠️ **The globals themselves do NOT depend on that
panel** — `onSeekerRed_*` / `onSeekerBlue_*` are written into `_G` at FILE SCOPE (`setup.lua:1497-1512`),
i.e. at onLoad. `Setup.init_ui()` builds the XML, not the handlers, and `Setup.select_seeker`
(`setup.lua:693`) only writes `seeker_selection` and a `UI.setAttribute`. So calling one before the
panel is up is harmless rather than impossible — you still want `setupVeteran()` first, because that
is what dismisses `mainMenu` and puts the player in the state the selection belongs to.

| Global | Line | Notes |
|---|---|---|
| `onSeekerRed_<key>()` / `onSeekerBlue_<key>()` | generated at `setup.lua:1498` / `:1501` | → `Setup.select_seeker("red"\|"blue", key)`. **Keys** (`SEEKER_LIST`): `sigrith auric thundersteps ingor nartak vorendal morrida polinore londriel jonru griza liena` ✅ |
| `onSeekerRed_none()` / `onSeekerBlue_none()` | `setup.lua` (file scope) | "Skip" — that seat uses the Deck Importer instead, and therefore **never calls `unpack_deck_box`**, so it gets no standees (§2, "Getting a model onto the table"). Since 2026-12-27 the panel has no tile for it (the Decks screen's Custom replaces it); the globals stay for old drivers, and a seat on `none` takes the old path with no Decks screen 📖 |
| `onConfirmSeekers()` | `setup.lua` (file scope) | the green **START GAME** button on the seeker panel (id `seekerConfirm`). → `Setup.open_decks()` (the Decks screen, §8.2.3b) when `Setup.decks_screen_wanted()`; else `Setup.confirm_seeker_selection()` (the old unpack, **ASYNC**) 📖 |
| `onChooseDeploymentZone_1..4(_, player_colour)` | `setup.lua:1563` `:1567` `:1571` `:1575` | 3D corner buttons on the battlefield (`click_function` set at `setup.lua:341`). `createButton` signature, so the **colour is the second argument** — `onChooseDeploymentZone_1(nil, "Blue")` ✅ |

⚠️ **Two different buttons are both labelled "START GAME"** — this one (the seeker panel's, which
opens the Decks screen; on the old path it begins the physical unpack) and the `setup_ready` answer
(the Decks panel's START THE GAME; on the old path the HUD's prompt button), which boots
`Setup.commit_start_game`. They are never on screen together, but they read identically out loud.
`game_sequence.md` §1 covers it.

#### 8.2.3b The Decks screen and the Deck Analyser — `lua/decks_ui.lua`, `lua/analyser_ui.lua` (2026-12-27)

XmlUI `onClick`s, so TTS calls them as `(player, value, id)`. Online (`State.hot_seat == false`) a colour clicks
only in its own half; on a bot or agent half the other seat's colour clicks (`DecksUI.can_click`); a call with no
`player` (a script) always may. Written from the code and specs (s351, s352, s353, s354), not yet driven live.

| Global | Panel element | Does |
|---|---|---|
| `onDecksIcon_<Red\|Blue>_<1..4>(player)` | the round icons of a half | → `DecksUI.click_icon`: human half 1 Official Box Deck, 2 Malediction Stats, 3 Male Lab pick, 4 Custom (S407: Male Lab in Top ranked's place, after Malediction Stats, owner's final order 2026-12-29; S394: Custom was 3); bot half 1 Official Box Deck, 2 Malediction Stats, 3 Male Lab pick (greyed while it is the Malediction Stats list); agent half 1 Base, 2 Strategist (Malediction Stats), 3 Strategist (Male Lab pick). No popups on the icons: under every half's row the chosen icon's credit badges show in `engineDecksBadges_<Cap>` (words `engineDecksBadgeWord_<Cap>_<group>`, badges `engineDecksBadge_<Cap>_<group>_<key>`, each with a declared hover text above it; `DecksUI.badges_of(side_state, icon)`); the row's link to its icon is `engineDecksLinkBand_<Cap>` with `engineDecksLinkTab_<Cap>` or `engineDecksLinkLine_<Cap>` by `DecksUI.BADGE_LINK` ("tab" | "line", read at paint: set it, then reopen the screen or repaint) (`DecksUI.ROLE_ICONS`; S407: the styles are the agent half's icons, the `onDecksStyle_*` pills are gone; `DecksUI.click_style(side, n, color)` stays for drivers). An older caller's key `ranked` is taken as `malelab`. A greyed icon (no list for that Seeker) changes nothing. Engine call without the gate: `DecksUI.choose(side, key)` |
| `onDecksUrl_<Cap>(player, value)` / `onDecksLoadUrl_<Cap>(player)` | the Custom link row | the deck-builder link, then LOAD (`DeckBuild.fetch_import`, a `WebRequest`; a deck of another Seeker switches the half to it; a refusal is said on the half's status line, online only "refused" there and the reason in the owner's chat) |
| `onDecksCardHover_<Cap>` / `onDecksCardHoverEnd_<Cap>` | a wall card | the enlarged card, per viewer colour online |
| `onDecksReadyRed(player)` / `onDecksReadyBlue(player)` | READY of a human half | toggles Ready; the last human Ready confirms (`DecksUI.confirm` → `Setup.confirm_decks`). A Custom pick with no deck loaded refuses |
| `onConfirmDecks()` | — (drivers and the harness) | every human half Ready on its current pick, then confirm (`DecksUI.confirm_all`). Returns false when the screen is not choosing any more; read `DecksUI.stage` |
| `onDecksStart(player)` | START THE GAME (`engineDecksStartBtn`) | answers `setup_ready` (`DecksUI.click_start`); refused for a non-seat colour online, and while a Hard style is still pending |
| `onLandingAnalyser(player)` | the main menu's Deck Analyser card (`lua/ui.lua`) | → `AnalyserUI.start`: the connector pairing panel, then the analyser screen (no game starts) |
| `onAnalyserIcon_Counter_<1..3>`, `onAnalyserMode_<1\|2>`, `onAnalyserSeeker_<1..12>`, `onAnalyserPlus_<1..3>`, `onAnalyserPoolClick`, `onAnalyserTileClick`, `onAnalyserUseDeck`, `onAnalyserEdit`, `onAnalyserUrl` / `onAnalyserLoadUrl`, `onAnalyserCardHover_<Cap>`, `onAnalyserAction_<1..4>`, `onAnalyserBack` | the Workshop's columns | the counter's icons (1 Built counter, 2 the candidate Seeker's Malediction Stats list, 3 its top-ranked malediction.gg list; owner 2026-12-29: `AnalyserUI.ICONS.counter` = `counter_built`, `mstats`, `counter_mgg`, choices `built` / `community` / `ranked`; a list that is the Seeker's Male Lab pick is painted with the Male Lab icon, `AnalyserUI._slot_look`; the badge row is `engineAnalyserBadges_Counter` / `engineAnalyserBadge_Counter_<group>_<key>`, `AnalyserUI._counter_badges(choice)`; the Built counter pulses while `AnalyserUI.building()`, read `AnalyserUI._pulse_on`; a built counter is kept, `stale`, across a change of your deck), your deck's two ways (1 Import by link, 2 Build here), the builder, the buttons (1 Play vs Normal Bot, 2 Play vs Hard Bot (agent), 3 Apply changes, 4 Build another counter), BACK to the main menu. S400: the two Play buttons start the test game (below) |

Read state with `DecksUI.stage` (`nil` / `"choose"` / `"loading"` / `"start"`), `DecksUI.sides.<red|blue>` (`seeker`,
`role`, `choice`, `style`, `ready`, `status`), `DecksUI.choice_of(side)`, `State.players[pk].deck_source` (saved) and
`State.decks_stage` (`"loading"` from the confirm to Start, then `"done"`; saved).

**Driving the Decks screen with a real mouse (measured live on TTS 2.0, 2026-12-28).**

- Hover needs relative mouse motion. `SetCursorPos` moves the pointer on screen, but the game's XmlUI does not see
  it: `onMouseEnter` never fires and the enlarged card stays hidden, while a click at the new spot still works. Move
  with relative `mouse_event(MOUSEEVENTF_MOVE, dx, dy)` steps toward the target.
- With a 1920x1080 window the half's icons sit at y 273: x 416 / 586 / 756 on Red's half and 1164 / 1334 / 1504 on
  Blue's; READY is at (858, 889) and (1606, 889); START THE GAME at (960, 573).
- TTS 2.0 holds a mod's first request to a new destination until the host allows it in the game's Permissions panel
  (shield icon, bottom left). That covers a Custom deck's LOAD (malediction.gg) and the connector pairing
  (127.0.0.1). The callback does not run meanwhile. After `DecksUI.PERMISSION_HINT_S` (3 s) the Decks panel steps
  aside for a small wait card (`engineDecksWait`, "Back to decks" = `onDecksWaitBack`), because TTS draws its own
  panels under the mod's XmlUI and the Decks panel covers the Allow buttons. A reply or the 20 s timeout brings the
  panel back. The Allow click is the host's: a driver must not press it.
  The Deck Analyser's link row does the same with its own card (`engineAnalyserWait`, "Back to analyser" =
  `onAnalyserWaitBack`).
  **S410 (2026-12-30) changed this; from the code and spec s410, not yet driven live.** The wait is 1.5 s and the card
  shows only while the address has not answered this load. A probe goes out BEFORE any LOAD: picking Custom on a
  human half (`DecksUI.choose(side, "custom")`) or opening the Deck Workshop sends one GET to
  `DeckBuild.PROBE_URL` (malediction.gg's deck API, no deck code), and the pairing panel's `/pair_request` is the
  connector's probe. So a driver on a fresh load should expect the card ~1.5 s after Custom or after the Workshop
  opens, before it types a link; read `DeckBuild.host_answered("malediction.gg")` / `AgentLink.host_ok`. While
  pending no timeout counts: a LOAD or a Pair pressed before Allow waits (no 20 s failure) and goes on by itself once
  Allow is clicked. Once the address has answered there is no card at all, and the 20 s timeout is a real failure.
  Measured 2026-12-28 with the owner's yes for that session: "Allow for This Mod" is asked once per destination and
  is kept across reloads of the same save. After it, a real pairing completes (code typed into the panel), the
  connector takes the Hard style (`DecksUI.style_state()` = `"ok"`), Start raises `agent_plan` with the "preparing
  its setup plan" banner and no terrain prompt, a Custom LOAD imports 30 cards and switches the Seeker, and the
  Deck Analyser opens after one pairing and again without the panel for the rest of the session.
- Driving the game's own panels with the CLI: `tts menu inspect --query "<label>"` then `menu act <id> activate`
  with that snapshot and revision. The Permissions panel collapses by itself after a few seconds, so open it and
  press the button in one go; a plain `menu inspect --limit 200` can miss its buttons.
- The official deck builder page (malediction.gg/play-network/decks) lists public decks; their share ids work in
  the JSON link `https://malediction.gg/wp-json/malediction/v1/deck/<id>/tts`.

**Driving a Deck Workshop test game (S400; from the code and spec s400, not yet driven live).** The globals a
player's buttons call, in order. Each is its own exec where a reply is awaited.

0. S416 to S422 (2026-12-31), read with the steps below: not paired, the menu card first raises a question
   ("Pair with Claude" / "Continue without"); a loaded deck is analysed only on the "Analyse deck & build counter"
   button; pairing for the Workshop raises TWO permission requests in one panel visit (the connector's local address
   and malediction.gg), a Hard game's pairing one; unpaired, the test game is against the Normal bot. The deck option
   once called "Male Lab pick" reads "Recommended" on screen (its key stays `malelab`), and the Hard half chooses
   deck and play style apart (`DecksUI.click_style`). Real-mouse clicks on TTS 2.0 buttons need about 1.5 s of hover.
1. Engine on and the Workshop: `EngineMode.set_enabled(true)`, then `onLandingAnalyser(Player.getPlayers()[1])` →
   `AnalyserUI.start`: the pairing panel (`AgentLink.open_panel("analysis")`; pair with the code as for Hard:
   `onAgentCodeChanged(p, "<code>")`, `onAgentPair(p)`), and once paired AgentLink opens the Workshop itself. Paired
   already this session: the Workshop opens at once. Read `AnalyserUI.is_open`.
2. Your deck, by link: `onAnalyserUrl(p, "<malediction.gg JSON link>")`, `onAnalyserLoadUrl(p)` (a `WebRequest`;
   poll `AnalyserUI.loaded()`). Or built: `onAnalyserMode_2(p)`, `onAnalyserSeeker_<i>(p)` (i in
   `AnalyserUI.SEEKERS`), `onAnalyserPlus_<1..3>(p)` (that rank's pool), `onAnalyserPoolClick(p, "-1",
   "engineAnalyserPool_<j>")` per copy (`"-2"` takes one out), then USE THIS DECK = `onAnalyserUseDeck(p)`. A script
   may also set `AnalyserUI.build.cards` and call `AnalyserUI.use_build(color)`.
3. The deck in use (an import, USE THIS DECK, Apply changes; never a builder click) bumps `AnalyserUI.version`;
   `AnalyserUI.ASK_DELAY_S` (1.5 s) later the agent is asked (`AgentLink.workshop_ask`; `AgentLink.ws` holds the
   request). Its answer: `AnalyserUI.agent` (`state`, `analysis`) and `AnalyserUI.built_counter`.
4. Another counter: `onAnalyserAction_4(p)` (the next candidate, wrapping; `AnalyserUI.counter_skip`), or an icon
   `onAnalyserIcon_Counter_<1..3>(p)` (1 the agent's built counter, once it gave one). Read
   `AnalyserUI.choice_of("counter")`.
5. Play: `onAnalyserAction_1(p)` (vs Normal) or `onAnalyserAction_2(p)` (vs Hard, the paired agent) →
   `AnalyserUI.play` → `WorkshopPlay.start(level, AnalyserUI.mine_for_play(), AnalyserUI.counter_for_play(),
   color)`. A refusal leaves the Workshop open with the reason on its status line (`engineAnalyserStatus`). Else, in
   one call: the Workshop closes (its link request cancelled), the menu's start runs (Normal:
   `EngineMode.set_enabled(true)` + `Bot.setup_vs_bot(player, "hard", true)`, the menu's `setupVsBotHard`; Hard:
   `AgentLink.reuse_start(color)`, the menu's `setupVsAgent` on a kept pairing), both Seekers are picked
   (`Setup.select_seeker`), `Setup.open_decks()` opens the Decks screen and `DecksUI.preset` locks both halves (hint
   "Deck Workshop test game"; `DecksUI.sides.<side>.locked` / `.preset`). Read `WorkshopPlay.last`.
6. READY: `onDecksReadyRed(p)` → `DecksUI.confirm` (Hard: the agent is told its deck with the style
   `DecksUI.counter_style(AnalyserUI.counter_for_play())` picks, S409: a Malediction Stats counter as `mstats` + that
   list's name, a top-ranked one as `malelab` when it is the Male Lab pick (`counter_for_play().pick`) else `official`,
   + `{kind="ranked", name}`; the built counter as `mstats` / `malelab` / `strategist` by its base list
   (`AnalyserUI.built_counter.based_kind`, `.based_pick`) + `{kind="custom", name="Built counter", built=true, cards,
   base, uses, why}`; `WorkshopPlay.last.counter.style` and `DecksUI.sides.blue.style` hold it) → `Setup.confirm_decks`
   → the loading bar. Poll
   `DecksUI.stage == "start"` and `State.pending_decision.type == "setup_ready"`.
7. Start: `onDecksStart(p)` (`DecksUI.click_start`). The game then runs as any vs-Bot / Hard game.

Traps: the locked halves refuse every icon, pill and LOAD (`DecksUI.choose` returns false), so a driver that picks
icons there sees nothing change; that is the design. The Hard chat line printed by `AgentLink._on_paired` still says
"Pick Red's seeker" although the Workshop picked both; the Workshop's own line follows it. `WorkshopPlay.start` with
the engine off still works (it switches it on, as the menu's buttons do).

#### 8.2.4 The engine HUD — `lua/ui.lua`

Every one of these is an XmlUI `onClick`, so TTS invokes them as `(player, value, id)` — **the
clicking `Player` instance first**, not the `(obj, colour, alt)` shape `createButton` uses. Mixing the
two up is a silent no-op, because `player.color` on an object is `nil` and the owner gate then reads a
nil colour.

| Global(s) | Line | Panel | Resolves |
|---|---|---|---|
| `onDecisionBtn1(player)` | `ui.lua:4823` | `enginePromptBtn1` | **the universal green button.** Dispatch order matters — see §8.2.5 ✅ |
| `onDecisionBtn2(player)` | `ui.lua:4913` | `enginePromptBtn2` | the universal red button ✅ |
| `onSkillBtn1Click`…`onSkillBtn6Click` | `ui.lua:4999`–`5014` | `engineSkills` | `{ action = "skill", skill_name = <slot> }` on `action_choose_action` **or** `action_granted_ap_choose` 📖 |
| `onSkillsToggle()` | `ui.lua:5022` | | expand/collapse the skills panel 📖 |
| `onRelicBtn1Click`…`onRelicBtn4Click` | `ui.lua:5081`–`5090` | `engineActiveRelics` | ~~does **not** resolve — clears the decision and calls `Phases._prompt_relic_attack_target` / `_prompt_relic_spell_pick` / `_prompt_relic_swap` directly~~ *S93: resolves `{ action = "relic", relic_button = <id> }` on `action_choose_action` (`Phases._action_relic`, M6-ctl-1); the legacy buttons resolve `{ action = "legacy", legacy_name = <name> }`* 📖 |
| `onRelicsToggle()` | `ui.lua:5095` | | expand/collapse 📖 |
| `onSpellPickBtn1Click`…`6` | `ui.lua:5123`–`5138` | `engineSpellPick` | `{ spell_name = … }` on `action_use_spelleater` 📖 |
| `onSwiftReactionBtn1Click`…`6` | `ui.lua:5196`–`5211` | `engineSwiftReaction` | `{ card_name = … }` for **any** type in `CARD_PICK_TYPES`, not just `swift_reaction`. ⚠️ The literal at `ui.lua:2086` holds ONE entry (`{ swift_reaction = true }`); the table is **mutated** at `ui.lua:2230` by `_show_card_pick_panel`, which is why the claim holds. Grep 2086 alone and you will conclude this doc is wrong. A click resolving the `_CARD_PICK_MORE` sentinel pages instead of resolving 📖 |
| `onKnockbackBtn0Click`…`5` | `ui.lua:5240`–`5255` | `engineKnockback` | the bare integer distance, on `knockback_decision` or `pull_decision`. **Btn0 = decline (0)** 📖 |
| `onDiscardPickBtn1Click`…`6` | `ui.lua:5296`–`5311` | `engineDiscardPick` | `{ choice = name, from_player = … }` on `action_select_skill_discard_spell` / `…_reforge_item` / `…_necromancy` 📖 |
| `onSwiftPromptsToggle(player)` | `ui.lua` | `engineReactionToggleBtn` | **S32.** Flips `State.players[<clicking seat>].swift_prompts` and repaints the label FROM STATE. Never resolves a decision. ⚠️ Flips the CLICKER's seat only, although the label shows both; an unattributable colour changes nothing and says so. Engine entry point: `UI_Engine.toggle_swift_prompts(player_key)` ✅ |
| `onGameOverDismiss()` | `ui.lua:5496` | `gameOverOverlay` | hides the overlay. Cosmetic only 📖 |
| `onToggleChargeMode()` | `main.lua:1456` | `enginePromptModeCharge` | toggles `Phases._action_mode`, refuses below 2 AP 📖 |
| `onToggleShiftMode()` | `main.lua:1594` | `enginePromptModeShift` | same, `Phases._action_mode = "shift"` 📖 |

#### 8.2.5 🔴 `onDecisionBtn1`'s dispatch order — read this before assuming a button is broken

`onDecisionBtn1` is **not** a thin wrapper over `DECISION_BTN_CHOICES`. It runs six guards first, in
this exact order (`ui.lua:4834-4865`), and the first one that matches wins:

1. `UI_Decision._placement_pending` → `resolve_placement_confirm("confirm")`
2. an active **terrain** stage → `UI_Decision.on_skip_terrain_click(pk)`. Exact predicate
   (`ui.lua:4839-4845`): `stage ~= "done" **and stage ~= "husks"** and _activated`. ⚠️ The husk
   exclusion matters: **during the husk stage btn1 is NOT Skip rest** (husks are not skippable, all
   four go down). The seat is taken from `State.placement.turn` (`ui.lua:4846`), **not** from the
   colour you pass — the colour only feeds `_prompt_owner_ok`. So Red-then-Blue works because the
   turn flips between calls, not because you named the seats; poll the stage, do not count calls.
3. `is_bid_confirm_active()` → `resolve_bid_confirm("confirm")`
4. `is_deploy_confirm_active()` → `resolve_deploy_confirm("confirm")`
5. `is_place_confirm_active()` → `resolve_place_confirm("confirm")`
6. `is_equip_confirm_active()` → `resolve_equip_confirm("confirm")`
7. …only then `DECISION_BTN_CHOICES[d.type][1]` (`ui.lua:2378`)

**There are FIVE confirm dialogs, not three.** §4's table lists terrain, bid and deploy-standee;
`deploy_confirm` (the unit *card* drop) and `equip_confirm` are the two it omits. All five are module
locals with a matching `is_*_confirm_active()` predicate, and a latched one **swallows your next
`onDecisionBtn1`** — which is exactly the failure §4 already documents for
`Placement.cancel_pending()` not clearing `_placement_pending`. Before concluding a HUD button did
nothing, print all six predicates:

```lua
return string.format("placement=%s bid=%s deploy=%s place=%s equip=%s pending=%s",
    tostring(UI_Decision._placement_pending ~= nil),
    tostring(UI_Decision.is_bid_confirm_active()),
    tostring(UI_Decision.is_deploy_confirm_active()),
    tostring(UI_Decision.is_place_confirm_active()),
    tostring(UI_Decision.is_equip_confirm_active()),
    tostring(State.pending_decision and State.pending_decision.type))
```

`onDecisionBtn2` (`ui.lua:4913`) runs the same five confirm guards with `"cancel"`, **but not the
terrain-skip guard** — so during a terrain stage btn2 falls straight through to
`DECISION_BTN_CHOICES`, which has no entry, and is a dead button by design. 📖

#### 8.2.6 3D object buttons — painted by `bridge.lua`, handled in `main.lua`

These are `createButton` handlers: `(obj, colour, alt)`. **The object is the first argument**, and it
must be the standee/card the button is painted on, because every handler starts with
`Bridge.find_unit_by_guid(obj.getGUID())`.

| Global | Line | Painted by | Live when |
|---|---|---|---|
| `onUnitActivateClick(obj)` | `main.lua:1050` | `Bridge.show_activate_buttons` (`bridge.lua:6071`, fn name at `:6077`) | `action_select_unit` only; also gates on `State.current_phase == "action"` and unit ownership 📖 |
| `onUnitTargetClick(obj)` | `main.lua:1081` | `Bridge.show_attack_target_buttons` (`bridge.lua:6096`, fn at `:6104`) | **thirteen** decision types — see §8.7 📖 |
| `onSpellTargetClick(obj)` | `main.lua:1381` | `Bridge.show_spell_target_buttons` (`bridge.lua:6128`, fn at `:6136`) | `action_select_spell_target` only 📖 |
| `onClaimUnitClick(obj)` | `main.lua:1497` | `Bridge.show_claim_buttons` (`bridge.lua:6161`, fn at `:6173`) | `relic_claim`, end phase only 📖 |
| `onRelicDisplayClick(obj)` | `main.lua:1542` | `Bridge.show_relic_display_buttons` (`bridge.lua:6202`, fn at `:6249`) | `relic_claim` source sub-step, **and** `everkeep_reliquary` during the action phase 📖 |
| `onActivatedLabelClick(obj)` | `main.lua:1451` | `HudCompat` (`hud_compat.lua:388`, `:467`) | **empty function, deliberately.** TTS refuses to attach a button whose `click_function` is unbound, so the global has to exist for the ACTIVATED marker to render 📖 |
| `onAutoHusksClick()` | `main.lua:482` | `create_battlefield_debug_buttons` (`main.lua:438`) | debug button on the battlefield tile. ⚠️ S27 called `Placement.auto_place_husks()` **directly**; the global adds only the failure-reason print 📖 |
| `onToggleTerrainRegions()` | `main.lua:492` | same | debug: red = tall region, yellow = short 📖 |
| `onDebugRunTests(obj, colour, alt)` | `main.lua:1722` | same | in-TTS test suite 📖 |

`Bridge.clear_unit_buttons()` (`bridge.lua:6942`) removes all of them; `onActivatedLabelClick` is
deliberately absent from its sweep list so the ACTIVATED marker survives.

---

### 8.3 Setup — from the main menu to `setup_ready`

Full narrative in §2, Step 0. This is the same chain as a lookup table.

| The player does | Global that fires | Drive it with | Assert afterwards | Conf |
|---|---|---|---|---|
| clicks **Clash (Standard Duel)** on the main menu | `setupVeteran` (`setup_compat.lua:48`) | `setupVeteran()` | `mainMenu` gone; SELECT YOUR SEEKERS panel up. `SETUP_OBJECTS` (`setup.lua:14`) has cloned the relic deck, initiative token, both Mastery Trackers and **all four husks** onto the table | ✅ |
| clicks **Select** beside a seeker, per seat | `onSeekerRed_<key>` / `onSeekerBlue_<key>` (`setup.lua:1498`/`:1501`) | `onSeekerRed_sigrith()` then `onSeekerBlue_thundersteps()` | button recolours; `Setup.select_seeker` has recorded both sides | ✅ |
| clicks the panel's green **START GAME** | `onConfirmSeekers` (`setup.lua`) | `onConfirmSeekers()` | the seeker panel goes; the **Decks screen** is up (`DecksUI.stage == "choose"`); nothing unpacked, HUD hidden, no pile labels yet | 📖 |
| picks a deck per half and presses **READY** (both halves when both are human) | `onDecksIcon_<Cap>_<n>`, `onDecksReadyRed` / `onDecksReadyBlue` (`decks_ui.lua`) | `DecksUI.choose(side, key)` if wanted, then `onConfirmDecks()` | `DecksUI.stage == "loading"`; `State.players[pk].deck_source` set; pile labels spawn; per-seat `unpack_deck_box` starts; the bar runs in the Decks panel | 📖 |
| *(waits — the unpack is asynchronous)* | — | **a SEPARATE exec** polling `State.pending_decision.type == "setup_ready"` | `DecksUI.stage == "start"` (START THE GAME shown). Old confirm, measured: `p1.deck` 30, `p2.deck` 30, echo 25 each, `State.husk_tray` 4, seeker + legacy per seat | ✅ old / 📖 Decks |
| clicks **START THE GAME** on the Decks panel (old path: the HUD's **Start the Game**) | `onDecksStart` (old path: `onDecisionBtn1` → `DECISION_BTN_CHOICES.setup_ready = { "start_game" }`) | `onDecksStart()` — or `State.resolve_decision()`, which S27 used | the Decks panel gone, the HUD up (`Setup.reveal_board`, `State.decks_stage == "done"`); `State.placement.stage == "terrain_1"` and the TERRAIN ORDER roll is pending | ✅ old / 📖 Decks |

Old path (a lesson, the tutorial, a seat on `none`, the engine off): `onConfirmSeekers()` runs
`Setup.confirm_seeker_selection()` — the HUD appears, the pile labels spawn and the unpack starts at once — and the
HUD's own prompt answers `setup_ready`; there is no Decks row.

🔴 **Never `Setup.commit_start_game()`** (`setup.lua`) as a substitute for the rows above.
That is the internal the last row's button eventually reaches, and calling it alone is the S27
mistake.

### 8.4 Placement — terrain, husks, and the arbitration prompt

⚠️ **Placement runs on a different channel.** Between the TERRAIN ORDER roll and the mulligan there is
no `State.pending_decision` at all — drops raise `State.placement.pending_drop` and
`Events.fire("on_pending_drop")` instead (`placement.lua:2126`). A driver polling
`State.pending_decision` here hangs forever. Poll `State.placement.stage`. And gate drop-readiness on
`Placement.drops_open()` (`placement.lua:1551`), never on `stage ~= "done"` (§4).

| The player does | Global that fires | Drive it with | Assert afterwards | Conf |
|---|---|---|---|---|
| rolls the d20 for TERRAIN ORDER (twice, once per seat) | `onObjectRandomize` → `Combat.await_player_roll` | `State.resolve_decision(<number>)`, or set `Bidding._die_roll_fn` **before** answering `setup_ready` to bypass both prompts | `Placement.start()` runs; `drops_open()` becomes true | ✅ |
| drags a terrain piece from their tray onto the mat | `onObjectDrop` (`main.lua:955`) → `Placement._handle_drop` (`placement.lua:1589`) → `on_drop_terrain` (`:2002`) | see the drag caveat below | `State.placement.pending_drop` set; HUD reads **"Lock this terrain piece in place?"** | 📖 |
| clicks **Confirm** on that prompt | `onDecisionBtn1` → guard 1 → `UI_Decision.resolve_placement_confirm("confirm")` (`ui.lua:5361`) → `Placement.confirm_pending()` (`placement.lua:2134`) | `onDecisionBtn1({ color = "Red" })` | piece enters `State.terrain_pieces`; turn advances | 📖 |
| clicks **Cancel** | `onDecisionBtn2` → `resolve_placement_confirm("cancel")` → `Placement.cancel_pending()` (`placement.lua:2217`) | `onDecisionBtn2({ color = "Red" })` | ⚠️ `cancel_pending` does **not** clear `UI_Decision._placement_pending` (§4) — clear it by hand or the next btn1 is swallowed | 📖 |
| clicks **Skip rest** | `onDecisionBtn1` → guard 2 → `UI_Decision.on_skip_terrain_click(pk)` (`ui.lua:5353`) → `Placement.request_skip` (`placement.lua:2251`) | `onDecisionBtn1({ color = "Red" })`, then again for Blue | **both** `skip_request` flags are required (`placement.lua:2257`); one flag only flips the turn. Poll `State.placement.stage`, do not count calls | ✅ |
| drags a husk onto the mat | `onObjectDrop` → `Placement._handle_drop` → `on_drop_husk` (`placement.lua:2069`) | drag caveat below | an illegal position is **nudged**, not rejected — `project_husk_to_legal` moves it and prints "nudged to a legal position" (`placement.lua:2082`). Only an unprojectable drop snaps home | 📖 |
| clicks **Auto Husks** on the battlefield tile | `onAutoHusksClick` (`main.lua:482`) | `onAutoHusksClick()` | all four placed and `stage` jumps to `done` in **one** call. 🔴 `Placement.auto_place_husks()` returns `false, reason` rather than throwing (`placement.lua:2336`) — `onAutoHusksClick` prints the reason for you, which is one more reason to use the global. S27 drove the internal, so the *result* is ✅ and the wrapper is 📖 | ✅ |

#### 8.4.1 The husk ARBITRATION prompt — the opponent judges the drop

Found, and it is a real branch: `Placement.on_drop_husk` sets `requires_arbitration = true`
(`placement.lua:2122`) when the husk's footprint overlaps a terrain piece that has **no regions at
all** — no card-DB regions and no TTS-tag synthetic region, i.e. the engine genuinely does not know
whether that part of the texture is tall or short. Since D10, pieces with *either* `tall` or `short`
regions are already decided by `validate_husk_placement`, so arbitration now covers exactly the
unknown-piece case and nothing else.

What happens then (`UI_Decision.show_placement_confirm`, `ui.lua:5326-5352`):

1. `Bridge.switch_seat_for_player(opponent)` — **the seat physically swaps to the opponent.**
2. `_current_prompt_owner = opponent` is set by hand, because this call site bypasses
   `UI_Decision.show()`.
3. The prompt reads **"Your opponent is placing a husk on terrain piece. Allow/reject placement."**
   with buttons **Allow** / **Reject** — not Confirm/Cancel.

| The player does | Global | Drive it with | Assert | Conf |
|---|---|---|---|---|
| **opponent** clicks **Allow** | `onDecisionBtn1` → guard 1 → `resolve_placement_confirm("confirm")` | `onDecisionBtn1({ color = <opponent colour> })` | husk registered; turn advances; seat re-points naturally | 📖 |
| **opponent** clicks **Reject** | `onDecisionBtn2` → `resolve_placement_confirm("cancel")` | `onDecisionBtn2({ color = <opponent colour> })` | `Placement.cancel_pending()`, **and the seat swaps back to the placing player** (`ui.lua:5380-5385`) so they can re-drop | 📖 |

🔴 **A driver that answers this prompt with the placing player's colour is silently ignored in online
play.** The owner is the *opponent*. In hot-seat the gate is a no-op, so the same bug is invisible
until someone plays online. Read `UI_Decision.get_seat_badge()` (`ui.lua:1236`) rather than assuming.

❓ **Never observed live.** Nobody has driven a husk onto an unauthored terrain piece and watched the
seat swap. The branch is read end to end in source and the two buttons are wired, but the *seat
handoff* is exactly the class of thing that looks fine in state and fails on the table.

#### 8.4.2 The drag caveat

Terrain and husk drops are the one place where there is no global that takes a position. `onObjectDrop`
reads `dropped_obj.getPosition()` itself, so a driver must physically move the object first:

```lua
local obj = getObjectFromGUID("<piece guid>")
obj.setPosition({ x, 1.10, z })     -- y = 1.10 for terrain
obj.setRotation({ 0, yaw, 0 })      -- 🔴 REQUIRED — see §4, "setPosition without a rotation"
onObjectDrop("Red", obj)
```

🔴 **Set the rotation.** A teleported piece keeps whatever tilt it had and `confirm_pending` locks it
there; §4 records one that settled at `rot = (1.6, 353.2, 3.8)` with a third of it under the mat.
TTS's drop-snap levels a *hand* drag; a `setPosition` does not. This is the strongest remaining case
for handing the drag to a human. 📖

### 8.5 Mulligan, setup bid, bid reward, corner, deploy order

| The player does | Global | Drive it with | Assert | Conf |
|---|---|---|---|---|
| **mulligan**: Keep / Mulligan, once per seat | `onDecisionBtn1` / `onDecisionBtn2` → `DECISION_BTN_CHOICES.mulligan = { "keep", "mulligan" }` (`ui.lua:2382`) | `onDecisionBtn1({ color = "Red" })`, then Blue | the seat's hand is DEALT (0 → 7) when its prompt is RAISED, not when it resolves; a mulligan returns it and deals one fewer, raising the prompt again. ⚠️ **hands are empty until this point** (§4). ⚠️ **(2026-12-08, specs only — NOT yet driven live)** **Either answer is acted on only once the dealt hand has LANDED in the hand zone** (`Bidding._after_hand_lands`; every card of `player.hand` matched by name in the zone, a stray card does not count): a bot answering "mulligan" while the seven were still flying lost them from the engine's deck. A driver that answers at once sees no pending decision and an unchanged hand for up to a second; poll for the next decision. **The second seat's prompt (and its deal) appears only after the first seat's hand has landed.** If the hand's cards are not all in the zone within `Bidding.HAND_LAND_TIMEOUT_S` (10 s) a mulligan keeps the hand ("Mulligan unavailable for … not all of the hand's cards are in the hand zone -- keeping this hand"), a keep moves on | ✅ (the wait clause: 📖) |
| **the setup bid**: drags a card from hand into the bid zone | 🔴 `onObjectEnterZone(zone, obj)` (`main.lua:1635`) — **not** a decision resolve | `onObjectEnterZone(getObjectFromGUID(Bridge._bid_zone_guids.player1), card_obj)` | `Bridge.store_bid_card` runs, the card is turned **face-down immediately** (`main.lua:1685`), and `UI_Decision.show_bid_confirm` opens. Hand is **unchanged** at 7 — correct, S27-D4 | ✅ |
| clicks **Confirm** on the bid | `onDecisionBtn1` → guard 3 → `resolve_bid_confirm("confirm")` (`ui.lua:2675`) | `onDecisionBtn1({ color = "Red" })` | resolves the underlying decision with the **card-name string** | ✅ |
| clicks **Return to hand** | `onDecisionBtn2` → `resolve_bid_confirm("cancel")` | `onDecisionBtn2(…)` | `Bridge.return_bid_card_to_hand`, original bid prompt re-shown | 📖 |
| **bid reward**: zone or initiative | `onDecisionBtn1`/`2` → `setup_bid_choice = { "deployment_zone", "initiative" }` (`ui.lua:2383`) | `onDecisionBtn1(…)` = zone, `onDecisionBtn2(…)` = initiative | → `deployment_zone_choice` | ✅ |
| **corner**: clicks one of the four 3D corner buttons | `onChooseDeploymentZone_N(_, colour)` (`setup.lua:1563`+) | `onChooseDeploymentZone_1(nil, "Blue")` | → `deploy_order`. The router (`setup.lua:1528`) seat-gates on colour and **refuses a non-seat colour outright** — a White click used to answer Blue's decision | ✅ |
| **who deploys first** | `onDecisionBtn1`/`2` → `deploy_order = { {first="player1"}, {first="player2"} }` (`ui.lua:2404`) | `onDecisionBtn1(…)` = I go first | 🔴 **remapped at render time** by `UI_Decision._show_deploy_order` (`ui.lua:4680`) from the live initiative holder. Click the button; do **not** copy the literals out of `DECISION_BTN_CHOICES` | ✅ |

⚠️ **`State.resolve_decision('<Card Name>')` is a bypass, not the bid.** It skips the zone event, the
face-down flip and the confirm dialog, and it is the ⚠️ row in §2's table for a reason: the drag and
the bypass can diverge and nothing checks that they agree.
An answer that is not a card NAME at all is worse than a bypass: `Bidding._echo_cost` scores it 0,
so the bid TIES with nothing leaving either hand — which sends the setup bid into the recursive
roll-off and hands the round-2 one to the challenger outright. §8.10, under EXEC 7.

The bid zone GUID: `Bridge._bid_zone_guids.player1` (`bridge.lua:287`, populated by
`Bridge.spawn_bid_zones`, `bridge.lua:3196`). **Both player keys map to the same GUID** — the zone is
shared, and the authoritative bidder comes from `State.pending_decision.player_key`, not from the
zone (`main.lua:1673`). `onObjectEnterZone` also serves `initiative_bid_challenger` and
`initiative_bid_holder` (`BID_DECISION_TYPES`, `main.lua:1629`).

### 8.6 Deploy — stage, place, equip, swap

| The player does | Global | Drive it with | Assert | Conf |
|---|---|---|---|---|
| drags a unit card onto the table | `onObjectDrop` → `_handle_deploy_drop` (`main.lua:529`) | drag caveat §8.4.2 | validates owner, card type and echo, then opens `UI_Decision.show_deploy_confirm` (`ui.lua:2721`) — **it does not stage yet** | 📖 |
| clicks **Deploy** on that dialog | `onDecisionBtn1` → guard 4 → `resolve_deploy_confirm("confirm")` (`ui.lua:2927`) | `onDecisionBtn1(…)` | resolves `deploy_select` with `{ card_name, position, card_obj }` | 📖 |
| clicks **Return to Hand** | `onDecisionBtn2` → `resolve_deploy_confirm("cancel")` | `onDecisionBtn2(…)` | seekers go back to the seeker zone, units to the hand zone | 📖 |
| *(driver shortcut)* stage without the drag | — | `State.resolve_decision({ card_name = …, card_obj = <Card>, position = {x,y,z} })` — the exact shape `resolve_deploy_confirm` builds | 🔴 **carry `card_obj`.** `Bridge.stage_unit` reads the GUID off it (`bridge.lua:4341-4349`); omit it and the unit stages **unbound**, which silently disables relic claiming, banish and move-to-discard-on-defeat (§7) | ✅ |
| clicks **Done staging** | `onDecisionBtn1` → `deploy_select = { "done_staging" }` (`ui.lua:2409`) | `onDecisionBtn1(…)` | → `deploy_place` | ✅ |
| drops a standee in their zone arc | `onObjectDrop` → `_handle_place_model_drop` (`main.lua:811`) | drag caveat | `UI_Decision.show_place_confirm` (`ui.lua:2770`) — **"drag the standee to fine-tune"**; the confirm reads the standee's position at *click* time, so intermediate re-drops are free | 📖 |
| clicks **Confirm Placement** | `onDecisionBtn1` → guard 5 → `resolve_place_confirm("confirm")` (`ui.lua:2797`) | `onDecisionBtn1(…)` | clamps into the zone arc and off base overlaps, then resolves | 📖 |
| *(driver shortcut)* place | — | `State.resolve_decision({ staged_idx = 1, position = {x,y,z}, standee_obj = obj })` | unit created; card parks in the deployed row. `standee_obj` may be **nil** — logically real, physically invisible. 🔴 **Passing a real `standee_obj` does NOT move it either** — `Bridge.place_unit` reads its GUID and name and nothing else, because in the real flow the player already dragged the model there. The board looks empty after a driven deploy; sync with `Bridge.move_unit(uid, u.position)` before capturing anything (§4.0) | ✅ |
| drops an attachment card during EQUIP | `onObjectDrop` → `_handle_deploy_equip_drop` (`main.lua:616`) → `Phases._deploy_equip_drop(pk, card_name, card_obj)` (`phases.lua:5453`) | `Phases._deploy_equip_drop(pk, name, card_obj)` — 🔴 **equipping from hand is not driven through the decision at all** | opens `deploy_equip_target` with per-unit Target buttons | ✅ |
| clicks a **Target** button for the equip | `onUnitTargetClick` (`main.lua:1081`, branch at `:1102`) | `onUnitTargetClick(standee_obj)` | 🔴 **does NOT resolve** — it opens `show_equip_confirm` while `deploy_equip_target` stays alive. Resolving here froze the player (live report 2026-05-20) | 📖 |
| clicks **Equip** on the confirm | `onDecisionBtn1` → guard 6 → `resolve_equip_confirm("confirm")` (`ui.lua:2905`) | `onDecisionBtn1(…)` — S27 drove the resolved shape, not the button 📖 | resolves `{ target_id, card_name, card_obj, confirmed = true }`. 🔴 **`confirmed = true` is REQUIRED** — without it the answer hits the defensive fallback at `phases.lua:5556`, which returns the card **to the hand zone** and re-prompts (§4) | ✅ |
| clicks **Done** in EQUIP | `onDecisionBtn1` → `deploy_equip_select = { "done", { swap = true } }` (`ui.lua:2425`) | `onDecisionBtn1(…)` or `State.resolve_decision("done")` | hands off to the next player. 🔴 this callback accepts **only** `"done"` or `{ swap = true }` (§4) | 📖 |
| clicks **Swap** in EQUIP | `onDecisionBtn2` (rendered only when `context.can_swap`) | `onDecisionBtn2(…)`; S27 drove the equivalent `State.resolve_decision({ swap = true })` | → `deploy_swap_source` | ✅ (shape) / 📖 (button) |
| picks swap source, then target | `onUnitTargetClick` (branch at `main.lua:1129`) | `onUnitTargetClick(obj)` twice — or `State.resolve_decision({ target_id = … })` twice | both bindings cross and both cards move. btn1 = cancel; cancel on the *target* picker steps **back** to the source picker, not out | ✅ |

### 8.7 Action phase

The action phase has exactly two prompts of its own — `action_select_unit` and
`action_choose_action` — and everything else is a sub-decision hung off the second.

| The player does | Global | Drive it with | Assert | Conf |
|---|---|---|---|---|
| **who activates first** | `onDecisionBtn1`/`2` → `action_first_activator` (`ui.lua:2405`) | `onDecisionBtn1(…)` = I go first, `onDecisionBtn2(…)` = Defer | remapped at render time (`ui.lua:4700`) like `deploy_order`. btn2 writes `first_activator` and deliberately leaves `last_player` nil so the **Seize the Initiative** swift window still opens | 📖 |
| clicks a unit's **Activate** button | `onUnitActivateClick(obj)` (`main.lua:1050`) | `onUnitActivateClick(standee_obj)`, or `State.resolve_decision({ unit_id = uid })` (`phases.lua:629`) | → `Actions.begin_activation`. 🔴 It can return `{ valid = false, seized = true }`, in which case the round's first activation has **already been handed away** — re-ask whose turn it is (`phases.lua:676`), never retry the same unit | 📖 |
| **moves**: drags the activated standee | `onObjectDrop` → `_handle_action_unit_drop` (`main.lua:699`) | `UI_Decision.resolve({ action = "move", destination = {x,y,z} })` | ⚠️ a drag of a **non-active** standee is snapped back (`main.lua:729`), and a small SPD overshoot is *clamped onto the radius* rather than refused `Phases._apply_move_clamps`, `phases.lua:1162` | 📖 |
| **attacks**: clicks a red Target button | `onUnitTargetClick` (fall-through, `main.lua:1374`) | `onUnitTargetClick(target_standee)`, or `UI_Decision.resolve({ action = "attack", target_id = uid, attack_type = "melee" })` | `attack_type` is read off the painted button's metadata (`Bridge._unit_buttons`), defaulting to `"melee"` | 📖 |
| **charge / shift**: clicks the mode toggle, then drags | `onToggleChargeMode` (`main.lua:1456`) / `onToggleShiftMode` (`main.lua:1594`), then `onObjectDrop` | `onToggleChargeMode()` then `UI_Decision.resolve({ action = "charge", destination = {x,y,z} })` | both refuse below 2 AP and print why. Charge is **drag-only** — the red Target buttons are deliberately suppressed in charge mode (`phases.lua:901`), so a Target click in charge mode is a dead click by design | 📖 |
| **casts a spell** (channel or swift, on their own turn) | `onObjectDrop` → `_handle_action_card_drop` (`main.lua:656`) | `UI_Decision.resolve({ action = "spell", card_name = "…" })` | only `card_type == "channel"` or `"swift"` is accepted; anything else is bounced back to the hand zone with a message (`main.lua:670`). The physical card is captured by `Bridge.capture_spell_drop` so the discard move works later | 📖 |
| **picks a spell target** | `onSpellTargetClick(obj)` (`main.lua:1381`) | `onSpellTargetClick(target_standee)` | single-target resolves on the first click; multi-target accumulates into `context.selected` and needs **btn1 = Done** (special-cased at `ui.lua:4875`) once ≥1 is picked | 📖 |
| **answers a non-unit spell slot** (which effect / which item / name a card) | `onSwiftReactionBtn<N>Click(player)` (`ui.lua`, `_on_swift_reaction_slot_click`) | `onSwiftReactionBtn1Click(Player["Red"])`, or `State.resolve_decision({ card_name = … })` | the SHARED paginating card-pick panel, three decision types — **§8.7.1**. 🔴 N is a slot on the current PAGE, not an index into `context.options`, and past six entries slot 6 becomes **More** | ✅ |
| **copies a unit with Necrophage** (griza seat, Barrow Defiler activates) | the `necrophage` prompt: a BANISH A UNIT panel (`onSwiftReactionBtn<N>Click`) plus HUD btn1 **Decline** | `State.resolve_decision({ card_name = "<owner>|<card>" })`, or `"decline"` | raised at activation start when a unit or seeker card sits in any discard; ~~never for a bot~~ *S92: for a driven bot only when its policy would pick (`Necrophage.bot_would_pick`), never for an undriven bot seat*. Recipe: §4.0.bf; bot delta §7.av | ✅ |
| **repeats a spell with Mystic Reverberation** (liena seat, Kar-Mamok exhausted) | the `mystic_reverberation` prompt: a PICK A UNIT panel (`onSwiftReactionBtn<N>Click`) plus HUD btn1 **Decline** (`onDecisionBtn1`) | `State.resolve_decision({ card_name = <substitute uid> })`, or `State.resolve_decision("decline")` | raised AFTER the spell resolved, at the owner's seat, only when a legal substitute stands within 6"; entries are `{ label, name = uid }`. A rewalk spell (Trample Through, Trial of Stone) then raises its own re-asked slots for the substitute. ~~Never raised for a bot seat.~~ *S92: raised for a driven bot seat (answered by `Bot.tick`), not for an undriven one.* Recipe: §4.0.be; bot delta §7.au | ✅ |
| **uses a skill** | `onSkillBtn<N>Click(player)` (`ui.lua:4999`+) | `onSkillBtn1Click()` | resolves `{ action = "skill", skill_name = … }`. The slot list comes from `APSkills.get_available_skills` (`lua/effects/skills.lua:2421`) — 🔴 a skill missing from `APSkills.DEFINITIONS` has **no slot**, however complete its `SKILL_DB` entry looks | 📖 |
| **picks a skill target** | `onUnitTargetClick` (branch at `main.lua:1166`) | `onUnitTargetClick(obj)` | multi-target skills accumulate; `context.distinct` (Sweep) ignores a repeat click, non-distinct (Onslaught) allows stacking on one enemy | 📖 |
| **plays a swift in reaction** (opponent's turn) | `onSwiftReactionBtn<N>Click`, btn2 = Pass | `onSwiftReactionBtn1Click(Player[colour])` / `onDecisionBtn2(…)` to pass | the window is raised by `SpellsSwift.check_timing_window`. **§8.7.2** is the full account — the responder is DERIVED, ALL ELEVEN windows have live emitters as of S33, and a seat can switch the prompt off entirely | ✅ |
| **switches reaction prompts off** | `onSwiftPromptsToggle(player)` — the `Reactions  P1:ON  P2:ON` button on the engine HUD | `onSwiftPromptsToggle(Player["Blue"])`, or `UI_Engine.toggle_swift_prompts("player2")` | S32. Flips the CLICKING seat only; the label shows BOTH. Read it with `State.swift_prompts_on(pk)` — **never the field directly**, it is absent in pre-S32 saves and the convention is `~= false` | ✅ |
| **undoes** | `onDecisionBtn2` → `action_choose_action = { "end", "undo" }` (`ui.lua:2435`) | `onDecisionBtn2(…)` | button is rendered **only** when `State.undo_available`. 🔴 **S50 (R-S50-1): it rewinds ONE MOVE and nothing else.** `_action_move` pushes a snapshot (and, since S191, `Phases._push_granted_move_undo` for a granted move, below); the menu drops it unless the live state differs from it by the move's own footprint (`State.undo_is_clean()`), so after a spell, swift, skill, relic ability, attack, free hit, hazard tick or Overwatch prompt the button is gone and one dim line says so. The scripted door `UI_Decision.resolve("undo")` on a dirty snapshot is refused with `{ valid=false, reason, path }` and restores nothing. Move → Shift → Undo rewinds both (free move only). Driven live S50: standee snapped back, AP restored. **S191:** a human seat's plain granted move (drained grants, Relentless Surge, Command Beast) is undoable too: the unit goes back and the grant's `action_granted_move` prompt is raised again; the card stays spent. Bot / agent seats push nothing; a granted move `execute_granted_move` refuses puts the previous point back (nothing to take back) | ✅ basic move (driven live S50); ⚠️ granted move: specs only, not yet driven live |
| **ends the activation** | `onDecisionBtn1` → `"end"` | `onDecisionBtn1(…)` | → `Actions.end_activation` → `Phases._action_after_activation` (`phases.lua:3351`), the single seat-handoff funnel | 📖 |
| **ends the phase** | — nothing. There is no button | both seats running out of activatable units | `_action_after_activation` calls `Phases.advance()` when `Actions.get_next_activating_player()` returns nil (`phases.lua:3369`) | 📖 |

🔴 **Answer shapes are exact.** `action_choose_action` accepts a **table**, or the bare strings
`"end"` / `"undo"`, and nothing else (`phases.lua:959-981`). The table is forwarded to
`Phases._action_execute` (`phases.lua:989`), whose own if-chain recognises exactly
`move attack charge shift spell skill undo end`. Confirmed live 2026-08-09: answering with the bare
string `"attack"` froze the action phase — no prompt, empty queue, nothing printed. Since S26 an
unrecognised answer re-prompts with a beacon naming the type and payload, and the re-prompt is bounded
by a per-type consecutive cap, so it no longer freezes — but it also does not do what you asked.

`onUnitTargetClick` serves **fourteen** decision types, each with its own resolved shape. In dispatch
order (`main.lua:1102` onward): `deploy_equip_target` (opens a dialog, does not resolve) ·
`deploy_swap_source` / `deploy_swap_target` (`{target_id}`) · `action_charge_pick_target` and (S151)
`action_granted_charge_pick` (`{target_id}`) · `action_select_skill_target` (`{target_id}` or `{targets}`) ·
`action_granted_ap_skill_target` (same) · `action_select_skill_reforge_target` (opens a dialog) ·
`action_use_fang` (`{target_id}`) · (S151) `action_granted_ap_choose` in its CHARGE MODE
(`context.charge_mode`: a red mark answers `{action="charge", target_id}`, checked before the attack branch) ·
`action_granted_attack_target` / `action_granted_ap_choose` /
`action_granted_choose` / `cleave_attack` (`{target_id, attack_type}`) · and finally
`action_choose_action` (`{action="attack", target_id, attack_type}`). **The two deploy-swap branches
sit ABOVE the `State.current_phase ~= "action"` guard on purpose** (`main.lua:1120-1140`) — below it
they would be dead buttons in front of a working engine, which no phases-level spec can detect.

#### 8.7.1 The non-unit spell slots — `mode`, `item`, `card_name`

**Added 2026-08-17 (S31), driven live.** A multi-slot spell does not only raise Target buttons. Three
slot kinds raise a **list**, and all three share ONE renderer and ONE set of globals — the same
paginating panel the swift-reaction window uses, so there is no new picker to learn:

| Decision type | Raised for | Option list |
|---|---|---|
| `action_select_spell_slot_mode` | `{ kind = "mode" }` — "which effect?" | `context.options` |
| `action_select_spell_slot_item` | `{ kind = "item" }` — "which item?" | `context.options` |
| `action_select_spell_slot_card_name` | `{ kind = "card_name" }` — "name a card" | `context.options` |

- **`context.options` is a list of `{ value, label }` tables** (bare strings are also accepted). For a
  `card_name` slot the engine has already enumerated the pile named by `source` (`deck` / `hand` /
  `discard` / **`peek`**) and `source_owner`, **de-duplicated by name** — a deck holding three copies
  paints ONE button — and filtered it through `slot.card_filter`. `context.card_name` is still the
  **CARD_DB key of the spell being cast**, never the card being picked; the per-slot sentence is
  `context.prompt`.
- **`source = "peek"` is a fourth source, added S35** — the deduped top `slot.peek_count` of the
  **caster's own** deck (`Phases._peek_top`). `source_owner = "opponent"` on a peek is refused by name,
  and a `peek_count` that faults, is not a number, is NaN or is < 1 aborts loudly rather than painting
  an empty picker. Hunter's Sense, Choice of Brutality and Rewrite Destiny use it, and their resolvers
  **re-peek and validate before touching the deck**, so a scripted name outside the window is refused
  with a printed line rather than mis-filed.
- **Answer it as a seat:** `onSwiftReactionBtnNClick(Player["Red"])` — `_on_swift_reaction_slot_click`
  resolves `{ card_name = <value> }` for any type registered in `CARD_PICK_TYPES`, which
  `_show_card_pick_panel` populates from `opts.decision_type`. Two things bite here: the gate
  `_prompt_owner_ok` **falls open whenever `State.hot_seat ~= false`**, so a bare
  `onSwiftReactionBtn1Click()` works hot-seat and is silently ignored online with the wrong colour;
  and **N is a slot on the CURRENT PAGE, not an index into `options`**. Six entries or fewer paint
  six real buttons; at **seven or more** the panel paginates (`n > SWIFT_REACTION_MAX_SLOTS`) into
  five cards plus a **More** button in slot 6 that advances the page instead of resolving, wrapping
  after the last. Read the labels back before clicking rather than counting on the order.
- **Answer it programmatically:** `State.resolve_decision({ card_name = "…" })`. The envelope key is
  hardcoded `card_name` for all three kinds whatever the semantic — a mode answer travels in it too.
- **Decline** is `"decline"` (btn1 → `DECISION_BTN_CHOICES`), and an unrecognised envelope takes the
  same branch as a decline. ⚠️ **S35 added a third meaning for it**: on a `card_name` slot carrying
  `decline_skips`, a decline **SKIPS the slot** rather than aborting the walk, and the slot contributes
  its `slot.skip_value` placeholder (`""` on both shipped defs) so every later answer keeps its
  authored index. The engine refuses the three contradictory authorings by name — `decline_skips` on
  any other kind, `decline_skips` with `mandatory`, and `decline_skips` without a `skip_value`. There
  is also `slot.skip`, a function consulted **before** any prompt is raised (Chaotic Bargain never asks
  the discard question on an even roll). So "declined" no longer implies "cast cancelled" — assert on
  what the cast actually did, not on the button you pressed.
- 🔴 **`mandatory = true` slots paint NO decline button** and re-raise on one. `_show_pick_prompt`
  suppresses the button and `_compelled_text` appends *"— you must choose; this one cannot be
  declined."* to the HUD line. Verified live on Dilemma of Fate at **player2**, badge "P2 Blue", with
  no Cancel on screen; a programmatic decline re-raised the same prompt at the same seat, echo
  untouched. **The re-raise is bounded**: `MAX_UNRECOGNISED_REPROMPTS` = **3** consecutive rejections
  of that decision type (`phases.lua`, `_bounded_reraise`), after which it prints an amber line and
  falls through to the walk's ordinary cancel. So a driver that declines in a loop does *not* hang —
  and does *not* get the "cannot decline" guarantee forever either.
- **A slot can be routed to the other seat** with `answered_by = "opponent"` (`asker` in
  `Phases._walk_target_slots`). Expect `State.pending_decision.player_key` to be the seat you are NOT
  driving, and expect the HUD badge to change with it.

#### 8.7.2 A reaction window — how to drive one, and what it will not let you do

**Added 2026-08-17 (S32), driven live end to end. Rewritten 2026-08-18 (S33) — ALL ELEVEN WINDOWS ARE
NOW LIVE, and the table below is the driver reference.**

**1. Every window reaches a seat.** `check_timing_window`'s §52 guard still short-circuits a caller
that passes no continuation — that is how the bare/CPS split works — but no shipped emitter is bare
any more. What you drive is the trigger; the window follows.

| Window | Emitter | Responder is derived as | Drive the trigger with |
|---|---|---|---|
| `damage_about_to_be_dealt` | `Combat.apply_damage`, 4-arg | `State.units[ctx.target_id].owner` | any damage with an `on_complete` |
| `spell_play` | `Spells.play_spell` + the nested one in `_play_reactive_swift` | opponent of `ctx.player_key` | cast anything |
| `enemy_defeated` | `Combat.process_defeat`, async arm | opponent of `ctx.owner` | a lethal blow |
| `attack_declared` | `Actions.open_attack_window` (every attack, S258) | **target's owner**; none when attacker and target share an owner | `UI_Decision.resolve({action="attack", target_id=…, attack_type=…})` |
| `after_attack_roll` | `Actions.open_attack_window` (every attack) | **target's owner**, then the attacker's owner (S257) | the same, with `Combat._die_override` set |
| `hit_scored` | `Actions.open_attack_window` (every attack) | **target's owner** | the same, on a roll that hits |
| `action_resolved` | `Actions.perform_attack` | opponent of `ctx.actor_id`'s owner | an attack that resolves at `ap_cost == 1` |
| `first_activator_declared` | `Actions.begin_activation` | **non-initiative player**, then the initiative player for Landshift (S78) | `State.resolve_decision({unit_id=…})` on the round's FIRST activation (`activation_order.last_player == nil`) |
| `enemy_activation_start` | `Actions.begin_activation` | opponent of the activating unit's owner | any activation |
| `action_phase_any` | `Actions.begin_activation` | opponent of `State.current_activation`'s owner | *S79: no card names it — never prompts* (it would open **after** `enemy_activation_start` closes) |
| `ally_lethal_damage` | `Combat.apply_damage`, 4-arg | **the target's own owner** | damage ≥ the target's health |

⚠️ **The two activation-start windows are SEQUENTIAL.** One decision slot: `enemy_activation_start`
opens, and `action_phase_any` opens only once it is answered. A driver that reads
`State.pending_decision` once and sees `action_phase_any` has probably already passed the first one.
*S79: `action_phase_any` no longer prompts (no card names it). The opponent's proactive swifts come from
`proactive_swift_window`, raised before each action menu — see §7.ba.*

⚠️ **They fire BEFORE `on_activation_start`** (S33). Handlers on that event raise their own prompts
(Relentless Surge, Everkeep), and with the windows after it the two destroyed each other — measured
live. If you are driving an activation and expect a legacy prompt, it comes *after* the reactions.

✅ **ALL ELEVEN CARDS DELIVER (S34).** `SpellsSwift.SUPPRESSED_REACTIONS` is EMPTY — the table and
its doctrine remain for the next unwalkable def. The last two exits, with their drive recipes:

- **Rush of Salvation** (Stage H): a real `attack_declared` trigger, answer
  `{ card_name = "Rush of Salvation" }`, resolve the ally slot, then answer the position prompt
  either with a real drop of THAT ally's standee (`obj.setPosition(dest)` then
  `onObjectDrop(color, obj)`) or scripted via `State.resolve_decision({ destination = {x, y, z} })`.
  An out-of-range destination re-prompts (bounded — the fourth consecutive rejection cancels the
  cast through the walk terminal and, at a reaction, closes the window as a decline).
- **Fortune's Favor** (Stage G): a real `after_attack_roll` trigger (let the ATTACK consume a
  one-shot `Combat._die_override` so the mid-walk roll gets the REAL path), answer
  `{ card_name = "Fortune's Favor" }` → a genuine `die_roll` decision raises at the responder
  ("FORTUNE'S FAVOR — <colour>: roll your d20"). Satisfy it physically
  (`die.setValue(N); Combat._on_die_settled(die)` on that seat's tinted d20 — the value is read
  via `Wait.condition` on `die.resting`, so poll in a LATER exec) or set `_die_override` before
  answering the window. Then the two-option offer ("Keep current roll (a)" / "Extra roll (b)") —
  values `"original"` / `"new"`. Scripted slice for door 9: `targets = { <extra_die>, "new" }`;
  ⚠️ the engine's own stash (`trigger_context.extra_die_value`, written by the walk's roll)
  OUTRANKS `targets[1]` and is cleared by the resolver per §9.

**2. The responder is DERIVED from the window, never chosen.** You cannot ask "let player1 react";
you construct a trigger whose derivation lands on the seat you want. For the damage windows that
means the target unit must be **owned by** the responder; for `enemy_defeated` the dying unit must be
owned by their **opponent**. Getting this backwards produces a window that opens at the wrong seat
and a scan over the wrong hand, which reads exactly like "my card was not offered".

**3. Four things must all be true or the card is not offered**, and the fourth is new in S32:

* the card is a `swift` in the responder's **hand**;
* `def.timing.window` matches, and `def.timing.filter(context)` passes if present;
* the responder can afford `Spells.get_echo_cost`;
* 🔴 **`SpellsSwift.is_reaction_live(...)` says it could do something** — the window's own default
  arm, else slot 1's candidates, else the `target_filter` candidates. A Back for More with no Fallen
  card in the discard is *deliberately* not offered.

Plus: **`State.swift_prompts_on(responder)` must be true.** If that seat switched reaction prompts
off, the window closes as a decline and the seat is told privately. A driver that forgot this sees
"no prompt" and no explanation.

**4. Answering it.**

```lua
-- as a seat: click a slot on the panel (N is a slot on the CURRENT PAGE, see §8.7.1)
onSwiftReactionBtn1Click(Player["Blue"])
-- or programmatically
State.resolve_decision({ card_name = "Back for More" })
-- Pass: btn2, or a nil answer
onDecisionBtn2(Player["Blue"])
```

🔴 **`{ card_name = ..., targets = { ... } }` short-circuits the picker entirely.** That is the
scripted slice — the shape a bot or a replay driver supplies — and door 9 passes it through untouched.
With `targets` absent the engine walks the def's own slots, which is what a human gets.

**5. What follows the answer, in order**, because each step is a place a driver can be surprised:
the walk (if the def has a shape) → the echo deduction → a nested `spell_play` window in which the
opponent may counter the reaction → the immunity gate → the resolver → the card to discard → a
**chain re-check of the same window** (a second reaction to the same trigger is legal) → the caller's
continuation. Nothing is spent until the walk finishes, so **Cancel on a reaction picker costs
nothing**: card in hand, echo untouched, interrupted action resumes.

**6. Worked example — the whole of Back for More, as driven on 2026-08-17.** Reach the action phase
through §8.10, then seed only the thing under test:

```lua
-- exec 1: the scenario, on top of an honestly-reached action phase
local v, k = State.units[victim_id], State.units[killer_id]
v.position = {0, 1, 0}; v.health = 2
k.position = {1.2, 1, 0}
Engagement.update()
table.insert(State.players.player2.hand, "Back for More")
table.insert(State.players.player2.discard, "Dead-at-Arms")
State.players.player2.echo = 12
Combat._die_override = 20; Combat._die_override_persist = true

-- exec 2: activate and attack through the same handlers the buttons call
State.resolve_decision({ unit_id = killer_id })
onDecisionBtn1(Player["Blue"])                                    -- decline Relentless Surge
State.resolve_decision({ action = "attack", target_id = victim_id, attack_type = "melee" })
State.resolve_decision("decline")                                 -- decline Andravos Protection
--> pending = swift_reaction, player_key = player2, window = enemy_defeated

-- exec 3: answer it
onSwiftReactionBtn1Click(Player["Blue"])   -- "Back for More"
--> pending = action_select_spell_slot_card_name, options = { "Dead-at-Arms" } only
onSwiftReactionBtn1Click(Player["Blue"])   -- "Dead-at-Arms"
```

Measured afterwards: the Fallen unit deployed **at the dead enemy's exact position** with a live
standee, 2 echo charged **once**, the Fallen card gone from the discard, the swift in it, the
defeated card in its owner's discard, mastery awarded, flow back at `action_choose_action`.

⚠️ **While the window is open the dying unit is STILL in `State.units`.** Removal is on the far side
of the prompt. A driver that polls "is the victim gone yet" as its completion signal will read false
for as long as the responder is thinking, and will read two coincident units once the redeploy lands.

🔴 **A relic on the dying unit is TRANSFERRED, not dropped** (ruling 5, `answer_protocol.md` §8): no
husk, no return to the deck bottom, no −10, and the relic's echo cost is not in the killer's mastery
award. If your scenario asserts a husk after a carrier defeat, Back for More in the opponent's hand
changes the answer.

### 8.8 Dice

A physical roll reaches the engine by exactly one route, and it is keyed by **tint**, not by GUID:

```
player right-clicks → Randomize   OR   picks the die up and drops it
      → onObjectRandomize (main.lua:1036)   |   onObjectDrop (main.lua:962)
      → Combat._on_die_settled (combat.lua:345)
      → _die_owner_by_tint: name must be "Die_20"; r>0.5,g<0.3,b<0.3 → player1; b>0.5,r<0.3 → player2
      → Wait.condition(die.resting) → waiter(die.getValue())
      → the callback registered by Combat.await_player_roll (combat.lua:292)
```

Both events are wired deliberately: the 2H-46 attempt to make Randomize the sole trigger was reverted
at user request, because pick-and-drop is the more natural in-game action. Matching by tint rather
than GUID was the 2H-46 fix for TTS clone-GUID drift leaving the engine waiting forever.

| Deterministic lever | Where | What it is |
|---|---|---|
| `Combat._die_override` | `combat.lua:8` | the **value**. Consumed by both `Combat.roll_die` (`:252`) and `Combat.await_player_roll` (`:292`) |
| `Combat._die_override_persist` | `combat.lua:9` | a **boolean** — "don't clear after one use". 🔴 Setting only `_die_override_persist = 20` does nothing; the gate in both functions is `if Combat._die_override` |
| `Bidding._die_roll_fn` | `bidding.lua:7`, called at `:633` | bypasses the prompt flow **entirely** — `roll_off` calls it twice and neither seat is ever prompted. It therefore does **not** go through `Combat`, and `_die_override` does **not** reach the TERRAIN ORDER roll when this is set |

Clear all three in cleanup (§6).

### 8.9 End phase, relic claim, game over

The end phase is entered by `Phases.advance()` (`phases.lua:417`), which calls
`Endgame.process_end_phase(callback)` (`endgame.lua:519`). There is no "end the phase" button
anywhere.

| The player does | Global | Drive it with | Assert | Conf |
|---|---|---|---|---|
| **who claims first** | `onDecisionBtn1`/`2` → `end_phase_claim_order` | `onDecisionBtn1(…)` | 🔴 the choices are **written at render time** by `_show_end_phase_claim_order` (`ui.lua:4718`), which assigns `DECISION_BTN_CHOICES.end_phase_claim_order = { init_pk, other_pk }`. There is no static entry to read | 📖 |
| clicks **Claim** on an eligible unit | `onClaimUnitClick(obj)` (`main.lua:1497`) | `onClaimUnitClick(standee_obj)` | does **not** resolve — calls `UI_Decision.set_relic_claim_selection(uid, husk_id, d)` (`ui.lua:1544`) and steps to the *source* sub-step | 📖 |
| clicks a relic **display card** | `onRelicDisplayClick(obj)` (`main.lua:1542`) | `onRelicDisplayClick(card_obj)` | resolves `{ unit_id, husk_id, source = { type="display", relic_name } }` | 📖 |
| clicks **From Deck** | `onDecisionBtn2` — special-cased at `ui.lua:4945` | `onDecisionBtn2(…)` | resolves `{ unit_id, husk_id, source = { type="deck" } }`. Rendered only when `context.deck_has_cards` | 📖 |
| clicks **Pass** | `onDecisionBtn1` → `relic_claim = { { pass = true } }` (`ui.lua:2482`) | `onDecisionBtn1(…)` | | 📖 |
| **game over** | none — `Events.on("on_game_over")` at `main.lua:412` calls `UI_Decision.show_game_over(winner, reason)` (`ui.lua:4801`) | `Endgame.declare_winner(winner, reason)` (`endgame.lua:488`) fires it | the `gameOverOverlay` panel. Reasons: `empty_deck`, `relic_dominance`, `mastery` (`ui.lua:4792`) | 📖 |
| clicks **Dismiss** | `onGameOverDismiss()` (`ui.lua:5496`) | `onGameOverDismiss()` | 🔴 **cosmetic only** — it hides the overlay and changes no state. ⚠️ **Corrected S35:** this row used to add "the game does not restart, and `playAgain` is a stub". Dismiss still restarts nothing, but **PLAY AGAIN is now real** — `playAgain` (`setup_compat.lua:129`) opens a confirm dialog and `confirmPlayAgain` (`:145`) runs `Setup.reset_for_new_game()`. An in-VM game boundary exists; a Stage-3 loop does NOT need a save reload per game | 📖 |

⚠️ When neither player has a valid claim, `process_end_phase` **dumps a per-pair rim-distance
diagnostic to chat** (`endgame.lua:546`) before skipping to the win check. That wall of text is
expected output, not an error.

🔴 **Three driver traps from S34's closing game (a full game to `relic_dominance` victory, R9):**

1. **A malformed `relic_claim` answer STRANDS the entire claiming round.** The callback indexes
   `choice.source.type` unguarded, so a scripted resolve missing the `source` table (or shaped
   `relic_name = …` at top level) throws inside `State.resolve_decision`'s pcall: pending goes
   nil, the phase sticks at `end_phase`, and the round never advances. The correct scripted
   envelope is the row above's:
   `{ unit_id = …, husk_id = …, source = { type = "display", relic_name = … } }` (or
   `source = { type = "deck" }`). Recovery, measured:
   `Endgame.process_end_phase(function() Phases.advance() end)` — idempotent, recomputes claims,
   re-raises `end_phase_claim_order`.
2. **Never resolve a `die_roll` decision with nil.** The roll callback runs with the nil, the
   attack continuation dies inside the pcall, and the half-declared attack has ALREADY spent the
   AP and the once-per-activation attack — the re-declaration is then refused. Recovery:
   `Phases._prompt_action()` on the live activation. Answer a die_roll with `_die_override` set
   BEFORE the trigger, a physical settle, or `State.resolve_decision(<number>)` — never nil.
3. **Do not auto-`'end'` after a refused move** in a chained exec — a refusal leaves you at
   `action_choose_action` and the blind `'end'` burns the whole activation (measured three times
   in one game). Validate with `Movement.validate_move` first and branch on the result. Related:
   a unit may carry **one relic** (`can_claim_relic` → "unit already has a relic"), so a claim
   plan needs one FRESH unit per husk — including the re-husk a carrier defeat spawns.

### 8.10 A full driver: clean push → action phase

Each numbered block is **one exec**. The splits are not stylistic — they are where the engine goes
asynchronous, and merging them across a split reads state that has not arrived yet.

**Confidence, honestly.** ✅ **The whole block was run start to finish on 2026-08-16 (S30)** (before the Decks
screen: EXEC 1's `onConfirmDecks()`, EXEC 2's `decks=` field and EXEC 3's `onDecksStart()` were added 2026-12-27 from
the code and specs, not re-run live), from a
clean `push_and_test` through to **round 2**, and the two sentences that used to stand here
("nobody has run this exact block start to finish") are retired. What that run changed:

- EXEC 2's expected reading was **wrong** and is corrected in place — decks and husks are still 0 at
  `setup_ready`.
- EXEC 9 needed the **one-resolve-per-exec** rule added; running it as written cost a unit.
- Everything else executed as documented, including `confirmed = true` on the equip target (§8.6
  already said so — read §8.6 before driving equip, not after).

**Re-run 2026-08-17 (S31)**, clean push, EXEC 1 → 10 again. Three things it measured:

- **The confirm really does need EXEC 2's poll** (`onConfirmSeekers()` then; `onConfirmDecks()` since 2026-12-27). `State.pending_decision` read **nil** on
  the first check after it and became `setup_ready` a few seconds later. A driver that reads once
  and branches on nil concludes the startup chain failed.
- **EXEC 9's position is not negotiable at the corner.** `{ -15, 1.1, -15 }` — the
  `Config.DEPLOYMENT_CORNERS` entry itself — is refused with *"standee base not fully inside
  deployment zone"*; ~2″ inboard passes ((−13, −13) and (13, 13) each first try). §3 has the reason,
  and it is the **board-edge** test, not the arc the message names.
- **A bid answered with a shape that is not a card name still "works"** — the round-2 one ties, the
  tie goes to the challenger, and the chain runs on to `deploy_order` having compared nothing. The
  setup bid fails the same input differently and can hang the VM. Both are written up under EXEC 7.

Beyond EXEC 10 the same run drove: activation → move → cast → end, per unit, both seats · the
`relentless_surge` prompt Thundersteps raises on activation · phase advance to `end_phase` ·
`end_phase_claim_order` · `relic_claim` (Cabra Mauler claimed **Helm of Wrath** off husk_4, P2
mastery 0 → 10) · and into **round 2 / refresh / `initiative_bid_challenger`** with echo refreshed
(P1 5 → 9, P2 11 → 15). Deployment costs worth knowing before you budget echo: a **seeker costs 10**,
so 25 starting echo buys a seeker plus roughly two units.

```lua
-- ═══ EXEC 1 ═══  game mode + seekers + confirm + the Decks screen's confirm.
-- setupVeteran ignores its arguments (setup_compat.lua:48). S95: switch on first.
EngineMode.set_enabled(true)
setupVeteran()
onSeekerRed_sigrith()
onSeekerBlue_thundersteps()
-- 🔴 deterministic TERRAIN ORDER, and it MUST ALTERNATE. `Bidding.roll_off`
-- calls this hook TWICE and `compare(r1, r2)` recurses back into roll_off on a
-- TIE (bidding.lua:622-636) with no tail call — so a CONSTANT hook ties every
-- time and hangs the VM: EXEC 3 never returns. Verified working shape:
-- 🔴 CORRECTED 2026-08-18 (S33): ALTERNATE ON EVERY CALL, not just the first.
-- The old shape returned 18 once and 7 for every call after, which is enough for
-- the terrain roll and NOT enough for the setup bid: if the two bid cards happen
-- to cost the same, `_resolve_bid` reports a tie, `_setup_bid_tiebreak` calls
-- roll_off, and roll_off recurses on a tie with no tail call -- so a constant
-- hook ties forever and blows the C stack. Measured in S33: every later `exec`
-- returned "lua runtime error" while the board and HUD rendered normally, and
-- `push` / `check_connection` failed too (they all run script). ⚠️ ONCE WEDGED,
-- THE BRIDGE CANNOT RECOVER IT -- it needs a human to reload the save in TTS.
Bidding._n = 0
Bidding._die_roll_fn = function()
    Bidding._n = Bidding._n + 1
    return (Bidding._n % 2 == 1) and 18 or 7
end
-- Must be set before EXEC 3 resolves setup_ready; here is the earliest safe point.
onConfirmSeekers()                                 -- the Decks screen (2026-12-27): nothing unpacked yet
onConfirmDecks()                                   -- both box decks; ASYNC: unpack_deck_box per seat
return "decks stage=" .. tostring(DecksUI.stage)   -- expect: loading
```

```lua
-- ═══ EXEC 2 ═══  MUST be separate: the unpack is asynchronous.
-- Poll until this returns setup_ready; re-run it as often as needed.
local d = State.pending_decision
return string.format("pending=%s p1deck=%d p2deck=%d husks=%d decks=%s",
    tostring(d and d.type),
    #State.players.player1.deck, #State.players.player2.deck,
    (function() local n=0 for _ in pairs(State.husk_tray or {}) do n=n+1 end return n end)(),
    tostring(DecksUI.stage))
-- expect: pending=setup_ready p1deck=0 p2deck=0 husks=0 decks=start
-- (decks=choose here means EXEC 1's onConfirmDecks() did not run: the poll never ends)
--
-- 🔴 CORRECTED 2026-08-16 (S30), measured on a clean push. This line used to
-- read `p1deck=30 p2deck=30 husks=4` and it is WRONG AT THIS POINT: the logical
-- deck lists and the husk tray are populated by `Setup.commit_start_game`, i.e.
-- by EXEC 3, not by the unpack. At `setup_ready` the seeker and the echo ARE
-- already recorded (`State.players.player1.seeker_card` = "Sigrith Andravos",
-- `echo` = 25), which is what makes the wrong reading so easy to believe.
-- Poll on `pending == "setup_ready"` and on nothing else; a deck-count poll
-- here never terminates. The 30/30/4 reading is real, one exec later.
```

```lua
-- ═══ EXEC 3 ═══  Start the Game.  With _die_roll_fn set, Placement.activate's
-- roll-off resolves inline and placement opens in the same call.
onDecksStart()                                     -- setup_ready -> "start_game" (the Decks panel's button;
                                                   -- old path: onDecisionBtn1(), the HUD's)
return "stage=" .. tostring(State.placement and State.placement.stage)
-- expect: stage=terrain_1   (State.current_phase is still "setup", and stays "setup")
```

```lua
-- ═══ EXEC 4 ═══  skip terrain.  BOTH seats must flag; one call only flips the turn.
onDecisionBtn1({ color = "Red" })
onDecisionBtn1({ color = "Blue" })
return "stage=" .. tostring(State.placement.stage)
-- expect: stage=husks    -- if it still says terrain_N, call again for the seat
--         State.placement.turn now points at; DO NOT count calls, poll the stage.
```

```lua
-- ═══ EXEC 5 ═══  husks.  onAutoHusksClick prints the failure reason for you;
-- the raw Placement.auto_place_husks() returns false rather than throwing.
onAutoHusksClick()
return "stage=" .. tostring(State.placement.stage)
    .. " pending=" .. tostring(State.pending_decision and State.pending_decision.type)
-- expect: stage=done pending=mulligan
```

```lua
-- ═══ EXEC 6 ═══  mulligan, both seats.  btn1 = keep, btn2 = mulligan.
onDecisionBtn1({ color = "Red" })
onDecisionBtn1({ color = "Blue" })
return "pending=" .. tostring(State.pending_decision and State.pending_decision.type)
    .. " p1hand=" .. #State.players.player1.hand
-- expect: pending=setup_bid p1hand=7   (the hand is EMPTY before this point)
```

```lua
-- ═══ EXEC 7 ═══  the setup bid, per seat.  This is onObjectEnterZone, NOT a resolve.
-- Locate the card by GUID or CardID — NEVER by position (§4) — and lift it clear
-- of the hand zone first, or nothing can move it.
--
-- 🔴 GIVE EACH SEAT ITS OWN LIFT POSITION. This block used to say { 0, 2.0, 0 }
-- with no per-seat offset; run it verbatim for BOTH seats and the two cards land
-- on the SAME POINT, auto-group into a Deck, and the setup chain stalls
-- silently. Measured in S28 — see §4's "both bid cards at one position" trap.
local pk   = State.pending_decision.player_key
local zone = getObjectFromGUID(Bridge._bid_zone_guids.player1)   -- both keys -> same GUID
local card = getObjectFromGUID("<a guid from that seat's hand>")
local lift_x = (pk == "player1") and -3 or 3                      -- ⚠️ NOT the same for both
card.setPosition({ lift_x, 2.0, 0 })                              -- lift out of the hand zone
onObjectEnterZone(zone, card)                                     -- -> show_bid_confirm
onDecisionBtn1({ color = (pk == "player1") and "Red" or "Blue" }) -- Confirm
return "pending=" .. tostring(State.pending_decision and State.pending_decision.type)
-- run once per seat; then pending=setup_bid_choice
```

🔴 **No bid anywhere in this engine takes a NUMBER, and answering as if one did fails differently at
each of the two bids.** Added 2026-08-17 (S31). Grep settles the premise: no `bid = <number>` field
exists in `lua/`. Both bid callbacks read their answer as a **card name**, and
`Bidding._echo_cost` returns **0** for anything `CARD_DB` does not know — an envelope, a number, a
typo. So an unrecognised answer is not "a bid of zero", it is *a card that costs zero*, and the two
bids then diverge:

- **This one, the setup bid → a TIE, and the tie means the ROLL-OFF.** `Bidding._resolve_bid`
  reports `"tie"`, `_setup_bid_tiebreak` calls `Bidding.roll_off`, and `roll_off` **recurses on a
  tie with no tail call**. EXEC 1's hook returns 18 on its FIRST call only and 7 for every call
  after — and EXEC 3's terrain-order roll has already spent that first call — so the tie-break ties
  forever and **the VM hangs**, which is the hazard EXEC 1's own comment is warning about. Answer
  this prompt with a real card name from that seat's hand.
- **The round-2 initiative bid → the CHALLENGER, and no roll at all.** `Bidding.start_initiative_bid`
  settles a contest with *"Tie goes to challenger"* (`bidding.lua`), so two unrecognised answers
  hand initiative over, fire `on_initiative_changed` with `reason = "tie_challenger"`, and the flow
  continues: refresh → `Phases.advance()` → deploy → `Phases._prompt_deploy_order` → **`deploy_order`**.
  It looks like a working bid. Underneath, `Bidding._record_bid_card` found no physical card and
  returned false and `Bidding._banish_card` matched no name in the hand, so **both hands are
  unchanged, both banish piles empty, and initiative changed on a comparison of nothing**.

The real shapes: `setup_bid` takes a card name. `initiative_bid_challenger` takes the bare string
`"pass"` (bidding ends, the caller's callback fires, the holder is never prompted) or a card name;
`initiative_bid_holder` then takes `"forfeit"` or a card name. If the bid is not what you are
testing, `"pass"` on the challenger is the clean way past the round-2 one.

```lua
-- ═══ EXEC 8 ═══  bid reward -> corner -> deploy order.
onDecisionBtn1()                            -- setup_bid_choice: btn1 = deployment_zone
-- 🔴 the colour MUST match State.pending_decision.player_key's seat, or the router
-- prints "Not your turn to choose a deployment zone" and nothing happens (setup.lua:1528).
-- S27's run said "Blue" because Blue had won the bid; read the key, do not copy this.
onChooseDeploymentZone_1(nil, "Blue")       -- (obj, colour) signature — colour is 2nd
onDecisionBtn1()                            -- deploy_order: "I go first"
return "pending=" .. tostring(State.pending_decision and State.pending_decision.type)
-- expect: pending=deploy_select
```

```lua
-- ═══ EXEC 9 ═══  stage + place, per seat.  card_obj is REQUIRED or the unit
-- stages unbound; standee_obj may be nil (logical-only unit).
-- These are the shapes S27 verified. Prefer UI_Decision.resolve(...) over
-- State.resolve_decision(...) when the table has to LOOK right afterwards (§8.1).
--
-- 🔴 ONE RESOLVE PER EXEC ACROSS THE done_staging BOUNDARY, and one per exec for
-- each PLACEMENT. Added 2026-08-16 (S30) after losing a unit to it. Staging N
-- cards in a single exec is fine; `done_staging` followed by a placement in the
-- SAME exec is not, and neither is two placements in one exec — the second
-- silently no-ops while `staged_idx = 1` still points at the FIRST staged entry,
-- so the surviving call places the wrong card, at the second card's position,
-- bound to the second card's STANDEE. Measured: Thundersteps ended up standing
-- on Cabra Mauler's spot wearing Cabra Mauler's model, and nothing was printed.
-- Poll `#State.deploy_state.staged[pk]` between calls; do not count calls.
State.resolve_decision({ card_name = "<name in hand>",
                         card_obj  = getObjectFromGUID("<card guid>"),
                         position  = { -13.5, 1.1, 13.5 } })
-- --- separate exec ---
State.resolve_decision("done_staging")
-- --- separate exec, once per staged entry, always staged_idx = 1 ---
State.resolve_decision({ staged_idx = 1,
                         position   = { -13.5, 1.1, 13.5 },
                         standee_obj = nil })
return "pending=" .. tostring(State.pending_decision and State.pending_decision.type)
```

```lua
-- ═══ EXEC 10 ═══  finish EQUIP for both seats, then the action phase opens.
onDecisionBtn1()                            -- deploy_equip_select -> "done"
return "phase=" .. tostring(State.current_phase)
    .. " pending=" .. tostring(State.pending_decision and State.pending_decision.type)
-- expect: phase=action pending=action_first_activator  (then action_select_unit)
```

**What this driver still papers over, stated plainly** (§7 is the full register):

- **Terrain and husks are skipped, not placed.** The board is empty of terrain. Any test whose
  subject is line of sight, cover, the 3″ spacing rule or husk arbitration must place for real.
- **The bid card is chosen by the driver, not by judgement.**
- **Positions are hand-picked.** There is no "give me the legal region" API; validation is a
  predicate, not a generator.
- **No standees are bound** unless you pass `standee_obj`, so nothing is visible and no Target button
  can render. Bind real models (§2, "Getting a model onto the table") before asking a human to click
  anything.

### 8.11 Real mouse and keyboard input (S99)

A drag does not need a human. `scripts/mouse/click.ps1`, `drag.ps1` and `key.ps1` send real input to the TTS window,
so TTS itself fires `onObjectPickUp` / `onObjectDrop` / `onObjectEnterZone` / `onObjectRandomize` with the host's
colour, physics and hand zones included. Used for the whole S99 audit (`docs/progress/phase_3j.md` §1.4):

- raise the window first (`screenshot_tts.ps1 -Scale 0.1`), then click / drag / key, then capture;
- camera pitch 89, distance 52 on the origin: screen = (960 + 18.4 x, 541 - 18.4 z) at 1920x1080;
- from straight above a standee's floating bar takes the click: press about (+7, +12) px off the base centre;
- a card released at the latitude of the hand strip goes back into the hand, and the drop still reaches the engine;
- the die: hover it and press R (`key.ps1 -Vk 82`); a hot-seat hand-off re-seats the host and turns the camera.

Use it when the claim under test is "a player can do this"; a handler call stays the cheaper way to reach a state.

Two traps (S99):
- the Games menu lists saves newest first, so the release save is the first tile right after `make_release.py`
  and the second after the next autosave. Capture the menu and read the tile before clicking it;
- since S99 F1 a card drop **with a colour** is ignored while the card is in a seat's hand
  (`getHandObjects()`). A driver must move the card out of the hand before `onObjectDrop("Red", card)`; the
  bot's own delivery passes no colour and is exempt.
- an autosave can land between `make_release.py` and the click: compare the save files' times once the menu is
  open (newest autosave -> the release save is tile 2).

### 8.12 Soaks, a profiler and three driver facts (S99)

- **Seeing what the bot was offered.** Wrap `Bot.answers` once per VM and log `label` of every answer for the
  decision type and unit you care about. That showed in one game why Reforge is never used (a move is always listed
  first). The same wrapper can move one answer to the front of the list: a stated seed that makes the bot run its own
  chain (pickers, target, confirm) for an action its order would not reach.
- **A profiler through the bridge.** Replace `M[k]` with a closure that times `f(...)` with `os.clock()` (it exists in
  TTS; `Time.delta_time` is capped at 0.15 s and hides long stalls), and count frames over 50 ms from a
  `Wait.frames(tick, 1)` loop with `State.pending_decision.type` as the label. Wrapping all ~1000 functions inflates
  the small ones several times over; wrap a short list for honest numbers. Leave the game alone while it runs.
- `State.phase` does not exist (it reads nil): use `State.current_phase`, or the pending decision's type.
- Unit ids differ between games of the same script (`deployed_armored_revenant_3`, `_7`): look a unit up by
  `card_name` and owner.
- **One prompt answered by the bot for a human seat:** set `State.bot_players.player1 = true`, wait (`Wait.condition`)
  until `State.pending_decision` is another table, set it back to nil and call `UI_Decision.show(State.pending_decision)`.
  The tutorial drive used it; anything that must be true of a human's answer needs real input instead (§8.11).
