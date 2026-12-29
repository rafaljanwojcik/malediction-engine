# The game sequence — engine order, and where it differs from the rules

**Status: revised 2026-08-09 for S25, amended 2026-08-14 for S27, §5 re-measured 2026-09-06 for S35;
steps 4–6 rewritten 2026-12-27 for the Decks screen (rows 4b, 4c).**
The original (2026-08-07) trace
stands for everything S25 did not touch; the **step order, the divergence table, §3 and §4 were
rewritten** against the S25 Stage A–D commits and against a real game driven from the main menu to
the action phase that night. **S27 amended §4 (two reload defects, both now fixed) and §5 (the
Seeker/deploy-HUD entry, fixed).** Where this document cites *behaviour* it names a **function**, not
a line — the S25 diffs moved several thousand lines and every line citation in the old revision had
rotted.

This is the canonical answer to *"what happens, in what order, and who is being asked?"*. Two other
documents depend on it: `docs/dev/driving_the_game.md` (how to execute each step programmatically)
and `docs/reference/game_rules.md` (the rulebook, which this reconciles against).

---

## 1. The sequence

`Phases.start_game` (`lua/phases.lua`) is the authority for steps 9–19. Everything before it is
setup UI; everything after is the round loop.

**S25 Stage B reordered it.** It now runs **placement → mulligan ×2 → setup bid → deploy**, where it
used to run mulligan → setup bid → placement. A session reading the old order will drive a live test
expecting the mulligan first, get a d20 prompt, and report the engine as broken.

| # | Step | Raised as | Answered by | Physical? |
|---|---|---|---|---|
| 0 | Mod load → main menu | — | — | — |
| 1 | **Game mode** — 6 buttons, **5 are no-op stubs** | mod XML `mod_extracts/xml_ui.xml:57-109` | `setupVeteran` → `Setup.start_standard` | click |
| 2 | Relic deck shuffled, **4 relics dealt face-up**; 4 husks cloned aside; cameras reset | — | automatic, inside `Setup.start_standard` | — |
| 3 | **Seeker selection** panel (12 seekers × Red/Blue; the Skip / custom-deck tile is gone since 2026-12-27, Custom is on the Decks screen) | XML built by `Setup.init_ui` | `Setup.select_seeker` | click |
| 4 | Seeker panel's green **"START GAME"** button (`id=seekerConfirm`) | `Setup.init_ui` | `onConfirmSeekers` → `Setup.open_decks` → `DecksUI.open` (2026-12-27; the old `Setup.confirm_seeker_selection` runs only for lessons, the tutorial, a seat on `none`, or the engine off: `Setup.decks_screen_wanted`) | click |
| 4b | **Decks screen** (`lua/decks_ui.lua`, panel `engineDecksPanel`): a half per seat, four deck icons (Official Box Deck / Malediction Stats / Male Lab pick / Custom, since S407 2026-12-29; a bot half no Custom; a Hard opponent's half shows three STYLE icons: Base / Strategist (Malediction Stats) / Strategist (Male Lab pick); under the row, the chosen icon's credit badges (`engineDecksBadges_<Cap>`, each badge with a hover text above it); no popups on the icons; each half opens on the recommended option, `DecksUI.DEFAULT_ORDER`: Male Lab pick, else Malediction Stats, else the box deck; a Hard half on Strategist (Male Lab pick)), a card wall, READY. Nothing is unpacked yet; the HUD is hidden | *(no decision: panel state `DecksUI.stage == "choose"`)* | the icons `onDecksIcon_<Red\|Blue>_<1..4>`, the link row `onDecksUrl_<Cap>` / `onDecksLoadUrl_<Cap>`, then `onDecksReadyRed` / `onDecksReadyBlue`; a driver calls `onConfirmDecks()`. A half with no human (bot, agent) is set by the human; with no human half at all the decks are confirmed at once | click |
| 4c | **Decks confirm** (`Setup.confirm_decks`): each seat's `deck_source` recorded, the pile labels spawned, the HUD's values loaded (the HUD stays hidden), then step 5 per seat; the loading bar runs inside the Decks panel (`DecksUI.stage == "loading"`). Against Hard the chosen style goes to the connector here (`AgentLink.on_hard_style_ready`) | — | automatic | — |
| 5 | **Physical unpack** — standee grid, terrain bag → tray, deck split, Seeker extracted, **Legacy card's echo_cost becomes starting echo** (`Setup.unpack_deck_box`); a Malediction Stats, Top ranked or Custom list then replaces the box's 30-card deck (`DeckBuild.replace_box_deck`) and the models are topped up | — | async; several frames | — |
| 6 | **START THE GAME**, the big button on the Decks panel (`DecksUI.stage == "start"`; held up to 20 s while the connector has not taken a Hard style). The HUD's own small prompt is not painted in this flow (it is, as before, in the old flow and after the loading failsafe) | `setup_ready` (owner: Red, or Blue when only Red is a bot) | `onDecksStart` → `UI_Decision.resolve("start_game")` → `Setup.commit_start_game`, whose first step `Setup.reveal_board` takes the Decks panel down and shows the HUD and PLAY AGAIN | click |
| 7 | **Physical deck scan** — walks `getAllObjects()`, rebuilds both logical decks by z-sign; prints `[Setup] Deck scan: player1=N, player2=M` (`Setup.populate_decks_from_table`) | — | automatic | — |
| 8 | Bid zones spawned; hot-seat recomputed | — | automatic | — |
| 8b | **The agent's planning step** (2026-12-23): only in an agent game whose connector has the game plan on (its hello's `game_plan`). The agent's seat plans; nobody else's prompt comes before it ends (plan stored, `plan skip`, or Switch to Normal). Otherwise skipped, and step 9 follows at once | `agent_plan` (Blue, the agent's) | the connector's `plan_done` (`AgentLink._end_planning`), or the agent's answer | — |
| 9 | **Terrain-order roll-off (D2)** — player 1 rolls, then player 2; recursive on tie | `setup_bid_tiebreak_roll`, with `context.label = "TERRAIN ORDER"` | **physical d20** | **roll** |
| 10 | **Terrain placement** — alternating, ≤4 each, largest-unplaced-first | *(no decision — see §3)* | **drag pieces**, or both press "Skip rest" | **drag** |
| 11 | **Husk placement** — 4 total, mandatory, no skip | *(no decision — see §3)* | **drag husks** | **drag** |
| 11b | **Opening shuffle (S51, CA-37)** — each seat's deck is shuffled once through the guarded `Phases.shuffle_deck_if_synced` at its own `start_mulligan`, BEFORE its first draw; silent on success, a pink refusal line when the logical and physical decks disagree (then that seat's seven are unshuffled); skipped on a resume with a dealt hand | *(no decision)* | automatic | — |
| 12 | **Mulligan — player 1** (a loop, ≤5 times, hand 7→2) — **this is where the hand is dealt** | `mulligan` | btn1 keep / btn2 mulligan | — |
| 13 | **Mulligan — player 2** | `mulligan` | as above | — |
| 14 | **Setup bid — player 1**, then **player 2** | `setup_bid` ×2 | **drag a card to the bid zone** | **drag** |
| 15 | Both cards flip face-up in place, chat line, 3 s hold (D12; S98) | — | automatic | — |
| 16 | *(on an echo-cost tie)* d20 roll-off, both players, recursive | `setup_bid_tiebreak_roll` (no label) | **physical d20** | **roll** |
| 17 | Winner picks their reward: **zone** or **initiative** | `setup_bid_choice` | btn1 zone / btn2 initiative | — |
| 17b | **Initiative becomes visible (S51, CA-36)** — `Bidding.set_initiative` fires `on_initiative_changed` (forced here even when the seeded player1 keeps it); the initiative token slides from its neutral home (−22, 1, 0) to the holder's spot (±2.0, 1.0, ∓16.5) beside that seat's d20, and the HUD info row marks the holder's cell `[INIT]`. Nothing is marked or moved before this step — `State.initiative_assigned` is the predicate. From round 2 the per-round bid / forfeit and Seize the Initiative move it the same way | — | automatic | — |
| 18 | **Deployment-zone corner** — 4 buttons on the battlefield | `deployment_zone_choice` | `onChooseDeploymentZone_1..4` | click |
| 19 | → **deploy phase** | — | automatic | — |
| 20 | **Deploy order (D4)** — the initiative holder picks who deploys first | `deploy_order` | btn1 "I deploy first" / btn2 "P*n* deploys first" | — |
| 21 | **Deploy: staging** — pick cards, echo paid on stage | `deploy_select` | card pick / `done_staging` / `pass` | **drag** |
| 22 | **Deploy: placing** — drop the standee, binds `unit.guid` | `deploy_place` | position + object / `done` | **drag** |
| 23 | **Deploy: equipping / swapping (D6, D7)** — auto-skipped only when neither an equip nor a swap is available | `deploy_equip_select`, `deploy_equip_target`, `deploy_swap_source`, `deploy_swap_target` | card + target pick | — |
| 24 | Hand off; other player repeats 21–23 | — | — | — |
| 25 | → **action phase**; the initiative holder picks who activates first, **or defers (D5)** | `action_first_activator`, then `action_select_unit` | btn1/btn2, then click a unit | click |
| 26 | **Each activation: the opponent's quiet-point window, then the action menu (S79, R-28)** — before EVERY `action_choose_action` menu (the first of the activation and each re-raise after an action or spell) the NON-active seat may cast a proactive swift; nothing is raised when it holds none, has prompts off, or is a bot. No window between activations | `proactive_swift_window` (other seat), then `action_choose_action` | card click / drop or Pass; then the active player's menu | — |

**Round 1 skips the refresh phase entirely** (`_enter_deploy`, inside `Phases.start_game`) — no echo
gain, no 2-card draw, and **no initiative bid**. That matches `game_rules.md:109`.

**The hand is empty for the whole of placement.** Confirmed live: `#player1.hand == 0` at every
terrain and husk step, `7` immediately after the mulligan. This is rules-correct — §3 draws the hand
*after* terrain — but it surprises people, and the draw itself happens inside
`Bidding._mulligan_round`, not in a separate deal step. A test that asserts on hand contents before
step 12 is asserting on an empty table.

### Three traps in the above

🔴 **Steps 1–6 are a chain, and a driver must walk all of it.** The "Answered by" column names
`Setup.commit_start_game` at step 6, and that is an invitation to a mistake that cost most of S27:
calling it directly to skip steps 1–5. **Never do that.** Steps 4b–4c (the Decks screen and
`Setup.confirm_decks`; before 2026-12-27 step 4's `Setup.confirm_seeker_selection`, still the path for
lessons, the tutorial and a `none` seat) are what run `Setup.unpack_deck_box` per seat, the real deck
source, and Start (`Setup.reveal_board`) is what shows the engine HUD; step 1 (`Setup.start_standard`, via the
game-mode button) is what *clones* the relic deck, the initiative token, both Mastery Trackers and all
four husks onto the table. Reach past them and the resulting state — hidden HUD, empty decks, no
husks, the mod's own menus still up — is one no player can reach, and every part of it presents as an
engine defect. S27 published three false findings from exactly that state. The programmatic driver for
the whole chain is **Step 0 of `docs/dev/driving_the_game.md`**; the retraction is `phase_2n.md` §1.

**There are two different buttons whose label contains "START GAME"**, and the Decks screen and the
physical unpack sit between them. The seeker panel's green `START GAME` (`Setup.init_ui`,
`id=seekerConfirm`) *opens the Decks screen*; the unpack starts when every human half has pressed READY
(`Setup.confirm_decks`); the Decks panel's `START THE GAME` (`engineDecksStartBtn`, `onDecksStart`)
answers `setup_ready` once both seats are unpacked, and *starts the terrain-order roll*. 🔴 **A driver
that polls for `setup_ready` straight after `onConfirmSeekers()` waits forever** — the Decks screen is
waiting for its READY; call `onConfirmDecks()` first. In the old flow (lessons, tutorial, a `none`
seat) the HUD's `Start the Game` (`UI_Decision._show_setup_ready`) is raised once `pending_unpacks`
hits 0 in `Setup.confirm_seeker_selection`, as before; it is also the way on after the Decks loading
failsafe (a seat that never finished unpacking: `Setup._decks_load_timed_out`).
The HUD prompt now says so in as many words ("Start the Game (this HUD button) rolls for terrain
order, then terrain and husk placement. Mulligan and the setup bid come after") — before S25 it said
the button began the mulligan, which was the first thing a player read about the new sequence and
named the wrong step.

**The round-1 bid is the SETUP bid, not the initiative bid.** They are different flows deciding
different things:

| | **Setup bid** (`Bidding.start_setup_bid`) | **Initiative bid** (`Bidding.start_initiative_bid`) |
|---|---|---|
| When | Once, pre-game | Every refresh, i.e. **round 2+** |
| Who | Both players, p1 then p2 | Challenger, then holder may contest |
| Pass? | **No pass. No buttons at all** — `UI_Decision._show_setup_bid_cards` passes `nil, nil` | Yes, btn1 = Pass |
| Decides | Initiative **and** both deployment zones | Initiative only |
| Ties | Physical d20 roll-off, recursive | Tie goes to the **challenger** — no roll |
| Cost | Both cards always banished | Free if the challenger passes |

Because the setup bid renders **no buttons**, a tester looking for a Pass button will conclude the
game is frozen. It is waiting for a card to be dragged into the bid zone.

---

## 2. Where the engine disagrees with the rules

Thirteen divergences were recorded on 2026-08-07. **Twelve were closed in S25; D8 was ruled out.**
Rows are kept rather than deleted — the value of this table is that it records what was
investigated, and a deleted row invites the same investigation next year.

📓 **Scope: this table is the SETUP route only, and it is history.** Divergences the engine plays
**deliberately today** — accepted rules departures, deferred mechanics, and the asymmetries a scripted
caller reaches that a seat cannot — live in the register,
[`deferred_interactions.md`](deferred_interactions.md). That is the decision record; this table is the
S25 audit trail. Add new rulings there, not here.

⚠️ **`D1`–`D13` here are the S25 rules divergences and have nothing to do with `S27-D1`–`S27-D4`**,
the four high-severity defects found and fixed in S27: **S27-D1** engine XML appended twice on a
re-push (a hidden-information leak); **S27-D2** terrain skill handlers dying on load (§4);
**S27-D3** the Seeker invisible to the deploy HUD (§5); **S27-D4** a reload during the setup bid
stranding the physical card (§4). The S27 set is always written with the `S27-` prefix, here and in
the Lua comments. Grepping for a bare `D2` will land you on the wrong one.

| ID | Rules say | Status | Where |
|---|---|---|---|
| **D1** | §3 is explicitly ordered: terrain → husks → … → draw hand → setup bid (`:67,72,78,92,96`) | ✅ **Fixed** (S25 Stage B). `Phases.start_game` now runs placement → mulligan ×2 → setup bid → deploy | `Phases.start_game` |
| **D2** | "Roll a die → winner places [terrain] first" (`:73`, `:713`) | ✅ **Fixed.** `Bidding._setup_bid_tiebreak` generalised into `Bidding.roll_off`; winner recorded in `State.placement.first_turn`, read via placement's `_first_turn()` (falls back to the initiative holder for pre-D2 saves and `Bidding`-less builds) | `Placement._roll_first_turn`, `Bidding.roll_off` |
| **D3** | "Alternate placing terrain: large → medium → small" (`:74`) | ✅ **Fixed**, as an **ordering**: the piece you drop must be the largest still unplaced **in your own tray**, within a relative tie band. Area comes from `obj.getScale()` — the stage names are erased by `set_terrain_count` and `entry.size` is bag-ordinal, so neither could carry it. Fails **open** when a tray entry has no measured size | `Placement.check_size_order` |
| **D4** | "The initiative player **chooses** who deploys first" (`:120`) | ✅ **Fixed.** `deploy_order` raised on phase entry to the initiative holder; refusal falls back to the pre-D4 default | `Phases._prompt_deploy_order` |
| **D5** | "Initiative player chooses who activates first (**or defers**)" (`:148`) | ✅ **Fixed.** `action_first_activator`; **defer is the second button, not a third state**. Writes `State.activation_order.first_activator` and deliberately **not** `last_player`, which would silently close Seize the Initiative's swift window for the whole game | `Phases._prompt_first_activator` |
| **D6** | FAQ: a unit deployed engaged **CAN** be given attachments (`:137-138`) | ✅ **Fixed.** Predicate is now *(not engaged) OR (deployed this phase)*, gated behind an **opt-in** `opts.deploy_phase` so Reforge — an action-phase skill where `deployed_this_round` is still true — does not inherit it. Needed an `Engagement.update()` refresh too: `_engaged_pairs` is a cache nothing on the deploy path rebuilt, so a unit placed engaged passed the old filter *by accident* | `Phases._get_equip_targets` |
| **D7** | Deploy-phase ally↔ally attachment swap (`:142`) | ✅ **Fixed**, at unit granularity. Both unequips precede both equips with a rollback — two units each holding one item cannot exchange in any one-way order. Once-per-phase ledger in `State.deploy_state.swapped`; 1" is rim-to-rim via `Movement.is_within` | `Phases._get_swap_partners`, `Phases._deploy_swap_execute` |
| **D8** | Pre-setup side-deck swap after seeing the opponent's Seeker (`:638`) | ⛔ **Ruled out, not carried.** `grep -rn "side_deck" lua/` returns **zero hits**, and the mod ships no side-deck object — there is nothing to swap to. Building it would be building blind. Record as a decision | — |
| **D9** | Husks are markers "on the battlefield" (`:433`) | ✅ **Fixed.** Rim-aware bounds check + a projection push, plus the battlefield-envelope early-out the terrain branch already had (without which every nudge inside the off-mat husk tray printed a red rejection) | `Placement.validate_husk_placement` |
| **D10** | "outside obstacles"; short = <1", tall = ≥1" (`:81`, `:367-368`) | ✅ **Fixed.** One predicate, `Placement._is_obstacle_region`, returns true for `tall` **and** `short`, and both the validator and the keep-out overlay call it — when they carried separate copies the overlay lied | `Placement._is_obstacle_region` |
| **D11** | Silent on both | ✅ **Fixed.** Husk spacing is rim-to-rim like everything else (G6); all four hardcoded copies of the `10` retired into `Placement.HUSK_HUSK_DISTANCE` | `Placement.husk_min_center_distance` |
| **D12** | "place one card face-down. **Reveal simultaneously**" (`:102`) | ✅ **Fixed** — see below; it was ~70% already implemented and the remaining leaks were not the obvious one | `Bidding._reveal_and_pause`, `Bridge.conceal_bid_card` |
| **D13** | No tolerance concept | ✅ **Fixed** to the extent it can be: one constant, `Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.5`, read **at call time** by placement, bridge and movement, and the two silent nudge sites now announce in chat like the deploy site already did. The tolerance itself is a deliberate keep | `Config.PLACEMENT_AUTOCORRECT_TOLERANCE` |

### D12 in detail, because the obvious part already worked

The **reveal** half was never broken: both cards are turned face-up only after player 2's decision
callback runs. The three real leaks were on either side of it.

1. **A face-up window before Confirm.** The bid zone is one trigger covering the whole battlefield,
   so a card dropped face-up sat in plain sight of the opponent for as long as the bidder took to
   press Confirm. `Bridge.conceal_bid_card` now flips it at *zone-entry* time, with a
   `Wait.condition` re-flip for the release (TTS's drop-snap reverts any `setRotation` issued while
   `held_by_color` is set). Deliberately **no timeout argument** — `Wait.condition`'s 4th argument
   runs *instead of* the success function, i.e. only ever on a still-held card, which restored the
   leak in full. `Bridge.return_bid_card_to_hand` restores face-up on an undo, or the player gets
   back a card they cannot read for the rest of the game.
2. **The holder's prompt printed the challenger's card name.** `initiative_bid_holder`'s context
   carried `challenger_card` and the UI printed it verbatim ("Challenger bid: Flame Strike"). That is
   strictly worse than a face-up card on the table: a player can decline to look at the table, but
   not at their own prompt. The field is gone; `challenger` (who, not what) stays, because that is
   public the moment a card lands in the shared zone.
3. **The reveal was invisible.** `Bridge.reveal_bid_cards` issues `setRotation`; the banish path then
   issues `setPositionSmooth` + `setRotation` in consecutive statements, and TTS renders **one frame
   after the whole call chain returns** — so a reveal with no real time after it is pixel-for-pixel
   identical to no reveal. Statement order was not the fix; **time** was.
   `Bidding.REVEAL_PAUSE_SECONDS = 3.0` (1.5 until S98), plus a chat line that survives a headless VM and the
   scroll-back.

The pause then had to be partitioned: `_reveal_and_pause` **settles the logical outcome
synchronously** (`State.initiative`, the banish lists, who won) and defers only the presentation and
the next prompt. An earlier cut deferred `State.initiative` itself, so for 1.5 s the bid was over
with no decided winner. `busted` could not see it — `spec/tts_mock.lua` ran `Wait.time` inline and
collapsed the pause to zero width. That blindness is now closed
(`_tts_mock.wait_time_defer(true)`).

### What D1 changed strategically

The deployment-zone choice is reached *inside* the setup-bid continuation
(`Bidding._setup_bid_winner_chooses`), and placement now runs before all of it — so **you place
terrain and husks before anyone owns a corner, and bid for the corner knowing the layout**, which is
what §3.7 intends. Confirmed live: at `deployment_zone_choice`, `husks_placed == 4`; under the old
order it was 0.

What made the move safe is that `Placement.validate_terrain_placement` and
`validate_husk_placement` already reject overlap with **all four** `Config.DEPLOYMENT_CORNERS`, so
placement never depended on which corner had been claimed. What it *breaks* is
`Setup.choose_deployment_zone`'s zone-3/4 battlefield mirror, which moves physical terrain without
touching `State.terrain_pieces`; that path now refuses loudly on a populated board rather than
silently desyncing every engine position.

⚠️ `docs/progress/phase_2h.md` justified the *old* order with *"the rules order is mulligan →
initiative bid → terrain placement"*. **That sentence was unsupported** — there is no initiative bid
in §3 at all, and terrain precedes the hand draw. It is recorded here so nobody re-derives the old
order from it.

### Numbers that DO match, so nobody re-derives them

30×30 board (`Config.BATTLEFIELD_BOUNDS`, ±15), 6" quarter-circle deployment zones
(`Config.DEPLOYMENT_ZONE_RADIUS`), diagonal-opposite pairing, 4 terrain per player
(`Placement.PIECES_PER_PLAYER`), 4 husks, 7-card hand, 5 mulligans, 15-relic deck with 4 face-up,
echo from the Legacy card, round 1 skipping refresh, reinforcement being round-2+ only, no rank
filter on deploy-phase equips, 40 mastery.

Spacing, restated after S25 because two of these moved:

| Quantity | Value | Constant |
|---|---|---|
| Terrain ↔ terrain | 3" **rim-to-rim** (was already: `Geometry.polygon_min_distance` is edge-to-edge) | `Placement.MIN_TERRAIN_SPACING` |
| Husk ↔ husk | 10" **rim-to-rim** = **10.8" centre-to-centre** (10 + 2 × 0.4 base radius) | `Placement.HUSK_HUSK_DISTANCE`, `Placement.husk_min_center_distance()` |
| Husk base radius | 0.4" | `Placement.HUSK_BASE_RADIUS` |
| Auto-correct nudge | 0.5", one constant read at call time by placement, bridge and movement | `Config.PLACEMENT_AUTOCORRECT_TOLERANCE` |
| D3 size tie band | 0.30 on **area** (≈16% linear) — derived from the real per-piece scales in `data/terrain_textures.json`; must be ≥0.247 to merge Noxious Fleshgardens' smalls and <0.353 to keep Astarian Pathways' medium/large distinct | `Placement.SIZE_ORDER_TIE_BAND` |
| Bid reveal hold | 3 s (S98) | `Bidding.REVEAL_PAUSE_SECONDS` |

The husk-stage keep-out lines mark where the new husk's **base** must stay outside (owner, 2026-12-05): a
placed husk's ring has radius 10.4" (`Placement.husk_keepout_ring_radius()`, the 10.8" centre threshold less the
new base's 0.4"), and obstacle regions are drawn on their own edges. Ring and validator read the same constants, so
they cannot drift again.

---

## 3. Placement runs on a different channel from everything else

`lua/placement.lua` still raises **no decisions of its own** — `set_pending_decision` and
`enqueue_decision` both return zero hits there. The terrain and husk stages run with
`State.pending_decision == nil`, on a parallel channel: `State.placement.pending_drop` →
`Events.fire("on_pending_drop")` → `ui.lua`'s module-load listener.

**Corrected for S25:** the old claim that *"placement raises NO decisions at all"* is now partly
false. `Placement.activate` **delegates** to `Bidding.roll_off`, which raises two
`setup_bid_tiebreak_roll` decisions (the D2 terrain-order roll) *before* placement starts. So:
placement is bracketed by a real decision at the front, and is decision-free from
`Placement.start()` onward.

Consequences worth knowing before debugging anything in this window:

- The seat swap and hand-resync in `State._on_pending_decision` (`main.lua`) **never fire** during
  the drag stages. Placement swaps seats itself (`Placement._set_tts_turn_indicator`). They *do*
  fire for the two roll prompts.
- The per-seat click gate keys off `_current_prompt_owner`, which
  `UI_Decision._show_placement_stage_banner` must set on **every** repaint.
- **"Skip rest"** is the terrain stage's btn1, intercepted in `ui.lua` ahead of the decision-type
  mapping. Both players must press it. It is the only in-game exit from terrain, and it is
  **irreversible**: the terrain→husks transition calls `Placement._destruct_unplaced_and_bags()`.
- **The husk stage has no skip and no button.** All 4 are mandatory
  (`Placement._placements_needed_in_stage` returns 4 for `"husks"`); the only escape is the debug
  `Auto Husks` button.

### The drop channel is gated — `stage` is not the predicate

`Placement.activate` became **asynchronous** in S25 (it waits on two physical d20 rolls). That opened
a window in which `State.placement.stage` already read `terrain_1` but `Placement.start()` had not
run, `turn` was still `reset()`'s seeded 1, and nobody had won the right to place anything.
`main.lua`'s drop router gates only on `stage ~= "done"`, so a piece dropped in that window was
accepted: **physically on the mat, absent from `State.terrain_pieces`, invisible to every later
spacing, keep-out and line-of-sight check.** No spec could see it — both harnesses resolve the roll
synchronously.

The fix is a serialized `State.placement._drops_open`:

- `Placement.start()` opens it (first statement, deliberately); `Placement.reset()` and
  `Placement.complete()` shut it.
- **`Placement.drops_open()` is the correct readiness predicate. `stage ~= "done"` is not, and never
  was** — `reset()` and `set_terrain_count()` both write a terrain stage.
- A refused drop goes home via `Placement._refuse_drop` rather than being left standing, and reports
  as consumed so no other router touches it. The gate sits **after** the battlefield-envelope
  early-out, so shuffling pieces around your own tray during the roll is not lectured about.

### Keep-out arcs are drawn for the whole placement window

`Bridge.show_placement_keepout_zones` existed with **zero callers**. Under D1 nothing else could
cover for it: the per-player deployment arcs are gated on `State.deployment_zone`, which is nil for
the entire placement window by construction (the corner is claimed in the setup bid, which now runs
*after*). Without the overlay a player places terrain blind against four invisible 6" keep-outs and
meets them only by being refused.

It is now raised in `Placement.start()` and taken down in `Placement.complete()` (before the
completion event fires) and in `Placement.reset()`. **Confirmed live 2026-08-08:** 4 arcs up during
placement, 25 points each, colour `1.00 / 0.65 / 0.10` — exactly `Bridge.KEEPOUT_ZONE_COLOR`. Gone
after `Placement.complete()`, replaced by the yellow 37-point contested halos; at deploy the board
carries a red arc, a blue arc and the 4 halos, and no amber.

🔻 **Answered 2026-08-10 — do not re-ask.** This line asked whether the amber keep-out arcs were
distinguishable from the assigned-zone arcs. The user checked, they were not, and **the design
changed as a result** (the arcs were replaced and iterated with them at the table), so the question
no longer describes what ships. The standing list of what still needs a human is
[`live_verification_debt.md`](../dev/live_verification_debt.md).

---

## 4. Reload mid-setup — better, and differently lossy

S25 fixed the worst of this and moved the rest; **S27 closed the two that were left** — the setup-bid
card strand (S27-D4) and the terrain-handler loss at the end of this section (S27-D2). Recorded
because it will look like a bug.

**Reload during terrain/husk placement no longer strands the game.** It used to: `State.placement`
is serialized, so the state machine survived — but the only thing that advanced setup → deploy was a
runtime `Events.on("on_placement_complete", …)` closure registered inside `Placement.activate`, and
events are not serialized. Placing the last husk then set `stage = "done"`, hid the banner, and the
deploy phase was never entered. It took a second reload to get out. Now:

- `Placement.rehydrate_after_reload` (called from `main.lua`'s onLoad) puts the keep-out overlay back
  — it is `Bridge` module state, and onLoad clears the whole vector layer — and, if the reload landed
  *inside the roll window* (`_drops_open` false), **re-runs the terrain-order roll**, which is what
  stops the drop channel latching shut forever.
- The recovery for a reload *after* `start()` runs through the HUD: onLoad re-raises `setup_ready`,
  and `Phases.start_game`'s placement-gate **refusal branch** now re-arms the completion continuation
  (`Events.off` first, because `Events.on` does not dedupe on `source_id`) and re-fires
  `on_placement_started` so the stage banner and its "Skip rest" button come back. A bare `return`
  used to consume the one prompt the player had left to click.
- ⚠️ The button the player must press to recover is still labelled **"Start the Game"**, in the
  middle of a half-finished placement. It does not restart anything, but it does not look that way.
- **A reload between the Decks confirm and Start (2026-12-27)** brings the Decks panel back at its
  START THE GAME state (`State.decks_stage == "loading"`, saved; `main.lua` calls
  `Setup.check_decks_after_reload` and `DecksUI.reopen_at_start`), with the HUD still hidden. A seat
  whose unpack or list build had not finished when the save was taken (its `deck_source.in_place` is not
  `true`) is named in chat; nothing re-runs the cut build, the deck on the table is the one played and
  its models are laid out at Start. After Start (`decks_stage == "done"`) a reload behaves as above,
  through the HUD's own prompt.

**The resume no longer deals a second full hand.** The draw in `Bidding._mulligan_round` was
unconditional, so a resume dealt 7 more on top of the 7 that came back with the save (and, with
Bridge loaded, moved seven more physical cards). It now detects the resume from the hand itself and
recovers the ladder position from the hand size — after *k* mulligans the hand holds
`STARTING_HAND_SIZE - k`, so the size **is** the counter and it already survives the save. Without
that, the resume also refunded every mulligan already spent.

**What D1 moved.** Because placement is now the *first* interactive step, a mid-setup reload is far
easier to hit — and the stranded remainder is larger: mulligan + setup bid + corner + deploy, where
it used to be just deploy.

**A reload during the setup bid stranded the physical card — S27-D4, now FIXED.**
`State.pending_decision` is not serialized, so the reload re-raises `setup_ready` →
`Setup.commit_start_game` → `Phases.start_game`, which sees `State.placement.completed` and resumes
at the mulligan. Meanwhile the card already dropped in the bid zone is physically out of the hand
zone, `Bridge._bid_card_objects` is module state and is gone, and `Bidding._banish_card` never ran —
so the card sat face-down on the battlefield (D12 conceals it at drop time) with nothing in the
engine able to name it, unreadable by either player for the rest of the game.

The mechanism was recorded backwards in the plan text and is now **confirmed live** (2026-08-14):
nothing removes the card from `State.players[pk].hand` at any point in the drop → conceal → confirm
sequence. After `State.resolve_decision("Great Shield")` for player1, `#State.players.player1.hand`
was still **7**; both hands only fell to **6** once player2 had answered too. So the logical hand
keeps the bid card for the *whole* window in which a reload can land — a fixer sent at the "removed
from hand too early" half would have found nothing.

The fix records the card's GUID on the player table at the instant the bid is confirmed (so
`State.serialize`'s existing deep-copy of `State.players` carries it for free) and reconverges on
load via `Bidding.rehydrate_after_load`, with the **logical hand as arbiter**: still in hand → the
bid never resolved, hand the card back; not in hand → `_banish_card` already credited the banish
list, send the card on to the banish pile. A bid-zone rescan was rejected because the bid volume
(`BID_ZONE_SCALE` halved to ±7.5) and `zone_of`'s ±5 ownership split disagree, and the overlapping
band cannot say whose card it found. `Bridge.resync_hand_from_physical` is **not** an alternative
here and never was — though the *reason* changed in S28. It used to be that its
`type(_G.Player) ~= "table"` guard is always true in TTS (`Player` is userdata), so it was a live
no-op. **S28 repaired that gate, then deleted its only production caller**: switching the rebuild
on produced three data-loss findings, the worst being that a successful recovery committed BOTH
seats' rebuilt hands, so a player who touched nothing lost cards. It survives as a manual /
live-driving repair tool with no automatic caller. The conclusion is unchanged; the fact behind it
is not.

**Terrain skill handlers were not rehydrated on load — S27-D2, now FIXED.** `State.terrain_pieces`
is serialized, so after a reload the pieces came back intact while their event subscriptions — which
live in the Lua VM and die with it — did not. `EffectRegistry.rehydrate_after_load` covers units and
legacies only, and `debug_overlay.lua`'s documented recovery path cannot help because it skips any
GUID already in `State.terrain_pieces`. **Same bug class as the legacy-registration bug S23 found
live.**

Reproduced live 2026-08-14: one Boosting piece registered through the production entry point
(`Terrain.register_terrain`, the same call `Placement.confirm_pending` makes at drop time), then the
load path run — `Events._handlers` emptied (a VM restart's only effect on the bus), a
serialize/encode/decode/deserialize round trip, then `EffectRegistry.rehydrate_after_load()`. Terrain
listeners **1 → 0**, with `State.terrain_pieces` still holding the piece and its `Boosting` skill.

⚠️ **The blast radius recorded here was wrong, in both directions.** `Terrain._register_skill_handlers`
(`lua/terrain.lua`) registers listeners for exactly two skills:

| Skill | Listeners |
|---|---|
| **Boosting** | 1 — `on_compute_stat` |
| **Hazardous** | 2 — `on_activation_start` + `on_move_resolved` |

Three in total, matching `Terrain._skill_handler_source_ids`' three ids and `Terrain.reset`'s three
`Events.off` calls. **Obscuring is not a listener at all** — it is polled through
`Terrain.check_obscuring`, as Arcane is through `Spells.get_echo_cost` and Concealing through
deployment validation. None of those three ever held a subscription, so none of them was ever broken
by a reload. Hazardous, which an earlier summary called unaffected, was — so the old wording was
wrong in both directions at once: one skill listed that never subscribed, one omitted that did.

The fix is `Terrain.rehydrate_after_load`, called from `main.lua`'s onLoad. It is **idempotent** —
`Events.on` appends unconditionally and does not dedupe on `source_id`, so a second call would stack
a second Boosting handler (+4 SPD) and a second Hazardous tick; each entry's source ids are swept
with `Events.off` before re-registering, which also makes it safe on a warm VM.

---

## 5. Dead and vestigial paths on the setup route

Findings from the 2026-08-07 audit, re-checked 2026-08-09, 2026-08-14 and 2026-09-06 (S35). None of
them fixed unless marked. The S35 re-check measured the first three rows against `lua/` again: the
Ambush row had gone stale and is corrected below; **`Movement.validate_deployment` and
`State.deployment_player` are unchanged and still hold.**

- **~~`Terrain.can_deploy_on_concealing` has no production caller~~ — FIXED (S28 Stage D).**
  `game_rules.md:515` ("Ambush: can deploy on concealing terrain") is now enforced on the real deploy
  path. The geometry lives in `Terrain.concealing_deploy_ok` (whole base inside the Concealing
  footprint, and clear of every obstacle region of *every* registered piece); `Bridge.validate_placement`
  is the production caller, reaching it through `Bridge.ambush_deploy_ok` **before** the round gate, so
  Ambush is a round-1 rule rather than a reinforcement-only one. `Terrain.can_deploy_on_concealing`
  survives as the unit-id-shaped entry point and **delegates** to `concealing_deploy_ok` rather than
  keeping its own copy — it is no longer the decoy it was for its whole life before S28. The affordance
  is drawn too (`Bridge._render_overlays`, eroded by the deployer's real base radius).
- **`Movement.validate_deployment` is uncalled** (still true, S35) — nothing in `lua/` references it;
  deploy placement is actually gated by `Bridge.validate_placement` and clamped by
  `Bridge.clamp_to_deployment_zone` (called from `ui.lua`'s place-confirm).
- **The Seeker was invisible to the deploy HUD — S27-D3, now FIXED.**
  `Bridge.get_deployable_cards` walked `player.hand` only, and the Seeker never enters the hand — it
  sits at its own zone slot — so a seeker that staged perfectly well was simply absent from the
  count. Reproduced live 2026-08-14 on an honestly driven round-1 `deploy_select`:
  `get_deployable_cards('player1')` returned **3** (Knight of Astaris, Armored Revenant, Citadel
  Crossbowman) while `seeker_card = "Sigrith Andravos"` and `seeker_deployed = nil` — and
  `State.resolve_decision({ card_name = 'Sigrith Andravos' })` staged it, echo 25 → 15. So the HUD
  read "3 deployable" to a player whose strongest piece was deployable and unlisted. The lister and
  `Bridge.stage_unit` now share one predicate, `_seeker_available`, so the count and the validator
  that answers the drop cannot drift.
- **`State.deployment_player` still has no readers anywhere in `lua/`** (re-measured S35: three
  writes, zero reads) and is not in `State.serialize`'s list. *(Partly fixed in S25: all three writers —
  `Bidding._setup_bid_winner_chooses` ×2 and `Setup.choose_deployment_zone` — now agree on
  `player_key`. It used to be a TTS colour on the setup side, which is how a field acquires two
  types and nobody dares read it.)* Still documented as live state in `ui_flow_design.md:119`.
- **`State.initiative_player` is a harness-only field**, but placement's `_initiative_turn` prefers
  it over `State.initiative`.
- **Duplicate XML id**: two elements share `id="chooseAllegiance"` (`mod_extracts/xml_ui.xml`
  lines 85 and 103).
- **Seeker confirm needs only ONE side selected**, which would leave the other player deckless —
  recoverable, because `Phases.start_game`'s empty-deck guard refuses to start with a message.

### A static mismatch that is NOT a defect — settled live

`ZONE_BUTTON_POSITIONS` (`lua/setup.lua`, object-**local**) and `Config.DEPLOYMENT_CORNERS`
(`lua/config.lua`, **world**) have **indices 1↔2 and 3↔4 transposed** — same `z`, opposite `x` in
each pair — and the emitted `zone_id` indexes the world table directly. Nothing trips on it
statically, because the diagonal-opposite property survives the swap: `OPPOSITE_ZONE` pairs {1,4}
and {2,3}, and so do both tables.

✅ **Checked live 2026-08-07 and it behaves correctly** — the user picked a corner as P2, *that*
corner lit in their colour, and the diagonal opposite lit in the opponent's. The object-local
positions are transformed by the battlefield's live rotation/scale, which cancels the difference.
Re-confirmed 2026-08-08 under the D1 order: `p1zone=1`, `p2zone=4`, diagonal-opposite, with
initiative going to the player who did *not* take the zone.

**Do not "fix" one table to match the other.** They are in different coordinate spaces; aligning
them on paper would break the behaviour that currently works.

## 6. Reaction points added by the December 2026 FAQ, batch 2 (S289)

Owner's rulings of 2026-12-23 (`docs/decisions.md`, "December 2026 FAQ, batch 2"). Each is a
`proactive_swift_window` step (`SpellsSwift.STEP_SWIFTS`; Flow class B; a bot seat is never asked) or a window
reopened:

- **`enemy_channel`** (For Hate's Sake only, while quickened): a channel's cast is payment -> `on_spell_played` ->
  Spellbreaker -> the `spell_play` counter window (its context carries no targets now) -> the held slots (a held
  walk's remaining choices) -> **the caster's opponent may cast For Hate's Sake** -> Spell Immunity -> the resolver
  (`Spells.play_spell`: `counter_done` runs the held walk, then `resolve_after_step` offers the step).
- **`charge_declared`** (For Hate's Sake only): a charge (the activation's, or a granted one) is declared and its AP
  spent -> **the charger's opponent may cast For Hate's Sake** -> the charge is checked again (a charger gone is
  handed off; an impossible charge ends without being performed) -> the free hits -> the move -> the attack.
- **The redirected declaration**: after a Shifting Winds redirect, `attack_declared` opens again for the new target
  (`redirected = true`; its owner answers; Shifting Winds only), again after each further redirect
  (`Actions.follow_redirects`).
- **`activation_start`**: the active seat is now offered every proactive swift it can cast (was Brutal Outburst
  only), before `on_activation_start` (Regeneration) -- only when at least one activation-start effect will apply to
  this activation (`SpellsSwift.activation_start_effects_apply`; a source whose gate is not known counts); the other
  seat still Brutal Outburst. The step is Flow class A: a save at the offer reloads into the step again
  (`current_activation.start_triggers_pending`, `Actions._activation_start_step`), and the triggers fire once.

## 7. The order of two players' effects on one defeat (December 2026 FAQ p51, S290)

A new decision, `defeat_effect_order` (Flow class B; `Combat.ask_defeat_effect_order`), at the initiative seat, raised
only when both effects are available and that seat holds the hand-gated one; a bot seat is never asked (today's order):

- **Death Throes + Back for More** (`Combat.process_defeat`, async arm): `_defeating` set -> the defeat payload built ->
  **the order prompt** -> either today's order (`on_unit_defeated` fires, its drain -- Death Throes' damage -- then the
  `enemy_defeated` window, then the rest of the defeat) or, Back for More first: **the `enemy_defeated` window** (Back
  for More deploys its unit in the defeated unit's place) -> `on_unit_defeated` fires (Death Throes takes its targets
  now, the deployed unit among them) -> its drain -> the rest of the defeat, with no second window.
- **Last Wail + Liastrum Transmuter** (either Last Wail door: the lethal door in `Combat.apply_damage`, or
  `Combat.offer_before_defeat`): Last Wail's continuation runs -> **the order prompt** -> either today's order (the
  `last_wail` offer, the defeat, then `liastrum_transmuter` from `on_unit_defeated`) or, Liastrum Transmuter first:
  the `liastrum_transmuter` offer (and its spell) -> the `last_wail` offer -> the defeat, whose `on_unit_defeated`
  does not offer Liastrum Transmuter again.

