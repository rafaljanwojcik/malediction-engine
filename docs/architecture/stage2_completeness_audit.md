# The Stage 2 completeness audit (2026-09-06)

**Why this exists.** The session owner asked, before planning Stage 3: *"I need to be sure we
actually implemented everything from Stage 2 — did we finish the pathing? We were supposed to
implement pathing algorithm so that movement is not executed in straight line only."*

Pathing had **not** been implemented *(it is now: S80, CA-15 CLOSED, contract G46 — every tier of this audit is complete)*. It was recorded exactly once, in `phase_2b.md:72` ("Full
waypoint pathing deferred"), re-affirmed as a "pragmatic enforcement" in `phase_2h.md:2388`, and
appeared in **no** carry-over list — not `CONTINUE.md`, not the deferred-interactions register
written the same day as a Stage 2 exit criterion. It was caught by the session owner's memory, not
by any tracker.

That is the failure mode this audit went looking for. Six agents audited the engine against
`game_rules.md` and `stage2_spec.md` — movement/terrain, combat/damage, turn-structure/AP,
setup/placement, cards/effects, and a dedicated sweep for deferrals recorded once and never
propagated. Every serious claim was handed to an adversarial verifier instructed to REFUTE it
against source; one claim was refuted and dropped. A completeness critic then audited the audit and
found eight more gaps in subsystems no agent owned.

**Result: 42 confirmed gaps** (43 findings, of which two are the same charge-retaliation defect
found independently by two agents) **plus 8 from the critic.**

## The ruling that governs this document

Session owner, 2026-09-06: *"I would tackle all of them in priority order, and leave pathing as
final separate change before Stage 3 … not necessarily in this session, just for the record in
docs."*

So: **everything here gets fixed**, in the tier order below, and **pathing is Tier Z** — the last
change made before Stage 3 begins, shipped on its own rather than folded into another stage. Nothing
here is classified "accept and document" without a later explicit ruling; where a row looks like an
accept candidate to me it says so in its own text, but the default is fix.

## Tier order, and why

| Tier | What | Why here |
|---|---|---|
| **A** | Stale records that actively mislead | Four documents currently tell a Stage 3 planner things that are false. Cheapest to fix, and they corrupt every decision downstream. Docs only. |
| **B** | The verification regime (`G7`) | `test_harness.lua`'s scenario names stop at **s25**; S28–S35 has no in-TTS regression cover. Until this is closed, "in-TTS 112/112" is not evidence about any recent work — including the fixes in tiers C–E. |
| **C** | Engine defects that decide games or block a bot loop | A miscounted husk pool decides relic dominance; a deck-out livelocks the action phase; the bot roster is wiped at every game start. These bite an unattended loop immediately. |
| **D** | Printed rules with zero or no-op engine code | Charge retaliation, same-name stat stacking, concurrent triggers, deck building. Each is a rule a player would expect and the engine does not implement. |
| **E** | Movement and terrain divergences | Pathing's own family, minus pathing. Grouped so the Tier Z change lands on an already-corrected movement layer rather than on top of ten other divergences. |
| **F** | Persistence, determinism, content | The critic's `G4`/`G5`/`G8` plus the dead-content inventory. Recorded below in the critic section. |
| **Z** | **Pathing** | Session-owner ruling: final, separate, immediately before Stage 3. **CLOSED S80** (CA-15, G46) — Stage 2 complete. |

⚠️ **On the numbers.** Rows are `CA-<n>`, numbered by the audit's own severity sort, so the numbers
are stable identifiers and are NOT in tier order. Twelve rows the audit tagged `blocks_stage3` are
spread across tiers A and C. Rows marked "carried unverified" hit a deliberate per-area cap on the
verification stage (4 per area) — they are *unverified*, not *refuted*, and each needs a source
check before work starts on it.

⚠️ **Two rows below were about work in flight the same day** (`CA-8`, `CA-9`) and are already
closed — see Tier A. The audit ran concurrently with the new-game reset build, which is also why the
setup/placement area spent most of its budget on hours-old code and gave §3.1–3.5 thin coverage.
That is a known coverage hole in this audit, not a claim that those sections are clean.

---

## Tier A — stale records that actively mislead Stage 3
### CA-8. Register RP-2 and CONTINUE.md's #1 pre-Stage-3 decision are STALE — the in-VM new-game reset is built, specced and wired to every game start
**Severity** blocks_stage3 · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED 2026-09-06 (Tier A docs pass; status line added S58 after checking the register).** RP-2 in
`deferred_interactions.md` now reads FIXED with the `Setup.reset_for_new_game()` account, the "anything a bot
subscribes via `Events.on` after onLoad is discarded at every game boundary" constraint is written there and in
§5b, and the bot-roster wipe became its own row (CA-5, closed S49). The row below is the pre-fix record.

**Rule / spec says:** deferred_interactions.md:159 (RP-2): "🔴 BLOCKER — there is no in-VM 'new game' reset. State.init()'s only production caller is onLoad, and the mod's own start chain clears nothing… OPEN, and it is a decision, not a repair. Either mandate one-game-per-save-reload … or build Engine.reset_for_new_game() … Decide this before writing the bot's game loop". CONTINUE.md:62-68 repeats it as the first of "two decisions before the first line of bot code". phase_2w.md:277-279 repeats it again.

**Code actually does:** lua/setup.lua:289 `Setup.reset_for_new_game()` exists and does exactly what RP-2 asks: Terrain.reset, `Events.restore(Setup._pristine_events)` (never Events.reset, so the sixteen module-load subscriptions survive), `State.init()`, EffectRegistry/Engagement/Spells/Legacies/ResolutionStack resets, module-locals (`Actions._saved_activation`, `Phases._action_mode`, `Combat._roll_waiters`, `Bridge.reset_session_caches`), UI_Decision teardown and `Placement.reset()` last. It has TWO production callers: lua/setup.lua:402 inside `Setup.start_standard` (i.e. every game-mode button press already resets) and lua/setup_compat.lua:147 `confirmPlayAgain`. The pristine bus snapshot is captured at lua/main.lua:138 `Setup.capture_pristine_events()`, with main.lua's own `on_game_over` subscription deliberately hoisted above it (main.lua:130). `spec/s35_new_game_reset_spec.lua` fences it with 10 call sites. Separately this partially discharges RP-8: the bus restore is documented at setup.lua:267-270 as dropping the per-unit/per-cast handlers that leak one set per defeated unit. The real constraint nobody has written down is the inverse of RP-2: anything a bot subscribes via Events.on AFTER onLoad is DISCARDED at every game boundary (setup.lua:223-230 states this rule).

**Files:** lua/setup.lua, lua/setup_compat.lua, lua/main.lua, spec/s35_new_game_reset_spec.lua, docs/architecture/deferred_interactions.md, CONTINUE.md

**Tracked where:** UNTRACKED as built — and actively MIS-tracked as OPEN in register RP-2 and CONTINUE.md. A grep of docs/ for `reset_for_new_game` returns exactly one hit: the RP-2 row saying it does not exist. The feature has no progress-log entry anywhere.

**Stage 3 impact:** Three concrete, separable failures, and the third is the dangerous one.

1. WRONG LOOP ARCHITECTURE / DUPLICATED WORK. RP-2 is CONTINUE.md's decision #1 "before the first line of bot code", and it presents a binary: mandate one-game-per-save-reload, or build the reset. A Stage-3 planner reading it either re-decides and re-builds a function that already exists with a 1365-line spec, or takes the cheap branch and architects the bot's training/eval loop around a full save reload per game — pushing the script and reloading TTS between every episode, when `Setup.reset_for_new_game()` already gives an in-VM boundary. driving_the_game.md:1623 reinforces the wrong branch by stating outright that the game does not restart.

2. THE BOT FLAG IS SILENTLY WIPED AT EVERY GAME BOUNDARY. `State.init()` sets `State.bot_players = {}` (state.lua:187) and the reset calls `State.init()` (setup.lua:321). CONTINUE.md:70-76 tells Stage 3 "just sets `State.bot_players.player2 = true`" and says nothing about a game boundary clearing it, because that document does not know the boundary exists. A bot that sets its roster once and then loops games gets game 1 correct and game 2 onward as a seat the engine believes is human: `State.is_bot(pk)` (state.lua:314) returns false, `Bridge.switch_seat_for_player`'s guard stops firing, and the camera starts snapping to the bot's seat mid-episode. Nothing errors.

3. ANY `Events.on` A BOT SUBSCRIBES AFTER onLoad IS DISCARDED AT EVERY GAME BOUNDARY. This is the inverse constraint, stated in source at setup.lua:223-230 and in NO document. A bot that installs its own reward/observation listeners (`on_unit_defeated`, `on_attack_resolved`, `on_game_over`) from a bridge `exec` after startup — the only way a bot can install them, since it is not part of the concatenated build — has them silently deleted the moment `start_standard` runs. Game 2 onward the bot observes nothing, collects no reward signal, and never sees its own terminal event; the engine keeps running perfectly, so the failure presents as "the agent learned nothing" rather than as an error. Same class for `State._decision_auto_resolver` / `State._on_pending_decision`, which ARE deliberately exempted (setup.lua:279-285) — a distinction a Stage-3 author cannot know because it is written only in a code comment.

### CA-9. driving_the_game.md still classes `playAgain` / `confirmPlayAgain` as no-op stubs that "change no state" — `confirmPlayAgain` now wipes the entire engine
**Severity** blocks_stage3 · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED 2026-09-06 (Tier A docs pass; status line added S58).** `driving_the_game.md`'s stub table
no longer lists the pair; §4.0.ae and §8 describe `playAgain()` → `confirmPlayAgain()` as THE teardown (the
S46/S47 drives measured it: objects 192 → 85). The row below is the pre-fix record.

**Rule / spec says:** docs/dev/driving_the_game.md:1111 lists `playAgain` and `confirmPlayAgain` among the functions that "Each calls `_stub(name)` (setup_compat.lua:36), which prints '[Engine] <name> — not yet implemented' in amber and returns. They change no state ✅ (read in source; the amber line is the whole behaviour)". Line 1623 repeats: "`playAgain` (`setup_compat.lua:100`) is a stub". This file is the operational bot-driver map that CLAUDE.md and the register §3 both direct Stage 3 to read.

**Code actually does:** lua/setup_compat.lua:129 `playAgain()` calls `UI.show("playAgainConfirm")`; lua/setup_compat.lua:145-167 `confirmPlayAgain()` calls `Setup.reset_for_new_game()`, `UI_Engine.hide()`, and re-activates `mainMenu`. Neither is `_stub`. A Stage-3 driver enumerating "safe no-op globals" from that table and calling `confirmPlayAgain` to confirm inertness would destroy the game in progress with no error.

**Files:** docs/dev/driving_the_game.md, lua/setup_compat.lua

**Tracked where:** UNTRACKED. Not in the register, not in §7's contradictions table, not in CONTINUE.md.

**Stage 3 impact:** Concretely, three distinct failures, in descending likelihood:

1. **The inertness probe destroys the run.** §8.2.2 is the only enumeration of the mod's menu globals, and it is organised precisely so a driver can partition them into "does something" vs "changes no state ✅". The standard Stage-3 bootstrap — walk the registry, call the ✅ no-ops once to confirm the bridge reaches them, then start driving — fires `confirmPlayAgain()`. It returns cleanly, prints a GREEN (success-coloured) chat line, and the bot proceeds to its first observation. What it now observes is `State.round = 1`, `State.current_phase` = setup-ish, `State.units = {}`, `State.husks = {}`, `Placement.reset()`'s fresh table, and `State.hot_seat` re-defaulted to `true` by `State.init()` (then re-detected). Every unit id the bot was holding is dangling. It did not error and nothing logged a warning, so the bot's own consistency check — if it has one — reports a legal, empty, round-1 board. Debugging that from the bot side is near-impossible, because the register (RP-2) and CONTINUE.md both tell the investigator that no reset exists in the VM, so "the state was reset" is the one hypothesis the docs actively rule out.

2. **The bot's game-loop design decision is made against a false premise.** RP-2 is filed as a 🔴 BLOCKER and CONTINUE.md:62 makes it next-session task #1: "choose the game boundary — mandate one-game-per-save-reload, or build `Engine.reset_for_new_game()`." A Stage-3 planner reading that either (a) architects the whole training/eval loop around save-reload between games — a TTS reload is orders of magnitude slower than an in-VM reset and requires the bridge to re-establish, which is exactly the cost that makes a self-play loop impractical — or (b) spends a session re-building a reset that already exists, 148 lines and 1365 spec lines of it, and probably re-derives the same `Events.restore(pristine)` hazard the existing one already solved. Both are pure waste caused by one unmaintained register row.

3. **`setupVeteran` mid-run is a silent board wipe.** A bot recovering from a stuck setup — a plausible retry, since Step 0's chain is asynchronous and `setup_ready` can be waited on wrongly — re-fires `setupVeteran(...)` on the doc's assurance that "its parameters are ignored entirely ✅" and that it is just "the game-mode surface". It now resets first. For starting game N+1 that is correct; as a retry it discards a game in progress and, per `start_standard`'s own comment, the ordering matters enough that getting it wrong empties the relic deck and makes relic-dominance victory unreachable for the whole game while busted stays green. A bot that cannot win by one of the three victory conditions will train on a distorted reward signal with nothing anywhere reporting an error.

### CA-21. deferred_interactions.md S-16 is wrong about which function enforces reinforcement range — and two shipped spells were built on that error
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S58 (2026-10-04, `docs/progress/phase_2at.md`, contract G26).** The docs half had been
corrected on 2026-09-06 (S-16 rewritten); the ENGINE half was still open until S58. Corrections to the row:
"two shipped spells" is ONE card's two doors (Answer the Call's position_filter and resolver); the S35 comment
cited "ruling 3", which was ruling 7 of `phase_2w.md` (made on S-16's false premise). What changed:
`Movement.validate_reinforcement(position, owner, placed_radius)` is now THE rim-to-rim predicate (through
`Movement.rim_distance_position`, reporting `closest_uid` / `closest_rim`); the bridge file-local delegates to
it (pinned by a spy); Answer the Call measures the same metric through the same primitive — it cannot CALL the
predicate, its anchor is an engaged ally — and, for register D-13, refuses a point whose base overlaps any
unit or husk, by card name, at both doors, before the unit's echo. The summoned unit has no standee yet, so
its base is ESTIMATED from the ally's live standee (review found a fixed 0.75" let bases overlap by 0.4" on the
table). Live, BEFORE (S57 build): a drop 2.2" from the ally refused *"not within reinforcement range"*;
AFTER (S58 build): the same drop deploys, echo 18 → 11, a real standee claimed, and a drop 1" from another
model refused *"overlaps Citadel Crossbowman's base"*. Residual: a claimed standee may be a different model
size from the ally's (the Revenant's read 1.309" beside a 1.15" class) — recorded on D-13.

**Rule / spec says:** deferred_interactions.md S-16 (ACCEPTED): "The bridge's reinforcement ring draws rim-shaped while Movement.validate_reinforcement enforces centre-distance — the ring is a visual approximation, not the rule." game_rules.md §4.2: "Place model within 1\" of any unengaged unit you own" (rim-to-rim by the project's own standing convention).

**Code actually does:** Movement.validate_reinforcement (lua/movement.lua:892-914) has ZERO production callers — grep finds it only in two bridge/spells COMMENTS and in spec/effects/skills_spec.lua:351 and :370. The function that actually gates a deploy is the file-local Bridge._validate_reinforcement_rim (lua/bridge.lua:4904-4949), reached from Bridge.validate_placement:5555, and it is rim-to-rim (`rim_dist = center_dist - placed_radius - anchor_radius`) using real base radii — i.e. the ring at bridge.lua:3739 and the rule AGREE, and S-16 has it backwards. The cost is not cosmetic: Answer the Call's position_filter (lua/effects/spells.lua:2126-2133) and its resolver (:5169) both enforce `Movement.distance(ally.position, dest) <= Config.REINFORCEMENT_RANGE`, i.e. CENTRE distance <= 1", explicitly citing "Movement.validate_reinforcement's center form" as "the shipped enforcement" (comment at spells.lua:2077-2081). With a measured ~1.15" base radius the legal annulus lies almost entirely underneath the ally's own base, and Spells._deploy_unit has no overlap test (register D-13), so the spell's only legal answers produce stacked standees — while the deploy phase's own reinforcement rule allows roughly 3.3" of centre separation.

**Files:** lua/movement.lua, lua/bridge.lua, lua/effects/spells.lua, docs/architecture/deferred_interactions.md

**Tracked where:** MIS-tracked — deferred_interactions.md S-16 records the decision on a false premise about the code. D-17 separately lists Movement.validate_deployment as uncalled but does not name validate_reinforcement.

### CA-40. Register D-10 is STALE — generic Knockback IS implemented and Horned Helmet's Knockback 4 does fire
**Severity** rules_divergence · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED 2026-09-06 (Tier A docs pass; status line added S58).** D-10 reads "CLOSED, never real"
with the pointer back to this row. The row below is the record of the stale text.

**Rule / spec says:** deferred_interactions.md D-10: "**Horned Helmet's Knockback 4 has no generic engine implementation** — push-on-hit exists only hardcoded in Brutal Charge | DEFERRED | verification_attachments.md". Its source, verification_attachments.md:118-123, says "Needs a generic `on_attack_resolved` subscriber that pushes the defender up to N inches when the attacker has Knockback N. Carry-over."

**Code actually does:** `EffectRegistry.effective_knockback(unit_id)` (lua/effects/registry.lua:1789) reads `EffectRegistry.has_skill(unit_id, "Knockback")` — i.e. any attachment- or unit-granted level — and treats Brutal Charge as a CONDITIONAL layer on top (higher wins), the exact inverse of D-10's claim. `EffectRegistry._register_knockback_generic()` (lua/effects/registry.lua:1826) subscribes to `on_attack_hit_pre_damage` (not `on_attack_resolved`, which is why a grep for the anticipated hook misses it), prompts for 0..N and calls `Movement.force_push`. It is registered in production from `rehydrate_after_load` (registry.lua:594) and `EffectRegistry.reset` (registry.lua:1895). `CARD_DB["Horned Helmet"].skills` (lua/cards.lua:3148-3152) grants `{ level = 4, name = "Knockback" }`, which `has_skill` returns as 4.

**Files:** lua/effects/registry.lua, lua/cards.lua, docs/architecture/deferred_interactions.md, docs/progress/verification_attachments.md

**Tracked where:** MIS-tracked: the register copied a stale tracker row on 2026-09-06. The tracker row (verification_attachments.md:118) is the stale source and is still unamended.


---

## Tier B — the verification regime

### CA-G7. The in-TTS suite stopped growing ten sessions ago

**Severity** blocks confidence in every other tier · **Source** completeness critic · **Confidence** certain

⚠️ **Two numbers in this row as first written were wrong; corrected 2026-09-06 (S36) by counting
the file and running the suite.** It said the harness registers **132** scenarios and that the name
prefixes **stop at s25**. Measured: `lua/test_harness.lua` has 113 `TestRunner.register(` call sites,
one of which is the *definition* (`test_harness.lua:17`), so it registers **112** scenarios — which
is exactly why the gate reports `112/112`. And the prefixes do not stop at s25: there is one `s27`
scenario, `s27.attachment_guids_survive_json_round_trip`. The full prefix census is `s24ui` ×32,
`s23ui` ×10, `s25ui` ×10, `s21ui` ×9, `s21` ×5, `consistency` ×4, `spells` ×4, `death_throes` ×4,
`s25std` ×4, `movement`/`combat`/`actions` ×3, eight more ×2 or ×1, and `s27` ×1. The error is
recorded rather than silently fixed because it is the same species the audit is about: a number
quoted from a reading rather than from a measurement.

**The substance is unchanged, and is what matters.** A count of registrations named `s28`–`s35`
returns **0**. Every commit since S27 reports "in-TTS 112/112". That is true, and it means only that
a fixed S25/S27-era floor still passes. **S28–S35 — the entire answer-protocol, nested-door,
position/roll/number-slot, walk-capability and new-game-reset body of work — has no in-TTS
regression coverage at all.** It was verified by live driving, which leaves nothing behind.

Why this is Tier B rather than an afterthought: the fixes in tiers C, D and E will be verified with
the same gates, and one of those gates is currently not measuring the thing its number implies. No
auditor examined the verification regime itself; the critic found this by asking what the audit had
not looked at.

**Fix shape:** add in-TTS scenarios covering the S28+ work. Until then, "in-TTS 112/112" must be
quoted with what it actually covers, not as evidence about recent changes.

**Status: CLOSED S67 (2026-10-12, `docs/progress/phase_2bc.md`).** 26 scenarios named `s28.`–`s35.` were added (132 → 158 registered; the prefix census after: s21–s35 and s37–s66): the `target_slots` walk and its mode / item / card_name doors (`_walk_target_slots` had 0 mentions in the harness), the position / roll / number / free-marker slots, the peek capability, the reaction toggle and the hot-seat whisper throw, the windows (`damage_about_to_be_dealt`, `ally_lethal_damage`, `first_activator_declared`, `hit_scored`, `after_attack_roll`, `action_resolved`), Disembody's end-of-activation drain, Thunderous Devastation, the new-game reset (teardown stubbed), Runefold's legacy panel and Ambush deploy on Concealing terrain. Every scenario drives the real door and names the engine line whose mutation turns it red; an independent mutation verifier re-ran one mutation per scenario on a full copy: 26 / 26 red, 10 extra probes 9 red + 1 equivalent, 0 gaps. In-TTS 158 / 158 (`push_and_test --test all`, twice: on the spliced build and on the fixed build with P1's reaction prompts seeded OFF / P2 ON and read back unchanged after the pass). The count in this row moved once more before S67 (112 → 132 by S66); the row's substance held until S67.


---

## Tier C — engine defects that decide games or block a bot loop
### CA-3. Nothing guards the flow against `game_over`; a mid-action-phase deck-out wedges the action phase in an unbounded refuse/re-prompt loop
**Status: CLOSED S48 (contract G11, `docs/progress/phase_2aj.md`).** `Endgame.declare_winner` now closes the flow before it fires `on_game_over` (`State.close_flow_for_game_over` + `Phases.close_for_game_over`: activation, grants, slot, queue, undo, the phases-module holders, the painted buttons), `State.set_pending_decision` / `enqueue_decision` refuse every raise after a result (one beacon per game), and `_prompt_activate` / `_action_activate` / `_action_after_activation` / `_action_execute` / `Phases.advance` return first thing. Chaotic Bargain's even roll on a one-card deck is the busted end-to-end. **Corrections to the row below, measured in S48:** from a SEAT the symptom was a dead prompt, not a loop — `main.lua` swallows the click; the unbounded loop is bot-only (a caller that answers the decision directly), and `MAX_UNRECOGNISED_REPROMPTS` could not bound it because `_note_prompt_raised` clears the streak on every ordinary raise. Spells were already phase-gated via `Spells.can_play_spell`. The `legacies.lua` draw site (Hammerhaft's Heritage) cannot deck anyone out. `reset_for_new_game` → `State.init` DID clear `pending_decision` between games already; what nothing cleared was the CURRENT game. `Phases.can_advance` stays dead (spec-only) — the gate went into `advance` itself.
**Severity** blocks_stage3 · **Area** turn-structure-ap · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** game_rules.md §10 (:392-393) "If a player must draw one or more cards but has no cards in their deck → that player loses immediately. This can happen during Refresh Phase draw **or any effect requiring a draw**." stage2_spec.md:172 "Must draw from empty deck → you lose." A declared loss must end the game, not leave it prompting.

**Code actually does:** `Endgame.declare_winner` (lua/endgame.lua:518-523) sets `State.current_phase = "game_over"` and fires the overlay — and that is the ONLY thing that changes. `Phases.advance` (lua/phases.lua:479) never calls `Phases.can_advance` (lua/phases.lua:328), which holds the `"Game is over"` guard and has ZERO production callers (`grep -rn can_advance lua/` → one definition, three spec references, no call sites). `Phases._prompt_activate` (lua/phases.lua:681) has no phase guard and raises `action_select_unit` regardless; the answer reaches `Phases._action_activate` (lua/phases.lua:730) → `Actions.begin_activation` → `Actions.can_activate` (lua/actions.lua:93-96), which DOES refuse with `"not in action phase"`; the refusal branch (lua/phases.lua:767) then calls `Phases._prompt_activate(Actions.get_next_activating_player() or pk)` — re-raising the same prompt. Every subsequent answer is refused and re-prompted, forever, with no exit. `State.set_pending_decision` (lua/state.lua) and `UI_Decision.show` (lua/ui.lua:1660+) carry no game-over gate either. Reachable: `Phases._draw_card` (lua/phases.lua:10091-10102) calls `Endgame.check_immediate_loss()` for any phase except `"setup"`, and six action-phase spell resolvers draw (lua/effects/spells.lua:3798, 3817, 3822, 4372-4376, 4660; lua/effects/legacies.lua:595).

**Files:** lua\phases.lua, lua\actions.lua, lua\endgame.lua

**Tracked where:** UNTRACKED. `deferred_interactions.md` §5b RP-2 covers the *absence of a new-game reset* (a different problem — that is about game N+1); nothing records that the CURRENT game keeps prompting after `game_over`. `game_sequence.md` §5's dead/vestigial list does not name `Phases.can_advance`.

**Stage 3 impact:** Three concrete things a bot gets wrong. (1) LIVELOCK IN THE ANSWER LOOP. The natural bot loop is: read State.pending_decision, pick from context.activatable, call State.resolve_decision({unit_id=...}). After a mid-action-phase deck-out (Trial of Stone's winner-draw at spells.lua:3799/3818/3823, Chaotic Bargain's 1-or-2 draw at 4372-4376, legacies.lua:595) the engine declares the winner, then _action_activate refuses every answer with "not in action phase" and immediately re-raises the identical action_select_unit prompt at phases.lua:832. Nothing exhausts, so get_next_activating_player returns the same seat forever. The bot spins at machine speed, one printToAll("Cannot activate: not in action phase") to every seat per iteration — the exact livelock that MAX_UNRECOGNISED_REPROMPTS' own doc block was written to prevent, except that bound cannot see this path because the answer is well-formed. The human never hits it (main.lua:1531 silently swallows the click), so it will not be found by in-TTS play; it will be found by the first self-play run. (2) NO TERMINAL SIGNAL ON THE ONLY CHANNEL A BOT CAN SEE. A bot that instead pre-checks legality gets {valid=false} from Actions.can_activate for every unit AND a no-op from Phases.advance (PHASE_ORDER["game_over"] is nil) — zero legal actions, no way to advance, and an outstanding pending_decision demanding an answer. Unless the bot special-cases State.current_phase == "game_over" / State.game_result itself, its game loop cannot terminate; the engine never tells it the episode is over through the decision channel. That is a design constraint that has to be written down before the loop is written, and today it is written nowhere. (3) POST-RESULT STATE MUTATION. Phases._action_execute (phases.lua:1172), _action_move, _action_attack and _action_spell have no phase gate at all — only a current_activation check. The activation that triggered the deck-out is still live, so a bot driving those functions directly will resolve moves, attacks, damage, defeats and mastery gains AFTER State.game_result was written. Any RL/self-play trajectory recorded from such a game contains post-terminal transitions, and re-entering Phases._draw_card can call check_immediate_loss a second time, firing on_game_over and the "wins!" print twice. Combined with RP-2 (no new-game reset), the bot has neither a clean end to game N nor a clean start to game N+1.

### CA-4. `Phases.advance` fires `on_phase_change` with a phase that `_do_refresh` may already have advanced past, re-triggering phase-entry listeners
**Status: CLOSED S49 (`docs/progress/phase_2ak.md`).** `Phases.advance` captures `new_phase` once, fires `on_phase_change(old, new_phase)` BEFORE the phase's own automation (`_do_refresh` runs after the fire, behind a `run_refresh` flag), and gates the endgame step on the same capture — the review found that gate re-reading the live field too (a nested inline round left it at `end_phase` for the outer frame, which ran `process_end_phase` twice; measured 2 → 1). **Measured before the fix** with the real deploy entry listener on the bus: `{refresh→deploy, end_phase→deploy}`, `deploy_order` raised twice, `start_deploy_phase` twice, `State.deploy_state` replaced. **After:** `{end_phase→refresh, refresh→deploy}`, once each, same table. Live, at round 1's last activation with a self-uninstalling resolver passing the bid inline: `[action>end_phase, end_phase>refresh, refresh>deploy]`, one raise, one DEPLOY ORDER prompt. Consequence: the refresh deck-out now announces `("end_phase","refresh")` and game over is announced by `on_game_over` alone (as on every other `declare_winner` path); `s48_ca3_ca34_spec` updated. In-TTS scenario `s49.phase_change_fires_once`. **Correction to the row below:** the "action" entry listener re-run described there needs a nested chain reaching end_phase inline, which is the review's R1 shape, not the bid shape — the bid shape re-entered DEPLOY only.
**Severity** blocks_stage3 · **Area** turn-structure-ap · **Confidence** likely · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** stage2_spec.md:294 "Phase transitions: Refresh → Deploy → Action → End → next round's Refresh" — each transition should announce itself exactly once, with the phase it actually entered.

**Code actually does:** `Phases.advance` (lua/phases.lua:479-516) computes `old`, mutates `State.current_phase`, calls `Phases._do_refresh()` INSIDE two branches (`old == "setup"` at :493-496 and `old == "end_phase"` at :497-501), and only THEN runs `Events.fire("on_phase_change", old, State.current_phase)` at :506 — re-reading the field. `_do_refresh` (lua/phases.lua:9798) hands a `Phases.advance()` continuation to `Bidding.start_initiative_bid`; if that decision resolves inline (`State._decision_auto_resolver`, lua/state.lua:674-692 — the in-TTS harness hook, and the obvious shape for a bot that answers in the same frame) the nested advance runs to completion first, so line :506 fires `("end_phase", <whatever phase the game has since reached>)`. That re-enters the priority-1 entry listeners for the wrong phase: `"deploy"` re-runs `Phases._prompt_deploy_order` (lua/phases.lua:8097-8101) → `Phases.start_deploy_phase` (lua/phases.lua:8163), which rebuilds `State.deploy_state` wholesale and discards `staged` cards whose echo is already spent; `"action"` re-runs `phases_action_reset` (lua/phases.lua:533-551), which nils `State.current_activation` and rebuilds `State.activation_order` — destroying an in-flight activation. Not reachable from a seat today (`onAdvancePhase` was removed — `test_harness.lua:541` asserts `_G.onAdvancePhase == nil`), because the live bid is always asynchronous.

**Files:** lua\phases.lua, lua\state.lua, lua\bidding.lua

**Tracked where:** UNTRACKED. Not in `deferred_interactions.md` §3 (the scripted-door section) nor in `game_sequence.md`. Structurally invisible to busted: `_do_refresh`'s own comment (lua/phases.lua:9803) records that with `Bidding` unloaded "the phase stays in refresh", which is the spec configuration.

### CA-5. The new-game reset wipes State.bot_players, disarming the RP-9 hand-leak guard at every in-VM game start
**Status: CLOSED S49 (`docs/progress/phase_2ak.md`).** `Setup.reset_for_new_game` stashes `State.bot_players` before `State.init()` and restores the same table after; `State.init` itself still clears it (onLoad: a fresh VM has no session), and the roster is now on the reset's "deliberately not cleared" list. `TestRunner._execute` also stashes/restores `bot_players` and `hot_seat` around every scenario (review R3) — a bot session that ran `run_test all` used to come out with an empty roster. Driven live: roster marked BEFORE Step 0, `is_bot("player2")` true before and after the chain's reset (false before S49), the human seated Red through the terrain hand-off to player2, two rounds and the deck-out with ZERO `Hand-off:` chat lines; then PLAY AGAIN and a second chain WITHOUT re-marking, `is_bot` still true across game 2's reset. No harness scenario on purpose: the reset's teardown sweeps the live table.
**Severity** blocks_stage3 · **Area** setup-placement · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** deferred_interactions.md RP-9 (FIXED 2026-09-06, user ruling "bot mode shouldn't switch camera view"): `State.bot_players` is the per-seat roster that stops `Bridge.switch_seat_for_player` dragging the human into a bot's seat — "being seated AS a player is what shows you that player's hand, so the camera move leaked the hand as a side effect". `State.is_bot`'s own doc block (state.lua:230-235) gives the rationale: "who is driving a seat is a property of the session, not of the saved game". `Setup.reset_for_new_game`'s doc block (setup.lua:279-285) enumerates what is deliberately NOT cleared for exactly that reason — `Combat._die_override`, `Bidding._die_roll_fn`, `State._decision_auto_resolver`, `State._on_pending_decision`.

**Code actually does:** `State.init` (state.lua:187) does `State.bot_players = {}`, and `Setup.reset_for_new_game` (setup.lua:307) calls `State.init()`. So the roster is emptied by every new game started in one VM. The field has NO writer anywhere in lua/ — one reader (`Bridge.switch_seat_for_player`, bridge.lua:4455) and one clear — so it can only be populated from outside the VM by an exec, and nothing re-arms it after `Setup.start_standard`. Stage 3's game loop ("loop games inside one VM", RP-2) therefore gets the RP-9 defect back on game 2: the first prompt routed to the bot seat relocates the human into it and shows them the bot's hand. Note the init comment at state.lua:185 ("Cleared here so a bot seat cannot outlive a game") was written when init's only production caller was onLoad, i.e. when "a game" meant "a VM session"; the reset silently resolves that ambiguity in the clearing direction without anyone deciding it.

**Files:** lua\state.lua, lua\setup.lua, lua\bridge.lua

**Tracked where:** UNTRACKED — RP-9 records the fix, RP-2 records the reset need; nothing records that closing RP-2 re-opens RP-9

**Stage 3 impact:** Nothing the bot *computes* changes: no illegal action becomes legal, no attack result differs, no query returns a wrong answer. The damage is to the human at the table, in exactly the configuration Stage 3 creates, and it is silent.

Concretely, in the loop RP-2 exists to enable: the driver marks `State.bot_players.player2 = true`, then presses a game-mode button. `setupVeteran` → `Setup.start_standard()` → `Setup.reset_for_new_game()` (setup.lua:483) → `State.init()` (setup.lua:321) → roster empty (state.lua:187). Reset step 8 then re-arms `State.hot_seat = true` (setup.lua:445), because only one of the two seats is occupied. The mod's chain proceeds to placement, and `placement.lua:276` calls `Bridge.switch_seat_for_player("player2")` for the terrain hand-off — before the first turn of the game. `State.is_bot("player2")` now returns false, the 4462 guard falls through, the loop at 4474-4481 finds Red seated and fires `Player["Red"].changeColor("Blue")`. The human is reseated AS the bot, which is what renders the bot's hand to them, and the chat prints "Hand-off: Red -> Blue". Every subsequent bot prompt does it again — in a bot-vs-bot run, on every prompt for the entire run, since `_on_pending_decision` fires for all ~67 decision types carrying a player_key.

For a training or self-play loop the practical consequences are: (1) the hand-privacy fix the user personally ruled on ("bot mode shouldn't switch camera view") holds for the hand-driven verification that proved it and silently does not hold for the automated loop it was built for; (2) every screenshot/capture taken during an unattended run is framed from whichever seat the engine last dragged the observer into, so visual evidence collected from a long run is not from a fixed viewpoint; (3) anyone debugging this sees a camera that "randomly" jumps and a hand that "randomly" appears, with no error, no chat warning, and a green suite — spec/s35_prestage3_spec.lua:515 proves the guard works, and spec/s35_prestage3_spec.lua:538 proves the clear works, and no spec puts the two in the same test.

### CA-6. Game 1's placed husks are re-captured into game 2's husk tray and unlocked mid-board
**Status: CLOSED S46 as part of the CA-7 class (R-S46-1, `docs/progress/phase_2ah.md` §1) — status line added S48 after checking that log.** `Setup.teardown_previous_game()` destroys game 1's husks (by `State.husks` / `State.husk_tray`) before `Placement.discover_husks` can see them; game 2 measured `tray 4` in S46 and again in S47. The row below is the pre-S46 mechanism, kept as the record.
**Severity** blocks_stage3 · **Area** setup-placement · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** game_rules.md §3.3 (:78-82): four husks, placed alternately, each outside deployment zones and obstacles, minimum 10" apart. `Setup.reset_for_new_game`'s stated limitation (setup.lua:287-288) and `confirmPlayAgain`'s (setup_compat.lua:137-143) say only that "the previous game's standees, husks and cards stay where they are" / "the table is not tidy".

**Code actually does:** `Placement.discover_husks` (placement.lua:1349-1364) matches EVERY object named "Husk" with |x|<50 and |z|<50 — which includes game 1's four husks, still locked on the battlefield because nothing ever destructs them (`Placement._destruct_unplaced_and_bags`, placement.lua:352-395, destroys unplaced TERRAIN tray pieces and the two bags only). `Setup.start_standard` (setup.lua:410-429) clones four MORE husks from `SETUP_OBJECTS` every game. So game 2's `Placement.capture_husk_tray` (placement.lua:1287-1302) records eight entries and calls `setLock(false)` on all of them — including the four sitting mid-battlefield, which become draggable and, via `Placement._is_tray_husk`, legal placement pieces. The four stale husks are absent from `State.husks` (cleared by State.init), so `Placement.validate_husk_placement`'s 10" rim-to-rim loop (placement.lua:1848-1856) does not see them: game 2's husks can legally be placed on top of game 1's. `Placement.spawn_husk_at` (placement.lua:2419-2463) will also pick a stale husk for a defeat spawn. Growth is linear: game 3 has twelve. This is not untidiness; it is stale physical objects entering the new game's engine state.

**Files:** lua\placement.lua, lua\setup.lua, lua\setup_compat.lua

**Tracked where:** PARTIAL — the physical carry-over is stated as a limitation in two code docstrings; the fact that discover_husks/capture_husk_tray read it is UNTRACKED

**Stage 3 impact:** RP-2 names the Stage-3 design explicitly as "loop games inside one VM", and `Setup.reset_for_new_game` was built to make that viable. From game 2 of such a loop:

1. **The 4-husk cap detector is off, and it gates who wins.** `Endgame.spawn_husk` aborts on tray underflow specifically so a 5th live husk cannot leak past §3.3. With 8 tray entries that abort never fires. `Endgame.get_active_husks` feeds `check_win_conditions`' relic-dominance gate (`#active_husks == 0`, per the invariant documented at endgame.lua:26-29). A bot running thousands of unattended games would have the RP-1 blocker's exact failure mode — a miscounted husk pool deciding the relic-dominance win — with its only alarm disabled, and nothing printed.

2. **Physical/logical divergence in the perception layer.** A bot that reads the table (`getAllObjects()` for `name == "Husk"`, or any vision/geometry pass) counts 8 husks in game 2 and 12 in game 3, while `State.husks` reports 4. Husks block movement (§9.1) and are LoS blockers (the S-7 row's subject), so a bot that trusts the physical board plans around four phantom obstacles the engine does not model — and a bot that trusts the engine walks a standee through a model that is visibly there.

3. **Illegal-looking legal moves during setup.** In game 2's husks stage, `Placement._is_tray_husk` returns true for all eight guids, so a bot enumerating "which objects may I place?" gets 8 candidates, four of which are already mid-board. `Placement.validate_husk_placement`'s 10" loop (placement.lua:1846-1856) iterates `State.husks` only, so the engine returns `ok = true` for a position that physically overlaps a game-1 husk. The bot's legality query and the board disagree.

4. **A mid-board husk appears from nowhere on a relic claim.** Per (b) above: `Endgame.remove_husk` → `return_husk_to_tray` on a stale guid parks a locked husk standee at a game-1 battlefield coordinate. A bot re-scanning the board after a claim sees a husk appear at a position no engine event announced (`on_husk_removed` fired, not `on_husk_spawned`).

5. **`auto_place_husks` becomes nondeterministic.** Its `#tray_guids < 4` guard (placement.lua:2347) passes with 8; `table.sort` then picks the four lexicographically-lowest GUIDs, an arbitrary mix of stale and fresh models. The bot's own fast-setup path stops being reproducible across games in a run, and leaves four unlocked husks scattered on the mat.

### CA-7. Game 1's relic display defeats discover_relic_display's count gate, so game 2's logical and physical relic displays diverge
**Status: CLOSED S46 (R-S46-1, `docs/progress/phase_2ah.md` §1) — status line updated S48 after checking that log; the S45 paragraph below is kept as the record.** The "fix is upstream" named at the end of that paragraph is exactly what S46 built: `Setup.teardown_previous_game()` destroys game 1's relic deck clone and its display cards by CardID scan before `discover_relic_display` runs, and game 2 measured four fresh display bindings in S46 and S47. The stated limitation (whether two deck clones at one point merge) was settled by m6 in S47: an UNLOCKED deck merges like the bag; a LOCKED one is a silent no-op.
*(S45 text, superseded:)* **Status: OPEN — re-measured S45, and the mechanism below was measured through a BROKEN resolver.** Pre-S45 `Bridge.discover_relic_display` matched by `getName()` and every relic card's Nickname is empty (CA-57), so `#found` was **0 in every game** and the maps were never populated at all — the "game 2 finds 8, the sync is SKIPPED" narrative describes a state only reachable now that the scan works. Two wordings below are stale with it: "keyed by nickname" and "15 nicknames" now read "keyed by the CardID-resolved `CARD_DB` name", and the `bridge.lua` line numbers are ~2,200 lines out of date. **What game 2 does today:** a `#found > RELIC_DISPLAY_SIZE` scan (two games' cards in one footprint) builds the GUID and slot maps into locals and commits **nothing** — all four maps keep the values they had, which after `State.init` is empty — and prints one `[Bridge]` line naming this row; the logical display/deck sync is setup-only (R-S45-3). So game 2 of a session gets **no display bindings at all** until game 1's cards are gone, instead of maps half-populated from two games: consequence (1) below is no longer silent (a display claim still equips, awards and refills, but prints the `[Endgame]` nil-GUID beacon and moves no card), while (2), (4) and (5) stand. **Still OPEN, and the fix is upstream:** `Setup.reset_for_new_game` should destroy game 1's relic deck clone and its four display cards. The STATED LIMITATION below (whether the two decks physically merge) is still unmeasured.

**Severity** blocks_stage3 · **Area** setup-placement · **Confidence** likely · **Adversarially verified** yes

**Rule / spec says:** game_rules.md §3.4 (:84-85): shuffle the 15-card relic deck, draw 4 face-up next to it. `Bridge.discover_relic_display`'s own comment (bridge.lua:7295-7303) states the invariant it exists to enforce: "Without this, init_relic_deck and Setup's takeObject loop produce two independent random orderings — show_relic_display_buttons iterates State.relic_display and tries to look up GUIDs that belong to relics still inside the deck, which fail."

**Code actually does:** The reconciliation is gated on an EXACT count: `if Config.RELIC_DISPLAY_SIZE and #found == Config.RELIC_DISPLAY_SIZE` (bridge.lua:7304). The scan window is |x - deck_x| <= 3 and deck_z+1 .. deck_z+14 (bridge.lua:7209-7211, 7258). `Setup.start_standard` clones a fresh relic deck to the fixed position {-17, 1.05, -7} (setup.lua:22-26) and lays the four display cards at +3/+6/+9/+12 z (setup.lua:435-465) — the same coordinates game 1 used, and nothing destroys game 1's deck clone or its four cards. Game 2's scan therefore finds 8+ cards, `#found ~= 4`, the sync is SKIPPED, and `State.relic_display` keeps `Endgame.init_relic_deck`'s independent `math.random` shuffle (endgame.lua:136-156) — which is precisely the two-independent-orderings failure the sync was written to prevent. `State.relic_display_guids[nick] = guid` (bridge.lua:7274) is keyed by nickname, so duplicate names collide and the surviving GUID depends on getAllObjects order — the claim flow can end up moving the previous game's card.

**Files:** lua\bridge.lua, lua\setup.lua, lua\endgame.lua

**Tracked where:** UNTRACKED

**Stage 3 impact:** RP-2 names the Stage-3 design in as many words: "loop games inside one VM." That is precisely the trigger. From game 2 onward, in a bot loop:

1. PHANTOM LEGAL ACTIONS THE ENGINE ACCEPTS. The bot enumerates claim_relic from State.relic_display, which now holds game 1's four names. Endgame.claim_relic (endgame.lua:318-333) validates the name against State.relic_display and ACCEPTS. EffectRegistry.equip_attachment grants a relic that is not in game 2's display at all, while Bridge.attach_relic_to_unit(relic_card_guid, unit_id) (endgame.lua:353) slides GAME 1'S DEAD CARD under the unit and leaves game 2's real card sitting in the display. Nothing errors, nothing prints. The bot's world model and the table permanently disagree from move one.

2. THE SAME RELIC EQUIPPED TWICE. All four display names are simultaneously in State.relic_deck (15 nicknames, none removed). Endgame.draw_from_relic_deck — reached by both the source.type=="deck" claim (endgame.lua:336) and Endgame.refill_display (endgame.lua:177) — can return a name already in the display or already on a unit. Two units can carry the same relic; State.relic_display can hold one name twice while State.relic_display_guids keys one GUID per name, so the second claim gets relic_card_guid == nil and silently moves no card.

3. THE TERMINAL REWARD SIGNAL IS COMPUTED OFF THE CORRUPTED LEDGER. Endgame.check_victory's relic_dominance branch (endgame.lua:450-474) walks unit.attachments, counts card_type == "relic" into total_relics/p1_relics/p2_relics, and declares a winner when one side holds ALL of them. A duplicate equip inflates both total_relics and a side's count; a phantom claim of a game-1 name counts as a real relic. So a bot training or self-playing across games gets a win/lose terminal, and the reward attached to it, from a relic count that does not describe the board. This is the identical failure class the register already rated a 🔴 BLOCKER as RP-1 ("it decided who wins, one or more claims early") — RP-1 was fixed at the husk-id generator and this reopens the same gate from the relic side.

4. THE PHYSICAL DISPLAY DEGRADES EVERY CLAIM. Bridge.refill_relic_display_slot(display_slot_idx) (bridge.lua:7609) indexes an 8-entry slot table with 1..4, so every refill lands at z=-4 or z=-1 on top of a card already there, and never at z=+2 or z=+5. Over an unattended multi-game run the display becomes two stacks and two stale singletons, which then feeds the NEXT game's scan and makes #found drift further from 4 in both directions.

5. IT IS INVISIBLE TO THE BOT. Every failure above is silent — no throw, no chat line, no State.note_decision_gave_up. Per RP-3's own rationale ("chat is the one channel it cannot read"), the bot has no signal that game 2 onward is not a legal game of Malediction.

MITIGATION AVAILABLE TODAY: mandating one game per save reload (RP-2's other horn) sidesteps all five. That decision is still open and is exactly what should be recorded.

STATED LIMITATION: one physical consequence I could not settle from source and did not run live — game 2's relic-deck clone is placed at exactly {-17, 1.05, -7}, the same point as game 1's leftover deck clone. TTS stacks colliding cards and decks, so the two 15-card decks may merge into one 26-card object, or game 1's four display cards may merge pairwise with game 2's into four two-card decks (in which case obj.type is no longer "Card" and #found becomes 0, failing the gate a different way). Every one of those outcomes is a divergence; which one occurs needs a live push, which is the session owner's to run.

### CA-10. `Actions.undo_last_action` restores the whole logical state but mirrors only standee positions — an undone spell strands its card in the discard, an undone heal strands the HP bar
**Severity** blocks_stage3 · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S50 (2026-10-03, ruling R-S50-1, commit `ca60954`, `phase_2al.md`).** Undo is a
MOVE's own footprint now, so the physical/logical split cannot occur: only `Phases._action_move`
pushes a snapshot (recording the mover; a fence spec pins the one call site), `State.undo_is_clean()`
deep-compares the live `State.serialize()` to the snapshot against a MEASURED allow-list
(`units.<mover>.position`, `current_activation.{ap, dash_used, free_move, sm_free_used, sm_choice,
everkeep_used}`) — deny by default — `Phases._prompt_action` drops a dirty snapshot before "Undo
Last" is offered (one dim chat line when it was offered and is withdrawn), and
`Actions.undo_last_action` refuses with `{ valid=false, reason, path }` and restores nothing. A
resolved skill, a declared free hit / retaliation die, and a move or Shift that drew an Overwatch
prompt clear it explicitly (their footprint can equal a move's). A charge is never undoable.
Measured live: move → Undo snapped the standee back; move → spell → no Undo, the note, the card
at the discard slot; move → attack → no Undo, the note; HP bars agreed with `unit.health`
throughout. The rewind-for-lookahead concern below stands as a Stage 3 fact: Undo is a seat's
misclick affordance, not a rewind primitive (`driving_the_game.md` §7).

**Rule / spec says:** phase_2q.md:308-313 records half of it, once: "🔴 `Actions.undo_last_action` is the one card-stranding path S30 did not close. Undoing a *successful* spell restores the logical hand but never moves the physical card back out of the discard pile… **'The drop paths close' is therefore true of the six that were scoped and false as a general claim.**" Register D-1 records only the undo *scope* decision ("movement undo works and is accepted as-is; everything else waits"), not this divergence.

**Code actually does:** lua/actions.lua:527 `Actions.undo_last_action` calls `State.pop_undo()` (state.lua:1644 → `_deserialize_keeping_hot_seat`, which restores the FULL serialized state — hand, discard array, echo, unit health) and then its only physical resync is a loop of `obj.setPositionSmooth(unit.position)` over `State.units`. Nothing returns a card object, nothing touches attachment docks, nothing calls `HudCompat.set_health`/`resync_health`. Both halves are reachable today: `Spells.play_spell` pushes an undo snapshot at lua/effects/spells.lua:7290 before resolving, and no `clear_undo` fires on a no-die spell; `APSkills.use_skill` pushes one at lua/effects/skills.lua:2264. `Combat.recover_health` (lua/combat.lua:1034) pushes the HP bar as a DELTA via `HudCompat.modify_health(obj, actual)`, so Heal → Undo leaves State.units[id].health rewound and the physical bar still showing the healed value. `Phases._action_choice` (lua/phases.lua:1283) gates undo by nothing — whatever snapshot is on the stack is popped.

**Files:** lua/actions.lua, lua/state.lua, lua/effects/spells.lua, lua/effects/skills.lua, lua/combat.lua, docs/progress/phase_2q.md

**Tracked where:** UNTRACKED. D-1 covers the scope decision, not the physical/logical divergence; the HP-bar half is recorded nowhere at all.

**Stage 3 impact:** Undo (and its sibling State.snapshot/restore_snapshot) are the ONLY rewind primitives the engine exposes, and rewind is the natural primitive for any bot doing 1-ply lookahead: execute the candidate, read State, rewind, try the next. driving_the_game.md:1373 lists "undoes" as a driveable door (onDecisionBtn2) whose only stated precondition is State.undo_available, with no caveat.

Concretely: bot activates a unit, casts a damage channel spell at an enemy. Combat.apply_damage writes HudCompat.modify_health(obj, -4) to the standee. No clear_undo fires (clear_undo is in perform_attack/_resolve_free_attack/use_fang/end_activation/_apply_skill_attack_damage only). Bot presses undo. State is now correct — echo refunded, card back in State.players[pk].hand, target back at full health. The TABLE is not: the enemy standee's bar still reads 4 damage taken, and the spell card is lying face-up in the discard pile. Repeat that loop N times across a planning search and the error is CUMULATIVE and PERMANENT — every write to a standee is a delta, so a rewound one is never made up, and hud_compat.lua's header states the engine cannot even see the divergence. Only onLoad's resync_health (main.lua:242) repairs it, i.e. a reload mid-game.

Three specific wrong answers a bot gets:
1. It reasons over State (correct) while its human opponent reasons over the table (wrong, and drifting). Every legality query the bot makes is right; the game it is playing is not the game on the table.
2. It re-enumerates the undone spell as castable — Spells.can_play_spell only checks State.players[pk].hand, which the undo restored. But the only proactive cast door for a human is a physical drag (ui.lua:3997 "Drop spell=Cast"; main._handle_action_card_drop), and the card is no longer in the hand zone. The bot's scripted door (UI_Decision.resolve{action="spell"}) works where the human's does not, so the bot silently plays cards its opponent can see in the discard and cannot themselves retrieve without knowing to fish them out.
3. There is no repair it can call. Bridge.resync_hand_from_physical is the only hand reconciler, has no production caller (phases.lua:10008), and runs physical -> logical — a bot invoking it after an undo would DELETE the restored card from its own hand, applying the very effect the undo reverted. HudCompat.resync_health + resync_activated_labels + the inlined standee loop cover HP, markers and positions but are never composed anywhere except onLoad, and nothing covers cards or attachment docks at all.

Honest qualifier: a Stage 3 bot that never rewinds is unaffected — State stays authoritative and every legality/result query is correct. What is blocked is the rewind primitive itself, which the bot-facing driver doc currently advertises as safe.

### CA-11. The granted-AP sub-activation silently excludes five 2-AP skills, and the one place it is recorded is itself stale (3 filters named, 5 in code)
**Severity** blocks_stage3 · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S50 (ruling R-S50-2, commits `198a756` + `e7a2901`, `phase_2al.md`).** The
exclusions are kept and now RECORDED (`deferred_interactions.md` D-19) with one owner,
`APSkills.grant_refusal(def, ap_budget)` → `nil | reason` (unknown / over budget / five picker
filters / spell_focus + battle_cry / cap_per_level); the `phases.lua` copy of `_GRANT_EXOTIC_TARGET`
is gone. Failure 2 (silent re-prompt) is closed: a refused answer prints one amber `[decision]
action_granted_ap_choose: <skill>: <reason> … re-prompting` line and re-prompts through the bounded
re-raise; at the bound the grant closes once like `end_granted` (`entry.closed`). Failure 3 (shift
burns the grant) is closed: `Actions.execute_granted_ap_action` refuses an unsupported sub-action,
a grant-refused or unowned skill, an unknown `attack_type`, unchecked skill targets and a
non-finite destination BEFORE the debit, and refuses a grant the flow has closed. Spirit Master is
NOT excluded — the S50 review showed it is a normal two-target skill through the existing
accumulator (it had been unusable from a seat everywhere; fixed, see `phase_2al.md`). Driven live
on a real Adrenaline Rush: five refused shapes, grant untouched, then a legal granted move.

**Rule / spec says:** Card text: `CARD_DB["Adrenaline Rush"].ability_text` = "An ally performs an action or uses an ability that costs 1AP." (lua/cards.lua:8); `CARD_DB["Unstoppable Rush"]` = "…that costs up to 2AP." (lua/cards.lua:7286). Recorded once, in phase_2h.md:10443-10451 "### Carry-overs (deferred, not in v1)": exotic-picker skills (Teleport, Spell Recall, Reforge), granting Curse/Pray/Spell Focus/Battle Cry, and "shift" as a sub-action — "Excluded skills silently don't appear — acceptable for v1."

**Code actually does:** `_GRANT_EXOTIC_TARGET` is duplicated by hand in two files with a "KEEP IN SYNC" comment — lua/phases.lua:2345 and lua/effects/skills.lua:2345 — and both now hold FIVE keys, not the three the carry-over names: position, discard_spell, reforge, necromancy, call_spellbound. Against `APSkills.DEFINITIONS` (lua/effects/skills.lua) that is Teleport (:58), Reforge (:98), Necromancy (:110), Spell Recall (:122), Call Spellbound (:128) — all five 2-AP, so all five are legal under Unstoppable Rush's printed text and none is ever offered. `APSkills.get_grantable_skills` filters them out and `Phases._run_granted_ap_action` re-validates against the same set, so the seat is never told. The sibling exclusions are also live and untracked: `_GRANT_EXCLUDE_EFFECT` (lua/effects/skills.lua:2357) drops spell_focus and battle_cry, and cap_per_level drops Curse/Pray; "shift" is still absent from the sub-action dispatch in `Actions.execute_granted_ap_action`.

**Files:** lua/phases.lua, lua/effects/skills.lua, lua/cards.lua, docs/progress/phase_2h.md, docs/progress/verification_unit_skills.md

**Tracked where:** UNTRACKED in deferred_interactions.md and CONTINUE.md. Recorded once at phase_2h.md:10443 (2026-06-02) and echoed once at verification_unit_skills.md:1352-1357, which adds a fourth item ("an exhaustive multi-grant-sequence walk") and still names only three filters.

**Stage 3 impact:** Three concrete failures, in ascending severity.

1. TRUNCATED ACTION SPACE — the bot cannot discover real lines. A bot enumerating legal actions inside a grant has exactly one source: `ctx.available_skills` on the `action_granted_ap_choose` decision, which is `get_grantable_skills`' output. So a bot seated as Countess Morrida Umberland holding Adrenaline Rush will be told her signature level-4 Curse is not a legal grant, and a bot seated as Auric Evenhand holding Unstoppable Rush will never see Reforge. A bot that has equipped the shared-relic Umbral Cloak onto an ally will never see Teleport. These are not marginal lines: Unstoppable Rush costs 4 echo and is `rank = "unique"`, and its entire premium over the 3-echo Adrenaline Rush is the 2-AP tier — which is precisely the tier where all five exotic skills live. A bot doing self-play value estimation will therefore learn that Unstoppable Rush is worth roughly its cheaper sibling, and will systematically underbid/undervalue it.

2. SILENT NO-OP RE-PROMPT — a bot with its own action model will hang. If the bot derives legal actions from card text (as any Stage 3 bot reading `ability_text` would) and submits `{action="skill", skill_name="Teleport"}`, phases.lua:7872 does not answer `valid=false` and does not print. It calls `step()`, which re-runs `State.set_pending_decision` with the SAME type, same player_key and same context. The bot observes a pending decision indistinguishable from the one it just resolved. A deterministic policy re-submits the same choice and loops forever; a stochastic one burns rollouts on an action with no observable effect and no reward signal, so it can never learn the action is illegal. This is the classic silent-no-op that breaks a search loop — and the engine has the machinery to signal properly (the move branch four lines earlier does exactly that), it just isn't used here.

3. UNREFUNDED SHIFT — probing the documented API destroys a paid grant. `Actions.execute_granted_ap_action`'s own `@param` docstring (actions.lua:1813) advertises `"attack"|"move"|"shift"|"skill"`, and the cost table honours shift at 2 AP (:1844). A bot probing its advertised action space calls it. Execution then runs :1863-1864 — `ga.ap_budget = ga.ap_budget - 2`, `ga.consumed = true` — and falls through to the else at :2078-2079, which returns `valid=false` and never calls `refund_grant()`. Budget is now 0 and consumed is true, so the very next `step()` (phases.lua:7748) takes the terminate branch. The bot has spent 3-4 echo on the Rush card and received nothing, from an API call the engine's own documentation told it was legal. That is a state-corrupting divergence between the engine's advertised contract and its behaviour — exactly the class of thing a Stage 3 bot cannot defend itself against, because it has no way to know the docstring is lying.

### CA-12. `end_phase_claim_order` is the one pending decision with no `player_key` — the new bot-seat guard cannot see it
**Severity** blocks_stage3 · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S50 (commit `198a756`, `phase_2al.md`). Correction:** the row's consequence was
wrong — with a nil key nothing switches at all, so the prompt could not "drag a human into a bot
seat"; the real cost was that the initiative holder's question went unaddressed (no hand-off, no
routing key for a bot). The raise now carries `player_key = State.initiative` as a ROUTING HINT:
the hot-seat hand-off runs (`Hand-off: Blue -> Red`, measured live) and a bot holder leaves the
human in place (measured live, zero hand-off lines); `UI_Decision.show` keeps the prompt owner-less
for badge, visibility and click gate (pinned by `ui_spec`), so BOTH seats may still answer — a bot
must not assume the human cannot answer first. S50 Stage 1b also made the HUD strip name the seat
the prompt addresses (it read the last activator's) and re-armed the seat-cue toast after an
owner-less prompt that moved the seat.

**Rule / spec says:** phase_2q.md:200 records it once as an "Open note": "E8 | `end_phase_claim_order` carries `player_key = nil`, unlike every other prompt, so the banner falls back to `active_player`. It agreed here; whether hot-seat can switch seats for it is unchecked."

**Code actually does:** lua/endgame.lua:632-640 raises `State.set_pending_decision({ type = "end_phase_claim_order", context = { initiative_player = State.initiative }, callback = … })` with no `player_key` field. Every other raise in that same function supplies one (`relic_claim` at :674 passes `player_key = current_claimer`). Consequences that have grown since E8 was written: `State._on_pending_decision` routes on `player_key`, and the RP-9 fix installs its bot suppression as `if State.is_bot and State.is_bot(player_key)` inside `Bridge.switch_seat_for_player` (lua/bridge.lua:4455) — with a nil key that guard cannot fire, so this is the one prompt that can still drag a human into a bot seat. `_prompt_owner_ok` likewise has nothing to check (register B-6's fall-open).

**Files:** lua/endgame.lua, lua/bridge.lua, lua/state.lua, docs/progress/phase_2q.md

**Tracked where:** UNTRACKED. Not in the register; the RP-9 row asserts the guard covers "all three call sites and any future one" without noting the prompt that carries no key for it to test.

### CA-33. `Actions._update_player_done` is monotone — un-exhausting an ally after that seat is marked done cannot buy it an activation (Endless Rage is a no-op)
**Status: CLOSED S51 (`docs/progress/phase_2am.md`).** `Actions._update_player_done()` (no argument — it updates BOTH seats) now DERIVES each flag every call: `pk_done = not _has_refreshed_units(pk)`. `_prompt_activate`'s empty-list write stays as a commented no-op. The flags are read only in `get_next_activating_player` and `_check_action_phase_end`; `on_action_phase_complete` has no production listener, so the phase ends only through `_action_after_activation`'s nil branch, which re-derives — no double path. Driven live through the mod's chain: Red's single unit activated and ended (seat latched done), Blue activated, the `action_phase_any` window opened at Red, Endless Rage un-exhausted Red's unit, Blue ended → `action_select_unit` for player1 with that unit in `activatable`, HUD `P1 Turn`, Activate button on its standee. Harness `s51.endless_rage_reactivates`; spec `s51_ca33_refresh_reactivates` (both seats). **One latent shape, documented not fixed:** the queued-picker `revalidate` (phases.lua `_prompt_activate` B1) drops a queued picker when the due seat changes; under two-way derivation an un-exhaust landing WHILE a picker is queued could strand the phase. No current un-exhaust source fires at a hand-off (Endless Rage fires inside `begin_activation`; Second Wind is mid-activation), so it is unreachable today — a red `BEACON F14` line now prints if it ever happens. **Correction to the plan's live shape:** the caster must be the seat that is ALREADY done — Blue holding Endless Rage with two units can never reach the defect under alternation.
**Severity** rules_divergence · **Area** turn-structure-ap · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** game_rules.md §4.3 (:148-152) "Players alternate activating one unit each... When no units remain to activate on either side, the action phase ends", and §6.1 (:191) "Only refreshed units can activate." Endless Rage's printed effect (card_effects_tier_d.md:112) is "Refresh an ally (can activate again)" — the parenthesis IS the payload.

**Code actually does:** `Actions._update_player_done` (lua/actions.lua:24-31) only ever writes `true`: `if not Actions._has_refreshed_units(pk) then State.activation_order[pk.."_done"] = true end`. Nothing anywhere writes `false` except the phase-entry reset (lua/phases.lua:533-551) and `Actions.reset` (lua/actions.lua:2576). `Phases._prompt_activate`'s empty-list branch (lua/phases.lua:693) is the second monotone setter. `Actions.get_next_activating_player` (lua/actions.lua:35-76) then short-circuits on the stale flag: `if order.player1_done and order.player2_done then return nil end` / `if order.player1_done then return "player2" end`. `_swift_resolvers["endless_rage"]` (lua/effects/spells_swift.lua:414-436) sets `ally.exhausted = false` and touches nothing else. Its window `action_phase_any` derives the responder as the NON-active player (lua/effects/spells_swift.lua:2497-2509) — i.e. the seat that has typically just finished its last activation and been latched done by `Actions.end_activation` → `_check_action_phase_end` (lua/actions.lua:516, 79-84). Second Wind (lua/effects/spells.lua:3538-3562) is the same shape but is NOT reachable in the failing configuration: it is a channel, so it can only be cast during its owner's own activation, at which point that owner's done flag is still false.

**Files:** lua\actions.lua, lua\phases.lua, lua\effects\spells_swift.lua, docs\progress\verification_spells.md

**Tracked where:** UNTRACKED. `verification_spells.md:271` records Endless Rage as "✅ works (S33; window driven live, this card's own cast spec-verified)" — the un-exhaust was verified, the subsequent activation was not. No row in `deferred_interactions.md` (R-4 covers the window's single fire point, not this). No spec touches it: `grep player1_done spec/` returns only fixtures that SET the flag, never a test that a refreshed unit becomes activatable again.

**Stage 3 impact:** A Stage 3 bot enumerates legal actions and queries the engine for legality and outcome, and this puts the engine's turn-order oracle at odds with its own state in five concrete ways. (1) THE BOT PAYS 5 ECHO AND A CARD FOR NOTHING, AND IS TOLD SO IN LANGUAGE THAT MEANS THE OPPOSITE. After casting Endless Rage the bot queries Actions.can_activate(refreshed_ally) and gets {valid=false, reason="not this player's turn to activate"} — the exact string it gets in the ordinary alternation case, where it means "wait one activation". Here it is permanent for the round. Every reasonable bot policy ("not my turn yet -> re-query after the opponent acts") will hold that unit and re-query until the phase ends, never learning the purchase was void. There is no distinct reason code and no message. (2) SEARCH HORIZON CORRUPTION. A bot doing lookahead must count remaining activations. The natural derivation is over State.units (`owner == me and not exhausted`) — which is literally what Actions._has_refreshed_units computes — and after an Endless Rage that count says 1 while get_next_activating_player says the seat is finished. Two oracles inside the same engine answer "whose turn is it" differently, so the bot's planned line and the line the engine actually executes diverge, silently, with no exception and no log. (3) OPPONENT MODELLING IS OVER-PESSIMISTIC. When the OPPONENT casts Endless Rage, the bot observing State.units sees an enemy unit become refreshed and will budget a blocking move, a screen, or held AP for an enemy activation that the engine will never schedule — spending real tempo defending against a phantom. (4) SYSTEMATIC CARD MIS-VALUATION THAT NEVER SURFACES AS AN ERROR. Any self-play tuning or hand-written card evaluator scores Endless Rage by its observable state delta (a unit's `exhausted` flips to false — which really does happen), so the card grades as a working 5-echo tempo card. Its payoff never materialises in the failing configuration, and because the resolver succeeds, the cast is charged, and the card discards normally, nothing in the trace distinguishes a working cast from a void one. (5) THE PHASE BOUNDARY DISAPPEARS UNDER THE BOT. In the worst and most common case — the opponent activating their last unit of the round — the bot's Endless Rage response is followed immediately by Actions._check_action_phase_end firing on_action_phase_complete and Phases._action_after_activation calling Phases.advance(). A bot that queued "activate the refreshed unit next" finds the action phase gone with no prompt, no refusal and no event addressed to it; if it drives purely off the prompts it is simply never offered the unit. It also means a bot cannot trust game_rules.md §4.3's end condition as an invariant: it will observe the action phase ending while one of its own units is refreshed, which will look like an engine crash or a lost turn rather than a card interaction.

### CA-34. `Phases._do_refresh` keeps going after it has declared a deck-out loss and raises an initiative bid over the game-over overlay
**Status: CLOSED S48 (contract G11, `docs/progress/phase_2aj.md`).** `_do_refresh` breaks its per-player draw loop on a result, `Bridge.draw_cards` stops at the first empty draw, and the bid is never raised after a result; `declare_winner` is idempotent. **R-S48-1 (user ruling 2026-09-27), REPLACED S153 (owner ruling 2026-11-20):** when BOTH players cannot complete the draw, R-S48-1 had the INITIATIVE holder win; now the player with MORE MASTERY wins and equal mastery is a DRAW (`Endgame.both_short_winner`, `docs/progress/phase_4c.md`) — still decided by a pre-check before either seat draws, and applied as the same rule in `check_immediate_loss` / `check_win_conditions` (which used to read the stale `active_player`). Driven live through the mod's chain with one stated seed (`player2.deck = {}` at round 2's last activation): winner player1, one `on_game_over`, slot nil, no beacon, player2's hand untouched, HUD strip `GAME OVER` with no prompt panel, then PLAY AGAIN into a game 2 that reached `setup_ready`. In-TTS scenario `s48.game_over_closes_the_flow`. **Corrections to the row below, measured in S48:** `Bidding._record_bid_card` stores a GUID only — it is `_banish_card` that removes the card; the bid prompt sits UpperRight BESIDE the MiddleCenter overlay, it does not paint over it; `on_game_over` fired up to FOUR times in the both-empty case, not two.
**Severity** rules_divergence · **Area** turn-structure-ap · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** Same rule as above (§10 immediate loss). Once a loss is declared, §4.1 step 4's initiative bid is not a thing that happens.

**Code actually does:** `Phases._do_refresh` (lua/phases.lua:9753-9805) runs echo → refresh → draw → bid with no re-check of `State.current_phase` or `State.game_result` between steps. The draw loop (lua/phases.lua:9784-9792) reaches `Phases._draw_card` → `Endgame.check_immediate_loss` → `declare_winner`, and control returns straight into the unguarded `if Bidding and Bidding.start_initiative_bid then Bidding.start_initiative_bid(function() Phases.advance() end) end` at lua/phases.lua:9798. The prompt renders (`UI_Decision._show_initiative_bid_challenger`, lua/ui.lua:3698, has no game-over gate) and paints over `gameOverOverlay`. The bid's continuation calls `Phases.advance()`, which with `old == "game_over"` finds no `PHASE_ORDER` index (lua/phases.lua:8-11 builds it from `Config.PHASES` only) and silently no-ops — so it does not corrupt the result, it just leaves a live prompt on a finished game.

**Files:** lua\phases.lua, lua\bidding.lua, lua\ui.lua

**Tracked where:** UNTRACKED. Sibling of the previous row but a distinct site with a distinct fix.

**Stage 3 impact:** A Stage 3 bot's game loop is driven by two signals: "is there a pending decision to answer?" and "is the game over?". This site makes them contradict each other. Concretely: (1) EPISODE TERMINATION IS AMBIGUOUS. After a deck-out the bot observes State.game_result set AND State.pending_decision = {type = "initiative_bid_challenger"} at the same time. A bot whose loop is "while pending_decision do answer it end" will answer a prompt on a finished game; a bot whose loop is "while not game_result do ..." will exit leaving a live prompt and a lit bid zone on the table, and the next episode inherits it (see RP-2: nothing clears pending_decision between games in one VM). (2) IT LETS THE BOT TAKE AN ILLEGAL ACTION AND THE ENGINE ACCEPTS IT. Answering the bid is not inert: Bidding._record_bid_card removes a card from hand, _banish_card banishes it, State.initiative is reassigned and on_initiative_changed fires. A bot enumerating legal actions and asking the engine for legality gets "bid is legal" for a game that ended -- so a self-play trajectory records a post-terminal action with a reward, and any legality oracle trained or validated against this engine learns that bidding after a loss is legal. (3) THE RECORDED WINNER CAN BE WRONG. In the both-decks-empty-same-refresh case the second declare_winner overwrites the first, choosing the winner from State.active_player, which _do_refresh never resets -- so the label on that trajectory is determined by whichever unit happened to activate last in the previous round, and on_game_over fires twice with different payloads. That is a corrupted reward signal, not a cosmetic glitch. (4) IF THE BOT PASSES THE BID, the continuation calls Phases.advance() with old == "game_over", which finds no PHASE_ORDER index and returns the same phase -- so a driver that waits for a phase change after answering a prompt hangs forever. The fix is one line matching the existing idiom at endgame.lua:651, plus an already-declared guard in declare_winner and an early exit from the draw loop.

### CA-35. The initiative and setup bids trust their answer: no hand-membership check, no `on_refused`, no unrecognised-answer fall-through
**Status: CLOSED S50 — booked S51 (`docs/progress/phase_2al.md`, Stage 1b "every decision answer is checked against its own prompt before anything is spent").** `Bidding._bid_answer_refusal` / `_refuse_bid_answer` run on all four bid decisions (`initiative_bid_challenger`, `initiative_bid_holder`, both `setup_bid` seats): the answer must be `"pass"`/`"forfeit"` where allowed or a card name the seat HOLDS, else the prompt is re-raised with a refusal line and nothing is recorded, banished or resolved (pinned by the S50 door specs). The row was closed in code in S50 and only missed its status line.
**Severity** rules_divergence · **Area** turn-structure-ap · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** game_rules.md §3.7 / "Bidding Mechanic (General)" (:101-103): "each participating player places **one card from hand** face-down... Highest cost wins. All bid cards are banished." A bid you do not hold is not a bid.

**Code actually does:** `Bidding.start_initiative_bid` (lua/bidding.lua:453-571): the challenger callback is `if choice == "pass" then callback() return end; local challenger_card = choice` — ANY other value, including a table or a card the seat does not hold, becomes the bid. `Bidding._echo_cost` (lua/bidding.lua:24-29) returns 0 for an unknown name; `Bidding._banish_card` (lua/bidding.lua:175-194) silently `return false`s when the name is not in hand and the caller ignores the result; and `Bidding._resolve_bid` (lua/bidding.lua:35-47) plus the tie rule at lua/bidding.lua:553 (`if result.winner == "a" or result.winner == "tie"`) then hand initiative to the challenger. Net effect through the scripted door: `State.resolve_decision("anything")` on `initiative_bid_challenger` steals initiative at zero cost. Same shape in `Bidding.start_setup_bid` (lua/bidding.lua:~755-822), where `card1`/`card2` go straight into `_record_bid_card` / `_resolve_bid` / `_banish_card` unvalidated. Neither of the two initiative decisions nor the two setup-bid decisions carries `on_refused`, and none routes through `_unrecognised_answer` (lua/phases.lua:237) — the G1 fall-through every prompt in phases.lua has. From a seat this is masked: `onObjectEnterZone` (lua/main.lua:2119-2138) derives the name from the physical card actually dragged into the bid zone.

**Files:** lua\bidding.lua, lua\main.lua

**Tracked where:** UNTRACKED. `deferred_interactions.md` B-9 notes only that `DECISION_BTN_CHOICES` has no entries for `setup_bid`/`setup_bid_tiebreak_roll`; §3's scripted-door table has no row about the bid answers being unvalidated, and none of B-1/B-3/B-4 (the answer-envelope rows) covers bidding.

**Stage 3 impact:** Same species as the register's B-17 (unbounded scripted position) but with a far larger payoff, and it is a silent reward-hacking channel — nothing prints, nothing refuses.

1. DOMINANT ILLEGAL MOVE, DISCOVERABLE BY SELF-PLAY. A bot that enumerates answers to `initiative_bid_challenger`, `initiative_bid_holder` and `setup_bid` finds "reply with any 25-echo card name from CARD_DB" (four such cards exist in lua/cards.lua; six more at 20). It wins the setup bid — hence BOTH the deployment corner and initiative via `_setup_bid_winner_chooses` — and then wins or successfully defends the initiative bid in every refresh phase for the rest of the game, at zero cost. It can also defend for free: any non-"forfeit" value keeps initiative. Given §4.1 step 4 runs every round from round 2, that is permanent initiative for the price of one string.

2. THE TRAINED POLICY DOES NOT TRANSFER. `onObjectEnterZone` -> `detect_zone_card` refuses exactly this move from a seat, so a policy learned against the engine is worthless at a real table — and it is worthless in the specific way that is hardest to notice, because the bot appears to be winning bids "correctly".

3. THE STATE THE BOT OBSERVES IS OFF-DISTRIBUTION. `_banish_card` no-ops, so after N free bids the bot's `#State.players[pk].hand` is 7 while the opponent's is 7-N, `player.banish` stays empty, and `on_card_banished` never fires for the bot. Any feature vector over hand size, banish contents, or that event is trained on a state no legal game can produce. B-13 says reward shaping is undesigned, so nothing downstream would flag the anomaly.

4. MIXED-CHANNEL PERMANENT DESYNC. If the bot drags the physical card in (so `Bridge` holds the object) but answers `State.resolve_decision` with a different name, `_record_bid_card(pk, wrong_name)` stamps the correct GUID with the wrong name, `_banish_card(pk, wrong_name)` no-ops leaving the real card in the logical hand, and `_banish_card_physical` still flies the physical card to the banish pile. The hand now lists a card that is physically gone. On a later reload `Bidding._recover_bid_card` evaluates `rec.banished ~= true and _hand_contains(player, wrong_name)` -> false -> takes the BANISHED branch and moves the object again, so the recovery path compounds rather than repairs it.

5. WHAT A BOT CANNOT DO IS ASK. There is no "is this a legal bid" query and no refusal — the engine returns nothing, prints nothing, and the reveal chat line announces the phantom card as if it were real ("P2 bid <25-cost card> (echo 25)"). A Stage 3 agent has no in-band signal that it just cheated.

### CA-36. Initiative has no in-game representation: the token never moves, `on_initiative_changed` has no listeners, and the HUD never names the holder
**Status: CLOSED S51 (contract G13, `docs/progress/phase_2am.md`).** `Bidding.set_initiative(holder, reason, force)` is the ONE production writer of `State.initiative` (write-fenced in dot/bracket/`rawset` form); the five raw writers — forfeit, contest/tie, both setup-bid outcomes, Seize — route through it and fire `on_initiative_changed` (the setup-bid pair never fired before). `State.initiative_assigned` (serialized) is the one predicate for "somebody holds it": `State.init`'s `"player1"` is a seed, not a holder, so the setup-bid writers FORCE the event even when the winner is that seat. Listener `Bridge._on_initiative_changed` slides the token (`Config.GUIDS.initiative_token_active`, recorded by `start_standard`, swept by the teardown; after a reload found by `getName() == "Initiative"` with |x| < 100) to (±2.0, 1.0, ∓16.5) beside the holder's d20 — **measured live, neither planned candidate fit** (d20→tracker gap 2.01, tracker→reserve 1.43, token 2.06 wide) — and repaints the HUD; `main.lua` onLoad calls `Bridge.sync_initiative_token()` for a mid-game reload. HUD: the holder's info cell carries `[INIT]`; the challenger prompt reads `INITIATIVE BID — P<n> holds initiative: bid a card to contest, or pass`. **Review BLOCKER fixed in-session:** the first cut painted `[INIT]` on the seeded P1 from the first HUD paint through the setup bid itself, while the token sat neutral — and the session's own `ui_spec` edit had pinned that; the flag now gates both. Driven live through the mod's chain: nothing marked or moved before the bid; after it one event, the token beside the winner's die and `[INIT]` on their cell — the forced outcome, the changing outcome, the per-round forfeit flip (bid raised by hand in setup — stated seed) and the reload-by-name path. **Not driven:** Seize the Initiative (busted-pinned). **Correction to the row below:** `on_initiative_changed` was emitted at bidding.lua:554/:612 (not :512/:555) and only on the per-round bid; the setup-bid writers at :814/:819 fired nothing.
**Severity** rules_divergence · **Area** turn-structure-ap · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** Initiative decides four separate things per round — §3.7 (setup bid reward), §4.1 (who may bid), §4.2 (:120 who deploys first), §4.3 (:148 who activates first) and §4.4 (:157 who claims first). §3.5 lists trackers as physical, visible setup state, and the mod ships a dedicated initiative token (`Config.GUIDS.initiative_token = "bb6351"`). CLAUDE.md: "If a task changes what happens in-game, the in-game UI wiring is part of the task... the player must be able to observe the result."

**Code actually does:** `Events.fire("on_initiative_changed", ...)` is emitted twice (lua/bidding.lua:512 and :555) and `grep -rn on_initiative_changed lua/` finds NO `Events.on` subscriber anywhere. `Setup.start_standard`'s `SETUP_OBJECTS` clones the initiative token to a fixed neutral position `{-22.00, 1.00, 0.00}` (lua/setup.lua:27-32) and nothing ever calls `setPosition` on it again. `UI_Engine.update` (lua/ui.lua:979-1030) paints `engineRound`, `enginePhase`, `engineHintText`, `engineActivePlayer`, `engineP1Info`/`engineP2Info`, the reaction toggle and `engineActivationInfo` — there is no initiative element. The only place a player is ever told is inside the four prompts that happen to be addressed to the holder (`_show_action_first_activator` lua/ui.lua:5814, `_show_deploy_order` :5796, `_show_end_phase_claim_order` :5826, `_show_initiative_bid_*` :3698/:3717). Between prompts — e.g. while deciding whether to bid — neither player can see who holds it.

**Files:** lua\bidding.lua, lua\setup.lua, lua\ui.lua

**Tracked where:** UNTRACKED. `grep -rn -i "initiative token" docs/` returns only descriptions of it being *cloned* during setup (`game_sequence.md:72`, `driving_the_game.md:180`/:1235, `phase_2n.md:649`, `phase_2a.md:223`). `phase_2g.md:470` records "`on_initiative_changed` only fires on actual change" without noting it has no listener. Not in `game_sequence.md` §5's dead-path list.

### CA-37. An imported deck is never shuffled before the starting hand is drawn (§3.6)
**Status: CLOSED S51 (`docs/progress/phase_2am.md`).** `Bidding.start_mulligan` shuffles once via `Phases.shuffle_deck_if_synced(pk, "[Setup] opening shuffle")` BEFORE the first draw, gated on `#hand == 0` (a reload mid-setup arrives with a dealt hand — 7, 6 or 5 cards — and must not reshuffle; specs cover all three). The guarded shuffle REFUSES, with a pink `{1,0.5,0.5}` chat line, whenever the logical deck and the primary physical deck disagree as a multiset — so it is silent on success and a stray second Deck or loose card in the seat's half leaves that seat's opening seven unshuffled (and CA-58 was load-bearing for importer seats). `_mulligan_round`'s own reshuffle stays the unguarded `Bridge.shuffle_deck` resync, deliberately. Driven live on the shipped-box chain: both decks' remaining order changed after the deal and the seven drawn were neither the old top-7 nor bottom-7; nothing printed. **Not driven:** the Deck Importer itself (needs carde.io + a reload trampoline). **Pre-existing gap stated:** importer seats are not counted in `pending_unpacks`, so Start the Game pressed while the importer is still spawning freezes a partial logical deck and the opening shuffle then refuses. **Correction to the row below:** `bridge_spec`'s one-shuffle-per-mulligan count calls `_mulligan_round` directly and never guarded the placement; `s51_ca37_opening_shuffle_spec` does.
**Severity** rules_divergence · **Area** setup-placement · **Confidence** likely · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** game_rules.md §3.6 (:92-93): "Shuffle deck, draw 7 cards."

**Code actually does:** The only game-start shuffle is inside `Setup.unpack_deck_box`'s Deck branch — `deck_obj.shuffle()` at setup.lua:1530 and :1540 — which runs ONLY for a seat that picked a shipped seeker box. `Bidding._mulligan_round` (bidding.lua:871-896) shuffles only when `mulligan_count > 0`; the first deal at count 0 draws straight off the top. A seat that used the Deck Importer (`onSeekerRed_none` / `onSeekerBlue_none` → `Setup.show_deck_spawner`) therefore draws its opening seven in whatever order the importer spawned the deck: `Setup.populate_decks_from_table` (setup.lua:1211-1306) records `getData().ContainedObjects` verbatim and `Bridge.draw_card` took the physical top (by NAME since S40). Neither mod_extracts/deck_spawner_script.lua nor mod_extracts/new_importer_script.lua contains a shuffle. For Stage 3 this also means a self-play loop on imported decks gets a deterministic opening hand every game.

**Files:** lua\setup.lua, lua\bidding.lua, lua\bridge.lua

**Tracked where:** UNTRACKED

### CA-44. Deck tutors move the LOGICAL deck only — the engine's deck permanently stops matching the physical one, and a later reshuffle re-mints the card
**Severity** blocks_stage3 · **Area** cards-decks · **Confidence** certain · **Adversarially verified** yes · **REPRODUCED LIVE 2026-09-07 (S36)**

**Rule / spec says:** the engine and the table must agree on what is in a deck. `Bridge.draw_card`
(before S40) popped the LOGICAL `deck[1]` and separately called `deck_obj.takeObject({top=true})`
— the two halves are coupled by ORDER and by nothing else, so any divergence hands the player a
different card than the engine recorded. The project already rated this exact shape HIGH once:
`phase_2k.md:716` — *"Call Spellbound's deploy branch permanently desynced the decks. It ran the
logical-only shuffle but skipped the physical mirror … every later `Bridge.draw_card` then handed the
player a different card than the engine believed."*

**Code actually does:** roughly eight resolvers mutate `State.players[pk].deck` and then call
`Phases._shuffle_deck` (phases.lua:9891-9897), a pure Fisher-Yates over the Lua array that touches
nothing physical. `lua/effects/spells.lua` contains **zero** calls to `Bridge.take_deck_card_to_hand`,
`Bridge.shuffle_deck` or `Bridge.move_deck_top_to_bottom`. Confirmed instances: `convoke`
(spells.lua:4191-4195), `hunters_sense` (:4199-4256), `rippling_potential` (:5994-6008),
`call_to_arms`' hand branch, `echo_of_sarstan`, and — found by the S36 adjudicator, not by the
original survey — `duplicate` (:5207-5227) and `rewrite_destiny` (:4296-4318). `duplicate` is the
worst of them: it takes the physical card correctly via `card_source = "deck"` and THEN runs the
logical-only shuffle, which is byte-for-byte the Call Spellbound shape that was already fixed once.
`rewrite_destiny` reorders logically while two sibling legacies mirror the identical effect through
`Bridge.move_deck_top_to_bottom` (legacies.lua:1158, :2582).

**Two separable harms, and they have different reachability.** (1) ORDER DESYNC — needs ONE cast,
immediate, permanent, silent. (2) DUPLICATION — additionally needs a later `Bridge.shuffle_deck` for
the same seat, which rebuilds the logical deck from `ContainedObjects` (`_resync_logical_deck_from_physical`). Mid-game
that means Call Spellbound (skills.lua:2193) or Call the Fallen (legacies.lua:550/556);
`bidding.lua:899` is mulligan-only.

**Measured live, 2026-09-07,** on a real game driven through the Step 0 chain (decks 30/30, real Deck
object `eb3f8d`). Reproducing a tutor's logical-only removal gave logical 29 / physical 30. Then one
`Bridge.shuffle_deck("player1")`: logical back to **30** with the card still in hand — a 3-copy card
became **4 copies**. The duplication is not inferred from source; it was watched happening.

**Why every gate missed it:** `spec/effects/spells_spec.lua:2693-2721` asserts hand/deck COUNTS only.
🔴 And a headless spec cannot see it at all unless the mock deck's `ContainedObjects` is populated —
otherwise `_resync_logical_deck_from_physical` returns false ("happens in unit
tests with bare mock decks"), `Bridge.shuffle_deck` degrades to the logical shuffle, and **the test
passes while proving nothing.**

**Fix:** deck→hand tutors copy the Call Spellbound hand branch (skills.lua:2196-2226) —
`Bridge.take_deck_card_to_hand(pk, name, function() … Bridge.shuffle_deck(pk) end)`, shuffle AFTER the
take. `duplicate` swaps its bare `Phases._shuffle_deck` for the existing `_shuffle_deck_after_take`
(skills.lua:1647-1683), which already carries the occurrence-delta reconcile and a never-throws
contract — a one-line change. ⚠️ Do NOT reuse `Phases._mirror_deck_card_to_battlefield`
(phases.lua:10053): it has **zero production callers**, is dead deliberately, and routes deck → hand
zone → DISCARD, which is wrong for a tutor.

**Files:** lua\effects\spells.lua, lua\effects\skills.lua, lua\bridge.lua, lua\phases.lua

**Tracked where:** NEW in S36. Distinct from CA-41 (deck-sourced attachment EQUIPS with no physical
mirror) — `barter` belongs to CA-41 and creates no phantom hand card; it never touches `.hand`.

#### STATUS 2026-09-07 (S36): PARTIALLY FIXED — three of the deck→hand tutors closed and live-verified

**Shipped:** `Phases.mirror_deck_takes_to_hand` (+ the single-card wrapper `mirror_deck_take_to_hand`)
in `lua/phases.lua`, beside the logical shuffle it corrects. It takes the physical card(s), shuffles
**once after the last take**, repairs the logical side when a take fails, and falls back to the logical
shuffle when there is **no deck object at all** — the headless case, matching `Bridge.shuffle_deck`'s
own precedent (`Bridge.shuffle_deck`'s three outcomes). Routed through it: **`convoke`**, **`hunters_sense`**,
**`rippling_potential`**.

🔴 **Two design points, both found by a failing test rather than by reasoning:**
1. **Never mirror one card at a time on a multi-card tutor.** Shuffling after card 1 resyncs the
   logical deck from a physical deck that still holds card 2, putting card 2 back while the caller has
   already placed it in hand — CA-44 reintroduced *by the fix*. Rippling Potential is the live case.
2. **"No deck object" and "the take failed" are different failures.** Treating them alike turns every
   deck tutor into a no-op that still charges its echo in any context without a physical layer.

**Live proof, 2026-09-07,** decks from the real unpack chain: before 30/30 → after Convoke **29/29**
(2 in deck + 1 in hand = 3, the correct playset) → after `Bridge.shuffle_deck` still **29/29, total 3**.
The same measurement before the fix read 29/**30** and **4 copies**. The physical card was confirmed in
Red's hand zone as exactly one `Card` object.

**Also shipped: `Phases.shuffle_deck_after_take`, and `duplicate` routed through it.** This is the
*other* half of CA-44 and a different problem from the mirror: some resolvers already arrange the
physical take (a deploy with `card_source = "deck"`) and then throw the agreement away with a logical
Fisher-Yates. They need a shuffle that RECONCILES, because the take is async — at shuffle time the
physical deck may still hold the card and the resync will re-add it while its unit is on the
battlefield. The body was promoted out of `skills.lua:1647-1683`, where it was a **local** — which is
the entire reason `duplicate` was running a bare logical shuffle: the correct helper was out of scope.
`skills.lua`'s local is now a thin delegate, so there is one implementation.

⚠️ **Its regression test had to be rewritten after failing a mutation check, and the first version is
instructive.** It asserted the tutored card is absent from the logical deck afterwards — which reads
correct and is **a guard that cannot go red**: reverting to the bare `Phases._shuffle_deck` left it
green, because a logical-only shuffle does not resurrect the card either. Both versions read zero.
Once the take succeeds, the only thing separating the two is **whether the physical deck was shuffled
at all** — which the card text requires and a logical shuffle never does. The fixture now counts
`shuffle()` calls, and the mutation goes red.

### S37 — CLOSED for all three, and one plan item retracted

**All three remaining resolvers now mirror onto the physical deck.** Live-verified 2026-09-07 on real
30-card decks from the unpack chain, one operation per exec so physics could settle:

| resolver | measured |
|---|---|
| `rewrite_destiny`, four synchronous arms | **AGREE (30 cards)** element-wise after each |
| `rewrite_destiny`, `both_bottom` | both cards at the bottom, **AGREE (30)** |
| `echo_of_sarstan` | 30/30 → **29/29**, playset 2 intact; then a shuffle → still **29/29, TOTAL 2** |
| `call_to_arms`, hand branch | 29/29 → **28/28**, playset 3 unchanged |
| `call_to_arms`, equip branch | equipped, phantom dropped, warning correct |

**New primitives:** `Bridge.swap_deck_top_two`, `Bridge.move_deck_second_to_bottom`,
`Bridge.move_deck_top_two_to_bottom`, `Bridge.resync_logical_deck`, `Bridge.deck_card_count`;
`Phases.mirror_deck_top_reorder`, `Phases.settle_deck_reorder`; `on_done` on
`mirror_deck_takes_to_hand`.

⚠️ **RETRACTED — the `hunters_sense` "nothing kept" residual does not exist.** S37 opened with it
booked as a surviving CA-44 site. It is unreachable: the S35 `keep_in_window` gate returns *before*
the removal loop whenever the named keep is not in the window, so `kept` is always true by the time
that `elseif` is evaluated. Proved by mutation (raised error in a full tree copy; suite stayed green)
and confirmed independently by two reviewers. The line was corrected anyway and commented as dead.
**So S37 closes three resolvers, not four.**

✅ **CLOSED in S38 — `barter`'s five refusal arms, and the guard they turned out to need.**
S37 booked them after correcting its own wrong premise: `barter` has **six** `Phases._shuffle_deck`
calls, five of which are refusal arms where nothing left the deck. **The planned one-liner — the same
`Bridge.shuffle_deck` swap that closed the other seven resolvers — was wrong, and it would have
destroyed cards.**

`Bridge.shuffle_deck` does not reconcile; `_resync_logical_deck_from_physical` **replaces** the
engine's list with the deck box's contents wholesale, so a logical-only entry is **deleted** and a
physical-only entry is **minted**. Barter's own terminal (CA-41, untouched) manufactures *both*
divergences on every swap, at **equal card totals** — the returned item enters the engine's deck
while its physical card stays docked, and the tutored item leaves the engine's deck while its
physical card stays a face in the box. Converting the five arms naively installs five executioners
for that state: swap once, refuse once, and the swapped-out item is gone from the game.

**The fix is `Phases.shuffle_deck_if_synced(player_key, why)`** (three arms: headless → logical
shuffle; multisets agree → `Bridge.shuffle_deck`; unreadable or disagreeing → nothing at all plus one
amber line naming the caller and the gap). A **count** check is not enough and `Bridge.deck_card_count`
already existed — the residual has equal totals — so the comparison is a **multiset** one over the new
`Bridge.deck_card_names`, which shares its name derivation with the resync by construction.

Also routed through it: `call_to_arms`' no-item branch (the **seat-reachable** instance of the same
hazard — S37 had converted it to a bare `Bridge.shuffle_deck`, and a Call to Arms finding nothing
after a Barter swap would re-mint the docked item) and `hunters_sense`' unreachable arm.

**Measured live on a real 30-card deck**, driven through the mod's own startup chain: `Bridge.deck_card_names`
agrees element-wise with the engine's list (30/30, zero unmapped names); the agree arm shuffles the
deck box and keeps them identical; and with Barter's residual reproduced at **equal totals 30/30** the
guard refuses, touches neither deck, and the logical-only card survives. The full swap-then-refuse
sequence was driven end to end: after the swap the engine deck held `S38 Live Blade` ×1 that the box
lacked and `Great Shield` ×2 against the box's ×3 — divergent both ways at 30/30 — and the refusal
preserved both.

🔴 **Barter's terminal shuffle stayed a bare `Phases._shuffle_deck`, deliberately**, and a source-scan
fence asserted exactly 5 guarded calls and 1 bare one in that resolver. It was downstream of the two
CA-41 sites, so a `Bridge.shuffle_deck` there was not the tidy completion of this work — it was the
destructor. It closed with CA-41, not here.

⚠️ **KNOWN RESIDUAL, pinned by a test rather than implied.** `call_to_arms`'s equip branch was
*contained*, not fixed. Dropping the phantom left the engine's list one entry SHORTER than the deck
box, and `Bridge.draw_card` couples the two by index — so until the next `Bridge.shuffle_deck`
reconciled them, draws were off by one from the phantom's position onward. Better than the
logical-only Fisher-Yates it replaced, which desynced the order every cast unconditionally; not a
fix. `spec/s37_deck_mirror_spec.lua` asserted this residual explicitly so CA-41's fix would have a
test that **changed** when it landed.

✅ **BOTH OF THE ABOVE CLOSED IN S39.** The fence now reads **6 guarded / 0 bare**, and the equip
branch's residual test asserts the two decks are the SAME LENGTH. Kept in the past tense above rather
than deleted, because the pair is the clearest worked example this repo has of *a containment and the
fix it was holding the door for* — and because the S38 wording "the engine's one remaining bare
`Phases._shuffle_deck`" was **overstated even then** (see CA-41's closure note: it was the last one in
that RESOLVER, never engine-wide).

**Regression cover:** `spec/s37_deck_mirror_spec.lua` (67 tests). Its fixture models three things
S36's could not — `putObject`, `getLock`/`setLock`, and **asynchronous** physics merges and takeObject
callbacks — and opens with **five** honesty tests, one per physical mechanism the file depends on.
The fifth (shuffle really reorders) was added after a mutation reviewer showed one live
order-agreement assertion was vacuous without it.

**Historical, S36 — the three that were still open at that point:**
- **`rewrite_destiny`** (spells.lua:4296-4318) — a logical REORDER, not a take. Needs
  `Bridge.move_deck_top_to_bottom` for the bottom arms, and `both_top_swap` needs a top-2 swap
  primitive that does not exist yet.
- **`echo_of_sarstan`** (spells_swift.lua:1057-1068) — same deck→hand shape, but it casts the card for
  free on the next line, so a mirror races the async take against the cast **inside a swift's
  `resolver_done` completion contract**. Needs the cast deferred into the take callback; not a
  drop-in.
- **`call_to_arms`** (spells.lua:6236) — **entangled, do not treat as a drop-in.** Its `not equipped`
  branch is the plain deck→hand shape and would take the mirror; but its *equipped* branch is the
  deck-sourced equip with no deck→dock primitive (CA-41, deliberately deferred — see the comment at
  spells.lua:6200-6210), and its trailing `Phases._shuffle_deck` serves both. Splitting the two is the
  work; S36 deliberately left it rather than change a deferred path in passing.

**Regression cover:** `spec/s36_deck_mirror_spec.lua` (12 tests). ⚠️ Its physical-deck fixture is
load-bearing and the file opens with a test asserting the fixture is honest — with a bare mock deck
every other assertion in it is vacuous, which is precisely how the pre-existing Convoke specs
(`spec/effects/spells_spec.lua:2693-2721`, counts only) missed this for the whole of Stage 2.

### CA-45. Back for More attaches a relic in the same tick it requests the card that binding needs, so the relic can strand on the dead unit's dock
**Status: CLOSED S51 (`docs/progress/phase_2am.md`).** `Spells._bind_summoned_card(uid, pk, name, source, on_bound)` fires `on_bound(success, card_guid)` AT MOST ONCE from inside the take callback (never if the bridge's callback never arrives — no timeout exists); `_deploy_unit` forwards `opts.on_card_bound` and still returns `uid` synchronously. `back_for_more` moves the engine attachments synchronously (win-condition counting does not wait on a frame) and docks the relic only from `on_card_bound`, re-checking that the unit still exists AND still holds the relic; on a failed bind `attach_relic_to_unit` is still called — but only after the bind resolves — so its bookkeeping half stamps and its one amber line prints. **Review finding fixed alongside:** the synchronous loose-Card discard path parked with `lift_first=false`, so a same-frame anchor read saw the DISCARD spot — the relic docked under the discard pile on a real table; the spec fixture hid it by teleporting on `setPositionSmooth`. Now lifts first (`bridge.lua _deployed_take_from_discard`). Driven live: Red's discard a merged Deck of 3, Blue's Raider wearing Umbral Cloak killed by the Priest → window → cast → new unit `attachments={Umbral Cloak}`, `card_guid=nil`, relic unmoved; one frame later `card_guid` bound, relic at (−11.5, −22.0) under the new card. Harness `s51.back_for_more_relic_docks` (synthetic objects — proves the order, not a real pile). **Corrections to the row below:** `_deploy_unit` has SEVEN call sites (three capture the uid); only Back for More (discard) and Duplicate (deck) can bind late, and Duplicate docks nothing.
**Severity** rules_divergence · **Area** cards-decks · **Confidence** certain · **Adversarially verified** yes

**Code actually does:** `back_for_more` calls `Spells._deploy_unit` (spells_swift.lua:1359), whose
physical card bind is fire-and-forget — the ONLY writer of a summoned unit's `card_guid` is inside
`Bridge.take_card_to_deployed_area`'s callback (spells.lua:6989-6998), and that function's own contract
says *"callback may fire on a LATER frame … Bind the GUID from inside the callback, never after the
call returns"* (`Bridge.take_deck_card_to_hand`). The resolver then calls `Bridge.attach_relic_to_unit`
straight-line at :1453-1454. When the discard pile is a merged Deck the take is deferred
(bridge.lua:3019-3025 → :2905-2926), so `unit.card_guid` is still nil and the attach bails at
bridge.lua:7480-7503.

**Severity is genuinely LOUD, and bounded.** Engine state — `attachments`, `attachment_guids`,
`relic_card_guid` — is stamped ABOVE the guard, so win-condition counting is unaffected; the bail
prints `"[Bridge] No card bound for unit … Move it manually if needed."`; and
`Bridge.return_relic_to_deck` (bridge.lua:7655) rebuilds from any position on the next defeat. The
harm is one misplaced physical card, not a corrupted game.

**Fix:** thread an optional `on_bound` through `Spells._bind_summoned_card`, fired one-shot from inside
the existing callback, forwarded as `opts.on_card_bound` from `_deploy_unit`; move the attach into it.
Do NOT make `_deploy_unit` CPS — three call sites capture its synchronous return.

⚠️ **One premise here is unmeasured:** that a merged Deck is the dominant mid-game discard shape. The
only citation offered (`phase_2o.md:244`) is a BID-ZONE auto-group measurement, not a discard-pile one.
A one-line live probe of the mid-game discard's tag would settle it before anyone prioritises this.

**Files:** lua\effects\spells_swift.lua, lua\effects\spells.lua, lua\bridge.lua

**Tracked where:** NEW in S36.


---

## Tier D — printed rules with zero (or no-op) engine code
### CA-13. A charge never provokes retaliation — the trigger table entry has no caller
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S52 (2026-10-03, commit `32012ea`, `phase_2an.md` §1), together with CA-24.**
`_action_charge_execute` refreshes engagement before `validate_charge`, then runs `_action_move`'s
free-hit chain between the AP spend and the move (kind `free_hit`; kill arm hands off via
`_action_after_activation(charging_owner, {queue=true})`). Driven live: the FREE HIT die at P2 before
the charge moved, then the charge; a 1-HP charger killed by the free hit ended its activation and
handed the seat over. Rulings: R-S52-1 (a Knockback-pushed charger's charge is interrupted, AP kept
spent), R-S52-3 (Nimble exempts Move only), R-S52-4 (retaliators are earned at declaration). One
correction to the fix shape below: the `target_id` exclusion is a belt-and-braces guard — with the
refresh hoisted, an engaged target is refused by `validate_charge` before any AP is spent.

**Rule / spec says:** game_rules.md §6.4 step 3 ("Engaged enemies may retaliate (resolves before movement)") and §6.6 "Triggers for retaliation: Move action, Charge action, Ranged attack". Also required in writing by docs/specs/stage2_spec.md:143 ("Charge | 2 | ... Provokes retaliation"), :157 and :324.

**Code actually does:** Phases._action_charge_execute (lua/phases.lua:1763-1991) contains no call to Engagement.check_retaliation or Combat.resolve_retaliation anywhere in its body — it goes validate_charge -> has_clear_charge_path -> clamp_to_no_overlap -> spend_ap -> Bridge.move_unit -> on_move_resolved -> perform_attack. Engagement.get_retaliators (lua/engagement.lua:138-142) declares `_retaliation_actions = { move = true, charge = true, ranged_attack = true }`, but grep across the whole engine finds only `check_retaliation(uid, "move")` (phases.lua:1482, actions.lua:1681) and `check_retaliation(attacker_id, "ranged_attack")` (actions.lua:790). The `charge = true` entry is dead.

**Files:** lua/phases.lua, lua/engagement.lua, docs/specs/stage2_spec.md

**Tracked where:** UNTRACKED — absent from deferred_interactions.md (no R-, D-, S- or B- row), from game_sequence.md's closed D1-D13 list, and from every verification_*.md. stage2_spec.md still lists it as a requirement, unchecked.

**Stage 3 impact:** Charge is currently a FREE DISENGAGE, and that is a strategy-level distortion, not a rounding error.

Concrete case. Bot unit U (HP 4, SPD 4) is engaged with enemy E (melee POW 3) and wants to reach enemy F 7" away. Two plans:
  - Move (1 AP) + Attack (1 AP): phases.lua:1482 fires, E takes a free hit at U before the move. Expected ~3 damage, non-trivial chance U dies mid-move and the plan collapses (the after_retaliation early-out at :1506 ends the activation).
  - Charge (2 AP): E gets nothing. U arrives at F at full HP and swings.
By the rulebook these carry the same disengagement cost. In this engine the charge's cost is zero. Any bot doing expected-value search over its own action list will find charge strictly dominant for leaving engagement and will exploit it every turn — and that strategy does not exist at a physical table.

Worse, the engine is INTERNALLY INCONSISTENT for a bot, which is the specific failure mode here. A bot's natural legality/consequence query is Engagement.check_retaliation(uid, "charge") — a public API that answers correctly ("these N units retaliate", engagement.lua:138-142), because the table entry is present. The executor then resolves with zero retaliation. So the planner's model and the resolver disagree on the same action: predicted HP loss never materialises, and any self-play or reward loop sees outcomes that contradict its own forward model. That is harder to debug than a uniform omission, because the query layer looks right.

Second-order consequences a bot would mis-model, all of which are unreachable on a charge today:
  - the charger cannot be killed before it moves, so a charge can never be aborted by a free hit (the "if the provoking unit survived" clause of §6.6 / Retaliation Sequence step 5 has no charge branch);
  - on_retaliation_resolved never fires on a charge, so Phases._drain_retaliation_cleave, Persist, Protection and Distract reactions are all silent on that path;
  - resolve_retaliation's "free_hit" kind (phases.lua:1605) never runs for a charge, so any skill keyed to free hits is invisible to a charging bot.

And because Frenzied COMPELS a charge (Actions.frenzied_charge_required, phases.lua:1240), a bot running a Frenzied unit gets handed the exploit involuntarily every activation: the one action it is forced to take is the one that silently skips the rules' cost.

Fix shape: mirror _action_move's retaliation block at the top of _action_charge_execute, AFTER spend_ap and BEFORE Bridge.move_unit, with kind "free_hit" and the same "charger died -> end_activation + _action_after_activation(owner)" handoff (the active-unit-defeated handoff hazard applies identically here). Note the retaliators must be captured with Engagement.update() first, and the charge target is excluded automatically since validate_charge already forbids being engaged with it. Also note Nimble deliberately exempts move only (engagement.lua:154) — wiring the caller makes Nimble units retaliate-able on a charge, which skills_spec.lua:102 already asserts is the intended rule, so no spec churn there.

### CA-24. Charge provokes no retaliation — §6.4 step 3 has no code at all
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S52 (commit `32012ea`) — same fix as CA-13.** A Frenzied-compelled charger is only
engaged when `begin_activation` read a stale pair set (the compulsion is computed for an UN-engaged
unit), so "the exploit handed to Frenzied units involuntarily" needed that route; it is pinned.

**Rule / spec says:** game_rules.md:255 (§6.4 step 3) "Engaged enemies may retaliate (resolves before movement)"; §17 Charge Sequence step 4 (:592) repeats it; docs/specs/stage2_spec.md:143 "Charge ... Provokes retaliation" and :157 "triggered when engaged enemy moves, charges, or ranged attacks".

**Code actually does:** lua/engagement.lua:137-141 `_retaliation_actions` contains `charge = true`, but NO caller anywhere passes "charge". The only four `Engagement.check_retaliation` call sites pass "move" (lua/actions.lua:1681, lua/phases.lua:1482), "ranged_attack" (lua/actions.lua:790) and "skill" (lua/effects/skills.lua:2318, :2430). `Phases._action_charge_execute` (lua/phases.lua:1763-1994) contains zero references to retaliation/free_hit; nor does `Phases._action_charge_drag` (:1664-1757), and `Actions.execute_granted_ap_action` has no charge sub-action. Reachable in ordinary play: `Movement.validate_charge` (lua/movement.lua:717-722) only forbids the charger being engaged with the TARGET, so charging away from a third engaged enemy is legal and that enemy never swings. The only spec coverage is `spec/engagement_spec.lua:216` and `spec/effects/skills_spec.lua:88,:102,:129`, which call `Engagement.get_retaliators(..., "charge")` directly — a unit-level assertion that can never go red on the integration gap.

**Files:** lua/engagement.lua, lua/phases.lua, lua/actions.lua

**Tracked where:** UNTRACKED. Absent from docs/architecture/deferred_interactions.md; docs/progress/phase_2b.md:37 records the capability as built ("returns engaged enemies for move/charge/ranged_attack") and nothing records that it is never invoked.

**Stage 3 impact:** Four concrete, specific errors a bot would make. (1) QUERY/EXECUTE DIVERGENCE — the sharpest one. A bot doing risk assessment by calling `Engagement.check_retaliation(unit, "charge")` is told has_retaliators=true and prices in N free melee attacks; a bot doing forward simulation by actually invoking `Phases._action_charge_execute` and reading HP back observes zero damage. The two Stage 3 integration styles the API invites give contradictory answers for the same move, so any hybrid (query to prune, simulate to evaluate) produces incoherent search values. (2) CHARGE BECOMES A FREE DISENGAGE. For a unit engaged with enemy A, the bot's action enumerator sees "move away" costing a real free hit (phases.lua:1482 delivers it) and "charge enemy B" costing nothing. Charge is therefore strictly dominant over move-then-attack as an escape: same AP, same repositioning, a bundled attack, and it launders away the retaliation. A search over the engine will systematically learn to break engagement by charging, an exploit of a rules bug rather than a strategy — and it wins against any human playing the printed rules. (3) SURVIVAL ESTIMATES ARE WRONG IN THE WORST DIRECTION. Because the rules resolve retaliation BEFORE movement, a charger can be killed en route and the charge never happens; in this engine the charger always arrives and always swings. A bot evaluating a trade ("charge the wounded Seeker, I survive on 3 HP") gets a guaranteed attack it should not have, understating incoming damage by (engaged enemies) x (full melee POW) on exactly the highest-tempo play in the game. Frenzied units are the acute case: `Actions.frenzied_charge_required` (actions.lua:448) COMPELS the charge, so the compulsion forces precisely the action that should provoke and the engine grants a free pass every time. (4) SKILL VALUATION IS SILENTLY WRONG. Nimble exempts move but explicitly NOT charge (engagement.lua:152, asserted by skills_spec.lua:88); with the charge path unwired, Nimble's charge clause is unobservable, so a bot ranking units or attachments (Boots of Celerity's blanket exemption included) measures zero differential where the rules give a real one.

### CA-25. `provokes_retaliation` is a total no-op for all seven skills that declare it — the dispatch key "skill" is not in the trigger table
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S52 (commit `32012ea`, `phase_2an.md` §1).** `skill = true` in the trigger table;
both skill paths refresh engagement before asking. Driven live: Heal while engaged raised the FREE
HIT die at P2 before the heal resolved. The caster-killed `cancelled = true` arm is live and hands off
at all three callers (pinned). The three mis-records named below carry a correction line as of S52.
*(Historical — S76: Relocate BUILT and provokes, G42.)* Also found: Relocate (Behemoth Khuyakine) prints "Provokes retaliation" but has no
`APSkills.DEFINITIONS` entry at all — an unimplemented skill, not a provoke gap.

**Rule / spec says:** game_rules.md:291 (§6.6 Triggers) "Specific ability/action that states it provokes retaliation"; docs/architecture/card_effects_tier_c.md:28 "All AP-cost skills that 'provoke retaliation' must trigger the retaliation flow before resolving" (and rows :17, :19, :20, :49, :50, :51, :53 name the seven skills).

**Code actually does:** `APSkills.use_skill` (lua/effects/skills.lua:2316-2339) and `APSkills.use_skill_from_grant` (:2429-2447) call `Engagement.check_retaliation(unit_id, "skill")`. `Engagement.get_retaliators` (lua/engagement.lua:148-151) opens with `if not _retaliation_actions[action_type] then return {} end`, and `_retaliation_actions` (:137-141) is `{move, charge, ranged_attack}` — "skill" is not a key, so the list is ALWAYS empty and `resolve_retaliations(1, ...)` falls straight through to the resolver. Affects Heal, Curse, Pray, Teleport, Reforge, Necromancy and Call Spellbound (lua/effects/skills.lua:22, :36, :43, :62, :102, :112, :132). No spec exercises `get_retaliators(..., "skill")`; `spec/effects/skills_spec.lua:3497` carries a comment asserting the opposite ("an ENEMY parked 0.25\" rim-to-rim from the caster would fire a free hit"), and it passes only because no free hit ever fires.

**Files:** lua/engagement.lua, lua/effects/skills.lua

**Tracked where:** UNTRACKED, and actively mis-recorded. docs/progress/phase_2h.md:7762 writes it up as user-confirmed live in TTS (2026-05-17: "retaliation flow fires for adjacent enemies per provokes_retaliation = true"); docs/progress/phase_2m.md:87 cites it as working engine behaviour; docs/progress/verification_attachments.md:105 repeats it for Sacred Prayerbook's Pray. Not in deferred_interactions.md.

**Stage 3 impact:** A bot's risk model for seven skills is inverted, and the engine is the thing lying to it. (1) The ONLY API the engine exposes for "what does this skill cost me in free hits" is Engagement.check_retaliation(uid, "skill"), and it returns {retaliators={}, has_retaliators=false} for every board state that exists — there is no input for which it returns true. A bot asking "should my healer cast Heal while engaged with three enemies?" is told the answer is free; the rules say it eats three 0-AP melee attacks BEFORE the heal resolves (§6.6 "Resolves BEFORE the provoking action", plus the FAQ at :298 that ALL engaged enemies may individually retaliate). (2) It systematically corrupts the shift-vs-skill decision, which is the single most common tactical choice these seven skills create: §6.6 says Shift does NOT provoke, so the correct line is shift-out-then-cast, costing an extra AP. The engine prices that extra AP at zero benefit, so a bot doing any AP-efficiency search will always prefer cast-in-melee and will deliberately park casters inside engagement. (3) Teleport is the designated escape tool; the engine makes disengaging by Teleport strictly free, so a bot learns to treat engagement as escapable at no cost — the exact opposite of the mechanic's intent. (4) The divergence is bidirectional and poisons lookahead: a bot that models retaliation correctly FROM THE RULEBOOK will mispredict the engine's own rollouts, while a bot tuned against the engine's simulation learns lines that are illegal at a real table. Either way engine-search and rules-truth disagree on a whole action class. (5) The caster-killed-by-the-free-hit branch (skills.lua:2330 and :2440, `cancelled=true` with deliberate no-AP-refund semantics documented at :2273-2279 and :2396-2400) is unreachable dead code, so a bot will never observe a skill failing that way and cannot learn the "casting can kill me before it resolves" case at all. (6) Because three progress docs record this as live-verified, a Stage 3 planner reading the project's own documentation will budget zero work for it and treat the behaviour as done.

### CA-26. Retaliation cannot be forfeited — §6.6's "optional" has no code, and no bot-visible choice
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S52 (Stage 2, `phase_2an.md` §2; contract G16).** `Combat.resolve_retaliation`
raises `retaliation_offer` at the retaliator's seat before the die, for both kinds and every caller.
Polarity: `retaliate == false` or a bare `false` forfeits (R-S52-9); anything else swings. Forfeit =
`callback(nil)`, no event, no damage, one chat line. `Combat._die_override` skips the offer. HUD:
badge + *"FREE HIT: <retaliator> may hit <target>. Retaliate?"* with Retaliate / Forfeit. Driven live
both ways. For a bot (§7.z of `driving_the_game.md`): `check_retaliation` still returns a bare list;
the per-retaliator choice is the sequence of `retaliation_offer` decisions.

**Rule / spec says:** game_rules.md:285 (§6.6 Properties) "Can be **forfeited** (optional). (FAQ)"; §17 Retaliation Sequence step 2 (:605) "Eligible unit DECLARES retaliation".

**Code actually does:** `Combat.resolve_retaliation` (lua/combat.lua:1660-1675) goes from the retaliator-exists check straight to `Combat.roll_die(retaliator.owner, ...)`. The only decision raised is `type = "die_roll"` (lua/combat.lua:332), and `UI_Decision._show_die_roll` (lua/ui.lua:3577-3608) renders a bare "roll your d20" prompt with no buttons — lua/ui.lua:1875 explicitly keeps die_roll out of the owner-badge/button path. There is no decline branch and no `DECISION_BTN_CHOICES` entry, so the retaliating seat is compelled. Every caller (lua/actions.lua:804, :1030, :1691; lua/phases.lua:1605; lua/effects/skills.lua:2328, :2438) drives the list unconditionally. Stage-3 relevance: a legal-action enumerator has no way to express "decline the free hit", so the action space is structurally short one choice at every retaliation.

**Files:** lua/combat.lua, lua/ui.lua

**Tracked where:** UNTRACKED. Not in deferred_interactions.md (R-13 covers only "_resolve_free_attack does not provoke a counter-retaliation", a different thing), and grep for "forfeit" across lua/ finds only the bidding forfeit and the S35 free-position forfeit_to_default.

**Stage 3 impact:** A bot's action space is short one legal choice at every retaliation and free hit, and the omission is not neutral — forfeiting is sometimes the strictly better play, so a bot cannot represent, learn or execute the correct move. The sharpest concrete case is Death Throes (implemented, lua/effects/templates.lua:684, `source = "death_throes"`): an engaged enemy declares a move; my Death Throes-adjacent unit is an eligible retaliator; the engine unconditionally calls `Combat.resolve_retaliation`, the swing lands, the target dies, and the death splash comes straight back onto my own retaliator and its neighbours. Under §6.6 the correct play is to forfeit the free hit; the engine gives the seat no way to, and `Engagement.get_retaliators` will not exempt it (the three exemptions are Nimble/NoRetaliation/Boots of Celerity, all granted, none elected). Same shape wherever a kill is bad for the killer: an on-defeat trigger the opponent wants fired, or wanting the provoking unit to stay alive and engaged so it cannot be redeployed. Mechanically, for a Stage-3 enumerator: (a) `Engagement.check_retaliation` returns `{retaliators, has_retaliators}` — a list, with no per-retaliator accept/decline field for a bot to fill, so the enumerator has nothing to enumerate over; (b) the only decision the flow ever raises is `die_roll`, which has no DECISION_BTN_CHOICES row and nil button labels, so `State.resolve_decision` accepts a d20 value and nothing else — a bot answering "decline" gets a number-shaped slot; (c) `Combat.resolve_retaliation`'s `kind` parameter ("retaliation" / "free_hit") drives chat wording and the prompt label only, not eligibility, so there is no existing seam to hang a choice on. Consequence for training: the retaliation branch is invisible to the policy — every rollout takes the forced swing, so the bot never observes the counterfactual and cannot learn the Death Throes-avoidance line, while a human opponent legally can play it. Secondary, from briefing error (1): a bot must also not expect any `provokes_retaliation` skill to draw a free hit — that branch is dead, so an opponent model that predicts a retaliation there will mispredict the resulting board.

### CA-27. `Combat.resolve_retaliation` validates nothing — a Ranged Only unit melee-retaliates, and null-stat units are prompted for a pointless physical roll
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S52 (commit `32012ea`; contract G17).** The eligibility lives in
`Engagement.get_retaliators` (free hits: every engaged enemy is filtered through
`Combat.validate_melee_attack`), NOT inside `resolve_retaliation` — a ranged defender's Counterattack
at its `rng` is the existing design and is regression-pinned. New `Combat.has_melee_stats` /
`melee_eligibility` (R-S52-6: EITHER null ACC or null POW forbids melee): `validate_melee_attack`,
`validate_charge`, the Charge button, the Counterattack/Riposte queue and Trial of Stone all consult
it. Driven live: a Ranged Only Raider and a real Primal Totem were both dropped from the retaliator
list. Row (2) (Londriel's Riposte at 8") is the deliberate ranged-Counterattack design, left as is.

**Rule / spec says:** game_rules.md:278 (§6.6) "A reactive MELEE attack"; §17:606 "Perform melee attack against the provoking unit"; §6.3:231 "All units can make melee attacks (unless relevant stat is null)"; §5:175 a null stat means the unit "CANNOT declare or perform actions using that stat AT ALL".

**Code actually does:** `Combat.resolve_retaliation` (lua/combat.lua:1660-1667) checks only that `State.units[retaliator_id]` exists, then rolls. It never calls `Combat.validate_melee_attack`, which is the function that encodes the melee eligibility rules — including the Ranged Only refusal at lua/combat.lua:96-98. `Engagement.get_retaliators` (lua/engagement.lua:148-176) filters only on Nimble, the NoRetaliation flag and Boots of Celerity; no caller filters the returned list. Concrete cards: Deadeye Archer is the one unit carrying "Ranged Only" (lua/cards.lua) and will swing in melee as a free-hitter; Murder of Shriekers, Primal Totem and Revalis Penitent print no accuracy and no power at all in CARD_DB, so they roll d20+0 for 0 damage and the engine still stops the game to make their owner physically randomise a d20.

**Files:** lua/combat.lua, lua/engagement.lua

**Tracked where:** UNTRACKED anywhere.

**Stage 3 impact:** The engine's legality API and its execution path disagree, and a bot's threat model is built from the API. Concretely: (1) A bot deciding whether to disengage queries `Combat.validate_melee_attack(enemy_id, my_unit)` to price the free hit. Against a Deadeye Archer it gets `{valid=false, reason="unit can only perform ranged attacks"}` and books the withdrawal as FREE — then `Actions.execute_move` runs `Engagement.check_retaliation` → `Combat.resolve_retaliation` and the Archer swings anyway for 3 damage on a hit. The bot's expected-value calculation is wrong by a full attack every time it disengages from that unit, in the direction that gets its own units killed. (2) The same query against Londriel, Spellwarden returns `valid=false` ("target out of melee range") for any shooter beyond 1", so a bot will freely trade ranged fire into her from 7" — and `templates.lua`'s rng-based gate admits her Riposte at up to 8", resolving as a melee swing at acc 4 / pow 5/3 that can one-shot a basic unit. The bot's planner receives an outcome its own model of the engine declared impossible, which is a planning failure, not a mis-estimate. (3) There is no predicate a bot can call that answers "will this unit retaliate, and for how much" consistently with what the engine does: `validate_melee_attack` is rules-correct but not consulted, `Engagement.get_retaliators` matches behaviour but is rules-wrong, so a bot validated against this engine learns a game the rulebook does not describe — the exact failure mode that makes Stage 3 evaluation untrustworthy. (4) On the flow side, the bot must answer a `die_roll` pending decision (`Combat.roll_die` → `State.set_pending_decision{type="die_roll"}`) for retaliations it had no way to predict, including for Murder of Shriekers / Primal Totem / Revalis Penitent whose swing it will value at 0 damage but which actually deals 1 on a natural 1. (5) Any Stage 3 self-play or search that mutates unit rosters or equips Vengeance and Retribution onto a ranged unit compounds (1) and (2) into an 8" "melee" retaliation from a unit that cannot melee.

### CA-28. Null ACC / null POW are not gated on attack declaration — `validate_melee_attack` checks neither
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S53 (Stage 1, commit `51fe0e1`, contract G18, `docs/progress/phase_2ao.md` §1).** The ranged half: `Combat.has_ranged_stats` (none of RNG / ACC / POW printed null — a ranged attack uses all three) gates `Combat.ranged_eligibility` FIRST with the reason `"unit has no ranged stats"` (never) before the existing `"no ranged capability"` (rng ≤ 0 now); `validate_ranged_attack` consults it, so every ranged door — the six Actions entry points, the Attack picker, the skill picker, Overwatch, Arcane Mirroring, the spell validators — is gated for free. Driven live: Discordant Voice (printed RNG –) wearing Hunter's Bow, enemy 2.68" away — the S52 build offered the Target button, the S53 build offers none; Armored Revenant (printed RNG 0) + bow still gets it. The S52 half-closure paragraph is kept below as the record.

**Status (S52): HALF-CLOSED.** The melee half closed with CA-27 (`Combat.has_melee_stats` reads
CARD_DB, not the normalised stats, so the sentinel survives; melee, charge, Counterattack and Trial
of Stone are gated). The RANGED half stays open: `validate_ranged_attack` still gates on RNG only,
so a null-ACC unit handed a range (Hunter's Bow) can still declare a ranged attack.

**Rule / spec says:** game_rules.md:175 (§5 Null Stats) "A stat of '–' means the unit CANNOT declare or perform actions using that stat AT ALL, regardless of abilities, items, or spells"; §6.3:231 "All units can make melee attacks (unless relevant stat is null)".

**Code actually does:** `Combat.validate_melee_attack` (lua/combat.lua:80-119) checks owner, Ranged Only, rim-to-rim range and LoE — and nothing about ACC or POW. `Combat.validate_ranged_attack` (:125-185) gates on RNG only. `Bridge._map_card_stats` (lua/bridge.lua:4555-4572) collapses absent stats to numbers — `acc = s.accuracy or 0`, `pow = (s.power_hit or 0).."/"..(s.power_graze or 0)` — so a printed-null unit reaches `Combat.effective_stat` as a real 0 and there is no sentinel left to test. The file already knows the correct pattern and applies it to speed alone ("NO default. A missing speed is meaningful", :4561-4567), which `Movement.validate_move`/`validate_charge`/`validate_shift` then honour. Three shipped units are affected — Murder of Shriekers, Primal Totem, Revalis Penitent all lack accuracy, power_hit and power_graze in lua/cards.lua — and each can spend 1 AP on an attack that is guaranteed to do nothing.

**Files:** lua/combat.lua, lua/bridge.lua

**Tracked where:** UNTRACKED. deferred_interactions.md has no null-stat row; the only null-stat discipline recorded anywhere is the speed comment at lua/bridge.lua:4561.

### CA-29. Null RNG is indistinguishable from RNG 0 in production, and combat.lua's comment asserts the opposite
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S53 (Stage 1, commit `51fe0e1`, contract G18, `docs/progress/phase_2ao.md` §1).** `Combat.printed_stat_is_null(uid, stat)` reads the printed card — `CARD_DB[card].stats` lacking the key (or an explicit `"-"` in `unit.stats`) — and `Combat.effective_stat` returns 0 for a printed-null stat WITHOUT firing `on_compute_stat`, which is the guarantee the old comment claimed and the code did not have. Measured before the fix, live: Hunter's Bow's Range 3 gave Discordant Voice `effective_stat rng = 3`; after: 0. Counterattack's `defender_rng`, Deadly Shot's half-range (now reads effective rng — it read raw `stats.rng`) and Heal's `range_stat` (now refuses a printed-null range before its 6" fallback) fall out of the same gate. `_map_card_stats` is unchanged — the sentinel lives in CARD_DB, not in `unit.stats`. The row below is the pre-S53 record.

**Rule / spec says:** game_rules.md:184 (§5 FAQ) "A unit with RNG 0 that gains bonus range CAN perform ranged attacks. But a unit with RNG '–' cannot, ever"; :181 "Null stats can NEVER be altered."

**Code actually does:** lua/combat.lua:140-147 states the guarantee explicitly — "RNG '–' (null) → can never ranged-attack, not alterable... effective_stat returns 0 for '–' WITHOUT FIRING the on_compute_stat pipeline, so null semantics are preserved automatically". That is false for every production unit, because `Bridge._map_card_stats` (lua/bridge.lua:4560) writes `rng = s.range or 0`: the "–" never reaches `unit.stats.rng`. `Combat.effective_stat` (lua/combat.lua:53-69) only short-circuits on `base == nil or base == "-"`, so a base of 0 DOES fire the pipeline, and `StatMods.DEFINITIONS["Range"]` (lua/effects/stat_mods.lua:31-33) adds per-level rng. Hunter's Bow (an ordinary attachment) grants Range, so equipping it to Discordant Voice, Paxos Gorehorn, Murder of Shriekers, Primal Totem or Revalis Penitent — the five CARD_DB units with no `range` field — makes a printed-"–" unit shoot.

**Files:** lua/combat.lua, lua/bridge.lua, lua/effects/stat_mods.lua

**Tracked where:** UNTRACKED, and the code comment at lua/combat.lua:140-144 is an in-source claim that the gap does not exist — the same failure shape deferred_interactions.md §7 exists to catch.

### CA-30. §11 "item destroyed without the unit being defeated → opponent gains mastery" has zero engine code
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S53 (Stage 2, commit `095df9a`, contract G19, rulings R-S53-2 / R-S53-3, `docs/progress/phase_2ao.md` §2).** `Combat.award_item_destroyed_mastery(owner, item)` pays the opponent `echo_cost` with one chat line; it is called from `EffectRegistry.fire_item_destroyed` — the one emitter — whenever the resolved reason is `destroy`, after the relic gate and before `Events.fire`. Two new reasons keep a defeat from paying twice: `defeat` (the sweep, Gift of Flesh; Everlasting Heart from Stage 4) and `banish` (Deadly Bargain's un-received kit — the FAQ says a banish grants no mastery). Hammerhaft's Heritage pays echo on all three destructions. Driven live: P1 Shatter on a Boneclaw Raider wearing Hunter's Bow — Stage 1 build P1 Mastery 0 → 0; Stage 2 build 0 → 2, chat *"Blue Hunter's Bow was destroyed — Red gains 2 mastery"*. The row below is the pre-S53 record (its line numbers predate S52).

**Rule / spec says:** game_rules.md:411 (§11 Mastery Gains) "If an item is destroyed WITHOUT the unit being defeated → opponent gains mastery = item's cost"; :418 FAQ "Destroying your own item DOES give opponent mastery."

**Code actually does:** There are exactly three mastery-award sites in the engine: `Combat.process_defeat` (lua/combat.lua:1191-1204, unit + attachment costs on defeat), `Endgame` relic claim (lua/endgame.lua:382), and one spell-specific half-award (lua/effects/spells.lua:4821). `EffectRegistry.unequip_attachment` fires `on_item_destroyed` (lua/effects/registry.lua:1266-1275) and the ONLY production subscriber is Hammerhaft's Heritage (lua/effects/legacies.lua:600), which grants the bearer's owner echo — never mastery to the opponent. The path is reachable in ordinary play: Caldera's Fist (lua/effects/legacies.lua:1730, "you may destroy an item equipped to it") calls `unequip_attachment` at :1969. Mastery is a victory input (Config.MASTERY_TO_WIN = 40, lua/config.lua:118), so this is a scoring gap, not cosmetic.

**Files:** lua/combat.lua, lua/effects/registry.lua, lua/effects/legacies.lua

**Tracked where:** UNTRACKED anywhere I can find — no register row, no verification tracker row, no progress-log note.

### CA-31. A critical graze structurally discards named bonus damage carried on the POW pipeline (Rites of Might), which the FAQ names by card
**Severity** rules_divergence · **Area** combat-damage · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S53 (Stage 3, contract G20, ruling R-S53-5, `docs/progress/phase_2ao.md` §3).** `Combat.resolve_attack` classifies the die first, then reads ONE virtual stat `bonus_damage` and adds it to all four results — crit_graze included — and carries it in the result so the three out-of-resolver recalcs (Disembody, Thunderous Devastation ×2) re-add it. Rites of Might registers on `bonus_damage` only (RP-7 closes with it: a graze now gets +N). Found alongside and fixed: Overwatch and Rebounding Throw applied +2 to BOTH pows (+4 on a crit) — now `pow_mod` (R-S52-5); a Spirit Master proxy attack forwards the master's `bonus_damage` and `pow_mod` (R-S53-5; Swarm skips the proxy). Driven live: Rites on Herald of Salvation (one engaged ally) + forced natural 1 → chat "crit_graze, damage=2" (Stage 2 build: 1). The row below is the pre-S53 record (its line numbers predate S52).

**Rule / spec says:** game_rules.md:245 (§6.3 Attack Results, Natural 1) "Always exactly 1 damage. No power modifiers from abilities apply. BUT effects that say 'deal bonus damage' (like Smite, Rites of Might) DO still apply. (FAQ)"; :249 repeats it.

**Code actually does:** `Combat.resolve_attack` (lua/combat.lua:255-258) sets `damage = Config.CRIT_GRAZE_DAMAGE` (=1, lua/config.lua:154) with no channel for a named bonus. Smite satisfies the clause because it adds its +5 OUTSIDE the pipeline, after classification, and explicitly includes crit_graze (lua/effects/skills.lua:549-557). Rites of Might cannot: its resolver (lua/effects/spells.lua:6432-6448) is an `on_compute_stat` handler on `pow_hit`/`pow_graze`, and resolve_attack reads all four pow stats at :244-246 BEFORE the branch — so on a natural 1 the one-shot latch is consumed and the bonus is thrown away with the pow values. This survives the register's RP-7 fix: RP-7 is about the pow_hit-read-first ordering on a NORMAL graze; making consumption attack-scoped still leaves the crit-graze branch reading no pow at all.

**Files:** lua/combat.lua, lua/effects/spells.lua, lua/effects/skills.lua

**Tracked where:** PARTIAL. deferred_interactions.md RP-7 records the adjacent normal-graze defect and is explicitly OPEN; the crit-graze structural case is not stated in it or anywhere else.

### CA-32. No re-validation of the attack target between §6.3 step 2 (validate) and step 4 (roll), across two interrupts that can move either model
**Severity** rules_divergence · **Area** combat-damage · **Confidence** likely · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S54 (contract G22, rulings R-S54-1/2/3, `docs/progress/phase_2ao.md` → `phase_2ap.md`).** Half (1) was a real divergence and is fixed at its source: `Combat.validate_attack_geometry` (the validators' range + LoS/LoE + Obscuring clause, factored out and ownership-free) now gates Shifting Winds' picker AND its `redirect_ranged` resolver, so a redirect beyond the attacker's RNG / behind a wall / the attacker itself is never offered and never resolved — any owner is still allowed (R-S54-2). Driven live on the S53 build: an RNG-8 Citadel Crossbowman was offered a Cabra Mauler **10.02"** away as a redirect and HIT it (*"d20=14 + acc=3 = 17 vs def=11 → hit, damage=5"*); on the S54 build the picker reads "(1 valid)" and the redirect onto the attacker's own Knight resolved. Half (2) closes as **not a divergence by owner ruling R-S54-1** (rules-literal §17: "provoking action then resolves") — a Knockback-pushed shooter still shoots; pinned by spec C1 and driven live (pushed to 8.94" rim, shot still landed). R-S54-3: Rush's absorber is exempt (D1). The gate also exposed a pre-S54 defect: with the shooter inside the 6" ring the picker offered the SHOOTER as its own redirect (now `"cannot target itself"`). The row below is the pre-S54 record (its line numbers predate S52).

**S55 follow-up (contract G23, rulings R-S55-1/1a/1b/1c/1d, `docs/progress/phase_2aq.md`):** the open question S54 left under this row — Rush of Salvation modelled as a FULL retarget (the roll against the absorber's DEF, the absorber's reactions) — was ruled by the owner: the absorber takes the **damage** only. `rush_absorb` writes `damage_absorber_id` / `absorb_for_id` (never `new_target_id`); the attack resolves against the declared defender; the raw figure is split `min(damage, absorber.health)` / overflow, both through `Combat.apply_damage` with a no-re-absorb marker; the absorber's defeat is processed before the overflow lands. Driven live on the S54 build (*"vs Cabra Mauler … vs def=16 → graze, damage=1"* — the absorber's seeded DEF rolled against) and on S55 (*"vs Tarok Beast … vs def=11 → hit, damage=5"* then *"Cabra Mauler absorbs 5 damage for Tarok Beast (Rush of Salvation)"*; a second run with the absorber at HP 2: *"absorbs 2 … ; 3 overflows to Tarok Beast"*, Mauler removed, standee to the tray, mastery 0 → 4). The review round found and the fix round closed: Pull suppressed by the widened `defeated`, re-absorption of absorbed damage by a third unit's Protection / Vexillum (pre-S55 for the absorb portion), a dead absorber's Death Throes meeting a defender already at 0 HP, Winds-then-Rush charging 3 echo for a dead cast, Devastate / Rend extra damage split across two units (R-S55-1d), Cleave's unchecked "nearby", an unlatched damage site.

**Rule / spec says:** game_rules.md:221-223 (§6.3) validate target → (ranged) retaliation resolves → roll; §17:579 "Check for enemies within RNG and LoS. If none → attack ends"; :616 "Swift spells and triggered abilities can interrupt between any declared-but-unresolved step".

**Code actually does:** `Actions.perform_attack` validates once at lua/actions.lua:685-702 and never again. Two suspension points then intervene. (1) The `attack_declared` swift window (:1292-1310) can redirect the attack: `_after_attack_declared` (:1279-1290) accepts `attack_ctx.new_target_id` on nothing but an existence check — Shifting Winds' resolver (lua/effects/spells_swift.lua:496-520) only requires the new target be within 6" of the ORIGINAL, so the redirected target can be beyond the attacker's RNG or behind full cover and is never re-run through `validate_ranged_attack`. (2) The ranged-while-engaged free hits (:795-812) run after that, and they fire `on_attack_hit_pre_damage` (lua/combat.lua:1809-1818), which is the Knockback seam — a free hit can push the ATTACKER out of range or LoS and the shot still resolves. The engine already treats this exposure as real one layer up: `Phases._action_charge_execute` (lua/phases.lua:1907-1911) documents "an Overwatch reaction carrying Knockback can push the charger out of melee reach between the move and the swing" and compensates the AP, but nothing re-validates the attack itself.

**Files:** lua/actions.lua, lua/effects/spells_swift.lua, lua/combat.lua

**Tracked where:** UNTRACKED. deferred_interactions.md carries no row on post-interrupt re-validation; the `any_unit` choice for Shifting Winds is deliberate and commented (lua/effects/spells.lua:703-706), but that comment is about WHOSE unit, not about range/LoS.

### CA-38. The item/equip door has no unimplemented gate — two pack attachments charge 2 echo and grant only zero-code skills
**Severity** rules_divergence · **Area** cards-effects · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** phase_2u.md Stage D doctrine, applied to spells: "an offerable card with no working resolver charges echo and does nothing", closed for spells by a pre-charge refusal covering scripted, swift-wrapped, drag and nested doors. deferred_interactions.md D-3 records "4 attachments are data-only … DEFERRED by design, fenced by a spec".

**Code actually does:** lua/phases.lua:9155 Phases._deploy_equip_execute reads cd.echo_cost, checks affordability, removes the card from hand and calls Actions.deduct_echo at :9185 — there is no equivalent of Spells.can_play_spell's `def.effect == "unimplemented"` refusal anywhere on this path, nor on the other four equip doors (phases.lua:9514/9594, effects/skills.lua:1186 Reforge, effects/spells.lua Barter). CARD_DB["Expiatrine Scourge"] (lua/cards.lua:2781) costs 2 echo and grants only Penance; CARD_DB["Myrkosian Magnifier"] (:3633) costs 2 and grants only Arcane Precision + Clean Strike. All three of those skills have ZERO occurrences anywhere in lua/ (measured over every module except cards.lua). Both cards are in lua/card_id_map.lua:483/485 and lua/data/card_spawn_db.lua:566/854, so they are reachable by physical card drop and by the !give helper. Equipping either debits 2 echo, consumes a hand card and an attachment slot, and produces no engine effect and no chat line.

**Files:** lua/phases.lua, lua/effects/registry.lua, lua/cards.lua, lua/card_id_map.lua, lua/data/card_spawn_db.lua

**Tracked where:** UNTRACKED. D-3's "fenced by a spec" is spells-only; docs/progress/verification_attachments.md:269-271 lists the three cards with handler status "stub", which overstates it (there is no stub, there is nothing) and says nothing about the echo charge.

**Stage 3 impact:** A bot enumerating deploy-phase equips gets a LEGAL answer for a card the engine cannot honour, and no way to tell it apart from a working one. Concretely, in order:

*(Historical — S56 refused the dead items; S76 built Penance, so every attachment is live.)* 1. LEGALITY LIES. Phases._deploy_equip_drop (phases.lua:9103) accepts Expiatrine Scourge, and Phases._get_equip_targets returns a non-empty target list, so "equip Expiatrine Scourge on U" enters the bot's legal-action set. For a pack SPELL the bot gets the opposite: Spells.can_play_spell refuses at effects/spells.lua:2988 before undo, echo and discard, printing "Cannot cast X: not implemented in the engine yet" — a prunable signal. There is no equivalent signal on the item path, so a bot that (correctly) treats "the engine accepted it and charged me" as "the effect happened" is systematically wrong for exactly these cards.

2. THE CAPABILITY QUERY LIES. After the equip, EffectRegistry.has_skill(unit_id, "Penance") returns 2 and unit.skills contains {name="Penance", level=2, granted_by="..."} (registry.lua:332). That is precisely the lookup a bot uses to decide whether to spend HP for damage. Penance reads "you may deal up to 2 damage to it; if you do, that attack deals that much extra damage" — a bot modelling it will forecast +2 damage on every attack by that unit, forever, and every one of those forecasts is wrong. Clean Strike ("critical graze becomes a graze") makes the bot mis-price defence: it will value the bearer as immune to crit-graze downgrades it will actually suffer. Arcane Precision (+X RNG where X = spells in discard) makes the bot believe its range envelope grows as the game goes on, so it will declare ranged attacks and movement targets it cannot legally reach and eat the refusal every time. Same shape on Oskarite Blade, where Power 1 IS real and Reap 2 is not — so the bot cannot even use "the card did something" as evidence the whole card works.

3. THE COST IS REAL AND DOUBLE. Actions.deduct_echo takes 2 of the seat's echo at phases.lua:9252, and game_rules.md:410 (implemented, pinned by spec/combat_spec.lua:1206) hands the opponent mastery equal to the unit's cost PLUS every equipped attachment's cost when the bearer is defeated. So the bot pays 2 echo it could have spent on a real unit and gifts the opponent +2 mastery on the mastery-race victory track (§8). Its evaluation function scores a strictly board-losing move as a gain, twice over.

4. NO REGRESSION FLOOR TO CATCH IT. Because spec/effects/validation_spec.lua has no attachment-skill walk, a future Stage 3 session that adds these cards to a bot deck list gets a fully green suite while the bot burns echo on nothing. The 17-name pack allowlist in that spec looks like the fence and covers the unit half only.

**Status: CLOSED S56 (owner choice in plan mode 2026-10-04: LENIENT; `docs/progress/phase_2ar.md`, contract G24).** A **dead** attachment — every printed skill in the new explicit `EffectRegistry.UNIMPLEMENTED_SKILLS` (23 names: the S29 three, the S34 seventeen, plus Penance / Clean Strike / Reap, which only attachments carry) — is refused by the play doors with the spell-side words *"not implemented in the engine yet"*; a **partial** one (Oskarite Blade) equips, grants ONLY its implemented skills (so `has_skill` is honest for every attachment-granted skill) and prints one `[Engine]` line per skill it did not grant, on a play only. `EffectRegistry.attachment_implementation(card)` → `{dead, missing, granted}` is the legality primitive; `Phases._get_equip_targets` returns `{}, reason` for a dead item. **What exploration corrected in this row:** there are FOUR play doors, not five — the deploy drop (`_deploy_equip_drop` → `_deploy_equip_execute`), Reforge (`effects/skills.lua`), Barter and **Call to Arms** (`effects/spells.lua`), which the row missed; the cited `:9514/:9594` are the no-cost `_deploy_swap_execute`. Only the deploy door charges echo for the item (Barter / Call to Arms charge the spell, Reforge charges AP), so "pre-charge" is exact for the deploy drop and Reforge (AP refunded), the picker-only point for Barter (its scripted resolver arm is post-charge, as its five sibling arms are) and not a refusal at all for Call to Arms (the card's own "or add it to your hand" route). D-3's "4 attachments are data-only" is **3** — Avakran Flute's Battle Cry works. Item 4 is closed by extending `validation_spec`'s walk to attachments with the allowlist replaced by the registry's two sets (disjointness asserted) and by the S56 fence (every unit / seeker / attachment / relic skill is `is_skill_implemented` XOR declared, no phantoms). The review round added: a hand of only dead cards auto-skips the equip step (no panel with no legal play), and Reforge's empty picker over a dead-only discard says so instead of "No attachments". **Residual, recorded in G24:** a save written before S56 with a dead item already equipped keeps its stale `unit.skills` entry through `rehydrate_after_load` until that item next moves; and a UNIT's own printed dead skills (Necrophage on Barrow Defiler, …) are still registered inert from its card — the honesty guarantee is for attachments. Driven live both ways (phase_2ar.md §6: S55 build equips the Scourge for 2 echo with `Penance == 2`; S56 build refuses it with echo unchanged and the card still in hand, then equips the Blade with `Power == 1`, `Reap == false`, both lines).

### CA-39. Arcane Mirroring mirrors ATTACKS only — its printed text says "an action or ability", and the narrowing lives only in two code comments
**Severity** rules_divergence · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** `CARD_DB["Arcane Mirroring"].ability_text` (lua/cards.lua:96): "After an enemy resolves an action or ability by spending 1 AP, an ally performs that same action or ability." Stage 2 exit criterion 1 (stage2_spec.md:583-585) sets the bar at "the seat can deliver the printed effect", and verification_spells.md:260 marks the card "✅ live (S35)" with no narrowing noted.

**Code actually does:** lua/effects/spells_swift.lua:800 `-- Only mirror attack actions for now` followed by `if trigger_context.action_type ~= "attack" then return end`. The def's timing filter opens the window for ANY 1-AP action (`filter = function(ctx) return ctx.ap_cost == 1 end`, lua/effects/spells.lua:1012-1014), and the slot's `candidate_filter` (lua/effects/spells.lua:1021-1023) returns false for any non-attack `action_type`. So a 1-AP move, shift or ability is a legal trigger by the card and the card is simply never offered — safe-inert (no echo charged, per register R-8), but the printed effect is not deliverable. A second, smaller staleness in the same neighbourhood: docs/architecture/answer_protocol.md:528 still marks the `action_resolved` emitter "🔴 bare" although S33 converted it and S35 drove it live.

**Files:** lua/effects/spells_swift.lua, lua/effects/spells.lua, lua/cards.lua, docs/progress/verification_spells.md, docs/architecture/answer_protocol.md

**Tracked where:** UNTRACKED. Not in deferred_interactions.md; verification_spells.md:260 reads as fully delivered.

**Status: CLOSED S57 (owner rulings R-S57-1 in plan mode 2026-10-04: the FULL printed text; the mirrored attack is the caster's pick among the ally's legal targets of the same type; a mirrored ability is LENT to any ally at the level the enemy used; `docs/progress/phase_2as.md`, contract G25).** The `action_resolved` window is now raised by three honest emitters — `Actions.perform_attack` with the REAL `ap_cost` (0 for a Single Minded / Cleave free attack, 2 for the attack half of a charge — three 0/2-AP attacks used to open a window the card does not grant), `Phases._action_move`'s tail for a PAID move, `Phases._action_skill`'s callback for a 1-AP skill — and the resolver is a dispatcher over the granted prompts on the caster's seat (`_prompt_granted_attack` with a type-narrowed list, `_prompt_granted_move`, the new `_prompt_mirrored_skill`), with `entry.lent_skill` honoured at the two has_skill gates. **What exploration corrected in this row:** `Actions.perform_attack` refuses any non-active unit, so the mirror could never re-enter its own window — the `is_resolving("swift")` comment that said it could was stale; there are THREE 0-AP attacks (SM, Cleave, and the charge's bundled swing reads as 1 AP with the old hard-coding), not one; the charge spends `AP_COST_SHIFT` (same value). The review round found the lent grant left OPEN on cancel (spendable at the ap_action door, poisoning a second mirror onto the same ally) and the movement ring left on the ally — both fixed with specs; the verifier found the melee/ranged narrowing indistinguishable in the first fixtures and one false-green example — both closed. Residuals in G25: Curse / Pray / Battle Cry / Spell Focus are not lendable (the card is withheld on those triggers); a granted sub-action inside Adrenaline Rush does not emit; no §6.6 free hit for a mirrored ranged shot while engaged (every granted attack's gap); the chain re-check offers a second copy against the same trigger; the physical click doors are seat-blind for every granted prompt. The second staleness in this row (`answer_protocol.md:528` "🔴 bare") is corrected in S57. Driven live on the S56 build (a paid move → no offer) and the S57 build (move → *"SWIFT REACTION — Valcarist Priest finished a move (2 available)"* → *"ARCANE MIRRORING — Cabra Mauler — drag to destination"* → the ally moved, undo gone; Heal → *"… used Heal"* → *"ARCANE MIRRORING — Cabra Mauler — Heal — pick a target"* → a unit WITHOUT Heal healed 4 → 6 at level 2; attack → *"ARCANE MIRRORING — Warfront Commander (2 valid)"* with the Raider AND the Beast painted → the Beast, not the actor, hit 5 → 1 off an *"ARCANE MIRRORING — Red: roll your d20"* prompt).

### CA-41. Deck-sourced attachment equips have no physical mirror — Barter leaves the swapped card docked under a unit that no longer carries it
**Severity** rules_divergence · **Area** deferrals-sweep · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** Recorded only in three code comments and one progress-log line: phase_2o.md:129 "Barter and Call to Arms stay deferred: they …". The register's B-12 covers a DIFFERENT attachment problem (an unbound `attachment_guids[i] == ""` truncating the list through JSON) and does not record the deck-sourced dock gap that produces those entries.

**Code actually does:** lua/effects/spells.lua:6172 (Call to Arms) and :6330 (Barter) both carry "⚠️ S28 B1 DEFERRED — DECK-SOURCED, so there is no GUID to pass" and call the two-arg `EffectRegistry.equip_attachment(ally_id, item_name)`, because "the card is still a face inside a Deck object … it has no GUID of its own until something takeObject()s it" and no deck→dock primitive exists (`Bridge.move_card_from_discard_to_attachment_slot` is the discard-sourced twin with no deck-sourced counterpart). lua/effects/spells.lua:6312 marks the worse half: "the unequip hands back the swapped item's GUID (second return value, discarded here) and its logical copy goes into the deck — so the physical card is left docked under a unit that no longer carries it, while the deck it supposedly rejoined does not contain it."

**Files:** lua/effects/spells.lua, lua/effects/registry.lua, docs/progress/phase_2o.md

**Tracked where:** UNTRACKED. B-12 is adjacent but is about the JSON truncation of unbound entries, not about the deck-sourced equips that create them or the docked-orphan card.

⚠️ **S38 — THE TWIN SITES ARE NOW GREPPABLE, AND CA-41 GAINED A SECOND, SHARPER CONSEQUENCE.**
Barter's two `S28 B1 DEFERRED` comments were retagged **CA-41** so they grep alongside Call to Arms'.
More importantly, S38 measured what the divergence *does* to anything that later resyncs: the two
sites push the decks apart in **opposite directions at equal totals**, so a `Bridge.shuffle_deck`
downstream of them **deletes** the swapped-out item and **duplicates** the tutored one. That is why
`Phases.shuffle_deck_if_synced` exists and why Barter's terminal shuffle stays logical-only.

**Whoever closes CA-41 must revisit three things**, all pinned by tests that are expected to *change*:
the `PINS the equip branch's known CA-41 residual` test in `spec/s37_deck_mirror_spec.lua`; the
`does not DESTROY the swapped-out item when a later Barter refuses` test, whose premise is that the
swap creates a divergence at all; and the source-scan fence asserting exactly **one** bare
`Phases._shuffle_deck` survives in `_resolvers["barter"]` — with CA-41 closed, that terminal can
finally become a guarded shuffle and the fence's expected count becomes 0 bare / 6 guarded.

✅ **CLOSED in S39.** All three of the above landed exactly as predicted: the residual test now
asserts the two decks are the **same length**, the destruction test now asserts they **agree** and
that the later Barter therefore *shuffles* instead of skipping, and the fence reads **6 guarded / 0
bare** — the last bare `Phases._shuffle_deck` **in that resolver** is gone. ⚠️ Not engine-wide: the
review round measured `Phases._shuffle_deck(` still live at `legacies.lua:418` and `skills.lua:2134`
(both followed by a physical mirror, so their ORDER is the open question, not their existence) plus
three genuine no-Bridge fallbacks. The fence only ever measured `_resolvers["barter"]`.

**New primitives:** `Bridge.take_deck_card_to_attachment_slot` (deck → dock, GUID read off
`ContainedObjects` *before* the take and returned synchronously, `on_done` from `takeObject`'s own
callback plus a `Wait.time` backstop, and the **face-down-deck spawn quirk** honoured — `rotation.y =
90` on the take, then the dock's own facing applied afterwards, the shape `_take_container_card`
already uses) and `Bridge.move_attachment_card_to_deck` (dock → deck: unlock first, stage above the
deck, delegate to the pre-existing `_reinsert_taken_card_into_deck`, then verify **by GUID** with
`_deck_contains_guid` — never by count).

🔴 **`false` FROM THE DOCK→DECK PRIMITIVE MEANS *NOTHING MOVED*, and that is a contract, not a
description.** Every caller's rollback acts on it. So the two late failure arms restore the card's
position and lock before returning, and a deck box that has degenerated to a lone `Card` is **refused
up front** — on that path the reinsert falls back to `group()`, which consumes both objects into a new
Deck with a new GUID and leaves nothing the same frame can verify against. Both were review-round
findings; the first was a **blocker** (a refused unequip re-equipped the item logically while its
physical card lay loose over the deck box, unlocked and never re-docked). Wrapped for resolvers as
`Phases.mirror_deck_equip` / `Phases.mirror_deck_unequip`, which keep the three-outcome shape
(headless → true, done → true, refused → false + one amber line).

**The ordering is Reforge's, and it is circular by nature.** `Bridge._compute_attachment_target`
derives the dock offset from `#unit.attachments`, so the equip must land **first** and the card is
only identified by the move that follows it — hence a two-arg equip plus
`EffectRegistry.bind_attachment_guid` afterwards, behind a **tail-name check**. The check runs
*before* the take here (Reforge does it after), so a mismatch refuses while the card is still safely
in the box.

**An untagged sibling defect was fixed in the same edit**: Barter's rollback re-equipped `returned`
**two-arg**, 31 lines after the unequip that had just handed its GUID back — so a Barter rollback
left a previously **bound** item unbound for the rest of the game, and the deploy swap's physical
loop skips unbound entries. It is three-arg now.

🔴 **A DELIBERATE NARROWING, STATED RATHER THAN HIDDEN.** An item put on a unit by a **two-arg**
equip has no card to move, so Barter now **refuses the swap outright** and restores the bearer,
rather than half-mirroring it — proceeding would recreate the exact divergence this closes. The
ordinary in-game equip binds (the deploy drop handler passes the guid, `phases.lua`), so what reaches
that arm is a legacy save or one of the unbound-equip sites recorded under "out of scope" below.

**Live-verified on a real 30-card deck** driven through the mod's own startup chain to the action
phase, with a bearer equipped through the real deploy-equip flow: engine deck **23 vs deck box 23,
element-wise identical** after the swap; the tutored card **bound**; the swapped-out card physically
**in the box**; and the terminal shuffle **ran** (box order changed) instead of refusing. Mutation
check on a full tree copy: **10/10** reverts go red at a named test.

**S42 addendum (2026-09-15, `phase_2ad.md`) — the last card, and the gate in front of it.** S39's
deck→dock primitive `Bridge.take_deck_card_to_attachment_slot` had only the "resolve answers a bare
Card" collapse shape, which S41 measured is the one that never occurs (a dead deck GUID resolves to
nothing). It now has all three: a nil resolve and a zero-row dying wrapper both fall to the lone-Card
scan through one shared locator (`_locate_lone_deck_card`, the same body `_take_deck_card` uses), and
nothing can `takeObject` a zero-row Deck. That arm was still unreachable from Barter and Call to Arms
because `Phases.mirror_deck_equip`'s pre-flight gate (`_has_deck_object`) reads a collapsed box as
"headless" and reports a silent success — so a new name-agnostic `Bridge.deck_is_present` (box OR a
usable resting Card at the home that the engine's own list corroborates) gates both mirrors. **The
review round then caught the session's own ruling being false:** the corroboration is a take-direction
rule ("callers pop the engine's list before the mirror"), and Barter — the unequip mirror's only
caller — pushed `returned` onto the list one line BEFORE calling it, so the widened unequip gate was
inert and its pinning spec used a list the caller never presents. Barter now inserts `returned` only
after a successful unequip mirror, and the rollback's `_remove_from_deck` moved below the refused-arm
return (it strips the FIRST name match, so on a deck holding a second copy it would have deleted a
real card). **Accepted, registered as D-18:** on a box collapsed to a lone Card the unequip primitive
refuses cleanly before touching the docked card, and Barter prints "the swap is off" and restores the
bearer — a visible refusal over a card a later resync would delete — until
`Bridge.move_attachment_card_to_deck` learns to regroup with the lone card (a sync→callback contract
change needing a live probe). Live: Barter tutoring on a 2-card box whose Hammerhaft draw collapsed
it mid-cast docked the lone card through shape (ii) with its own row GUID bound, box and engine both
empty afterwards.

### CA-45. The attachment dock computed for a unit in the DEPLOYED-CARD ROW is off the playable surface — every attachment card slides back to the row
**Severity** cosmetic_but_visible · **Area** bridge-physical · **Confidence** certain · **Adversarially verified** measured live, three paths

**NEW in S39, and it is PRE-EXISTING — not introduced by CA-41's work.** `Bridge._compute_attachment_-
target` places the dock `RELIC_ATTACH_Z_OFFSET` (2.5″) *behind* the unit card. That convention was
designed for a unit represented on the battlefield; a **deployed** unit's card sits in the
deployed-card row at |z| = 28, so the dock lands at |z| = 30.5, which is off the surface the cards
rest on.

**Measured live 2026-09-08**, on one card and one unit, three ways — all three leave it at the row's
z = −28.00 instead of the computed z = −30.50:

| Path | Result |
|---|---|
| the deploy-equip flow (`Bridge.move_card_to_attachment_slot`, pre-existing) | settles at (−4.38, 3.70, −28.00) |
| the new deck-sourced `Bridge.take_deck_card_to_attachment_slot` | settles at (4.38, 4.10, −28.00) |
| an **instant** `setPosition` straight to the dock — no animation to blame | settles at (−2.19, 3.80, −28.00), `resting = true` |

The third row is the decisive one: the card physically **cannot rest** at the computed dock, so this
is geometry, not timing, and no amount of lock/settle tuning changes it. The same primitive lands
**exactly** on target (xz error 0.000, measured three times) for a unit positioned on the
battlefield, which is why it has never shown up before.

**Not fixed here**: changing the offset changes where *every* attachment card goes, on all three
paths at once, and that is a visual-design decision rather than a repair. Engine state is unaffected
— the binding, the deck lists and the defeat/swap paths all key off the GUID, not the position.

🔴 **RETRACTED in S40 (2026-09-14) — a DRIVER artefact, not a product defect.** All three S39
measurements above — one attachment card, three paths — were of a card **inside the seat's hand
zone** (player1's spans x ±7.5, y 1.5–8.5, z −31..−25), and so were both unit cards this session
read, at (x, 3.70, −28), locked. A scripted deploy hands `Bridge.place_unit` a card that never left
the hand bar, and `place_unit` parked it with `lift_first = false` — which `_park_deployed_card`'s
own doc block says a hand-owned card ignores: TTS re-lays it out in the hand. The dock 2.5″ behind
such a card is inside the hand zone as well, and the hand laid the attachment out as a hand card.
That is the "slide". With the unit card genuinely in the deployed row (moved there by hand), an
instant `setPosition` of the same attachment to `_compute_attachment_target` rests **exactly** at
(−11.50, 0.96, −22.00) — dz = 0.00, `resting = true`. A player who drags to deploy never sees any of
this; the three rows above are all measurements of the hand zone. **Fixed for the scripted / bot
path in S40, in both places it bit:** `place_unit` now lifts first when the card is hand-owned
(`_card_is_in_seat_hand`, `lua/bridge.lua`), and so does `Bridge.move_card_to_attachment_slot` — the
same trap caught the ATTACHMENT card of a scripted deploy-equip, measured after the unit-card fix:
it rested at (4.38, 4.10, −28.00) inside the hand zone, relocked there by the 60-frame relock, while
the dock was (−14.00, 0.91, −22.00) — the same Great Shield in the same hand slot S39 measured, hence
the identical triple. A bot deploying or equipping from the hand now gets the same park
a drag gets. The user's
"tucked under" ruling of 2026-09-14 was made on the retracted description and was **not**
implemented — the dock geometry works. ⚠️ Housekeeping: this id collides with the *Back for More*
CA-45 above (a pre-existing duplicate); left as is so existing citations keep resolving.

### CA-46. Every "draw a card" EFFECT is logical-only — `Phases._draw_card` has no physical mirror, and eight callers use it directly
**Severity** rules_divergence · **Area** deck-fidelity · **Confidence** certain · **Adversarially verified** found by the S39 review round, confirmed against source

**NEW in S39, PRE-EXISTING, and it is CA-44's shape in the one place the CA-44 sweep never looked.**
S36–S38 closed the *tutors* (search your deck for a named card). They did not touch **draws**.

`Bridge.draw_card` is the mirrored primitive: `Phases._draw_card` for the logical half, then a
physical `takeObject{top = true}`. `Phases._draw_card` alone pops `State.players[pk].deck[1]` into the
hand and **touches no card on the table**. Eight callers use it directly:

| Site | What it is |
|---|---|
| `lua/effects/legacies.lua:595` | **Will of the Forge** — draws on every `on_item_equipped` |
| `lua/effects/spells.lua:3799`, `:3818`, `:3823` | reactive draws |
| `lua/effects/spells.lua:4450`, `:4453`, `:4454` | Chaotic Bargain (draw 1, or draw 2) |
| `lua/effects/spells.lua:4739` | — |
| `lua/bidding.lua:918` | — |

(`bridge.lua:502` is `Bridge.draw_card`'s own logical half and `phases.lua:9867` is the no-Bridge
fallback; both are correct.)

Each such draw leaves the engine's list one card SHORTER than the deck box, with the *same* card
still on top of the box — and `Bridge.draw_card` couples the two by ORDER, so from that point every
later draw deals a different card than the engine records, until something resyncs.

🔴 **CA-41's terminal is the first thing that NOTICES, and it is not the cause.** With a Will of the
Forge legacy, `EffectRegistry.equip_attachment` fires `on_item_equipped` between Barter's
`_remove_from_deck` and its mirror, so by the time the guarded terminal compares the two decks they
differ by one and `Phases.shuffle_deck_if_synced` **refuses**, printing *"engine deck and deck box do
not agree (N cards vs N+1)"*. That is the guard working correctly on a divergence someone else
created — but it names Barter, which is the wrong culprit, and it happens on **every** equip for that
seat.

**Not fixed in S39**: the repair is per-call-site (each caller has to decide whether its draw is a
real draw), it is eight sites across four modules, and it is a strictly larger piece of work than the
item this session was scoped to. **No spec or harness scenario registers an `on_item_equipped`
handler**, which is why the whole suite is blind to the interaction.

✅ **CLOSED in S40 (2026-09-14).** `Phases.draw_card` is the public mirrored draw — a wrapper over
`Bridge.draw_card`, with `Phases._draw_card` as its no-Bridge arm — and all **eight call sites across
two modules** (seven printed effect arms) route through it. A source-scan fence in
`spec/s37_deck_mirror_spec.lua` reads `lua/_build_order.txt` and pins the allow-list: `bridge.lua` 1,
`bidding.lua` 1, `phases.lua` 3, every other file 0.

⚠️ **Three corrections to the entry above, all measured by the review round:** the handler is
**Hammerhaft's Heritage** (`legacies.lua`), not Will of the Forge — Will of the Forge is the *legacy
card* that grants it; `lua/bidding.lua:918` is the mulligan's **no-Bridge fallback** (the `else` arm
of `if Bridge then Bridge.draw_cards`), correct and exempt, so the table's nine rows were eight real
sites plus one fallback across **two** modules, not "eight across four"; and "no spec registers an
`on_item_equipped` handler" was false (`spec/effects/legacies_spec.lua` does) — what no spec had was a
legacy against a **physical deck fixture**.

**The fix round's blocker, and why the primitive changed shape.** The first S40 draft kept
`Bridge.draw_card`'s positional take (`takeObject{ top = true }`). The review round measured that
Hammerhaft's draw fires inside `EffectRegistry.equip_attachment`, which Barter calls between
`_remove_from_deck` and `mirror_deck_equip` and Call to Arms calls between its reveal loop and the
restore — windows where the engine's `deck[1]` is deliberately NOT the box's top row — so the take
dealt the wrong real card: Barter with the tutored item on top **aborted the whole swap** with the
item's own card dealt into the hand; Call to Arms **always** dealt a revealed card; Barter's swap
branch dealt back the **just-returned item** (its physical return lands at the TOP, the engine's at
the bottom). `Bridge.draw_card` now takes **by NAME** — the first `ContainedObjects` row named what
the engine popped, by GUID; `top = true` survives only as a beaconed fallback when the box holds no
such card — so order may disagree inside a resolver's window while the multiset, which is what the
guarded terminal checks, stays right. Ruled by the user 2026-09-14 (by-name; deal-top-plus-beacon on
a missing name).

**The last card.** A one-card Deck collapses into a bare Card with a NEW GUID — measured live: the
old deck GUID is dead, `Bridge._resolve_deck` returns nil, and a `Card` sits at distance 0.00 from
the deck home. So the last card of any deck had never been mirrored on ANY draw path, refresh
included, and the first draft's `type == "Card"` arm behind `_resolve_deck` was unreachable.
`Bridge.draw_card` alone now asks `_try_zone_scan` for a `Card` at the deck home when the deck
resolves to nil, checks its name against what the engine drew, and moves it with
`Bridge.move_card_to_hand` (ruled: draw_card only). `Bridge.take_deck_card_to_hand`'s identical
degenerate arm is **still unreachable** for the same reason — registered here, not fixed.

**Live, twice, on a real 30-card deck driven through the mod's own chain:** Chaotic Bargain dealt
two real cards; Hammerhaft inside Barter with the tutored item at row 2 AND at row 1 — both swaps
went through, decks 21/21 element-wise, the terminal shuffle ran, no refusal line; twenty consecutive
by-name draws with zero beacons; and the collapse — the lone Card left the deck home for the hand
zone with no beacon (measured twice: the second time with the seat's legacy card 4.00 from the home
and another card at 5.00, both left untouched by the 1.5″ Card-scan radius the round-2 review asked
for). **Measured, not assumed:** `getData().ContainedObjects` is NOT stale in the same
frame as a `takeObject` (23 → 22 immediately, the taken GUID gone). Recorded in `Bridge.draw_card`'s
doc block. Mutation verification: 11 of 12 reverts red on a full tree copy; the twelfth (the fixture
`top` guard on an empty box) is a booked no-cover for a future-scenario guard.

### CA-47. Choice of Brutality moves the engine's top two cards with no physical mirror — CA-44's shape, surviving in the one resolver the sweeps never listed
**Severity** rules_divergence · **Area** deck-fidelity · **Confidence** certain · **Adversarially verified** found by the S40 review round while checking the "no unmirrored pop survives" claim, confirmed against source

`_resolvers["choice_of_brutality"]` (`lua/effects/spells.lua`, search the resolver name) pops two
entries off the engine's list, files one into `.hand` and one into `.banish`, and calls **no** mirror
primitive — the only Bridge/Phases touch in its body is the pure read `Phases._peek_top`. Its sibling
`hunters_sense` does the same top-N-to-hand move and mirrors it through
`Phases.mirror_deck_take_to_hand`. So after one cast the engine's deck is two cards shorter than the
deck box, with both cards still faces in it — exactly CA-44's shape.

~~**Fix when scoped, the `hunters_sense` way:** the keep through `Phases.mirror_deck_take_to_hand`, the
banish through the banish mirror. Not touched in S40 (out of scope).~~

**CLOSED in S41 (2026-09-14, `phase_2ac.md`) — and the prescribed fix above was wrong.**
`Phases.mirror_deck_take_to_hand` ends in `Bridge.shuffle_deck`, which rebuilds the engine list from
the box (its headless arms shuffle logically too); Choice of Brutality has no shuffle in its text, and
its single-card form drops `on_done`. There was also **no deck→banish primitive at all** —
`Bridge.move_card_to_banish` resolves a live object by GUID, and a row inside the box has no object
until it is taken. What closed it: a shared take core `_take_deck_card(pk, name, place, cb)` with
**new** `Bridge.take_deck_card_to_banish` / `take_deck_card_to_discard`, and a **new no-shuffle,
ordered, per-take mirror** `Phases.mirror_deck_takes_no_shuffle` (`mirror_deck_keep_and_banish` for
this card) whose repair puts a failed take back on **top** in peek order. The resolver is async behind
one latched terminal; **damage is dealt only when the banish physically happened** (ruled). The same
session made the one-card collapse reachable for **every** by-name take (S40's note below is closed):
the core treats a nil resolve AND a zero-row dying Deck wrapper as collapsed, scans the deck home for
the lone Card (name-checked, y ≤ 2.0, not in flight, **not smooth-moving** — a card drawn in the same
frame glides from the home and used to win the scan), and never calls `takeObject` on a zero-row Deck
(a CLR NRE that bypasses pcall, measured). Live on a real deck: both cards left the box in one cast
(engine = box 21/21 in order), and the duplicate-name 2-card collapse put one copy in the hand zone
and the other on the banish pile with nothing left at the home.

### CA-49. Four legacy passives take a card out of the engine's deck with no physical mirror — the sweeps walked `_resolvers[...]` only, and the one self-admitted gap was cross-referenced nowhere
**Severity** rules_divergence · **Area** deck-fidelity · **Confidence** certain · **Adversarially verified** found while scoping CA-47 (grep for every `_remove_from_deck` / `table.remove(deck, 1)` outside `_resolvers`), confirmed against source, all four driven live in S41 · **CLOSED in S41** (`phase_2ac.md`)

Ark's Vision (deck→hand, inside another handler's `on_cards_peeked` fire, with no completion
channel), Molech's Augury (deck→hand on a spell; deck→discard on the Discard answer), Chaotic Impulse
(deck→discard on "otherwise, discard it"; deck→hand→free cast on Play). Chaotic Impulse's comment
said "KNOWN GAP, reported not fixed … Bridge has no 'discard the top card' helper" — true when
written, stale by S37 (`Phases._mirror_deck_card_to_battlefield` composed one), and cited by no
document. A free cast never moved its physical card either: `Bridge._on_spell_resolved_move_card`
acts only on a capture armed by a real `onObjectDrop`.

**What closed it:** every site routes through `Phases.mirror_deck_takes_no_shuffle` (each re-checks
`deck[1]` after its take, so only a no-shuffle mirror fits). Ark's Vision mirrors fire-and-forget
(a failed take is repaired to the top, where the emitter's re-peek looks). Molech's Augury chains
`finish()` off the take and fires `on_card_discarded` (Cursed Resolve's +2) **only when the discard
physically happened**. Chaotic Impulse's play branch moves its whole target dispatch inside the
take's `on_done`, arms `Bridge.capture_spell_drop` with the take's GUID (snapshot-and-restore, because
an OUTER dragged cast may own the slot — the review round's blocker), and its three non-play exits
put the real card back into the box or onto the pile. Live: all four sites, including the deferred
target prompt rendering a frame after the Play answer.

**Noted, not fixed:** Ark's Vision reads `data.cards[1]` off the emitter's payload with no re-peek
of its own, and `_remove_from_deck` removes the first copy by name at any index; the by-name physical
take mirrors the same card, so the two sides agree with each other.

### CA-48. A Hammerhaft draw raised while a tutor has TRANSIENTLY emptied the engine's deck list registers an instant deck-out loss
**Severity** rules_divergence (rare) · **Area** deck-fidelity / endgame · **Confidence** high · **Adversarially verified** found by the S40 round-2 review, confirmed by reading; not reproduced live

**Pre-existing, not introduced by S40** (the logical-only draw did the same). Call to Arms' reveal loop
pops cards off the engine's list until it finds an attachment and only restores the revealed cards
*after* `EffectRegistry.equip_attachment` has fired `on_item_equipped`; Barter's `_remove_from_deck`
likewise runs before its equip. If the tutored item was the engine's LAST listed card, the list is
empty when Hammerhaft's Heritage draws, `Phases._draw_card` sets `deck_empty_loss` and calls
`Endgame.check_immediate_loss()` in the action phase — an instant loss over cards that are about to be
put back. ~~**Fix when scoped:** restore the revealed cards (and defer the tutor's logical remove) before
firing `on_item_equipped`, or give `_draw_card` a way to know it is inside a resolver window.~~

**CLOSED in S42 (2026-09-15, `phase_2ad.md`).** Call to Arms' revealed-card restore loop now runs
ABOVE the equip, so at the draw the engine's list is whole minus only the tutored item — which matches
the box, since `Phases.draw_card` takes by name. The S39 ordering constraint (restore before the
physical half, because the guarded shuffle compares as a multiset) holds a fortiori. **Barter was
checked and left alone, by ruling verified in source twice:** on its swap branch `returned` is in the
engine's list before the remove and the equip, so the list is never empty at the draw; on its no-swap
branch the deck genuinely is empty after tutoring its last card — nothing is coming back — so a
Hammerhaft draw losing there is the printed rule (`game_rules.md` §"must draw … but has no cards"),
not this defect. Pinned by `spec/s42_ca48_spec.lua` (RED-first: `deck_empty_loss` set under the old
order) and driven live on a real Hammerhaft seat with the item last in a three-card deck: no loss,
the draw dealt the card under the item, the item docked with a bound GUID, and the box collapsed to
the lone remaining card that the new presence predicate sees (`phase_2ad.md` §live). The design
note stands: `Phases._draw_card` still has no channel for "this emptiness is transient", so any
future resolver with an equip between a pop and a restore reopens this by construction — the rule is
"restore before you equip", and CA-46's `on_item_equipped` reentrancy note applies to every deck
tutor.


### CA-50. Hammerhaft's Heritage pays out on a Barter SWAP and draws on a Barter ROLLBACK — an unequip-to-deck is booked as "destroyed", a re-equip after a refused swap as "equipped"
**Severity** rules_divergence · **Area** legacies / deck-fidelity · **Confidence** certain · **Adversarially verified** measured live in S42 (2026-09-15), not yet reduced to a spec

**Rule / spec says:** Hammerhaft's Heritage (`cards.lua` SKILL_DB): "on item equipped draw a card; on
item destroyed gain echo equal to the item's cost". Barter's text returns the bearer's item to the
deck — it is not destroyed — and a swap the engine refuses and rolls back equips nothing new.

**Code actually does:** `EffectRegistry.unequip_attachment` fires `on_item_destroyed` for every
unequip, and `EffectRegistry.equip_attachment` fires `on_item_equipped` for every equip, so on a
Hammerhaft seat: (a) every SUCCESSFUL Barter swap pays the returned item's cost in echo (the unequip
half); (b) a REFUSED swap (D-18: the deck box collapsed to a lone Card) pays that echo AND draws a
card, because `restore_returned` re-equips the bearer's own item three-arg. Measured on the final S42
build with Red = Will of the Forge (`auric`), Skirmisher carrying Feral Gauntlets (cost 2), engine deck
`{Horned Helmet}`, box a lone Card: Barter → "[Engine] 'Feral Gauntlets' could not be returned to
player1's deck box (no deck object for player1)." → "[Barter] … the swap is off." — correct — and
then echo 14 → 15 (−1 cast, +2 "destroyed") and Horned Helmet, the very item Barter was tutoring,
DRAWN to the hand (logically and physically) by the rollback's re-equip, leaving the engine deck
empty. A seat can farm a draw and echo from a refused swap. (a) is pre-existing since S39's swap
shape; (b) became reachable when S42 made the refusal reachable.

**Files:** lua/effects/registry.lua (`equip_attachment` / `unequip_attachment` event emitters),
lua/effects/spells.lua (Barter swap + `restore_returned`), lua/effects/legacies.lua (Hammerhaft's
Heritage)

**Fix when scoped:** an event payload field distinguishing destroy from return-to-deck / rollback
(`reason = "swap" | "rollback"`), and Hammerhaft's two handlers gating on it; or `restore_returned`
re-equipping through a silent door. Needs a decision on whether a swap's returned item ever counts as
"destroyed" (it should not) — spec it RED-first on both halves.

✅ **CLOSED in S43 (2026-09-17, `phase_2ae.md`) — as a CLASS, not a Barter fix.** A census found 30
production call sites of the two registry mutators, of which only 4 are plays and 3 are destroys; the
rest are returns, transfers, deploy swaps and rollback arms — and the two most canonical destroys
(the defeat sweep in `combat.lua`, Gift of Flesh) fired NOTHING. Now: every call carries
`opts.reason` from `EffectRegistry.ITEM_EVENT_REASONS`, `EffectRegistry.fire_item_destroyed` is the
one emitter (the defeat sweep and Gift of Flesh call it after both halves of the discard), the
Umberland Lantern arms fall through to the fires, Hammerhaft gates on `play` / `destroy`, and the
"may" became a real Draw/Decline HUD prompt (`hammerhafts_heritage_draw`) that is answered BEFORE the
owning flow re-prompts (`engine_contracts.md` G4; `deferred_interactions.md` R-20/R-21). A source-scan
fence (`spec/s43_ca50_fence_spec.lua`) demands an explicit known reason in the 4th argument at every
production site. Both halves of the measured defect re-driven live on a real game: a Barter swap
costs exactly the cast (echo 14 → 13, the returned item back in the box), a real defeat pays the
item's cost (+2) with the card on the physical pile.

### CA-51. Deadly Bargain with NO Spirit named strips the ally's kit and re-equips it nowhere — the items leave the game silently
**Status: CLOSED S44** — an un-received item (no Spirit named; a named non-Spirit; a Spirit not in hand; a failed deploy; each item the Spirit refuses) goes to the owner's discard by the ally's pre-banish card anchor and fires `destroy` (R-S44-2 — Hammerhaft is paid); a refused move prints a `[Deadly Bargain]` beacon. An un-received RELIC returns to the relic deck bottom with a husk at the ally's square (R-S44-6); since S121 the owner also loses 10 mastery (rulebook p17: a carrier "removed from the battlefield for any other reason"). Pinned in `spec/s44_ca51_ca53_spec.lua`; driven live twice (`phase_2af.md` §5 #3, #7). The row's "removed_guid is never captured" was wrong (the snapshot holds the GUIDs) and there are FOUR exits, not one.

**Severity** engine_defect · **Area** spells / attachments · **Confidence** certain · **Adversarially verified** S43 review Lens 4 + adjudicator, pinned as a `pending()` example in `spec/s43_ca50_spells_spec.lua`

**Code actually does:** the unequip loop (`spells.lua`, `deadly_bargain`) snapshots and strips every
attachment with reason `transfer` BEFORE anything is known about the receiving half; the whole
re-equip block sits under `if spirit_card and spirit_card ~= ""`, so with the optional Spirit slot
empty (or the Spirit refused per item by rank/slot) `snap_attachments` is dropped on the floor: no
hand, deck, discard or unit holds the items, `removed_guid` is never captured so the physical cards
strand too, and — since S43 — no echo is paid either (it is not a `destroy`). **Pre-existing**
(pre-S43 the blanket emitter paid the cost and still lost the items). **Fix when scoped:** decide
what a banished unit's items are (the rules say nothing), then either discard them with reason
`destroy` or return them to hand; the reason at that arm is decided with the fix (S43 ruling, parked).

### CA-52. Caldera's Fist's destroyed item reaches no discard pile
**Status: CLOSED S44** — Caldera's Fist inserts into the owner's discard and dispatches `Bridge.move_attachment_card_to_discard` by the GUID captured before the unequip, then reflows the bearer's dock; Everlasting Heart dispatches after its EXISTING logical insert — the row's "same shape" was half wrong, and applying "insert then dispatch" there would have doubled the entry. Pinned in `spec/s44_ca52_spec.lua`; the Fist driven live (`phase_2af.md` §5 #4: both Helmets merged into the discard Deck at the pile, census agrees).

**Severity** engine_defect (card fidelity) · **Area** legacies / attachments · **Confidence** high · **Adversarially verified** read in source during the S43 census; not reproduced live (the S43 drive declined the prompt to keep the defeat scenario)

**Code actually does:** `legacies.lua`'s Caldera's Fist callback calls
`EffectRegistry.unequip_attachment(pick.unit_id, pick.item, nil, { reason = "destroy" })` and stops:
the name is not inserted into the owner's discard and no `Bridge.move_attachment_card_to_discard` is
dispatched, so the item's logical entry vanishes and its card stays docked under the unit. Everlasting
Heart (`legacies.lua`) has the same shape. **Fix when scoped:** insert into `State.players[owner].discard`
then dispatch the physical move, in that order (the Bridge stacks by pile length), exactly as
Shatter does.

### CA-53. Gift of Flesh on a relic-bearer orphans the relic card and spawns no husk
**Status: CLOSED S44** — Gift of Flesh IS a defeat by its printed text ("It is defeated" — R-S44-3), so §11 applies in full through the shared `Combat.lose_relic_on_defeat(unit_id, unit, death_pos, opts)` extracted from the sweep: relic to the deck bottom, husk at the death position, the −10 to the owner (the row never named the penalty). Pinned in `spec/s44_ca51_ca53_spec.lua`; driven live (`phase_2af.md` §5 #5: mastery 15 → 5, the relic card at the deck bottom; the husk aborted only because the SEED skipped the claim that frees a tray slot — see CA-56). Found live on the same drive and fixed: Gift of Flesh on the ACTIVE unit froze the phase (no activation teardown) — now one shared helper for Gift of Flesh, Deadly Bargain and `_return_unit_to_hand`. **S45 promoted that helper to `State.end_activation_if_active`**: seven registry-bypassing removal sites (`combat.lua` ×2, `effects/legacies.lua`, `effects/spells.lua` ×4), fenced by `spec/s45_teardown_fence_spec.lua` — every `State.units[x] = nil` under `lua/` must carry the call within 12 lines above it, with no exemption list. Decree of Valcaris was the unfenced fourth: it removed the returned ally with no teardown at all and froze the phase, found in S45 orientation before the fence existed (`phase_2ag.md`).

**Severity** rules_divergence · **Area** spells / relics · **Confidence** high · **Adversarially verified** the resolver's own comment records it; S43 review Lens 4 re-read it

**Code actually does:** the resolver's attachment loop skips relics (correctly — a relic belongs to the
relic deck), but unlike the defeat sweep it has no `Bridge.return_relic_to_deck` and no
`Endgame.spawn_husk`, so a sacrificed relic-bearer keeps its relic card on the table with no owner
and drops no husk. **Pre-existing; a rules question first** (does a sacrifice count as a defeat for
§11's losing-relics sequence?), then a wiring one.

### CA-54. Reforge docks the chosen card physically when the caster was killed by its own provoked retaliation
**Status: CLOSED S44** — the picker docks the card only when the target's attachment COUNT grew across the skill AND the tail is the item (a name-tail proxy alone is true when the target already wears a copy; `not result.cancelled` alone misses a refused equip, since the resolver discards `equip_attachment`'s return). Pinned in `spec/s44_tails_spec.lua`, fault-injected per term. Not driven live (compound).

**Severity** engine_defect (card fidelity) · **Area** skills / attachments · **Confidence** high · **Adversarially verified** S43 round-4 re-review, read in source; not reproduced live

**Code actually does:** `APSkills.use_skill` fires Reforge's `provokes_retaliation` free hit BEFORE the
resolver; a killed caster reports `{ valid = true, cancelled = true }` with nothing equipped. The
Reforge picker's success branch (`phases.lua`, the `result.valid` arm) still calls
`Bridge.move_card_from_discard_to_attachment_slot` on that path, so the chosen item's card is docked
under a dead unit while its name is still in the discard. S43 fixed the freeze on the same arm (nobody
handed off) but not this. **Fix when scoped:** gate the physical move on `not result.cancelled` (and on
the item actually being in `unit.attachments` after the skill).

### CA-55. Decree of Valcaris's refused snapshot items (including a relic) are orphaned
**Status: CLOSED S45 (R-S45-1)** — the refused kit follows the ally to its owner's HAND. Decree walks `_reequip_snapshot`'s refused list unconditionally (a failed deploy refuses the whole kit): a non-relic is inserted into `State.players[owner].hand` and then mirrored by `Bridge.move_card_to_hand`, with a `[Decree of Valcaris]` beacon when the move is refused and a deliberately different one when the item has no bound GUID (nothing can be moved, and the card is now sitting under the replacement's own card). A refused RELIC takes R-S44-6's destination (relic deck bottom + husk, `penalty = false`) — the review caught its husk spawning ON the replacement's square and blocking the replacement's Move and Charge, so `Endgame.free_husk_position_near` offsets it to the nearest free point (a ring of 8 at 2.0", then 3.0"). **No item event fires**, which is the opposite of what this row prescribed: the snapshot already stripped the kit with reason `transfer`, and a transfer-then-return nets Hammerhaft's Heritage nothing. Pinned in `spec/s45_ca55_spec.lua`; driven live twice (`phase_2ag.md` §5 #3 and #6 — the Great Shield in Red's hand logically AND in the hand zone; the refused Fang of the Damned at the physical deck bottom with `husk_5` 2.0" off the Clumsy replacement and a 1" move for it validating). **Residue, ruled and recorded:** on `Combat.lose_relic_on_defeat`'s exhausted-tray abort nothing moves, so the relic is in no engine list until a husk is freed — seed-only, because every carried relic came off a husk claim and (husks in use + live carriers) is therefore always the §3.3 pool of four.

**Severity** engine_defect · **Area** spells / attachments · **Confidence** certain · **Adversarially verified** S44 Stage D report; the S44 review round (L4-rules-1 for the relic case)

**Code actually does:** `Spells._reequip_snapshot` now returns the refused entries (S44) but Decree of Valcaris ignores the return: an item the replacement unit refuses (rank/slot) is in no unit's kit, no hand, no deck, no discard, and its card stays docked where the returned-to-hand ally's card was. A refused RELIC is the same loss S44 closed for Deadly Bargain (R-S44-6). **Fix when scoped:** decide the destination for a unit returned to HAND (Demanifest returns items to hand with reason `returned` — the same shape is the obvious ruling) and route the refused list there; a relic to the relic deck bottom.

### CA-56. The relic's physical return is dispatched before the husk spawn can abort — on an exhausted tray the physical deck has the relic and the engine list does not
**Status: CLOSED S45 (R-S45-2)** — **husk FIRST**, the first of the two options this row offered. `Combat.lose_relic_on_defeat` spawns the husk and dispatches the relic card to the physical deck **only when the spawn returned an id**; on the exhausted-tray abort nothing moves at all and one `[Combat]` beacon names the relic, says it is out of play until a husk is freed, and warns that moving the card by hand is what desyncs the decks. Everlasting Heart (`effects/legacies.lua`) is gated the same way in the same session, so this closed as a **class** rather than as one caller; the no-`Endgame` `on_husk_spawn_needed` fallback stays unconditional because an event has no return value to gate on. Pinned in `spec/s45_ca56_spec.lua`; both arms driven live (`phase_2ag.md` §5 #5 — on the exhausted tray the deck is unchanged at 10 rows and the relic card is still at the dock; after `Endgame.remove_husk`, `husk_6` at (−13, −13) and Umbral Cloak the bottom row physically and logically). The abort arm is **unreachable in honest play**: every carried relic came off a husk claim, which returns that standee to the tray, so (husks in use + live carriers) == 4 and a relic loss never finds the tray full — only a seeded relic (`State.add_test_unit` with `attachments`, which is how the spec reaches it) gets there. It is **reported, not repaired**: a holding list, or a retry on `Endgame.remove_husk`, is the candidate the day a real path arrives.

**Severity** engine_defect (desync) · **Area** combat / endgame / relics · **Confidence** certain · **Adversarially verified** measured live S44 (`phase_2af.md` §5 #5); inherited verbatim by `Combat.lose_relic_on_defeat`, now reachable from the defeat sweep, Gift of Flesh and Deadly Bargain

**Code actually does:** `Bridge.return_relic_to_deck(relic_guid)` runs, then `Endgame.spawn_husk` — which, when every husk in the tray is in use, prints "Husk spawn aborted … Defeat suppressed — relic NOT returned to deck" and returns nil WITHOUT the `State.relic_deck` push. The card is already inside the physical deck. Reached live only because the seed skipped the husk claim that frees a slot; in play the §3.3 four-husk invariant makes the tray non-empty, and `spec/endgame_spec.lua` covers the sweep's abort. **Fix when scoped:** spawn (or reserve) the husk BEFORE the physical return, or on the abort keep the physical and logical halves together (push anyway, or move the card back).

### CA-57. The physical relic deck and `State.relic_deck` disagree in composition at game start
**Status: CLOSED S45 (R-S45-3)** — and **re-diagnosed**: this row's "not investigated" is answered, and the S44 measurement it rests on was not a composition bug. 🔴 **Every relic card in the mod carries an EMPTY Nickname** — the name lives only in `getData().CardID`, resolved through `Config.map_card_id` — and `Bridge.discover_relic_display` scanned with `getName()`, so it found **ZERO** cards in every game since the feature shipped: the `#found == RELIC_DISPLAY_SIZE` gate never opened, the "the physical becomes the source of truth" branch never ran, `State.relic_display_guids` and `relic_display_slots` were always `{}`, a display claim never docked its card, and `State.relic_display` kept `Endgame.init_relic_deck`'s independent shuffle. The "four names each way" were therefore **two independent shuffles**, not a composition defect. Four bridge sites now resolve CardID-first (`_resolve_card_obj_name` / `_deck_row_name`; `getName` stays as the Deck-Importer fallback). Pinned in `spec/s45_ca57_spec.lua`; driven live (`phase_2ag.md` §5 #1, #4, #6 — at `setup_ready` the engine display == the physical display with 4/4 GUID bindings and `State.relic_deck` == the 11 physical rows in order, and a display claim docked its card, refilled the vacated index and returned the husk).

🔴 **Making the display arm live for the first time exposed four bookkeeping defects nobody could have seen before**, all found in the S45 review round and fixed in the same session. (1) `Bridge.show_relic_display_buttons` re-discovered on every render, and discovery rewrote `State.relic_display` / `State.relic_deck` from a **MID-ANIMATION** board — the claimed card still inside the footprint, the refilled one in flight — so the claimed relic was resurrected and the refilled one lost; the logical sync is now **setup-only** (`Bridge.discover_relic_display(sync_logical)`) and a render refreshes the GUID/slot bindings alone. (2) `Endgame.refill_display` **APPENDED** while the physical refill fills the **VACATED** slot (seen in this session's own drive: Martyr's Vexillum at logical index 4, physical slot 1), so the second display claim would have fired a card at an occupied slot and TTS would have stacked the two — now an indexed insert. (3) `Endgame.claim_relic`'s display arm skipped the physical attach **silently** on a nil GUID, which is exactly what the whole life of this row looked like — now a beacon. (4) The prompt context **aliased** `State.relic_display`, and the claim and the Everkeep swap mutate that list in place, so the offer moved underneath an open prompt — now a copy. Class lesson, already in `engine_contracts.md` G4: **a gate that has never opened is new code the day it does.**

**Severity** unknown (setup) · **Area** setup / relics · **Confidence** medium (one measurement) · **Adversarially verified** read live S44 on a fresh game: the box held Everlasting Heart, Helm of Wrath, Veilpiercer, Boots of Celerity that the engine list lacked; the engine listed Fang of the Damned, Vengeance and Retribution, Trapjaw Chain, Martyr's Vexillum that the box lacked (11 each)

**Code actually does:** not investigated. Verify how `Setup` builds `State.relic_deck` (from `Config`? from the physical scan?) before treating this as a defect; a relic claim resolves by NAME off the engine list, so a name the box lacks cannot be returned physically.

### CA-58. The Deck Importer's "Side Deck" sits inside the seat's deck zone and is merged into the main deck — and could become the seat's draw deck
**Status: OPENED and CLOSED S51 (user ruling 2026-10-03: fix in-session; `docs/progress/phase_2am.md`).** **Severity** rules_divergence · **Area** cards-decks · **Confidence** certain · **Adversarially verified** yes (review round re-ran the probes).

**Code did:** the importer drops a sideboard Deck named `Side Deck` at the seat's sideboard spot — Red (17, 0.77, −17) (`mod_extracts/new_importer_script.lua:90`), Blue (−17, 0.77, 17) (`deck_spawner_script.lua:93`), mirrored through the origin, NOT ±17 with independent signs — which is |z| = 17, inside `Setup.populate_decks_from_table`'s `zone_of` (|z| > 5). The scan merged every Deck and loose Card in the half, so the sideboard's cards joined the logical main deck, and if `getAllObjects()` listed it first it became `Bridge._deck_guids[pk]`. Separately `Bridge._try_zone_scan` (the draw-deck fallback once the cached GUID stops resolving) accepted it too: distance 4 from DECK_HOME < DECK_HOME_RADIUS 8, |z| < DECK_SCAN_Z_LIMIT 18, x outside the decoy bands {20, 23} — the review's probe drew `Bridge.draw_card` off the Side Deck with a lone main card at home. And a 1-card sideboard is never renamed (the importer's `renameDeck` only names a Deck), so it stayed a loose Card the name skip could not see — 31 logical vs 30 physical, which made the CA-37 opening shuffle refuse.

**Code does:** `populate_decks_from_table` skips a Deck named exactly `Side Deck` and any loose Card within `SIDEBOARD_RADIUS` 1.5 of the seat's own sideboard spot, counts both into one amber line per seat (`[Setup] player1's "Side Deck" (5 cards) is not part of the main deck …`), and — when a seat has NO other Deck — falls back to the Side Deck as primary with its own amber line rather than leaving the seat empty. `Bridge._try_zone_scan` skips a Deck named `Side Deck` for Deck candidates (Card scans unaffected). Specs: `s51_ca58_side_deck_excluded_spec` (both seats, listing order, 1-card sideboard, 0.5-off, Side-Deck-only fallback, negative cases), `s51_ca58_zone_scan_spec` (both seats, stale main GUID, `draw_card` off the lone main card). **Not driven live** — the importer needs carde.io + a reload trampoline; stated limitation. **Known edges:** the allegiance/nemesis importer layout puts the sideboard at (32.5, 1.01, ±16.5) — not covered (those modes are not engine-supported); a drawable loose Card dropped on the first standee tray slot (16.5, 1.1, −17), 0.5 from Red's spot, is now excluded and reported, not silently merged.

### CA-59. Line of effect and line of sight to a UNIT were traced centre-to-centre, where §8 says "to any point on the target's base"
**Status: OPENED and CLOSED S64 (owner choice 2026-10-11: fix in-session; `docs/progress/phase_2az.md`, contract G32).** **Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** yes (review lens + mutation verifier).

**Rule / spec says:** game_rules.md §8: LoS and LoE are traced "from the center of the originating unit's base to ANY point on the target's base"; melee needs LoE, ranged and the charge declaration need LoS.

**Code did:** `Movement.has_loe(a.position, b.position)` / `has_los(...)` traced ONE segment between the two centres (`Combat.validate_attack_geometry` for melee and ranged, `Movement.validate_charge` at declaration, and `Engagement.update` until CA-23 closed). Two 1" bases at (−0.6, −0.8) and (0.6, 0.55) around a tall region's corner at the origin are 0.81" rim-to-rim while the centre line passes 0.125" inside the block: the melee attack was refused "no line of effect", a shot and a charge "no line of sight", and (CA-23) the pair was not even engaged. Found while measuring CA-23's blast radius.

**Code does:** `Movement.has_loe_to_base` / `has_los_to_base` (the centre line first, else 32 rim samples of the target base, `via` = the point that cleared); the four unit-target sites read them (melee LoE, ranged LoS with the Pinpoint opts, the charge declaration, the engaged-aura arm of Dire / Draining Presence); LoS / LoE to a POINT (move / shift destinations) and `Terrain.check_obscuring` stay the centre line — Tier Z and a skill text respectively *(S80: the move's line is judged per segment of its witness path, G46; the shift is unchanged)*.

**Files:** lua/movement.lua, lua/combat.lua, lua/effects/templates.lua

**Tracked where:** contract G32; register S-22.

### CA-43. has_skill reports a level for a skill with ZERO engine code — no API, flag or chat line distinguishes an implemented skill from an inert one
**Severity** incomplete_but_harmless · **Area** cards-effects · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S56 (contract G24; status line added S58 after checking the row against `registry.lua`).**
The engine CAN now be asked: `EffectRegistry.is_skill_implemented(name)` is the code-truth predicate (a
DEFINITIONS table or `BUILTIN_SKILLS` names it), `EffectRegistry.UNIMPLEMENTED_SKILLS` is the declaration,
and `spec/s56_ca38_equip_gate_spec.lua` fences the two disjoint over every printed card skill;
`EffectRegistry.attachment_implementation(card)` is the per-card legality primitive the play doors use. What
stays as G24 records it: a UNIT's own printed dead skills still register inert, so `has_skill(unit, "Necrophage")`
still answers 1 — "has_skill never lies" is an attachment guarantee; a bot asks `is_skill_implemented`.

**Rule / spec says:** stage2_spec.md:611 exit criterion "Zero cards with absent or no-op engine code"; docs/architecture/deferred_interactions.md D-3 files 17 pack skills as "data-only … fenced by a spec"; RP-11 files three base-set skills with zero engine code. Stage 3's opening scope (§6) assumes a bot can enumerate a unit's capabilities from the engine.

**Code actually does:** lua/effects/registry.lua:16 EffectRegistry.register builds and stores an effect entry for ANY skill_name unconditionally, then calls StatMods.register_effect / Templates.register_effect, both of which return early when there is no definition (stat_mods.lua:167, templates.lua:1839). lua/effects/registry.lua:231 EffectRegistry.has_skill then returns eff.level for that entry. So has_skill(barrow_defiler, "Necrophage") returns 3 and has_skill(liastrum_accumulator, "Catalyst") returns 2 — positive answers for skills that do nothing. lua/cards.lua:7577 SKILL_DB entries carry exactly two fields, ap_cost and levels (measured across all 130): there is no implemented flag. APSkills.get_available_skills (lua/effects/skills.lua:2491) iterates APSkills.DEFINITIONS only, so an inert skill is silently absent from the menu rather than reported. The spell layer has the opposite: Spells.can_play_spell (lua/effects/spells.lua:2988) returns {valid=false, reason="not implemented in the engine yet"}, which IS queryable. The asymmetry is total and undocumented.

**Files:** lua/effects/registry.lua, lua/effects/skills.lua, lua/cards.lua, lua/effects/spells.lua

**Tracked where:** UNTRACKED as a class. RP-11 and D-3 record WHICH content is dead; nothing records that the engine cannot be asked. D-3's "fenced by a spec" refers to spec/s34_unimplemented_gate_spec.lua, which fences spells only.

**Stage 3 impact:** The bot's ACTION SPACE is safe — I checked. Inert skills produce no action: the skill menu is built from `get_available_skills` (APSkills.DEFINITIONS only), spells are refused by `can_play_spell`'s unimplemented gate (*historical — S78: the gate has zero members; every spell is built*), and a dead passive generates no button. A B-11 enumerator built on those doors will not offer an illegal move. That is why this is not blocks_stage3.

The bite is in the bot's WORLD MODEL, and it is concrete:

*(Historical — S76: Overrun BUILT; S77: Sentinel BUILT, G43.)* 1. PATHING/POSITIONING MIS-PREDICTION. A heuristic bot that reads `has_skill(enemy_uid, "Sentinel")` = 1 to mark a corridor as dangerous will route around a threat that the engine never enforces — it gives up tempo for nothing, every game, unfalsifiably. The mirror case is worse: `has_skill(own_uid, "Overrun")` = 1 makes the bot plan a move-through that `Movement.validate_move` then refuses, so it burns its chosen action on a refusal it had no way to foresee.

*(Historical — S77: Catalyst BUILT, G43.)* 2. ECHO BUDGETING GOES NEGATIVE-CONFIDENCE. `has_skill(liastrum_accumulator, "Catalyst")` returns 2, whose printed text is "reduce the cost of that spell by 2" for casts within 6". A bot planning a 5-echo channel on 3 echo will believe it is affordable; `Spells` charges full cost and refuses at commit. The bot has no signal telling it the discount is fictional.

3. A DECISION THAT NEVER ARRIVES. `has_skill(barrow_defiler, "Necrophage")` returns 1. Its text is "Whenever this unit activates, you may banish a unit from any discard pile." A bot loop written to expect an activation-start `pending_decision` for that unit will observe none, forever. It polls, so it will not hang — but any planner that scored the activation on the expectation of gaining a banished unit's abilities scored it wrong.

4. RL FEATURE POISONING. If Stage 3 goes learned rather than scripted, ~20 of the capability features (17 pack + 3 base-set) are causally inert. They are not merely useless: they correlate with the units that carry them, so the model will attribute those units' real stat-line performance to a dead flag and generalise it to any unit granted the same skill by an attachment or legacy.

WHY NOT WORSE. Nothing corrupts. The engine refuses illegal plays uniformly, so a mis-predicting bot loses tempo, not state integrity. And a Stage-3 author who reads the register does learn WHICH content is dead (D-2, D-3, RP-11) — just not from the engine at runtime. The honest deliverable here is a register row, not code: one RP-12 line saying "capability queries answer from printed data, not from implementation; `has_skill` cannot be asked whether a skill does anything, and `can_use_skill`'s 'unknown AP skill' refusal covers 112 of 130 skills including implemented passives." A one-field `SKILL_DB[x].implemented` would close it in code, but that is a Stage-3 build item, not a Stage-2 exit blocker.


---

## Tier E — movement and terrain divergences
### CA-1. No battlefield-bounds check on move, shift or charge — §9.1's "outside the battlefield is a tall obstacle" is unenforced
**Severity** blocks_stage3 · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** game_rules.md §9.1: "Anything outside the battlefield is a tall obstacle." §3.1: the battlefield is 30"x30" (Config.BATTLEFIELD_BOUNDS = min/max +/-15, config.lua:134).

**Code actually does:** Movement.validate_move (lua/movement.lua:517), validate_shift (:799) and the charge path (Movement.validate_charge :680 plus Phases._action_charge_execute, phases.lua:1763) never read Config.BATTLEFIELD_BOUNDS. Grep for BATTLEFIELD_BOUNDS/min_x across phases.lua, ui.lua and main.lua returns exactly one hit: phases.lua:5972-6004, the S35 free-position spell slot, which DOES bounds-check with a PLACEMENT_AUTOCORRECT_TOLERANCE envelope. Movement.clamp_to_bounds exists (movement.lua:923) but its only callers are the three forced-move functions. Same hole on the round-2+ deploy path: Bridge._validate_reinforcement_rim (bridge.lua:4904, called at :5555) returns valid on rim distance alone (since S58 that file-local delegates to `Movement.validate_reinforcement`, which has no bounds clause either — the hole is unchanged, the function to fix moved) — the bounds clause lives only in _full_base_in_zone (bridge.lua:5164-5172), which the reinforcement branch never reaches.

**Files:** lua/movement.lua, lua/phases.lua, lua/bridge.lua

**Tracked where:** UNTRACKED for the action-phase paths. deferred_interactions.md B-17 records the neighbouring case only ("Neither mind_harvest nor dimension_breach bounds-checks a scripted position ... the walk's bounds clause protects the seat path only") — it does not extend to move/shift/charge or to reinforcement deployment.

**Status: CLOSED S61 (2026-10-11, `docs/progress/phase_2aw.md`, contract G29).** `Movement.base_in_bounds(pos,
radius)` (the base fully inside the bounds; NaN reads outside) is a clause of `validate_move` (everyone, flyers
included), `validate_shift`, `validate_charge_destination` (clause 0), `validate_reinforcement` (before the anchor
scan), Trample Through's two layers and — found by the review round — `Spells._answer_the_call_point_ok`, the
reinforcement-by-spell door this row's "Files" line missed. The three action doors and the round-2+ UI
place-confirm pull an overhang ≤ 0.5" back onto the board (`Movement.clamp_base_to_bounds`, the deploy door's
envelope — owner's choice) and leave a deeper one for the predicate; the charge door re-measures melee reach and
2×SPD on the final point (a wider charger pulled in beside a narrower target used to end out of reach with 2 AP
gone). Live, same positions on the S60 and S61 builds: a Thundersteps (1.181") move to x = 14.5 accepted on S60
with the base 0.68" off the mat, refused on S61; the same unit's drop at 14.1 accepted on S60, pulled to 13.82 on
S61; a Crossbowman's charge landing at x = 15.0 completed on S60 (hit for 3), refused on S61; a round-2 Sigrith
reinforcement at z = 15.2 beside an edge anchor deployed on S60 (0.95" off), refused on S61 with *"Place failed:
standee base not fully on the battlefield"*. The line numbers above are pre-S5x. *(S62: forced moves stop at
the edge and a Place is refused there — CA-17, G30; the other scripted spell deploy points read the base — B-17
closed.)*

### CA-2. Movement.validate_shift answers "valid" for a destination sitting on top of another model
**Severity** blocks_stage3 · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Rule / spec says:** game_rules.md §6.5: a shift "CAN squeeze through spaces narrower than its base, as long as it ENDS in a valid position" — a position occupied by another model is not valid (§6.2/§9.1: all units and husks are obstacles).

**Code actually does:** Movement.validate_shift (lua/movement.lua:799-836) checks: null speed, chord <= SPD, Movement.has_shift_los, and Terrain.circle_overlaps_region at the destination. has_shift_los (:486-498) DELIBERATELY skips every "los"-classified (unit/husk) hit, and there is no swept-base or endpoint model test of any kind. So validate_shift returns {valid=true} for a destination exactly on an enemy's centre. The only thing that stops it in play is Bridge.clamp_to_no_overlap at phases.lua:2016 — a UI-layer, tolerance-based nudge that rejects only overlaps deeper than 0.5". Movement.validate_move does NOT have this hole: has_clear_charge_path clamps its projection parameter to [0,1] (movement.lua:607-612), so the destination endpoint is inside the swept test.

**Files:** lua/movement.lua, lua/phases.lua

**Tracked where:** PARTIALLY — deferred_interactions.md S-8 records "Normal shifts can cross enemy models — has_shift_los ignores unit hits engine-wide", which is about the LINE. The DESTINATION being a model, and the resulting asymmetry between validate_move and validate_shift as bot-facing predicates, is not recorded anywhere.

**Status: CLOSED S61 (2026-10-11, `docs/progress/phase_2aw.md`, contract G29).** `validate_shift` ends with
`Movement.position_blocked_by_model(dest, radius, { [uid] = true })` → *"destination overlaps <id>"*; the line
stays unit-blind (S-8, §6.5's squeeze). The review round found the twin this row did not name: Trample Through's
filter and resolver transcribe `validate_shift` (register row S-9) and had no endpoint clause either — the ally was
parked on top of a surviving trampled unit; both layers now mirror it (*"Trample Through: the ally cannot finish
on another model"*), husks included. Live: `validate_shift(Crossbowman, Thundersteps.position)` read `valid=true`
on S60 and *"destination overlaps deployed_thundersteps_1"* on S61 — a predicate read, because the drag door
already refused deep stacks through `Bridge.clamp_to_no_overlap` on both builds (the bot-facing half this row
named is what changed).

### CA-14. Units and husks never block line of sight in the live game — the tagged-ray layer is dead, not merely unspecced
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S65 (2026-10-11, `docs/progress/phase_2ba.md`, contract G33).** The model layer is GEOMETRIC
now: `Movement.has_los` reads every unit and husk base disc from `State.units` / `State.husks` (the way the
charge path, the overlap test and forced movement already did) — a disc the line passes through blocks, a disc
holding either endpoint never does; the `Physics.cast` tag-ray layer (`_classify_hit` / `_cast_ray`) is DELETED
rather than fed tags. Pinpoint sees through units only (owner ruling; husks still block). The charge
declaration is model-aware AND carries Pinpoint, so the oracle and the executor agree for a screen (point 3
below); points 1, 2 and 4 are closed. Live: a non-Pinpoint shot through a friendly screen offered on S64
(the Target label painted) and refused on S65 (*"no line of sight"*, no label); Polinore's Pinpoint shot past a
unit still offered, past a husk refused. Register C-2 closed by deletion; D-20 recorded (range auras ignore LoE).

**Rule / spec says:** game_rules.md §8: LoS is "Blocked by: other units, husks, tall obstacles". §9.1: "All units and husks are obstacles (... units block LoS but not LoE; husks block LoS but not LoE)". SKILL_DB["Pinpoint"] (cards.lua:8172): "This unit can trace line of sight through other units."

**Code actually does:** Movement._classify_hit (lua/movement.lua:331-353) is the ONLY place a Physics.cast hit becomes a blocker, and every branch gates on a TTS tag: hasTag("tall_obstacle") -> loe, hasTag("short_obstacle") -> shift, hasTag("Unit") or hasTag("Husk") -> los; anything else returns nil. No engine code adds tags (grep addTag/setTags across lua/ returns zero writers). In Mods/Workshop/3408533548.json and Saves/TS_Save_1.json the only static object Tags anywhere are "CasterSocietyCard", and the only runtime addTag calls in either file are 4x "Blue Terrain" and 4x "Red Terrain" (read by placement.lua:1326-1328 for tray ownership). So _classify_hit returns nil for every hit in production and Movement.has_los's model layer contributes nothing; only the geometric _append_terrain_blocker (movement.lua:453) blocks. Consequence chain: Combat.validate_ranged_attack (combat.lua:161) treats LoS as LoE-plus-Obscuring; Pinpoint's `opts.ignore_units` (movement.lua:449, combat.lua:158-159) can never change an outcome; Movement.validate_charge's LoS gate (movement.lua:712) is likewise model-blind.

**Files:** lua/movement.lua, lua/combat.lua, Mods/Workshop/3408533548.json, Saves/TS_Save_1.json

**Tracked where:** PARTIALLY — deferred_interactions.md C-2 records only that "Physics.cast returns {} in the mock, so the physical tagged-object ray layer is unspecced", i.e. a TEST gap. Nothing records that the layer is inert in PRODUCTION. verification_unit_skills.md:108 downgraded Pinpoint for having no regression cover but explicitly preserved "the S6 Live ✓ stands as a point-in-time walk" — that walk cannot have distinguished Pinpoint from its absence.

**Stage 3 impact:** The engine stays self-consistent, so a bot will not desync or crash — it will confidently play a DIFFERENT game from the rulebook, in four measurable ways:

1. SCREENING IS INVISIBLE TO THE EVALUATOR. A bot enumerating ranged attacks gets `valid = true` from `Combat.validate_ranged_attack` for every enemy inside RNG with no tall-terrain region on the chord — including an enemy standing directly behind three of its own models, which §8 makes an illegal shot. Two concrete wrong behaviours follow: the bot will never body-block to protect its own relic carrier or artillerist (the move scores zero defensive value, because the engine reports the shot legal either way), and it will never reposition to break an opponent's screen (there is nothing to break). Against a human playing by the printed rules this is not a mild misvaluation — it inverts the entire positioning layer of the game.

2. PINPOINT IS VALUED AT ZERO, CORRECTLY BY THE ENGINE AND WRONGLY BY THE RULES. If the bot learns or scores unit values by querying the engine, the five roster units carrying Pinpoint (Conclave Artillerist, Arcane Sentinel, Soulwhisperer, Farsight Ambusher, Sek'Takar — 7 card entries at cards.lua:120/1513/2814/5234/5673/5882/6884) price identically to the same unit without the skill, because `ignore_units` cannot flip a single outcome anywhere on the board. Draft/deploy and target-priority heuristics inherit that error silently.

3. A CONCRETE LEGALITY-ORACLE HAZARD ON CHARGE — this one can actually wedge a planner. `Movement.validate_charge` returns `{valid = true}` for a target with no LoS (its :712 gate is model-blind), but the charge EXECUTION path then runs `Movement.has_clear_charge_path` (:591-655), which DOES block on the intervening model geometrically. So the engine answers "legal" to the per-target validator and refuses the action afterwards. A bot that treats `validate_charge` as its legality oracle will emit charges that fail at execution and will read that as nondeterminism. The engine already knows this — `Movement.can_charge_any` (:746) documents that feasibility needs BOTH calls ("Gating on validate_charge alone would soft-lock the player") — but the per-target validator every action-enumerator will reach for does not. Stage 3 must call both, or the divergence must be closed.

4. EVERY POSITIONING HEURISTIC IS BUILT ON SAND. The moment anyone tags standees/husks `Unit`/`Husk` (a two-line setup task that phase_2b.md:71 has had open since Phase 2B), unit LoS blocking switches on globally and silently: ranged legality, charge declaration and Pinpoint all change behaviour at once, and every learned or hand-tuned positioning weight in the bot flips sign. This should be decided and closed BEFORE Stage 3 heuristics are written, not after.

### CA-16. §6.2's no-squeeze rule is enforced against models and silently not enforced against terrain
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S60 (2026-10-10, `docs/progress/phase_2av.md`, contract G28).**
`Terrain.band_blocked_by_region(a, b, radius, kinds)` — a capsule of the mover's base along the segment
(intersection OR closest edge approach ≤ radius; origin-centre-inside skipped as before; an origin BASE
already clipping a region is judged by the centre line only so it can leave) — replaces the centre-line
test inside `Movement.has_clear_charge_path`, so move, charge, Frenzied's "if able" and Rush of
Salvation's run all inherit it; flyers skip it; shift keeps the line by §6.5. A region blocker is now
named by its card. Points (1)–(3) and (5) of the Stage 3 impact are closed; (4) — the chord billed for a
route no base can take — is Tier Z pathing, still open *(CLOSED S80, CA-15 / G46: the path's length is billed
and every segment is swept)*. Live: the Astarian corridor measures 2.50" and no
pool standee is wider (radii 0.591" / 0.886"), so the driven case was a 0.591" base skirting the west
block at 0.546" — accepted on the S59 build (the unit ended past the block, its base having swept through
it), **refused on S60** (*"Invalid move: path blocked by Astarian Pathways"*, unmoved, 2 AP).

**Rule / spec says:** game_rules.md §6.2: "Cannot squeeze through gaps narrower than its base." (Contrast §6.5, which grants exactly that permission to SHIFT only: "CAN squeeze through spaces narrower than its base, as long as it ends in a valid position.")

**Code actually does:** Two different geometries inside one function. Movement.has_clear_charge_path's `_check_obstacle` (lua/movement.lua:603-623) rim-sweeps models and husks: an obstacle blocks when its centre is within `charger_radius + radius` of the segment, so a 1.5"-wide mover genuinely cannot thread a 0.5" model gap. But the terrain arm of the same function (:663-668) calls Terrain.segment_blocked_by_region, which resolves to Geometry.segment_intersects_footprint(a, b, rfp) (lua/terrain.lua:446) — a ZERO-WIDTH line test. Two tall region polygons 0.5" apart are not crossed by a centre line threading between them, so the move validates. The only base-sized terrain test in validate_move is the DESTINATION overlap check (movement.lua:561-569, Terrain.circle_overlaps_region), which never looks at the interior of the path. This is also the one place the chord bound genuinely under-charges: the engine bills a straight-line cost for a route no base could take.

**Files:** lua/movement.lua, lua/terrain.lua

**Tracked where:** UNTRACKED. Not in deferred_interactions.md; not named in phase_2b.md's "Full waypoint pathing deferred" note, which is about waypoints rather than swept width.

**Stage 3 impact:** A Stage 3 bot enumerates destinations and asks Movement.validate_move for legality, so this is not a rare edge case for it — a shortest-path optimizer is DRAWN to exactly the illegal moves, because threading a gap is always the distance-minimizing route. Concretely: (1) Illegal moves returned as valid. Any destination reachable only by passing between two tall regions validates. Every terrain card in the game has authored sub-base inter-region gaps (0.001-0.29 of tile width), so on any board with terrain the bot will walk its 1.5"-base models through walls that a human opponent will physically refuse; the engine confirms the move, so there is no error for either side to catch. (2) A false board model. Because models ARE solid and terrain is NOT, any reachability or threat map the bot derives from validate_move encodes terrain as permeable. Chokepoints, screening and cover — the entire tactical function of §9.1 terrain — evaluate as worthless for the terrain half. A bot told to "hold the choke" finds the choke is not a choke, and a bot defending behind a wall is flankable through it. (3) A wrong compulsory-action answer, not just a wrong evaluation. Movement.can_charge_any (movement.lua:776) is Frenzied's "if able" test and calls has_clear_charge_path. It returns TRUE for a target reachable only by threading a terrain gap, so the engine will compel the Frenzied unit into a charge that a correct engine would rule unavailable — the bot is forced into an illegal action by the rules layer itself. (4) Unachievable AP plans. The chord is billed for a route no base can take, so a bot that plans a 2-AP double move through a gap has budgeted for a path whose real detour exceeds 2xSPD; the plan cannot be executed on the physical table. (5) Charge endpoints clipping terrain, because the charge path never calls circle_overlaps_region — the bot will park bases inside tall regions that validate_move would reject for the identical point, giving the bot two contradictory legality answers for the same square depending on which action it queried with.

### CA-17. Forced movement ignores obstacles entirely — §14.5's "stops on contact" is unimplemented
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S62 (2026-10-11, `docs/progress/phase_2ax.md`, contract G30).** `Movement.forced_move_stop`
is the one stop computation (the edge per axis, every unit and husk by ray-vs-circle, every tall / short
region by `Terrain.first_region_contact`; the nearest wins; a model already overlapped at the origin is free
to leave, a clipped region may not be clipped deeper); `force_push` / `force_pull` slide to it and say so in
chat; `teleport_unit` is a Place refused without room (`Movement.place_point_ok`: bounds, models, regions) —
the Teleport DOOR judges it before the skill's free hits are resolved; a Swap (Amblis Transposition AND Swap
Spellbound, which the row and the plan both missed) needs room both ways (`Movement.swap_fit_ok`);
`clamp_to_bounds` is gone. The knockback / pull panel is unchanged by owner's choice: the picked number is
"up to" and the engine clips. **Corrections to the row:** "Files" missed `terrain.lua`, `spells.lua`,
`spells_swift.lua` and `skills.lua`; §14.5's "owner places it at the nearest valid point" is implemented as a
refusal + re-pick (owner's choice), except Back for More (B-17), which clamps the centre into `[min + r,
max − r]`. Live: a Knockback 4 push carried Sigrith dead onto a husk on the S61 build and stopped base-to-base
with it on S62 (*"pushed 2.5" of 4" — stopped by husk_2"*); a push toward the east edge left the Thundersteps
base 1.18" off the mat on S61 and stopped it at 13.818 on S62 (*"pushed 1.5" of 4" — stopped by the
battlefield edge"*).

**Rule / spec says:** game_rules.md §14.5: "Effects that force a unit to move: ... Still respect obstacles." and "Push/Pull: Traced along a straight line through both units' centers. If the pushed/pulled unit contacts any obstacle -> movement stops immediately." "Place/Swap: ... If no room for the base -> owner places it at the nearest valid point."

**Code actually does:** Movement.force_push (lua/movement.lua:949-997) normalises a direction, scales by the full requested distance, calls Movement.clamp_to_bounds and writes the position. Movement.force_pull (:1008-1058) caps only at the target point plus an optional standoff, then the same clamp. Movement.teleport_unit (:1065) documents itself "No obstacle checks." None of the three consults State.units, State.husks, Terrain.segment_blocked_by_region, Terrain.circle_overlaps_region or Bridge.clamp_to_no_overlap. The live door is the Knockback/Pull panel (lua/ui.lua:6398 `_on_knockback_slot_click` -> UI_Decision.resolve(distance)), whose handlers call force_push/force_pull directly with the chosen inches, so a push of 5" travels 5" through models, husks and tall obstacles and may end with bases fully overlapped.

**Files:** lua/movement.lua, lua/ui.lua

**Tracked where:** UNTRACKED for the obstacle question. deferred_interactions.md D-5 covers these same three functions but only for the sync-vs-async continuations conversion ("~8 sync call sites are deliberately not bundled"); it says nothing about obstacles. D-13 covers spell deploy-point overlap, a different path.

### CA-18. Terrain.is_on_terrain measures a 0.4" base against standees measured live at ~1.15"
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S59 (2026-10-10, `docs/progress/phase_2au.md`, contract G27).** `Movement.base_radius_of
(entity, headless_default)` is THE base-radius read (explicit override → the standee through
`Bridge.get_base_radius` → 0.75" headless); `Terrain.is_on_terrain` and `can_deploy_on_concealing` measure
it, and every inline `(Bridge and … ) or 0.75` read outside `bridge.lua` was collapsed onto it (owner's
choice), fenced by a source scan over the whole build order. `State.add_test_unit` keeps `base_radius`.
Corrections to the row: live standees this session read **1.531"** (all three pool models claimed), not
1.15"; the consumer list omitted Nature's Wrath (`spells.lua`) and the Ambush door's live caller is
`Bridge.ambush_deploy_ok`, which already measured the standee (`can_deploy_on_concealing` has no production
caller). Live: the same 1.5" move onto a Noxious Fleshgardens edge (centre 1.36" outside the footprint) —
no tick on the S58 build, **3 Hazardous damage (8 → 5) on S59**.

**Rule / spec says:** game_rules.md §9.2: "A unit is 'on' terrain if ANY part of its base is inside the flat area of a terrain piece." docs/dev/driving_the_game.md:563 records the measured truth: "The standee base radius is ~1.15", not 0.75" ... measured live" (two units refused at 2.24" apart, combined radii ~2.29").

**Code actually does:** Terrain.is_on_terrain (lua/terrain.lua:325-343) does `local radius = unit.base_radius or 0.4` and hands that to Geometry.circle_overlaps_footprint. `unit.base_radius` has ZERO production writers: grep for `base_radius =` across lua/ finds only bridge.lua:3739 and bridge.lua:3795, both inside Bridge._reinforcement_anchors.list entries (an overlay list, not State.units). State.add_test_unit (lua/state.lua:1669-1689) does not copy the key either, so even spec/terrain_spec.lua:214's `base_radius = 0.4` is silently discarded and the `or 0.4` default is what both production and the specs exercise. Every terrain predicate flows through this one function: Terrain.get_terrain_at, get_terrain_with_skill, Boosting's on_compute_stat handler (:615), both Hazardous handlers (:705 and :730), and Obscuring's origin exemption (:795). Terrain.can_deploy_on_concealing (:910) repeats the same `or 0.4`. Effective under-detection is ~0.75" of rim, roughly two thirds of the real base.

**Files:** lua/terrain.lua, lua/state.lua, lua/bridge.lua

**Tracked where:** UNTRACKED. Not in deferred_interactions.md; the ~1.15" measurement in driving_the_game.md:563 was recorded as a placement trap for a driver and never cross-checked against terrain.lua's constant.

### CA-19. Flying is not applied to charges, and inside a move it also waives the destination check
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S60 (2026-10-10, `docs/progress/phase_2av.md`, contract G28).** `Movement.is_flying` is
the movement layer's one read; a flyer skips the swept path in `validate_move` and
`validate_charge_destination` (`has_clear_charge_path(…, { fly = true })`) and `can_charge_any`
inherits it; the destination-vs-region check applies to everyone and a flyer may not END on a model or
husk either (`Movement.position_blocked_by_model`, on moves and on charge landings — the latter added in
the S60 fix round after all three review lenses found a flyer could land dead on a bystander).
**Correction to the row:** "cannot end charge behind the target" was NOT moot and NOT flyer-only — the
sweep excluded the target for every charger, so a walker's straight line could cross its own target's
base too; one rule now for all chargers (owner's choice), with `Config.PLACEMENT_AUTOCORRECT_TOLERANCE`
of slack so a base-touching side landing still passes. LoS at declaration was never waived for flyers
and is not now. Live, a seeded-Flying Revenant (0.886") charging over a 0.591" Raider onto an Ambusher:
refused on the S59 build (*"blocked by …"*, unmoved, 2 AP), **completed on S60** (landing beside the
target, 2 AP spent, hit for 4); the same flyer class moving onto the Astarian east block: accepted on
S59 (base 0.28" inside the block), **refused on S60** (*"Invalid move: destination overlaps obstacle
Astarian Pathways"*).

**Rule / spec says:** game_rules.md §15: "Flying: Can move over obstacles and other models. Still needs LoS for charges. Cannot end charge behind the target by flying over them. CAN fly over other enemies during a charge." SKILL_DB["Flying"] (cards.lua:7944): "While moving, this unit can pass over any obstacle." Passing over is not ending on.

**Code actually does:** `is_flying` is computed in exactly one place, Movement.validate_move (lua/movement.lua:537). Phases._action_charge_execute calls Movement.has_clear_charge_path (phases.lua:1786) with no flying exemption, and Movement.can_charge_any — the Frenzied "if able" feasibility test — does the same (movement.lua:776), so a Flying charger is blocked by intervening models exactly as a walker is, contradicting the FAQ line. Conversely, in validate_move the `if not is_flying then` block (movement.lua:550-570) encloses BOTH the swept model/husk/terrain path check AND the Terrain.circle_overlaps_region destination-overlap check, so a flyer may legally END its move with its base inside a tall obstacle. "Cannot end charge behind the target by flying over them" has no implementation anywhere (moot while Flying does not reach the charge path at all).

**Files:** lua/movement.lua, lua/phases.lua

**Tracked where:** UNTRACKED. verification_unit_skills.md:89 records Flying as "wired — Live ✓ S6" against movement.lua/terrain.lua/registry.lua; that walk covered the move and Hazardous-immunity paths, not the charge path or the end-position question.

### CA-20. A charge has no destination terrain-overlap check, unlike move and shift
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S59 (2026-10-10, `docs/progress/phase_2au.md`, contract G27).**
`Movement.validate_charge_destination(unit_id, target_id, dest)` is ONE predicate for the landing point —
the straight-line sweep (the executor's old inline test, reason text byte-identical) plus `validate_move`'s
base-vs-region clause. `Phases._action_charge_execute` runs the overlap NUDGE first and the predicate on the
nudged point (the review found the raw-drop order could still push a base into a rock by the 0.5"
tolerance); `can_charge_any` calls the predicate, so Frenzied's "if able" agrees with the door. Flying is
deliberately not exempted (CA-19's fix is on the move side — see G27). Live: the same charge landing with the
rim 0.9" inside an Astarian Pathways tall region — completed on the S58 build (base inside the region, 2 AP,
the target hit), **refused on S59** ("Invalid charge: destination overlaps obstacle Astarian Pathways",
charger at its origin, 2/2 AP, menu re-raised).

**Rule / spec says:** game_rules.md §6.2/§9.1: a unit cannot occupy an obstacle; §6.4's charge ends with the charger placed on the table like any other move. The engine's own convention, stated twice in comments, is that a base at the destination must not clip a tall/short region even when the centre sits outside it.

**Code actually does:** Movement.validate_move applies Terrain.circle_overlaps_region(destination, mover_radius, KIND_TALL_OR_SHORT) at lua/movement.lua:561-569, and Movement.validate_shift applies the identical check at :824-833. Phases._action_charge_execute (lua/phases.lua:1763-1834) applies neither: after Movement.validate_charge it runs only Movement.has_clear_charge_path (a segment test, which by construction cannot see a rim that clips a region the centre line misses) and Bridge.clamp_to_no_overlap (units and husks only, bridge.lua:5456). So a charge can legally end with the charger's base inside a rock.

**Files:** lua/phases.lua, lua/movement.lua

**Tracked where:** UNTRACKED.

### CA-22. Terrain effects are endpoint-only, so a move or shift that passes over Hazardous terrain and lands beyond it takes nothing
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** likely · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S63 (2026-10-11, `docs/progress/phase_2ay.md`, contract G31, ruling R-S63-1).** The MOVE half
is implemented: `Terrain.base_path_enters_terrain` judges the swept BASE along the chord (per footprint polygon;
the origin base already on the piece is not entering it), every production `on_move_resolved` carries `origin` +
`traversal`, and the Hazardous handler ticks a crossing once per (piece, unit) per activation with a chat line.
The SHIFT half is closed BY RULING, not implemented: the owner reads a shift as a hop (R-S63-1), so §6.5's
line sentence is deliberately not applied to Hazardous — Trample Through ("performs a shift") included. Forced
slides tick what they cross; a teleport / swap ticks where it lands. Found on the way and fixed: the two swaps
and Rush of Salvation fired no event at all (register S-19 / S-20). The "Code actually does" line numbers below
are the pre-S63 ones.

**Rule / spec says:** SKILL_DB["Hazardous"] (cards.lua:7972): "non-flying units ENTERING or starting their activation on this terrain suffer 3 damage." game_rules.md §6.5: "Terrain effects apply ONLY if the traced shift line crosses through the terrain" — the converse implication being that they DO apply when it crosses.

**Code actually does:** Both Hazardous handlers key on presence at a single point in time: Terrain._register_hazardous's on_activation_start handler tests Terrain.is_on_terrain(unit_id, entry) (lua/terrain.lua:705) and its on_move_resolved handler tests the same predicate against the unit's already-updated position (:730). Nothing in the engine tests the move's or shift's segment against a Hazardous piece — Movement.has_shift_los and Terrain.segment_blocked_by_region are used only for OBSTRUCTION (KIND_TALL / KIND_TALL_OR_SHORT), and Hazardous pieces need not carry an obstacle region at all. So a straight run across a Hazardous piece that ends on clear ground is free.

**Files:** lua/terrain.lua, lua/movement.lua

**Tracked where:** UNTRACKED. deferred_interactions.md R-15 covers Hazardous only for the sync/async Persist-Protection question, not for when the tick should fire.

### CA-23. Engagement additionally requires line of effect, which §14.6 does not
**Severity** rules_divergence · **Area** movement-terrain · **Confidence** likely · **Adversarially verified** no (per-area cap; carried unverified)

**Status: CLOSED S64 (2026-10-11, `docs/progress/phase_2az.md`, contract G32).** The owner chose the PRINTED
rule: `Engagement.update` records a pair on the rim distance alone; line of effect is a melee-attack requirement
and bites at the free hit (`get_retaliators` → `validate_melee_attack`). Measured before ruling: the clause bit
across a tall pillar thinner than 1" (Noxious Fleshgardens' smallest tall region is ~0.5" × 0.75") and — far
more often — around every tall corner, because the engine traced LoE centre-to-centre where §8 says "to any
point on the target's base" (CA-59, found and closed the same session). Every reader of the engaged set was
walked; Dire / Draining Presence trace LoE themselves now (the review's catch). The "Code actually does" below
is the pre-S64 record.

**Rule / spec says:** game_rules.md §14.6: "Units within 1\" of an enemy are engaged with that enemy." No line-of-effect clause appears in the definition.

**Code actually does:** Engagement.update (lua/engagement.lua:47-65) requires BOTH `Bridge.within_rim(id_a, id_b, Config.ENGAGEMENT_RANGE)` AND `Movement.has_loe(ua.position, ub.position, exclude).clear` before recording a pair. Since the tagged-ray layer is inert, the operative extra condition is the geometric tall-region test — two enemies 0.5" apart on opposite sides of a tall region edge are NOT engaged, which suppresses retaliation, Overwatch, reinforcement-anchor ineligibility and every is_engaged read. Defensible as a ruling; it is simply not the printed rule and nobody has recorded the choice.

**Files:** lua/engagement.lua, docs/reference/game_rules.md

**Tracked where:** UNTRACKED — belongs in deferred_interactions.md §1 as an ACCEPTED row if it is deliberate.

### CA-42. Game 1's placed terrain stays physically locked on the mat but is invisible to game 2's placement validation
**Severity** incomplete_but_harmless · **Area** setup-placement · **Confidence** certain · **Adversarially verified** yes

**Status: CLOSED S46 as part of the CA-7 class (`docs/progress/phase_2ah.md`; status line added S58 after
checking `lua/setup.lua`).** `Setup.teardown_previous_game()` runs FIRST in `Setup.reset_for_new_game()` and its
`_sweep_terrain_and_husks` destroys every piece in `State.terrain_pieces` and the trays, plus the husks, before
`Terrain.reset()` / `State.init()` empty the tables — game 2's placement validation and game 1's physical tiles
can no longer disagree. The same teardown bags/destroys the tracked clones and standees this row said were
unreachable (`_sweep_tracked_clones`, `_sweep_pool_standees`). The row below is the pre-S46 record.

**Rule / spec says:** game_rules.md §3.2 (:75): terrain must be "fully within battlefield, outside all four deployment zones, at least 3\" from other terrain pieces".

**Code actually does:** `Terrain.reset()` (terrain.lua:919-936) is purely logical — it unregisters skill handlers and sets `State.terrain_pieces = {}`; it never touches the physical tiles, which `Placement.confirm_pending` locked with `obj.setLock(true)` (placement.lua:2203-2205). `Placement._destruct_unplaced_and_bags` destroys only tray pieces NOT in `State.terrain_pieces` plus the two bags. So after a new game, game 1's eight tiles are still on the battlefield and `Placement.validate_terrain_placement`'s 3" loop (placement.lua:1789-1801) iterates an empty `State.terrain_pieces` — game 2's pieces can be dropped directly on top of game 1's, and every later line-of-effect / obstacle / hazardous check is equally blind to them. Same class: `Bridge.clear_unit_buttons` (bridge.lua:7845-7869) removes only the five engine click_functions from tracked standees, so the previous game's per-model "ACTIVATED" labels and HP bars survive on the board, and `Setup.start_standard` clones twenty more objects per game while `cloned_objects = {}` (setup.lua:407) discards the only handle on the previous set — so the "destroying tracked clones" teardown that setup_compat.lua:141-143 defers to a future session is already impossible for any game but the last.

**Files:** lua\terrain.lua, lua\placement.lua, lua\setup.lua

**Tracked where:** PARTIAL — physical carry-over stated as a limitation in setup.lua:287-288 / setup_compat.lua:137-143; the validation blindness and the discarded clone handles are UNTRACKED

**Stage 3 impact:** Mostly nothing, and the claim never establishes otherwise. A bot enumerates legal actions and queries the engine for legality; both sides of that read `State.terrain_pieces`, which is empty-then-refilled consistently in game 2. So the bot's terrain-placement enumerator and `validate_terrain_placement` agree exactly, its LoS/LoE region queries agree with its own world model, and no illegal action is ever accepted that the bot did not itself consider legal. There is no reward-signal or win-condition corruption here (unlike RP-1/RP-4, which did have one). Three concrete costs remain: (1) VERIFICATION, not gameplay — this project's acceptance gate is "drive it live and screenshot it", and from game 2 onward every board capture shows up to sixteen tiles plus the previous game's standees and husks, so any human or agent reading a screenshot to judge a placement, an overlay or a keep-out arc is reading a board the engine does not have; the setup_compat comment's "the game is playable; the table is not tidy" undersells that. (2) THE PHYSICAL ANSWER CHANNEL — if a bot answers a terrain or husk placement by a real drop rather than a logical entry point (B-14, still open), a locked leftover tile under the drop point means the tile cannot rest flat and `p.position` — read straight off the dropped object into `Terrain.register_terrain` — records a stacked y, and the tray/pool slot ledgers are equally exposed. (3) THE RAYCAST LAYER — `_cast_ray` is the one engine read that is NOT gated on engine state; if the mod's tiles/standees/husks carry `tall_obstacle`/`short_obstacle`/`Unit`/`Husk` tags, game 1's litter blocks game 2's LoS invisibly to the bot's model, which is a real observe/act divergence. That is the item worth measuring before the bot loops games in one VM, and it is measurable in one bridge exec (cast a ray across the battlefield after a leftover game and print the hit tags). Ranked against the register, the actionable finding from this audit is not the terrain blindness — it is that RP-2 and CONTINUE.md both still say the new-game reset does not exist when it shipped, spec'd, in setup.lua:303.


---

## Tier F — persistence, determinism, and content

The completeness critic's remaining rows. Their evidence is stated in full in the critic section at
the end of this document; the tier assignment is:

| Row | Item | Tier |
|---|---|---|
| G1 | §5 stat alteration — same-name modifiers stack additively where the rules take only the highest | D — **CLOSED S66** (G34) |
| G2 | `Bridge._map_card_stats` destroys two of the three null-stat encodings (a bare `or 0`) | D — **DISCHARGED S66** by G18 (the printed card is the null sentinel, judged from CARD_DB; the mapper's `or 0` no longer matters) |
| G3 | §14.4 concurrent triggers — no implementation, and Lua's `table.sort` is unstable | D — **CLOSED S66** (G35; the choice on the draining emitters), **the rest CLOSED S71** (D-22: every attack emitter and the activation start drain; the inline kinds queue; `on_move_resolved` and the sync defeat arms ruled R-29 / R-30) |
| G4 | Reload recovery was built for setup only; ~65 decision types come back unclickable | **F** — ruled Stage 2 S66; DESIGNED S67; **CLOSED S68 — contract G36** (`lua/flow.lua`: a reload re-raises exactly one prompt derived from State; class B declines and settles; reviewed, mutation-verified, live BEFORE / AFTER on three drives — `docs/progress/phase_2bd.md`) |
| G5 | §7.3 sentence-by-sentence spell resolution is structurally not what the slot walk does | F — **RULED S70**: both halves ACCEPTED and recorded (register R-27 the slot walk, R-28 proactive swift timing — the `can_play_spell` activation gate is a symptom; no door opens without an activation). *S79: the swift half BUILT — R-28 CLOSED (G45, `phase_2bo.md`); the slot-walk half stays ACCEPTED* |
| G6 | §18 deck building has zero engine code, and the Deck Importer is a live player path | D — **RULED OUT of Stage 2 S66** (owner; register R-26) |
| G7 | The in-TTS suite stopped at s25 | B (above) |
| G8 | `State.initiative_player` is read by production code and assigned nowhere | **F** — **CLOSED S66** (the alias deleted; Placement reads `State.initiative`) |


---

## Tier Z — PATHING (final, separate change immediately before Stage 3) — **COMPLETE S80**
### CA-15. The SPD bound and the path test are the same straight-line chord, so a legal curved move is refused outright
**Status: CLOSED S80 (2026-11-01, `docs/progress/phase_2bp.md`, contract G46).**

**What S80 does.**
- `Movement.validate_move` keeps the chord as its fast path.
- When the chord is blocked, `Movement.find_move_path` looks for a witness polyline. It is a lazy Theta* search on a 0.5" lattice with 5% lattice slack and 600 expansions per call. The witness's summed length is bounded by SPD (or `max_inches`); every segment passes the chord's own two predicates (`has_loe`, the swept-base `has_clear_charge_path`); and every waypoint's base is on the board and off every region, model and husk. Hazard-free routes are tried first.
- Every move door inherits it: the paid move, both granted doors (`Movement.grant_move_opts` = min(cap, SPD)), Rush of Salvation, and Overrun (which searches with every unit and husk excluded).
- The `on_move_resolved` payload carries the `path`, and Hazardous judges it segment by segment.
- The standee walks the path (`Bridge.move_standee_along`).
- Charge, shift and Flying are unchanged.

**Live:** Griza went round Disgraced Kinship. The chord was 5.02"; the witness was 5.91" with 15 expansions. The standee walked the legs, and Undo restored it.

**Stage 3 impact, as it now stands:**
- Points (1)–(3) and (5) are closed: `validate_move` is now a reachability oracle within the 5% slack.
- Point (4) closes too, since a single move now finds the curve.
- Point (6) still partly applies: the overlay still draws the SPD circle, a superset of the reachable set.
- New for a bot: each search costs ≈ 50 ms + 1.5 ms an expansion under MoonSharp, so a bot sampling the SPD disc must budget it. `Movement.find_move_path` is the bot's API.

**The original row follows, kept as the record.**

**Severity** rules_divergence · **Area** movement-terrain · **Confidence** certain · **Adversarially verified** yes

**Rule / spec says:** game_rules.md:209 (§6.2): "Can move in any direction, curves allowed (not limited to straight lines)." §6.2 also lists what may not be moved through, which is a constraint on the PATH, not on the chord.

**Code actually does:** Movement.validate_move (lua/movement.lua:517) computes `dist = to_inches(Movement.distance(unit.position, destination))` — a centre-to-centre chord — and rejects `> max_inches` (:530-533). It then tests the SAME chord for obstruction twice: Movement.has_loe(unit.position, destination) (:541, comment at :539 literally "Simplified path check"), and Movement.has_clear_charge_path(unit.position, destination, ...) (:552). There is no waypoint list, no reachability search, and no caller anywhere passes one. Direction of error: the chord is the shortest route, so it can never over-charge; the live failure is the REFUSAL — a destination 3" away with SPD 4 and a rock on the chord returns `{valid=false, reason="path blocked"}` even though a 4" curved path exists and is legal. Under-charging is unreachable against models (if the chord is clear, going straight is legal and the chord IS the path length) and reachable only against terrain — see the next row.

**Files:** lua/movement.lua

**Tracked where:** docs/progress/phase_2b.md:72 ("Full waypoint pathing deferred") and re-affirmed docs/progress/phase_2h.md:2388 ("pragmatic enforcement"). Absent from deferred_interactions.md, from CONTINUE.md, and from every carry-over list — this is the confirmed seed case.

**Stage 3 impact:** There is NO legal-action enumeration API anywhere in lua/ (grep for legal_move|enumerate|legal_actions|reachable returns nothing relevant), so Stage 3 must build one on Movement.validate_move — which is a DESTINATION oracle, not a reachability oracle. Concretely: (1) A bot that samples the SPD disc and calls validate_move gets back {d : |d-origin| <= SPD AND chord(origin,d) clear} — that is the VISIBILITY POLYGON intersected with the SPD disc, not the reachable set. A unit standing beside a wall, a husk cluster or a tall terrain piece will compute a crescent-shaped or near-empty move set and conclude it is pinned, while a human in the same position curves around it. (2) Objective and relic play is pruned, not merely misranked: every destination behind a terrain piece returns valid=false, so the bot's search never generates the "go round the rock to the relic" branch at all — it cannot be recovered by better evaluation weights. (3) The bot systematically over-values positions with open straight lines and under-values cover, i.e. it prefers standing in the open, the exact inverse of correct play under §9 terrain. (4) The two-Move polyline workaround is invisible to a one-ply enumerator: because each validate_move is queried independently, only a search that goes two AP deep can find it, so a naive action-at-a-time bot sees a strictly smaller action space than the engine actually permits. (5) Granted moves are hard-blocked rather than surcharged — spells that say "perform a move" route a single validate_move (register line 189, S35 4c), so the bot's value estimate for Rush of Salvation and similar cards is wrong in a state-dependent way (it evaluates as a dud whenever terrain is on the chord). (6) The likeliest concrete failure mode is a PROPOSAL/VALIDATION MISMATCH: a planner written to the printed rules (§6.2 curves allowed) will propose destinations the engine refuses, so the bot's action loop stalls, retries, or silently falls back — and because the overlay (bridge.lua:3702-3733) draws the un-culled full SPD circle, any bot or human reading the overlay as ground truth inherits the same superset. Note the bounding fact: the divergence is applied identically to both seats, so a bot built on validate_move is self-consistent WITH THE ENGINE; what it gets wrong is the game, not the engine. That also means closing this gap later silently widens the bot's action space and invalidates any tuning done against the current one.


---

## The completeness critic, verbatim

The critic audited the audit: which subsystems had no owner, which rules sections nobody
checked, and which claims looked wrong. Its negative results (sections verified present and
correct) are as valuable as its findings and are kept so they are not re-derived.

## What the six areas have in common

All six audited the **rules half** of the engine — `movement.lua`, `terrain.lua`, `combat.lua`, `actions.lua`, `phases.lua`, `placement.lua`, `setup.lua`, plus a doc sweep. That is roughly 1.3 MB of `lua/`. The other 1.3 MB had no owner: `bridge.lua` (355 KB), `ui.lua` (317 KB), `hud_compat.lua` (29 KB), `events.lua` (15 KB), `endgame.lua` (28 KB), `bidding.lua` (45 KB), `state.lua`'s persistence layer (99 KB), `config.lua`, `geometry.lua` (33 KB), `effects/stat_mods.lua`, `mod_integrity.lua`, `debug_overlay.lua`/`debug_spawn.lua`, and `test_harness.lua` (559 KB — the in-TTS suite itself). CLAUDE.md's own rule is "engine + UI is one feature, not two"; the audit split exactly along that seam and only did the engine side. Below are the concrete things that fell into the gap. I flag where the register already covers something so you don't double-count.

---

## Gaps I found in the unaudited subsystems

**G1 — §5 "Stat Alteration Rules" is not implemented at all, and no auditor owned stat computation.** `game_rules.md:180` and again `:462-464`: *"If altered by 2+ abilities with the same name, only the highest modifier applies."* `lua/effects/stat_mods.lua:188` is the whole implementation: `payload.value = payload.value + value`, additive, per registered effect, with no name key. A unit carrying `Defense 1` from its card and `Defense 2` from an attachment gets **+3** where the rules give **+2**; the same applies to every skill in `StatMods.DEFINITIONS` (Power, Defense, Speed, Accuracy, Max Health, Range) and to the same-name stacking rule for non-stat abilities in §13. `grep -rn "highest modifier\|only the highest\|same name" docs/ lua/` returns **only the two rules-doc lines** — not one mention in `deferred_interactions.md`, in any progress log, or in a code comment. This is the movement-pathing species exactly: a printed rule with zero engine code and zero paper trail. Different-name stacking (the part that *is* additive) is correct.

**Status: CLOSED S66 (2026-10-12, `docs/progress/phase_2bb.md`, contract G34).** Stat modifiers contribute BY NAME (`StatMods.contribute`: per name the largest positive and the most negative, folded by difference; StatMods, the stat auras, the spell buffs, Rites of Might, Boosting contribute; `_sync_max_health` takes the max); a NON-stat skill held twice fires once at the highest copy whose condition passes (`EffectRegistry.is_primary`, one gated wrapper in `Templates.register_effect`; both entries kept); `has_skill` is the max; Great Shield bumps the printed copy (owner). Rulings: same name whatever the sources incl. two emitters' stat auras and two casts; non-stat auras per emitter. Live: Auric + Great Shield + Reinforced Plate def 16 → 15.

**G2 — the CARD_DB→engine stat mapper destroys two of the three null-stat encodings.** This is the missing half of the combat area's null-stat findings, and it names the fix site. `Bridge._map_card_stats` (`lua/bridge.lua:4564-4576`) writes `acc = s.accuracy or 0`, `rng = s.range or 0`, `def = s.defense or 3`, `hp = s.health or 5` — while `spd = s.speed` is deliberately nil-preserving with a nine-line comment explaining why. Null **is** representable in the data (absent key): measured across CARD_DB, **5 unit cards ship with no `range`** (Discordant Voice, Murder of Shriekers, Paxos Gorehorn, Primal Totem, Revalis Penitent) and **3 with no `accuracy`**. `Combat.effective_stat` (`combat.lua:56-58`) returns 0 for `nil`/`"-"` *without firing the pipeline*, so the comment at `combat.lua:140-144` would be true — if the mapper had not already overwritten `nil` with `0` upstream. So: the combat agent's finding is right, but its stated cause is wrong; the defect is one `or 0` two files away, not `effective_stat`'s contract.

**Status: DISCHARGED S66.** Contract G18 (S53) made the printed card the null sentinel: `Combat.effective_stat` judges a printed null from CARD_DB before the pipeline, so the mapper's `or 0` decides nothing. No code.

**G3 — §14.4 Concurrent Triggers has no implementation, and what stands in for it is nondeterministic.** Nobody looked at `events.lua`. `Events.fire` and `Events.fire_pipeline` (`lua/events.lua:115-127` and `:155-168`) sort by `priority`, then by *active player first*. The rule says (a) same owner → **the owner chooses** the order, (b) different owners → **the initiative player chooses which player resolves all of theirs first**, (c) terrain/unowned effects **always last**. The engine offers no choice at all, uses `active_player` where the rules say `initiative`, and sorts unowned handlers (`owner == nil`) into the same bucket as the non-active player, so terrain is not last. Worse for Stage 3: `table.sort` in Lua is **not stable**, so equal-priority same-owner handlers have no defined order, and `EffectRegistry.rehydrate_after_load` (`lua/effects/registry.lua:549`) re-registers every unit's skills under `pairs(State.units)` — hash order — so the tie-break order of two triggered abilities can legitimately differ before and after a reload. `grep -i concurrent\|simultaneous` finds nothing in `events.lua`, `phases.lua` or the register.

**Status: CLOSED S66 (2026-10-12, `docs/progress/phase_2bb.md`, contract G35).** Every event resolves in one defined order (`Events._sorted_handlers`: priority, the INITIATIVE seat, the other seat, unowned last, registration sequence; every legacy handler owned; rehydrate sorted); on the emitters that drain continuations (`perform_attack`, the free attack, Fang, the async defeat) `Events.fire_ordered` raises `concurrent_trigger_side` at the initiative seat and `concurrent_trigger_order` per seat with two or more triggers (full ordering, one pick per step). The emitters without a drain keep the order and raise no prompt (register D-22). Live: the retaliation offer first on S65 → the side prompt at the initiative seat on S66.

**G4 — reload recovery was built for setup only, and nobody has ever asked what a reload during rounds 2-9 costs.** `State.serialize` (`state.lua:1541-1567`) omits `pending_decision`, `_decision_queue`, `end_of_activation_grants`, `undo_snapshot`, `bot_players`, `_husk_counter`, `initiative_player`. `onLoad` re-raises exactly **two** windows: `Placement.rehydrate_after_reload` and a synthetic `setup_ready` (`main.lua:346-372`). RP-3 puts the decision-type population at ~67; the other ~65 — every deploy prompt, every target picker, every end-phase claim, the initiative bid — come back with the HUD painted, a phase showing, and nothing to click. `game_sequence.md` §4 is titled *"Reload mid-setup — better, and differently lossy"* and covers only setup; the register has C-7 (deferred tails), C-8 (two session-only fields) and D-8 (Trapjaw Chain) but **no row for the general case**. Recorded once, for one phase, never generalised — same species as the pathing gap.

**Status: RULED S66 — Stage 2, a later session (register D-21).** Serialize `pending_decision` and `_decision_queue`, re-raise on load for every type; a real feature with UI. **DESIGNED S67:** `docs/architecture/reload_recovery_design.md` — the `flow` record written by an `onSave` wrapper (never `State.serialize`, which is the undo format), a new `lua/flow.lua` that settles synchronously and re-enters the owner's step from State inside the 5-frame block, the 76-type census by class, the class-B decline-and-settle policy (owner ruling) with the per-type losses, the zero-health sweep (`unit._defeating` is serialized and would freeze every later defeat), the spec and live plans, ten open questions adjudicated in its §12. Measured S67: a bridge re-push reads the Global's script state from the pushed FILE, so the reload driver is capture `onSave()` → write it into a copy of the save's `LuaScriptState` → push the copy.

**G5 — §7.3's sentence-by-sentence spell resolution is structurally not what the answer protocol does, and it is nowhere written down as a divergence.** §7.3: declare targets for sentence 1 → resolve → *then* declare targets for sentence 2. The `target_slots` walk collects every slot's answer before the resolver runs; D-14 records one consequence (`on_cards_peeked` is not fired from walk peeks because handlers "would falsify options already painted mid-walk") but frames it as one event's deferral, not as the general rule divergence it is. It belongs in `deferred_interactions.md` §1 as an ACCEPTED row, because every multi-sentence spell inherits it. Also unexamined: `Spells.can_play_spell` (`effects/spells.lua:2949-2951`) requires `State.current_activation` for **swift** spells too, while §7.2 says a swift may be played "at any time during the Action phase" — I did not chase whether another door bypasses that, but no auditor looked.

**Status: RULED S70 — ACCEPTED, both halves, register R-27 and R-28.** The slot walk stays (no card is resolved wrongly by it
today; rebuilding it per sentence re-opens S28–S35). The swift half WAS chased: `can_play_spell`'s activation requirement is
unreachable for swifts in practice, because every proactive door — the action menu, the `action_choose_action` card drop
(owner-checked), Echo's tutor — only opens inside an activation. The real divergence is that the NON-active seat has no proactive
door during the opponent's activation and nobody has one between activations; nine implemented proactive swifts are affected.
Building it is a new per-step reaction window (the S33 shape) and is deferred as its own session should the owner want it.

**S79 — the swift half BUILT (R-28 CLOSED, contract G45, `docs/progress/phase_2bo.md`).** The non-active seat gets
`proactive_swift_window` before each of the active player's action menus. *Historical correction:* "nine implemented
proactive swifts" was wrong — seven of the nine were channels, which belong to the active seat. The window offers the
six proactive swifts (Brutal Outburst, Somber Surrender, Endless Rage, Death Undone, Drown in Oblivion, Enforce Balance)
plus Consume Carcass / Ravenous Swarm while their Quicken holds. Between activations there is still no door, by
ruling (R28-b): a cast there is equivalent to one at the next quiet point.

**G6 — §18 Deck Building has zero engine code.** No rank-copy limits (Basic 3 / Elite 2 / Unique 1), no 30-50 deck-size check, no faction-sigil check against the Seeker, no side-deck rules. `grep -rni "rank_copy\|deck_size\|side_deck\|copy limit"` over `lua/` returns nothing. That may be a deliberate scope cut — the mod ships precons — but the **Deck Importer is a live, player-reachable path** (`showDeckSpawner` / `showNewDeckSpawner` are real handlers, not stubs), so an imported illegal deck is played without complaint. §19 game modes are already tracked as R-19; §18 is not tracked anywhere.

**Status: RULED OUT of Stage 2 S66 (owner; register R-26).** The mod ships precons; an imported deck's legality is the importer's responsibility. No code.

**G7 — the in-TTS suite everyone quotes stopped growing ten sessions ago.** `test_harness.lua` registers 132 scenarios; their name prefixes stop at **`s25`** (`s21`, `s24`, `s25` — `grep -c 'register(\s*"s2[6-9]\|register(\s*"s3'` returns **0**). Every commit since then reports "in-TTS 112/112", which is true and means only that a fixed S25-era floor still passes. S28-S35 — the whole answer-protocol, nested-door, position/roll/number-slot and new-game-reset body of work — has **no in-TTS regression coverage at all**; it was verified by live driving, which leaves nothing behind. For a question like "are we sure Stage 2 is complete", that number is the most over-trusted artefact in the repo, and no auditor examined the verification regime itself.

**G8 — a field read by production code that nothing writes.** `State.initiative_player` is set to `nil` by `State.init` (`state.lua:49`), read at `placement.lua:209` (`State.initiative_player or State.initiative`), and assigned **nowhere**. The turn-structure agent found initiative has no in-game representation; this is the same subsystem's second half — a dual-name hazard where the fallback is load-bearing and the primary is dead.

**Status: CLOSED S66.** `State.initiative_player` is deleted; `Placement._initiative_turn` reads `State.initiative` (G13). Fenced by `spec/s66_g3_concurrent_triggers_spec.lua` A11 and the S35 hygiene example.

---

## Rules sections nobody checked

Verified present and broadly correct (state these as *checked*, so they aren't re-audited): **§10 victory** (`Endgame.check_win_conditions:431` — deck-out, relic dominance gated on `#active_husks == 0`, mastery via `Config.MASTERY_TO_WIN = 40`), **§12 claiming** (`Endgame.can_claim_relic:224` implements all three conditions rim-to-rim, plus the relic-slot and Clumsy clauses; enemy Clumsy units still contest, which is the FAQ ruling), **§21 echo** (`Config.ECHO_FORMULA` = `min(round*2, 10)`, matching the table), **§2.7 zones** (banish exists, `bidding.lua:187`), **§4.2 deploy order / staging / attachment swap** (`Phases._prompt_deploy_order:8186`, `sub_phase = "staging"`, and the D7 swap ledger at `phases.lua:8538+` including the once-per-phase rule).

Never checked by anyone: **§5 Stat Alteration** (G1), **§7.3 Spell Resolution Sequence** (G5), **§13 Replacing/Stacking Abilities** (G1's sibling — same-name ability instances), **§14.4 Concurrent Triggers** (G3), **§14.3 Contradictory Effects** ("disabling overrides enabling" — no engine concept of a disable/enable conflict that I can find), **§18 Deck Building** (G6), **§15/§16's FAQ ruling list as a checklist** (Absorb, Battle Cry's "not an ability-attack", Onslaught's interleaving, Reload, Protection+Resistance asymmetry — the verification trackers cover some, but nobody walked §15/§16 as a spec).

---

## Classes of incompleteness the framing missed

- **Persistence as a first-class rule surface** (G4). All six areas reasoned about a running VM. Nothing asked what survives `onSave`.
- **Determinism and ordering** (G3). A Stage-3 bot that plans, or a replay, needs a defined trigger order; the engine has an undefined one.
- **The verification regime** (G7). The audit measured code against rules; nobody measured the *tests* against the code.
- **The presentation half.** No area owned `ui.lua`/`bridge.lua`/`hud_compat.lua`. Two negative results worth banking, since I checked them: every `onClick` in the mod's XmlUI (22 handlers) resolves to a real global — no nil-call buttons — and every `onClick` the engine *generates* resolves too (the apparent misses, `onSeekerRed_none` etc., are built with `_G[...] =` at `setup.lua:1903-1911`). `ModIntegrity` covers all three patches that need an onLoad warning. Inert mod chrome: `roundTrackerPanel` / `endRoundButton` (which calls the `endRound` **stub**) is `active="false"` in the XmlUI and nothing in `lua/` ever shows it.
- **Exit-criterion 1, now measured rather than unchecked.** Across CARD_DB (212 cards: 66 unit, 60 channel, 27 swift, 20 attachment, 15 relic, 10 legacy, 10 seeker, 4 terrain): **12 of 87 spells** carry `effect = "unimplemented"` (*historical — S78: none*) (all in one `spells.lua` block, matching D-3), and **at least 20 of the 98 distinct card-borne skill names have zero string presence anywhere in engine code** while all 20 have SKILL_DB entries — Arcane Precision, Aura of Swarm, Catalyst, Command Beast, Convoke Fallen, Expertise, Feign Opening, Fervor, Focused Blast, Mockery, Mystic Reverberation, Necrophage, Overrun, Relocate, Repelled, Sentinel, Soul Sacrifice, Soul Tithe, Triumphant, Unleash — on 15 cards, **two of them Seeker cards** (Kar-Mamok, Griza). That is D-3's 17 + RP-11's 3, so the register is arithmetically consistent; the number is a lower bound (a name appearing only in a comment counts as "present" in my scan).

---

## Claims above that look wrong, or need qualifying

1. **"Charge never provokes retaliation" is reported twice** — once by movement-terrain (`blocks_stage3`) and once by combat-damage (`rules_divergence`) — and it is one defect in one place. Both are correct: `_retaliation_actions` at `engagement.lua:138-142` *does* contain `charge = true`, and no caller anywhere passes `"charge"` (callers pass `"move"`, `"ranged_attack"`, `"skill"` only). Deduplicate before counting, and settle the severity.
2. **The `provokes_retaliation` no-op finding is correct** — same table, `"skill"` is absent, so `Engagement.check_retaliation(unit_id, "skill")` at `effects/skills.lua:2318` and `:2430` always returns an empty list and the whole branch is dead. Confirmed against source.
3. **The RP-2 "STALE register row" finding is real but mis-severitied.** `deferred_interactions.md` was written today at **16:39**; `state.lua` (19:24), `spec/s35_new_game_reset_spec.lua` (19:37) and `setup.lua` (19:48) were all modified **after** it. This is an in-flight change from the same day, not a documentation process failure, and it does not "block Stage 3" — the outstanding item is a progress-log entry for the S35 reset work, which is a session-close task. The same applies to four of the five setup/placement findings, which are all about that same hours-old reset code: that area's budget went to today's diff, and §3.1-3.5 and §3.7 got one finding between them.
4. **`deferred_interactions.md` already covers several things the sweep implies are open**: R-19 (game modes are stubs — do not report as new), B-10/B-11 (no placement generator, no legal-action enumerator), RP-8 (handler leak per defeat), R-12 (deploy-phase item play), D-3 + RP-11 (the dead content the G-block above quantifies).
5. **The movement agent's "terrain effects are endpoint-only" is stronger than stated for shift:** §6.5 explicitly says *"Terrain effects apply ONLY if the traced shift line crosses through the terrain"* — for shift the line semantics are printed, not inferred. And its no-squeeze finding correctly applies to move only: §6.5 grants shift the right to squeeze if it ends legally. *S63: the owner ruled the other way for Hazardous — a shift is a hop, judged at its landing point (R-S63-1, contract G31); the move half of CA-22 is implemented as the swept base.*
6. **S-16's correction is right and the real enforcement is worse-hidden than the finding says:** reinforcement is enforced by `_validate_reinforcement_rim`, a **file-local** at `bridge.lua:4911`, which does implement the previous-round (`not unit.deployed_this_round`) and unengaged-anchor (+Rally) clauses. A file-local cannot be called by a spec or a bot; `Movement.validate_reinforcement` — the function the register names — is the one that is reachable and not authoritative. **Superseded S58:** it is now the authoritative rim predicate and the file-local delegates to it (CA-21's status line).

---

## S36 verification pass — candidates investigated and DROPPED

Added 2026-09-07. Eight candidate defects came out of four surveys of the S28–S35 body of work
(the surveys were looking for in-TTS-only failure modes and returned suspected *defects* instead).
Each was investigated against source, and every candidate that came back CONFIRMED was then handed to
two independent reviewers told to **refute** it. **Two survived — CA-44 and CA-45 above. Six did not.**

**This section exists so nobody re-investigates them.** A dropped candidate with no recorded reason is
re-derived by the next session at full cost; that is the failure this whole audit is about.

| Candidate | Verdict | Why it is dead |
|---|---|---|
| Reactive-swift physical discard races the hand zone | **REFUTED** | The mechanics are real — `Bridge.discard_hand_card_by_name` (bridge.lua:1842-1940) makes one same-frame `getHandObjects()` call with no retry, and every failure exit is `dbg()`, gated on `Config.DEBUG_BEACONS = false` (config.lua:17). But the race is unreachable: a reactive swift is only played after a human clicks a `swift_reaction` HUD slot, so hundreds of frames separate the card's last motion from the discard. No `check_timing_window` opener is a draw or upkeep step. *S92: the hand discard now has a retrying wrapper, `Bridge.discard_hand_card_with_retry` (immediate, +1 s, +1 s; an arrival stamp so a later same-name draw is never taken) -- RP-10, `phase_3e.md` §4.* |
| Abandoned deck-box unpack leaks physical bags | **REFUTED** | The early returns upstream of the `destruct()` calls are real, but the engine has **no physical teardown at all, by explicit design** — setup.lua:306-310 and setup_compat.lua:137-143 both say so. ≤6 leaked bags is a strict subset of an accepted, documented limitation, and `spec/s35_new_game_reset_spec.lua` actively pins that the destructs must NOT run. |
| `Bridge.clear_unit_buttons` unguarded → kills every game start | **REFUTED TWICE** | Source review: it stores GUID **strings** and re-resolves via `getObjectFromGUID` every sweep, which is precisely `phase_2h`'s prescribed structural fix for the CLR-NRE class the candidate cited as its own evidence. And **measured live 2026-09-07**: after `destroyObject`, `getObjectFromGUID` returns nil (the existing `if obj then` guard handles it), a wrapper deliberately held across the destroy still read back cleanly, and the sweep completed `ok=true, err=nil`. |
| Position accept-snap uses the wrong move primitive | **ALREADY FIXED** | `snap_anchor_back`'s `instant` branch **is** the S34 fix, with a 9-line rationale at phases.lua:6164-6172 and regression cover at `spec/s34_position_slot_spec.lua:292-331`. The "no un-tip on accept" half is the engine-wide convention, not a deviation — all 22 `_snap_standee_to` sites are rejection paths. |
| `sacrifice_heal`'s bare `obj.call` can throw | **REFUTED** | `obj.call` on a missing function returns quietly (`driving_the_game.md:456-463`), and the bare form is the engine's standing convention — combat.lua:730, combat.lua:1034, templates.lua:1234, legacies.lua:4521 are identical. Fixing only this site would *make* it the outlier. |
| Mind Harvest's hand take has no epoch guard | **REFUTED** | Mind Harvest hard-passes `card_source = "hand"` (spells.lua:5531), and bridge.lua:3108 states the hand path is **synchronous**. There is no deferred window to guard. |

### Errors the reviewers found in the surveys that produced these candidates

Recorded because the pattern matters more than the individual mistakes: **every layer needed checking,
including the ones doing the checking.**

- 🔴 A candidate cited `Phases._mirror_deck_card_to_battlefield` (phases.lua:10053) as a **live**
  reconciler proving the correct pattern exists. It has **zero production callers** and is dead
  deliberately; skills.lua:2190 says "has no caller left."
- 🔴 `barter` was reported as creating a phantom hand card. It never touches `.hand` — it belongs to
  the already-tracked **CA-41**, a different class.
- A candidate claimed the button sweep "runs FIRST in `Setup.start_standard`." It is step 5 of 8, after
  a fully pcall-guarded sweep — and it conflated an ordinary catchable Lua error with a
  pcall-bypassing CLR NRE.
- A candidate's premise contradicted the cited function's own documented contract (the Mind Harvest
  row above), and it missed the sibling path that *is* async — `_claim_summoned_standee` — which
  handles the case correctly.
- **From the session owner's own live probes:** a survey reported the free-position marker as a
  "battlefield-arc mesh … a full-size convex collider materialising in the middle of a board covered in
  standees," reasoning from the template's nickname (`Blue Deploy Zone`) and its bounding box. Cloned
  live and photographed, it is **a small flag on a disc base** — exactly what the S35 plan intended.
  Retracted before it reached any document. Two useful facts survive the retraction: the clone's
  collider reads `0,0,0` on the spawn frame and only resolves to `1.87 x 2.52 x 1.24` once settled, and
  the object is `Sticky`/`Autoraise` and physics-live once `init_marker` unlocks it.
- **And in this document:** CA-G7's own headline numbers were wrong when written (132 scenarios, "stops
  at s25"); corrected in place above after counting the file and running the suite.
