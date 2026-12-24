# July 2026 FAQ — engine check (S125, S126, S128, S130, S131, S132, S133)

> Every entry of [faq_july2026.md](faq_july2026.md) and every July row of
> [rules_july2026_diff.md](rules_july2026_diff.md) that S121 (`spec/s121_july_rules_spec.lua`) and S123
> (`spec/s123_owner_rulings_spec.lua`) did not check, held against the engine. Authority: card text > the official
> rulebook / FAQ > the owner's rulings > older recorded rulings ("FAQ is above my rulings", owner 2026-11-15).
> Prepared 2026-11-15.

**Classes.** **MATCHES** — the engine does what the entry says (file:line, and the spec that pins it, or "no spec").
**FIXED** — it differed and S125 changed it to the entry's literal answer (spec `spec/s125_july_faq_spec.lua`, written
against real CARD_DB rows and mutation-checked). **DIFFERS (open)** — it differs and was NOT changed this round; the
evidence comes from a read-only pass over the code. Each one needs a re-read before it is fixed. **NOT IMPLEMENTED** —
the engine has no such card or situation. **N/A** — the engine supports Clash 1v1 only. **UNCLEAR** — the entry itself
needs interpretation; a question for the owner (end of file).

Paths are relative to `lua/`.

## 1. Fixed in S125

| Entry (FAQ page) | What the engine did | What it does now | Code |
|---|---|---|---|
| EFFIGY OF CHAOS p20 — "Can I play channel spells through Chaotic Impulse even during my opponents' activation? A: Yes." | It refused a revealed channel during the opponent's activation ("not your unit's activation"): no offer, and the card was discarded. | The revealed channel carries a one-cast **extra-channel grant**. RB p14 "Extra Channels" says: "Some abilities and effects might allow a player to play a Channel spell, disregarding the restrictions of when you could normally play a Channel spell. In this case, the spell does not count toward the limit of one Channel per activation." | `Spells.extra_channel_holds` (effects/spells.lua), read by `Spells.can_play_spell` and spent in `_cast_after_payment` / `_proactive_swift_after_payment`; `_can_impulse_cast` and play_it (effects/legacies.lua) |
| EFFIGY OF CHAOS p20 — "If a spell is revealed through Chaotic Impulse, do I still need to spend echo to play it? A: Yes." | It was a free cast (`_free_next_spell`, priced at 0). | The spell is played at its price: Arcane, Spell Focus, Catalyst and Soul Sacrifice apply as usual, and X is chosen and paid. A seat that cannot pay is not offered the play; the card's "otherwise, discard it" runs, and the chat prints the reason. | same |
| EFFIGY OF CHAOS p19–20 — already played a channel / then a channel from hand: "Yes" both | MATCHED before, by clearing and restoring `channel_played`. | MATCHES, through the grant: the cast does not count toward the limit. | CI4, CI5 |
| ANDRAVON p15 — the attack granted by Divine Retribution "would trigger that unit's respective ability [Counterattack / Riposte]? A: Yes." | It fired `on_attack_outcome` only, so no Counterattack or Riposte. | A hit on a surviving Counterattack defender, or a graze on a Riposte defender, retaliates against the Divine Retribution ally, provided it is within melee reach (`Templates.retaliation_reaches`, split out of the on_attack_resolved template). | effects/legacies.lua `counter_then`; effects/templates.lua `Templates.retaliation_reaches` |
| ANDRAVON p15 — "Does Divine Retribution trigger if damage is redirected or absorbed? (such as by using Protection) A: No." / "fully reduced (such as by Resistance)? A: No." / Resistance + Andravon's Protection: "No" | It triggered on any `amount <= 0`, including Resistance reducing to 0 and a full Protection absorb. | The damage pipeline marks `payload.reduced` (Resistance, Shielded, Guardian's Aegis aura) and `payload.absorbed` (Protection, Martyr's Vexillum). `on_damage_prevented` carries both, and Divine Retribution needs neither. | effects/templates.lua (damage_reduction, aura, Protection); effects/legacies.lua (Vexillum, DR gate); combat.lua (`prevented`) |
| OVERWATCH p29 — an engaged holder's Overwatch attack "provoke[s] retaliation from the engaged enemy? A: Yes." | `Actions._resolve_free_attack` opens no free hits (ruling SA-b). | A **ranged** Overwatch shot by an engaged holder opens the engaged enemies' free hits first, through `Actions.ranged_free_hits_then` (ruling SA-a's one mechanism). A melee shot provokes nothing (RB p13 lists ranged attacks). SA-b stands for every other caller. | effects/templates.lua `_overwatch_prompt` |
| FRENZIED p27 — "can I play Channels before charging? A: Yes." | `spell` was refused under the charge compulsion. | `spell` passes. "a free action from an ability (such as Dash) before charging? A: No" stays blocked. | phases.lua `Phases.action_gate_refusal` |
| SINGLE MINDED p30 — "actions that are not attack or move (such as a charge or a shift)? A: No." | A charge counted as an attack (S97). | A charge is refused outright (`sm_forbidden`), and the dragged standee snaps back. | phases.lua `Phases.action_gate_refusal`, `_action_execute` |
| FEIGN OPENING p27 — "Can a unit forgo its retaliation from this ability? A: No." | A `retaliation_offer` let the chosen enemy forfeit (ruling FO-a). | `Combat.resolve_retaliation(..., opts)`: with `opts.no_forfeit` there is no offer, so the swing always happens. Feign Opening passes it. | combat.lua; effects/skills.lua `feign_opening` |
| CALL TO ARMS p17 — "Can this spell equip an item to a unit that is engaged? A: No." | No engagement check. | Slot 2's candidate filter skips engaged allies. The scripted door also refuses, and the item goes to hand (the card's "or add it to your hand"). | effects/spells.lua |

**Specs changed to follow the FAQ** (older rulings they pinned):
- spec/effects/legacies_spec.lua — Chaotic Impulse:
  - the channel during the opponent's activation is now offered and paid;
  - "the free cast spends no echo" is now "the 2 echo was spent";
  - the re-check example uses an unaffordable card.
- spec/s73_f2_fixes_spec.lua B12 — no free grant.
- spec/phases_spec.lua — two Single Minded charge examples.
- spec/s29_stranded_spell_card_spec.lua — the Frenzied dragged channel is now cast.
- spec/s76_q1_spec.lua FO3 — no forfeit.
- spec/combat_spec.lua — the Divine Retribution pipeline examples now use a ward-shaped prevention, not Resistance.

## 1b. Fixed in S126

`spec/s126_july_faq_spec.lua` (31 examples, one `describe` per entry, real CARD_DB rows; every fix
mutation-checked on a copy -- 28 mutations, all red). The rows in section 2 say what changed.
FIXED: Rush of Salvation, Thunderous Devastation, Enforce Balance erratum, Protection (one absorber;
+ Resistance x2), Trial of Stone, Spirit Master + Berserk, Will of the Forge (POW; health floor;
Rebounding Throw; Hamerhaft after staging), Death's Whisper before Chaotic Impulse, Price of
Devotion + Death Throes, Back for More (x2), Retribution (after the damage), Cleave + Protection
(nearby), Spell Immunity + Ravenous Swarm, Shifting Winds (x4) + Tempest Scepter. Row 13 (X cost)
re-read: MATCHES (unreachable). Owner rulings 2026-11-15 applied: Chaotic Impulse keeps an unplayed
spell ON TOP of the deck (s126 CI1-CI3; legacies_spec / s30 / s125 amended); a paid X is >= 1
(already so, pinned s126 X1); Barter unchanged.

**Decision types / windows (for the bot):** no decision type added or removed. NEW reactive window
`damage_suffered` (a `swift_reaction` with `context.window_type == "damage_suffered"`, responder = the
damaged unit's owner) -- Retribution is offered only there now. `hammerhafts_heritage_draw` in the
deploy phase is raised at the seat's finish, not at the equip. `chaotic_impulse` decline keeps the card
on top. `concurrent_trigger_order` is no longer raised for the Death's Whisper / Chaotic Impulse pair.

## 1c. Owner calls built in S128 (2026-11-15)

`spec/s128_owner_calls_spec.lua` (20 examples, one `describe` per item, real CARD_DB rows; 14
mutations on a copy, all red). Built: item 2 (charge range), item 3 (charge path), item 4 (shift and
terrain), item 5 (health). Re-read and kept: the reinforcement anchor (RB p9 full paragraph). NOT built
this round (budget): item 1 (Barter's choice -- attempted and reverted: the S31 shape is pinned by about
45 examples across 12 specs; see the note below), 6 (Hit and Run / Cleave order), 7 (Bombardment + Pull,
Cataclysmic Blast), 8 (Brutal Outburst / Everkeep / Soul Tethering offers), 9 (Shadow Shroud), 10
(Spirit Master attachments), 11 (Spell Immunity attacker, Last Wail exclusions, Deathshroud Mire).

**Barter, read in full (card text > FAQ):** "You may return an item you own in play of the same rank
or higher to your deck. If you do, play the revealed item without spending echo and equip it to any
ally you own." The equip is conditional on a return, and the return may be ANY item the caster owns in
play, not only the bearer's own. FAQ p17: "If I do not return an item to my hand (either by not having
items on the battlefield or by choosing not to), do I reshuffle the revealed item into my deck? A:
Yes." So the S31 equip onto a bearer with a free slot (nothing returned) also differs from the card,
not only the missing choice. The literal build: a return slot ("none" or an owned item), the ally slot
skipped on "none", and the S31-shaped specs rewritten.

**Engine functions whose result changed (for the bot):** `Movement.validate_charge` (rim limit 2xSPD
+ melee reach); `Movement.charge_landing_point` / `charge_door_landing` / `can_charge_any` /
`Phases.reactive_charge_targets` / `reactive_charge_able` (inherit it; the reach stop is the unit's
reach); NEW `Movement.on_charge_trajectory(origin, dest, target)` (clause 3b of
`validate_charge_destination`, refusal carries `off_trajectory = true`); `Phases._charge_landing` and
`_action_charge_drag` (the unit's reach); the Hazardous move handler (`traversal = "line"` on shifts);
`EffectRegistry._sync_max_health` (health follows the lost +HP); NEW `EffectRegistry._settle_hp_loss`,
`hold_hp_defeats`, `release_hp_defeats`. No decision type added, removed or changed in meaning.

## 1d. Owner-approved builds, S130 (2026-11-15)

`spec/s130_owner_calls_spec.lua` (10 examples, one `describe` per item, real CARD_DB rows; 11 mutations on
a copy, all red against s130 + the amended s31). Order of the brief: A, B, C, ... ; built A, B and part of
C. **Not built this round (budget):** C's Cleave as an ordered trigger (Cleave vs Hit and Run, Cleave vs
Counterattack), Hit and Run from a non-attack defeat (Dire), D (Bombardment + Pull, Cataclysmic Blast),
E (Spell Immunity attacker, Last Wail exclusions, Deathshroud Mire), F (Brutal Outburst / Everkeep /
Soul Tethering offers), G (Shadow Shroud at staging), H (the +HP-loss defeat sites -- see the note).

- **A. Spirit Master** (FAQ p31): `EffectRegistry.lend_attachment_abilities(master, proxy)` -- for the
  attack (Penance, roll, damage, defeat, the on_attack_resolved fire) the proxy's own attachment/relic
  abilities are suspended (registry and `has_skill`'s fallback) and the master's are registered on the
  proxy (not serialized); Max Health and the StatMods stat skills are excluded (the master's ACC/POW
  already ride the forward). The loan ends before the drain, so a retaliation meets the Spirit's own
  items. s130 SM1-SM3.
- **B. Barter** (card text + FAQ p16): slots item -> return (`mode`: `"none"` or `"<unit>|<item>"`, any
  non-relic item the caster owns in play of the same rank or higher, for which some owned ally can then
  take the item) -> ally (`unit`, only after a return; room counted after the return). "none" reshuffles
  the revealed item. The S31 automatic swap (and the equip onto a free bearer with nothing returned) is
  overridden. Choice taken (the card does not say): the ally must have room after the return. The FAQ's
  "return an item to my hand" is read as the card's "to your deck". s130 BT1-BT5; amended: s31_card_name
  (Barter block rewritten), s31_wave1, s37 (S38/S39/S40 blocks), s42, s43_ca50_prompt / _spells, s44_tails,
  s28_attachment_guids, s92_rp10_fixround, effects/spells_spec.
- **C (part). Hit and Run** (SKILL_DB; FAQ p27, p34): on an attack's defeat the move is a queued trigger
  that raises `action_granted_move` at once (one per defeat, any attacker with the skill, inside a live
  activation), never the banked `free_move` flag. Onslaught offers it between attacks. s130 HR1-HR2;
  amended s71 I10, templates_spec "Hit and Run grants free move".
- **H (checked, not changed).** `_settle_hp_loss` called from `_sync_max_health` with no continuation
  runs `Combat.process_defeat(unit, nil, nil)` on its sync arm; a held batch (Barter) releases with no
  `done`. Each non-Shatter/swap/Barter site (transfers, Everkeep, Decree, Demanifest) still needs its own
  spec that the active-unit hand-off and the defeat drain complete.

**Decision types (for the bot):** none added or removed. CHANGED: Barter's slot 2 is now
`action_select_spell_slot_mode` (the return, values `"none"` / `"<unit>|<item>"`) and its ally pick
`action_select_spell_target` is slot 3, raised only after a return; `Spells.play_spell("Barter")` takes
`{ item, return, ally }`. `action_granted_move` is now raised for Hit and Run inside the attack's drain
(before the attack callback). **Functions whose result changed:** `EffectRegistry.has_skill` (a
suspended grant is not held during a Spirit Master attack); NEW `EffectRegistry.lend_attachment_abilities`,
`Spells.barter_return_options`, `Spells.barter_parse_return`, `Spells.BARTER_NONE`; REMOVED
`_barter_swap_plan` (local); `Actions.has_free_move` no longer reads true after a Hit and Run kill.

## 1e. S131 (2026-11-15)

`spec/s131_owner_calls_spec.lua` (4 examples, real CARD_DB rows; 4 mutations on a copy, all red). Built:
item 0 (the in-TTS suite) and item 1 (the +HP-loss sites). **Not built (budget):** Hit and Run after Dire
and outside an activation, Cleave as an ordered trigger, Bombardment + Pull, Cataclysmic Blast, Spell
Immunity attacker / Last Wail exclusions / Deathshroud Mire, Brutal Outburst / Everkeep / Soul Tethering
offers, Shadow Shroud at staging.

- **Item 1, per site** (RB p27 "Health: A unit's health is their [HP] minus the damage they have
  suffered"; only Amulet of Vigor and Everlasting Heart carry Max Health):
  - Decree of Valcaris / Deadly Bargain: the ally LEAVES play, so its kit's +HP is silent
    (`_hp_silent` around the unequip loop). Before, a damaged Amulet bearer was run through
    `process_defeat` mid-cast (opponent paid mastery, the card in two piles). s131 L1, L2.
  - Rebounding Throw: the returned item's +HP is judged after the return (hold / release), and the
    spell's tail runs from the defeat's completion. s131 L3.
  - Ymirian Rage: the return and the claim are one step (hold / release around `swap_relic`); before,
    the unit was defeated between the halves and the drawn relic went back on top. s131 L4.
  - Everkeep Reliquary: unreachable (Everkeep carries no Max Health; a unit holds one relic).
    `EffectRegistry.transfer_attachments`: no production caller. Convoke / Back for More (from a dead
    unit), the Everlasting Heart's return, `_return_unit_to_hand` (Demanifest): already silent or
    moot. **Open:** Soul Mimicry's shed at the activation-end restore (an Amulet shed can defeat the
    unit inside end-of-activation; not specced).
- **Item 0, in-TTS scenarios changed** (lua/test_harness.lua): s38ui / s39ui / s40ui (Barter's
  return slot; s39ui (b) is now the "none" arm), s33.price_of_devotion_lethal_window (defeat before
  the heal), s24ui.chaotic_impulse_play / _discard (paid; a declined spell stays on top),
  s24ui.divine_retribution_yes / _no (a ward, not Resistance), s24ui.call_spellbound_deploy (enters
  refreshed). The Chaotic Impulse HUD prompt (ui.lua) said "play it free?" / "Discard"; it now says
  "Play" / "Keep on top". Specs amended: ui_spec (the btn2 label), s43_ca50_fence (14 harness sites,
  one `transfer` seed in s40ui).

**Decision types:** none added or removed; `chaotic_impulse`'s btn2 label is now "Keep on top" (same
`{play=false}` answer). **Functions whose result changed:** the Decree / Deadly Bargain / Rebounding
Throw / Ymirian Rage resolvers (above).

## 1f. S132 (2026-11-15): the ordered triggers

`spec/s132_triggers_spec.lua` (15 examples, one `describe` per item, real CARD_DB rows; 9 mutations on a
copy, all red). All four items of the brief built.

- **Hit and Run, the rest** (SKILL_DB "Whenever this unit defeats an enemy, it may perform a free move.";
  FAQ p27 "Can a unit trigger this ability even if it is not its activation? ... A: Yes." / "Can abilities
  (such as Dire) trigger this ability? A: Yes."). A second handler on `on_unit_defeated`
  (effects/templates.lua `_create_hit_and_run_defeat_handler`): a defeat whose killer is the bearer and
  whose unit is an enemy grants one move. An attack's own kill is counted on the attack result
  (`result._hr_kills`, from the new `lethal_context` of the defeat payload) and offered in that attack's
  on_attack_resolved drain, once per defeat; every other defeat (Dire, a splash, a retaliation,
  Devastate's extra, a Protection absorb) is offered right after the unit has left play (new
  `after_removal` list, combat.lua `process_defeat`, async arm only). No live activation needed
  (`Templates.offer_hit_and_run`: the grant goes to `State.end_of_activation_grants` when none is live).
  s132 HR3-HR7.
- **Cleave as an ordered trigger** (FAQ p27 CLEAVE "... must perform their free attack action immediately
  after defeating said enemy."; p35 CLEAVE + HIT AND RUN "can I choose the order ... A: Yes." and the two
  follow-ups; p35 CLEAVE + PROTECTION + COUNTERATTACK "... which of these abilities resolve first? A: The
  player with initiative chooses."). The active unit's Cleave queues a thunk in the killing attack's
  ordered on_attack_resolved fire; it raises `cleave_attack` at once (`Phases._drain_cleave_attacks(uid,
  done, { in_drain = true })`; the charge flag is lowered for the free attack). Same owner -> the
  existing `concurrent_trigger_order` (Cleave vs Hit and Run); different owners -> the existing
  `concurrent_trigger_side` at the initiative seat (Cleave vs Counterattack). s132 CL1-CL3, CPC1-CPC2.
  CLEAVE + PROTECTION's remainder: nothing left (S126 built both answers). The retaliation Cleave
  (`_drain_retaliation_cleave`) is unchanged.
- **Bombardment + Pull** (FAQ p33 "... does its owner choose in which order both abilities resolve? A:
  Yes."): the splash is a one-shot owned priority-3 handler of the attack's ordered fire (effects/
  skills.lua bombardment resolver), `seq` 0 so an unasked order keeps the splash first. s132 BP1-BP2.
- **Cataclysmic Blast** (FAQ p17 CATACLISMIC BLAST "who decides the order in which the damage is dealt
  to each unit? A: The player who played the spell."): `Spells._damage_in_caster_order` -- with two or
  more units the caster picks the next unit through the existing `action_select_spell_target` (compelled,
  no Cancel; prompt "Cataclysmic Blast — choose the next unit to damage"); that unit is damaged (and
  defeated) before the next pick; one unit: no prompt. Choice taken (the FAQ names the chooser, not the
  mechanism): picks interleave with the damage. s132 CB1-CB2.

**Decision types (for the bot):** none added or removed. CHANGED timing/meaning: `cleave_attack` is now
raised INSIDE the killing attack's drain (before the attack's callback; between Onslaught attacks), and
can follow a `concurrent_trigger_order` / `concurrent_trigger_side`; `concurrent_trigger_order` now
offers Cleave, Hit and Run and Bombardment (its splash) as options; `concurrent_trigger_side` now arises
for Cleave vs Counterattack / Riposte; `action_granted_move` (Hit and Run) is now also raised for the
bearer's owner on a defeat outside its activation (Dire, its retaliation, a splash) -- the seat may be
the NON-active seat; `action_select_spell_target` is now also raised mid-resolution of Cataclysmic
Blast (`context.card_name` "Cataclysmic Blast", `valid_targets` = the units still to be damaged,
`mandatory` true). **Functions whose result changed:** NEW `Templates.offer_hit_and_run`,
`Spells._damage_in_caster_order`, `Combat._lethal_ctx`; `Combat.process_defeat` (payload `lethal_context`,
`after_removal`); `Phases._drain_cleave_attacks(uid, after_fn, opts)`; `Actions.has_free_melee_attack`
no longer reads true after a kill (the grant is spent in the drain); the retaliation damage context
carries `source_context.retaliation = true`.

## 1g. S133 (2026-11-15): Spell Immunity attacker, Last Wail, Deathshroud Mire, offer points, S131's open risk

`spec/s133_faq_spec.lua` (17 examples, one `describe` per item, real CARD_DB rows; 12 mutations on a copy, all
red). Item by item:

- **Spell Immunity on an attack BY an immune unit** (FAQ SPELL IMMUNITY + SHIFTING WINDS / + BREWING FATE /
  + DISEMBODY, each "No, unless the unit with Spell Immunity allows it."): `_gate_swift_immunity`
  (effects/spells_swift.lua) asks the window's `attacker_id` FIRST for the three effects
  (`_ATTACKER_IMMUNE_EFFECTS`: redirect_ranged, brewing_fate, graze_and_move), through the existing
  `spell_immunity` decision; ignore voids the swift; a Winds redirect onto the attacker is asked once. Both
  swift doors (reactive, and proactive with the inherited window context). s133 SI1-SI5.
- **Ihreniv / Last Wail** (FAQ IHRENIV: "can it perform an ability that costs AP through its Last Wail
  action? A: Yes."): PARTLY. `APSkills.grant_refusal(def, budget, grant)`: a grant with `last_wail = true`
  (effects/legacies.lua) lifts `cap_per_level` (Curse, Pray) and `spell_focus` -- the Wail IS the Spirit's
  own sub-activation, so they write the right activation. NOT lifted: the picker skills (Teleport, Relocate,
  Overrun, Spell Recall, Reforge, Necromancy, Call Spellbound, Fervor, Soul Tithe -- the granted loop has no
  picker for them) and Battle Cry (its grant would be pushed onto the discarded sub-activation). No Spirit
  prints an excluded skill; they reach a Spirit only through items (Sacred Prayerbook, Seal of the Nexi,
  Avakran Flute, Ring of Time, Umbral Cloak). s133 LW1-LW2.
- **Deathshroud Mire** (FAQ p18 "charge an enemy on this terrain? A: Only if it can trace LoS."; SKILL_DB
  Obscuring "Only units on this terrain can trace line of sight through it."): `Movement.validate_charge`
  refuses "obscured by terrain" through `Terrain.check_obscuring` (the ranged term, centre line, a charger
  on the piece waived; Veilpiercer not honoured -- "during a ranged attack"). NOT changed: "Obscuring blocks
  LoS for abilities and spells" -- no ability or spell traces LoS except shifts (`Movement.has_shift_los`:
  the Shift action and Trample Through), which ignore Obscuring; not in this brief. The halfway-inside entry
  stays UNCLEAR (its diagram is pictorial). s133 DM1-DM3.
- **Brutal Outburst** ("Can you play this spell before resolving effects that trigger when you activate a
  unit (such as the Regeneration ability)? A: Yes."): NEW `SpellsSwift.offer_activation_start_swifts`,
  called on the async activation commit after the two activation-start windows and before
  `on_activation_start` -- the `proactive_swift_window` decision with `context.step = "activation_start"`,
  the active seat first, once per seat, cards `SpellsSwift.ACTIVATION_START_SWIFTS` (Brutal Outburst
  only); not to a bot seat. NOT built: "If this spell defeats an enemy during its activation, does that
  activation immediately end? A: No. ... my opponent can still play a channel spell? A: Yes." -- the engine
  ends an activation whose unit is removed; an activation without its unit is new state (design). s133 BO1-BO3.
- **Everkeep Reliquary** ("claim another relic while resolving an attack? A: Yes."): NEW
  `Actions.everkeep_attack_offers`, inside `Actions.perform_attack` after the attack_declared window (the
  target final) and before the roll: the existing `everkeep_reliquary` decision for each bearer among
  attacker / defender, `context.step = "attack"`; `Phases._prompt_relic_swap(uid, name, { on_done, step })`
  chains back to the attack, and a Pass there does not spend the menu's use. Choice (the entry names no
  step): one offer per attack, before the roll. s133 EK1-EK2.
- **Soul Tethering** ("When can I use the Soul Tethering ability? A: Anytime during any activation and in
  response to any game step."): NOT built -- the entry names no specific step, and the brief excludes a
  general any-time offer.
- **Shadow Shroud** (FAQ "If I equip this attachment to a unit as it deploys, can it already benefit from
  the Ambush ability to deploy on Concealing terrain? A: Yes."; RB p9 "their incoming units and items all
  enter the battlefield at once"): NOT built. The engine has no item declared for a staged unit (staging is
  unit cards; items are equipped in the equip step after placement), so the smallest literal version
  needs a new declaration (a deploy answer shape and its HUD) -- a design choice.
- **Soul Mimicry's activation-end shed** (S131's open risk): checked, no code change. The shed Amulet of
  Vigor takes the Knight to -1; `_settle_hp_loss` runs `Combat.process_defeat`, the opponent scores, the
  activation ends and exactly one `action_select_unit` is raised for player2 -- with the source active and
  with the mimic itself active. s133 SMY-sh, SMY-kn.

**Decision types (for the bot):** none added or removed. CHANGED timing: `proactive_swift_window` is also
raised before `on_activation_start`, at the ACTIVE seat and then the other (`context.step =
"activation_start"`, Brutal Outburst only); `everkeep_reliquary` is also raised inside an attack, for an
attacker or a DEFENDER bearer (`context.step = "attack"`); `spell_immunity` is also raised for the ATTACKER
of a Shifting Winds / Brewing Fate / Disembody. **Functions whose result changed:**
`Movement.validate_charge` (and `can_charge_any`, `reactive_charge_targets`, the charge door, inheriting
it); `APSkills.grant_refusal` / `get_grantable_skills` (third arg `grant`); NEW
`SpellsSwift.offer_activation_start_swifts`, `SpellsSwift.ACTIVATION_START_SWIFTS`,
`Actions.everkeep_attack_offers`; `Phases._prompt_relic_swap` (third arg `opts`). In-TTS scenarios: none
pinned the old behaviour (searched lua/test_harness.lua). HUD: the two prompts name the new step.

## 2. Entry-by-entry

### Rulebook section (FAQ pp10–14) and July rulebook rows

| Entry | Class | Code / spec | Note |
|---|---|---|---|
| ACCURACY (ACC can lower a roll) | MATCHES | combat.lua (d20 + ACC, unclamped); templates_spec "Aura of Fear -2 ACC…" | |
| ACTIONS (an extra action spends no AP) | MATCHES | actions.lua (grant budget); actions_spec "perform_attack {free=true} skips AP" | |
| ALLEGIANCE ×2, NEMESIS | N/A | engine_mode.lua (Clash only) | |
| ATTACHMENTS (swap once per deploy phase) | MATCHES | phases.lua swap ledger; phases_spec "records the once-per-phase ledger" | |
| ATTACK ×8 (POW on grazes; crit POW once; melee needs LoE, not LoS; crit graze: no POW, extra damage yes; ranged units melee; RNG 0 + bonus RNG shoots; ranged while engaged provokes; shoot at a unit engaged elsewhere; LoS/RNG checked only at declaration) | MATCHES | combat.lua resolve_attack / validate_*; stat_mods_spec, s53, s76_q2, s104, s54_ca32, actions_spec | Melee-LoE, the engaged-elsewhere target and the declaration-only check have no spec |
| CARDS ×3 (no maximum hand size; revealed cards stay in the deck; drawing 2 from a 1-card deck in setup loses) | MATCHES | phases.lua draw / loss; spells_spec "Rewrite Destiny"; integration "empty deck during refresh triggers loss" | |
| CHANNEL SPELLS ×3 (not before selecting the unit; not before "whenever you activate" triggers; not between a charge's move and its attack) | MATCHES | phases.lua (offered after the activation-start drain; no prompt inside a charge); spells_spec "rejects channel when not own activation" | |
| CHARGE p11–12 (in melee reach + LoE, not base contact; LoS only until declared) | MATCHES | movement.lua validate_charge / charge_landing_point; movement_spec "rejects charge without LoS" | |
| Rules row 21 Charge (RB p12/p22: "able to get in melee reach with 2x [SPD]"; the base stays on the traced LoS trajectory) | FIXED S128 (owner call, Q4 + Q5) | movement.lua `_validate_charge_raw` (rim <= 2xSPD + `Combat.melee_reach`), `charge_landing_point` (reach stop = the unit's reach), `Movement.on_charge_trajectory` (clause 3b of `validate_charge_destination`); phases.lua `_charge_landing` / `_action_charge_drag` (the unit's reach) | s128 C1-C5, P1-P4; s60 F6b/F7 amended (flank landings refused), s59 C, s61 V5/D5-D7/R9/R10, s77 B1/F1, s92 P, movement_spec amended |
| DEPLOY ×3 (deploy engaged; with attachments; no swap) | MATCHES | movement.lua / phases.lua; phases_spec "refuses engaged units…" | |
| DISCARD (leaving the battlefield is not discarding) | MATCHES | combat.lua process_defeat fires no on_card_discarded | no spec |
| ENGAGEMENT (engaged with both) | MATCHES | engagement.lua; engagement_spec "handles multiple engaged pairs" | |
| HEALTH (+HP does not heal) | MATCHES | effects/registry.lua `_sync_max_health`; registry_spec "Amulet of Vigor…" | Losing +HP: FIXED S128 (next row) |
| HEALTH (RB p27 "Health: A unit's health is their [HP] minus the damage they have suffered.") -- losing +HP | FIXED S128 (owner call, S126-Q9) | effects/registry.lua `_sync_max_health` (health falls by the HP lost, every source), `_settle_hp_loss` (0 or less -> defeated; held through a swap / Shatter / Barter, silent for a unit leaving play) | s128 HP1-HP6; registry_spec two examples amended |
| HUSK (obstacle) | MATCHES | movement.lua; movement_spec "…clips a husk" | |
| INITIATIVE (deploy second, activate first) | MATCHES | phases.lua; phases_spec "choosing the opponent (deferring)" | |
| ITEMS / MASTERY ×3 | MATCHES | S121 row 1–2; combat.lua defeat mastery; spells_spec "banishes ally … without mastery" | |
| LINE OF EFFECT ×3 / LINE OF SIGHT ×3 | MATCHES | movement.lua is_within (LoE); abilities/spells never call has_los; S121 row 5 | Obscuring vs abilities: see DEATHSHROUD MIRE |
| MOVE ×2 (passing nearby: not interrupted, not engaged; no moving through allies) | MATCHES | engagement from end positions; movement_spec "friendly units block" | |
| REINFORCEMENT ×2 (only allies you own; several next to one ally) | MATCHES | movement.lua; s58 anchor clauses | |
| Reinforcement — the engine also requires an anchor "from a previous round" | MATCHES (S128 re-read) | movement.lua `not unit.deployed_this_round`; movement_spec "rejects when nearby ally deployed this round" | July RB p9, full paragraph: "only units already on the battlefield from a previous round can call reinforcements" and "a unit being deployed cannot call reinforcements during that same deploy phase." The earlier quote was truncated |
| RELICS ×3 (must claim; cannot drop; a nameless relic effect is not an ability) | MATCHES | S121 row 3; no drop path; copy effects read printed skills only | no spec for the last two |
| RETALIATION ×4 (forgo when provoked; the move happens after; all engaged enemies retaliate; passing nearby does not provoke) | MATCHES | combat.lua retaliation_offer; engagement.lua; s52_ca26 | |
| SIDE DECK (no Seekers) | NOT IMPLEMENTED | setup.lua skips the "Side Deck"; no swap window (diff row 10 too) | |
| UNITS ×2 (no maximum; cannot exhaust an exhausted unit) | MATCHES | templates.lua; templates_spec "…already exhausted" | |
| Row 12 Counterattack range | MATCHES | combat.lua retaliation_range; S121 row 9 | |
| Row 11 a removed model's abilities stop | UNCLEAR (unverified) | — | no spec; not traced |
| Row 13 X COST CARDS | MATCHES (S126) | effects/pack_spells_a.lua `ld_max_x` | Re-read in S126: every free-cast door (Spell Recall, Spell Plunder, Rippling Potential, Echo of Sarstan) takes basic/elite only, and the engine's one X card (Liastrum Decimation) is UNIQUE, so no free X cast is reachable; a paid X is >= 1 (owner ruling 2026-11-15, `Spells.valid_x`, slot min 1). s126 X1-X2 |
| Row 14 Resolving Spells (sentence by sentence; origin lost → no targets) | UNCLEAR (Q8) | Phases._walk_target_slots takes every slot before payment | |
| Row 15 spell LoE to subjects | MATCHES | movement.lua is_within_position; S121 row 5 | |
| Rows 17/18 move measuring, no overlap | MATCHES | movement.lua | |
| Row 19 tall threshold (> 1" vs ≥ 1") | UNCLEAR | regions are hand-authored `tall`/`short` | no height model |
| Row 22 retaliation repeated / Row 23 defeated mid-action | MATCHES | engagement.lua; s52_retaliation_callers | |
| Row 24 terrain per piece | MATCHES | terrain.lua; s63 H4 | |
| Row 25 shift and terrain (RB p13: effects apply "if the line traced for the shift crosses through the terrain") | FIXED S128 (owner call, S126-Q8; R-S63-1 overridden for shifts) | terrain.lua `Terrain.shift_line_crosses_terrain` (centre line, per polygon; a polygon the origin base overlaps is exempt), read by the Hazardous move handler for `traversal = "line"`; phases.lua `_action_shift` and effects/spells.lua Trample Through emit it | s128 SH1-SH5; s63 E3/E6 amended. Hazardous is the only terrain effect with a move trigger (Boosting is positional) |
| Row 26 entering Boosting terrain | MATCHES | movement.lua SPD read at move start; s113 | |
| Row 28 relic victory | UNCLEAR | endgame.lua (needs no active husks; end-of-round check) | |
| Rows 30–36 terms (Absorb, Ally/Enemies, Damage, Repeat, Prevents, Discard) | MATCHES | | Reduce: handlers subtract from the running amount (UNCLEAR). Health: see WILL OF THE FORGE |
| Row 37 sigils | NOT IMPLEMENTED | no deck-legality check | |
| Row 38 one item | MATCHES | effects/registry.lua; registry_spec "blocks third item even with Man-at-Arms" | |

### Cards section (FAQ pp15–25)

| Entry | Class | Code / spec | Note |
|---|---|---|---|
| ANDRAVON: not a retaliation; both attacks; ranged allowed; no AP-ability attack | MATCHES | effects/legacies.lua DR; s75_f2 "DR."; s76_verifier V-L01 | |
| ANDRAVON: triggers Counterattack / Riposte | FIXED | s125 DR1–DR4 | |
| ANDRAVON: not on absorb / reduce / Resistance + Protection | FIXED | s125 DR5–DR7 | |
| ANDRAVON: one card per Protection | MATCHES | legacies_spec "prevents no more than the incoming damage" | |
| ANSWER THE CALL ×3 | MATCHES | effects/spells.lua; s109 | |
| ARK OF LAMENTATION ×3 | MATCHES | effects/legacies.lua Ark's Vision / Warding Insight | s135 W1-W2; s286 (owner ruling 2026-12-23: the card Ark's Vision drew is not placed, no second look; a revealed card not drawn is placed top or bottom, the follow-up's "Yes"; docs/decisions.md) |
| ASTARIAN PATHWAYS ×3 | MATCHES | movement.lua (bonus before doubling); terrain.lua | s66 stacking |
| BACK FOR MORE: echo for the unit; a relic equip grants mastery | FIXED S126 | effects/spells_swift.lua (no unit echo charged; relic moved as `transfer`, no +10); s32 pins it | spells_swift.lua back_for_more charges the unit's echo (picker offers only an affordable unit) and the relic equip pays `RELIC_CLAIM_MASTERY_BONUS`. s126 BM1-BM2; s32 amended |
| BACK FOR MORE: no attachment / swap | MATCHES | | |
| BARTER: may equip an engaged unit | MATCHES | effects/spells.lua (no engagement check) | |
| BARTER: not returning an item reshuffles the revealed item | FIXED S130 | effects/spells.lua Barter def slots 2-3, `_resolvers["barter"]` | The return is a choice (`"none"` reshuffles); any owned item in play; S31 ruling 1's automatic return overridden. s130 BT1-BT5 |
| BOOTS OF CELERITY | MATCHES | engagement.lua; phases.lua | no spec |
| BRUTAL OUTBURST: target an enemy | MATCHES | effects/spells.lua | |
| BRUTAL OUTBURST: after the roll | UNCLEAR | effects/spells_swift.lua R-9 quiet points | |
| BRUTAL OUTBURST: the activation does not end on the kill; before Regeneration | before Regeneration FIXED S133; the kill half open | spells_swift.lua `offer_activation_start_swifts` (actions.lua activation commit); state.lua end_activation_if_active | Section 1g, s133 BO1-BO3. The kill half ("does that activation immediately end? A: No") needs an activation without its unit (design) |
| CALL TO ARMS | FIXED | s125 CA1–CA2 | |
| CATACLYSMIC BLAST (the caster orders the damage) | FIXED S132 | effects/spells.lua `Spells._damage_in_caster_order` | Sequential "next unit" pick (`action_select_spell_target`), damage interleaved; one unit: no prompt. s132 CB1-CB2; spells_spec (4 examples) and in-TTS `spells.persist_aoe_sequential` amended |
| CORPSE EXPLOSION ×2, GIFT OF FLESH | MATCHES | effects/spells.lua | |
| DEATHSHROUD MIRE: through another mire; Ambush ×2; Obscuring does not block LoE | MATCHES | terrain.lua; s28_ambush_deploy | |
| DEATHSHROUD MIRE: "cannot trace LoS to any part of the unit through the mire" | UNCLEAR | terrain.lua (one centre line) | |
| DEATHSHROUD MIRE: charge only with LoS; Obscuring blocks LoS for abilities and spells | charge FIXED S133; abilities/spells open | movement.lua validate_charge reads `Terrain.check_obscuring` | Section 1g, s133 DM1-DM3. Only shifts trace LoS among abilities/spells (`has_shift_los`: Shift, Trample Through), and they ignore Obscuring -- not changed |
| DECREE OF VALCARIS, DEMANIFEST ×2 | MATCHES | effects/spells.lua; S121 row 4 | |
| DIMENSIONAL BREACH ×4 (`CARD_DB["Dimension Breach"]`) | MATCHES | effects/spells.lua; s103 | |
| DUPLICATE ×3 | MATCHES | effects/spells.lua `_deploy_unit` | no spec |
| ECHO OF SARSTAN (not against Recoil) | MATCHES | Recoil damage has no `attack` source | no spec |
| EFFIGY OF CHAOS ×4 | FIXED / MATCHES | s125 CI1–CI5 | |
| EFFIGY OF CHAOS: Death's Whisper before Chaotic Impulse | FIXED S126 | both on_unit_defeated priority 3, a §14.4 order choice | events.lua `Events.fire_ordered`: when both trigger, Chaotic Impulse leaves the order choice and resolves right after Death's Whisper (place_held). s126 DW1 |
| ENFORCE BALANCE (the opponent chooses) | MATCHES | effects/spells_swift.lua | |
| ENTRAP THE MIND ×2 | MATCHES | S121 row 8 | |
| EVERKEEP RELIQUARY (claim mid-attack) | FIXED S133 | actions.lua `everkeep_attack_offers` (after attack_declared, before the roll); phases.lua `_prompt_relic_swap` opts | Section 1g, s133 EK1-EK2. Choice: one offer per attack, attacker and defender bearers |
| EVERLASTING HEART | MATCHES | S121 row 4 | |
| FANG OF THE DAMNED, FORCED MARCH, FORTUNE'S FAVOR | MATCHES | | no spec |
| IHRENIV (Last Wail may use an AP ability) | PARTLY FIXED S133 | effects/skills.lua `grant_refusal(def, budget, grant)`; legacies.lua `last_wail = true` | Curse / Pray / Spell Focus lifted inside a Last Wail (s133 LW1-LW2). Still excluded: the picker skills and Battle Cry (section 1g) |
| NOXIOUS FLESHGARDEN ×2, + Relentless Surge, + Cleave/Knockback, + Soul-Stitcher | MATCHES | terrain.lua; s63 H4; s59 B4 | |
| REAPER'S EDGE; + EFFIGY | MATCHES | combat.lua; effects/legacies.lua (`data.banished`) | no spec |
| RING OF TIME ×2 | MATCHES | effects/skills.lua spell_recall | |
| RESONANT GUARD | MATCHES | effects/spells_swift.lua | |
| RETRIBUTION: full damage; two copies | MATCHES | effects/spells_swift.lua | no spec |
| RETRIBUTION: "Can I play Retribution before suffering damage? A: No." | FIXED S126 | effects/spells.lua (damage_about_to_be_dealt window, pre-reduction amount) | New `damage_suffered` reactive window (combat.lua, after the health write, attack damage, 4-arg callers); Retribution's def moved to it; `amount` = damage suffered, overkill included. Echo of Sarstan can no longer tutor it. s126 RT1; s32/s73/s28 amended |
| RUNEFOLD ×2, + REVERSION | MATCHES | effects/legacies.lua; s28_runefold | |
| RUSH OF SALVATION (may absorb more than its health) | FIXED S126 | actions.lua `absorb = math.min(result.damage, absorber.health)`; s55 A4 pins the opposite | actions.lua and templates.lua (Devastate/Rend extra): the absorber takes the whole figure, nothing overflows (R-S55-1a overridden). s126 RS1; s55 amended |
| SECOND WIND, STARCAST HALLS, TEMPEST SCEPTER, VEILPIERCER | MATCHES | effects/spells.lua; combat.lua; s54 A8 | |
| SHADOW SHROUD (Ambush when equipped on deploy) | DIFFERS (open, question) | bridge.lua (attachment Ambush ignored "by design"); s28_ambush_deploy | Not changed: items are equipped after placement in the engine's deploy phase; Ambush from an item at placement needs a deploy-order change. Question S126-Q7 |
| SHATTER ×2 | MATCHES | effects/spells.lua; S121 row 1 | |
| SHIFTING WINDS ×4, + TEMPEST SCEPTER ×3 | FIXED S126 | effects/spells.lua filter uses validate_attack_geometry; actions.lua traces the Tempest path to the new target | spells.lua slot + spells_swift.lua resolver: only the card's 6" of the original target (attacker included, no range/LoS; R-S54-2 overridden). Tempest Scepter traces its line to the DECLARED target (`redirected_from` on on_attack_resolved) and never attacks it. s126 SW1-SW2, TP1 |
| SOUL STITCHER: needs a basic Fallen ally; once per activation | MATCHES | effects/legacies.lua | no spec |
| SOUL STITCHER: "Anytime during any activation and in response to any game step." | DIFFERS (open) | offered only at an owned ally's activation start | Not changed: "any time, in response to any game step" needs offers at every step (design). Question S126-Q6 |
| STORM'S EYE ×3 | MATCHES | effects/registry.lua; effects/legacies.lua; phases.lua (3" cap) | |
| THUNDEROUS DEVASTATION (turns a critical graze into a hit) | FIXED S126 | effects/spells.lua ruling R3.2; s35_thunderous | spells.lua: a crit_graze is upgraded to a plain hit (R3.2's crit-graze half overridden). s126 TD1; s75_f2 amended |
| THUNDERSTEPS | — | flavour | |
| TRIAL OF STONE: tie → nobody draws; absorbed counts | MATCHES | effects/spells.lua | |
| TRIAL OF STONE: counted after reduce/prevent | FIXED S126 | effects/spells.lua compares raw `result.damage` | spells.lua trial_of_stone + combat.lua `context.tally`: each side counts damage after reductions/preventions, absorbs included (`payload.absorbed_amount`). s126 TS1-TS2; s37 amended (defender gone = 0-0, nobody draws) |
| WILL OF THE FORGE: one item per instance; after the hit/graze is known; own item no mastery | MATCHES | effects/legacies.lua; s44_ca52; s92; S121 | |
| WILL OF THE FORGE: Hamerhaft's draws after staging | FIXED S126 | effects/legacies.lua (a draw per equip); s43_ca50 | legacies.lua: in the deploy phase the offers are held and raised one at a time when the seat finishes (Phases._deploy_player_done), before the hand-off. s126 WF4; s43 amended |
| WILL OF THE FORGE: a destroyed item's POW / damage no longer applies | FIXED S126 | effects/legacies.lua (only ±2 applied) | legacies.lua Caldera's Fist recomputes the attacker's damage without the item (`Legacies._attack_damage_now`). s126 WF1 |
| WILL OF THE FORGE: an HP item destroyed to 0 → defeated, deals no damage | FIXED S126; generalised S128 | effects/registry.lua `math.max(1, …)` floor | registry.lua `_health_follows_hp` (raised around Caldera's Fist's unequip; since S128 it means "the caller handles the defeat"): the bearer is defeated and the attack deals 0. S128: every other +HP loss follows too (`_settle_hp_loss`). s126 WF2, s128 HP1-HP6. S284 (owner, 2026-12-23): "deals no damage" now holds for every attacker defeated or removed before its damage, whatever defeated it (`Combat.attacker_fallen` in `Combat.apply_damage`); s284 |
| WILL OF THE FORGE + REBOUNDING THROW | FIXED S126 | the throw's damage is `source = "spell"`; Caldera's Fist needs `attack` | The throw's damage carries `rebounding_throw` + the thrower; Caldera's Fist answers it; a destroyed item is not returned. s126 WF3 |
| REBOUNDING THROW (thrower defeated → no return) | MATCHES | effects/spells.lua | The throw never provokes, so the case cannot arise. Since S259 an engaged thrower's free hits can defeat it first: no throw, no return (`self_defeated`). S284: a thrower defeated later, before its damage, deals none (`Combat.attacker_fallen`) and its item, discarded by the defeat, is not returned |
| Errata texts (Disembody, Enforce Balance, Heartstab Blast, Consume Carcass, Soul-Stitcher, stat attachments) | MATCHES in behaviour (S126) | cards.lua | Enforce Balance FIXED S126: `Spells.enforce_balance_legal` in can_play_spell (s126 EB1-EB2; spells_swift/s74/s77/s78/s79 fixtures amended). Disembody / Heartstab CARD_DB text is the old wording |

### Abilities section (FAQ pp26–31)

| Entry | Class | Code / spec | Note |
|---|---|---|---|
| BATTLE CRY, CLEAVE (immediately), COUNTERATTACK ×3, RIPOSTE ×3 | MATCHES | effects/skills.lua; effects/templates.lua; templates_spec; regression_retaliation_cleave | |
| CLUMSY ×3 | MATCHES | effects/registry.lua; endgame.lua; registry_spec | gaining Clumsy: no spec |
| CURSE (3+ players) | N/A | | |
| DIRE, NOXIOUS FUMES (each instance) | MATCHES | effects/templates.lua; s66_g1 N10 | Dire: no spec |
| FEIGN OPENING | FIXED | s125 FO1–FO3 | |
| FLYING ×3 | MATCHES | movement.lua; s60 | |
| FRENZIED ×2 | FIXED / MATCHES | s125 FR1; s97 R7 | |
| HEAL (target itself) | MATCHES | S123 ruling 2 | |
| HIT AND RUN: outside its activation; triggered by abilities (Dire); + ONSLAUGHT; + CLEAVE (order, re-trigger, two moves) | FIXED S130 + S132 | effects/templates.lua (`_create_hit_and_run_defeat_handler`, `Templates.offer_hit_and_run`, the Cleave / Hit and Run thunks); combat.lua `process_defeat` (`lethal_context`, `after_removal`) | s130 HR1-HR2; s132 HR3-HR7, CL1-CL3 |
| KNOCKBACK ×2 | MATCHES | effects/registry.lua | ranged: no spec |
| MAN-AT-ARMS (losing it keeps the items) | MATCHES | no unequip on skill loss | no spec |
| NECROMANCY ×3 | MATCHES | effects/skills.lua | no spec |
| ONSLAUGHT ×2 | MATCHES | action_ui_spec | |
| OVERWATCH: before the charge attack | MATCHES | phases.lua `_move_continuation`; phases_spec "charge: an inline Overwatch prompt is not clobbered" | |
| OVERWATCH: provokes the engaged enemy | FIXED | s125 OW1–OW2 | |
| PERSIST ×2, PRAY ×2, RALLY ×3, REFORGE, RELOAD, SPELL STRIKE | MATCHES | skills_spec; s35_reforge | |
| PROTECTION: no re-absorb; + PERSIST | MATCHES | effects/templates.lua; s55 F4d | |
| PROTECTION: one absorber ("all damage must be absorbed by one single unit") | FIXED S126 | effects/templates.lua: after a partial absorb, a second protector is offered the overflow | templates.lua: a second Protection is not offered once any unit absorbed (`payload.absorbed`). s126 PR1 |
| PROTECTION + RESISTANCE ×2 | FIXED S126 | effects/templates.lua: the absorb writes health directly (the protector's Resistance never applies) and takes the already-reduced amount | templates.lua: the absorb is taken from the figure before the target's reductions (`payload.reduced_by`) and the protector's own reductions apply (`Templates.reduced_for`). s126 PR2-PR3; s103 amended |
| SINGLE MINDED ×2 | FIXED / MATCHES | s125 SM1; s97 M1c / R8 | |
| SPELL IMMUNITY ×4, + Corpse Explosion ×3, + Arcane Mirroring, + Shifting Winds (redirect TO it) | MATCHES | effects/spells.lua; s28_immunity_dedup | |
| SPELL IMMUNITY + Shifting Winds (an attack BY it), + Brewing Fate, + Disembody, + Ravenous Swarm | FIXED (Ravenous Swarm S126; the other three S133) | effects/spells_swift.lua `_gate_swift_immunity` (`_ATTACKER_IMMUNE_EFFECTS`); effects/spells.lua Ravenous Swarm | Ravenous Swarm: s126 RV1. The three attack swifts ask the window's attacker first (s133 SI1-SI5) |
| SPIRIT MASTER: the retaliation hits the Spirit; + POWER+1 | MATCHES | effects/skills.lua spirit_master; s71 E7; s53 | |
| SPIRIT MASTER: attachment abilities (the master's pass on, the Spirit's do not) | FIXED S130 (`EffectRegistry.lend_attachment_abilities`; s130 SM1-SM3) | effects/skills.lua forwards stats only; the proxy's own ACC modifiers and attack abilities still apply | Not changed: which of the proxy's own modifiers are "its attachments' abilities" (vs enemy auras on it) and forwarding the master's attachment trigger abilities is a model choice. Question S126-Q4 |
| SPIRIT MASTER + BERSERK (Berserk follows the SPIRIT's health) | FIXED S126 | effects/skills.lua pow_mod forwarder reads the master's health | stat_mods.lua `own_half_hp`: under the Spirit Master forward (`context.proxy_id`) it reads the Spirit's health. s126 SB1-SB2 |

### Specific interactions (FAQ pp32–37)

| Entry | Class | Code / spec | Note |
|---|---|---|---|
| BOMBARDMENT + PULL (the owner orders them) | FIXED S132 | effects/skills.lua bombardment resolver: the splash is a one-shot ordered trigger | `concurrent_trigger_order` (Bombardment vs Pull). s132 BP1-BP2 |
| ANDRAVON + PHASING | MATCHES | s103 | |
| NECROPHAGE + REGENERATION | MATCHES | effects/necrophage.lua N3 | no Regeneration spec |
| PRICE OF DEVOTION + DEATH THROES: no prevention | MATCHES | effects/spells_swift.lua | |
| PRICE OF DEVOTION + DEATH THROES: Death Throes before the heal | FIXED S126 | effects/spells_swift.lua (the heal runs before process_defeat) | spells_swift.lua price_of_devotion: the sacrifice's defeat first, the heal in its completion (S35 Stage A order ruling overridden). s126 PD1; s35_stage_a amended |
| ENTRAP THE MIND + ESSENCE BINDER | MATCHES | S121 row 8 | |
| EFFIGY + CONSUME CARCASS; CLEAVE + PRICE OF DEVOTION; CLEAVE + KNOCKBACK + FLESHGARDENS; SOUL-STITCHER + FLESHGARDENS; RELENTLESS SURGE + FLESHGARDENS | MATCHES | | |
| MARTYR'S BLESSING + BRUTAL OUTBURST; CONSUME CARCASS + NECROMANCY | DIFFERS (probable, open) | the R-9 rule opens no window inside a declared step | |
| PROTECTION + PERSIST | MATCHES | | |
| CLEAVE + PROTECTION: an enemy not nearby the attacker → no Cleave | MATCHES | actions.lua | by omission |
| CLEAVE + PROTECTION: an enemy nearby the attacker, defeated by its absorb → Cleave | FIXED S126 | effects/templates.lua `settle_absorber_defeat` never reaches the attack's `defeated` | templates.lua: a Protection absorber an attack's damage defeats nearby the attacker sets `protection_defeated_nearby` on the attack (actions.lua), which Cleave's trigger accepts. Cleave only. s126 CP1-CP2 |
| CLEAVE + PROTECTION + COUNTERATTACK ("The player with initiative chooses.") | FIXED S132 | effects/templates.lua: Cleave queues in the ordered fire; `concurrent_trigger_side` at the initiative seat | s132 CPC1-CPC2 |
| SPIRIT MASTER + BERSERK / + POWER+1 | see the abilities section | | |

## 3. Older rulings overridden by the FAQ in S125

- **The S24 Stage 8 "named blocker" (Chaotic Impulse refuses a channel off-turn) and its free cast.** Overridden by FAQ EFFIGY OF CHAOS.
- **Ruling SA-b, for Overwatch only.** Overridden by FAQ OVERWATCH. SA-b stands for Cleave's retaliation follow-up and for spell-granted and mirrored attacks.
- **"A free attack provokes no Counterattack" (SA-b / S66 / R-13), for Divine Retribution only.** Overridden by FAQ ANDRAVON. Battle Cry, Valorous Command, Cleave and Overwatch are unchanged.
- **Ruling FO-a (Feign Opening's retaliation can be forfeited).** Overridden by FAQ FEIGN OPENING.
- **S97 "a charge counts as an attack action" under Single Minded.** Overridden by FAQ SINGLE MINDED.
- **The S29 Frenzied gate, which refused a channel.** Overridden by FAQ FRENZIED.
- **Divine Retribution firing on a Resistance reduction to 0** (combat_spec, the S24 measurement). Overridden by FAQ ANDRAVON.

## 3b. Older rulings overridden in S126

- **R-S55-1a** (Rush of Salvation absorbs up to its health, the rest overflows; docs/architecture/
  engine_contracts.md) -- overridden by FAQ RUSH OF SALVATION. R-S55-1d (Devastate/Rend extra follows
  the absorber) stands, now whole.
- **R-S54-2** (a Shifting Winds redirect must be shootable by the attacker; engine_contracts.md) --
  overridden by FAQ SHIFTING WINDS.
- **R3.2, its crit-graze half** (Thunderous Devastation: a natural crit graze uses the buff with no
  upgrade; docs/progress/phase_2w.md, effects/spells.lua) -- overridden by FAQ THUNDEROUS DEVASTATION.
- **S35 Stage A order ruling** (Price of Devotion: heal before the sacrifice's defeat;
  phase_2w.md, effects/spells_swift.lua) -- overridden by FAQ PRICE OF DEVOTION + DEATH THROES.
- **S43 fix round 1 order** (Hammerhaft's draw prompt at the equip, ahead of the deploy panel;
  docs/progress/phase_2ae.md) -- overridden for the deploy phase by FAQ WILL OF THE FORGE.
- **S24 Stage 8 / S125 Q1** ("otherwise, discard it" covers any unplayed reveal) -- overridden by the
  owner ruling 2026-11-15 (not the FAQ): an unplayed spell stays on top.

## 3c. Older rulings overridden in S128

- **R-S63-1, for shifts** (a shift is a hop, judged at the landing; docs/progress, spec/s63) --
  overridden by the owner's call on RB p13. Teleports, swaps and Places stay hops.
- **S60's "flank landings pass"** (s60 F7 / F6b) -- overridden by the owner's call on RB p12 and its
  Charge Example 2.
- **The 2xSPD rim limit on a charge target** -- overridden by the owner's call on RB p22.
- **The +HP-loss clamp (health floored at 1, capped at the new max)** -- overridden by the owner's call
  on RB p27; it stands only for a unit leaving play, whose health is moot.

## 3d. Older rulings overridden in S132

- **S13 TODO 6 / S71 D-22** (Cleave is a flag drained at the attack's re-prompt point, "no order stake";
  engine_contracts.md, phases.lua) -- overridden by FAQ CLEAVE, CLEAVE + HIT AND RUN and CLEAVE +
  PROTECTION + COUNTERATTACK: Cleave is an ordered trigger of the killing attack.
- **Bombardment's "splash always before Pull"** (effects/skills.lua, S71) -- overridden by FAQ
  BOMBARDMENT + PULL.
- **Cataclysmic Blast's enumeration order** (`pairs`) -- overridden by FAQ CATACLISMIC BLAST.

## 4. Questions for the owner

- **Q1.** Chaotic Impulse, a revealed spell that is NOT played (declined, or it cannot be paid or legally cast): the engine discards it, reading "Otherwise, discard it." as the fallback for anything not played. The FAQ is silent. Keep this?
- **Q2.** Cleave + Protection + Counterattack: the FAQ gives the order to the initiative player. In the engine, Cleave is a flag, not an ordered trigger, so this needs Cleave to become a §14.4 trigger. It also depends on the nearby-absorber Cleave row being fixed first. Build it?
- **Q3.** Barter: owner ruling S31 made the return automatic. FAQ p17 says that when you do not return an item, the revealed item is reshuffled into your deck, so not returning is a real choice. Restore the choice?
- **Q4.** Charge range: RB p22 says "able to get in melee reach with 2x [SPD]". Should a target at a rim distance up to 2×SPD + melee reach be chargeable? Today the limit is a rim distance of 2×SPD.
- **Q5.** Charge path: RB p12 says the base may not leave the traced LoS trajectory, and Example 2 forbids flanking. Today the landing only needs a clear straight chord, and s60 F7 pins that flank landings pass.
- **Q6.** Reinforcement: drop the "anchor deployed in a previous round" requirement? The July RB p9 text we have does not carry it.
- **Q7.** X cost: may a paid X be 0?
- **Q8.** Resolving spells sentence by sentence: today every target is declared before payment. Keep this?
- **Q9.** Shift and terrain: RB p13 ("if the line traced for the shift crosses through the terrain") outranks owner ruling R-S63-1 (landing only). Apply RB p13?

**Answered by the owner 2026-11-15 (S128 brief):** Q3 / S126-Q1 restore the Barter choice (not built
yet); Q4 yes, Q5 yes, Q9 / S126-Q8 yes (a shift that only starts on a piece does not cross it),
S126-Q9 yes (all four built in S128); Q6 keep (RB p9 full paragraph); Q8 keep; S126-Q2..Q7 decided
as worded in the S128 brief (not built yet).

### S126 questions

- **S126-Q1 (Barter).** FAQ p17: "If I do not return an item to my hand (either by not having items on
  the battlefield or by choosing not to), do I reshuffle the revealed item into my deck? A: Yes." -- the
  entry presupposes that not returning is a choice, which the S31 automatic return (kept by your
  2026-11-15 ruling) does not offer; keep it automatic, or restore the choice?
- **S126-Q2 (Hit and Run, Cleave order).** Build Hit and Run as an immediate free move granted per
  defeat (any activation, any source incl. Dire, offered between Onslaught attacks, counted, and
  ordered against Cleave by the owner) -- with Cleave also an ordered trigger so the initiative player
  can order Cleave vs Counterattack -- or keep today's one-flag-per-activation model?
- **S126-Q3 (Bombardment + Pull).** Make Bombardment's splash an ordered trigger (so the existing
  `concurrent_trigger_order` prompt lets the owner put Pull first), or add a dedicated two-option order
  prompt?
- **S126-Q4 (Spirit Master).** Should the proxy lose ALL its own ACC/POW modifiers (including enemy
  auras on it) or only those from its attachments, and should the master's attachment-granted trigger
  abilities (e.g. Knockback from an item) fire on the proxy's attack?
- **S126-Q5 (Cataclysmic Blast).** Ask the caster for the damage order as a sequential "next unit"
  pick, or as one ordered list?
- **S126-Q6 (timing windows).** Brutal Outburst (activation continues after its kill; cast before
  activation-start triggers), Everkeep Reliquary (claim mid-attack) and Soul Tethering ("any time ...
  in response to any game step") all need new offer points -- add them as quiet-point offers at the
  named steps, or as a general "any time" button?
- **S126-Q7 (Shadow Shroud).** Let a staged unit be paired with an item at staging so placement can
  use the item's Ambush, or move the deploy phase's item step before placement?
- **S126-Q8 (Shift and terrain).** Apply RB p13 by judging a shift's terrain effects along the centre
  line (a piece entered only if the traced line crosses it), and does a shift that starts on a piece
  "cross" it?
- **S126-Q9 (Health).** Apply RB p27 "Health: ... [HP] minus the damage they have suffered" to every
  lost +HP (Shatter, a swap, Demanifest), not only Caldera's Fist?
