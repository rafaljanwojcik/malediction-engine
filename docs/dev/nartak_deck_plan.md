# Nar'Tak Bluebane deck: build plan

Written 2026-12-07 from a read-only planning pass over `main` at `3cb6611`. Line numbers are from that commit and
move; names are what to search for. Nothing here was executed: each stage confirms what it uses and corrects this
page. General rules for adding a card: [adding_cards.md](adding_cards.md). Card texts:
[new_seeker_decks_scope.md](new_seeker_decks_scope.md).

Owner's instructions for this work (2026-12-07): build both decks to completion, playtest with Normal bots, then
play against Hard; fix bugs found on the way; rule questions are settled by card text, then FAQ, then rulebook,
then the builder's judgment, asking the owner only when unsure; one Workshop upload after both decks, after the
owner's own hot-seat game.

## What the planning pass corrected

- **Quicken exists.** `def.quicken = { condition = ... }` on Consume Carcass and Ravenous Swarm
  (`lua/effects/spells.lua`), `Spells.quicken_holds`, `Spells._register_quicken_tracking`, and
  `SpellsSwift.proactive_window_swifts` offers a quickened channel to the non-active seat. For Hate's Sake needs one
  new condition and one tracking flag.
- **Spell cost has one seam in three parts.** `Spells.get_echo_cost` (Arcane, Spell Focus, X-cost, free-cast flag);
  `Spells.pay_cast_cost` = stage 1 `Spells.offer_catalyst` (optional reduction prompts, committed only when the
  cast pays) then stage 2 `_pay_cast_cost_core`; affordability is `Spells.cast_cost_affordable` and
  `Spells.catalyst_min_cost`. All three cast doors use it.
- **Fervor's limit** was hard-coded in `lua/effects/skills.lua` (`echo_max = 2`, read in two more places) and in
  `lua/bot.lua` (two places); the resolver ignored its level argument. Stage 3 made it the level
  (`APSkills.echo_max`).
- **Level texts held back** on the data branch under `levels_unsupported` (Fervor 1, Rend 4, Accuracy 1, Aura of
  Fear 3) must be moved into `levels` when their card is built.
- **A new decision type** costs about 11 edits in 5 files, not six places, and no tutorial lesson
  (`Tutorial.lesson_key` falls back to `"effect"`): `lua/flow.lua` (`Flow.CLASS`, label table); `lua/ui.lua` (show
  arm, `DECISION_BTN_CHOICES`, a show function, the owner-routed set for a prompt at the non-active seat);
  `lua/test_harness.lua` (render list); `lua/agent_view.lua` (`AB.CHOICE_CLASS`, label table, `AB.GIVE_UP_LAST`,
  usually `AB.CHOICE_INFO`); `lua/bot.lua` (default-answer table, a policy function, `Bot.SPECIFIC`);
  `spec/s81_bot_census_spec.lua` pins 96 types.
- **The equip-gate fence** (`spec/s56_ca38_equip_gate_spec.lua`) refuses a `BUILTIN_SKILLS` or
  `UNIMPLEMENTED_SKILLS` name printed on no `CARD_DB` card: a builtin entry and its card's unmark land together.
- **Speak no Evil's first sentence** is word for word that of Curse of Lethargy and Dreadheart's Presence, which
  use the existing window `enemy_activation_start`. No new swift window is needed for this deck.

## Design per mechanic

Sizes: S = data or under 30 lines; M = one handler plus wiring; L = a new seam across several files.

**Relentless (L)**, `BUILTIN_SKILLS`, read in the damage pipeline. Compute one flag at the top of
`Combat.apply_damage` (true when `context.source_unit_id` has Relentless), put it on the pipeline payload and on
both window contexts; each mitigating handler returns early on the flag. A blind skip of the pipeline is wrong: it
also carries increases (Empower Spell, Witchcraft, Frailty, Caldera's plus 2). Mitigation sites to cover:
- `lua/effects/templates.lua`: Resistance and Shielded; Guardian's Aegis aura; Phasing; Protection (absorb);
  `Templates.reduced_for` (the absorber's own reductions);
- `lua/effects/legacies.lua`: Andravon's Protection; Caldera's Fist (its minus 2 half only); Martyr's Vexillum;
- `lua/effects/spells_swift.lua`: wards (`prevent_damage`); Resonant Guard; Price of Devotion (also read in
  `lua/combat.lua`, outside the pipeline);
- `lua/actions.lua`: Rush of Salvation (absorb outside the pipeline);
- the `damage_about_to_be_dealt` swift window in `lua/combat.lua`, which would offer wards that cannot work.
Guard it with a census spec: fire the pipeline with the flag against a board holding every mitigator, assert the
amount never drops and no absorb is queued, so a new mitigator fails the spec. Attribution gaps to fix: Rend and
Devastate bonus damage and Dire and Noxious Fumes are applied with a nil context (no `source_unit_id`); check the
four attack paths that fire only `on_attack_outcome` (Trial of Stone, Rebounding Throw, Divine Retribution,
Tempest Scepter).

*As built (stage 1, 2026-12-07), corrections to the paragraph above:* the flag is `Combat.is_relentless(source,
target)` (a unit's damage to itself is excluded: Penance). `Templates.reduced_for` needs no gate: it runs only
inside a Protection absorb, which Relentless damage never reaches. Price of Devotion is gated in two places, neither
in `combat.lua`: the window does not offer it (`SpellsSwift.relentless_blocks`, read by `is_reaction_live`, which
also covers the wards and Rush of Salvation) and its resolver refuses a Relentless trigger. Rush of Salvation needed
the offer gate plus the absorber ignored at its three damage sites (`perform_attack`, `Actions.apply_attack_damage`,
the Rend / Devastate bonus in `templates.lua`). Wards and Resonant Guard return before their one-shot teardown, so
they stay armed. Caldera's Fist offers only its plus 2 against Relentless. Diehard (`floor_health`) is kept, like
Persist. Rend / Devastate now pass `{ source_unit_id = bearer }` (no `source`, so the attack-only readers are
unchanged); Trial of Stone's two swings now carry their swinger; Rebounding Throw, Divine Retribution and Tempest
Scepter already did. The census in `spec/s198_relentless_spec.lua` is a source census (every
`on_damage_about_to_be_dealt` registration in the shipped modules, classified) plus the board test.

*Fix round (2026-12-07):* the "dealt by this unit" ruling below (F2 + F3) replaced the reading that left Dire and
Noxious Fumes alone: Bombardment's splash, Dire, Noxious Fumes, Death Throes' sync arm and Trapjaw Chain now pass
`dealt_by = unit` (read only by Relentless; nothing else changes). Caldera's Fist no longer prompts the seat whose
unit suffers a Relentless hit. The bot's damage model (`bot.lua` `_defence`, `M5.kill_p`, Fang's read, the
Knockback pending-hit read, the Phasing tie-break) and the agent view (`AB.damage_mods(t, a)`, the odds lines)
read a Relentless attacker; tests in `spec/s198_relentless_bot_spec.lua`. The census is a source census with a
limit: registrations through a variable event name are pinned per file, and one split over lines or made through
an alias of `Events.on` is not seen (`docs/decisions.md`).

**Spotter (M to L)**, `BUILTIN_SKILLS`. Pinpoint is read in `lua/combat.lua` (ranged) and `lua/movement.lua`
(charge declaration), both passing `{ ignore_units = true }` to `Movement.has_los_to_base`. Add a helper such as
`Movement.spotter_covers(unit_id, target_id)` (a unit of the attacker's side with Spotter within 6 inches of the
target) and OR it into both reads. For the charge path add an `ignore_units` option to
`Movement.has_clear_charge_path` that skips the unit sweep but keeps husks and terrain (Flying's `fly` also skips
terrain, so it cannot be reused; Overrun's path is the closest precedent). The landing must still be free of
models. The memoised path predicates key on the exclude set and need care.

*As built (stage 6, 2026-12-08), corrections to the paragraph above:*
- **One read for both line-of-sight sites.** `Movement.los_opts_for(attacker, target)` returns
  `{ ignore_units = true }` for Pinpoint or a covering Spotter. `Combat.validate_attack_geometry` (ranged) and
  `Movement._validate_charge_raw` (the declaration) call it, so every composed reader inherits it: the attack
  buttons (`Phases._get_valid_attack_targets`), `Movement.validate_charge`, `charge_landing_point`,
  `charge_door_landing`, `Phases._charge_landing`, reactive charges, `Bot.legal_actions` and Shifting Winds.
- **`Movement.spotter_covers(attacker, target)`**: the target is an enemy of the attacker, and a unit of the
  attacker's owner with Spotter (itself included) at more than 0 health and not mid-defeat is within 6 inches of
  the target by rim distance AND in line of effect with it (`Movement.is_within`, the July rulebook p11 measurement
  rule, as Disruptor and Catalyst). Read at validation. Corrected in review: stage 6 first shipped plain distance
  (`Movement.is_within_distance`), on the premise that the units Spotter ignores would cut line of effect; units
  and husks never cut line of effect in this engine (only tall terrain does), so tall terrain between the
  Scenthound and the target now switches it off. Terrain is in the memo's board snapshot, so a wall placed while a
  memo is open is seen.
- **The path.** `has_clear_charge_path`'s `opts.ignore_units` skips the unit sweep only. In
  `validate_charge_destination` a walker covered by a Spotter passes it, and then clause 4 (until now flyers only)
  checks the landing against models and husks, the target excluded (clause 3 already allows up to 0.5 inches into
  the target). A plain move and Pinpoint's charge path are unchanged.
- **The memo was stale for in-place grants**, Pinpoint's included: `_board_same` compared only the identity of
  `EffectRegistry._effects`. `EffectRegistry._gen` is now bumped on every register and deregister, and the board
  snapshot compares it. (Fix round F4: the Spirit Master view first bumped it on the way in and out, flushing the
  whole memo twice per pair check; it now sets the memo aside while it is open and bumps nothing, since it puts the
  registry back exactly. `spec/s143_spirit_master_spec.lua` LOAN7 to LOAN9.)
- **Bot and agent.** No new kind: the legal list comes from the engine's doors. The fire-post planner
  (`PP.fire_post`) and the agent's `AB.los_blockers_tail` / `AB.own_line_block_stop` read `los_opts_for`.
  `PP.SKILL_TAGS.Spotter = "none"`; the Scenthound's job tags come from its stats (flanker, mobile, screen,
  cannot_claim from Clumsy). `PP.s177_charge_lines` still ignores Pinpoint and Spotter (a heuristic, left as is).

**Disruptor (M)**, `BUILTIN_SKILLS`, read in `Spells.get_echo_cost`, added before the free-cast override so a
free cast stays free and reducers apply to the raised price. Condition at the moment of pricing: a bearer the
caster does not own, and the active unit is that bearer or an enemy of the bearer within 3 inches. Check the doors
that price outside the seam (`legacies.lua` two sites, `pack_spells_a.lua` one).

*As built (stage 2, 2026-12-07), corrections to the paragraph above:* `Spells.disruptor_surcharge(player_key)`
returns the total and the bearers; `get_echo_cost` adds it right after the base / X price, before Arcane, Spell
Focus and the free-cast override. `get_echo_cost(player_key, card_name, x)` already had what it needs (the caster
is its first argument, the active unit is `State.current_activation`), so its signature and callers are unchanged.
The three "outside" sites are not outside the price: Liastrum Transmuter's `discounted_cost` and Runefold's
`_runefold_base_cost` (`legacies.lua`) and `PackSpellsA.ld_max_x` all price through `get_echo_cost` and so carry
the surcharge (Runefold: raised price + 1; Transmuter: raised price - 2). What was really outside it was a label:
the Transmuter prompt's HUD label used the printed cost minus 2 (already wrong under Arcane / Spell Focus); its
context now carries `prices` and `ui.lua` shows them. The 3 inches use `Movement.is_within`, which includes line
of effect (S121), as Catalyst's 6 do. The bot needs no change (every read passes the caster's seat and reads the
live activation); the agent view's `AB.spell_price` names "+ N Disruptor (unit)". No bot table row: the Charm is
decided by its first skill, Max Health ("guard"). Rulings in `docs/decisions.md`.

*Fix round (2026-12-07, independent review):* the bearer scan skips a unit whose `unit.skills` names no Disruptor
before any registry read (`Spells.disruptor_surcharge`; a registry counter was rejected: whole-table swaps of the
registry bypass it, and a stale zero would switch the skill off) and reads the level with
`EffectRegistry.own_skill_level` (no Spirit Master loan). `get_echo_cost` takes `opts.no_disruptor` for a free
Liastrum Decimation's X range. A human is told why a price rose: `Spells.disruptor_note` ("price 5: 2 + 3 from
Disruptor on Boneclaw Raider") in the channel refusal, "Spell failed" lines, the cast line in chat and the game log,
the reaction line and the Soul Sacrifice prompt; `Spells.disruptor_reason` on the two swift window prompts. The
agent view's Transmuter row, deck-end spell kills and swift offer rows read the engine's price.

**Syphon and Harvest (M together)**. Syphon in `BUILTIN_SKILLS`; Harvest on Warana's spell def (`harvest = 2`).
Generalise stage 1 of the cost seam: `Spells.offer_catalyst` becomes an ordered list of reducer offers (Catalyst
bearers, Syphon, each Warana in hand), keeping accept-then-commit so nothing is discarded when the cast is
refused. Widen `Spells.catalyst_min_cost` and `cast_cost_affordable`. The cast card is still in hand during the
offer: exclude one copy of it (`SpellsSwift.free_copies`). Discard through `Phases._discard_from_hand`. Bots are
offered only when `opts.bot_ask` is true.

*As built (stage 7, 2026-12-08), corrections to the paragraph above:* the offer is `Spells.offer_cost_reducers`
(`Spells.offer_catalyst` stays as its alias, so Liastrum Transmuter and Runefold Acquisition reach the new offers
with no change of call). The cast card is set aside by a plain multiset over the hand, not through
`SpellsSwift.free_copies` (that counts castable copies: it adds the held cards back and subtracts the frames on the
stack, neither of which is the question here). Runefold casts from the discard pile, so its door passes
`not_in_hand` and nothing is set aside. The prompt is the generic `optional_discard`, one per offer (Syphon's lists
the distinct cards; each Harvest offer lists the one copy). `catalyst_min_cost` and `cast_cost_affordable` take the
spell's name as a third argument; without it they count Catalyst only. `phases.lua` needed no change; `bot.lua`,
`test_harness.lua`, `registry.lua` and the connector's `core.py` did. A driven bot seat is offered only for its own
channel cast outside a window (the Catalyst gate).

*Stage 7 fix round (2026-12-08), after review:* (1) a card the spell itself takes from the hand (Chaotic Bargain's
discard, the unit of Dimension Breach and Answer the Call, Decree of Valcaris's replacement, Deadly Bargain's
Spirit) is never the reducer's discard: every door passes the cast's hand answers (`Spells.hand_reserved`) and the
offer leaves them out; before the answers are known, the affordability readers keep one more card out per hand slot
the seat cannot skip (`Spells.hand_slot_need`). `_hand_unit_affordable` now counts Syphon and Harvest with the
unit itself reserved. (2) Liastrum Transmuter and Runefold Acquisition no longer commit after the spell resolves:
they arm `Spells.commit_at_payment`, which runs when their free nested cast is paid (before it resolves), and is
disarmed on a refusal; a promised card missing at commit is said. (3) A bot seat's price counts a discard only where
the offer would ask it (`Spells.discards_offered_to`, shared by the offer and the readers; the Transmuter and
Runefold readers pass `bot_ask = false`), so a swift is no longer listed for it on a discard. (4) Discharge Spell
returns the discarded spell to the hand when the die prompt is refused. (5) `Bot.discharge_fodder` judges
"unaffordable" at the reducer-aware price. Guarded by `spec/s204_reducer_fix_spec.lua` and `spec/s204_karaa_bot_spec.lua` KB2.

**Spellbreaker (L), then Bloodboil (M)**. Spellbreaker in `Templates.DEFINITIONS` beside `interactive_overwatch`;
Bloodboil in `Legacies._handlers`. Today a play fires `on_spell_played` with a bare `Events.fire` (cannot suspend)
and then opens the `spell_play` swift window; a cancelled spell is spent with its echo. New seam: one async
function such as `Spells.spell_played_reactions(ctx, on_done)` called by the three cast doors (channel door in
`spells.lua`, reactive and proactive doors in `spells_swift.lua`) just before the `spell_play` window, returning
`{ cancelled }`; if cancelled the swift window is skipped. Decide whether Spell Recall (fires `on_spell_played`
itself, `skills.lua`) joins the seam. The granted attack is Overwatch's: `_overwatch_in_band` for "nearby or
within RNG", validate before exhausting, a temporary `pow_mod`, then `Actions._resolve_free_attack` with
`undeclared = true`; a ranged shot by an engaged holder gives free hits first. Overwatch hard-codes plus 2;
Spellbreaker reads its level. Bloodboil: once per enemy activation, a discard, an ally pick among those with a
valid melee attack on the active unit, then the same free attack (Dreadful Command is the legacy precedent).

*As built (stage 9, 2026-12-08), corrections to the paragraph above:* the seam is
`Spells.spell_played_reactions(ctx, on_done)` over the ordered list `Spells.SPELL_PLAYED_REACTIONS` (Spellbreaker
first; Bloodboil plugs in at stage 10). Each door passes `{ player_key, card_name, card_type, targets, door, cost,
async }`; a provider calls `done(nil)` or `done({ cancelled = true, by = ... })` exactly once (a second call is
ignored, a throw is reported and read as nil); the first cancel stops the walk and the door skips its counter window.
A sync caller (no callback) asks nothing: no production caller is sync. Spell Recall was first left out; the fix
round made it the fourth door (builder's ruling, `docs/decisions.md`: a recalled spell is played; still no counter
window; a cancel leaves the card in the discard it came from, not banished). An undriven bot seat is not asked (the
automatic decline). Spellbreaker installs nothing (`Templates.DEFINITIONS` type `spellbreaker`,
found by `EffectRegistry.has_skill`); `Templates.spellbreaker_offer` raises ONE `ability_choice` listing up to three
eligible Hunters and a decline, and re-offers the rest after a shot that does not hit. The roll is labelled
"Spellbreaker attack". Reload: class B, the cast in flight is lost (the spell-play window's precedent; a Flow notice
names it). Plan wrongs: `_once` in templates.lua drops its argument (a local one-shot is used); `_overwatch_in_band`
is a file local, so the provider sits in templates.lua below it. Rulings in `docs/decisions.md`.

*As built (stage 10, 2026-12-08), corrections to the paragraphs above:* Bloodboil is `Legacies.bloodboil_offer`, the
seam's second entry. Its `Legacies._handlers` entry registers nothing: the provider reads `State._legacy_effects`
(serialized). Stage 9's walk stopped on the first cancel, which would have hidden Bloodboil after a Spellbreaker hit
(builder's ruling: a cancelled spell still offers it), so an entry is now flagged `cancels` (Spellbreaker): after a
cancel the flagged entries are skipped and the others asked with `ctx.cancelled = true`; the result stays the first
cancel. The discard is the generic `optional_discard` (source "Bloodboil", marked `bloodboil`), not
`Phases._prompt_spell_target`; the ally pick (only with two or more allies) is an `ability_choice`. The attack is
`Actions._resolve_free_attack(..., "melee", { roll = { reason = "bloodboil" }, undeclared = true })`, labelled
"Bloodboil attack". Once per enemy activation is `current_activation.bloodboil_used[seat]`, set only by a discard.
Rulings in `docs/decisions.md`.

**For Hate's Sake (M)**. New quicken condition `opponent_channel_played`; record channels played per seat in
`_cast_after_payment`. Base effect is Valorous Command's `grant_attack`. The quickened mode needs a granted entry
limited to the active enemy with `allow_charge`; a fixed-target field on a granted entry is new
(`Phases._prompt_granted_attack` filters by `attack_type` only).
*As built (stage 13)*: the quickened mode is an `ap_action` entry (one action, 2 AP) flagged `attack_or_charge` with
`charge_target_id` = the active enemy, so one granted prompt offers both modes (an attack on any enemy, or an attack or
a charge on the active enemy) and no new decision type is needed. The record is `channels_played_by`
(`Spells.mark_channel_played`), written in `_cast_after_payment` and by Spell Recall; no channel reaches the
proactive swift door (s79 QK4'), and since review fix F1 its channel branch writes the record too. The grant is driven at once outside the
caster's activation (`Spells.drive_grant_if_out_of_turn`).

**Triumph Over Weakness (L)**. Target slots as Decree of Valcaris: a unit slot, then a `card_name` slot from the
hand with a cost filter. Defeat-then-deploy-in-place with the kit follows Convoke Fallen
(`lua/effects/convoke.lua`): deploy inside `Combat.process_defeat`'s after-defeat window, after mastery and
before the relic and discard sweep; equip first, unequip only on success; `Spells._deploy_unit`,
`Spells._snapshot_attachments`, `_reequip_snapshot`, `EffectRegistry.transfer_attachments`.
*As built (stage 14)*: Convoke's point / take / deploy / kit steps are one shared helper,
`ConvokeFallen.deploy_in_place` (source "deck" or "hand"); Triumph seeds its successor through
`Combat.process_defeat`'s new `opts.successor` (first in `in_place`), and a Mashr so replaced is not offered its own
Convoke Fallen. The replacement deploys refreshed. The ally may not be the caster's Seeker (the stage brief overrides
ruling 19's "a Seeker may be chosen").

*Review fixes (stages 13 and 14)*: (F0) a live In'Gor game ended Triumph at 9 echo, not 7: Chaotic Impulse (Effigy of
Chaos) discarded the revealed unit card and Cursed Resolve paid 2, which is correct; Triumph's own steps fire no
discard (pinned in `s209_triumph_spec`). (F1) the s79 QK4' fence now loads every spell file and counts three quickened
channels; the proactive swift door marks a channel played too. (F2) the asynchronous resolver is pinned with a Death's
Whisper prompt mid-defeat. (F3) a channel played by the non-active seat counts for it. (F4) Convoke Fallen is offered
when Triumph's replacement cannot take the place (card gone, no room): `can_take_place` on the successor, read by
`ConvokeFallen._seeded_taker`; the point is `ConvokeFallen.place_point`. (F5) the bot never trades a relic carrier for a
unit that cannot equip the relic, prefers whole-kit replacements and allies, and never trades its active unit while it
has AP. (F6) a reload during the defeat says the replacement stays in hand (`NartakSpells.reload_settle_notice`, from
Flow's defeat sweep). (F7) test gaps closed (the For Hate's Sake owner re-check, `can_charge`'s gates, Convoke's
`deploy_failed` shuffle). (F8) the replacement named at cast is shown to the opponent if the spell is cancelled:
recorded for the owner. Rulings in `docs/decisions.md`.

**Speak no Evil (M)**. Swift, `timing = { window = "enemy_activation_start" }`, resolver mirrors
`dreadheart_presence` (which sets `current_activation.cannot_attack`). Two new activation flags. "Cannot use
action abilities" gates `APSkills.can_use_skill`, `get_available_skills`, the granted AP door. "Spells cannot be
played" has no precedent: gate at the top of `Spells.can_play_spell`, in Spell Recall's own copy of the gate, and
in the reactive scan in `spells_swift.lua` (which does not call `can_play_spell` per card). The bot reads
`act.cannot_attack` in two places; add the same reads.

*As built (stage 12, 2026-12-08), corrections to the paragraph above:* one record, not two flags:
`current_activation.speak_no_evil = { unit_id, by }`, read only through `Spells.spell_ban()` (which also reads the
parent of a sub-activation) and `Spells.action_abilities_banned(uid)`. Gates: `Spells.can_play_spell` (after the
spell-type check, so every door that asks it inherits the ban: channel, swift wrapper, hand drop, quiet-point and step
lists, Echo of Sarstan, Liastrum Transmuter, Runefold's cast, the bot, the agent rows), the reactive scan (closes the
window before it scans a hand), Spell Recall's copy, `Legacies.get_runefold_spells`, `APSkills.can_use_skill` (so
`get_available_skills` and `Phases.usable_charge_skill` follow), `get_grantable_skills` and `use_skill_from_grant`.
Spell Immunity through `_ATTACKER_IMMUNE_EFFECTS` and `_affected_unit` (Curse of Lethargy's rows). The bot did not read
`cannot_attack` for this: it reads the same predicates, so nothing bot-side was needed for the ban itself. HUD: the
action menu's context carries `speak_no_evil` ("unit" or "spells") and the prompt line opens with a SPEAK NO EVIL
banner; the resolver prints a chat line. The bot casts it from a new `enemy_activation_start` branch of the reaction
policy (`Bot.speak_no_evil_worth`); the agent's hand rows give the reason and the menu carries `speak_no_evil`.

**Rushdown (M)**, `APSkills.DEFINITIONS`, `ap_cost = 2`. Reuse the charge flow (`Phases._action_charge_drag`,
`_action_charge_execute`, `_charge_run`) with a marker; on a hit bank one free melee attack and drain it through
Cleave's path (`Phases._drain_cleave_attacks`, decision `cleave_attack`) with a label option for its chat lines.

*As built (stage 4, 2026-12-08), corrections to the paragraph above:*
- **The definition has no resolver.** `Rushdown = { ap_cost = 2, effect = "rushdown", charge = true }`. The
  `charge` flag routes it to the charge door, so `APSkills.use_skill` refuses it before any AP is spent,
  `APSkills.grant_refusal` keeps it out of granted actions, and `APSkills.can_use_skill` adds the Charge toggle's own
  gate (`Combat.melee_eligibility`).
- **Two routes into one door.** The seat clicks the skills-panel button. `{ action = "skill", skill_name }` reaches
  `Phases._action_charge_skill`, which ARMS the next charge drag (`Phases._charge_skill_armed`, read only in charge
  mode through `Phases.armed_charge_skill`). The drag, which main.lua resolves as a plain `{ action = "charge",
  destination }`, then carries it. The bot and the agent send one answer instead: `{ action = "charge",
  destination, skill_name = "Rushdown" }`. In both cases `_action_charge_drag` / `_action_charge_execute` take
  `opts.skill_name`. After the AP spend, the arm is cleared, a line is printed and `on_skill_used` fires (the game
  log's "uses Rushdown on").
- **Gate.** In `_action_execute`, a skill verb naming a charge skill is gated as `"charge"`, so a Frenzied unit
  may use it and it discharges the duty. The Charge toggle (`onToggleChargeMode`) clears the arm, so it always
  means the plain Charge.
- **The bank.** `after_attack` in `_action_charge_execute` banks `free_melee_attack = true` with
  `free_melee_source = "Rushdown"`. It does so only on `APSkills.charge_skill_hit(result)`, on the same live
  activation, with the charger still on the table. This runs after the on_attack_resolved drain, so a Cleave earned
  by the charge attack is offered first. The drain reads the source for its lines and puts it on the prompt
  (`context.source`). The label is cleared when the grant is spent, in `Actions.use_free_melee_attack` and in
  `perform_attack`'s `cleave` consume.
- **Reload and undo** needed no code. `free_melee_source` rides on the serialized activation, and
  `Flow.reenter_from_state` re-drains a banked free attack (class A). A charge is never undoable.
- **HUD.** The skills panel lists "Rushdown (2 AP)" from `available_skills`, with no new element. The menu line
  reads "[RUSHDOWN — drag onto an enemy to charge] | " while the skill is armed (`context.charge_skill`). The extra
  attack prompt reads "Rushdown: <unit> may attack again — click a target (n) or Decline". Charge stays lit
  ("★ Charge"), and the existing target buttons and Decline (`DECISION_BTN_CHOICES.cleave_attack`) are reused.
- **Bot.** `SKILL_KINDS.Rushdown = "charge"`, a kind `_skill_entries` skips. `add_charges` puts
  `skill_name = Phases.usable_charge_skill(uid)` on every menu charge: the same 2 AP and charge, so Rushdown is
  always preferred. `Bot.SPECIFIC.cleave_attack` answers the extra attack. There is no `SKILL_MODEL` row (not an
  attack kind) and no `COPY_SKILLS` row. `PP.SKILL_TAGS` gained `Rushdown = "brawler"` and `Disruptor = "none"`. The
  `s104` counts moved: brawler 10 to 11, front 23 to 24, king 10 to 11, mobile 21 to 22, striker 21 to 22.
- **Agent.** The menu's charge rows of a unit that can use Rushdown carry " [Rushdown]", the skill text and
  `skill_name` in the answer. There is no bare "skill Rushdown" row. A bot-kept charge and the engine's charge for
  the same target are one row. `AB.CHOICE_INFO.cleave_attack` says what the extra-attack prompt is when its source
  is Rushdown.
- **The Seeker needed no Seeker table.** A loose Nar'Tak card (`CARD_ID_MAP[18900]`) is recorded as the seat's
  Seeker by `Setup._record_asset_card`, and a defeated Nar'Tak goes to `seeker_zone`. Both are generic on
  `card_type == "seeker"`. No `SEEKER_LIST` row was added (stage 15).

**Demand Spell (M)**, `APSkills.DEFINITIONS` (`skill_attack`, melee, as Feign Opening). `_run_skill_attack` needs a
hook between `Combat.resolve_attack` and `_apply_skill_attack_damage` that asks the defender's seat. Always ask,
even when the defender holds no spell: skipping the prompt would reveal the hand.

*As built (stage 8, 2026-12-08), corrections to the paragraph above:* the hook is `_run_skill_attack`'s
`opts.before_damage(result, deal)`, called after the roll windows (since S258 `Actions.roll_windows_then`, then the
hit window; so an after-the-roll swift is final first) and before `_apply_skill_attack_damage` (so before Knockback's push and the damage pipeline's prevention
prompts). The prompt is the generic `optional_discard` (`context.demand = true`, `source = "Demand Spell"`), raised by
`APSkills.demand_spell_ask` at the defender's owner, refuse-on-clobber; only spells are listed. The +N is added to the
same damage packet and stamped on `result.extra_damage` (kept on a Distract graze). A melee-only kind was added to
`APSkills.skill_attack_type` (`attack_kind = "melee"`); before it, every skill attack fell back to a shot. Two plan
assumptions were wrong: there is no miss (every result deals damage, so the defender is always asked), and a skill
attack opened no declaration window then (since S258 every skill attack does). An undriven bot seat is not asked
(it declines). Reload: Flow class B with a Demand-specific notice (`_settle_record`). Bot: `SKILL_MODEL` row with
`extra_for(a, t)` (the level against an empty hand, half otherwise; `extra_for` now receives the target), an
`M5.optional_discard` Demand branch, `PP.SKILL_TAGS` "brawler".

*Stage 8 fix round:* the agent view marks the decision body `demand = true` and `AB.prompt_stakes` reads
`damage_if_declined` (net of reductions), so a decline only the extra makes lethal is flagged. The connector
(`scripts/agent_bridge/core.py`, `prompt_key`) keys it "demand_spell" with its own help line and never answers it
by itself ('end all' / 'end all!', standing orders, the one-answer routine, `CAST_OPEN`); the cast-cost
`optional_discard` is unchanged. The chat line's `GameLog.note` is guarded. Known limitation: an empty hand's
answer can come fast enough to hint at the empty hand (`docs/decisions.md`).

**Discharge Spell (S to M)**, `APSkills.DEFINITIONS`, Fervor's shape: `slots` walked by
`Phases._prompt_skill_slots` (already supports `card_name` from the hand); `APSkills.skill_slots` gets a third arm.

*As built (stage 7, 2026-12-08):* as planned, enemy slot first, then the spell (`card_name`, the hand, channel or
swift only). `APSkills.can_use_skill` also refuses it with no enemy to attack, so the menu never offers a walk that
would abort. The +2 is the level on every result, through `_run_skill_attack`'s bonus. The bot uses it only to
discard a spell it cannot use now (`Bot.discharge_fodder`).

**Tremor (S to M)**, `APSkills.DEFINITIONS`. Victim list as Relocate; damage then push as Heartstab Blast (farthest
first, push survivors with `Movement.force_push`). The push is exactly 2 inches: no Knockback prompt.

*As built (stage 5, 2026-12-08), corrections to the paragraph above:*
- **Heartstab Blast is not the precedent for the order.** It interleaves damage and push and asks no order. Tremor
  deals all its damage first, in its owner's order through `Spells._damage_in_caster_order` (Cataclysmic Blast's
  pick, a compelled `action_select_spell_target`), then pushes the survivors, farthest first.
  `_damage_in_caster_order` gained an `opts` argument: `killer_id` (the Pummeler is credited), `label` (the prompt
  names Tremor) and `order_pick` (put on the prompt's context by `Phases._prompt_spell_target`, so the bot and the
  agent know a non-spell pick).
- **Definition** `Tremor = { ap_cost = 1, effect = "tremor", push = 2 }`; `APSkills.tremor_victims(uid)` is every
  other unit with `Movement.is_nearby`. Damage is the level (`source_unit_id` set, so Relentless applies). Pushes go
  away from where the Pummeler stood when it used Tremor. Usable with no victims. A reload at the order prompt is
  class B: the rest of the effect is lost and the menu comes back.
- **Bot.** A new kind `SKILL_KINDS.Tremor = "area"`: `Bot.tremor_gain` counts min(level, health) per victim; it is
  offered when it hits an enemy and takes more enemy than own health. The menu puts it before the attacks only
  with the activation's last AP or when there is no attack (the push carries the target out of reach).
  `_damage_order_answers` reads `order_pick`. `PP.SKILL_TAGS.Tremor = "brawler"`.
- **Agent.** The Tremor row names who it hits now; `AB.skill_useless` says "no other unit nearby"; the order prompt
  says it is Tremor's.

**Stance (M)**, `Templates.DEFINITIONS`, a new type on `on_activation_start` (precedents: Necrophage, Unleash,
Command Beast, all continuations in the ordered fire). The buff is the existing `damage_and_buff` activation
effect (Raptor's Lift).

*As built (stage 3, 2026-12-07), corrections to the paragraphs above and below:*
- **Fervor.** The definition's `echo_max = 2` is gone. It is replaced by a marker, `echo_per_level = true`, and
  `APSkills.echo_max(unit_id, skill_name)`, which returns the `has_skill` level. That is read in four places, not
  five:
  - the resolver, from its own `level` argument (the unit's Fervor level; Arcane Mirroring cannot lend Fervor:
    `APSkills.grant_refusal` refuses every `slots` skill inside a grant, so it is never a mirror candidate);
  - the `skill_slots` maximum;
  - the bot's `_fervor_extra`;
  - the bot's `_slot_number_answers`, which now checks `echo_per_level` where it checked `echo_max`.

  `can_use_skill` never read the limit.
- **Rend 4** needed only its level text. Fix round: the trigger now fires on the SECOND hit only (one bonus per
  enemy per activation; a latch on the activation record stops a re-fire paying twice), which changes Feral
  Gauntlets and Muq'Tovor too; the bot's model adds it only when exactly one hit is in (see `docs/decisions.md`).
- **Stance** is `{ type = "stance" }`. It is registered on `on_activation_start` at the owned priority 3, as Command
  Beast, and does nothing on the synchronous `begin_activation` arm, as Command Beast. The engine pieces are:
  - `Templates.apply_stance` arms `damage_and_buff` with `spell_name = "Stance"` and `buff_value = level`.
  - `Templates.stance_default_pick` is the rule shared by the bot and an undriven bot seat. Fix round: an engaged
    unit picks Accuracy. Stated limit: the "+N SPD brings an enemy into charge range" half is rim-to-rim distance
    only (no line of effect, no terrain or models in the way, no landing check); the bot has no cheap "could it
    charge one with S more inches" helper to reuse (its `PP.reach` / `PP.can_attack_from` are rim distances too).
  - `Templates.ability_choice` is the generic raise, and `Templates.ability_choice_key` its answer parser
    (fix round: trimmed, case-insensitive; an unmatched answer is refused and re-raised at the queue head, bounded
    by `Templates.ABILITY_CHOICE_MAX_REFUSALS` = 3, then the fallback). `Templates.ability_choice_fallback` is the
    fallback (`default`, else the option flagged `decline`, listed last, else the first). The prompt carries
    `mandatory` and `data = { level }`; a mandatory prompt lost to a reload is settled by
    `Templates.settle_lost_choice` (`ABILITY_CHOICE_SETTLE.Stance`), called from Flow's B settle.
  - `Templates.stance_text(level)` writes the text for a level SKILL_DB does not print (Stance 3 reads "+3").
  - Its continuation checks `live()` (the same activation, the bearer still on the table), as Command Beast.
  - Two Stances on one unit give one prompt at the higher level (the `is_primary` gate every template has).

  Stance needs no `_SPIRIT_MASTER_STAYS_TYPES` row: nothing reads it during an attack.
- **`ability_choice`** is wired in 11 places across 6 files:
  - `Flow.CLASS` (B), plus `_lost_what`, which reads `context.source` ("Stance choice");
  - in `ui.lua`: the show arm, `_show_ability_choice` (the card-pick panel; the tooltips go into the HUD line,
    because the panel has none), `DECISION_BTN_CHOICES` (`{ auto = true }` on the Continue fault exit only; the
    pick is mandatory), and an `ability_choice` branch in `waiting_text` ("<Colour> is activating <unit>" for the
    activating seat's own choice, the generic line otherwise). It is not in `TURN_OWNER_TYPES`;
  - the `test_harness.lua` render list;
  - in `agent_view.lua`: `AB.CHOICE_CLASS` (public), `FULL.ability_choice` and `AB.CHOICE_INFO.ability_choice`.
    `GIVE_UP_LAST` was not needed: there is no give-up option for Stance. Fix round: `FULL.ability_choice` orders
    an option flagged `decline` last, per option; the facts line names the fallback by its label ("default: +2
    Accuracy");
  - in `bot.lua`: `Bot.GENERIC` (`{ auto = true }`, the fallback), `M5.ability_choice` (a branch on
    `context.source`; an unknown source puts the fallback first) and `Bot.SPECIFIC`;
  - `PROMPT_HELP` in `scripts/agent_bridge/core.py`.

  The routing to the owner's seat needed no list: every type except the roll prompts is routed to its owner. The
  census pins went from 96 to 97 (`s81`, `s68`).
- **Bot tables:**
  - `COPY_SKILLS["Relentless"] = "buff"`;
  - no `Stance` row, because a copy is worth nothing (it lands after the activation start);
  - `PP.SKILL_TAGS`: `Relentless = "none"` and `Stance = "brawler"`. Stance gives the Knight its only job tag:
    its stats make it neither front nor striker, and Fervor reads "none". `s104`'s completeness check needs a job
    tag.

  The `s104` tag counts moved:
  - brawler 8 to 10;
  - claimer 6 to 7;
  - flanker 9 to 10;
  - mobile 20 to 21;
  - striker 20 to 21.

**Heavy (M)**, `BUILTIN_SKILLS`. The forced-move functions are synchronous (`Movement.force_push`, `force_pull`,
`teleport_unit`, `fire_swap_moves`), so a prompt cannot sit inside them. Sites: Knockback (`registry.lua`), Pull
and Repelled (`templates.lua`), Heartstab Blast push, spell place, spell swap, Thunderous Devastation push
(`spells.lua`), Teleport, Relocate, Swap Spellbound (`skills.lua`), Tremor. Chosen design: no prompt; see the
ruling below.

*As built (stage 8, 2026-12-08), corrections to the paragraph above:* the gate is inside the three primitives
(`Movement.force_push(..., opts)`, `force_pull(..., opts)`, `teleport_unit(..., opts)`, each taking `opts.by`, a seat
or a unit whose owner is the controller) through `Movement.heavy_ignores`; an ignored move returns
`{ moved = false, heavy = true, moved_inches = 0 }`, writes nothing, fires no `on_move_resolved` and prints one line
(`Movement.heavy_note`). The two swaps (Swap Spellbound, Amblis Transposition) write positions directly and never
call a primitive, so they ask `Movement.heavy_blocks_swap` first; `fire_swap_moves` is not gated. Knockback, Pull and
Thunderous Devastation skip their distance prompt for a Heavy enemy. 13 production calls pass `by`
(`spec/s205_heavy_spec.lua` F1 fences them). Readers: `S3.forced_choice`, `P.plan_telekinesis`, `PP.deny_options`,
`PP.plan_menu`'s deny block and the agent's Heartstab Blast facts predict no movement for an enemy Heavy unit.

*Stage 8 fix round:* Telekinesis and both Amblis Transposition slots no longer offer an enemy Heavy unit (the move is
the whole effect, so the cast bought nothing): a slot `candidate_filter` (`Spells.heavy_move_refusal`) and a new
optional slot field `refused_note` (`Spells.heavy_move_note`; `Phases._walk_target_slots` tells the caster's seat
once a walk, or adds it to the "No valid targets" line). The resolver gates stay as the backstop. Swap Spellbound
needed nothing: its filter is an own Spellbound ally, never an enemy (its resolver's Heavy gate is unreachable in
play, and a refused swap gives the AP back through `use_skill`). The F1 fence now scans every `lua/**/*.lua` file
and requires a real `by` field that is not `nil` (`docs/dev/adding_cards.md`).

**Stone's Dominance (M)**, `Legacies._handlers`, on `on_attack_outcome` (it covers every attack path). Two
once-per-activation flags per seat. The engine has no "damage this attack dealt" figure on the event
(`context.tally` exists only for Trial of Stone): the stage adds one.

*As built (stage 10, 2026-12-08), corrections to the paragraph above:* `Combat.apply_damage`'s tally step also books
the same figure (landed plus absorbed, overkill included) onto the attack's result table
(`Combat.note_attack_dealt`, `result.dealt_to[unit]`), for every apply whose context names the attack
(`source_context.attack`) or carries `dealt_for` (added to Rend's and Devastate's extra damage and to each Trial of
Stone swing, which name no attack); `Combat.attack_dealt(result)` reads the highest single figure. The handler runs at
priority 4 as a queued continuation, after the priority-3 continuations (Rend's extra damage lands after a
priority-3 reader would have run), and inline on a plain outcome fire (a retaliation). The latches are
`current_activation.stones_dominance[seat] = { echo, draw }`; an attack outside any activation (an
end-of-activation granted move's free hit or Overwatch shot) uses `players[seat].stones_dominance_idle`, cleared at
the next activation start. The draw is an `ability_choice` (Hammerhaft's Heritage asks too); a decline does not use
the half up. `Events.on` does not dedupe by source id, so the registration calls `Events.off` first. The draw goes
through `Legacies._draw`, the file's one `Phases.draw_card` (the s37 fence).

*Stage 10 review fixes (2026-12-08):* the check used to pick the latch when the queued priority-4 continuation RAN,
after the attack's retaliations and priority-3 continuations; a Counterattack or Riposte that killed the attacker (or
a retaliation that killed the active unit) ended the activation first and the check fell to the idle latch, a second
echo in one activation. `Combat.note_attack_dealt` now stamps `result.activation` (the activation record, `false`
for none) and `result.dealt_by_card` when the attack's damage is first booked; `Legacies.stones_dominance_latch(pk,
act)` takes that record, so a record that has since ended still holds its latch (the same table, as the second attack
of an activation reads it). A sub-activation (Last Wail's action) shares the latch table of the activation it happens
in (owner, 2026-12-21: S276, `Actions.share_with_outer`). The draw offer's `live()`
no longer compares `State.current_activation` (an offer queued behind another prompt survived only until the
activation ended, losing the earned draw with no line): it checks only that the draw was not taken, the seat exists
and the deck is not empty. Bloodboil re-checks `Legacies.bloodboil_allies` before `Phases._discard_from_hand` (no
ally: no discard, the use not spent, a line). A reload at a Bloodboil attack's or a Spellbreaker shot's die roll now
gets its own notice (`flow.lua` `_settle_cast_attack_roll`: the die context carries `spell`, `door`, `cancelled`,
`spent` from the roll options) instead of the generic "die roll was abandoned". `test_harness.lua`'s SKILL_DB count is
143 (Stone's Dominance and Bloodboil).

**The rest**
- Fervor 1: make `echo_max` per level (engine three places, bot two); move the level text. S. (Done in stage 3.)
- Rend 4, Accuracy 1: read by level already; move the level texts. S. (Rend 4 done in stage 3.)
- Max Health 5, Deadly Shot 1, Nimble, Clumsy: no change.
- Ritual of the Bloodfruit: proactive swift, three `damage_and_buff` records (as Raptor's Lift). S.
- Warana: Rites of Might's `bonus_damage` latch with a fixed plus 2; Harvest via the cost seam. S.
- Break the Striga: as Rites of Might but X is read at the attack; confirm the stat context carries the defender.

*As built (stage 11, 2026-12-08):* `lua/effects/nartak_spells.lua`. Warana and Break the Striga share one latch builder
(`bonus_damage`, by name, spent unless a preview); the stat context does carry the defender (`Combat.resolve_attack`'s
ctx has `defender_id`), and `NartakSpells.striga_x(defender_id)` counts the defender owner's channel and swift
cards. Both target any ally (Rites of Might's filter). Ritual is a channel-dispatched swift (Brutal Outburst's route)
arming three `damage_and_buff` records named after the spell. Bot: the three are in `Bot.SPELL_EXCLUDED` and cast on
plans (`PP.warana_plan`, `PP.striga_plan`, `PP.ritual_plan`, key "plan_gaps", code keys `normal` and `hard`); Warana is Harvest
fodder in `M5.optional_discard` unless its own plan is live. Agent: Break's X per attackable enemy is the cast step's
note (`AB.striga_note`).

*Review fixes (stages 11-12, 2026-12-08):* F1 the agent bridge prints the view's `speak_no_evil` as one `BANNED:` line
at the menu (`core.py` `_decision_text`); F2 `APSkills.can_use_skill` refuses a skill that plays a spell (`plays_spell`:
Spell Recall only; Discharge Spell plays none) for every unit under the ban; F3 `PP.hyp_profile` passes
`defender_owner` (the attacker's other seat), so a hypothetical defender's Break X is no longer 0; F4 a second Warana /
Break / Ritual on a unit already holding that bonus adds nothing: chat says so, the agent's cast step notes it
(`AB.held_notes`) and the three bot plans skip it (`NartakSpells.bonus_held`; before, only the bot's
one-spell-an-activation rule stopped it, and not for a Dual Spell caster's second channel); F5 the action menu's hint
drops "Drop spell=Cast" under the ban; F6 the `allies` / `owned_allies` split for "an ally" is recorded in
`docs/decisions.md` as an open question.
- Intemerate Charm (after Disruptor), Anga-Kith Fangs (after Relentless): data plus `ITEM_ROLES`. S.

## Decision types

Two generic new types for the whole deck, reusable by Mad Jonru's deck; everything else reuses existing ones.
- **`optional_discard`**: a card pick from the seat's own hand plus Decline, with `context.source` and a candidate
  list. Used by Syphon, Harvest, Demand Spell, Bloodboil's discard.
- **`ability_choice`**: labelled buttons with `context.source`. Used by Stance, Spellbreaker, Stone's Dominance's
  draw.
The bot and the agent view branch on `context.source` inside one entry each.
Reused: the spell slot walk (`action_select_spell_target`, `action_select_spell_slot_card_name`) for Discharge
Spell, Triumph and For Hate's Sake; `action_granted_attack_target`, `action_granted_charge_pick`;
`action_charge_pick_target` and `cleave_attack` for Rushdown; `Phases._prompt_spell_target` for Bloodboil's ally.

## Deck-level work

- Menu row in `SEEKER_LIST` (`lua/setup.lua`): `{ key = "nartak", name = "Nar'Tak Bluebane", faction = "primal",
  guid = "c6c7e7" }` after `ingor`. The bot's auto-pick draws from `SEEKER_LIST`, so the row lands only when the
  bot can play the deck without stalling.
- Unpack: every bag card resolves through `CARD_ID_MAP` (ids 18100-19700). Live check, with the 16 miniatures.
- Terrain: Astarian Pathways exists (captured for `auric`); the deck needs its own five pieces in
  `scripts/bot_match/terrain_fixture.lua` (`scripts/capture_terrain_fixture.py` live, then
  `gen_terrain_fixture.py`).
- Harness deck list: `scripts/gen_seeker_decks.py`; `spec/s87_bot_match_smoke_spec.lua` pins 10 decks.
- Bot tables in `lua/bot.lua`: `SKILL_MODEL`, `SPELL_EXCLUDED`, `SKILL_KINDS`, `ITEM_ROLES`, `PP.SKILL_TAGS`
  (guards `s104`, `s88`, `s96_item_roles`). Each stage adds the minimum; tuning is the bot stage.
- Agent: `data/card_effect_tags.json` (`decks.nartak`), `scripts/agent_bridge/decks.py` (`COMBOS`), regenerated
  `DECKS.md`.

*As built (stage 15, 2026-12-08), corrections to the list above:* the row went in as planned (`spec/s210_nartak_deck_spec.lua`).
- The panel is built at load by `Setup.init_ui()` from `SEEKER_LIST`, buttons and handlers included; no XML file or
  `.luacheckrc` entry is touched. Its height went from 580 to 615: eleven rows in five groups need 612 (580 was
  already 1 px short with ten).
- The unpack needed nothing: the Seeker and Guise of the Videre come out of the deck, 20 echo, the legacy's handlers
  registered (U1 runs the real `Setup.unpack_deck_box` on the shipped CardIDs). The 16 standees' names all match.
- Terrain: the box's five tokens are Auric's five (same images, scales and GUIDs), so the harness borrows Auric's
  capture through `Game.TERRAIN_STAND_INS` / `Game.terrain_of` (the connector's mirror world too) until the live
  capture: `capture_terrain_fixture.py` gained `--seekers` / `--out` and a `("nartak", "auric")` pair;
  `gen_terrain_fixture.py` gained `--keep-existing` (docs/TODO.md has the commands). Fix round: the live capture
  came in (`scripts/cache/terrain_fixture_nartak.json`, 5 pieces), was merged with `--keep-existing` (the ten other
  blocks byte-identical), and the stand-in row was removed.
- `s87` pins 11 decks. The bot tables need nothing for the seeker itself (keyed on skills and cards; stages 1-14
  added those). `V.SEEKERS` in `scripts/bot_match/value.lua` is left at ten (the learned model's inputs).
- Agent: also `SEEKERS` in `scripts/agent_bridge/session.py`; `DECKS.md` printed Nar'Tak's range as "None" and now
  prints "rng 0" like the other melee seekers (fix round; "--" before it); `test_r16`'s size cap rose to fit the
  eleventh guide.
- Fix round (2026-12-08): the use counters are wrapped once per process and re-installed by every game, book
  `{ auto = true }` as "auto", a failed deploy in place apart, a granted attack by its grant
  (`free_attack:granted:<grant>`, `Actions.execute_granted_attack` passes `grant_source`), and a seat with no counts
  as `{}`; `s210` G1b-G6 test them, including the same seeded game with and without them. Card data checked against
  Herald Helper (`scripts/crosscheck_cards.py`) and the printed faces: Striga Hunter DEF 13 / HP 12, Thrice Murdered
  SPD 8, two text typos (`docs/decisions.md`).
- The harness gained per-game use counters (`scripts/bot_match/usage.lua`, `res.usage` in `games.jsonl`).
  Headless, 34 games, no error, stall, timeout, tick error or red line: key `hard` (the menu's Normal), Nar'Tak as
  either seat, 6 games each against Sigrith (0-6), Thundersteps (2-4), Polinore (0-6) and Vorendal (3-3), a mirror
  (6 games, 3-3 by seat); key `normal` against Londriel 1-3. Mean rounds 5.3 to 7.3. Every active card was used
  (stage 15 report); the deck loses more than it wins, which is the bot stage's to tune.

## Stages

Every card stage edits the same hubs (both data files, generated `lua/cards.lua`, `spec/cards_spec.lua`,
`spec/effects/validation_spec.lua`, `spec/s35_prestage3_rules_spec.lua`, `lua/test_harness.lua`,
`lua/effects/registry.lua`, `lua/bot.lua`), so the chain is serial. A card is unmarked in the stage that completes
its last skill. End state: 229 cards (basic 63, elite 76, unique 49, legendary 26).

| # | Stage | Cards unmarked | Files beyond the hubs | Specs to write first |
|---|---|---|---|---|
| 0 | Merge the data branch | none | | |
| 1 | Relentless (DONE 2026-12-07) | Anga-Kith Fangs | `combat.lua`, `templates.lua`, `legacies.lua`, `spells_swift.lua`, `actions.lua` | census over every mitigator; Rend bonus attribution; increases still apply; wards not spent |
| 2 | Disruptor (DONE 2026-12-07) | Intemerate Charm | `spells.lua` | price at each of the three doors; a free cast stays free; reducers after the surcharge; the 3-inch and activation conditions |
| 3 | Level units and Stance (DONE 2026-12-07) | Anga Ravager, Knight of the Takras | `skills.lua`, `templates.lua`; `flow.lua`, `ui.lua`, `agent_view.lua` for `ability_choice` | Fervor 1 caps at 1, Fervor 2 unchanged; Rend 4; Stance prompt, buff ends with the activation, reload |
| 4 | Rushdown (DONE 2026-12-08) | Nar'Tak Bluebane | `phases.lua`, `skills.lua`, `actions.lua` | a charge hit gives the offer, a graze does not; undo and reload |
| 5 | Tremor (DONE 2026-12-08) | Anga Pummeler | `skills.lua` | victim set, order, push stop, a defeated victim is not pushed |
| 6 | Spotter (DONE 2026-12-08) | Hunter's Scenthound | `movement.lua`, `combat.lua` | ranged and charge line of sight through a unit only for a target within 6 inches; path through units but not husks or terrain; landing needs room |
| 7 | Cost reducers and Discharge (DONE 2026-12-08) | Ka'Raa | `spells.lua`, `skills.lua`, `phases.lua`, `ui.lua`, `flow.lua`, `agent_view.lua` | Syphon offer at each door, commit only on payment, the cast card not discardable, affordability widened; Discharge slot walk |
| 8 | Demand Spell and Heavy (DONE 2026-12-08) | Helena | `skills.lua`, `movement.lua`, `registry.lua`, `templates.lua`, `spells.lua` | the defender's prompt and bonus; hidden-information cases; each forced-move site |
| 9 | Spell-played reactions (DONE 2026-12-08) | Striga Hunter | `spells.lua`, `spells_swift.lua`, `templates.lua`; `actions.lua`, `flow.lua`, `ui.lua`, `bot.lua`, `agent_view.lua`, `core.py` | the seam at the three cast doors and Spell Recall; cancel on a hit only; exhaust paid only with a legal attack; reload at the prompt |
| 10 | Legacy (DONE 2026-12-08) | Guise of the Videre | `legacies.lua`; `combat.lua`, `spells.lua`, `templates.lua`, `actions.lua`, `flow.lua`, `ui.lua`, `bot.lua`, `agent_view.lua`, `core.py` | thresholds and once-per-activation resets; Bloodboil once per enemy activation; double registration |
| 11 | Simple spells (DONE 2026-12-08) | Warana, Ritual of the Bloodfruit, Break the Striga | new `lua/effects/nartak_spells.lua`, `lua/_build_order.txt`, `.luacheckrc` | each resolver; Harvest with one and two copies; X read at the attack |
| 12 | Speak no Evil (DONE 2026-12-08) | Speak no Evil | `nartak_spells.lua`, `spells.lua`, `spells_swift.lua`, `skills.lua`, `phases.lua` | both flags at every door |
| 13 | For Hate's Sake (DONE 2026-12-08) | For Hate's Sake | `nartak_spells.lua`, `spells.lua`, `skills.lua`, `phases.lua`, `actions.lua`, `ui.lua`, `bot.lua`, `agent_view.lua` | condition per seat; offered in the proactive window; not counted against the channel limit |
| 14 | Triumph Over Weakness (DONE 2026-12-08) | Triumph Over Weakness | `nartak_spells.lua`, `combat.lua`, `convoke.lua` (the shared `ConvokeFallen.deploy_in_place`), `bot.lua`, `agent_view.lua` | cancelled means no defeat; mastery; kit transfer including a relic; no room |
| 15 | Deck (DONE 2026-12-08) | none | `setup.lua`, harness fixtures, agent files, docs | `s87` 11 decks; a full headless bot match on the deck |

Then: playtest every card live, Normal bots on the deck, and games against Hard.

## Rulings made by the builder (owner may overturn)

Made 2026-12-07 under the owner's instruction to settle rule questions by card text, then FAQ, then rulebook, then
judgment. Each is to be copied into `docs/decisions.md` by the stage that builds it.

1. **Relentless** beats everything whose text says prevent, absorb, reduce or "fewer": Phasing, Shielded,
   Resistance, wards, Protection, Martyr's Vexillum, Rush of Salvation, Andravon's Protection, Caldera's "2
   fewer", Price of Devotion ("Prevent"). It does not beat effects that do not use those words: Persist ("survives
   with 1 health"), and Distract and Disembody (they change the attack's result, not the damage).
2. A ward is not offered and not spent against Relentless damage.
3. Rend's extra damage is damage dealt by the unit (the text says "it deals 4 extra damage"). *Superseded by
   3a for other triggered damage.*
   - 3a. (fix round, 2026-12-07) **Damage caused by a unit's own attack or by one of its own abilities is dealt
     by that unit**, whether the text says "deals" or "suffers": Rend, Devastate, Death Throes, Overrun,
     Relocate, Soul Tithe, Bombardment's splash, Dire, Noxious Fumes, Trapjaw Chain. Damage from spells its
     owner plays, hazards, legacies and reflected damage (Retribution) is not.
   - 3b. **Self-damage is never Relentless** (Penance, Decaying, Recoil, Fang's cost).
   - 3c. **Diehard** ("health cannot be reduced below 1") is not beaten: a floor on health, read like Persist.
   - 3d. **Relentless is read when the damage starts**: if the attacker's own Caldera's Fist destroys its
     Anga-Kith Fangs for +2 during that hit, the hit stays Relentless (FAQ p24-25, a destroyed item's bonus no
     longer applies, is the argument for the other reading).
   - 3e. **Caldera's Fist** does not prompt the seat whose unit suffers a Relentless hit (its only option left
     would be +2 on its own unit).
4. **Disruptor**: on one unit only the highest applies (rulebook, same ability twice on a unit). Two different
   bearers both apply, so they add up. The 3-inch check is made when the spell is priced (as Catalyst is read). A
   free cast stays free; X-cost and other extra costs still pay the surcharge. Add the surcharge first, then
   reduce. (Copied into `docs/decisions.md` by stage 2, with the 3 inches measured with line of effect.)
   Fix round (2026-12-07): the 3-inch check includes line of effect (as Catalyst, rulebook p11); no surcharge when
   no unit is activating; an ally of the bearer being active never triggers it; a copy lent by Spirit Master does
   not count (counted once, on the unit that really has it); a spell played for free is untouched, its X range
   included.
5. **Syphon and Harvest** cannot discard the spell being played (owner, 2026-11-16: a spell being resolved cannot
   be discarded). Each other Warana is its own offer; Syphon and Harvest combine. Harvest works on any spell its
   owner plays, on either player's activation, including a swift ("Whenever you play a spell").
6. **Cancel** (Spellbreaker): the echo stays spent and the card goes to the discard, as the engine already does.
7. **Spellbreaker** needs a legal attack (range and line of sight); a ranged attack while engaged gives free hits
   first, as Overwatch; the Hunter is not exhausted when no attack is legal. Its attack and Bloodboil's do not
   open the declared-attack window (the target is fixed by the card).
8. Spell-played reactions resolve before counter swifts are offered; within one owner, the owner orders them.
9. **Bloodboil**: an exhausted ally may attack (extra actions); no offer when no ally can legally attack the
   active enemy.
10. **Tremor**: each other unit nearby, allies included; pushes go directly away; the owner orders them.
11. **Heavy**: only the movement is ignored; damage or other parts of the same card still apply. No prompt:
    forced movement from an enemy source is always ignored, from its own side always accepted (a simplification of
    "may", as Andravon's Protection is simplified). Its own Teleport or a swap it starts is accepted.
12. **Spotter**: includes the Scenthound itself (FAQ: "an ally" includes itself); units only, not husks; charges
    and ranged attacks only; Obscuring terrain still applies; the 6 inches needs line of effect from the Scenthound
    to the target (rulebook measurement rule; corrected in review from "distance only").
13. **Stone's Dominance**: damage is counted after reduction (FAQ, Trial of Stone); Rend's extra damage counts;
    one attack can trigger both halves. Absorbed damage counts (what a Protection or Rush absorber suffers),
    prevented damage does not; overkill counts; a declined draw does not use the draw up; each half is once per
    activation of the activation the attack was made in (a sub-activation is its own).
14. **Demand Spell**: the defender decides after seeing the roll ("Before resolving damage").
15. **Discharge Spell**: not usable with no spell in hand (as Fervor's "if you do").
16. **Rushdown**: the extra melee attack may target any enemy it can legally attack; a hit or a critical hit
    triggers it, a graze does not.
17. **Speak no Evil**: played only as the enemy's activation starts; the spell ban binds both players; if the
    chosen enemy ignores the spell through Spell Immunity, the whole spell is ignored (glossary: must ignore the
    entire effect). "Action abilities" are abilities with an AP cost.
18. **For Hate's Sake**: a channel that was played counts even if it was cancelled; the attack is by an ally of
    the player who played For Hate's Sake.
19. **Triumph Over Weakness**: the replacement comes from the hand (no "search your deck", unlike Jonru's
    Mastercraft); "cost" is the printed cost; the deployed unit arrives as any deployed unit does; a Seeker may be
    chosen (the text has no limit). *Overridden at stage 14 (the defeated ally never the caster's Seeker), then
    restored by the Mad Jonru stages 11-12 fix round: the Seeker may be chosen again (the stage 14 limit rested on the
    false premise that a defeated Seeker ends the game); the replacement is a unit card, never a Seeker card
    (`docs/decisions.md`, stage 14).*
20. **Break the Striga**: X is read when the attack is made (the defender is unknown at cast).

## Risks

- Stage 1 touches `Combat.apply_damage`, which has four one-shot latches and three suspension points: only the
  flag and the two window contexts change there.
- Stage 9 changes all three cast doors. A reaction that never calls back stalls the cast silently.
- Spirit Master's proxy attacks "using this unit's abilities" (`EffectRegistry.with_spirit_master_view`); whether
  that view is active when damage is applied is not checked.
- Level-blind constants: Overwatch plus 2, Catalyst minus 2, Aura of Fear minus 2 (`templates.lua`). The last
  matters for Tormented Head (Aura of Fear 3) in Mad Jonru's deck.
- Cards land over many stages: a card unmarked before the menu row can still arrive through the Deck Importer,
  fully built, while its deck-mates are still refused.
- Not verified: whether `spec/s68_harness_scenarios_spec.lua` pins a count; whether Helena carries a subtype the
  specs pin (Ka'Raa is Unique: `cards_spec`'s Unique count moved, stage 7); whether the Harvest and Quicken taxonomy
  entries (named by no card's skill list) trip a guard when unmarked (stage 7 left both unsupported: Harvest lives
  in the spell definition); whether `lua/mod_integrity.lua` or `scripts/gen_card_spawn_db.py` need rows; how
  `_deploy_unit` sets the exhausted state; whether the stat context carries the defender for Break the Striga.
