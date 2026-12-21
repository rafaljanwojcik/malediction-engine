# Project Knowledge Base

> Navigate all project documentation from here. This index is updated on every doc change.
>
> **A note on history.** These docs and many code comments point at per-session notes (`docs/progress/phase_*.md`,
> `docs/log.md`, `CONTINUE.md`) and at session numbers (S27, S95, ...). Those notes are the project's working diary
> and are not part of this repository. Everything needed to work on the code is in the pages listed here.

## Start here

| Document | Description |
|----------|-------------|
| [TODO.md](TODO.md) | The one list of open work, carry-overs and open questions; every pull request updates it |
| [decisions.md](decisions.md) | Rule rulings, design calls and dead ends whose reason is not visible in the code |

## Specs

| Document | Description |
|---|---|
| [Stage 1 Spec](specs/stage1_spec.md) | Mod exploration objectives and methodology |
| [Stage 2 Spec](specs/stage2_spec.md) | Full engine plan — 8 phases, architecture, testing strategy |
| [Deck profiles](reference/deck_profiles.md) | What each standard Seeker deck is good at: numbers computed from the cards, a draft 1-to-5 rating for the owner to correct, public human win rates against the Hard bot's own by Seeker |

## Reference

| Document | Description |
|---|---|
| [TTS Platform](reference/tts_platform.md) | File formats, Lua API, TCP protocol, object model |
| [Game Rules](reference/game_rules.md) | Complete Malediction rulebook + FAQ |
| [July 2026 FAQ](reference/faq_july2026.md) | The official July 2026 FAQ, transcribed verbatim (errata, rulebook, cards, abilities, interactions; magenta = new) |
| [July 2026 rules diff](reference/rules_july2026_diff.md) | The July 2026 rulebook + FAQ against the January copy in game_rules.md: rule changes, clarifications, open questions answered |
| [July 2026 FAQ engine check](reference/faq_july2026_engine_check.md) | S125-S133: every July 2026 FAQ entry against the engine — matches, differences fixed (S125, S126, S128, S130-S133), still open, questions for the owner; summary in `progress/phase_3m.md` |
| [Bot strategy notes](reference/bot_strategy_notes.md) | How strong players play Malediction (web research, owner request 2026-11-04) in engine terms — the basis of the S89 Hard bot's husk, targeting, tempo and end-of-round play |
| [Positional play principles](reference/positional_play_principles.md) | 26 rules of positional play in Malediction's terms (force, time, roles, space, score, hidden information), each with a check the bot's code answers or does not; research + reasoning, sources listed |
| [Unit roles](reference/unit_roles.md) | Every unit and Seeker card (76) with role tags derived from stats and skills, where each role stands and what it does, the ten decks by role, the hard cases |
| [Bot positional audit](reference/bot_positional_audit.md) | `lua/bot.lua` read against the 26 rules: NONE 12 / PARTIAL 13 / EXISTS 1, with line references and the causes of the catalogue's mistakes |

## Architecture

| Document | Description |
|---|---|
| [Engine contracts (G1–G22)](architecture/engine_contracts.md) | **The invariants every engine change must hold.** **S93 — G47 amended: relic / legacy verbs, bot choosers, the push / pull clamp, M6 levels, Frenzied = the charge door, serialize drops runtime caches.** **S92 — new G48: the RP-10 attention signal (`State.note_attention`, the 10 s HUD hint), `Bridge.retry_physical` / the by-name hand primitive, `context.check` on every position decision, the charge landing's LoE clause for every seat, the per-piece probe cache; G47 amended for M5 (position casts, point skills, payments, Soul Tethering, the optional prompts, the undriven-seat rule `State.bot_answers` / `bot_undriven`, `Spells.bot_may_ask`, the bot's attention check); G38 / G39 / G40 / G42 / G43 "a bot is never asked" lines annotated.** **S87–S91 — G47 amended for M4: bot levels per seat (`bot_levels` save field, menu-only), Normal the reference that Hard / Easy re-rank or filter, the level canary, the stable-hash noise rule, the charge door's LoE check at every level.** **S80 — G46: a move may curve** (the chord first, else `Movement.find_move_path`'s witness; the payload `path`; `Bridge.move_standee_along` and its supersede rule; the PF-a budget). G28 / G29 / G31 / G32's straight-chord lines are annotated as superseded. **New in S54 — G22: a redirect is a legal target by GEOMETRY for the attacker (`Combat.validate_attack_geometry`, the one range + LoS clause, any owner); nothing is re-validated after a free hit (R-S54-1); Rush's absorber is exempt (R-S54-3); a cancelled attack says so.** **New in S52 — G16: every free hit / retaliation is OFFERED to its owner before the die** (`retaliation_offer`; `retaliate == false` or a bare `false` is the only forfeit; `_die_override` skips it) **and G17: a retaliator is a unit that could legally melee the provoker** (`get_retaliators` filters through `validate_melee_attack`; `has_melee_stats` reads CARD_DB, either null stat forbids melee; `resolve_retaliation` validates nothing about range). **New in S50 — G12: a decision answer is validated against its own prompt before anything is spent** — every picker, claim and bid door checks a composed answer against the prompt's own context, prints and re-prompts bounded, and a human click is never counted toward a forfeit; the action prompt forwards no targets; doors validate before they spend. **New in S48 — G11: game over closes the flow** — `State.game_result` is the terminal on both channels; `declare_winner` is idempotent and closes activation/slot/queue/undo BEFORE the event; every later raise is refused silently with one beacon; R-S48-1 (both decks short → the initiative holder wins). The `on_refused` contract and the four advance-on-failure drains, the continuation raise shape (incl. why a payload-mutating handler is broken under a real async UI), UI conventions (table envelopes, the shared card picker, `setAttribute` lag), card-data facts (`Fallen`/`Spirit` are **subtypes**; stats nest under `card.stats`; nil speed is the "cannot move" sentinel), rules conventions (rim-to-rim, `killer_owner`, exhaust-at-activation-start), **the damage channel** (`apply_damage`'s 4th arg is what makes Persist/Protection/Distract reachable; splash stays bare; one-shot guards), and the toolchain/test gates. Promoted from the S23 Phase C plan's Global Constraints so they bind all work, not one plan. **Extended in S25** (and de-line-numbered — behaviour is now cited by function): a one-shot guard proves *at most once* while only `on_refused` proves *at least once*, so **two guards where only one is load-bearing** is a smell, not belt-and-braces; **nothing parked behind a `Wait` survives a reload**, so split every deferred tail on the logical/presentational line (settle state synchronously, defer only the picture and the next prompt); a **dead code *path*** is the same bug as a dead guard and bites harder (four `destroyObject` calls went from harmless to destroying shipped models the moment summons bound real objects); rim-to-rim holds only **while `Bridge.within_rim` exists** — without it every range predicate silently falls back to centre-to-centre. Four new test rules: **a stub is not neutral, it is a different rule**; **choose fixtures where the two candidate readings disagree**; **a mock that collapses asynchrony hides a whole class of bug** (now partly expressible via `_tts_mock.wait_time_defer` and a predicate-evaluating `Wait.condition`); and **"the suite is green" is not evidence a code path ran**. **New in S27 — G9: any serialized list must be DENSE, with a sentinel for "absent"**, settled by live measurement rather than argument. `JSON.encode{[1]="a",[3]="c"}` emits `'["a",null,"c"]'` — an **array with a null**, not an object — and after `JSON.decode` `#` reads **1** and `ipairs` visits **1**: the list survives looking plausible and silently truncates at the first hole. `endgame.lua` counts relic dominance with `ipairs(unit.attachments)`, so a hole changes **who wins**. `spec/tts_mock.lua` stubs `JSON.encode` to `"{}"`, so no busted spec can catch it; the only instrument is the in-TTS scenario `s27.attachment_guids_survive_json_round_trip`. The section also records that the *predicted* mechanism (re-keyed to `"2"`, `#` = 0) was wrong in every particular while its conclusion was right — the true failure is **quieter** than the prediction. |
| [Answer protocol](architecture/answer_protocol.md) | **S92: §7 `context.check` on both position decisions (the exact checks the walk will run); the position-slot count corrected to 8 (Landshift); the scripted-point bounds note corrected (S62); §9's "bot never prompted" scoped to reaction windows.** **NEW 2026-08-16 (S29).** How a seat composes a spell's targets, and why it could not. The seat could produce **three** answer shapes; the resolver layer was authored expecting **eight** (unit id, mode string, item name, position, card name, player key, terrain guid, die value) — **one architectural decision, not N card bugs**. Documents the `target_slots` slot spec and its field vocabulary, the **seven contracts the walk obeys** (commit once at the end because anything raised mid-walk plain-clobbers the next slot with no diagnostics; compute candidates in the walk so an empty list is distinguishable from a faulted one; own the refusal; one-shot the terminal across slots; never hand an empty array to the default `on_targets`, which recurses *synchronously*), the **four registries** a new decision type must enter or be silently refused, and ✅ **§5: ALL SIX cast doors walk as of S30** — a recalled Shatter now destroys the item it always printed, verified live. Ends with the deferred slot kinds by per-card demand and a **Stage 3 bot** section: the bot reaches paths a human click cannot (empty picks, duplicate picks into a multi slot). |
| [Deferred interactions register](architecture/deferred_interactions.md) | **S92: RP-10 (the "move it by hand" lines) CLOSED — 18 + 2 lines raise an attention signal, retries, a by-name hand primitive, class (b) raised as desync.** **S80: row Z (pathing, CA-15) CLOSED — Stage 2 complete.** **NEW 2026-09-06 (S35). The Stage 2 exit criterion that says the register is "written down, not implied."** Every place the engine **knowingly** does something other than the printed rules or the obvious implementation, and the decision that put it there — split three ways: **ACCEPTED** (a ruled divergence, not a defect), **DEFERRED** (real work, scoped out), **OPEN** (nobody has decided). Before it existed these rows lived scattered across `game_sequence.md` §2, `answer_protocol.md` §§6–9, `verification_spells.md`, `driving_the_game.md` §7, a dozen progress logs — and, for six of them, **only in code comments**, the oldest of which cites "the register" by name. Sections: the 19 rules divergences the engine plays deliberately (the placement tolerance the rules have no concept of; Back for More suppressing the Losing Relics sequence entirely; `action_phase_any`'s single fire point — *superseded S79*; `after_attack_roll`'s target-owner-only scope); 17 deferred mechanics; **§3 the scripted door** — the 18 divergences a bot reaches and a human cannot, the decision record that `driving_the_game.md` §7 is the operational companion to; 8 coverage gaps the suite *structurally* cannot catch (`JSON.encode` is stubbed, so an `attachment_guids` hole that changes who wins is invisible to busted); the 18 interaction rows S35 itself opened; **§6 Stage 3's opening scope**, all registered and none built; and **§7 the eleven source contradictions found while writing it** — including a claim the most-read driver doc still carried after it had been retracted. **Read this before "fixing" anything surprising**: several rows exist because the obvious fix is wrong, breaks something else, or is a rules change rather than a code change. |
| [Reload recovery design](architecture/reload_recovery_design.md) | **BUILT S68 — contract G36** (design S67). The design for audit row G4 / register D-21: the `flow` record (an `onSave` wrapper, never `State.serialize`), the 76-type census by class (6 setup / 15 re-enter from State / 18 degrade to the parent step / 37 decline-and-settle), `lua/flow.lua`'s settle / re-enter algorithm, the zero-health sweep, the module state dropped with a documented loss, the owner's rulings (§12; Q1 refund confirmed S68), and the S68 corrections at the top (the sweep's `_defeating` gating, Persist under Q2, the bid reveal pause, Entrap re-armed, and the §8 driver that cannot work). |
| [Stage 2 completeness audit](architecture/stage2_completeness_audit.md) | **S80: CA-15 CLOSED, Tier Z complete — the audit's last row (G46).** **S54: CA-32 CLOSED** (half fixed — Shifting Winds redirect legality; half ruled not-a-divergence — R-S54-1). **S52: Tier D opens — CA-13/24, CA-25, CA-26, CA-27 CLOSED, CA-28 half-closed (ranged half open).** **NEW 2026-09-06 (S35). The answer to "are we sure we actually implemented everything from Stage 2?" — and the answer is no.** The session owner asked it before planning Stage 3, naming one item from memory: *"did we finish the pathing?"* We had not. Pathing was recorded **once**, in `phase_2b.md:72`, and reached no register, no checklist and no `CONTINUE.md` — caught by memory and by nothing else. So six agents went looking for the rest of that species, every serious claim was handed to an adversarial verifier told to **refute** it against source (one was, and was dropped), and a completeness critic then audited the audit. **Result: 42 confirmed gaps plus 8 from the critic**, the large majority untracked. Organised into the tiers that will close them, per the session-owner ruling *"tackle all of them in priority order, and leave pathing as final separate change before Stage 3"*: **A** stale records that actively mislead (done); **B** the verification regime — `test_harness.lua`'s scenarios stop at **s25**, so S28–S35 has no in-TTS cover and the "112/112" every recent commit quotes is not evidence about any of it; **C** 13 defects that decide games or block a bot loop; **D** 14 printed rules with zero or no-op code (a charge provokes no retaliation — the trigger table has the entry and no caller; same-name stat modifiers stack additively where the rules take the highest; §14.4 concurrent triggers unimplemented *and* nondeterministic, because `table.sort` is unstable); **E** 11 movement/terrain divergences; **F** persistence and determinism; **Z** pathing, last and alone. Ends with the critic verbatim, including its **negative** results — the rules sections it checked and found correct, kept so nobody re-audits them. Decision record lives in the register §5c; this file is the evidence. |
| [Live-verification debt](dev/live_verification_debt.md) | **NEW 2026-09-06 (S35). The standing list of what only a human at the table can settle** — kept out of `CONTINUE.md` deliberately, because that file is rewritten every session and these items must survive. Everything else is now self-verifiable (the bridge drives the same globals the buttons call; `screenshot_tts.ps1` captures what a player sees), so what remains is all one kind: **perception, feel and physical affordance**. 17 open items grouped PHYSICAL / LEGIBILITY / DISCOVERABILITY / TIMING / NOTICEABILITY / PROCEDURAL, each with what to do, what settles it, and why a capture cannot. Highlights: the free-position marker **has never been touched by a hand** and spawns at y=1.0 under a mat whose top is 1.15; one fresh from-disk mod load answers three questions at once and is the one item literally impossible to automate (nothing in the TTS scripting API can load a game); and the online `hot_seat == false` configuration has never run at a real table. §6 carries two items found in CODE and recorded in no document — including that a bot opponent will physically **yank the human into the bot's seat and show them its hand**, because the seat-switch fires unconditionally on every routed decision. §7 lists what was **already answered**, so a later session does not re-ask it — two documents were still asking when this file was written, and both have been struck. **None of it blocks Stage 3.** |
| [Game sequence](architecture/game_sequence.md) | **The canonical step order, mod load → first activation**, with the decision type raised at each step and whether it needs a physical drag. **Rewritten 2026-08-09 for S25**, and now citing behaviour by **function name, not line** — every line reference in the previous revision had rotted. The order is now **placement → mulligan ×2 → setup bid → deploy** (divergence D1): you place terrain and husks *before* anyone owns a corner, and the hand is empty for the whole of placement. The divergence table is **kept as a record, not a backlog** — 12 of 13 fixed in S25, **D8 (pre-setup side-deck swap) ruled out** because the mod ships no side-deck object. Still-true traps: 🔴 **steps 1–6 are a chain and a driver must walk all of it** — the step table names `Setup.commit_start_game` at step 6 and calling it directly to skip the rest is what produced S27's three false findings (driver in `dev/driving_the_game.md` **Step 0**); the two different buttons both labelled "START GAME"; why the round-1 bid is the **setup** bid (no Pass button, **no buttons at all** — drag-only) and not the initiative bid. Also: placement runs on a parallel `pending_drop` channel and is decision-free from `Placement.start()` onward, but is now **bracketed by the D2 terrain-order roll**; `Placement.drops_open()` — not `stage ~= "done"` — is the drop-readiness predicate; a reload during placement no longer strands the game (`Placement.rehydrate_after_reload`). **Amended in S27**, which fixed three of the things this file recorded as open and corrected two of its recorded mechanisms: **S27-D2** terrain skill handlers now rehydrate on load, and the blast radius was **Boosting AND Hazardous** (3 listeners), not Boosting alone — Obscuring/Arcane/Concealing are poll-based and were never subscribed; **S27-D4** a reload during the setup bid no longer strands the card, and the recorded mechanism was *backwards* (the logical hand keeps the bid card until **both** seats have answered; it is the physical card that has already left); **S27-D3** the Seeker was invisible to the deploy HUD. ⚠️ **D-label collision**: this file's D1–D4 are the S25 setup-order divergences (all closed); S27's four defects are a different set and are labelled **S27-D1…S27-D4** — grepping for a bare `D2` lands on the wrong one. Ends with the dead/vestigial setup paths, and the `ZONE_BUTTON_POSITIONS` ↔ `Config.DEPLOYMENT_CORNERS` transposition that is **not** a defect — do not "fix" it. |
| [play_console.md](dev/play_console.md) | Play one seat by hand against the bot, headless (`scripts/play_console/`): commands, limits, the decision record (`decisions.jsonl`) |
| [online_play.md](dev/online_play.md) | Two human seats on two computers: `hot_seat`, `online_locked`, the one seat predicate, private lines, hidden cards, the waiting panel, dice, the manual-play vote, the game log, with file pointers. |
| [agent_bridge.md](dev/agent_bridge.md) | The chat-agent opponent connector (`scripts/agent_bridge/`): agent-facing commands, the compact view, security rules, the planned mod-side HTTP protocol and pairing |
| [seeker_notes/](dev/seeker_notes/polinore_observed.md) | Per-Seeker reference notes for the hints work: `griza_community.md` (public stats and winning lists, read 2026-12-18) and `polinore_observed.md` (what Polinore, played by the Hard bot, did that decided twenty recorded games, and what Griza did in the games she won; run 3 additions) and `auric_observed.md` (the same for Auric, her best matchup, from run 3) and `londriel_community.md` (public stats, matchup table and winning lists for Londriel, the second Seeker, read 2026-12-21) |
| [seeker_guides_framework.md](dev/seeker_guides_framework.md) | The method for a Seeker's guide and hints (from the Griza pilot, 2026-12-19): the steps (community data, baselines in the best and the worst matchup, reading the records, fixing the view first, the guide, the hints, review, measuring), how hints are chosen and pruned, how a result is measured, the build and check rules, and the results table |
| [game_metrics.md](dev/game_metrics.md) | The figures mined from recorded agent games by `mine_games.py` (2026-12-19): lead through the game, own losses and what caused them, risky ends of an activation this round and next, strong kills shown and taken, claims, warnings overridden; how each is defined, what it cannot see, and how many games a difference needs |
| [agent_hints.md](dev/agent_hints.md) | The connector's hints (2026-12-19): short factual lines a reply may carry, of two kinds (risk: a loss possible now; play: a strong line of the deck available now) and two groups (general / per-Seeker, listed in `decks.py` `STRATEGY`). One registry in `core.py` (`HINTS`, the table generated from it), the firing rules (edge-triggered, two a reply, one of each kind when both wait), the hard limits, the evidence that kept each hint and the dropped list, the audit (`audit_hints.py`), the fixtures (`capture_fixtures.py`), adding a Seeker, the counts in `summary` |
| [agent_lookups.md](dev/agent_lookups.md) | The connector's lookups (2026-12-19, fix round 2026-12-20), off by default (`AGENT_BRIDGE_LOOKUPS=1`, `serve --lookups`): the old `threats` / `combos` answers kept; added `threats deck` (the enemy's deck by effect class from printed card text), `threats <your unit>` (what could punish it this round, on public facts: echo, its own defences, the card's limits), the `combos` sheet; one start line, the pointer hint under the hints' limits, the counts per form in `summary`, the classes' phrase tables and segment rules, the review method, public information only (two tests), `audit_hints.py --pointer`, adding a class |
| [agent_lookups_combos.md](dev/agent_lookups_combos.md) | The `combos` lookup (2026-12-19): a short sheet per Seeker on how to play it (`combos.py`, data in `COMBOS.json`): the entry shape (wins, three or four plays with how / needs / fails, watch), the writing rules, the checks on load and in `test_combos.py`, adding a Seeker; the switch and wiring are in agent_lookups.md |
| (moved out, 2026-12-02) | The trailer docs (`trailer_recipe.md`, `trailer_setup_script.md`, `battle_report_plan.md`) live in the private repo `malediction-engine-trailer`; the learned-policy docs (`learned_policy.md`, `learned_policy_options.md`) and the play-test records live in `malediction-engine-research`. Older pages still name them by their old paths |
| [agent_distribution_options.md](dev/agent_distribution_options.md) | Exploration (2026-11-22, nothing built): how a player with only Claude Desktop could install the agent connector without Python; extension file vs plugin vs hosted connector, directory rules, size and risk of a JavaScript port |
| [Card Effects Overview](architecture/card_effects_overview.md) | Effect system arch, event bus, tier classification |
| [Tier A Effects](architecture/card_effects_tier_a.md) | ~40%: data-driven stat mods, passives |
| [Tier B Effects](architecture/card_effects_tier_b.md) | ~25%: pattern-based auras, triggers, simple spells |
| [Tier C Effects](architecture/card_effects_tier_c.md) | ~20%: custom handlers, AP-cost skills |
| [Tier D Effects](architecture/card_effects_tier_d.md) | ~15%: complex spells, swift timing, legacies |
| [UI Flow Design](architecture/ui_flow_design.md) | Master UI flow — every player interaction, game launch to game over |
| [UI Bridge Design](architecture/ui_bridge_design.md) | Physical-logical sync architecture (Bridge module) |
| [UI Card Flows](architecture/ui_card_flows.md) | Per-card-type play flows for all 8 card types |

## Developer notes

| Document | Description |
|---|---|
| [adding_cards.md](dev/adding_cards.md) | What must be touched to add a card, a skill or a Seeker deck: the home of each kind of rule, the specs that guard it, the bots' tables, the live check (a short set-up scenario), known traps |
| [nartak_deck_plan.md](dev/nartak_deck_plan.md) | Build plan for the Nar'Tak deck: design per mechanic, the two generic prompts, the serial stages, the builder's rule rulings, risks |
| [jonru_deck_plan.md](dev/jonru_deck_plan.md) | Build plan for the Mad Jonru deck: the 17 cards, what exists and what is new, 14 serial stages (all built; the deck is selectable since stage 13), proposed rulings, risks |
| [new_seeker_decks_scope.md](dev/new_seeker_decks_scope.md) | Scope for the Nar'Tak and Mad Jonru decks: the 34 cards with their text, the 25 new skills, what blocks them today, proposed stages |
| [workshop_release.md](dev/workshop_release.md) | The Workshop item, what the game's upload dialog does, and the routine for each official mod update |
| [Mod-side patches](dev/mod_patches.md) | Out-of-band fixes to the Workshop mod JSON (must re-apply after Workshop updates) **plus the full post-update reconcile runbook**. Covers `fix_max_health_bump.py`, `disable_standee_hp_clicks.py`, `fix_pack_card_ids.py` (S34 — pack CardID renumber, all three with `ModIntegrity` on-load detection), `fix_card_name_typos.py` (cosmetic, S7), the two macOS fixes `fix_stray_zero_scale_object.py` (a NaN object that made every click miss) and `fix_table_render_artifacts.py` (table parts drawn over the mat), and `sync_save_xmlui.py`. Also records what a disk reload is/isn't needed for (measured S20). |
| [Driving the game programmatically](dev/driving_the_game.md) | **S93: §7.bh (relic / legacy verbs, items at deploy, push / pull, the choosers, acceptance counters, the onSave and Frenzied traps, paired harness method).** **S92: §7.bg (reading / raising an attention and its HUD hint, the player charge-LoE refusal, the probe cache, the bot's new answers and counters, the `State._bot_driving` undriven-seat trap, the harness's headless lists); the "a bot is never asked" notes in §7.at–§7.az, §8.7 and the §7.bc / §7.be gap lines annotated.** **S87–S91: §7.bf (setting bot levels, the headless match harness and its non-replayability, timing a bot tick with `os.clock`, the staged terrain search, the `has_skill`-returns-a-level and charge-LoE traps).** **S80: §7.bb (driving a curved move, the VM-oracle probe, MoonSharp timing, the trap that the deploy driver does not move the standees) and a "Reachability of a move" register row; the straight-line notes are annotated as superseded.** **S54: §4.0.al (the shortest honest exec route to an attack; a headless deploy binds no standee — `claim_standee_for_card`'s callback is synchronous and its return a MoonSharp void; Reload is real; the hand-off re-seats the camera; four prompts between a free hit and the shot) + §7.ab (`validate_attack_geometry` is the bot's "could A hit X" primitive; a scripted illegal swift answer is dropped silently after the echo; a bot's shot forecast is final at declaration).** **S52: §4.0.aj (a free hit is TWO decisions — offer then die; a charge provokes before it moves; no "miss", a graze; 0.59" bases) and §7.z (the per-retaliator choice is the sequence of `retaliation_offer` decisions; the retaliator list is rules-true; charge legality includes melee eligibility).** **How to execute each player action through the bridge** — the driver call per step, marked with whether it meets the *test-driver* or the *bot* standard. **Re-driven and rewritten 2026-08-08/09 after the S25 setup reorder**: the driver table is in the new order and opens with the **TERRAIN ORDER roll**, which is the first prompt of the game. Records that **setup does place standees** (the old "no standee is ever placed by setup" claim was measured false) and that `Bridge.claim_standee_for_card` **had never once succeeded in this engine's history** — the type filter looked for `Custom_Model`/`Figurine` while every standee reports live `obj.type == "Generic"`; admission is now split between `Bridge.is_standee_object` (type + name deny-list) and the claim scan's name match. Two classes of trap. **§4.0 — traps that make the engine *look* broken when it is not** (new in S27, and the expensive class: a driver that skips the mod's UI chain reaches states no player can reach, so every symptom reads as an engine defect; ask how a player would get here *before* reporting anything; a screenshot of an unreachable state is not evidence; `UI.getXml()` compaction; failure-by-return-value). Then seven traps that silently corrupt the scenario itself: a pool mini has **no live script for one frame** (so no HP bar); `Placement.drops_open()` is the readiness predicate, not `stage ~= "done"`; hands are **empty during placement**; `State.deployment_zone` exists in two shapes (read it via `Bridge._zone_id_for`); runtime-vs-CARD_DB stat shapes; `_die_override` being the value while `_die_override_persist` is a boolean; skills needing explicit registration. Also the geometry needed to place anything, and the scenario-discipline checklist — prefer `Bridge.release_claimed_standee` (restores the exact pre-claim spot) to `Bridge.return_standee_to_origin`, whose last resort is `destroyObject` on a model the mod ships a finite number of. Ends with the **bot delta register**: what a test driver may paper over versus what Stage 3 would actually have to ship — three rows (Terrain, Husks, Models) annotated rather than deleted after S25 closed them. **Extended in S27 (428 → 617 lines)** with a mandatory **Step 0 — start the game the way a player does**: the mod's startup chain is `setupVeteran(...)` → `onSeekerRed_*` / `onSeekerBlue_*` → `onConfirmSeekers()` → poll for `setup_ready` → `State.resolve_decision()`, because `Setup.confirm_seeker_selection()` is what calls `UI_Engine.show()` (**the HUD**), `Bridge.spawn_pile_labels()` and `Setup.unpack_deck_box()` per seat (**the real deck source** — the Deck Importer was never on the critical path). Verified end to end: decks 30/30, echo 25 each, `State.husk_tray` = 4, `placement.stage` = `"terrain_1"`, HUD on screen. 🔴 **Never call `Setup.commit_start_game()` on its own** — doing exactly that is what produced S27's three false findings (`phase_2n.md` §1), and the **precon-bag route is demoted here to "possible, but not the path"**. Records which step places what, because getting that wrong is what manufactured the husk finding: `SETUP_OBJECTS` (relic deck, initiative token, both Mastery Trackers, **all four husks**, as *clones*) belongs to `Setup.start_standard()` — the **game-mode button** — while `ASSET_POSITIONS` (that seat's deck/seeker/legacy/terrain slots) belongs to `Setup.unpack_deck_box()`; skip the mode button and the only `Husk` objects in the world are the **clone sources** at x = −151, which `discover_husks`'s ±50 window exists to exclude. Also records that `State.phase` stays **nil** for all of setup (poll `placement.stage`), that `auto_place_husks` **returns** `false, "<reason>"` rather than throwing so a bare `pcall` reads `ok = true`, and three traps: a card **inside a hand zone cannot be moved by script** (the park is silently swallowed and the ledger still books the slot), `deploy_equip_target` needs `{ target_id, confirmed = true }` or the fallback returns the card to the hand zone, and the **physical hand and the logical hand held different cards** (measured on the precon-bag route — re-measure on the chain before trusting it). Two bot-delta rows moved. |
| [Debug spawn helper](dev/debug_spawn.md) | `!give <scope> <name>` chat command for attachment/channel/swift cards. Regen via `gen_card_spawn_db.py`. |
| Card ID map plan | Historical implementation plan — offline phash CardID→name mapping (delivered; kept for rationale). Untracked, see below. |
| Terrain & husk placement plan · design | Historical plan + design spec for terrain/husk placement (delivered; kept for rationale). Untracked, see below. |

> **`docs/superpowers/` is deliberately untracked** (S24, `.gitignore`). It is the superpowers
> plugin's own scratch space — working plans and specs it writes as it goes, which exist only on the
> machine that ran them and are therefore absent from a fresh clone. The four historical documents
> above are listed for the local reader's benefit and are **not linked**, because a link to a file
> git does not carry reads as a broken link to everyone else. Anything durable gets **promoted** out
> of that directory into `docs/architecture/` or `docs/progress/` — as G1–G8 were.

## Reports

| Document | Description |
|---|---|
| [Stage 1 Report](reports/stage1_report.md) | Mod analysis deliverable: object inventory, script analysis |
| [Stage 2 Report](reports/stage2_report.md) | Engine architecture summary, module dependency graph |

## Progress Logs

| Document | Description |
|---|---|




| [Release: author hand-off](release/author_handoff.md) | S95 — for the mod's author: what the extension is, how it wraps the official Global, every change to the mod file, files, known limits |
| [Release: Workshop description](release/workshop_description.md) | S95 — player-facing description draft |
| [Release: GitHub release notes](release/github_release_notes.md) | Draft notes for the release that carries `malediction.mcpb`: install steps per system, how to pair |

## Verification Trackers

> Multi-session content-verification sweep started 2026-05-24 (Phase 2H-50).
> Walks four content layers in order; each tracker is the source of truth
> for what's been engine-verified / scenario-verified / live-confirmed in TTS.

| Document | Description |
|---|---|

## Repository Structure

```
.gitignore
.luacheckrc                        # Luacheck config (TTS globals whitelist)
.stylua.toml                       # StyLua formatter config (Lua 5.2, 4-space indent)
.busted                            # busted test runner config
.pre-commit-config.yaml            # Pre-commit hooks (StyLua + Luacheck)
CLAUDE.md                          # Project instructions (schema layer)
CONTINUE.md                        # Session handoff (ephemeral)

docs/
  index.md                         # Knowledge base ToC (this file)
  log.md                           # Append-only changelog of doc changes
  specs/
    stage1_spec.md                 # Stage 1 spec (complete)
    stage2_spec.md                 # Stage 2 spec — full engine plan with 8 phases
  reference/
    tts_platform.md                # TTS platform reference (Lua API, protocols, file formats)
    game_rules.md                  # Complete game rules reference
    bot_strategy_notes.md          # S91 - strategy research the Hard bot is built on (owner request, M4)
  architecture/
    engine_contracts.md            # G1–G48: the invariants every engine change must hold (read before touching the engine)
    reload_recovery_design.md      # S67 design, BUILT S68 (contract G36): mid-game reload recovery - the flow record, the 76-type census by class, settle vs re-enter
    game_sequence.md               # Canonical step order mod load → first activation + the engine-vs-rules reconciliation
    deferred_interactions.md       # THE REGISTER (S35, a Stage 2 exit criterion) — every knowing divergence, deferral and open question, with the decision behind it; §3 is the scripted-door/bot half, §5c the completeness-audit campaign, §6 Stage 3's opening scope, §7 the source contradictions. Read before "fixing" anything surprising
    stage2_completeness_audit.md   # THE 50 GAPS (S35) — is Stage 2 actually done? No. Six audited areas, adversarially verified, plus a critic that audited the audit. Tiered A-Z; pathing is Tier Z, the last change before Stage 3 (CLOSED S80 — every tier done)
    card_effects_overview.md       # Card effect system architecture, event bus, classification
    card_effects_tier_a.md         # ~40%: data-driven stat mods, passives — no per-card code
    card_effects_tier_b.md         # ~25%: pattern-based auras, triggers, simple spells
    card_effects_tier_c.md         # ~20%: custom handlers, AP-cost skills, moderate spells
    card_effects_tier_d.md         # ~15%: complex spells, swift timing, legacies
    ui_flow_design.md              # Master UI flow — all player interactions
    ui_bridge_design.md            # Physical↔logical sync (Bridge module architecture)
    ui_card_flows.md               # Per-card-type play flows (8 types)
  dev/
    driving_the_game.md            # The programmatic driver per step + the traps + the Stage 3 bot delta register
    live_verification_debt.md      # THE HUMAN LIST — the 17 open questions only a person at the table can settle (feel, legibility, discoverability, noticing), each with what to do and what settles it; §7 records what was already answered so it is not re-asked
    mod_patches.md                 # Mod-side JSON patches + post-Workshop-update reconcile runbook
    debug_spawn.md                 # !give chat command for attachment/channel/swift cards
  superpowers/                     # UNTRACKED (.gitignore) — superpowers plugin scratch
    plans/                         # Historical implementation plans (card-ID map, terrain/husk placement, Phase C)
    specs/                         # Historical design specs (terrain/husk placement)
  reports/
    stage1_report.md               # Stage 1 deliverable: mod analysis, object inventory
    stage2_report.md               # Engine architecture summary, module dependency graph
  progress/
    phase_2a.md                    # Build pipeline & core state
    phase_2b.md                    # Movement & spatial rules
    phase_2c.md                    # Combat resolution
    phase_2d.md                    # Event bus & Tier A/B effects
    phase_2e.md                    # Tier C mechanics
    phase_2f.md                    # Tier D mechanics
    phase_2g.md                    # End game, win conditions & hardening
    phase_2h.md                    # UI polish, live-testing fixes, rules cleanup
    phase_2h7.md                   # End phase UI — relic claiming, game over
    phase_2i.md                    # Reactive-prompt infrastructure (S22): decision queue, on_lethal_damage continuations, card picker, per-player targeting, the on_refused contract + 4 advance-on-failure drains; Distract seat fix; 5th undo leak; position-shape normalisation. Phase C (the 5 prompts) NOT built
    phase_2j.md                    # The five reactive prompts BUILT (S23) + Bridge.take_deck_card_to_hand; locked-deck silent card loss (live-only); putObject lore corrected; guarded-terminal rule; positive deck identification
    phase_2k.md                    # Closing every open carry-over (S24) — nine stages; the reaction-channel audit table; build → adversarial review with a cross-item drift reviewer
    phase_2l.md                    # The thirteen divergences, closed (S25) — five stages A–E; 12 of 13 divergences fixed + D8 ruled out; the standee layer's first working run (claim_standee_for_card had never succeeded); busted 3746, in-TTS 111/111
    phase_2m.md                    # The live verification run (S26) — 7 live checks closed, 10 defects found; the engine UI had never installed (invalid XML comment); corners ±15.7 → ±15; keep-out wash; screenshot self-verification; busted 3815, in-TTS 111/111. §5's five carry-overs all closed by S27; two of its geometric claims struck through as false; there is no table census in it
    phase_2n.md                    # The physical card layer (S27) — deployed cards park in a per-seat row; attachments bound to their physical cards (dense attachment_guids + "" sentinel); 5 papercuts + S27-D1..D4, each reproduced live first. Also retracts three of its own findings (§1 the HUD "not rendering" — the driver skipped the mod's startup chain; §7.1 the precon-bag route; §7.2 the husk dead end) and records the correct startup chain in §1.4. busted 4009, in-TTS 112/112, build 73,388 lines
    phase_2o.md                    # Clearing the deferred register (S28) — the damage window had NEVER prompted in a real game (six cards dead from a seat); swift resolvers given a completion channel; 12 of the handoff's claims found wrong; both review rounds returned blockers about code that had never executed, one closed by DELETING a rebuild that struck cards out of an uninvolved player's hand. busted 4185, in-TTS 112/112, build 75,190 lines. Records the seeker->legacy/terrain maps.
    verification_attachments.md    # Tracker for the 16-attachment sweep (Phase 2H-50)
    verification_unit_skills.md    # Tracker for the unit-skills sweep (latest: S21 Overwatch built — UI + async free-attack pipeline; on_move_resolved resume contract (_resume_after_move/_handoff_if_activation_ended/_yield_after_move, opt-in resumes_flow); Hazardous now runs check_defeat/process_defeat with a per-(piece,unit) ledger; apply_damage one-shot guard; HudCompat.set_activated + Activated-flag clears; Jinx physical discard; 2 stat-mapper bugs (speed-less units, summon statline); busted 2250, in-TTS 56/56; carry-overs in TODO 11 a–h)
    verification_seeker_legacies.md# Seeker-legacy sweep -- 20/20 abilities BOUND, 6/20 live-walked.
                                   # NOT "not started": that line survived here 160 lines below its
                                   # own correction until S30 removed it.
    verification_spells.md         # Per-card table for all 75 spell defs, each row read off the
                                   # RESOLVER body. Seat-castable 34 -> 38 of 75 after S29; all six
                                   # cast doors walk after S30.
    mod_updates.md                 # Reconciliation log for official Workshop mod updates (latest: 2026-09-05 v14.2.2 + the S34 addendum: 13 pack CardIDs collided with existing cards → fourth patcher fix_pack_card_ids.py; importer decision closed by measurement — new panel drives the OLD tiles because Copy TTS Code is still a bare hash and the API still returns hash-form cardType; live world can carry stale in-memory object state vs the patched files)
    phase_2u.md                    # v14.2.2 full compat + the 28 pack cards (S34 pre-work) — importer port (new panel, old tiles, measured contract), Config.map_card_id (imported Warden's Lancer read as Price of Devotion — 9/31 collided), fix_pack_card_ids.py renumber (13 author-id collisions), the 28 named via vision + standee HP + malediction.gg cross-checks (12/12 both), 12 spells gated unimplemented pre-charge, 17 skill placeholders; live: pack unit deployed (8/8, real standee), Salvage refused in amber with echo untouched, !give with renumbered ids. busted 4930, in-TTS 112/112, build 85,608 lines
    phase_2v.md                    # S34 Stages H+G — position/roll/number slot kinds; SUPPRESSED_REACTIONS emptied; Rush + Telekinesis + Trample + Fortune's Favor + Somber Surrender live (physical d20 mid-walk, lethal-sacrifice defeat fixed, stacked-FF labeling ruled); drag-is-an-ANSWER invariant; smooth-on-smooth TTS trap; two verifier rounds; busted 5069, in-TTS 112/112, build 86,686 lines
    phase_2x.md                    # S36 - Tier B opened; 8 candidate defects -> 2 real / 6 dropped; CA-44 deck desync reproduced LIVE (a 3-copy card became 4) and fixed for convoke/hunters_sense/rippling_potential; CA-G7's own numbers corrected; a survey's marker finding retracted after cloning it and looking; busted 5401, in-TTS 112/112, build 90,194 lines
    phase_2y.md                    # S37 - CA-44 closed for rewrite_destiny/echo_of_sarstan/call_to_arms; Tier B's first two fences (71 render arms, every written XML id); 4 review blockers + a 5th found only by the live probe (a frame-late count check deleted in-flight cards, 30->28); hunters_sense 'residual' retracted as dead code; barter's five refusal arms booked; busted 5479, in-TTS 114/114, build 91,835 lines
    phase_2z.md                    # S38 - CA-44 CLOSED: barter's five refusal arms, via a MULTISET guard (Phases.shuffle_deck_if_synced) because the naive Bridge.shuffle_deck swap destroys the swapped-out item and duplicates the tutored one at equal deck totals; Bridge.deck_card_names added; call_to_arms' seat-reachable twin guarded too; live-verified on a real 30-card deck; the live probe found the headline test was VACUOUS (begin_activation refuses by return value, so every cast after the first was silently refused); busted 5504, in-TTS 115/115, build 92,509 lines
    phase_2aa.md                   # S39 - CA-41 CLOSED: the deck<->dock primitives (Bridge.take_deck_card_to_attachment_slot / move_attachment_card_to_deck, wrapped as Phases.mirror_deck_equip / mirror_deck_unequip); barter + call_to_arms move BOTH real cards and bind the GUID, so the two decks agree as a multiset and barter's own last bare Phases._shuffle_deck is gone (fence 6 guarded / 0 bare; NOT engine-wide -- legacies.lua:418 and skills.lua:2134 still carry one); an untagged sibling defect fixed (the rollback re-equipped two-arg, leaving a bound item unbound forever); the spec fixture's drop-below merge was Y-ONLY, which bounced every deck->dock take straight back into the box; live-verified on a real 30-card deck driven to the action phase; NEW CA-45 (dock) - the dock computed for a DEPLOYED unit is off the resting surface (RETRACTED in S40: a scripted-deploy artefact, the card was in the hand zone); mutation 15/15; busted 5550, in-TTS 116/116, build 93,742 lines
    phase_2ac.md                   # S41 - CA-47 + CA-49 CLOSED: _take_deck_card core with take_deck_card_to_banish / _to_discard; Phases.mirror_deck_takes_no_shuffle (ordered, repair to TOP, per-take backstop) + mirror_deck_keep_and_banish; Choice of Brutality async, damage gated on the banish; Ark's Vision / Molech's Augury / Chaotic Impulse mirrored, the free cast arms the drop capture (snapshot-and-restore); the last card reachable for every by-name take (three collapse shapes, never takeObject on a zero-row Deck, isSmoothMoving rejection for gliding draws -- the E.4 live defect); two review rounds + a mutation verifier; busted 5709, in-TTS 119/119, build 96,797 lines
    phase_2af.md                   # S44 - D-18 CLOSED (regroup with the lone Card, synchronous); the last plain tails queue-mode + the activation guard (flow serial, eviction, yield_to_queue); CA-51/52/53/54 CLOSED; Combat.lose_relic_on_defeat shared; Gift of Flesh + Deadly Bargain on the ACTIVE unit froze (found live) -> one teardown helper; CA-55/56/57 filed; busted 5984, in-TTS 119/119, build 99,564 lines
    phase_2ag.md                   # S45 - State.end_activation_if_active + the teardown fence (7 sites; Decree of Valcaris freeze); CA-55/56/57 CLOSED; CA-57 = empty relic Nicknames -> CardID-first scans; relic display bookkeeping (setup-only sync, indexed refill, attach beacon, context copy); refused relic's husk offset; busted 6053, in-TTS 119/119, build 100,400 lines
    phase_2ah.md                   # S46 - Setup.teardown_previous_game (CA-7 as a class: 7 sweeps, one destroy door, one beacon); m1-m5 object-lifecycle measurements; Demanifest's physical half + vacating_unit_id; L-2 CLOSED; two games in one VM driven live; busted 6104, in-TTS 119/119, build 101,335 lines
    phase_2ai.md                   # S47 - ctx.left refusal; s47_pollers_spec; m6 (deck merge = bag, locked deck putObject no-op); first two-game session to a WIN; F1 confirm-under-overlay + F2 HUD strip at game over fixed; busted 6110, in-TTS 119/119, build 101,353 lines
    phase_2aj.md                   # S48 - game over closes the flow (CA-3 + CA-34, G11): idempotent declare_winner + close_flow_for_game_over + close_for_game_over; channel refuses after a result; R-S48-1 both-short -> initiative wins; deck-out driven live; 28/28 mutations red; busted 6129, in-TTS 120/120, build 101,685 lines
    phase_2ak.md                   # S49 - CA-4 (on_phase_change fires once, before the automation, capture-once incl. the endgame gate) + CA-5 (reset keeps bot_players; harness too) + the P<n> Wins badge; driven live as a bot-seat game through two chains; busted 6140, in-TTS 121/121, build 101,841 lines
    phase_2al.md                   # S50 - CA-10 (undo = a move's measured footprint, R-S50-1), CA-11 (one grant-refusal owner, refuse before the debit, printed bounded re-prompt), CA-12 (claim-order prompt keyed to the initiative holder) + no-carry-over rule: every composed answer validated at its decision door (G12), Spirit Master usable from a seat; busted 6553, in-TTS 121/121, build 103,962 lines
    phase_2am.md                   # S51 - CA-33 (done flags derived; Endless Rage pays off), CA-45 (relic docks after the card bind, G14), CA-37 (guarded opening shuffle, G15), CA-58 (importer Side Deck excluded), CA-36 (one initiative writer + initiative_assigned, token moves, HUD [INIT], G13), CA-35 booked; busted 6654, in-TTS 123/123
    phase_2an.md                   # S52 - CA-13/24 (a charge provokes; R-S52-1 interrupted charge), CA-25 (skills provoke), CA-27 (melee eligibility filters retaliators, G17), CA-26 (retaliation_offer forfeit prompt, G16), CA-28 half; Brutal Charge leak + pow_mod; busted 6705, in-TTS 123/123
    phase_2ao.md                   # S53 - CA-28 ranged half + CA-29 (printed-null sentinel, G18), CA-30 (item-destroyed mastery, reasons defeat/banish, G19), CA-31 + RP-7 (bonus_damage, G20), Everlasting Heart is a defeat (R-S53-4, G21); busted 6803, in-TTS 123/123
    phase_2ap.md                   # S54 - CA-32 (attack-target legality across the two interrupts): validate_attack_geometry (G22), Shifting Winds redirect legality (R-S54-2), pushed shooter still shoots (R-S54-1), Rush absorber exempt (R-S54-3), cancelled attacks print; busted 6833, in-TTS 123/123
    phase_2aq.md                   # S55 - Rush of Salvation absorbs the DAMAGE (R-S55-1, G23): damage_absorber_id contract, min/overflow split, no re-absorb, absorber defeat before overflow, Pull/Cleave/Devastate/Rend readers, Winds-then-Rush; busted 6871
    phase_2ar.md                   # S56 - CA-38 (unimplemented-skill gate on the equip door, G24): UNIMPLEMENTED_SKILLS / BUILTIN_SKILLS declaration + fence, attachment_implementation, four play doors refuse a dead card, partial cards grant only what works, Reforge reads the equip return; busted 6900, in-TTS 123/123
    phase_2as.md                   # S57 - CA-39 (Arcane Mirroring mirrors the printed text, G25): three honest action_resolved emitters, the mirror as a granted action on the caster's seat, lent skills, Spells.mirror_candidate_ok, prompt titles; review + verifier rounds; busted 6954, in-TTS 123/123
    phase_2at.md                   # S58 - cheap audit closures (CA-8/9/40/42/43 status lines) + CA-21 engine half (G26): Movement.validate_reinforcement rim-to-rim + closest anchor, bridge delegates, Answer the Call rim metric + D-13 overlap refusal by card name; review + verifier rounds; busted 6974, in-TTS 123/123
    phase_2au.md                   # S59 - CA-18 + CA-20 (G27): Movement.base_radius_of is THE base read (every inline read collapsed, source-scan fenced), terrain measures the real base, Movement.validate_charge_destination + the executor nudges before it judges; review + verifier rounds; terrain placed for real in both live games; busted 7003, in-TTS 123/123
    phase_2aw.md                   # S61 - CA-1 + CA-2 (G29): the battlefield edge is a tall obstacle for every destination predicate (Movement.base_in_bounds), the doors pull <= 0.5" in (clamp_base_to_bounds), a charge's final point is re-judged for reach and 2xSPD, a shift / Trample Through may not END on a model; review (3 MAJOR fixed: charge reach after the pull, Trample's endpoint, Answer the Call's bounds) + verifier; three live scenarios BEFORE / AFTER incl. a round-2 reinforcement; busted 7086, in-TTS 123/123
    phase_2ax.md                   # S62 - CA-17 + B-17 (G30): forced movement stops on contact (Movement.forced_move_stop: edge / models / husks / tall + short regions), a Place is refused without room (place_point_ok; the Teleport door judges it before the free hits), a Swap needs room both ways (swap_fit_ok: Amblis + Swap Spellbound), the three scripted deploy points read the base; clamp_to_bounds deleted; review 1 BLOCKER + 2 MAJOR all fixed; busted 7156, in-TTS 123/123
    phase_2ay.md                   # S63 - CA-22 (G31, ruling R-S63-1): a move that CROSSES Hazardous terrain ticks (Terrain.base_path_enters_terrain: the swept base per footprint polygon), every on_move_resolved carries origin + traversal, a shift / Trample Through / teleport / swap are hops, one chat line per tick; the swaps and Rush of Salvation emit (they fired nothing), a granted move is interrupted by a free-hit push, the grant drain hands off a dead active unit; review 2 MAJOR all fixed; verifier 65 mutations, 4 gaps closed; busted 7210, in-TTS 125/125
    phase_2az.md                   # S64 - CA-23 + CA-59 (G32): engagement is distance only; LoE / LoS to a unit traced to any point of its base (has_loe_to_base / has_los_to_base); Dire / Draining Presence trace LoE; live corner drives
    phase_2ba.md                   # S65 - CA-14 (G33): units and husks block LoS geometrically (the tag-ray layer deleted); Pinpoint through units only; the charge declaration model-aware; D-20 recorded
    phase_2bb.md                   # S66 - G1 (G34): same-name abilities do not stack; G3 (G35): concurrent triggers ordered and chosen; G8 closed; G4 / G6 ruled
    phase_2bc.md                   # S67 - CA-G7 closed (26 in-TTS scenarios for S28-S35, 132 -> 158); the mid-game reload DESIGN (D-21)
    phase_2bd.md                   # S68 - mid-game reload recovery BUILT (D-21 / CA-G4 -> G36; lua/flow.lua)
    phase_2be.md                   # S69 - activation effects survive a reload (D-23 -> G37), Trapjaw (D-8)
    phase_2bf.md                   # S70 - the physical answer channel's seat gate (B-7); G5 ruled; D-7 stale
    phase_2bg.md                   # S71 - D-22: the section 14.4 prompts reach every emitter (eight attack emitters, inline kinds, activation start)
    phase_2bh.md                   # S72 - content backlog cut 1: Essence Burst, Brutal Charge's Knockback, Soul Sacrifice (G38), Overwatch on a Rush run (S-20)
    phase_2bi.md                   # S73 - Mystic Reverberation (G39, the replay facility) + the cast-tail reload fix
    phase_2bj.md                   # S74 - Necrophage (G40) + S-21 (Spell Focus, Transmuter, the Soul Sacrifice reserve)
    phase_2bk.md                   # S75 - D-3 batch 1: eight pack passives; G41 (on_attack_outcome; retaliation reach re-check)
    phase_2bl.md                   # S76 - D-3 batch 2: seven pack action skills + Penance; G42
    phase_2bm.md                   # S77 - D-3 batch 3: the last five dead skills; G43
    phase_2bo.md                   # S79 - R-28: the opponent's quiet-point swift window; G45
    phase_2bn.md                   # S78 - D-3 batch 4: the twelve pack spells; D-3 CLOSED; G44
    phase_2bp.md                   # S80 - CA-15: curved movement pathing; G46; STAGE 2 COMPLETE
    phase_3a.md                    # S81 - Stage 3 M1: Clash vs Bot (lua/bot.lua); G47
    phase_3b.md                    # S82 - Stage 3 M2: physical dice, spells, AP skills; G47 amended
    phase_3c.md                    # S85 - Stage 3 M3: granted actions, bot placement, silent reactions; G45/G47 amended
    phase_3d.md                    # S87-S91 - Stage 3 M4: Easy / Normal / Hard levels, match harness, Hard evaluator; G47 amended
    phase_3e.md                    # S92 - Stage 3 M5: M4 checkpoint answers (charge LoE for every seat, probe cache), RP-10 attention signal, bot position casts / point skills / payments / optional prompts; G47 amended, G48 new
    phase_3f.md                    # S93 - Stage 3 M6: the bot uses its whole deck (items, relic/legacy verbs, Runefold, card chains, relic claim, push/pull + clamp, choosers, mulligan, bid), Hard retune, Frenzied + onSave fixes; G47 amended
    phase_3g.md                    # S95 - Release: engine as an opt-in extension (EngineMode routing over the verbatim author Global, menu switch, About, manual hand-over, release build, author hand-off)
    phase_3h.md                    # S96 - Release polish, M6 hardening, seeker-specific Hard (M7), Overwatch range, sequential Trial of Stone
    phase_4a.md                    # S151 - Agent connector stage 2, S-A: a charge or a shift as the granted action (Unstoppable Rush, Last Wail, Entrap the Mind)
    phase_4b.md                    # S152 - Agent connector stage 2, S-B: the remote seat in the engine (audit, sink, take-over, reload)
    phase_4c.md                    # S153 - Both decks short: more mastery wins, equal mastery is a draw
    phase_4d.md                    # S154 - Agent connector stage 2, S-C: the shared view module lua/agent_view.lua and the narration journal
    phase_4e.md                    # S155 - Runefold uses the one channel and never satisfies Dual Spell
    phase_4f.md                    # S156 - Agent connector stage 2, S-D: the mod link, pairing, levels, the 90 s popup
    phase_4g.md                    # S157 - Mind Harvest's whole-hand look for the caster's agent view
    phase_4h.md                    # S158 - A console-piloted seat is a remote seat; Price of Devotion once per blow
    phase_4i.md                    # S160 - Reaction windows on free and granted attacks, Cursed Resolve, out-of-turn grants, Entrap ownership
    phase_4j.md                    # S164-S166 - Spell Immunity vs untargeted swifts, Reforge rank (FAQ), Distract graze, Empower Spell caster
    phase_4k.md                    # S177 - the Normal bot does not start fights: causes, rulings, the shipped fix
    phase_4l.md                    # S178 - agent-game freezes: cause, exact view speed-up, slicing and outside-TTS plan
    phase_4m.md                    # S179 - Answer the Call: drag the new unit's own standee, green ring
    phase_4n.md                    # S182 - the built-in bot's stalls: live measurement, exact speed-up
    phase_4o.md                    # S185 - moves go round Hazardous terrain; S186 - the Normal bot presses
    phase_4p.md                    # S187 - the Normal bot forms up and fights a grouped enemy
    phase_4q.md                    # S189 - the agent reads unit facts, gains and its own win; Red-seat helper; dice sound
    phase_4r.md                    # S190 - text faults from the trial game fixed; the Red-seat helper's relic and husk lines
    phase_2av.md                   # S60 - CA-19 + CA-16 (G28): Flying passes over / never ends on (move + charge), the charge target is never crossed (any charger, 0.5" slack), Terrain.band_blocked_by_region = the swept base vs regions; review (1 BLOCKER + 2 MAJOR fixed) + verifier 28 of 30 real mutations red (M24 an expected non-claim at SCALE_FACTOR 1); the one real gap, the capsule's tangent boundary (M23), closed with B10 and re-mutated red; three live scenarios BEFORE / AFTER; busted 7038, in-TTS 123/123
    phase_2ae.md                   # S43 - CA-50 CLOSED as a class: opts.reason on every equip/unequip (play/destroy/returned/transfer/swap/rollback) + a source-scan fence; EffectRegistry.fire_item_destroyed the one emitter (defeat sweep + Gift of Flesh now fire); Lantern arms fall through; hammerhafts_heritage_draw Draw/Decline prompt; flow tails re-prompt through the queue (deploy, spell, skill, Reforge picker, attack) with revalidates; a Reforge-caster-killed freeze fixed; CA-51/52/53 filed; D-18 probe answered; busted 5878, in-TTS 119/119, build 98,300 lines
    phase_2ad.md                   # S42 - last card reaches the dock (three collapse shapes in take_deck_card_to_attachment_slot, Bridge.deck_is_present gating both mirrors); CA-48 CLOSED (Call to Arms restores before the equip); Andravon's / Chaotic Bargain / Spelleater discard mirrors guarded; attachment-discard hand lift; the inert-unequip-gate ruling caught by review, Barter inserts after the mirror; D-18; busted 5755, in-TTS 119/119, build 97,248 lines
    phase_2ab.md                   # S40 - CA-46 CLOSED: Phases.draw_card (public, mirrored) replaces the eight direct Phases._draw_card effect sites, with a build-order source-scan fence; Bridge.draw_card takes BY NAME (the review round's blocker: a positional take dealt the wrong real card inside Barter / Call to Arms with a Hammerhaft seat) and handles the one-card collapse via a Card-typed zone scan; CA-45 (dock) RETRACTED (the deployed card was in the hand zone -- a scripted-deploy artefact; place_unit now lifts hand-owned cards first); NEW CA-47 Choice of Brutality unmirrored pop; two live drives on real decks; mutation 11/12; busted 5592, in-TTS 117/117, build 94,397 lines
    phase_2w.md                    # S35 - every Stage-3-blocking carry-over: Disembody's dead clause, PoD async defeat, Thunderous Devastation implemented on a new on_attack_result seam, Trample/Rush legality, 44 Unique ranks; four walk capabilities with ZERO new slot kinds (pk threading, peek source, skip toolkit, reveal_hidden); the last eight base-set cards; the free-position marker + its name-keyed seat-gated door; a clone-guid BLOCKER caught by review; action_resolved opened at a table for the first time; busted 5301, in-TTS 112/112, build 88,975 lines

data/
  card_database.json               # 246 cards (184 base + 28 v14.2.2 pack, S34 + 34 of the November 2026 Seeker decks, marked unsupported and kept out of CARD_DB): stats, types, factions, skills, echo costs, ability text. Terrain entries carry texture_variants[] with normalized region polygons (kind=tall|short) for sub-region obstacle blocking.
  skill_taxonomy.json              # 155 skill definitions with per-level descriptions + AP costs (110 base + 20 pack, S34 + 25 of the November 2026 Seeker decks, marked unsupported and kept out of SKILL_DB)
  card_samples.json                # Raw card data samples extracted from TTS mod JSON
  terrain_textures.json            # Map: terrain card_name → list of {texture_url, cached_path, guids, scale}. Generated by scripts/extract_terrain_textures.py.
  relic_card_id_to_name.json       # Map: TTS Card.CardID → relic name (15 entries). Captured 2026-05-06 by visual inspection so a save reload doesn't lose the template-deck nicknames; consumed by JSON-edit tooling that injects Nicknames into Saves/TS_Save_1.json.

lua/                               # Engine source (created in Phase 2A)
  _build_order.txt                 # Ordered list of files for build script
  main.lua                         # TTS lifecycle: onLoad, onSave, event callbacks
  config.lua                       # Constants, GUID registry, scale factors
  state.lua                        # Game state model
  phases.lua                       # Phase state machine
  actions.lua                      # Action validation and execution
  combat.lua                       # Attack resolution, damage, defeat
  movement.lua                     # Distance, LoS/LoE, pathing
  geometry.lua                     # Footprint type, raycast probe, polygon ops, transform (pure)
  terrain.lua                      # Terrain state, "on terrain" queries, terrain skill handlers
  placement.lua                    # Setup-phase state machine for terrain + husk placement
  endgame.lua                      # Husk tracking, relic claiming, end phase, win conditions
  flow.lua                         # S68 (G36): mid-game reload recovery - the flow record, the census, settle + re-enter from State
  debug_overlay.lua                # Chat-command terrain region visualizer (!show regions)
  debug_spawn.lua                  # Chat-driven card spawner (!give <scope> <name>)
  engagement.lua                   # Engagement tracking
  events.lua                       # Event bus
  effects/                         # Card effect handlers by tier
    registry.lua, stat_mods.lua, templates.lua, skills.lua,
    spells.lua, spells_swift.lua, legacies.lua, resolution.lua,
    active_relics.lua                # Phase 2H-36: enumerate per-activation active-relic buttons (Fang, Spelleater)
  data/
    card_spawn_db.lua              # Generated spawn DB for !give (gen_card_spawn_db.py)
  ui.lua                           # Screen-space UI management
  loading.lua                      # Full-screen loading overlay (after Confirm Seekers, and on load with the engine on)
  cards.lua                        # Card database (auto-generated from JSON)
  card_id_map.lua                  # CardID → card name table (auto-generated, 425 entries)
  card_id_map_overrides.lua        # Hand-curated CARD_ID_MAP overrides for 13 seeker / seeker-legacy CardIDs that don't perceptual-hash cleanly
  setup.lua                        # Game setup (ported from existing mod)
  setup_compat.lua                 # Stub handlers for XML UI callbacks not yet ported (incl. setupDominion)
  bidding.lua                      # Initiative and setup bids
  bridge.lua                       # Physical↔logical sync (deck/hand object operations)
  hud_compat.lua                   # Interface with per-model HUD scripts
  mod_integrity.lua                # onLoad scan for missing mod-side patches (warns in chat)
  test_harness.lua                 # TestRunner module + state consistency checks

mod_extracts/                      # Reference copies of existing mod scripts
  global_script.lua                # TTS Global script (3,115 lines)
  sample_model_script.lua          # Per-model script (~513 lines)
  deck_spawner_script.lua          # Deck Spawner (346 lines)
  mastery_tracker_script.lua       # Mastery/Echo tracker (257 lines)
  lua_script_state.json            # Global serialized state
  xml_ui.xml                       # Complete XML UI definition (543 lines)

scripts/
  build_lua.py                     # Concatenate lua/ → single Global script → inject into save and/or mod
  build_card_id_map.py             # Offline phash extractor: mod JSON sprite sheets → lua/card_id_map.lua
  gen_card_db.py                   # JSON card data → lua/cards.lua
  tts_test_bridge.py               # TCP bridge: push code to TTS, run tests, capture results
  screenshot_tts.ps1               # Capture the live TTS window to a PNG (-Crop x,y,w,h / -Scale / -NoActivate)
                                   # so visual correctness can be self-verified before asking the user
  card_editor.py                   # Streamlit UI for card data editing
  extract_terrain_textures.py      # Save → terrain_textures.json (Nickname → variant texture URLs + cached paths). Use --download-missing to fetch uncached textures.
  terrain_region_editor.py         # Streamlit UI for authoring obstacle-region polygons over each terrain prefab variant; writes regions into card_database.json texture_variants[].
  scrape_cards.py                  # Two-phase card scraper
  catalog_objects.py               # Object inventory from mod JSON
  extract_card_samples.py          # Extract sample cards from mod JSON
  gen_card_spawn_db.py             # Debug spawn DB (attachment/channel/swift cards) → lua/data/card_spawn_db.lua
  fix_max_health_bump.py           # Mod-side patch: removes implicit current-bump from ModifyMaxHealth on 438 standees (see docs/dev/mod_patches.md)
  disable_standee_hp_clicks.py     # Mod-side patch: strips onClick='UI_ModifyHealth' from all 468 standee HP bars, so players can't desync HP from the engine (S20)
  fix_card_name_typos.py           # Mod-side patch (cosmetic): renames misspelled card/standee Nicknames to canonical (Muq'Tovor etc., S7)
  fix_pack_card_ids.py             # Mod-side patch: renumbers the 28 v14.2.2 Reinforcement Pack cards to sheets 900-927 / CardIDs 90000-92700 (13 author ids collide with existing cards; keyed by FaceURL; MUST run before build_card_id_map.py) (S34)
  fix_stray_zero_scale_object.py   # Mod-side patch: removes the scriptless zero-scale model 655050 that goes NaN on macOS and makes every click raycast miss (2026-12-05)
  fix_table_render_artifacts.py    # Mod-side patch: hides the Kraken Table legs and the centre Board Cabinet's parts that draw over the mat on macOS (2026-12-05)
  fix_aura_script_write.py         # Mod-side patch: removes the nested setLuaScript from standee / husk auras, which Tabletop Simulator 2.0 stops the Global script for (2026-12-15)
  sync_save_xmlui.py               # Copies the mod's top-level XmlUI into the save (build_lua.py never touches XmlUI) (S20)

spec/                              # busted test specs (mirrors lua/ structure)
  tts_mock.lua                     # Shared TTS API mock layer (loaded before every spec)
  *_spec.lua                       # Test files: lua/state.lua → spec/state_spec.lua
```
