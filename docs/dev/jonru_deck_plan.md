# Mad Jonru, Starving Maw deck: build plan

Written 2026-12-08 from a read-only planning pass (nothing was run). Line numbers move, so search for the names.
Each stage confirms what it uses and corrects this page. It follows [nartak_deck_plan.md](nartak_deck_plan.md) and
the "Adding a Seeker deck" checklist in [adding_cards.md](adding_cards.md). Card texts:
[new_seeker_decks_scope.md](new_seeker_decks_scope.md). Rule sources in order: printed card, FAQ (July 2026),
rulebook (through `docs/reference/game_rules.md`), the owner's past rulings, judgment.

## What the planning pass found about the code

1. **Arcane Precision is +X Accuracy on all three cards** (Thaumite Mercenary, Myrkosian Magnifier, Alekia). The
   engine gives +X Range (`lua/effects/stat_mods.lua`, `{ stat = "rng", amount = "spells_in_owner_discard" }`).
   `new_seeker_decks_scope.md` line 72 says the older faces print Range; that note is wrong. Settled 2026-12-08:
   Thaumite Mercenary's card face shows the Accuracy icon and heraldhelper.com gives "+X Accuracy" for both older
   cards. Stage 0 changes all three.
2. **Death's Whisper may never be registered in a live game (not confirmed).** `Legacies._register_deaths_whisper`
   is reached only through `Legacies.register`, called by `EffectRegistry._dispatch_legacy_skill` over a legacy
   card's own skills; no legacy prints Death's Whisper (In'Gor prints it as a Seeker skill). Every spec registers
   it by hand. If so, In'Gor's Death's Whisper does nothing in real play today. Stage 5 checks it live first.
3. **Undertaker is built but the bot ignores its discount** (`lua/bridge.lua` `_effective_unit_cost`; the bot's
   deploy planner uses printed costs).
4. **Aura of Fear ignores its level** (`templates.lua` has `value = -2`; level 3 sits under `levels_unsupported`).
   Fixed in stage 1 (S211): `per_level = true, negate = true`; the agent view's `AB.stat_auras` reads it too.
5. **The activation-start swift step does not ask bots** (`SpellsSwift.offer_activation_start_swifts`); Lobotomy
   needs it. Stage 10 (S222) did not use that step: it skips reaction-only cards, and Lobotomy is one. The
   `enemy_activation_start` window now runs a second, any-seat pass instead (see Lobotomy below).
6. **Single Minded has never been on an item** (only on the unit Uncaged Experiment).
7. The local mod save already has box `ec27f7` on DeckIDs 92800-92831 (`fix_pack_card_ids.py` applied).
8. There is no word-for-word rulebook under `docs/`; `docs/reference/faq_july2026.md` is word for word.

## The deck

Counts are from the box's Deck in the mod save (32 DeckIDs 92800-92831, named in
`lua/card_id_map_overrides.lua`); 16 standees named after their cards; terrain 5 x Deathshroud Mire (the same five
tokens as Vorendal's). All 17 rows were in `data/card_database.json` marked `"unsupported": true`; since S224 none
is (CARD_DB 246, SKILL_DB 153). **Before
building, cross-check every row with `scripts/crosscheck_cards.py` and the card faces.**

| Card | Type, rank | Cost | ACC POW RNG SPD DEF HP | # | Skills / text |
|---|---|---|---|---|---|
| Mad Jonru, Starving Maw | Seeker, legendary | 10 | 3, 5/3, 0, 5, 12, 18 | Seeker | **Graft (1AP):** Banish a unit from your hand or discard pile and choose one of its abilities or stats. If you do, another ally you own within 3" performs an action of up to 1AP using the chosen ability or stat. **Necrophage:** Whenever this unit activates, you may banish a unit from any discard pile. This unit gains all the abilities of the banished unit until the end of its activation. |
| Malwat Cauldron | Legacy | echo 20 | - | legacy | **Feverish Study:** During the refresh phase, draw an extra card. If you have 2 or less units in your discard pile, discard a card. **Salvage the Flesh:** During the action phase, whenever you banish one or more cards, an ally you own recovers 2 health. |
| Abyssal Hybrid | Unit, basic | 4 | 1, 3/1, 0, 5, 8, 12 | 3 | Invigorated 1: While this unit's health is greater than half its HP, it gets +1 POW. Energy Drain 2. |
| Chimer Fleshgrafter | Unit, elite | 5 | 2, 3/1, 3, 6, 12, 10 | 2 | Graft. Essence Binder 2: Whenever an enemy is defeated during this unit's activation, you gain 2 echo. |
| Experiment 2, Alekia | Unit, unique | 8 | 2, 5/2, 10, 7, 12, 12 | 1 | Transmuter: Once per activation, whenever this unit defeats an enemy, you may draw a card. If you do, you may play an extra channel this activation. Arcane Precision. Flying. |
| Corpseleech | Unit, basic | 2 | 1, 3/1, 0, 6, 10, 7 | 3 | Mind Drain 2: Whenever an enemy engaged with this unit activates, its owner discards the top two cards of their deck. If a spell was discarded this way, they lose 2 echo. |
| Preserved Atrocity | Unit, elite | 6 | 2, 6/3, 0, 6, 13, 18 | 2 | Drained: This unit is deployed exhausted. |
| Epitaph Librarian | Unit, unique | 7 | 3, 4/2, 8, 4, 12, 16 | 1 | Reclaim Spell: Whenever an enemy is defeated during this unit's activation, you may play a basic or elite spell from its owner's discard pile. If you do, banish that spell after resolving its effects. Death's Whisper. |
| Jonru's Collector | Unit, basic | 3 | 2, 3/1, 0, 6, 11, 12 | 3 | Undertaker 2. Echoing 2: During the action phase, whenever this unit is defeated or banished, you gain 2 echo. |
| Liastrum Mindcage | Item, elite | 2 | - | 2 | Single Minded: During this unit's activation, it can only perform either move or attack actions. It may perform a free action of that kind. |
| Tormented Head | Item, unique | 2 | - | 1 | Aura of Fear 3: While enemies are within 6", they get -3 Accuracy. Unnerve 2: Whenever a graze is scored against this unit, the attacker's owner discards the top two cards from their deck. |
| Chimer Improvement | Swift, basic | 3 | - | 3 | Choose one: During this activation, an ally gains Resistance 2 / an ally gains Berserk 2. |
| Lobotomy | Swift, elite | 3 | - | 2 | As a player chooses a unit to activate but before that unit is activated, choose a non-Seeker enemy. That enemy loses all abilities until the end of the activation. |
| Body Harvest | Swift, basic | 2 | - | 3 | Banish a unit that has been defeated this activation from your discard pile. If you do, you may search your deck for a unit of its rank or that shares one of its abilities. If you do, you may reveal it and add it to your hand, then shuffle your deck. |
| Whispers from the Epitaph | Channel, elite | 3 | - | 2 | Choose one (X is the number of cards in your discard pile): Look at the top X cards from your deck, add one to your hand and shuffle the rest into your deck / An opponent reveals X cards from their hand; you may choose one of the revealed cards for them to discard. |
| Expropriate | Swift, unique | 5 | - | 1 | As a spell is played, banish a card of its rank from your discard pile. If you do, cancel that spell, then you may play that spell without spending echo. |
| Jonru's Mastercraft | Channel, unique | 3 | - | 1 | Choose an ally you own and any number of other allies you own within 3" of it. Defeat those allies and search your deck for a unit that costs up to the total cost of the allies defeated this way. If you do, play it without spending echo and deploy it in the first chosen unit's place equipped with any attachments that unit had. Shuffle your deck. |

Deck of 30 = 3+2+1+3+2+1+3+2+1+3+2+3+2+1+1. When all is built: `CARD_DB` 246, `SKILL_DB` 153 (10 new skills).

## Each skill and effect

| Skill / effect | Status | Where / closest precedent |
|---|---|---|
| Necrophage | exists | `lua/effects/necrophage.lua`. New: its banish must call the banish seam (stage 3). |
| Graft | new (L) | `APSkills.DEFINITIONS` with `slots` (Discharge Spell shape); `ap_action` grant (Adrenaline Rush) driven at once (`Phases._run_granted_ap_action`); ability lease as Soul Tethering / Necrophage `grant_skill`; stat use as Spirit Master's stat forwarding; fixed-action flags as For Hate's Sake. |
| Energy Drain 2, Essence Binder 2, Flying, Undertaker 2 | exist | Templates / `BUILTIN_SKILLS` / `bridge.lua`. |
| Invigorated 1 | new (S) | `StatMods.DEFINITIONS`, new condition `own_above_half_hp`, the complement of Berserk's. |
| Transmuter | new (S-M) | Templates `on_kill` (Reap); draw offer as Stone's Dominance; extra channel near `Spells.extra_channel_holds`. |
| Arcane Precision | exists as +RNG | stage 0. |
| Mind Drain 2 | new (M) | Templates `on_activate_aura` with `check = "engaged"` (Dire); mill as Salvage's (`pack_spells_b.lua`, `Phases.mirror_deck_takes_no_shuffle`, fires `on_card_discarded`). |
| Drained | new (S-M) | every unit constructor sets `exhausted = false`: `Bridge.stage_unit`, `Bridge.deploy_unit`, `Spells._deploy_unit`, `skills.lua`, `ConvokeFallen.deploy_in_place`. One predicate plus a census spec. |
| Reclaim Spell | new (L) | trigger: Essence Binder's gate; cast: Spell Plunder crossed with Runefold Acquisition's paid door. |
| Death's Whisper | exists; registration in doubt | see finding 2. |
| Echoing 2 | new (M) | defeat half: Templates `on_defeat` (Jinx shape); banish half: a listener on the banish seam keyed by `CARD_DB` skills. |
| Single Minded on an item | exists | needs an `ITEM_ROLES` row and an s96 row. |
| Aura of Fear 3 | partly | make the value per level; move the level-3 text; `AB.stat_auras` reads `def.value`. |
| Unnerve 2 | new (S) | Templates `on_attack_resolved`, defender side, `graze_against` (Riposte's trigger), mill. |
| Feverish Study | new (M) | `Phases._do_refresh` draws synchronously then starts the bid; discard prompt as `jinx_discard`. |
| Salvage the Flesh | new (M) | listener on the banish seam; queued offer like Stone's Dominance's draw; legacy read through `State._legacy_effects`. |
| Chimer Improvement | new (S) | proactive swift (Ritual of the Bloodfruit route); `mode` slot; skill grant on an activation-effect record. |
| Lobotomy | new (L) | stash and restore from Soul Mimicry, widened to granted skills; `enemy_activation_start` plus `SpellsSwift.ACTIVATION_START_SWIFTS`. |
| Body Harvest | new (M) | slot 1 as Death Undone (`act.defeated_allies`); slot 2 a deck `card_name` slot (Convoke) filtered on `answers`. |
| Whispers from the Epitaph | new (M) | mode 1 = Hunter's Sense with X; mode 2 needs a new decision type for the opponent's reveal (Enforce Balance shape). |
| Expropriate | new (L) | `spell_play` window (`counter_spell`); discard slot filtered on the trigger's rank; replay through stage 5's door; a cancel-then-continue seam is new. |
| Jonru's Mastercraft | new (M-L) | Triumph Over Weakness (`opts.successor`, `ConvokeFallen.deploy_in_place` with `source = "deck"`); multi-unit slot; deck slot as Convoke. |

## Design notes

**Banish seam (stage 3).** `Spells.note_banished(by_pk, cards, opts)` fires `on_cards_banished { by, owner, cards,
from, source, phase }`, called at every banish write: `combat.lua` (Reaper's Edge), `necrophage.lua`, `skills.lua`
(Spell Recall), `spells.lua` (Consume Carcass, Choice of Brutality, Deadly Bargain, Spell Plunder's and Runefold's
`_take_plundered_back` and the reload settle), `legacies.lua` (Runefold Acquisition), `bidding.lua` (bids: exempt,
never in the action phase). Guard with a source census like `s198`: every `table.insert(<...>.banish` in `lua/**`
has a `note_banished` in the same function or is on an exempt list.

**Mill helper (stage 1, built).** `Templates.mill(pk, n, source, on_done)`: takes `min(n, #deck)` through
`Phases.mirror_deck_takes_no_shuffle` to the discard, fires `on_card_discarded` per card; `on_done(names)` gets the
cards that left (once); it returns the cards taken off the deck at once (the physical mirror may finish later).

**Drained (stage 2, built).** `Bridge.deploys_exhausted(card_name)` (in bridge.lua, not spells.lua: every
constructor already calls `Bridge._map_card_stats`, so no load-order guard is needed) reads `CARD_DB` skills, ORed
into each constructor. `Bridge.place_unit` marks the model; the summon paths' standee claim syncs the mark from the
flag. `ConvokeFallen.deploy_in_place` goes through `Spells._deploy_unit`, so it needs no edit of its own.

**Graft (stage 6).** Four slots: pile (hand / discard, only when it holds a unit card); the unit card; what to use
(a printed AP ability of at most 1 AP that `APSkills.grant_refusal` accepts, any passive, or a stat: ACC, POW, RNG,
SPD); the ally (another unit the seat owns within 3" with line of effect that can take such an action).
`can_use_skill` refuses Graft when no walk can finish. As built (S216): the resolver banishes the card through
`State.banish_cards` (the seam reports it), then inserts a plain grant entry with `door = "graft"` and drives it at
once: a stat is `entry.stat_lease = { stat, value | hit, graze }`, read by `Combat.stat_lease` inside
`Combat.effective_stat` (it replaces the printed value before the modifier pipeline; not an `on_compute_stat`
handler), with an `attack` grant (ACC / POW; RNG a ranged one) or a `move` grant (SPD); an AP ability is an
`ap_action` grant lending the skill (`entry.lent_skill`, run through `Phases._prompt_mirrored_skill`); a passive is
granted to the ally with source id `graft:<uid>:<skill>` and an activation-effect record `graft_passive` that owns
only the ungrant, on an `ap_action` grant of 1 AP. `APSkills.graft_end` ends the lease (`entry.lease_done`) and the
passive when the action closes; the activation's end and its abandon routes end them too, and a reload ends any
Graft the save caught open (`APSkills.graft_settle_after_load`). Slot-walk and charge skills cannot be the grafted
action (GR-a).

**Lobotomy (stage 10, built in S222).** As built: no stash. A mark on the unit (`abilities_lost`, saved with it) is
the one predicate (`EffectRegistry.abilities_lost`); `EffectRegistry.lose_abilities` drops every registry entry of
the unit (Max Health through the normal HP sync, which can defeat it) and `register` refuses the unit while it is
marked, so later grants and equips are lost too; `EffectRegistry.restore_abilities` rebuilds everything from the
unit's own list at `on_activation_end` or on abandon. `frenzied_must_charge` is cleared when the target is the
active unit. Timing: `SpellsSwift._activation_start_window` asks the activating unit's opponent (the printed pass),
then its owner (the any-seat pass); both seats use the ordinary swift prompt and the bot's reaction chooser.
`ACTIVATION_START_SWIFTS` was not used.

**Whispers from the Epitaph (stage 9, built in S221).** Mode 1 reuses Hunter's Sense's helpers with X; mode 2 uses
the generic `ability_choice` (one prompt per card at the opponent, then the caster's optional discard prompt), not a
new decision type.

**Expropriate (stage 11, built in S223).** The resolver banishes the card and marks the window's context
(`_expropriated`); the reactive door reports the cancel off that mark. The resolver queues an after-cancel step
(`Spells.queue_after_cancel`); each cast door runs it (`Spells.run_after_cancel`) once the cancelled card is in its
pile: the channel and proactive swift doors when the caster owns the card, the reactive door for a cancelled
reaction, else `Spells.cast_from_discard` and Spell Plunder after sending the card home. The step
(`Spells.AFTER_CANCEL.expropriate`) raises an `ability_choice` and replays through stage 5's door with
`JonruSpells.REPLAY_OPTS`: `{ free = true, extra_channel = true, grant_extra = true, any_rank = true, banish_after =
false }` (`grant_extra` raises RB p14's extra channel; `banish_after = false` opens a nested record with
`discard_home`, so a reload sends the card home).

**Jonru's Mastercraft (stage 12, built in S224).** Four slots: the first ally (Triumph's refusal), "alone" / "more"
(skipped with no ally in range), the other allies (a multi pick within 3" with line of effect), the deck pick (cap =
the chosen allies' printed costs). The resolver defeats the others one at a time, then the first ally with Triumph's
successor (`ConvokeFallen.deploy_in_place`, `source = "deck"`), re-reading range and cap; the deck is always shuffled.
Second fix pass: the deck pick no longer rides the counters' window. Every cast door hands that window
`Spells.public_targets(targets)` (card names read `Spells.HIDDEN_CARD`), because the window's context becomes the
opponent's own decision context and its reply's frame, which the agent snapshot ships (F-A; Triumph's hand card and
every deck / hand / peek card slot had the same leak).

**Live check of a Heart carrier (second fix pass, F-D).** A relic carrier's defeat returns the relic only when a husk
is free: `Endgame.spawn_husk` refuses when the tray is full and every husk is on the board, and then neither deck
moves (the S45 abort arm: the card stays at the dock anchor, "Husk spawn aborted"). A seeding that takes a relic out
of the relic deck by hand without claiming a husk leaves all four husks on the board, so the relic is "lost" for a
Heart carrier and any other carrier alike (`spec/s220_everlasting_heart_defeat_spec.lua`, "F-D"). Seed a carrier
through `Endgame.claim_relic` (it removes the husk), or free one with `Endgame.remove_husk` when taking the card.

**Deck wiring (stage 13, built in S225, 2026-12-09).** `SEEKER_LIST` row `jonru` after `londriel` (panel 646 high:
12 seekers in five groups need 643); `seeker_decks.lua` regenerated (only the jonru block added; the box's 32 ids
92800-92831 resolve to the 17 cards in the bag's counts; 16 models, scaleX 2.4 Jonru and the Librarian, 1.8 the
Atrocity, 1.2 the rest); terrain borrowed from Vorendal (`Game.TERRAIN_STAND_INS`, the same five Deathshroud Mire
tokens in the mod JSON) until the live capture (`capture_terrain_fixture.py` pairs jonru with vorendal); connector
`session.SEEKERS`, `decks.jonru`, `COMBOS["jonru"]`, DECKS.md. The harness's use counters now book deploys and
equips. Headless matches (bot_match.py, Jonru on side A against jonru, vorendal, nartak, polinore, thundersteps): the
reference runs, after the fix below, are Easy 24 games (Jonru 10 wins) and Normal 24 games (11 wins), with no stall,
error or timeout; before the fix, Easy 16 games (6 wins) and Normal 16 games (5 wins) were run, and the stall was found
in a separate probe run. Every card was played at Normal except
Expropriate (held only against spells under its cost-4 threshold: a bot-judgement matter, not a wiring gap). The
matches found one bug: a bot seat stuck on Whispers' reveal prompts (the bot's question key could not tell the
back-to-back reveals apart; fixed in `lua/bot.lua`, `spec/s225_jonru_deck_spec.lua` W1-W2). Owed live: a game started
from the menu with Mad Jonru, and the terrain capture.

**Feverish Study (stage 7).** Per-seat draw count `CARDS_DRAWN_PER_REFRESH + Legacies.extra_refresh_draws(pk)`;
the both-short precheck uses each seat's own count; after the draws each seat that owes the discard is marked
(`State.players[pk].feverish_discard_owed`, saved with the seat; `Legacies.feverish_mark_discards`) and
`Legacies.drain_feverish_discards` raises `jinx_discard` prompts (initiative seat first), then the bid. A reload
re-raises the prompt (Flow class A). The agent view's deck clock reads the same per-seat count (`AB.refresh_need`).

**Decision types.** None new: the planned `reveal_cards` was not needed (stage 9 reuses `ability_choice`).
Reused: `ability_choice`, `jinx_discard`, the slot walk, `proactive_swift_window`, `action_granted_*`.

## Stages

Every card stage edits the same hubs (both data files, `lua/cards.lua`, `cards_spec`, `validation_spec`, `s35`,
`test_harness.lua`, `registry.lua`, `bot.lua`), so the chain is serial. A card is unmarked in the stage that
finishes its last skill. Each stage also moves `s197` off any card it unmarks (it names Lobotomy, Malwat Cauldron,
Corpseleech; after the last it needs a synthetic id -- done in S224: ids 99224 / 99225, mapped in the spec), and updates `PP.SKILL_TAGS`, `s104` counts and
`card_effect_tags.json` cards. Spec numbers start at s211.

| # | Stage | Cards unmarked | Tests first | Live probe |
|---|---|---|---|---|
| 0 | Arcane Precision to ACC | none | Thaumite ACC 3 + X with RNG 0 and no ranged eligibility; Magnifier bearer's ACC rises, RNG unchanged; X counts only channel and swift cards in the controller's discard; two sources give +X once. Places: `stat_mods.lua`, taxonomy text, `bot.lua` `ITEM_ROLES` ("ranged" to "attack"), `s75_p1` (AP1-AP9), `s96` Magnifier row, re-run `s56_ca38`, `s74_necrophage`, `s75_p2`, `s75_f2`, `s88`; docs `driving_the_game.md`, `unit_roles.md`, scope doc line 72 | Thaumite with two spells in the discard shows ACC 5 and no ranged buttons |
| 1 | Items | Liastrum Mindcage, Tormented Head | Vorendal still -2, Head -3, both give -3 once; Unnerve on a graze (melee and ranged), not on a hit or critical graze, on a prevented graze too; 1-card and 0-card deck; `on_card_discarded` fires; Single Minded from an item | an enemy grazes the Head's bearer: two cards move deck to discard; HUD shows -3 ACC |
| 2 | Simple units | Corpseleech, Abyssal Hybrid, Preserved Atrocity | Mind Drain per Corpseleech; a milled spell loses 2 echo once, floor 0; Invigorated at 7/12 yes, 6/12 no; Drained at every constructor (census) | Corpseleech engaged, enemy activates: mill and echo loss; an Atrocity lands exhausted |
| 3 | Banish seam + Echoing | Jonru's Collector | each site fires once with the right `by` / `from`; bids do not count; Echoing: defeat +2, banished from a pile +2 to its owner, Reaper's Edge +2 once, refresh phase none | Barrow Defiler's Necrophage banishes a Collector: +2 echo |
| 4 | Alekia | Experiment 2, Alekia | attack kill offers, spell kill does not; once per activation; decline gives no extra channel; with Dual Spell; empty deck no offer | Alekia shoots an enemy dead: draw prompt, then a second channel is accepted |
| 5 | Librarian | Epitaph Librarian | check Death's Whisper registration first; offer only with the Librarian active; basic / elite non-reaction spells; paid; ignores the channel limit; banished after resolving; cancelled stays in discard | cast an enemy's spell from their discard; it lands in their banish pile; In'Gor's Death's Whisper still prompts |
| 6 | Graft | Chimer Fleshgrafter, Mad Jonru | hand vs discard; seam fires; each stat reaches the action; an AP ability as the action; a passive on an attack; refused kinds; 3" with line of effect; record dropped on close, defeat, reload | Jonru grafts Atrocity's POW onto a Corpseleech attack |
| 7 | Legacy | Malwat Cauldron | Feverish: 3 cards; mandatory discard at 2 or fewer units; reload re-raises. Salvage: one heal per banish event, action phase only, own banishes only | Jonru game: 20 echo; round 2 draws 3 then the discard prompt; a Necrophage banish heals |
| 8 | Two swifts | Chimer Improvement, Body Harvest | new `lua/effects/jonru_spells.lua`; each mode; Body Harvest only this activation's own defeats, rank or shared ability, reveal public | Body Harvest pulls a same-rank unit |
| 9 | Whispers (built, S221) | Whispers from the Epitaph | X at resolution without itself; X = 0; mode 2 opponent picks, caster may decline; hidden information | both modes against a bot hand |
| 10 | Lobotomy (built, S222) | Lobotomy | every `has_skill` reader agrees (census); item skills off and back; Max Health loss can defeat; Spell Immunity; reload rebuilds | cast on Vorendal as it activates: no aura |
| 11 | Expropriate (built, S223) | Expropriate | needs a same-rank card; banish then cancel; free replay with new targets; a channel replay in the enemy's activation; reaction-only swift not replayable | expropriate a bot's channel and replay it |
| 12 | Mastercraft (built, S224) | Jonru's Mastercraft | real defeats (mastery per ally); cancelled defeats nothing; cap = sum of printed costs; first ally's kit moves; Drained successor exhausted; always shuffle | trade two Collectors for an Atrocity |
| 13 | Deck wiring (built, S225) | none | the checklist: `SEEKER_LIST` row `{ key = "jonru", name = "Mad Jonru, Starving Maw", faction = "spheres", guid = "ec27f7" }` after `londriel`; panel height; `gen_seeker_decks.py`; terrain stand-in `vorendal` then live capture; `session.py`, `decks.jonru`, `COMBOS`, DECKS.md; s87 at 12 decks; headless matches | a game started with Mad Jonru from the menu |

Pairs that may share a build agent: 1 + 2, and 8 + 9. Stage 3 must come before 5, 6, 7, 8, 11, 12. Stage 5's
door before 11.

## Rulings proposed (builder's; the owner may overturn)

| # | Card | Ruling | Rests on | Sure? |
|---|---|---|---|---|
| 1 | Arcane Precision | +X Accuracy on all three cards | card face, second source | yes |
| 2 | Graft | Stats that can be chosen: ACC, POW (both numbers), RNG, SPD; not DEF or HP | "action using the stat" | fairly |
| 3 | Graft | An AP ability of at most 1 AP: that ability. A passive: any action of at most 1 AP with it. SPD: a move. ACC / POW / RNG: an attack | text; engine grant rule | **least sure** |
| 4 | Graft | The stat replaces the ally's printed value for that action; modifiers still apply | Spirit Master FAQ | fairly |
| 5 | Graft | Another ally the seat owns, within 3" with line of effect; exhausted allowed | FAQ Entrap the Mind; glossary "Extra action" | yes |
| 6 | Graft / Necrophage | Their banishes trigger Salvage and Echoing | text | yes |
| 7 | Transmuter | "This unit defeats" = its attack or ability damage, never a spell | FAQ Reaper's Edge | yes |
| 8 | Transmuter | The extra channel does not count against the limit; own activation only | rulebook "Extra Channels"; judgment | **least sure** |
| 9 | Invigorated | health > floor(HP/2), the complement of Berserk | text | yes |
| 10 | Drained | Every deploy, spell deploys included | text | yes |
| 11 | Mind Drain | Each Corpseleech triggers; a short deck discards what it has; one or more spells lose 2 echo once | FAQ Dire, Noxious Fumes | fairly |
| 12 | Unnerve | Graze only, not a critical graze; a prevented graze counts | owner's Riposte ruling 2026-11-17 | fairly |
| 12b | Unnerve | A graze that defeats the bearer still discards (once) | **owner's ruling 2026-12-08**: no "after the damage resolves" clause (Riposte has one) | yes |
| 13 | Aura of Fear 3 | With Vorendal's 2 the highest applies once (-3) | same ability twice | yes |
| 14 | Echoing | A banish from any zone in the action phase counts, for the card's owner; defeat plus banish gives 2 once | the deck calls a card in a pile "a unit" | **least sure** |
| 15 | Salvage the Flesh | The seat whose effect banishes; one heal per event; any owned ally; bids never count | text | fairly |
| 16 | Feverish Study | The extra card is a draw (a deck that cannot supply 3 loses); the discard is mandatory, owner chooses | rulebook refresh step; FAQ Enforce Balance | **least sure** |
| 17 | Reclaim Spell | Paid; basic / elite, not a reaction-only swift; ignores the one-channel limit; banished to its owner's banish pile; a cancelled one stays in the discard | FAQ Runefold, Ring of Time | fairly |
| 18 | Chimer Improvement | Proactive swift at quiet points; "an ally" includes a controlled unit | Ritual of the Bloodfruit | fairly |
| 19 | Lobotomy | Any player's activation; any non-Seeker enemy, not only the active unit | text "a player" | **least sure** |
| 20 | Lobotomy | Loses every named ability (printed, item, relic-named, granted); unnamed relic effects stay; Max Health loss may defeat; abilities gained later are kept (overruled by the stage 9-10 brief: they are lost too) | FAQ (relic effects, stat keywords, Caldera's Fist) | **least sure** |
| 21 | Lobotomy | Spell Immunity may ignore it | glossary | yes |
| 22 | Expropriate | Only an opponent's spell; replay optional, free, by the Expropriate seat with its own targets; card returns to its owner's discard; a reaction-only swift is cancelled but not replayed; any rank replayed (built S223; the rest in docs/decisions.md "Mad Jonru deck stages 11-12") | stage 9 cancel ruling; Spell Plunder | **least sure** |
| 23 | Whispers | X at resolution, itself not counted; the opponent chooses what to reveal; revealed cards are public | FAQ Enforce Balance | fairly |
| 24 | Body Harvest | Your own unit cards defeated this activation; same rank or a shared printed ability name; a search always shuffles | Death Undone | fairly |
| 25 | Mastercraft | Any owned ally, the Seeker included, first or other (fix round: the text excludes nobody; a defeated Seeker goes to its Seeker zone and the opponent gains its cost); others within 3" with line of effect; real defeats; cap = sum of printed costs; first ally's kit moves (built S224) | Triumph ruling; FAQ Corpse Explosion | fairly |

## Risks

- Lobotomy is the deepest change. As built (S222) it uses no stash: a saved mark on the unit is the one predicate,
  the registry entries are dropped and rebuilt from the unit's own list, and the restore runs first at the
  activation's end (before Soul Mimicry's restore and the other handlers that read abilities). Lent and granted
  abilities (Arcane Mirroring, Graft) are refused during the loss.
- Expropriate adds a hook after the cancel in every cast door; nested counter windows deepen the stack.
- Graft is a new shape (a leased ability or stat for one granted action driven at once); the bot has no planner.
- The banish seam is a census: a future site that forgets the call silently drops Salvage and Echoing.
- The refresh phase becomes asynchronous (Feverish Study): reload and both-short endgame paths.
- Deck search and mills against the physical mirror (`Phases.shuffle_deck_if_synced` refuses a desynced deck).
- Hidden information: Whispers' reveal; Graft's hand banish; Mastercraft's deck pick named at cast.
- Several defeats in one resolver (Mastercraft): the successor rides only the first ally's defeat.
- The bot: one-spell-per-activation habit, ignores Undertaker. Each stage added the minimum (S223: Expropriate on a
  spell of cost 4 or more and its replay; S224: Mastercraft on damaged or cheap allies).
