# December 2026 FAQ: engine check

> Every entry of [faq_december2026.md](faq_december2026.md) that is new or changed in December (the list in
> [rules_december2026_diff.md](rules_december2026_diff.md)), plus the errata pages, held against the engine. Four
> read-only passes, one per section of the FAQ: errata and rulebook (pp4-17), cards (pp18-27), cards and abilities
> (pp27-42), specific interactions (pp43-52). Authority: card text > the official rulebook / FAQ > the owner's rulings
> ("FAQ is above my rulings", owner 2026-11-15). Prepared 2026-12-23.

**Classes.** **MATCHES**: the engine does what the entry says (file:line, and the spec that pins it, or "no spec").
**DIFFERS**: the engine does something else; most were reproduced with a probe spec on real card rows, a few were read
from the code only (the row says so). **UNCLEAR**: the entry itself needs interpretation; a question for the owner.
**NOT IMPLEMENTED**: the engine has no such card or situation (none found). **N/A**: team and multi-player modes; the
engine supports Clash 1v1 only. **CARD TEXT**: the card data still carries the pre-errata wording.

Paths are relative to `lua/` unless they start with `spec/` or `docs/`. A dash in a page column means the report gives
no page. "July check" means the row was classed in `faq_july2026_engine_check.md` and the December report re-confirmed
it by reading the code, not by re-running a spec.

## 1. Counts

The unit is one row of a report's summary table. Where a report folds several Q/A pairs into one row (for example a
pair of questions under one card, or a group of reworded entries), the fold is kept.

| Section | Rows | MATCHES | DIFFERS | UNCLEAR | N/A | CARD TEXT |
|---|---|---|---|---|---|---|
| Errata and rulebook, pp4-17 | 39 | 27 | 0 | 4 | 3 | 5 |
| Cards, pp18-27 | 44 | 36 | 6 | 1 | 1 | 0 |
| Cards (from Neutralizing Ward, p27) and abilities, pp27-42 | 47 | 41 | 5 | 1 | 0 | 0 |
| Specific interactions, pp43-52 | 39 | 30 | 9 | 0 | 0 | 0 |
| Sum of the four reports | 169 | 134 | 20 | 6 | 4 | 5 |
| Rows counted twice (see below) | -5 | -4 | -1 | 0 | 0 | 0 |
| **Total, each entry once** | **164** | **130** | **19** | **6** | **4** | **5** |

NOT IMPLEMENTED: 0 in every section. Two further CARD TEXT notes in the interactions report (Price of Devotion, which
is the same card text as the errata row, and the name "Convoke") are notes, not rows, and are not counted.

Notes on the counting:
- The errata and rulebook section has 37 entries (11 errata, 18 new rulebook entries, 8 changed). Two UNCLEAR
  sub-points (R8a, R8b) hang off R8, whose own row stays MATCHES; they are counted as extra rows, hence 39.
- **Counted once.** The cards report (pp18-27) and the cards-and-abilities report (p27 onward) both cover the whole of
  page 27. Five rows appear in both: NEUTRALIZING WARD "after my opponent has declared the target" (DIFFERS), the
  Neutralizing Ward "no cancel once resolving" row, NOXIOUS FLESHGARDENS (new, p27), NOXIOUS FLESHGARDENS (changed,
  B16) and PACT OF DEMISE. Each is counted once, taken from the cards-and-abilities report, whose Ward row also covers
  Reversion and Runefold Gauntlet. The brief named only Neutralizing Ward as overlapping; the overlap is wider.
- The Neutralizing Ward / Reversion / Runefold Gauntlet entry is one DIFFERS in the totals (the same three-card FAQ
  text under three headings).
- Some DIFFERS rows are one engine behaviour behind two FAQ entries (Andravon + Frailty, For Hate's Sake). The 19
  DIFFERS rows are 19 table rows, not 19 distinct causes.
- "Matches" in section 5 lists 130 rows, one per MATCHES row above.

## 2. Differs: fixed in the December batch 1

Being built; this table states the engine before the fix.

| Entry (page, Q/A) | What the engine did | Code |
|---|---|---|
| ANDRAVON + FRAILTY (p19), entry 1: "If an ally you own with the Frailty 2 ability would suffer 3 damage (before applying Frailty), would using Andravon's Protection trigger Divine Retribution? A: Yes." | Frailty is a synchronous priority-4 handler on `on_damage_about_to_be_dealt`: at fire time the amount is 3, so it adds 2 and the amount becomes 5. Andravon's Protection only queues a continuation, which drains after the whole pipeline, sees 5 and prevents min(3, 5) = 3. Two damage lands, `on_damage_prevented` never fires, Divine Retribution is not offered. Probe: chat "Andravon's Protection prevented 3 of 5", health 10, expected 12. | `effects/spells.lua:4683-4701` (Frailty), `effects/legacies.lua:2590-2793` (Andravon's Protection), `combat.lua:1921` (fire), `combat.lua:2364-2372` (drain) |
| ANDRAVON + FRAILTY (p19), entry 2: "If the damage is fully prevented, does the unit still suffer the extra damage from Frailty? A: No." | Same behaviour as entry 1: Frailty's +2 is added before the continuation drains, so the damage is never judged "fully prevented". Same probe. | as above, plus `combat.lua:1944` (`_apply_after_continuations`) and `combat.lua:1965` (the Trial of Stone / Stone's Dominance tally) |
| TRAMPLE THROUGH (p32): "When determining which units are passed over during the shift granted by Trample Through, do I consider the entire base of the shifting unit rather than only the traced LoS? A: Yes." | `Spells.trample_victims` keeps a unit only if its centre projects onto the origin-destination segment within 0.5 inch of the line, whatever the two bases. Probe: a Raider whose centre was 1.0 inch off the line, bases overlapping up to 1.5 inch, was not a victim. | `effects/spells.lua:6064-6092` (victims), `effects/spells.lua:6168` (damage); Overrun's sweep for comparison: `effects/skills.lua:851-879` |
| EMPOWER SPELL (p36) and WITCHCRAFT (p42): "Does this ability increase the damage dealt by spells that make a unit perform an attack (such as Valorous Command)? A: No." | Both handlers raise any damage with `payload.source == "spell"` during the bearer's activation. Valorous Command and Rites of Might deal `source = "attack"`, so they matched. Trial of Stone and Rebounding Throw deal their attacks' damage as `source = "spell"`, so both were raised, including the defender's swing back at the caster's unit. Probe (Empower Spell 1, Trial of Stone, both hit): Scholar's 3 became 4, Raider's 4 became 5. | `effects/templates.lua:4905-4925`, `effects/templates.lua:4952-4976` (the two handlers); `effects/spells.lua:5512-5514` (Trial of Stone), `effects/spells.lua:5840` (Rebounding Throw) |
| ARK OF LAMENTATION + RUSH OF SALVATION (p52): "Does Warding Insight trigger when I play Rush of Salvation to have another unit absorb damage from an attack? A: No." | `_PREVENTION_EFFECTS` holds `rush_absorb = true`, so a resolved Rush of Salvation raised `warding_insight`. Probe confirmed. | `effects/legacies.lua:2352-2363` (`rush_absorb` at :2359), handler `effects/legacies.lua:4049-4060` |
| ENTRAP THE MIND + RING OF TIME (p44): "While controlling an enemy through Entrap the Mind, can I use Spell Recall from a Ring of Time equipped to that enemy? A: Yes." | Entrap grants the controlled unit a 2 AP granted action. Every AP skill in a grant goes through `APSkills.grant_refusal`, which refuses `discard_spell` (Spell Recall's target filter) as "needs a picker, not available inside a granted action". Not offered, not accepted. Probe confirmed. The same exclusion hides Reforge, Necromancy, Call Spellbound and position skills from Entrap and Last Wail. | `effects/skills.lua:5031-5036`, `effects/skills.lua:5080-5109` (refusal); `effects/legacies.lua:8239-8263` (Entrap's grant); `phases.lua:13106` |
| KNOCKBACK + SWARM (p51): "If a unit with Knockback and Swarm pushes the defender out of engagement with all other allies before dealing damage, does the attacker still gain the [POW] bonus from Swarm? A: No." | Swarm's POW is read at the roll into `result.damage`. Knockback's push runs afterwards in the `on_attack_hit_pre_damage` drain, and the damage applied is not recomputed. Probe: pushed 4 inches out of engagement, the Raider still took 5 (3 + 1 + Swarm 1); the control without the other ally dealt 4. | `effects/stat_mods.lua:237-263` (Swarm condition), `effects/registry.lua:3280-3371` (Knockback), `actions.lua:1656-1674`, `actions.lua:1748-1755` |
| MYSTIC REVERBERATION + CRACKLING TRAP (p49): "If I play this spell while a unit with the Mystic Reverberation ability (such as Kar-Mamok) is exhausted, can I deal damage to another unit within 6"? A: No." | Crackling Trap is classed `"aoe"` with victim slots, so an exhausted Kar-Mamok struck by the trap was offered `mystic_reverberation` and the substitute took the printed 4. Pinned by `spec/s78_p1_spec.lua` D3 (:221) and K8 (:791). Probe confirmed. | `effects/mystic_reverberation.lua:187`, `effects/mystic_reverberation.lua:216-218` |
| TEMPEST SCEPTER + RECOIL (p50): "Does each individual ranged attack performed through Tempest Scepter trigger Recoil? A: Yes." | Recoil is an `on_attack_resolved` template. The Scepter's path attacks deliberately fire no `on_attack_resolved` (they fire `on_attack_outcome` only), so the main attack dealt 1 Recoil and the path attacks none. Probe: Athan with the Scepter lost 1 health; the FAQ answer is 2. | `effects/templates.lua:235-241`, `effects/templates.lua:5200-5206` (Recoil); `effects/legacies.lua:7575-7579`, `effects/legacies.lua:7651` (path attacks) |
| PULL + COUNTERATTACK (p52): "If an enemy with Counterattack is pulled into engagement with the attacker by the attack that scored a hit against it, can that enemy retaliate through Counterattack? A: Yes." | Counterattack adds the defender to the retaliators only if melee reach holds when `on_attack_resolved` fires. Pull is a thunk queued on the same fire, and the attack drains retaliators before continuations. A defender out of reach at the hit never retaliates; pulling it in afterwards changes nothing. Probe confirmed, with a control for a defender already in reach. | `effects/templates.lua:1771-1777` (reach gate), `effects/templates.lua:4648-4700` (Pull), `actions.lua:1540-1541` (drain order) |

### Errata card texts

The December errata page (pp4-10) changes the printed text of these cards. The card data (`cards.lua` and
`data/card_database.json`, identical) still carries the earlier wording. The behaviour is noted in the last column.

| Card (page) | Card data now | December errata card image | Behaviour |
|---|---|---|---|
| Price of Devotion (p8, new) | "... choose another ally within 6 inches to be defeated. Prevent the damage that would be dealt to the original target, and it recovers 5 health." | "... to be defeated. If the chosen ally is defeated, prevent the damage that would be dealt to the original target and it recovers 5 health." | MATCHES. The resolver defeats the sacrifice first, then prevention lands and the heal follows (`effects/spells_swift.lua:2378-2466`); a sacrifice that ignores the spell through Spell Immunity voids the whole cast (`effects/spells.lua:16659`). One edge, not probed: the prevention flag is set before `Combat.process_defeat(sacrifice)`, which returns at once for a sacrifice already being defeated (`combat.lua:3316`), for example a dying Death Throes carrier; the damage would then be prevented and the heal given though the defeat is not the spell's. |
| Disembody (p4, carried) | "treat that hit as a graze. If you do, ..." | "that hit becomes a graze. If it does, ..." | MATCHES (July check) |
| Entrap the Mind (p5, carried) | "Pause the current activation and choose a non-Seeker enemy to control. It can use up to 2 AP ... Treat it as an ally while using its actions and abilities. To resume the current activation, return it to its owner's control." | "Choose a non-Seeker enemy to control. You may have that unit use up to 2AP to perform actions or use its abilities as if it were its own activation and it is an ally while using its actions and abilities. Then, return that unit to its owner's control." | MATCHES (July check "Errata texts") |
| Enforce Balance (p5, carried) | "An opponent must discard ..." | "An opponent that has more cards in hand than you must discard ..." | MATCHES, fixed in the July batch: `Spells.enforce_balance_legal`, `effects/spells.lua:4033` |
| Heartstab Blast (p6, carried) | "Deal 3 damage to all units nearby that ally." | "Deal 3 damage to all other units nearby that ally." | MATCHES: the ally is excluded, `effects/spells.lua:5095` (`uid ~= ally_id`) |
| Malwat Cauldron / Feverish Study (p7) | "2 or less" | "2 or less" (same) | MATCHES: see section 5, E9 |

## 2b. Differs or unclear: fixed in the December batch 2 (owner's rulings, 2026-12-23)

Spec `spec/s289_december_faq_rulings_spec.lua`; rulings in `docs/decisions.md` ("December 2026 FAQ, batch 2"). The
second column states the engine before the batch, the last what the batch did.

| Entry (page, Q/A) | What the engine did | Code | Batch 2 |
|---|---|---|---|
| ATTACK (p12), new: "Is extra damage added directly to an attack considered part of that attack's damage? A: Yes." UNCLEAR | Rites of Might's bonus, Wild Strike and Smite are folded into the attack's damage (MATCHES). Devastate ("2 extra damage on critical hits") and Rend ("it deals 3 extra damage") are `on_attack_resolved` triggers that queue a separate `Combat.apply_damage` after the attack. Probe A: Rogarth with Devastate at 3 health crits an Armored Revenant; the Counterattack ordered first defeats him; Devastate's 2 is then still applied (Revenant ends at 2). Probe C: against Resistance 1 the two applies (8, then 2) are each reduced, 14 - 7 - 1 = 6; one instance of 10 would leave 5. The defeated-attacker rule exempts these riders by design, pinned by s284 U2. | `combat.lua:706-720` (folded bonus), `effects/templates.lua:211-222`, `effects/templates.lua:1646-1750`, `effects/templates.lua:1676-1684` (riders), `combat.lua:826-852`, `combat.lua:1664-1680` | Built: Devastate / Rend are added to the attack's damage at its damage site (`Templates.attack_riders`): one instance (Resistance once, one ward or absorb), not dealt with a fallen attacker's, out of the section 14.4 order. Spec s289 DV1-DV4. |
| ATTACK (p12), new: "If an attacker is defeated before dealing damage, is damage from that attack still dealt? A: No." Sub-point R8a, UNCLEAR: Bombardment's splash | The engine drops Bombardment's 3-damage splash when its attacker fell before the attack's damage (owner decision 2026-12-23, `docs/decisions.md:37-39`, spec s284 B1). But GUISE OF THE VIDERE (p26) classes Bombardment as "flat damage" ("Do effects or abilities that deal flat damage to a target apply to determine Stone's Dominance's effect (such as Bombardment)? A: No."), and `Combat.note_attack_dealt` does not count the splash as the attack's damage. Neither ATTACK entry says whether an ability's own on-hit flat damage stops with a defeated attacker. Also still open from decisions.md: the splash lands when the attacker falls after the defender's damage but before the splash. | `effects/skills.lua:1891-1908` (drop), `effects/skills.lua:1940-1947` (`skill_splash` apply), `combat.lua:826-829` | Built (owner: the splash is not the attack's damage): the splash lands when the attacker fell before the attack's damage; S284's "no splash" reverted. Spec s289 BO1-BO2, s284 B1 amended. |
| ATTACK (p12), same entry. Sub-point R8b, UNCLEAR: an attacker removed without being defeated | `Combat.attacker_fallen` returns `true, "removed"` for an attacker no longer in `State.units` that was not defeated; spec s284 U1. The FAQ says "defeated" only. Reachable, rarely: a Chaotic Impulse reveal of Demanifest during an attack's windows. | `combat.lua:1695-1697` | Built (owner: its damage IS dealt): `Combat.attacker_fallen` judges a defeat only. Spec s289 RM1-RM2, s284 U1/U5/S2 amended. |
| IHRENIV (p26), follow-up, UNCLEAR: "Can a unit perform a move or charge that provokes retaliation while resolving Last Wail? A: Yes. Follow-up Question: Does damage suffered from retaliation while a unit is resolving Last Wail cause that unit to be defeated a second time? A: No." | A free hit that takes the Wailing Spirit (at 1 health) to 0 ends its action. The defeat proceeds once (one `on_unit_defeated`, one mastery, no second Last Wail), but the charge attack never runs (spec s151 W2). The entry may mean only "no second defeat" (engine matches) or "it finishes its move or charge" (engine differs; W2 and the agent view text would change). | `effects/legacies.lua:7861-8073`; `spec/s151_granted_charge_spec.lua` W2 | Built (owner: the action continues): retaliation damage cannot take the acting Spirit below 1 health; it finishes its move or charge and its attack. Spec s289 LW1-LW2, s151 W2 amended. |
| AMBLIS TRANSPOSITION (p18), DIFFERS (reproduced): "If a unit cannot fit in the position it would occupy after resolving Amblis Transposition, must its owner place it in the nearest possible position where its base can fit? A: Yes." | A swap where either base would not fit at the other's point is refused. Slot 2's candidate filter does not offer the pair, and the resolver refuses with "would not fit" (S62 owner choice "Refused, not searched"). `spec/s62_ca17_forced_movement_spec.lua` C10 pins the refusal (green). Swap Spellbound reads the same fit check. | `movement.lua:5546-5572` (`Movement.swap_fit_ok`), `effects/spells.lua:1720`, `effects/spells.lua:6007-6010` | Built (owner: the engine computes the nearest fitting point; Swap Spellbound too): `Movement.swap_points`. Spec s289 AM1-AM9 (AM6-AM9: the search's bound and reach, fix round), s62 C10/C13/C13b/F3 amended. |
| FOR HATE'S SAKE (p25), DIFFERS (read only, not reproduced): "If an enemy declares a charge and For Hate's Sake makes that charge impossible to perform, does the enemy's charge end without being performed? A: Yes." | No swift window exists between a charge's declaration and its move. A quickened channel is offered to the non-active seat only at quiet points. | `effects/spells_swift.lua:5146-5159`, `phases.lua:1951-2002` | Built: the `charge_declared` step (`Phases.charge_declared_window`); an impossible charge ends without being performed. Spec s289 H4-H7. |
| FOR HATE'S SAKE (p25), DIFFERS (reproduced): "Can I play and resolve For Hate's Sake before resolving the enemy Channel spell that triggered it? A: Yes." | Reactive windows scan only cards with `card_type == "swift"` and a matching timing, so a quickened channel never answers an enemy channel before it resolves. Probe F1 red (no offer in the `spell_play` window of Red's Death's Call); control F0 green (offered at the quiet point). Register R-28 (proactive swifts only at quiet points) is what this breaks. | `effects/spells_swift.lua:3837-3847` | Built: the `enemy_channel` step, after an enemy channel's counter window, before it resolves (For Hate's Sake only). Spec s289 H1-H3. |
| SHIFTING WINDS (p30), DIFFERS (reproduced): "After a ranged attack is redirected through Shifting Winds, can I play another Shifting Winds in response to the declaration of the attack's new target? A: Yes." | The redirect is written into the window's context and read after the window closes; no window opens for the new target. The chain re-check asks only the owner of the ORIGINAL target and measures 6 inches from the ORIGINAL target. A redirect onto one of the attacker's own units can never be answered by the attacker's seat (S258 same-owner gate). Probe: after the redirect nothing is pending and Red's card stays in hand. | `actions.lua:1972-1981`, `actions.lua:2383-2389`, `spells.lua:975-990`, `effects/spells_swift.lua:3726-3743`, `effects/spells_swift.lua:4160-4179`, `actions.lua:2289-2299` | Built (owner: the new target's owner, 6" from the new target): `Actions.follow_redirects`. Spec s289 SW1-SW4. |
| TEMPEST SCEPTER (p31), DIFFERS (reproduced): "Do the extra attacks from this relic's effect trigger after checking if the target of the attack is valid or after resolving the attack against the initial target? A: After checking if the target is valid (within [RNG] and LoS)." | The path attacks are queued from `on_attack_resolved` as a continuation, drained after the declared attack and its post-hit retaliators. Anything that ends the declared attack before `on_attack_resolved` (the attacker defeated by free hits, by a Counterattack, by Retribution) also cancels every path attack. Probe: damage order B, then Dl (the declared target first). The "next attack" latch (Rites of Might and the like) correctly stays on the first attack and must be kept. | `effects/legacies.lua:7387`, `effects/legacies.lua:7689-7703` | No change (owner: the order does not matter; no extras when the bearer falls before its attack, which the engine already does). Pinned: s289 TS1-TS2. Open: a bearer defeated after its main attack. |
| SOUL SACRIFICE + REGENERATION (p51), DIFFERS (reproduced, partly): "When a unit with Soul Sacrifice and Regeneration is activated, can I use Soul Sacrifice to play a Swift spell before resolving Regeneration? A: Yes." | The only swift offered before the "whenever you activate" triggers is Brutal Outburst (`ACTIVATION_START_SWIFTS`). Any other proactive swift (Somber Surrender, Endless Rage, Death Undone, Drown in Oblivion, Enforce Balance, a quickened channel) waits until after `on_activation_start`, that is after Regeneration. The probe asserts the set statically. | `effects/spells_swift.lua:5507-5512`, `effects/spells_swift.lua:5524-5532`, `effects/spells_swift.lua:5117-5124` | Built (owner: all of the active player's proactive swifts): `SpellsSwift.offer_activation_start_swifts`; fix round 2: only when an activation-start effect applies (`SpellsSwift.activation_start_effects_apply`), and a reload at the offer re-enters it. Spec s289 SS1-SS6, RL1. |
| STORM'S EYE (p31), UNCLEAR (low): the July answer "the 3" move cannot be increased" is not printed in December | The July entry's slot now holds a repeat of the previous question and a stray SOUL-STITCHER question, apparently a layout slip. The engine keeps a hard 3 inch cap on Relentless Surge's granted move whatever modifies movement. Nothing to change unless the owner reads the omission as a ruling. | `effects/legacies.lua:783` (`max_inches = 3`), `phases.lua:12433` | No change (owner: keep the 3" cap); recorded in `docs/decisions.md`. |

## 2c. Differs: fixed in the December batch 3 (the ordering prompt, 2026-12-24)

Spec `spec/s290_december_faq_ordering_spec.lua`; `docs/decisions.md` ("December 2026 FAQ, batch 2", the p51 entry).
The second column states the engine before the batch, the last what the batch did.

| Entry (page, Q/A) | What the engine did | Code | Batch 3 |
|---|---|---|---|
| DEATH THROES + BACK FOR MORE (p51), DIFFERS (reproduced): "If Death Throes and Back for More are triggered by the same unit's defeat and are controlled by different players, does the player with initiative determine which player's effect resolves first? A: Yes." | `on_unit_defeated` fires and its drain (Death Throes' splash) always runs before the `enemy_defeated` swift window where Back for More is offered. No decision asks the initiative seat. Probe order: `death_throes_damage, swift_reaction:enemy_defeated`, no `concurrent_trigger_side`. Order matters: Back for More deploys inside Death Throes' 3 inches. | `combat.lua:4073-4094`, `combat.lua:3996-4028` | Built: when the initiative seat holds the Back for More the `enemy_defeated` window would really offer (hand, echo, a Fallen unit to bring back, reaction prompts on) and the defeated unit has Death Throes, it is asked (`defeat_effect_order`, `Combat.ask_defeat_effect_order`); Back for More first opens the window before `on_unit_defeated` fires, so Death Throes (which takes its targets when it fires) hits the deployed unit. Not asked when the initiative seat owns the Death Throes unit (open question, `docs/decisions.md`) or is a bot. Spec s290 O1-O9. |
| IHRENIV + LIENA (p51), DIFFERS (reproduced): "If a unit's defeat triggers both Last Wail and an opponent's Liastrum Transmuter, does the player with initiative determine which player's effect resolves first? A: Yes." | Last Wail is offered from `Combat.offer_before_defeat`, before `on_unit_defeated` fires; Transmuter is a continuation of that later fire. Last Wail always goes first. Probe: decisions `last_wail, liastrum_transmuter, ...`, no `concurrent_trigger_side`. | `combat.lua:50`, `combat.lua:3357`, `combat.lua:4073`, `effects/legacies.lua:1415-1416`, `effects/legacies.lua:1607-1640` | Built: when the initiative seat's Liastrum Transmuter would be offered by this defeat (it defeated the Spirit, an activation that has not used it, a spell the discount makes castable), Last Wail's door asks it before the Last Wail offer (`Legacies.liastrum_before_last_wail`); Liastrum Transmuter first runs its offer there and the defeat does not offer it again. Not asked when the initiative seat owns the Spirit (open question) or is a bot. Spec s290 L1-L10. |

## 3. Differs or unclear: waiting for the owner

The "Q" column points to the numbered questions in section 7. Code paths as in the reports.

| Entry (page, Q/A) | What the engine does | Code | Q |
|---|---|---|---|
| EXTRA CHANNELS (p14), new: "Does playing a channel spell from a zone other than my hand inherently allow me to disregard the normal channel spell restrictions? A: No." UNCLEAR | Runefold Acquisition keeps the one-channel limit (MATCHES). Reclaim Spell sets `extra_channel` and so ignores and does not count the limit (probe B: Liastrum Discharge from the enemy discard is refused by the ordinary gate but still listed by `Spells.reclaim_candidates`). Spell Plunder and Spell Recall clear `channel_played` for the nested cast (read only). Expropriate's `grant_extra` lifts both gates (read only). None of their texts says "extra channel". | `effects/legacies.lua:4542-4548` (Runefold, keeps), `effects/spells.lua:10518`, `effects/spells.lua:10624`, `effects/spells.lua:10277-10280`, `effects/spells.lua:10360-10363` (Reclaim), `effects/spells.lua:10019-10022` (Plunder), `effects/jonru_spells.lua:1058-1066` (Expropriate); builder's ruling `docs/decisions.md:1094-1102` | 4 |
| NEUTRALIZING WARD (p27), REVERSION (p28), RUNEFOLD GAUNTLET (p29), DIFFERS (reproduced): "Can I play this spell after my opponent has declared the target for an effect of a spell? A: No." | The caster declares every freely chosen target before paying; then payment, `on_spell_played`, Spellbreaker reactions, and only then the `spell_play` counter window, whose context carries the declared targets. So a Ward is always played after the targets are declared. Owner ruling 2026-12-21 records this order. Probes: the window opened once with the targets listed (cards report: 1 target; cards-and-abilities report: targets a,d for Trial of Stone). The two Runefold entries can only mean Runefold Ward in the engine: the Gauntlet itself is a legacy. | `effects/spells.lua:15926-15945` (window), `effects/spells.lua:15934` (targets in the context); `docs/decisions.md:92-98` (the ruling); `docs/reference/game_rules.md:370-378` (RB 7.3 as recorded) | 8 Batch 2 (in part): the counter window carries no targets; moving the target walk after it waits on the owner's answers (decisions.md, "December 2026 FAQ, batch 2"). |

## 4. N/A

Team and multi-player modes; the engine supports Clash 1v1 only.

- ALLEGIANCE x2 (p11), new (R5, R6).
- DOMINION (p14), new (R13).
- KAR-MAMOK (p27): not on a teammate's spell.

## 5. Matches

Evidence is the file:line the report gives, and the spec that pins it or "no spec". "no spec cited" means the report
gives code evidence and names no spec.

### 5.1 Errata and rulebook (pp4-17), 27 rows

| Entry | Page | Code | Spec |
|---|---|---|---|
| E1 ERRATA RULEBOOK / ITEMS: destroying items gives no mastery (carried) | p4 | July check | July row "ITEMS / MASTERY x3" |
| E2 ERRATA RULEBOOK / ACTION ABILITIES (new): every action ability costs 1 or 2 AP | p4 | `effects/skills.lua:13` (17 at 1 AP, 12 at 2 AP, none at 0); the only reader, Speak no Evil: `effects/spells.lua:3849`, `effects/skills.lua:363`, `effects/skills.lua:5247` | s208 (Speak no Evil) |
| E7 ERRATA CONSUME CARCASS (carried): text identical; heal only "If you do" | p6 | `effects/spells.lua:7522-7555` | no spec cited |
| E8 ERRATA SOUL-STITCHER (carried): Call the Fallen / Soul Tethering word for word | p7 | `cards.lua` SKILL_DB | no spec cited |
| E9 ERRATA MALWAT CAULDRON (new): "2 or less" | p7 | `cards.lua:8678-8682`, `effects/legacies.lua:9043`, `effects/legacies.lua:9070-9080` | `spec/s217_jonru_cauldron_spec.lua` |
| E11 ERRATA ALL STAT ENHANCING ATTACHMENTS (carried): all 10 cards' skills and texts present | pp9-10 | `cards.lua` (Great Shield's wording differs but means the same) | no spec cited |
| R1 ACTIONS (new): extra actions granted by spells or abilities cost no AP | p11 | `actions.lua:2971-2999` (`Actions.execute_granted_attack`) | `spec/s209_for_hates_sake_spec.lua:430-449` |
| R2 ACTIVATION (new): exhausting through an ability is not activating | p11 | only production caller of `Actions.begin_activation` is `phases.lua:1435`; `on_activation_start` fires only there (`actions.lua:442`); ability exhausts only set the flag (`effects/templates.lua:2391`, `:3405`, `:4014`, `:4395`, `:4819`) | no dedicated spec found |
| R3 ACTIVATION (new): an extra action outside an activation is not activating | p11 | `effects/templates.lua:3204` | no dedicated spec found |
| R4 ACTIVATION (new): an exhausted unit may perform a granted extra action | p11 | no exhausted gate at `actions.lua:2971`, `:3063`, `:3721` | `spec/s209_for_hates_sake_spec.lua:432-447` |
| R8 ATTACK (new): "If an attacker is defeated before dealing damage, is damage from that attack still dealt? No." (the attack's own damage; see section 3 for R8a, R8b) | p12 | `combat.lua:1690-1703`, `:1843-1869`, `:1907-1912`, `:1953` (`Combat.attacker_fallen`) | `spec/s284_defeated_attacker_no_damage_spec.lua` R1-R4, C1, P1-P4, L1, A1 |
| R9 CLAIMING RELICS (new): no claim without line of effect to the husk | p13 | `endgame.lua:421-424`, `endgame.lua:618-630` (refusal carries `no_loe`) | `spec/claim_loe_terrain_spec.lua`, `spec/s193_relic_claims_spec.lua` |
| R10 DEPLOY (new): units deployed by abilities or spells enter refreshed unless specified | p14 | `effects/spells.lua:12885-12891`, `effects/convoke.lua:329`, `:401`; a stale comment at `effects/spells.lua:12606` still says "enters play exhausted by default" (comment only) | `spec/s121_july_rules_spec.lua:464-467` |
| R11 DEPLOY (new): no play or equip of an item to a unit deployed in the action phase | p14 | item play exists only in the deploy phase (`phases.lua:15562`, routed from `main.lua:2678-2679`); in the action phase a dropped attachment is refused "card is not a spell" (`effects/spells.lua:3892-3894`) | no spec for the action-phase refusal |
| R12 DEPLOY (new): no attachment swap in the action phase | p14 | `phases.lua:15471`, `phases.lua:15874` | phases_spec once-per-phase ledger |
| R14 EXTRA CHANNELS (new): an extra-channel grant does not count toward the allowance | p14 | `effects/spells.lua:3474-3477`, `:4043`, `:15535-15538`; Transmuter's extra `:3486`, `:4067-4073` | s125 CI4, CI5; s214 |
| R16 EXTRA CHANNELS (new): an extra-spell effect does not lift timing written in the spell (the mechanism) | p14 | `effects/spells.lua:3954-4008` (`Spells.can_play_spell`'s reaction-only gate); per-card cases are in the cards sections | see the cards rows |
| R17 FORCED MOVEMENT (new): push or pull never provokes retaliation | p14 | `movement.lua:5847`, `:5991-6011`, `:6035-6070` | no spec |
| R18 FORCED MOVEMENT (new): Flying does not pass over obstacles when pushed or pulled | p14 | `movement.lua:5688-5719` (`Movement.forced_move_stop`) | no spec for Flying here |
| B1 ATTACHMENTS (changed, reworded): swap once per deploy phase | p12 | `phases.lua:14730` | phases_spec |
| B2 ATTACK (changed): POW on a regular graze | p12 | `combat.lua:700-703` | July check |
| B3 ATTACK (changed): POW modifiers once on a crit | p12 | `combat.lua:678-681` | July check |
| B4 ATTACK (changed): RNG / LoS only until declared | p12 | July row | no spec |
| B5 CARDS (changed): refresh-phase draw of 2 from a 1-card deck loses (phase changed from July's "setup"; July's row was inaccurate, the engine deliberately skips the deck-out loss in setup) | p13 | `phases.lua:16744-16766`, `phases.lua:18577-18588` | `spec/edge_cases_spec.lua:43-52` |
| B6 CHARGE (changed): base contact not needed | p13 | `movement.lua` `validate_charge` (S128) | July check |
| B7 RELICS (changed): must claim when the end-phase conditions hold | p16 | `endgame.lua:1350-1372` | `spec/s121_july_rules_spec.lua` row 3 |
| B8 RETALIATION (changed): retaliation before the move | p17 | July row RETALIATION x4 | July check |

### 5.2 Cards (pp18-27), 32 rows

The cards report's rows 34, 35, 36 and B16 (Neutralizing Ward "no cancel", Noxious Fleshgardens x2, Pact of Demise) are
listed once, under 5.3.

| Entry | Page | Code | Spec |
|---|---|---|---|
| ANDRAVON: prevent an ability's damage (Overrun) gives no attack on its user | p19 | `effects/legacies.lua:3433` (needs `data.source == "attack"`); Overrun deals `source = "skill"` (`effects/skills.lua` ~4670) | no spec for the skill case |
| ARCANE MIRRORING: may use an action ability the unit does not have | p19 | `effects/spells_swift.lua:1358-1381` (`lent_skill`). Residual since S57: Curse, Pray, Battle Cry, Spell Focus and picker skills are never mirrored (`effects/skills.lua:5080`, `effects/spells.lua:1277`), see question 9 | s57_ca39_mirror_spec 1c, 4a-4d |
| CHOICE OF BRUTALITY: an X card banished counts 0 | p21 | `config.lua:38` (`Config.printed_echo_cost`), `effects/spells.lua` ~7938 | s78_f2_spec X3 |
| CURSE OF LETHARGY: not after the activation began and its triggers resolved | p21 | `actions.lua:440-480`, `effects/spells.lua:1306-1311` | s33_live_findings_spec:111 |
| DECREE OF VALCARIS, follow-up: another copy may be played (split from July) | p22 | `effects/spells.lua:2635-2683`, `effects/spells.lua:9021` | no spec cited |
| DECREE OF VALCARIS: deployed unit refreshed even if the returned one was exhausted | p22 | `effects/spells.lua:12891` | s144_enter_refreshed_spec R4 |
| DREADHEART'S PRESENCE: same timing as Curse of Lethargy | p23 | `effects/spells.lua:1312-1317` | as Curse of Lethargy |
| ECHO OF SARSTAN: revealed spell defeats the attacker, no damage | p24 | `combat.lua:1907-1912` | s284 R1, R3 |
| ECHO OF SARSTAN: revealed spell moves the enemy out of range, damage still dealt | p24 | `combat.lua:1892-1932` (no range re-check after the damage window) | no spec |
| ENTRAP THE MIND: as many actions as fit in 2 AP | p24 | `effects/legacies.lua:8239-8246` (`ap_balance = true`) | s151 U1a |
| ENTRAP THE MIND: stops being an ally of its owner | p25 | `effects/legacies.lua:8248-8258` | s121 row 8 specs |
| ENTRAP THE MIND: no extra Channel from hand during it (read) | p25 | `effects/spells.lua:15557` (`channel_played` set at payment), `phases.lua:13106` | no spec |
| GUISE OF THE VIDERE: extra damage (Wild Strike) counts | p25 | `effects/skills.lua:1564-1570` | s207_stones_dominance_spec SD3b |
| GUISE OF THE VIDERE: flat damage (Bombardment) does not count | p26 | `effects/skills.lua` ~1940, `combat.lua:835` | SD3h |
| GUISE OF THE VIDERE: Hazardous damage does not count | p26 | `terrain.lua:2060`, `:2085` | no spec |
| GUISE OF THE VIDERE: prevention applies (Ward of Valcaris) | p26 | `combat.lua:1965-1972` | SD7b |
| HEARTLOCK: cancelled damage spell gives no Dreadful Command action | p26 | `effects/legacies.lua:3834`, `effects/spells.lua:15812` | no spec |
| HEARTLOCK: prevented damage, the action still comes | p26 | `effects/legacies.lua:3852-3856` | no spec |
| HORRIFIC ARCHERY: "choose a unit" allows an enemy | p26 | `effects/pack_spells_a.lua:252` (`target_filter = "any_unit"`) | no spec cited |
| IHRENIV: Last Wail move or charge may provoke retaliation | p26 | `effects/legacies.lua:7974-7986` | s151 W1-W2 |
| IHRENIV: Essence Burst uses the unmodified cost | p26 | `effects/spells.lua:15813`, `:13318`; `effects/legacies.lua:404` | no spec cited |
| IHRENIV, follow-up: X cost gives 0 damage | p26 | `effects/spells.lua:13323`, `effects/legacies.lua:405` | s78_f2 (LD-d) |
| LANDSHIFT: not outside its window via Chaotic Impulse, Rippling Potential or Echo of Sarstan | p27 | `effects/spells.lua:3954-3975`, `effects/legacies.lua:4605`, `effects/spells_swift.lua:1447-1452` | no spec for Landshift |
| LIENA: Transmuter not on an opponent defeating its own ally | p27 | `effects/legacies.lua:1417`; Corpse Explosion (`effects/spells.lua` ~4944) and Price of Devotion (`effects/spells_swift.lua` ~2459) defeat with no killer, `combat.lua:3397-3414` | no spec cited |
| LIENA: Transmuter channel after a channel from hand | p27 | `effects/legacies.lua:1723-1738` (S235 ruling) | s235_spell_rulings_spec |
| ARK OF LAMENTATION (changed B9, reworded) | p19 | same ruling; July MATCHES stands | July check |
| ASTARIAN PATHWAYS (changed B10, reworded) | p19 | same ruling; July MATCHES stands | July check |
| BOOTS OF CELERITY (changed B11, reworded) | p20 | same ruling; July MATCHES stands | July check |
| CATACLISMIC BLAST (changed B12, reworded) | p21 | same ruling; July FIXED S132 stands | July check |
| DECREE OF VALCARIS (changed B13, split) | p22 | the two Decree rows above | see those rows |
| ENFORCE BALANCE (changed B14, reworded) | p24 | same ruling; July MATCHES stands | July check |
| ENTRAP THE MIND (changed B15, reworded) | p24 | same ruling; July MATCHES stands | July check |

### 5.3 Cards (Neutralizing Ward onward) and abilities (pp27-42), 41 rows

| Entry | Page | Code | Spec |
|---|---|---|---|
| NEUTRALIZING WARD / REVERSION / RUNEFOLD GAUNTLET: cancelling a spell already resolving and rolling it back: No | pp27-29 | the `spell_play` window opens only before the resolver (`effects/spells.lua:15895-15945`) | no spec cited |
| NOXIOUS FLESHGARDENS: losing Flying while on Hazardous deals nothing | p27 | `terrain.lua:2133-2260` (ticks only on `on_activation_start` and `on_move_resolved`; also cited `:2139`, `:2174`) | no spec |
| NOXIOUS FLESHGARDENS (changed B16): Hazardous after the movement | p27 | `terrain.lua`; July class stands | s63 H4 |
| PACT OF DEMISE: both targets needed to play and to resolve | p27 | `effects/spells.lua:2114-2126`, `effects/spells.lua:7024-7031` | `spec/s266_pact_slot_spec.lua` |
| REBOUNDING THROW: [RNG] 0 can attack within 6"; [RNG] "-" cannot | p28 | `effects/spells.lua:1561-1575` (owner ruling 2026-12-06) | `spec/s31_wave1_defs_spec.lua:1055`, `:1080`; `spec/s195_live_g3_combos_spec.lua:79` |
| REBOUNDING THROW (changed B17): thrower defeated, no return (heading moved) | - | `effects/spells.lua` `rebounding_throw`; July class stands | July check |
| RESONANT GUARD (B18), RETRIBUTION (B19), RUNEFOLD GAUNTLET discard (B20), reworded | - | July classes stand | July check |
| SECOND WIND (B21, B22): refresh the active unit; no second activation before the opponent's turn | - | `effects/spells.lua:4848-4872` (flag only; alternation unchanged) | July check |
| SOMBER SURRENDER: up to current health, not [HP] | p30 | `effects/spells.lua:680-683`, `effects/spells_swift.lua:350-351` | no spec cited |
| STORM'S EYE: Relentless Surge only as the unit is activated | p31 | `effects/legacies.lua:629-651`, `effects/legacies.lua:816-838` | no spec cited |
| STORM'S EYE (B23): Knockback only during that charge | p31 | July class stands | July check |
| TEMPEST SCEPTER: a "next attack" effect applies to the first attack only (today; must be kept when the extras' timing is fixed) | p31 | `effects/spells.lua:11975-11996`, `combat.lua:713` | no spec cited |
| TEMPEST SCEPTER: one retaliation per engaged enemy in total | p31 | `effects/legacies.lua:7525-7656`, `actions.lua:2181` (path attacks call no `Actions.ranged_free_hits_then`) | no spec |
| TRIAL OF STONE: damage of other attacks (retaliation) and other spells during it does not count | p32 | `effects/spells.lua:5505-5514`, `:5557-5567`, `combat.lua:1958-1966` | s126 TS1-TS2 |
| TRIAL OF STONE (B24): tie | p32 | `effects/spells.lua:5559-5567` | July check |
| VEILPIERCER: does not let LoS ignore other units | p32 | `combat.lua:475-498` | no spec cited |
| WILL OF THE FORGE: no replacing an item beyond the limit in deploy; no destroying an item at will | p33 | `registry.lua:1961-1968`; the only destroy door is Caldera's Fist, `cards.lua:8382-8386` | registry_spec "blocks third item even with Man-at-Arms" |
| WILL OF THE FORGE (B25): Hammerhaft's draws after deploying | p33 | July FIXED S126 | s126 |
| BERSERK: modified [HP]; 25 HP gives 12 | p34 | `effects/stat_mods.lua:158-171` | `stat_mods_spec:247`, `s218_jonru_swifts_spec:257` |
| CATALYST: exhausting is not an activation | p34 | `effects/spells.lua:14705-14716` | no spec cited |
| CATALYST: several Catalysts on one spell | p34 | `effects/spells.lua:14334-14353` | `s77_b2_spec:908` |
| CLEAVE: may resolve last among the defeat's triggers; cannot be postponed | p34 | `effects/templates.lua:1527-1562`; `phases.lua:11870` ff | no spec cited |
| CLUMSY: replacement unit cannot equip the relic, it becomes a husk; unit first, then husk | p35 | `registry.lua:1935-1937`, `effects/convoke.lua:36-45`, `:50-56` | no spec cited |
| CONVOKE: no trigger on banishment without defeat | p35 | `effects/convoke.lua:50`, `:62-67`; `effects/spells.lua:9422-9440` | no spec cited |
| DISRUPTOR: moved out of range before casting, no surcharge | p36 | `effects/spells.lua:3596-3631` | no spec cited |
| DISTRACT: exhausting is not an activation | p36 | `effects/templates.lua:4817-4819` | no spec cited |
| ECHOING: banished from hand or discard pays | p36 | `effects/templates.lua:1215-1230`, `state.lua:637-651` | `s223_jonru_expropriate_spec:387` |
| EMPOWER SPELL / WITCHCRAFT: not on spells that boost an attack (Rites of Might) | pp36, 42 | `effects/spells.lua:11968-11997` (damage is `source = "attack"`); Valorous Command also matches | no spec cited |
| FRAILTY: applies to a critical graze | p36 | `effects/spells.lua:4686-4696`, `combat.lua:692-695`, `config.lua:188` | no spec cited |
| FLYING: no passing over obstacles when pushed or pulled | p36 | `movement.lua:5608-5728` | no spec cited |
| MIND DRAIN: each instance | p37 | `effects/templates.lua:748-757` | no spec cited |
| MOCKERY: two sources cost 4 echo | p38 | `effects/templates.lua:2069-2118`, `:5295-5300` | no spec cited |
| NECROMANCY: deploys refreshed, may activate this round | p38 | `effects/skills.lua:2612-2616` | `s144_enter_refreshed_spec:283` |
| OVERRUN: no retaliation from enemies passed over that were not engaged at declaration | p38 | `effects/skills.lua:4583` | no spec cited |
| OVERWATCH: exhausting is not an activation | p39 | `effects/templates.lua:4014-4018` | no spec cited |
| OVERWATCH: several holders may each attack | p39 | `effects/templates.lua:4175-4179` | `s72_rush_overwatch_spec:338` |
| OVERWATCH: passing through [RNG] but ending outside does not trigger | p39 | `effects/templates.lua:4170-4173`, `:3764-3776` | no spec for the pass-through case |
| SPELL STRIKE: spell-granted attack in another unit's activation | p41 | `effects/stat_mods.lua:267-274`, `effects/spells.lua:3389-3398` | no spec cited |
| SPELL STRIKE: a cancelled spell still counts | p41 | `effects/spells.lua:15567` (marked at payment, before the counter window at `:15926`) | no spec cited |
| SPELL STRIKE (B31), FRENZIED (B26), PROTECTION (B27, B28), REFORGE (B29), SPELL IMMUNITY (B30): reworded only | - | July classes stand (MATCHES or FIXED) | July check |
| UNLEASH: exhausting is not an activation | p41 | `effects/templates.lua:2385-2396` | no spec cited |

### 5.4 Specific interactions (pp43-52), 30 rows

| Entry | Page | Code | Spec |
|---|---|---|---|
| SPIRIT MASTER + SWARM: Swarm via Spirit Master, defender not engaged with another ally, no POW (see question 17 for the master engaged with the defender) | p43 | `effects/stat_mods.lua:237-263`, `effects/skills.lua:1981-1989` | `spec/s53_bonus_damage_spec.lua:621` (control :631) |
| ENTRAP THE MIND + CORPSE EXPLOSION: the controlled enemy is not "an ally I own" | p44 | `effects/spells.lua:1391-1396`, `:16483-16487` | `spec/s121_july_rules_spec.lua:413` |
| PROTECTION + ECHO OF SARSTAN: a Protection unit deployed by the Echo spell absorbs the triggering damage | p46 | `effects/spells.lua:1230-1240`, `combat.lua:2436-2457`, `events.lua:510-523`, `effects/templates.lua:3457-3525` (read only) | no spec |
| PROTECTION + PERSIST (changed B33: a sentence dropped; it repeated the card text) | p45 | `effects/templates.lua:3615-3618` | s55 F4d (July) |
| ONSLAUGHT + HIT AND RUN (text identical to July; not new, listed because the brief named it) | p46 | July check, not re-checked | s130 HR1-HR2 |
| CLEAVE + HIT AND RUN, follow-up: resolving one does not prevent the other | p47 | `effects/templates.lua:1527-1585` | `spec/s132_triggers_spec.lua:276` CL1, `:295` CL2 |
| SPELL IMMUNITY + PRICE OF DEVOTION: may ignore; then the damage is not prevented | p49 | `effects/spells_swift.lua:2808-2831` (one ignoring target voids the whole swift), resolver `:2378-2466` never runs (read only) | no spec |
| SPELL IMMUNITY + CHOICE OF MALADY: ignored, no draw | p49 | `effects/pack_spells_b.lua:822-829` (read only) | no spec |
| CONVOKE + EVERLASTING HEART: card still returns to hand | p49 | `combat.lua:3366-3374`, `:3551-3566` | `spec/s220_everlasting_heart_defeat_spec.lua:458` (a successor taking the relic, not a real Convoke) |
| CONVOKE + CLUMSY: relic becomes a husk, placed after the deploy | p49 | `effects/convoke.lua:35-44`, `combat.lua:3551-3600` | `spec/s77_b3_spec.lua:508` P6 (real Clumsy Stitched Corpse) |
| BACK FOR MORE + CLUMSY: relic becomes a husk, placed after the deploy | p49 | `combat.lua:3989-3994`, `:4017-4021`; `effects/spells_swift.lua:1864-2000` | `spec/s32_back_for_more_spec.lua:709` (stubbed refusal, not real Clumsy) |
| MYSTIC REVERBERATION + SPELL IMMUNITY: an ignoring substitute is not affected | p50 | `effects/mystic_reverberation.lua:83-86` | `spec/s73_mystic_reverberation_spec.lua:1044` X2, `:822` C3c |
| LIENA + TRIAL OF STONE: Transmuter's spell before Trial of Stone's draw | p50 | `effects/legacies.lua:1415-1416`, `:1607-1640`; `effects/spells.lua:5552-5569` (read only) | no spec |
| TEMPEST SCEPTER + RELOAD: every path attack resolves | p50 | Reload is enforced only in `actions.lua:1083-1092`; path attacks skip it (`effects/legacies.lua:7525-7552`) (read only) | no spec |
| TEMPEST SCEPTER + PINPOINT: own Pinpoint cannot replace the path attacks | p50 | `effects/legacies.lua:7453-7504` (read only) | no spec |
| TEMPEST SCEPTER + REPELLED, Q1: each path attack triggers Repelled | p50 | `effects/templates.lua:5320-5332`, `effects/legacies.lua:7585` | `spec/s75_f2_spec.lua:282` RP-TEMPEST |
| TEMPEST SCEPTER + REPELLED, Q2: after a Repelled move the next path target needs no RNG / LoS | p50 | `effects/legacies.lua:7453-7504`, `:7508-7529` (read only) | no spec cited |
| HEARTLOCK + CORPSE EXPLOSION: triggers Dreadful Command; the exploded ally is removed first | p50 | `effects/legacies.lua:2332`, `:3832-3848`; `effects/spells.lua:4941-4948`, `:15807` (read only) | `spec/s117_engine_fixes_spec.lua` (the table) |
| HEARTLOCK + CONVOKE: a Fallen deployed by Convoke during the spell may take the extra action | p51 | `effects/legacies.lua:3864-3876`, `:3909-3916` (read only) | no spec |
| IHRENIV + ECHO OF SARSTAN: Essence Burst defeats the attacker, its damage is not dealt | p51 | `combat.lua:1898-1911`, `combat.lua:1690` | `spec/s284_defeated_attacker_no_damage_spec.lua:220` R1 |
| IHRENIV + CLEAVE: a Cleave kill during a Last Wail attack grants the Cleave attack | p51 | `effects/templates.lua:1545-1570`, `actions.lua:3341` (probe: `cleave_attack` raised) | no repo spec |
| DUAL SPELL + RIPPLING POTENTIAL: a second channel from hand is still allowed | p51 | `effects/spells.lua:10719` (`finish_ripple`), `:3496-3503` (read only) | Rippling: no spec; twin for Spell Plunder `spec/s31_nested_doors_spec.lua:1037` |
| DEADLY BARGAIN + UMBERLAND LANTERN, Q1: no Lantern played to meet the Spirit requirement | p52 | `effects/spells.lua:2760-2770` (read only) | no spec |
| DEADLY BARGAIN + UMBERLAND LANTERN, Q2: a non-Spirit that would become one by the banished unit's Lantern: No | p52 | same slot filter (read only) | no spec |
| FEIGN OPENING + VENGEANCE AND RETRIBUTION: no retaliation to the Feign Opening retaliation | p52 | `effects/skills.lua:4398-4423`, `combat.lua:4469`, `effects/templates.lua:223-234`, `:5200-5206` (read only) | no spec |
| JONRU'S MASTERCRAFT + UNDERTAKER: no Undertaker reduction when searching | p52 | `effects/jonru_spells.lua:1243-1260` (read only) | no spec |
| PRICE OF DEVOTION + DEATH THROES, follow-up (changed B32: reworded) | p44 | `effects/spells_swift.lua:2459-2464` | s126 PD1 (July FIXED S126) |
| RUNEFOLD GAUNTLET + REVERSION (changed B34: reworded) | p46 | `effects/legacies.lua` | s28_runefold (July) |
| RELENTLESS SURGE + NOXIOUS FLESHGARDENS (changed B35: spelling) | p46 | `terrain.lua` | s63 H4 (July) |
| CLEAVE + KNOCKBACK + NOXIOUS FLESHGARDENS (changed B36: spelling) | p46 | `terrain.lua` | s59 B4 (July) |

## 6. Disagreements between the reports

No two reports class the same entry differently. What the comparison did find:

- **Overlap, not disagreement.** The Neutralizing Ward entry was reproduced by two probes with the same verdict
  (DIFFERS). The cards report records one declared target in the offer; the cards-and-abilities report records two
  (Trial of Stone's ally and enemy). Different probe casts, same cause. The other four rows of the overlap (cancel a
  spell already resolving, Noxious Fleshgardens new and changed, Pact of Demise) are MATCHES in both.
- **One tension, no classification clash: Bombardment.** The cards report classes GUISE OF THE VIDERE "flat damage
  (Bombardment) does not count" as MATCHES, on the ground that the splash is a `skill_splash` apply with no attack
  context. The errata and rulebook report finds the engine's defeated-attacker rule drops that same splash on the
  ground that it is "this attack's damage" (decision 2026-12-23). Both are true of the code; the two readings of
  what Bombardment's splash is sit side by side. Raised as question 2.
- **Line ranges differ for the same fact.** The Flying forced-movement behaviour is cited at `movement.lua:5688-5719`
  (rulebook, p14) and `movement.lua:5608-5728` (abilities, p36); both point at `Movement.forced_move_stop`. These are
  two FAQ entries (FORCED MOVEMENT p14 and FLYING p36), so both rows are kept.
- **Row-counting units differ.** The abilities report counts a grouped row (B18-B20; B26-B31) as one row. The
  errata and rulebook report lists every changed entry (B1-B8) as its own row. Section 1 keeps each report's own unit.

## 7. Questions for the owner

Merged and deduplicated from the four reports. Section 3 cites these by number.

1. **ATTACK p12 (Devastate and Rend).** Are Devastate ("deals 2 extra damage on critical hits") and Rend ("it deals 3
   extra damage") "extra damage added directly to an attack", that is, part of that attack's damage? If yes: (a) a
   defeated attacker's Devastate / Rend damage is not dealt (today it is, after a Counterattack ordered first); (b) is
   it one instance with the attack for Resistance, Shielded, wards "from a single source" and Protection (today
   Resistance reduces it a second time)?
2. **ATTACK p12 and GUISE OF THE VIDERE p26 (Bombardment).** The splash is "flat damage", not the attack's damage.
   Should it still be dealt when the attacker is defeated before the attack's damage (today: not dealt, decision of
   2026-12-23), and when the attacker falls after the defender's damage but before the splash (today: dealt)?
3. **ATTACK p12 (removed, not defeated).** The entry says "defeated". Should an attacker removed from the battlefield
   without being defeated (returned to hand) still deal its attack's damage? Today it deals none.
4. **EXTRA CHANNELS p14.** Do Reclaim Spell, Spell Plunder, Spell Recall and Expropriate grant an "extra" channel (not
   counted, limit lifted), or are they plays from another zone that keep the normal restrictions? Today they lift the
   limit (Expropriate also the owner's-activation gate). Under the stricter reading Spell Plunder, itself a channel,
   could never play a channel.
5. **IHRENIV p26 (follow-up).** When a retaliation takes a Spirit acting through Last Wail to 0, does its action stop
   (today) or does it finish the move or charge and its attack, since the FAQ says it is not defeated a second time?
6. **AMBLIS TRANSPOSITION p18.** Should the engine compute the nearest fitting point, or should the owner of the unit
   place it (any point at that minimal distance)? And should Swap Spellbound, which shares the swap code, change the
   same way or stay refused?
7. **FOR HATE'S SAKE p25.** The FAQ needs a quickened channel to answer an enemy channel before it resolves, and a
   charge declaration. This breaks register R-28 (proactive swifts only at quiet points). Build both doors (a
   quickened channel in reactive windows, a new reaction point at charge declaration), and for the other quickened
   channels (Consume Carcass, Ravenous Swarm) too?
8. **NEUTRALIZING WARD p27, REVERSION p28, RUNEFOLD GAUNTLET p29.** The FAQ closes the counter window once a target is
   declared; the owner's 2026-12-21 ruling asks free targets before payment and puts the counter window after
   payment. Move every free target walk after the counter window, so the cost is paid before the targets are known?
   If a cast is left with no legal target after payment, does it keep its cost spent?
9. **ARCANE MIRRORING p19 (low priority).** The engine never mirrors Curse, Pray, Battle Cry, Spell Focus or picker
   abilities. The FAQ answer is general ("an action ability ... Yes"). Keep the residual?
10. **SHIFTING WINDS p30.** Who may answer the redirected declaration? The card says "As an opponent declares the
    target"; the new target was chosen by the seat that played the first Shifting Winds. Is it the other seat
    (usually the attacker), the owner of the new target, or both in turn? Is the second redirect measured 6 inches
    from the new target?
11. **TEMPEST SCEPTER p31.** Once the extra attacks trigger at the validity check, in which order do they and the
    attack on the declared target resolve (path units nearest first, then the declared target; or the declared target
    first but the extras no longer cancelled by its outcome)? If the declared attack is cancelled after the check (the
    bearer defeated by the free hits of shooting while engaged), are the extras still made?
12. **STORM'S EYE p31.** Keep the hard 3 inch cap on Relentless Surge's move now that December no longer prints
    "cannot be increased"?
13. **PULL + COUNTERATTACK p52.** Is the pull always resolved before the Counterattack decides whether it reaches (the
    FAQ's unconditional "Yes"), or are Pull (the attacker's) and Counterattack (the defender's) a section 14.4 pair
    the initiative player orders, so the retaliation happens only when the attacker's side is ordered first?
14. **SOUL SACRIFICE + REGENERATION p51.** Does the answer open the activation-start step (before "whenever you
    activate" triggers) to every proactive swift for the active seat, or only to a swift paid through Soul Sacrifice?
    The other seat too (Brutal Outburst is offered to both seats today)?
15. **TEMPEST SCEPTER + RECOIL p50.** Fix only the path attacks, or make Recoil ("Whenever this unit resolves an
    attack") fire on every attack resolution the bearer makes, including Trial of Stone's swings, Rebounding Throw,
    Divine Retribution's attack and its retaliations (today none of them trigger Recoil)?
16. **MYSTIC REVERBERATION + CRACKLING TRAP p49.** The FAQ gives no reason. Refuse Crackling Trap only, or the whole
    "aoe victim" path too (a Kar-Mamok struck by Corpse Explosion, Heartstab Blast or Nature's Wrath also reverberates
    today)?
17. **SPIRIT MASTER + SWARM p43.** With the Spirit Master unit itself engaged with the defender, does the Spirit's
    borrowed Swarm count the master as "another ally"? (Engine: no, it skips the master and the proxy.)
18. **CONVOKE p35 onward.** Is the printed ability now named "Convoke" (then the engine's `SKILL_DB["Convoke Fallen"]`
    is a stale name; `CARD_DB["Convoke"]` is a different card, a channel), or is the FAQ abbreviating "Convoke Fallen"?
19. **ENTRAP THE MIND + RING OF TIME p44.** The grant refusal also hides Reforge, Necromancy, Call Spellbound and
    position skills from Entrap and from Last Wail. Lift it for Spell Recall only, or generally?

Not a question, noted for the record: DEATH THROES + BACK FOR MORE (p51) and IHRENIV + LIENA (p51) have explicit FAQ
answers ("Yes", the initiative player chooses) and the reports ask no question about them; they waited in section 3
only because they were not on the batch 1 list. Built in batch 3 (section 2c), with one question the FAQ entry does not
settle: when the initiative seat is NOT the holder of the hand-gated effect (Back for More, Liastrum Transmuter), may
it be asked, which tells it the other hand? (`docs/decisions.md`, batch 2's p51 entry.)

## 8. What the reports found wrong in the brief or the diff

- The brief for the abilities and errata passes listed Ambush and Empower among sources of "extra damage added
  directly to an attack". In the card data Ambush is a POW bonus (folded into the attack's damage like any POW
  modifier) and Empower Spell adds damage to spell damage only. The engine's extra-damage sources are Rites of Might,
  Wild Strike and Smite (folded into the attack) and Devastate and Rend (separate riders).
- The diff's note that `data/card_database.json` Malwat Cauldron data "already reads 2 or less": the JSON row holds
  only skill names; the text is in `cards.lua` SKILL_DB (and `data/skill_taxonomy.json`, `data/card_effect_tags.json`).
  Same conclusion.
- `effects/spells.lua:12606` says a spell summon "enters play exhausted by default"; the code at `:12891` deploys
  refreshed. A stale comment, not a rule.
- The diff does not say that the RUNEFOLD GAUNTLET "Can I play this spell ..." entries cannot apply to the Gauntlet
  itself (a legacy); they can only mean Runefold Ward.
- The diff's "no rule change" for the abilities section is right against July, but five of its entries are not what
  the engine does today: "no rule change" must not be read as "no engine change".
- ONSLAUGHT + HIT AND RUN (p46) is not new or changed (text identical to July, classed FIXED S130). Of the five
  "changed" interaction entries, B35 and B36 are spelling only and B34 is a rewording; only B32 and B33 touch the
  wording of a ruling, and neither changes the ruling.
- The cards pass's brief left out HORRIFIC ARCHERY and the three later page-27 entries; they were checked anyway.
- Owner ruling 2026-12-21 (`docs/decisions.md:92-98`) now contradicts the FAQ entries for Neutralizing Ward, Reversion
  and Runefold Gauntlet; `movement.lua:5547` records the S62 owner choice "Refused, not searched", which the Amblis
  entry overrides (FAQ above owner rulings).
