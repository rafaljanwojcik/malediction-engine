# Decisions

Decisions whose reason is not visible in the code, so that nobody later "fixes" a deliberate choice. One or two
lines each, with the source. Open questions and planned work are in [TODO.md](TODO.md).

**Authority order for rules:** card text > the official rulebook and FAQ (July 2026, in `docs/reference/`) > the
project owner's rulings > rulings the developer made under the owner's delegation. A delegated ruling stands until
the owner overrules it. Where the text is silent, standing behaviour is kept and the question goes to the owner.
Source: owner, 2026-11-15 ("FAQ is above my rulings").

## Rule rulings

Already recorded elsewhere and not repeated here: `docs/reference/game_rules.md` (engagement needs line of effect,
Heal reach, Protection while exhausted, both decks short at the same Refresh, Everkeep's trade gives no mastery,
a charge or shift as "an action that costs up to 2 AP", charge range and shift terrain, delegated rulings 25, 26
and 30, tall = 1 in); `docs/reference/faq_july2026_engine_check.md` (older rulings the FAQ overrode, owner calls of
2026-11-15); `docs/dev/agent_bridge.md` (granted actions widened to charge and shift).

December 2026 FAQ, batch 1 (2026-12-23, S288; the entries whose answer is unambiguous; FAQ text in
`docs/reference/faq_december2026.md`; spec `spec/s288_december_faq_spec.lua`). Only each entry's literal case:
- **ANDRAVON + Frailty (p19).** "Q: If an ally you own with the Frailty 2 ability would suffer 3 damage (before
  applying Frailty), would using Andravon's Protection trigger Divine Retribution? A: Yes. Follow-up Question: If the
  damage is fully prevented, does the unit still suffer the extra damage from Frailty? A: No." Frailty records its
  extra (`payload.frailty_extra`); Andravon's Protection, draining after it, prevents up to 3 of the damage before
  Frailty and on a full prevention removes the extra too (`Legacies._andravon_figures`). Was: 3 of the 5 prevented,
  2 dealt, no Divine Retribution. **Scripted bots (stated 2026-12-24, S290):** the prompt's `prevent` is now what
  the discard removes (Frailty's extra too on a full prevention), so the bot's two readers (`lua/bot.lua`
  `M5.andravons_protection`: "the hit is lethal and the prevention saves the unit"; the plan helper's
  `dmg <= prevent`, "a full prevention against an enemy attack with Divine Retribution") see a full prevention under
  Frailty: the bot discards for Andravon's Protection more often against a Frailty unit. This follows the rule. The
  HUD prompt states the outcome line's figures since S290 ("prevent 3 of 3 dmg ... (fully prevented: Frailty adds no
  damage)"; `context.base` / `prevented` / `frailty_extra`).
- **TRAMPLE THROUGH (p32).** "... do I consider the entire base of the shifting unit rather than only the traced LoS?
  A: Yes." `Spells.trample_victims` uses Overrun's swept-base test (centre within both radii of the segment), nearest
  first; was: centre within 0.5" of the line. The scripted bot's copy (`P.trample_passed`) now calls it.
- **EMPOWER SPELL (p36) / WITCHCRAFT (p42).** "Q: Does this ability increase the damage dealt by spells that make a
  unit perform an attack (such as Valorous Command)? A: No." Trial of Stone's two swings and Rebounding Throw's throw
  carry `spell_attack` (their damage stays `source = "spell"` for its other readers); both handlers skip it. Was:
  raised.
- **ARK OF LAMENTATION + RUSH OF SALVATION (p52).** "Q: Does Warding Insight trigger when I play Rush of Salvation to
  have another unit absorb damage from an attack? A: No." `rush_absorb` left `_PREVENTION_EFFECTS`.
- **ENTRAP THE MIND + RING OF TIME (p44).** "Q: While controlling an enemy through Entrap the Mind, can I use Spell
  Recall from a Ring of Time equipped to that enemy? A: Yes." Entrap's grant carries `entrap = true`;
  `APSkills.grant_refusal` lets the discard-spell picker through for that grant only, and the granted loop runs the
  action menu's own Spell Recall picker with a granted door (the pick spends the grant's 2 AP). Every other picker
  ability, and Spell Recall in every other grant (Last Wail, Adrenaline Rush), stays refused.
- **KNOCKBACK + SWARM (p51).** "... pushes the defender out of engagement with all other allies before dealing
  damage, does the attacker still gain the [POW] bonus from Swarm? A: No." After the push the Swarm modifier is read
  again and what it lost comes off the damage about to be dealt (`EffectRegistry._knockback_swarm_recheck`), with a
  log line. Only Swarm; no other conditional POW is re-read.
- **MYSTIC REVERBERATION + CRACKLING TRAP (p49).** "Q: If I play this spell while a unit with the Mystic
  Reverberation ability (such as Kar-Mamok) is exhausted, can I deal damage to another unit within 6"? A: No."
  Crackling Trap's class is "refused" (was "aoe"). Corpse Explosion, Heartstab Blast and Nature's Wrath keep "aoe":
  the entry gives no reason that would reach them (left for the owner).
- **TEMPEST SCEPTER + RECOIL (p50).** "Q: Does each individual ranged attack performed through Tempest Scepter
  trigger Recoil? A: Yes." The path drain applies the bearer's Recoil after each path attack's outcome, before the
  path unit's Counterattack / Riposte (`Templates.tempest_recoil_then`); a Recoil that defeats the bearer ends the
  path. Trial of Stone, Rebounding Throw, Divine Retribution's attack and retaliations still trigger no Recoil.
- **PULL + COUNTERATTACK (p52).** "Q: If an enemy with Counterattack is pulled into engagement with the attacker by
  the attack that scored a hit against it, can that enemy retaliate through Counterattack? A: Yes." A Counterattack
  defender out of reach at the hit, whose attacker has Pull, is offered its retaliation inside the Pull's own
  continuation, right after the pull (`Templates.pull_may_bring_in`, `Templates.pull_counterattacks_then`;
  `Combat.resolve_retaliation`'s resolution-time reach check decides). Order: a defender already in reach is
  unchanged (its retaliation stays a section 14.4 trigger ordered with the Pull by initiative); the pulled one never
  enters that choice, it always follows the Pull, so the initiative player cannot order it before the pull.
- **Errata texts (pp4-8).** Price of Devotion (December), Disembody, Entrap the Mind, Enforce Balance and Heartstab
  Blast now read as the errata cards in `data/card_database.json` (then `lua/cards.lua` by `scripts/gen_card_db.py`);
  behaviour already followed them. Entrap the Mind's load-time text replacement (S121) is gone, the data carries it.
- **Pins, no code change:** push / pull never provokes retaliation and Flying passes no obstacle when pushed or
  pulled (p14); no item play / equip and no attachment swap in the action phase without an effect (p14); exhausting
  through an ability is not activating, and an exhausted unit can perform a granted extra action (p11).

December 2026 FAQ, batch 2: owner's rulings (2026-12-23, S289; the entries the owner ruled on; FAQ text in
`docs/reference/faq_december2026.md`; spec `spec/s289_december_faq_rulings_spec.lua`):
- **NEUTRALIZING WARD / REVERSION / RUNEFOLD WARD (pp27-29).** "Q: Can I play this spell after my opponent has declared
  the target for an effect of a spell? A: No." Owner: the cast order becomes: check that a legal target exists ->
  pay -> open the counter window (no targets in its context) -> choose targets -> resolve; a spell with no legal
  target is still never paid for. **Built in part:** the `spell_play` window's context carries no targets on any
  door (channel, proactive swift, reactive swift); `Spells.public_targets` is gone; the agent's swift prompt says
  "its targets are not shown in this window" (they are still chosen before the payment; the window's context does
  not carry them). No reader decided on the targets (the bots' counter choice reads the
  spell's cost and name only; the HUD names caster and spell), so the scripted bots' play is unchanged. **Not built,
  waiting for the owner:** moving the target walk after the counter window (see "Open" below).
- **AMBLIS TRANSPOSITION (p18).** "Q: If a unit cannot fit in the position it would occupy after resolving Amblis
  Transposition, must its owner place it in the nearest possible position where its base can fit? A: Yes." Owner: the
  engine computes the nearest fitting point; Swap Spellbound changes the same way. `Movement.swap_points` /
  `Movement.nearest_place_point` (fix round 2: coarse rings 0.65" apart out to 12", then a fine pass around the first
  ring that fits -- the nearest point to within 0.05" -- at most about 1,300 fit tests where it was 18,277; a free
  region narrower than 0.65" can be missed; the first unit's point is settled first, the second keeps clear of it); a
  chat line names a unit placed off the other's spot. Refused only when no point within 12" fits. Overrules the S62
  owner choice "refused, not searched".
- **FOR HATE'S SAKE (p25).** "Q: If an enemy declares a charge and For Hate's Sake makes that charge impossible to
  perform, does the enemy's charge end without being performed? A: Yes." / "Q: Can I play and resolve For Hate's Sake
  before resolving the enemy Channel spell that triggered it? A: Yes." Owner: build both, for For Hate's Sake only.
  Two new `proactive_swift_window` steps (`SpellsSwift.STEP_SWIFTS`, For Hate's Sake only, while its Quicken holds):
  `enemy_channel`, offered to the caster's opponent after an enemy channel's counter window, before it resolves;
  `charge_declared`, offered to the charger's opponent once a charge is declared (its AP spent), before its free hits
  and move (`Phases.charge_declared_window`: the activation's charge and a granted charge). When something was cast
  the charge is checked again (`Phases._charge_landing` on the declared landing): a charger gone is handed off, an
  impossible charge ends with "<unit>'s charge ends without being performed (<reason>)." Builder's choice where the
  ruling is silent: the declared charge's 2 AP stay spent (as a charge a free hit interrupts, R-S52-1). A bot seat is
  not asked at either step (as at every step); Flow class B.
- **IHRENIV, Last Wail + retaliation (p26).** "Q: Can a unit perform a move or charge that provokes retaliation while
  resolving Last Wail? A: Yes. Follow-up Question: Does damage suffered from retaliation while a unit is resolving
  Last Wail cause that unit to be defeated a second time? A: No." Owner: the action continues: the Spirit finishes its
  move or charge and its attack. While the action lasts, retaliation damage (`source_context.retaliation`: free hits,
  Counterattack, Riposte) cannot take the Spirit below 1 health (a floor, as Diehard's; Relentless census "kept"), with
  "Last Wail: <card> is not defeated again by the retaliation; its action goes on". Other damage is unchanged.
- **SHIFTING WINDS (p30).** "Q: After a ranged attack is redirected through Shifting Winds, can I play another Shifting
  Winds in response to the declaration of the attack's new target? A: Yes." Owner: the new target's owner may play it,
  measured from the new target (the card's normal condition). `Actions.follow_redirects`: after a redirect the
  `attack_declared` window opens again for the new target (`redirected = true`: its owner answers whoever it is, only
  Shifting Winds is offered), again after each further redirect; a redirect back onto a unit the attack already named
  ends the chain there.
- **TEMPEST SCEPTER (p31).** "Q: Do the extra attacks from this relic's effect trigger after checking if the target of
  the attack is valid or after resolving the attack against the initial target? A: After checking if the target is
  valid (within [RNG] and LoS)." Owner: the order does not matter (keep whichever needs the smaller change); the
  extras happen only if the main attack still happens (bearer defeated before its attack -> no extras); "next attack"
  effects stay on the main attack only. **No code change**: the engine keeps the declared target first and already
  makes no extras when the bearer falls before its attack; pinned (TS1, TS2). Open: see below.
- **DEVASTATE and REND (ATTACK p12).** "Q: Is extra damage added directly to an attack considered part of that attack's
  damage? A: Yes." Owner: yes, they are part of the attack's damage: a defeated attacker's Devastate / Rend damage is
  not dealt; Resistance / Shielded reduce the total once; one instance for wards and Protection. `Templates.attack_riders`
  adds them to the attack's damage at its damage site (after the hit window's conversions), on the paths that paid
  them before (the attack action, free and granted attacks, Fang, skill attacks; not retaliations, Divine
  Retribution's attack, the Tempest path attacks or spell attacks), with "<unit>'s Devastate adds 2 damage to the
  attack."; they left `on_attack_resolved` and its section 14.4 order. Followed: a Rush absorber takes them with the
  attack; Caldera's Fist's destroyed-item recount takes off a Rend / Devastate the item gave
  (`Legacies._attack_damage_now`); Stone's Dominance counts them as before; the bot's attack model and the agent's
  defence model reduce them with the hit, once. Fix round 2: the levels are read with the attack's other numbers
  (`Combat.resolve_attack`, `result.rider_levels`), so an attacker removed (not defeated) in its hit window deals them
  with its attack (rulings 7 and 9 together); a defeated one deals neither.
- **BOMBARDMENT's splash.** GUISE OF THE VIDERE p26: "Do effects or abilities that deal flat damage to a target apply to
  determine Stone's Dominance's effect (such as Bombardment)? A: No." Owner: the splash is NOT the attack's damage: it
  lands even when the attacker was defeated before the attack's damage. Reverts the S284 fix round's "no splash"
  (s284 B1 amended; the owner-rulings entry below amended).
- **An attacker removed without being defeated.** Owner: its attack's damage IS dealt (the ATTACK p12 entry says
  "defeated"; ECHO OF SARSTAN p24: moving the enemy out of range does not stop the damage). `Combat.attacker_fallen`
  judges only a defeat (0 health, a defeat under way, or gone through its defeat). s284 U1, U5, S2 amended.
- **Two players' effects on the same defeat (p51)** (DEATH THROES + BACK FOR MORE: "If Death Throes and Back for More
  are triggered by the same unit's defeat and are controlled by different players, does the player with initiative
  determine which player's effect resolves first? A: Yes."; IHRENIV + LIENA, WHO DREAMS: "If a unit's defeat triggers
  both Last Wail and an opponent's Liastrum Transmuter, does the player with initiative determine which player's
  effect resolves first? A: Yes."). Owner: build it (a new decision for the initiative seat). **Built 2026-12-24
  (S290, spec `spec/s290_december_faq_ordering_spec.lua`)**: the `defeat_effect_order` decision
  (`Combat.ask_defeat_effect_order`; Flow class B; HUD "Mine first" / "Theirs first", the other seat sees the generic
  wait; the agent's rows say what each order means; hand-gated for the agent's journal). Raised only when both effects
  are really available on that defeat, for those two pairs only:
  Death Throes + Back for More -- the defeated unit has Death Throes and the initiative seat's `enemy_defeated` window
  would really offer Back for More (`SpellsSwift.offers_reaction`: hand, echo, a Fallen unit to bring back, reaction
  prompts on). Back for More first: the window opens before `on_unit_defeated` fires (Death Throes takes its targets
  when it fires), so the unit it deploys in the defeated unit's place is hit by Death Throes; the window is not opened
  again. Back for More is then also ahead of every other `on_unit_defeated` trigger of that defeat (the player's
  effects first, as section 14.4 reads).
  Last Wail + Liastrum Transmuter -- at Last Wail's door (either door), when the initiative seat's Liastrum Transmuter
  would be offered by this defeat (it defeated the Spirit by the reading the defeat makes, `Combat.defeat_killer_owner`;
  an activation under way that has not used it; a spell the discount makes castable). Liastrum Transmuter first: its
  offer runs before the Last Wail offer and the defeat does not offer it again (`unit._liastrum_offered`).
  The other answer, a refused prompt and a bot seat keep the order before the ruling (the other player's effect first),
  so the scripted bots' play does not change. The mechanism is not general: other pairs of opposing-owner effects on
  one defeat are not offered. **Open (the FAQ entry does not settle it):** Back for More and Liastrum Transmuter are
  gated by a card in their holder's hand, so the prompt is raised only when the initiative seat IS that holder. When
  the initiative seat owns the Death Throes unit / the Spirit, asking it would tell it the other hand (S236's ruling of
  2026-12-10 for hidden-gated triggers: no side question, the initiative side first); today's order is kept there, with
  no prompt. Should that seat be asked (and the hand told), or the holder first declare its effect (as at a table), or
  the order stay as it is?
- **SOUL SACRIFICE + REGENERATION (p51).** "Q: When a unit with Soul Sacrifice and Regeneration is activated, can I use
  Soul Sacrifice to play a Swift spell before resolving Regeneration? A: Yes." Owner: at activation start, before the
  activation-start triggers (Regeneration), offer ALL of the active player's proactive swifts, not only Brutal
  Outburst. `SpellsSwift.offer_activation_start_swifts`: the active seat is offered every proactive swift it could
  cast; the other seat keeps Brutal Outburst only. A bot seat is not asked (as before). Fix round 2: the active seat
  is offered only when at least one activation-start effect will apply to that activation
  (`SpellsSwift.activation_start_effects_apply`: the unit's own Regeneration / Decaying, another unit's Noxious Fumes
  / Dire / Bestow Regeneration / Unleash, Relentless Surge, Soul Tethering, Necrophage, Hazardous terrain; a source
  whose gate is not known counts; inline flags such as Dash do not), as the order cannot matter otherwise (the same
  swifts are castable from the action menu); this also drops the S133 Brutal Outburst offer to the active seat when
  nothing triggers. A save and reload at the offer re-enters the step (`current_activation.start_triggers_pending`),
  and the triggers fire exactly once (they were lost before).
- **STORM'S EYE (p31).** The July answer ("the 3" move cannot be increased") is not printed in December (a layout
  slip). Owner: keep the 3" cap. No code change.
- **Channels from another zone (EXTRA CHANNELS p14).** "Does playing a channel spell from a zone other than my hand
  inherently allow me to disregard the normal channel spell restrictions? A: No." Owner: Spell Recall stays an extra
  channel (RING OF TIME p29 says so explicitly). Reclaim Spell, Spell Plunder, Expropriate: no change now; **open**,
  waiting for an official answer (read strictly, "not inherently" would leave Spell Plunder, itself a channel, unable
  to play a channel).
- **Open for the owner (from this batch).** (1) Item 1's target walk after the counter window: which slots are
  "targets" (unit and position slots; a mode, an X, a card from the hand?); how deep "a legal target exists" is
  checked before payment (the first slot only, as the reaction offers do -- `Spells.spell_target_live` -- or a whole
  legal set); what a paid cast does when a later slot then has no candidate (resolve on the answers it has, "ignore
  invalid targets"?); and the bots and the agent, which send their targets with the cast in one request. (2) TEMPEST
  SCEPTER: a bearer defeated AFTER its main attack (the declared target's Counterattack, Retribution): the main attack
  happened, but with the declared target first the extras would be a defeated unit's; today none are made.
  (3) FOR HATE'S SAKE: a charge it makes impossible keeps its 2 AP spent and `charged_this_activation` (Frenzied is
  discharged) -- builder's choice. (4) SHIFTING WINDS: a redirect back onto a unit the attack already named ends the
  chain there (no further window) -- builder's choice. (5) The swap's nearest points: `unit_a` gets its nearest point
  first and `unit_b` keeps clear of it (not a joint nearest pair) -- builder's choice. (6) The `enemy_channel` step is
  offered inside a nested cast too (`while_spell_resolves = true`: a channel cast while another spell resolves) --
  builder's choice. (7) DEVASTATE: not paid on a retaliation's critical hit nor on Divine Retribution's attack (it
  was not paid there before the ruling either, before or after the hit) -- unchanged, to confirm.

Owner rulings:
- **An attacker defeated before its attack's damage is dealt deals no damage, on every path.** Owner, 2026-12-23.
  July 2026 FAQ, WILL OF THE FORGE: "Follow-up Question: If this unit is attacking, since it was defeated, does it
  deal damage? A: No."; REBOUNDING THROW: "Q: If a unit performing an attack as the result of this spell is defeated
  before resolving that attack (such as by suffering retaliation), can I still return the item to my hand? A: No.";
  WILL OF THE FORGE + REBOUNDING THROW: "If I do destroy the item, does it return to my hand? A: No." Until now only
  the Caldera's Fist path applied it; an attacker defeated in a reaction window of its own attack (Echo of Sarstan
  revealing Somber Surrender, whose heal fed Essence Burst onto the attacker) still dealt its damage. Now an
  attack's damage whose attacker is defeated (0 health, or its defeat under way) ~~or no longer on the battlefield~~
  (**amended 2026-12-23, S289, owner: an attacker removed without being defeated deals its damage**) when the damage
  would be dealt is not dealt, and `on_damage_prevented` does not fire; the log says why. Judged at
  three points of `Combat.apply_damage` (`Combat.attacker_fallen`): at entry (no damage window is offered and no
  prevention pipeline runs), after the `damage_about_to_be_dealt` window (no pipeline runs), and after the
  pipeline's drain (the pipeline has run; the health write and its windows do not). A ward cast in that window for
  that damage -- Ward of Valcaris, Shield of Andravos, Resonant Guard, each "Prevent up to N damage that would be
  dealt to an ally from a single source" -- is spent with it (`Combat._drop_window_wards`); Diehard ("During this
  activation, that ally's health cannot be reduced below 1") is not tied to one damage and stays. It covers every
  attack: the attack action, free and granted attacks, retaliations and free hits, skill attacks, Fang, Overwatch,
  Divine Retribution's attack, the Tempest Scepter path attacks, Rebounding Throw and each Trial of Stone swing (a
  swinger defeated first deals 0 to the comparison). ~~Bombardment's splash is that attack's damage and is not dealt
  either~~ -- **amended 2026-12-23 (S289, owner; GUISE OF THE VIDERE p26 calls it flat damage): the splash is not the
  attack's damage and lands**; the `attacker_fell` mark is gone. A Spirit that falls with Last Wail acts at 1
  health (or its own health, defeated standing) and its Last Wail attack deals damage; the attack it was making
  when it fell deals none. A thrower or swinger that fell first is not recorded as having struck its target
  (`requested_damage`, Mystic Reverberation). Unchanged: an attacker defeated AFTER its damage (a Counterattack,
  Retribution); ~~Rend and Devastate~~ (**amended 2026-12-23, S289: they are part of the attack's damage and are not
  dealt with it**); Thunderous
  Devastation's push and the Tempest Scepter legacy (both skip an attacker no longer in `State.units`); the AP
  spent, the attack counting as made, the attack's `on_attack_resolved` / `on_attack_outcome` fires. Open for the
  owner: whether the attack's other effects (Knockback's push before damage, the hit-window results) should also
  stop; whether Bombardment's splash should also stop when the attacker falls AFTER the defender's damage but
  before the splash (today it lands); whether a ward cast against a Relentless damage that is then not dealt is
  spent (today: spent, though a ward is not spent on Relentless damage that is dealt); the `ally_lethal_damage`
  window is not re-judged (no card in it can defeat an attacker). Spec
  `spec/s284_defeated_attacker_no_damage_spec.lua`.
- **Rush of Salvation against a Phasing defender: Phasing prevents the graze first, the runner absorbs nothing.**
  Owner, 2026-12-21. Rush of Salvation: "As an opponent declares an attack against an ally, another ally may
  perform a move with twice its SPD as long as it finishes that action nearby the defender. If it does, it absorbs
  the damage that would be dealt to the defender." Phasing: "Whenever a graze is scored against this unit, it
  prevents the damage." Prevented damage is not damage "that would be dealt". A critical graze is not prevented
  (the ruling of 2026-12-19), so the runner absorbs its 1; Relentless still beats both. Code:
  `Combat.phasing_prevents_attack`, read at the three Rush absorb sites (`perform_attack`,
  `Actions.apply_attack_damage`, the spell attacks' `_spell_attack_damage`); the damage goes to the defender, whose
  own Phasing prevents it. The spell-attack site is inert: a spell attack's damage carries no attack result, so
  Phasing never meets a spell attack's graze (existing behaviour, unchanged). The extra damage of Rend and Devastate
  that a Rush absorber takes (`effects/skills.lua`) rides on hits only, so Phasing never meets it either. The
  predicate's Relentless term is unreachable at its three callers (they drop a Relentless absorber first) and kept
  so it is correct on its own. Unchanged: the runner's OWN Phasing still prevents a graze it absorbs; Protection and
  Martyr's Vexillum already absorbed nothing of a graze a Phasing defender prevents (their absorb runs after
  Phasing and finds 0). Spec `spec/s276_rush_phasing_spec.lua`.
- **The bot's answer to Dilemma of Fate: code keys `normal` and `hard` (the menu's Normal runs `hard`) pick the option that helps the caster less; Easy keeps the
  first option (the heal).** Owner, 2026-12-21. Card: "An opponent chooses an effect for you to resolve: - Choose an
  ally. It recovers 8 health. - Choose up to two enemies. Deal 4 damage to each of them." The heal is worth the
  most health the caster can recover on one unit, min(8, missing), plus that unit's kill value (and 100 for a
  Seeker or relic carrier) when an engaged bot unit's printed hit reaches its health; the damage is worth the best
  two of the bot's units, min(health, 4 after its reductions), plus the kill value (and 100 for a Seeker or relic
  carrier) when the 4 defeats it; the 100 is counted once (not again when the kill value already holds the
  winning-kill bonus), an exhausted bot unit threatens nothing, and a bot unit with Spell Immunity counts 0 (its
  owner may ignore the spell, and the bot does: `M5.spell_immunity`). Damage only when strictly less; a tie goes to
  the heal. Only a cast by a human or an agent is weighed: a seat that is not a bot, or a remote seat (an agent's
  seat is on the bot roster, `State.is_remote`); a built-in bot's own Dilemma against a bot keeps the first option,
  so bot-vs-bot games do not change. Code: `Bot.dilemma_worth`, `Bot.dilemma_order`, key `dilemma_answer`
  (`lua/bot.lua`). Spec `spec/s276_bot_dilemma_answer_spec.lua`.
- **Pay before looking, everywhere.** Owner, 2026-12-21, by the rulebook (7.3: "1. Declare spell and spend echo.
  2. Declare targets for the first sentence"). A spell that looks at its caster's own deck top or rolls a die as
  part of its cast pays its cost before the look or the roll, and cannot be cancelled for a refund after it:
  Hunter's Sense ("Look at the top three cards of your deck..."), Choice of Brutality ("Look at the top two
  cards..."), Rewrite Destiny ("Look at the top two cards..."), Chaotic Bargain ("Roll a die: ...") and Fortune's
  Favor ("After a player makes an attack roll, roll an extra die. Use either of the die results..."). This overrules
  the session ruling of S34 (Fortune's Favor's "roll before echo": a cancelled offer wasted the roll and cost
  nothing). It extends the ruling of 2026-12-20 (a spell's cost is paid before an opponent chooses for it or a
  hidden pile is shown: Dilemma of Fate, Mind Harvest). A look at an empty deck shows nothing and is refused before
  payment, as before. Code: `Phases.slot_commits_cast` (a `roll` slot, a `peek` source, a `looks_at_deck` slot);
  the reactive swift door now resumes a held roll or deck look. Spec `spec/s276_pay_before_look_spec.lua`.
- **The counter window opens right after payment.** Owner, 2026-12-21. Before the opponent's choice, a reveal, a
  look or a roll; a countered spell does not resolve, nobody chooses, nothing is shown, and the cost stays spent. A
  cast's order is now: the targets a caster declares freely (asked before payment, as before) -> payment ->
  `on_spell_played` (the cast line) -> the spell-played reactions (Spellbreaker) -> the `spell_play` counter
  window -> (not cancelled) the slots held for after payment (the opponent's choice, the look, the roll, and every
  slot after them, compelled) -> Spell Immunity -> the resolver. Spell Recall opens no counter window (as before)
  but its Spellbreaker reaction moved before the held slots too. Spec `spec/s276_pay_before_look_spec.lua`.
  **The cast lines** (builder's choice in the S276 fix round): `on_spell_played` comes at the payment for every cast,
  so a held cast's answers are not on it; once its held slots are answered (not countered, before it resolves) the
  door fires `on_spell_targets_declared` (`Spells.fire_targets_declared`), and the game log ("Red's Dilemma of Fate
  targets ..."), the cue glow and the agent mirror's line and journal (with Chaotic Bargain's die) read it. A cast
  that is not held fires nothing more; a countered held cast has only its payment-time line. The line also names
  the option the opponent chose ("Red's Dilemma of Fate (damage) targets ..."), public once chosen. Two held casts
  of one seat coexist (`Phases._deferred_walks` is keyed by the cast's answers table); an unpaid one blocks the
  seat's next held cast while any prompt but the action menu is up (its payment may take several prompts). A
  reload during a held cast's counter window settles like any interrupted cast: the card is discarded, the echo
  stays spent and the effect is lost. Spec
  `spec/s276_cast_lines_spec.lua`, `spec/s276_held_walks_spec.lua`.
  **Amended 2026-12-23 (S289, December 2026 FAQ pp27-29: no Ward "after my opponent has declared the target"):** the
  counter window's context carries no targets; the owner's new order (legal target checked -> pay -> counter window
  -> choose targets -> resolve) replaces "the targets a caster declares freely (asked before payment)", and the walk
  itself has not moved yet (questions in "December 2026 FAQ, batch 2").
- **The Last Wail action is an action, not an activation.** Owner, 2026-12-21. Protection: "Once per activation,
  this unit may absorb damage that would be dealt to a nearby ally." Last Wail: a defeated Spirit may "perform an
  action that costs up to 2 AP". The Last Wail action shares the per-activation counts of the activation it
  happens in: Protection's uses and Stone's Dominance's latches (per seat), and `skill_usage` when that activation
  is the Spirit's own (it died in its own activation). In another unit's activation `skill_usage` stays the
  Spirit's own: it is keyed by skill name only and belongs to the acting unit, so sharing it would let the
  activating enemy's Curse or Pray use up the Spirit's own once-per-activation skill. (FAQ IHRENIV, "can it perform
  an ability that costs AP through its Last Wail action? Yes", is not contradicted.) An Undo inside the Last Wail
  action keeps the sharing (`State.pop_undo`). A Last Wail outside any activation starts fresh. Code:
  `Actions.share_with_outer`. Spec `spec/s272_engine_wail_protection_spec.lua`.
- **A spell's cost is paid before an opponent chooses for it or a hidden pile is shown.** By the rulebook
  (7.3: "Declare spell and spend echo" comes first), 2026-12-20. Dilemma of Fate asked the opponent, and Mind
  Harvest showed the opponent's hand, before the caster paid, so a caster could see the answer and cancel for
  free. Now the cost is paid first, and after it the cast cannot be cancelled. Extended to a look at your own deck
  top and a die roll, and the counter window moved before the choice, by the rulings of 2026-12-21 above.
- **A paid spell whose opponent never chooses resolves with the first printed option.** Developer's ruling under
  delegation, 2026-12-20; the owner may overrule. Reachable only through a fault or a scripted seat (a player
  has no decline button). The card says "An opponent chooses an effect for you to resolve" and the standing
  ruling is "no decline, must choose", so the caster does not lose the cost for nothing; the log says the choice
  was taken by default.
- **Essence Burst deals the spell's printed cost.** Owner, 2026-12-20 ("printed"). Not the echo or health
  actually paid after a reduction or Soul Sacrifice. Already the engine's behaviour.
- **Soul Sacrifice needs health above the cost.** Owner, 2026-12-20. Griza cannot pay a cost that would defeat
  her. Already the engine's behaviour.
- **Resistance and Shielded reduce damage a unit "suffers", unless the effect says otherwise.** Owner,
  2026-12-20. "Suffers N damage" (Dire, Death Throes, Hazardous terrain) is damage dealt to the unit. Already
  the engine's behaviour: all three go through `Combat.apply_damage`, and only a Relentless dealer skips the
  reductions. Shielded still needs the unit refreshed, so it does not meet damage at the unit's own activation
  start.
- **The connector's lookups follow the engine, not a separate reading.** Owner, 2026-12-20. Whether Griza's own
  defeat gives a Last Wail action (it does: `_last_wail_spirit` in `lua/effects/legacies.lua` asks only for an
  owned Spirit), and which allied absorbs meet damage without a roll (Protection, Martyr's Vexillum, Guardian's
  Aegis), are stated in the `combos` sheet and the `threats` answers as the engine has them; a test reads the
  Lua so the sheet cannot drift.
- **Effect classes in `threats`.** Owner, 2026-12-20 ("yes to all"). Counterattack and Riposte are extra
  attacks; Spell Immunity and Speak no Evil count as cancelling a spell; exhausting an enemy unit is its own
  class. Entrap the Mind is forced movement only: by its text the unit never leaves the table.
- **Phasing does not prevent a critical graze.** Owner, 2026-12-19. Phasing says "Whenever a graze is scored
  against this unit, it prevents the damage"; a natural 1 scores a critical graze, a different result (as in the
  Riposte ruling of 2026-11-17), and its 1 damage goes through. The FAQ has no entry.
- **Deadly Bargain may play the Seeker from the Seeker zone when she is a Spirit.** By text, owner asked for the
  FAQ's answer, 2026-12-19. The card says "You may play one Spirit unit"; Griza's card is typed Seeker, Spirit,
  Unit; a Seeker "can be played from the Seeker zone like a unit from hand" (rulebook); and the July FAQ answers
  "Can I play a Seeker with this spell?" with "Yes" for Dimensional Breach, whose text also says "play". The FAQ
  has no entry on Deadly Bargain itself. She pays her echo, as any Spirit played this way.
- **Pact of Demise: the ally's whole defeat, its Last Wail action included, runs before the enemy unit is
  defeated.** Owner, 2026-12-19 ("current is ok"). So that Last Wail action may attack the enemy unit the Pact
  is about to defeat.
- **A hit reduced by Distract is still a hit.** Owner, 2026-12-19 ("hit is a hit"). Effects that ask whether an
  attack hit (Rend's added damage on the next hit, Fang of the Damned's heal) still apply.
- **Deadly Bargain's Spirit costs its echo.** Owner, 2026-12-18. The card says "You may play one Spirit unit";
  cards that are free say "without spending echo" (Echo of Sarstan, Necromancy), and "play" already charges on
  Answer the Call and Dimension Breach. The FAQ has no entry on the card. The slot offers only Spirits the seat can
  pay for after the spell itself, and it may take the unit the same cast returned from the discard. Closes R-17.
- **Echo of Sarstan plays the revealed spell even when it is a channel in the enemy's activation.** Owner,
  2026-12-18 ("it's played anyway"). The card's own "Play the revealed spell" overrides the timing rule for that
  one cast, through the one-cast extra-channel grant (RB p14), so in the caster's own activation it does not count
  against the one-channel limit either. A channel with no legal target stays in hand. Channels from hand keep the
  normal timing.
- **Dash gained during a unit's activation gives its free move in that activation.** Owner, 2026-12-18. Once per
  activation: a unit that used its Dash, lost the source and regained it gets no second move. This includes Dash
  granted until the end of the activation (Necrophage, Soul Tethering).
- **Last Wail is offered on every defeat of a Spirit, whatever the source.** Card text ("Whenever a Spirit ally you
  own is defeated, before removing it from the battlefield"): attacks, spell damage, and defeats without damage
  (Pact of Demise, Gift of Flesh). A banish or a return to hand is not a defeat. A Spirit defeated while standing
  acts at its current health.
- **Terrain placement ends early only by agreement** (rules §3.2: "If both players agree a piece won't fit, terrain
  placement ends early"). Owner, 2026-12-13, after a Hard agent seat skipped after its second piece and sat out
  while the human placed four: "follow the rulebook". A skip is a proposal: the other seat confirms with its own
  skip (-> husks) or places a piece, which cancels the proposal ("<seat> placed a piece: terrain placement
  continues.") and alternation goes on; no seat is ever passed over. A piece placed in answer by a seat that had
  already placed this sub-stage's piece is banked into the next sub-stage (`State.placement.banked`), so each seat
  still places one per sub-stage; a seat with all its pieces down has only Skip rest left (the drop is refused).
  A bot seat proposes only when it has no legal point or every carry it tried was refused at the drop ("skip
  terrain" stays its last answer, `_placement_answers`, bot.lua); it cannot loop without progress, since the other
  seat's answering piece changes the board (a fresh search next turn) and a seat with all pieces down can only
  confirm. An agent seat is offered "skip terrain" only when no point is listed (`AB.options`, agent_view.lua).
  Overrules the S2x reading "a skip is I'm done" (placement.lua `_advance_turn`).
- **Online, a reaction window shows the waiting player "Waiting for the other player".** Owner, 2026-12-06, after
  the online test: with no line "it seems as if engine is broken for the player who is waiting". Replaces the S193
  rule that painted nothing (so as not to reveal that a reaction is open). The line is the same for every reaction
  prompt and names no card, skill or kind of reaction (`UI_Decision.WAITING_GENERIC`, ui.lua). Applied by the
  developer to every listed reaction prompt, not only swift spells: the owner named the swift window.
- **Rebounding Throw works for a melee-only ally.** Asked: may an ally with RNG 0 make the card's ranged attack ("An
  ally equipped with an item performs a ranged attack with +2 POW against an enemy within 6 inches")? Owner,
  2026-12-06, verbatim: "it should allow it even for melee only units". Built (spells.lua slot 2): the card's 6
  inches is the throw's range for every thrower (RNG 0, a short RNG, or a long one: never past 6); line of sight,
  Pinpoint and Obscuring / Veilpiercer as for any ranged attack; the thrower's own ACC and POW (a unit has one
  attack profile) +2 POW. Kept by the developer's reading, not the ruling: a unit whose RNG is printed '-' never
  throws (rules: RNG '-' "cannot make ranged attacks ever"; Paxos Gorehorn, Discordant Voice). Replaces S31 fix round
  F17's RNG-above-0 requirement.
- **A spell being resolved cannot be discarded** (Jinx). Owner, 2026-11-16.
- **A granted ranged attack by an engaged unit provokes free hits**, like the same shot in its own activation
  (FAQ p11). Owner, 2026-11-16.
- **Nimble covers a charge's movement**: no free hit for charging away. Overrides the older "Move only" reading.
  Owner, 2026-11-16 ("the charge's first part is still movement").
- **Hunter's Sense and Choice of Brutality trigger Ark's Vision**; the reveal is offered first and the card's own
  choice is made from what remains. With one card left, Choice of Brutality puts it in hand: no banish, no damage.
  Owner, 2026-11-16 and 2026-11-17.
- **Frenzied: a charge that cannot be executed by the rules is no valid charge**; the unit may move normally.
  Owner, 2026-11-16 (standing behaviour).
- **Relic victory is checked at the end of the End Phase. A refreshed unit must activate; it may do nothing.**
  Owner, 2026-11-16.
- **Deathshroud Mire:** a target is visible when a line to any point of its base does not cross the mire. A shift
  into the mire from outside stays refused (RB 6.5 traces sight to the destination). Owner, 2026-11-16 / 11-17.
- **Effects others put on a Spirit still apply to its Spirit Master attack.** Owner, 2026-11-16, kept 2026-11-17.
- **Brutal Outburst after the roll** is offered on every attack roll: retaliations, Overwatch, granted and skill
  attacks. Owner, 2026-11-17.
- **Martyr's Blessing is offered when its unit died to a spell** (FAQ p34 is unconditional). Owner, 2026-11-17.
- **Counterattack does not answer a retaliation free hit** (an answer never triggers an answer); Counterattack and
  Riposte do answer Trial of Stone, Rebounding Throw and Tempest Scepter attacks; Riposte does not trigger on a
  critical graze. Owner, 2026-11-17.
- **A paid X is at least 1.** Spell targets are declared before payment. The reinforcement anchor must have been on
  the table "from a previous round" (RB p9). Owner, 2026-11-15.
- **A Chaotic Impulse spell that is not played stays on top of the deck.** Owner, 2026-11-15.
- **A human charge onto a landing with no line of effect to the target is refused** like any other illegal charge
  drop: standee back, no AP spent. Owner, 2026-11-06.
- **A base that already clips an obstacle region may not move deeper into it**; along the edge or out is free.
  Moves and charges (`Terrain.band_blocked_by_region` exemption 2) use the forced-move stop's measure: the centre
  may not come nearer the region than at the start (`Terrain.CLIP_DEPTH_EPS_SQ`). Flyers skip the band (game_rules.md,
  Flying: "Can move over obstacles and other models"). Owner, 2026-12-05.

From card text or the FAQ (recorded because the engine once did otherwise):
- **Runefold Acquisition then Dual Spell:** a discard cast uses the activation's one channel; Dual Spell needs a
  first channel from hand. Card text and FAQ (Runefold Gauntlet).
- **Reforge compares the rank of the unit using it**, not the target's. FAQ.
- **Distract's critical graze keeps "extra damage"** (Smite's +5 still applies). FAQ.
- **Empower Spell adds only to spells its owner plays.** Card text ("a spell you play").
- **Frenzied is compelled by any legal charge landing**, not only the straight-in one. Card text and FAQ.
- **A charge may sidestep obstacles while its base stays on the traced line** (S246, from live players; RB p12:
  "The charging unit can slightly adjust its movement along the way to avoid obstacles as long as the unit's base
  does not leave the traced LoS trajectory"). Before, a third unit clipping the straight lane from one side refused
  the charge. Now the straight line is tried first, exactly as before; only when its swept base is blocked does
  `Movement.charge_dodge_route` look for a route past one or more obstacles. The rule: one traced line from the
  charger's centre to a point of the target's base with LoS clear along it; every vertex of the route within the
  charger's base radius of that line, moving only forward along it; every leg's swept base clear and not through
  the target; every waypoint's base on the table and off every model, husk and obstacle; at most 2x SPD in total.
  The search: 5 traced lines, a grid in each line's corridor (every 0.5 inch along, 5 offsets across), forward edges
  to the next 2 columns, shortest route, then waypoints dropped where the leg stays clear. Bound: about 4000 leg
  checks at most (a safety stop at `CHARGE_DODGE_SWEEP_CAP`); measured worst 326, about 2 ms in plain Lua. A
  landing that still has no route keeps the old refusal text. The landing rule of 2026-11-15 (no flank landing) is
  unchanged. The executor walks the route, and Hazardous terrain is judged along its legs.
- **A charge's landing is judged by its base, as the rulebook words it (owner, 2026-12-15: "on par with the
  rulebook, not our own rulings").** RB p12: the base "does not leave the traced LoS trajectory". The landing is
  legal when the charger's centre is within its base radius of a traced line: charger's centre to a point of the
  target's base, with clear line of sight (`Movement.charge_base_on_traced_line`). This replaces the ruling of
  2026-11-15 (the landing's CENTRE on such a line), which refused landings the text allows. Measured in the
  owner's online game on 2026-12-15 (Nar'Tak on Mad Jonru, an Abyssal Hybrid 0.37" in front of the target): the
  landings 35 to 60 degrees round were 0.22" to 0.74" off the nearest clear line with a 0.886" base, and all were
  refused. With the rule, that position allows landings up to 80 degrees round; 85 and 90 are refused. Two equal
  0.75" bases in contact: 90 degrees is legal by 0.0014" (the 0.01" slack), 120 is refused. A landing clear of
  every line (Example 2's flank) is refused as before. An adjusted charge (a route round a blocker, or a landing
  off every ray through its centre) shows its traced line in white with the lane while the standee glides, for
  every seat (`Bridge.charge_flash`'s `trace`); the line goes when the glide ends. A refused landing reads "the
  base would leave the line of sight (a charge cannot flank)", and a blocked Charge button adds ", and going
  round it would take the base off the line of sight". Do not narrow the landing test back to the centre.
- **A glide holds the standees beside its route (owner, 2026-12-15: "this movement shouldnt nudge the other
  unit").** A route may pass another base with no gap (a charge round a blocker does), and standees are loose
  physics objects. While a glide runs, every other unit's standee within 0.3" of the route (rim to rim) is locked,
  and unlocked when the glide ends, with a timed backstop and a release on session reset
  (`Bridge.hold_glide_neighbours`). A standee locked before, in a hand or in motion itself is left alone. This is
  prevention, not a measured fix: the lean in the owner's clip (9 degrees, 0.05" off) was the same before and
  after the hold at that spot, because the staged blocker stood on the edge of a terrain object. On flat ground
  the neighbour read 0.00" off and upright after the pass, with the hold. The upright check of 2026-11-29 stays.
- **A charge refused for leaving the line shows the line of sight there is (owner, 2026-12-15).** The refusal's
  flash draws one clear traced line in white (`Movement.charge_clear_line`) beside the red lane, so the player
  sees that sight exists and the base cannot follow it. Only for the "off the line of sight" refusal.
- **Divine Retribution's attack is an attack** (not a retaliation): attack-damage effects, Counterattack and
  Riposte see it. Card text and FAQ.
- **An Entrap-controlled unit is "an ally", not one "you own"**: "allies you own" effects skip it. FAQ.

Delegated (the developer, on the owner's behalf; open to his overrule):
- **Phasing prevents all of a grazing attack's damage**, Smite's extra damage included (FAQ: "fully prevented").
- **A charge triggers Overwatch** (a charge contains a move; the text does not exempt it).
- **A Frenzied unit that charges through its own Unstoppable Rush has made its charge** this activation.
- **Everkeep Reliquary's trade may be offered in the middle of an attack** ("at any time during the action phase").
- **Protection absorbs any damage source**, spells included.
- **Two Resonant Guards on one hit** each prevent up to their own X, in turn.
- **Spell Immunity is offered against spells that affect a unit without targeting it** (Retribution, Curse of
  Lethargy, Dreadheart's Presence).
- **A unit whose first move is refused stays exhausted**: activation exhausts at its start.
- **A move whose destination overlaps a friendly base is nudged**, not refused (text silent; standing behaviour).
- **Everlasting Heart: the carrier's defeat fires defeat abilities.** The carrier is defeated (FAQ p20 EVERLASTING
  HEART: "When a unit with this relic is defeated, does my opponent gain mastery? A: Yes."), so every "is defeated" /
  "defeats" ability fires once (Echoing, Essence Binder, Reap, Reclaim Spell, Death's Whisper, Transmuter, Last
  Wail ...), the opponent gains the unit's cost once, the owner loses 10 for the relic once, one husk is placed,
  and the card goes to its owner's hand instead of the discard pile. Effects that take the defeated card from the
  discard (Body Harvest, Death Undone) find nothing for that defeat and touch neither the hand nor another copy in
  the pile; "a unit card entered a discard pile" (Consume Carcass's Quicken) is not met, and Chaotic Impulse
  ("Whenever a defeated unit enters your discard pile") does not trigger. Gift of Flesh on a carrier
  is the same. A Seeker carrier goes to its Seeker zone. Code: `Combat.heart_returns_to_hand`, decided when the
  defeat starts and kept on the unit (`_heart_return`) across a reload. Ruling of 2026-12-08, found in a live game
  (Body Harvest missed a Heart defeat). Replaces the "mastery only" scope of G21 in
  `docs/architecture/engine_contracts.md`.
- **An Entrapped Everlasting Heart carrier's card goes to its true owner's hand.** A carrier taken by Entrap the
  Mind and defeated without damage (Price of Devotion's sacrifice: no lethal damage, so Entrap does not hand the
  unit back first) returns to the hand of the seat that owns the card, not the controller's (the card text says
  "its owner's hand"). Left as it was: who gains the mastery and who pays the relic penalty in that case (they
  follow the controller, the unit's `owner` at the defeat, as for every defeat of a controlled unit; the same
  reading as Convoke Fallen's CF-a in `lua/effects/convoke.lua`). Code: `heart_hand_owner` in `Combat.process_defeat`.
  **The "Left as it was" half is overruled by the owner, 2026-12-16** (S257): a unit defeated while controlled
  through Entrap the Mind gives its mastery to the caster (the true owner's opponent), never to its true owner; the
  true owner (the card's owner) pays the relic penalty; and the true owner's units get no free hits on it while it
  is controlled away. Code: `Combat.process_defeat` (the mastery), `Combat.lose_relic_on_defeat` (the penalty),
  `lua/engagement.lua` (the free hits). Guarded by `spec/s257_rulings_combat_spec.lua` C1-C5.
- **An Everlasting Heart carrier's defeat prints one chat line.** "[Everlasting Heart] Red Jonru's Collector was
  defeated — Blue gains 3 mastery; the card returns to hand." The relic's own "Everlasting Heart returns to deck
  on carrier defeat." line is dropped for it (`quiet_return` on `Combat.lose_relic_on_defeat`), on both the
  ordinary defeat and Gift of Flesh. The line said nothing about the relic deck before either; the relic still
  goes to the bottom of the relic deck. Warnings (a relic card with no GUID, a husk that could not spawn) still
  print.
- **A Reaper's Edge kill of an Everlasting Heart carrier returns the card to hand, not to the banish pile**
  (standing behaviour: before 2026-12-08 the Heart took the unit before Reaper's Edge was read). Open for the owner
  (TODO.md). **Overruled by the owner, 2026-12-16** (S257): the seat holding the initiative chooses which resolves
  first, from rules §14.4 ("Different owners → initiative player chooses WHICH PLAYER resolves ALL their effects
  first"): Reaper's Edge banishes the card, or the Heart returns it to its owner's hand. The default is the Heart (no
  initiative, a prompt that cannot be shown, or a reload that loses the prompt); a bot seat picks the branch better
  for its side without a prompt. Code: `Combat.ask_heart_or_reaper`. Guarded by `spec/s257_rulings_combat_spec.lua`
  B1-B10.

Builder's rulings of 2026-12-07, Nar'Tak deck stage 1 (Relentless; the owner may overturn). Relentless: "Damage
dealt by this unit cannot be prevented, absorbed, or reduced." (Anga-Kith Fangs, Anga Ravager). Code:
`Combat.is_relentless`, the `relentless` flag on the damage pipeline payload and the two window contexts in
`Combat.apply_damage`; guarded by `spec/s198_relentless_spec.lua`, including a census of every handler on the
pipeline.
- **Relentless beats every effect whose text says prevent, absorb, reduce or "fewer"**: Phasing ("it prevents the
  damage"), Shielded and Resistance ("suffers N fewer"), the Guardian's Aegis aura (Resistance 1), wards (Ward of
  Valcaris, Shield of Andravos, Resonant Guard: "Prevent up to"), Protection and Martyr's Vexillum ("absorb"),
  Rush of Salvation ("it absorbs the damage"), Andravon's Protection ("prevent up to 3"), the "2 fewer" half of
  Caldera's Fist (the "2 extra" half is still offered to the attacker's seat; see F4 below), Price of Devotion
  ("Prevent the damage").
- **It does not beat effects that do not use those words**: Persist ("it survives with 1 health"), Distract and
  Disembody (they change the hit into a (critical) graze, the attack's result, not the damage), Diehard ("that
  ally's health cannot be reduced below 1": a floor on HEALTH, read like Persist), Echo of Sarstan and Retribution
  (neither lowers the damage). Caldera's Fist's recompute when it destroys the ATTACKER's item (FAQ p24-25: the
  item's bonus no longer applies) is a recount of the attack, not a reduction, and stays.
- **Increases still apply to Relentless damage** (Empower Spell, Witchcraft, Frailty, Caldera's 2 extra, Rend,
  Devastate, bonus damage): the pipeline still runs; only the mitigating handlers skip.
- **A ward is not offered and not spent against Relentless damage**: the window does not list a prevent/absorb
  swift (Ward of Valcaris, Shield of Andravos, Resonant Guard, Price of Devotion), Rush of Salvation is not
  offered when the declared attacker is Relentless, and an already armed ward stays armed for the next damage.
  Price of Devotion's resolver also refuses a Relentless trigger before it sacrifices anyone.
- **Rend's and Devastate's extra damage is dealt by the attacking unit** ("it deals N extra damage"), so it
  carries the attacker as its source (`source_unit_id`; it had none). Its `source` stays unset, so the readers
  that look only at attack damage (Caldera's Fist, the damage_suffered window, Divine Retribution, Hit and Run's
  attack branch, Protection's "defeated nearby the attacker") are unchanged. Each Trial of Stone swing likewise
  now names its swinging unit. What DID change for games with no Relentless unit (fix round F7): when Protection
  or Martyr's Vexillum absorbs that extra damage or a Trial of Stone swing and the absorber is defeated by it,
  `Combat.settle_absorber_defeat` now receives the dealing unit as the killer, so that unit's "when this unit
  defeats an enemy" triggers fire (before, the absorber died with no killer); the game log's damage line adds
  "from <unit>"; the damage window's prompt and the agent journal name the unit.
- **Damage caused by a unit's own attack or by one of that unit's own abilities is damage dealt by that unit**,
  whether the text says "deals" or "suffers" (fix round F2 + F3). A unit's damage to itself never counts (Penance,
  Decaying, Recoil, Fang's cost: a cost the unit pays is not damage it deals). Damage from spells its owner plays,
  from hazards, from legacies, and reflected damage (Retribution) does not count. Where the damage already
  carried the unit as `source_unit_id` nothing changed; where it carried no source unit, a `dealt_by` field is
  passed that ONLY the Relentless read uses (`Combat.apply_damage`), so kill credit, triggers, the log and the
  journal stay exactly as they were. Every unit-caused damage site, with its class:
  - counts, already `source_unit_id`: attacks of every kind (perform_attack, skill attacks such as Wild Strike,
    Smite, Bombardment's own shot; free and granted attacks, Cleave's; retaliations; the Divine Retribution
    ally's attack; relic attacks such as Tempest Scepter; Rebounding Throw's throw; each Trial of Stone swing);
    Rend and Devastate extra damage; Death Throes (async arm); Overrun's pass damage; Relocate's landing damage;
    Soul Tithe (an ally of its own, still dealt by it);
  - counts, `dealt_by` added: Bombardment's splash (`skills.lua`), Dire and Noxious Fumes (`templates.lua`
    on-activate aura), Death Throes' sync arm (`templates.lua`, a 2-argument defeat), Trapjaw Chain's 3 damage
    (`registry.lua`, the item's "pulled by it");
  - never counts (self): Penance, Decaying, Recoil, Fang's 3-damage cost;
  - never counts (not a unit's): spell damage (including Retribution's reflected damage and the pack spells),
    Essence Burst (a legacy), terrain hazards.
- **A unit's damage to itself is not Relentless** (Penance's self-damage carries the bearer as its source): a cost
  the unit pays is not damage it deals.
- **Caldera's Fist against a Relentless hit (fix round F4)**: the attacker's seat is still offered "2 extra" on the
  attacking unit's items. The seat whose unit SUFFERS the hit is not prompted for that unit's items at all: with
  the "2 fewer" option gone, its only option would be adding 2 to the damage its own unit suffers. (Argument the
  other way, for the owner: a defender might destroy its own item for an item-destroyed payoff such as
  Hammerhaft's Heritage; that choice is no longer offered against Relentless.)
- **A hit stops being Relentless when the attacker's Caldera's Fist destroys its only source (owner's ruling,
  2026-12-10; overturns the builder's fix round F5, which kept the whole hit Relentless)**. FAQ p24-25: a
  destroyed item's bonus no longer applies to the attack. When the attacker's Relentless comes only from an item
  (Anga-Kith Fangs) and the attacker's own Caldera's Fist destroys that item during the hit, the hit is not
  Relentless from that moment: the +2 still applies, and everything resolved after the destruction works as
  against a normal hit. A unit with printed Relentless, or with another surviving source, keeps it. Code:
  `Combat.relentless_lost`, called by Caldera's Fist after the destruction; guarded by
  `spec/s198_relentless_spec.lua` ("R10").
  - **Order in the engine.** `Combat.apply_damage` opens the `damage_about_to_be_dealt` window (ward casts), then
    fires the pipeline: every handler runs synchronously (Resistance, Shielded, the Aegis aura, Phasing, armed
    wards and Resonant Guard change the amount there; Protection, Martyr's Vexillum, Andravon's Protection,
    Distract, Persist and Caldera's Fist only queue a prompt), then the queued prompts drain in pipeline order
    (Protection and Distract, then priority 2 by initiative seat (Caldera's Fist, Vexillum, Andravon's), then
    Persist), then the `ally_lethal_damage` window (Price of Devotion), the health write, and `damage_suffered`.
    So the attacker's Caldera prompt comes AFTER every synchronous reduction had already skipped the hit.
  - **What the engine does about it.** When the hit stops being Relentless, the handlers that skipped it (tagged
    `relentless_beaten`: Resistance, Shielded, the Aegis aura, Phasing, armed wards, Resonant Guard, Protection,
    Martyr's Vexillum, Andravon's Protection) run again on the live hit, once; the prompts they raise are put right
    after Caldera's Fist, before Persist. Price of Devotion reads the hit's current state and is offered. Rend's
    and Devastate's extra damage comes later and is read fresh, so it is no longer Relentless either.
  - **What still cannot apply after the destruction**: the ward casts of the `damage_about_to_be_dealt` window
    (Ward of Valcaris, Shield of Andravos, Resonant Guard cast in answer to this hit; the window closed, without
    offering them, before the pipeline; Diehard was offered, Relentless does not beat it) and Rush of Salvation
    (chosen when the attack is declared, before any damage). Neither is re-offered. A re-run reduction also sees
    the hit with every increase already in it (the +2, Frailty, Empower), so a ward's "prevent up to N" can take
    part of the +2 that in a normal hit it would not have met; and Diehard's floor ran before the +2, as it does
    today for any Caldera's +2.
  - **The increases keep what they added (Frailty, Empower Spell, Witchcraft)**: on the re-run path they were
    added while the hit was still unreduced, so a hit that the target's reductions would have taken to 0 first
    still carries them (Frailty adds only to a hit above 0, and Caldera's Fist offers nothing on a hit at 0).
    Example: 1 damage, Resistance 1, Frailty 1, the attacker destroys its Fangs for +2: 1 + 1 + 2 - 1 = 3 lands.
    The same hit from an attacker without Relentless is 1 - 1 = 0: no Frailty, and no Caldera's Fist prompt.
  - **The bot and the agent view** read the same fact before the pick (`Combat.relentless_ends_with`: is this item
    the attacker's only source of Relentless?). The bot destroys such an item for "+2" only when no other item
    gives the kill and the kill still holds after the target's returning reductions and armed wards. Phasing and
    any absorb the re-run could offer (Protection within 1", a Martyr's Vexillum bearer, Andravon's Protection
    with cards in hand) count as no kill; a hidden card (Price of Devotion) is not read. The agent view's prompt
    text names that option as ending Relentless. If a re-run handler throws, it is reported in chat and skipped,
    and the hit still resolves.
  - **The defender's Caldera's Fist (fix round F4) depends on the order**: both seats' Caldera's Fist sit at the
    same priority, so the initiative seat's prompt comes first. If the attacker's seat holds the initiative, its
    destruction comes first and the defender's seat is then asked normally ("2 fewer" or "2 extra"). If the
    defender's seat holds the initiative, its prompt came while the hit was still Relentless and was not raised.
- **Not beaten, named here so nobody re-checks them (fix round F9)**: Shifting Winds ("redirect that attack")
  changes the attack's target, not its damage; the redirected damage is still Relentless. Echo of Sarstan can
  reveal or arm a ward; the ward then simply stays armed (it neither prevents Relentless damage nor is spent by
  it) and works on the next non-Relentless damage.
- **The census's limit (fix round F8)**: `spec/s198_relentless_spec.lua` counts literal registrations on
  `on_damage_about_to_be_dealt` per file; registrations through a variable event name are pinned per file
  (`Events.on_recipe`'s body, `Templates.register_effect`'s `on` wrapper, the agent journal, an observer), so a
  new one goes red and must be read by hand. It cannot see a registration split over lines or made through an
  alias of `Events.on`.

Builder's rulings of 2026-12-07, Nar'Tak deck stage 2 (Disruptor; the owner may overturn). Disruptor: "During this
unit's activation and the activation of enemies within 3", spells your opponents play cost 3 extra echo."
(Intemerate Charm; Nar'Tak Bluebane prints Disruptor 4). Code: `Spells.disruptor_surcharge`, added at the top of
`Spells.get_echo_cost`; guarded by `spec/s199_disruptor_spec.lua` and `spec/s199_disruptor_bot_spec.lua`.
- **Who pays, and when**: a spell played by a seat that does not own the bearer, while the active unit is the
  bearer ("this unit's activation") or an enemy of the bearer within 3 inches ("the activation of enemies within
  3""). Read when the spell is priced, as Catalyst's 6 inches is. The 3 inches are measured rim to rim with line of
  effect (`Movement.is_within`, as Catalyst; rulebook p11, every measurement needs line of effect): tall terrain
  between the bearer and the active enemy switches it off. No activation in progress,
  no surcharge. An ally of the bearer being active is no enemy's activation, however close.
- **One unit: only the highest Disruptor applies** (rulebook, the same ability twice on one unit: only the highest
  modifier applies), so Nar'Tak wearing the Charm is 4, not 7. **Two bearers both apply and add up** (each is its
  own unit's ability).
- **The surcharge is added first; the reductions apply to the raised price**: Arcane terrain and Spell Focus inside
  `get_echo_cost` (each floored at 0, so the order matters: Liastrum Decimation at X = 1 with Arcane and Spell
  Focus costs 1 + 3 - 1 - 1 = 2, not 0 + 3), then Catalyst at payment, Liastrum Transmuter's "2 fewer" on its own
  door. Text: "cost 3 extra echo" is a cost increase, and "reduce the cost" / "costs 1 fewer" read the cost as it
  stands.
- **A free cast stays free** (Echo of Sarstan, Spell Plunder, Rippling Potential, Spell Recall, the Transmuter's
  nested cast after its own charge): "play it without spending echo" sets the price, and there is nothing to add to.
  A spell played for free is not affected by Disruptor at all, **its X range included** (fix round: a free
  Liastrum Decimation offers the X range it would offer with no bearer near; `PackSpellsA.ld_max_x` reads the full
  price without the surcharge). **A paid X-cost spell pays X + 3**, and its X range is what echo covers at the
  raised price. **Other extra costs pay
  it too**: Runefold Acquisition charges the raised price plus its own 1; Chaotic Impulse's paid cast pays it.
- **Costs paid in something other than echo**: the surcharge is echo added to the spell's echo cost, and whatever
  pays that cost pays the raised one. Soul Sacrifice therefore offers health equal to the raised price (it pays
  "the cost", and the bearer must survive it); a Catalyst is offered on the raised price.
- **A bearer that is defeated, mid-defeat, at 0 health or off the table does not apply; nor one whose own abilities
  are suspended** (Spirit Master's swap for one attack, read through `EffectRegistry.has_skill`, the only
  suppression the engine has).
- **A copy lent by Spirit Master does not count** (fix round): the ability is counted once, on the unit that really
  has it (its printed skill or its own item), never again on the Spirit it is lent to for one attack
  (`EffectRegistry.own_skill_level` skips the `spirit_master_lent` source). A Spirit that has its own Disruptor
  counts it outside the loan; during the loan its own is suspended (the line above), so it adds nothing then.
- **A repeat that is not a play does not pay it**: Mystic Reverberation's replay (`Spells.replay_effect`, no echo
  at all) and the action an Arcane Mirroring ally repeats (a granted action, not a spell). Arcane Mirroring itself
  is a swift and pays it like any other.

Builder's rulings of 2026-12-07, Nar'Tak deck stage 3 (Anga Ravager and Knight of the Takras; the owner may
overturn). Code: `APSkills.echo_max` and the Fervor resolver (`lua/effects/skills.lua`), Stance and the generic
`ability_choice` prompt (`Templates.ability_choice`, `lua/effects/templates.lua`); guarded by
`spec/s200_ravager_knight_spec.lua`, `spec/s200_ability_choice_spec.lua` and `spec/s200_ravager_knight_bot_spec.lua`.
- **Fervor N spends up to N echo** (Fervor 1 on the Knight: 1; Fervor 2 on Siro: 2, as before). The limit is the
  unit's Fervor level. Arcane Mirroring cannot lend Fervor at all: a mirrored ability goes through the granted-action
  path, and that path refuses every skill that walks a target-then-amount picker (`APSkills.grant_refusal`, the
  `slots` term, ruling GR-a of S76), so Fervor is never a mirror candidate. A request over the limit is refused
  like an over-limit Fervor 2 request always was: "invalid echo amount", the AP back, no echo spent. Ruling FV-a'
  stands: spending 0 is not "if you do", and with 0 echo Fervor is not offered.
- **Rend: the second melee hit only** (fix round; builder's ruling, the owner may overturn). "Whenever this unit
  scores a second melee hit against the same enemy during an activation, it deals N extra damage" pays once per
  enemy per activation, on the second hit, never on the third or a later one. For it: the card says "a second", not
  "each hit after the first", and a third hit is not a second. Against it: a hit after the second is still a hit
  after a first, and the engine paid every hit from the second on (`second_melee_hit`, hits >= 2) since the
  template was written. That reading was never a recorded ruling, only the code. This changes cards already in the
  game: Feral Gauntlets (Rend 3) and Muq'Tovor (Rend 5) now pay once per enemy too, so Onslaught's three hits on one
  enemy add the bonus once. A hit that already paid cannot pay again if the same attack's trigger fires twice (a
  latch on the activation record). A Rend gained after the second hit does not pay on the third. The bot's damage
  model adds the bonus to the next swing only when exactly one hit is in.
- **Retaliation hits do not count toward Rend's "second hit"** (standing reading, stated here): only the hits of
  the unit's own attacks are counted (paid, free, granted and skill attacks, through `Actions.note_hit`). A
  Counterattack or Riposte hit is counted by no one, so it is neither a first nor a second hit.
- On a Relentless unit the Rend bonus is Relentless too (ruling 3a of stage 1). Rend 4 is Rend at level 4.
- **Stance is mandatory** ("choose one"): there is no decline. A prompt that cannot be shown, and the bot's
  "no preference" answer, take the default pick (below). An answer that names neither option is refused and the
  prompt is asked again with a line naming the two answers; the fourth such answer in a row takes the default, so
  nothing can stall.
- **A unit with two Stances is asked once, at the higher level** (same-name abilities collapse: the printed Stance 2
  and a granted Stance 3 give one prompt at +3).
- **Once per activation, before the unit acts**: the choice is made as the activation starts, on the same step as
  Command Beast and Unleash. It is made on every activation the unit has. Last Wail's and Entrap the Mind's
  sub-activations are granted actions, not activations, and ask nothing.
- **The buff lasts until the activation ends on every route**: the end of the activation, a defeat or a return to
  hand mid-activation, and a reload after the activation is gone. A reload during the activation keeps it.
- **A unit that gains Stance after its activation started is not asked** (the moment "whenever this unit
  activates" is over), so a copy of Stance (Soul Tethering, Necrophage) does nothing that activation.
- **A bot seat that no bot loop answers gets the default pick without a prompt**, as Ark's Vision. The default pick
  is +Speed when the unit can attack no enemy from where it stands, is not engaged, and some enemy is out of its
  charge range now and inside it with the extra Speed; otherwise +Accuracy. The bot uses the same rule. The "inside
  it with the extra Speed" half is a distance check only (no line of effect, no blocking terrain or models).
- **A reload while the Stance prompt is open makes the default pick** (fix round; the choice is mandatory, so it is
  not left unmade): while the same activation is still live, the default pick is applied the way an answer would
  be, one line says so ("Reloaded: Red's Stance choice was made automatically: +2 Accuracy.") and the action menu is
  raised again. If the activation is gone, or a Stance bonus is somehow already on the unit, nothing is applied and
  the line reads "... was abandoned." A choice that can be declined (later uses of the same prompt) is still lost
  on a reload, as every other mid-resolution prompt.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 4 (Nar'Tak Bluebane and Rushdown; the owner may overturn).
Rushdown: "This unit performs a charge. If it scores a hit, it may perform a melee attack after the charge
resolves." Code: `APSkills.DEFINITIONS.Rushdown` (`charge = true`) and `APSkills.charge_skill_hit`
(`lua/effects/skills.lua`), `Phases._action_charge_skill`, `_action_charge_execute`'s `opts.skill_name` and
`Phases._drain_cleave_attacks`' label (`lua/phases.lua`); guarded by `spec/s201_rushdown_spec.lua` and
`spec/s201_rushdown_bot_spec.lua`.
- **Rushdown is a 2 AP action that performs a normal charge**, through the Charge action's own door: the same
  validation, landing, AP, free hits for leaving an engagement (Nimble still exempts its bearer), and bundled
  attack with every charge bonus. A unit with Rushdown may still make the plain Charge.
- **"Scores a hit" is a hit or a critical hit** on the charge attack. A graze, a critical graze (a hit Disembody
  turns into a graze too), a refused or cancelled attack, and a charger no longer active or no longer on the table
  (a charger defeated by the target's Counterattack, say) get no extra attack. A charge attack cannot be redirected:
  the one redirect in the engine, Shifting Winds, is for ranged attacks only.
- **The extra attack is optional and offered once, after the whole charge attack has resolved** (damage, defeats,
  retaliation, and any Cleave the charge attack earned, which is offered first). It costs 0 AP and may target any
  enemy the unit can legally melee then, not only the charged one. It is a **declared** attack (the attack-declared
  event and swift window fire), as the active unit's Cleave attack is (`Actions.perform_attack` with `cleave`;
  delegated ruling 30 leaves that one open, and Rushdown follows it; settled by the owner on 2026-12-16: every attack
  is declared). It is not a charge: no charge bonus applies.
- **No enemy in melee reach: nothing is offered** (one line says so). Declining ends it.
- **Usable only when a charge could be declared**: the activation's unit, 2 AP, a unit that can make a melee attack
  (not Ranged Only), then the charge door's per-target checks. A Frenzied unit may use it, and it satisfies "must
  charge". Single Minded forbids it as it forbids a charge. Not inside a granted action (the granted loop has its
  own charge and no door for the extra attack).
- **No limit per activation** beyond its AP cost.
- **The seat's route**: the Rushdown button in the skills panel arms the next charge drag (the prompt line says
  "[RUSHDOWN — drag onto an enemy to charge]"); clicking Charge then cancels the arm and leaves charge mode
  altogether (`onToggleChargeMode`, `lua/main.lua`); a second click enters the plain Charge. A
  reload drops an armed, not yet dragged Rushdown (nothing was spent). A reload at the extra-attack prompt raises it
  again (the grant is on the serialized activation, Flow class A as Cleave).
- **A charge is never undoable**, so a move before Rushdown stops being undoable once the Rushdown charge is made,
  as with a plain charge.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 5 (Anga Pummeler and Tremor; the owner may overturn).
Tremor: "Deal 2 damage to each other unit nearby this unit. It pushes those units 2 inches." Code:
`APSkills.DEFINITIONS.Tremor`, `APSkills.tremor_victims` and `_skill_resolvers.tremor` (`lua/effects/skills.lua`),
`Spells._damage_in_caster_order`'s `opts` (`lua/effects/spells.lua`); guarded by `spec/s202_tremor_spec.lua` and
`spec/s202_tremor_bot_spec.lua`.
- **The victims are every other unit nearby** (within 1 inch with line of effect), allies included, read when the
  skill is used. Usable with no victims (the AP is spent).
- **One chat line per Tremor** (playtest fix, 2026-12-09): `[Tremor] <unit> deals N damage to each other unit
  nearby and pushes the survivors 2": <victims>.` (the inch mark, as the engine's other chat lines write inches), or
  "no other unit is nearby -- nothing is damaged or pushed" (the AP is spent). The damage itself stays a game-log
  line, as every non-attack damage. The order prompt is mandatory: it shows no Cancel, and the rows a player picks
  from (the console's and the agent's) do not list the generic "cancel" on any mandatory unit pick that has a pick
  to give (`Bot.without_compelled_cancel`). The bot's own answer list keeps it last (review fix, 2026-12-09): after
  a refused pick it is the bot's way out (the engine re-asks up to its cap, then gives up through the prompt's
  cancel), where an empty list would leave the bot stuck.
- **Tremor N deals N damage.** The damage is dealt by the Pummeler: Relentless applies, and it is credited with a
  kill.
- **All the damage first, in the owner's order** (the Cataclysmic Blast pick, asked while two or more remain),
  **then the pushes, the farthest victim first**, each exactly 2 inches straight away from where the Pummeler stood,
  stopping on contact (`Movement.force_push`). A victim defeated by the damage is not pushed. The pushes happen
  even if the Pummeler itself was defeated during the damage.
- **A reload at the order prompt** loses the rest of the effect (class B), as for Cataclysmic Blast: the damage
  not yet dealt and every push are abandoned, the 1 AP stays spent, and the activation's menu is raised again. The
  reload line reads "Reloaded: <seat>'s Tremor damage order was abandoned." (fix round F6: it said "spell cast").
- **The pushes still happen if the Pummeler is defeated during its own Tremor's damage** (a victim's Death Throes,
  say): they are measured from where it stood (guarded by T3b).
- **Through a granted AP action**: Tremor is a 1 AP ability with no target, so a granted action with 1 AP or more
  offers it and it resolves there exactly as in an activation (T6). **The bot does not use a granted Tremor**: its
  granted-action answers take attack skills only (B2b, code keys `normal` and `hard`).
- **The bot's gate** (fix round F1): Tremor is used only when it hits an enemy, would not defeat the bot's own Seeker,
  and its value is positive, each victim priced in mastery terms (`Bot.hazard_value`: a defeat costs the victim's
  whole kill value, a survivor its chip share) after Resistance (none when the Pummeler is Relentless). With nobody
  defeated it also needs more enemy health than own: a tie is not worth the AP.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 6 (Hunter's Scenthound and Spotter; the owner may overturn).
Spotter: "Allies ignore other units when moving or tracing LoS to perform charges and ranged attacks against enemies
within 6" of this unit." Code: `Movement.spotter_covers`, `Movement.los_opts_for`, `has_clear_charge_path`'s
`ignore_units` and `validate_charge_destination` (`lua/movement.lua`), `Combat.validate_attack_geometry`; guarded
by `spec/s203_spotter_spec.lua` and `spec/s203_spotter_bot_spec.lua`.
- **Allies include the Scenthound itself.** The target must be an enemy of the attacker.
- **"Within 6 inches" is a measurement, so it needs line of effect**: rim distance from a living Spotter of the
  attacker's side to the target, and line of effect between them (July rulebook p11: "Whenever a spell, action,
  ability, or effect requires a measurement, it also requires LoE"; `Movement.is_within`, as Disruptor and Catalyst
  read it). Tall terrain between the Scenthound and the target switches it off. A Spotter at 0 health or being
  defeated does not help. Read when the charge or the shot is validated. Corrected in review (2026-12-08): the first
  wording was "plain rim distance, no line of effect", on the premise that the units Spotter ignores would cut line
  of effect; in this engine units and husks never cut line of effect (only tall terrain does), so the premise was
  false and the ability follows the rulebook's measurement rule like every other.
- **Units only.** Ranged line of sight, the charge declaration's line of sight and the charge path ignore units;
  husks, terrain (tall and short) and the table edge still block, and Obscuring still applies.
- **The landing must be free**: a charge ending on another model or a husk is refused (the target is judged by
  the charge's own contact rules).
- **Charges and ranged attacks only**: a plain move, a melee attack and any other line-of-sight read are unchanged.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 7 (Ka'Raa, Eyes of Avakra: Syphon and Discharge Spell; Harvest
in the engine; the owner may overturn). Syphon 2: "Whenever you play a spell during this unit's activation, you may
discard a card. If you do, reduce the cost of that spell by 2." Discharge Spell 2 (1 AP): "You may discard a spell.
If you do, this unit performs an attack that deals 2 extra damage." Harvest N (a keyword on a spell card; Warana
prints Harvest 2): "Whenever you play a spell, you may discard this card. If you do, reduce the cost of that spell
by N." Code: `Spells.offer_cost_reducers` (the old `Spells.offer_catalyst`, kept as its alias),
`Spells.discard_reduction`, `Spells.catalyst_min_cost` / `Spells.cast_cost_affordable` (the card's name added),
`Spells.harvest_level`, and since the fix round `Spells.hand_reserved`, `Spells.hand_slot_need`,
`Spells.discards_offered_to` and `Spells.commit_at_payment` (`lua/effects/spells.lua`);
`APSkills.DEFINITIONS["Discharge Spell"]`, `APSkills.hand_spells` and `_skill_resolvers.discharge_spell`
(`lua/effects/skills.lua`); the prompt `optional_discard`. Guarded by `spec/s204_syphon_spec.lua`,
`spec/s204_optional_discard_spec.lua`, `spec/s204_discharge_spec.lua`, `spec/s204_karaa_bot_spec.lua` and
`spec/s204_reducer_fix_spec.lua`.
- **Syphon covers every spell its owner plays while Ka'Raa is the active unit** (alive, not being defeated): a
  channel or a swift, through any door that charges through the cast-cost seam, a swift cast in a reaction window
  during Ka'Raa's activation included (the offer is raised inside the window). The opponent's spells never get it.
  Legacy plays get it exactly where Catalyst is offered: Liastrum Transmuter's cast and Runefold Acquisition's cast
  (both doors call the same offer). Once per spell; no limit per activation. The reduction is the level, floored
  at 0.
- **Any card in hand may be discarded except the spell being played** (owner ruling 2026-11-16). One copy of the
  cast card is set aside while it is paid for; another copy of the same card may be discarded. A Runefold cast
  comes from the discard pile, so nothing is set aside. The discard is a discard: `on_card_discarded` fires
  (Cursed Resolve gains its echo), and the chat and the log name the card.
- **A card the spell itself needs from the hand cannot also be the Syphon or Harvest discard** (builder's ruling,
  fix round): Chaotic Bargain's odd-roll discard, the unit Dimension Breach and Answer the Call play, Decree of
  Valcaris's replacement unit, Deadly Bargain's Spirit. Every door passes the cast's own hand answers as a reserved
  multiset (`Spells.hand_reserved`), so only the other cards are offered; with two copies of a card and one
  reserved, the other copy may be discarded. Before the answers are known (an affordability reading), each hand slot
  the seat cannot skip keeps one more card out, the least useful first (a card without Harvest before a Harvest card);
  Deadly Bargain's Spirit slot may be skipped and reserves nothing until answered. The unit pickers of Dimension
  Breach and Answer the Call count Syphon and Harvest with that unit reserved.
- **Harvest**: each copy of a Harvest card in hand other than the one being played is its own offer; Harvest works
  on any spell its owner plays, at any time; it combines with Syphon. A Harvest card Syphon took is no longer
  offered for Harvest.
- **Price order**: base (or X), then Disruptor, then Arcane, Spell Focus and the other reductions, then the
  optional reducers in the order Catalyst (each bearer), Syphon, Harvest (each copy), each floored at 0. A price
  already 0 raises no offer, and a free cast raises none.
- **Accept, then commit**: an accepted Catalyst is exhausted and an accepted discard is made only when the cast
  pays, before it resolves. At the channel and swift doors that is when `Spells.pay_cast_cost` reports the payment;
  Liastrum Transmuter and Runefold Acquisition charge their own price and then play the spell as a free nested cast,
  so they arm their commit (`Spells.commit_at_payment`) and it runs when that nested cast is paid (fix round). A
  refused or cancelled cast commits nothing; a promised card that is gone by the commit is said in chat and the log.
  Affordability counts every reducer the seat would be offered; its readers are `Spells.can_play_spell` (through
  `Spells.cast_cost_affordable`: the menu, a card drop, the bot's and the agent's legal casts), the reactive offer
  scan, Liastrum Transmuter's list, Runefold's list and gate, Liastrum Decimation's X range, the unit pickers of
  Dimension Breach, Answer the Call and Back for More, the bot's pay route (`Bot._cast_route`) and
  `Bot.discharge_fodder`, and the agent view's price line. Declining when no other route could pay is "Cancel cast":
  the cast is refused and nothing is spent or discarded. A reload at the offer loses the cast (class B).
- **Discharge Spell is not usable without a spell (channel or swift) in hand, nor without an enemy it could
  attack** (plan ruling 15). The walk asks the enemy, then the spell; backing out spends nothing. The attack is
  melee when the target is in melee reach, else ranged (as Fervor); the 2 extra damage is the level, on every
  result (hit, graze, critical hit, critical graze; S166 E1). Like Fervor's, the skill attack does not use up the
  unit's attack action. Discharge Spell discards; it does not play the spell, so Syphon is not offered and no
  spell-played effect fires. It cannot be used inside a granted action (a multi-step picker, as Fervor). If the
  attack cannot be made after the discard (the die prompt cannot be shown), the AP is refunded and the spell returns
  from the discard pile to the hand (fix round), as Fervor refunds its echo.
- **A bot seat** is offered Syphon and Harvest as it is offered Catalyst: a driven bot seat for its own channel cast
  outside a reaction window; an undriven bot seat never. Its price counts a discard only where it would be asked
  (fix round): `Spells.discards_offered_to` is the one predicate for the offer and the affordability readers
  (`Spells.bot_may_ask` for an ordinary cast; Liastrum Transmuter and Runefold pass `bot_ask = false`, as they never
  ask a bot), so a swift is never listed on a discard the bot will not be offered. Human and remote-agent seats are
  unchanged. The bot discards when the discount is needed (a No would cancel, the echo cannot cover the price, or
  paying would break its deploy reserve), or when the offered card is worth nothing to it; it picks the card it
  values least. It uses Discharge Spell only to discard a spell it cannot use now: dead to it, or more than its echo
  even at the lowest price the seam would offer it (Ka'Raa's own Syphon counts, fix round).

Builder's rulings of 2026-12-08, Nar'Tak deck stage 8 (Helena, Bane of the Striga: Demand Spell and Heavy; the
owner may overturn). Demand Spell 2 (1 AP): "This unit performs a melee attack. Before resolving damage, the
defender's owner may discard a spell. If they don't, this attack deals 2 extra damage." Heavy: "Whenever a forced
movement would affect this unit, it may ignore that effect. (Pushing, pulling, placing, and swapping are forced
movement effects.)" Code: `APSkills.DEFINITIONS["Demand Spell"]`, `APSkills.demand_spell_ask`,
`_skill_resolvers.demand_spell` and `_run_skill_attack`'s `before_damage` (`lua/effects/skills.lua`);
`Movement.heavy_ignores`, `Movement.heavy_note`, `Movement.heavy_blocks_swap` and the `opts.by` of
`Movement.force_push` / `force_pull` / `teleport_unit` (`lua/movement.lua`). Guarded by
`spec/s205_demand_spell_spec.lua`, `spec/s205_heavy_spec.lua` and `spec/s205_helena_bot_spec.lua`.
- **Demand Spell is a skill attack, melee only** ("performs a melee attack"): a target Helena could melee now, never
  a shot (`APSkills.skill_attack_type` kind `"melee"`). Like Feign Opening and Discharge Spell it does not use up the
  unit's attack action. Since S258 it opens the declaration window, as every skill attack does.
- **The defender's owner answers after the roll is final and before any damage step** ("Before resolving damage"):
  after the after-the-roll swifts (Brutal Outburst), before Knockback's push and before the damage pipeline's
  prevention prompts (Distract, Protection, Andravon's Protection), which then see the total. Every result deals
  damage (the engine has no miss: a critical graze is 1), so every Demand Spell attack asks.
- **Asked even with no spell in hand** (hidden information): the prompt reads the same either way, only the decline
  is then possible, and the other seat sees the generic waiting line. Only spells (channel or swift) are offered;
  the discard is public (`on_card_discarded`, chat and log name it); a decline names no card.
- **The extra damage is part of the attack's one damage packet** ("this attack deals 2 extra damage"): Resistance
  and the other reductions apply once to the total; it lands on every result class and survives a Distract
  conversion (S166 E1).
- **Seats**: an undriven bot seat is not asked (it would stall) and does not discard; a driven bot seat and a remote
  seat are asked. A prompt that cannot be shown reads as no discard (the 2 land; chat says why). A reload at the
  prompt loses the attack as at every prompt between a roll and its damage (Flow class B): no damage, no discard,
  the AP stays spent, and one line names it.
- **The bot defending** discards its least valuable spell when the 2 matter more than the card: they would defeat
  the unit the attack alone would not, or the spell is dead to it or unaffordable; otherwise it declines. **The bot
  attacking** counts the 2 against an empty hand and 1 (half, rounded down) against any other.
- **Heavy is not a choice** (plan ruling 11): a forced move caused by an ENEMY's effect is always ignored; one caused
  by the unit's own side is always made (its own Repelled push, its own Teleport or Relocate, its side's Tremor,
  Heartstab Blast, Telekinesis or Amblis Transposition). "That effect" is read as the movement only: the damage and
  the rest of the effect still apply (the Knockback hit, Tremor's and Heartstab Blast's damage, a spent spell).
- **Whose effect it is is passed, never guessed**: every forced-move call names its controller (`opts.by`: the
  attacker's or bearer's owner, the caster's seat), so a reaction or a retaliation is judged by who made it, not by
  whose turn it is.
- **An ignored move moves nothing and fires nothing**: no `on_move_resolved`, so a follow-up keyed to the move
  (Trapjaw Chain's "pulled by it") does not fire; Knockback, Pull and Thunderous Devastation raise no distance prompt
  at all. Chat and the log say "<unit> is Heavy and ignores the push / pull / place / swap".
- **A swap with a Heavy unit an enemy's effect would move does not happen at all** (both stay): a swap is one forced
  move of two units, and half a swap is not a swap.
- **An enemy Heavy unit is not a legal target for an effect whose only result is moving it** (fix round): Telekinesis
  and both slots of Amblis Transposition do not offer it, and the caster's seat is told why ("Heavy: ignores forced
  movement"); the caster pays for nothing. Swap Spellbound targets only an own Spellbound ally, so an enemy unit is
  never its target. An effect that also does something else (Knockback, Tremor, Heartstab Blast, Thunderous
  Devastation: damage) keeps the Heavy unit a legal target. The resolvers' own Heavy gates stay as the backstop.
- **The agent connector never answers a Demand Spell prompt by itself** (fix round): not 'end all' / 'end all!', not a
  standing order ('decline optional_discard always' or any other), not the one-answer routine; the decision body marks
  it (`demand`) and the connector keys it "demand_spell", apart from the cast-cost `optional_discard` (Syphon,
  Harvest), which keeps its behaviour. The agent's stakes read the damage if declined, so a decline that only the
  extra damage makes lethal is flagged.
- **Known limitation (hidden information)**: an undriven bot defender declines at once, and a driven bot or a remote
  agent with an empty hand has only the decline to send, so how fast the answer comes can hint that the hand holds no
  spell. The prompt itself reads the same either way.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 9 (Striga Hunter: Spellbreaker; the owner may overturn).
Spellbreaker 1: "Whenever an opponent plays a spell during the activation of an enemy nearby or within RNG, you may
exhaust this unit. If you do, it performs an attack with +1 POW against that enemy. On a hit, cancel that spell."
Code: `Spells.SPELL_PLAYED_REACTIONS` and `Spells.spell_played_reactions` (`lua/effects/spells.lua`), called by the
three cast doors (`_cast_after_payment`; `_proactive_swift_after_payment` and `_play_reactive_swift` in
`lua/effects/spells_swift.lua`); `Templates.spellbreaker_offer`, `spellbreaker_hunters`, `spellbreaker_attack_type`
(`lua/effects/templates.lua`). Guarded by `spec/s206_spell_reactions_seam_spec.lua`, `spec/s206_spellbreaker_spec.lua`
and `spec/s206_striga_hunter_bot_spec.lua`.
- **"That enemy" is the active unit** (the activation the text names), an enemy of the Hunter, nearby (1") or within
  its effective RNG (Overwatch's band, `_overwatch_in_band`, line of effect included). No trigger outside an
  activation, none for the Hunter's own side's spells, and none during its own side's activation (the active unit is
  then an ally, not "an enemy").
- **Only with a legal attack now** (deck plan ruling 7): melee if it validates, else ranged (Overwatch's order;
  Spotter applies through `Combat.validate_ranged_attack`). No legal attack: no offer, and the Hunter is not
  exhausted. The answer is checked again when it is given; a Hunter that can no longer attack is not spent.
- **The offer** is the generic `ability_choice` (`source = "Spellbreaker"`) at the Hunter's owner: one option per
  eligible Hunter ("Exhaust <unit>: attack <enemy>", at most three, the HUD's slots) and a Decline. The owner orders
  them by picking (plan ruling 8). A Hunter that tried and did not hit leaves the others to try; a decline or a cancel
  ends the offers for that spell.
- **The attack** is a free attack with +N POW (N = the level; a temporary `pow_mod`, Overwatch's shape), so Deadly
  Shot within half RNG stacks. It is undeclared (no attack_declared window: the target is fixed by the card). A
  ranged shot by an engaged Hunter gives its engaged enemies a free hit first (`Actions.ranged_free_hits_then`, as
  Overwatch). **A hit or a critical hit cancels; a graze or a critical graze does not** ("On a hit").
- **Cancel** is the engine's existing counter cancel (plan ruling 6): the spell does not resolve, its echo stays spent,
  the card goes to its owner's discard, reducers' costs stay paid, and what already fired on the spell being played
  (`on_spell_played`: Disruptor's surcharge, Syphon's discard) stays done. No card is marked "cannot be cancelled"
  (grep found no such flag), so every spell can be cancelled.
- **Timing**: after the spell is played and paid, before the `spell_play` counter window and before resolution; a
  cancel skips the counter window. (Since the owner's ruling of 2026-12-21 both also come before the slots a cast
  holds for after payment -- Dilemma of Fate's choice, a look, a roll -- so a cancel asks nobody.) If the shot defeats the active unit the activation ends with it (the existing
  teardown) and the spell is cancelled only on a hit; a spell whose own target was defeated by the shot meets the
  existing fizzle rules.
- **The seam's doors**: the channel door, the proactive swift door and the reactive swift door (so a counter swift is
  itself answerable). Runefold and Liastrum Transmuter casts go through `Spells.play_spell`, so through the seam; a
  cancelled Runefold spell is not banished (the counter precedent).
- **Spell Recall is a door** (builder's ruling, S206 fix round, decided by the session owner; the owner may overturn
  it). Spell Recall: "Play a basic or elite spell from any discard pile without spending echo. After resolving its
  effects, banish that spell." Spellbreaker: "Whenever an opponent plays a spell ...". A recalled spell is PLAYED, so
  it triggers Spellbreaker. The seam is asked once the 2 AP are spent, the card has left the discard, `on_spell_played`
  has fired and the recall's frame and reload record are open, and before the spell resolves (`ctx.door =
  "recall"`, cost 0). The trigger still needs the ACTIVE unit to be an enemy of the Hunter in band; Spell Recall is
  an AP skill of the active unit's side, so a recall during the caster's own activation qualifies. On a cancel the
  spell does not resolve, the AP stays spent, `on_spell_resolved` reports `cancelled = true`, and the card is **not
  banished**: it rests in the discard pile it was recalled from (the physical card never left it), and Molech's
  Augury does not fire. That follows the owner's S28 Stage E ruling on Runefold Acquisition's identical words
  ("After resolving its effects, banish that spell": a countered spell resolves none of its effects, so it is not
  banished). The engine's precedent that Spell Recall opens no counter-swift window is unchanged: that window is a
  separate matter. **Mystic Reverberation copies stay excluded**: a copy resolves (`Spells.replay_effect`), it is not
  played, so no offer (re-checked, `spec/s206_spellbreaker_spec.lua` SB10d).
- **Reload at the offer** (Flow class B): the spell-play window's precedent. The cast in flight is lost (card in the
  discard, echo spent, it does not resolve; a recalled spell is banished by its own reload record, S73 F3), the
  Hunters still offered are not exhausted, and one line names the spell. On an offer raised again after a first
  Hunter's graze, the line names that Hunter: it stays exhausted and its damage stands. Settling it as declined and
  continuing the cast was not possible: the cast's continuation is a closure a reload cannot rebuild.
- **Seats**: a driven bot, a remote seat and a human are asked. **An undriven bot seat is not asked**: the automatic
  decline (S206 fix round; the engine contract's undriven-seat rule, `docs/architecture/engine_contracts.md`, and
  Demand Spell's shape), so no Hunter is spent and the cast goes on. (The first build cited Overwatch, whose prompt is
  raised for every seat; Overwatch is the older exception, not the rule, and an undriven offer stalled every enemy
  cast.) **The bot as the Hunter's owner** takes the shot when it is a likely
  kill with the +N POW (`Bot.MAY_KILL_P`), when the Hunter's own activation would do nothing (`M5.idle`), or when its
  chance to hit times the spell's echo cost reaches `Bot.SPELLBREAKER_DENY_ECHO` (3); the best chance to hit first;
  otherwise it declines. Not modelled: the engaged Hunter's free hits first, and what the spell itself would do.
  **The bot as the caster** does not discount a cast for Spellbreaker (it models no Overwatch or counter risk on a
  cast either).
- **The agent** sees the offer's facts (the spell, the echo paid, each Hunter's odds, what a hit cancels), a warning
  on every cast option at the action menu and in a swift window of its own activation while an enemy Hunter can
  answer (the connector stops a cast step on it, as on an Overwatch landing), and chat lines for the outcome. The
  connector keys the offer "spellbreaker"; as Overwatch (declining is free), 'end all' stops at it and 'end all' sent
  at it declines.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 10 (Guise of the Videre: Stone's Dominance and Bloodboil; the
owner may overturn). Guise of the Videre is Nar'Tak Bluebane's legendary legacy (20 echo). "Stone's Dominance: Once
per activation, whenever an attack of an ally you own deals 5+ damage, gain 1 echo. Once per activation, whenever an
attack of an ally you own deals 8+ damage, you may draw a card." "Bloodboil: Once per enemy activation, whenever an
opponent plays a spell, you may discard a card. If you do, an ally you own performs a melee attack against the active
enemy." Code: `Legacies._register_stones_dominance`, `Legacies.stones_dominance_check`, `Legacies.bloodboil_offer`,
`Legacies.bloodboil_open`, `Legacies.bloodboil_allies` (`lua/effects/legacies.lua`); `Combat.note_attack_dealt` and
`Combat.attack_dealt` (`lua/combat.lua`); the seam's `cancels` flag (`lua/effects/spells.lua`). Guarded by
`spec/s207_stones_dominance_spec.lua`, `spec/s207_bloodboil_spec.lua` and `spec/s207_guise_bot_spec.lua`.
- **Stone's Dominance counts any attack made by a unit the legacy's owner owns** (an Entrapped enemy it controls is
  not one), in any activation, its own side's or the enemy's (a retaliation, an Overwatch or Spellbreaker shot, a
  Bloodboil attack count). Each half has its own latch, once per activation, kept on the activation record (it
  survives a save and load). An attack made outside any activation (an end-of-activation granted move's free hit or
  Overwatch shot) uses a latch on the seat, cleared when the next activation starts. In a mirror match each seat has
  its own latches. **The latch is the one of the activation the attack was made in** (review fix F1): the activation is
  stamped on the attack's result when its damage is first booked (`Combat.note_attack_dealt`), so a retaliation that
  kills the attacker (Counterattack, Riposte) or the active unit before the check runs does not open the idle latch
  for a second echo in the same activation. **A Last Wail action shares these latches with the activation it happens in**
  (owner, 2026-12-21: "the Last Wail action is an action, not an activation"; it shares Protection's uses too, while
  `skill_usage` stays the Spirit's own unless it dies in its own activation; see the owner rulings at the top, spec
  `spec/s272_engine_wail_protection_spec.lua`). The chat line names
  the attacker's card even when the attacker is gone (stamped with the seat).
- **The damage counted is what the attack dealt to its target**: after reductions and preventions, with an absorbed
  share (Protection, Martyr's Vexillum, a Rush of Salvation absorber) and overkill included: Trial of Stone's FAQ
  reading, the same figure as the engine's damage tally. **Damage taken by a Protection or Rush absorber counts as
  dealt by the attack (what the absorber suffers, after its own Resistance); prevented damage does not** (a graze
  Phasing prevents, a lethal blow Price of Devotion prevents: 0). **Overkill counts** (Trial of Stone's tally reads
  the same way). The attack's riders count (Rend's and Devastate's extra damage, booked to the attack, also when a
  Rush absorber takes it); each Trial of Stone swing counts for its own side (the defender's swing back for the
  defender's owner). Separate effects do not: a splash, Death Throes, Trapjaw, and Cleave's second attack
  (an attack of its own). For an attack aimed at several units, the highest single amount counts.
- **Thresholds**: 5 or more gains 1 echo (automatic); 8 or more offers the draw. One attack can trigger both halves.
  The draw is a "may": the generic `ability_choice` (`source = "Stone's Dominance"`, Draw or Decline), as Hammerhaft's
  Heritage asks for its draw. **A declined draw does not use the half up** (the next 8+ attack of the activation is
  offered again), as Dreadful Command gives its use back on a decline. With an empty deck there is no offer (a line
  says so) and the half is not used up. An undriven bot seat is not asked (no draw); the echo still comes. An offer
  displaced into the queue stays good after its activation ends (review fix F4): it is withdrawn only once that
  activation's draw was taken, or the deck is empty.
- **Order**: the check runs at priority 4 on `on_attack_outcome`, after the attack's own priority-3 triggers, so Rend's
  extra damage is counted. On a plain outcome fire (a retaliation, Trial of Stone) it runs inline.
- **Bloodboil's trigger** is the spell-played seam and its doors (the channel door, both swift doors, Spell Recall),
  as Spellbreaker's. Only during an enemy activation (the active unit is the caster's and an enemy of the legacy's
  owner), and only for the opponent's spell. Once per enemy activation, used up only by an actual discard; a decline
  keeps it.
- **The offer** is the generic `optional_discard` (`source = "Bloodboil"`, marked `bloodboil`) to the legacy's owner,
  listing the whole hand. No offer with an empty hand, or when no ally the owner owns can make a legal melee attack on
  the active enemy now. **A unit the seat only controls (Entrap the Mind) is not "an ally you own"**. An exhausted ally
  may attack (the attack is granted, not an activation). No move is granted. The discarded card is named in chat (a
  discard is public). The allies are checked again when the answer comes, BEFORE the discard (review fix F5): with
  none left, nothing is discarded, the use is not spent and a line says so. Once the card is discarded, the attack is
  made or a line says why not (the ally can no longer attack; the enemy activation ended while the pick waited).
- **The attack**: one ally makes it (no pick prompt for one; with several, the owner picks through `ability_choice`,
  at most four listed, the first by default). It is a free melee attack (`Actions._resolve_free_attack`,
  `undeclared`, no attack_declared window), with no POW bonus. It does not cancel the spell and does not exhaust the
  ally. The HUD names the roll a "Bloodboil attack".
- **With Spellbreaker**: Spellbreaker is asked first, then Bloodboil. A cancelled spell still offers Bloodboil (the
  spell was played). So the seam changed: an entry flagged `cancels` (Spellbreaker) is skipped once the spell is
  cancelled, the others are still asked (with `ctx.cancelled = true`), and the result stays cancelled (`by` names the
  first canceller). If Spellbreaker's shot defeats the active enemy, there is no Bloodboil offer.
- **If Bloodboil's attack defeats the active unit**, its activation ends with it and the spell still resolves under
  the existing fizzle rules (as after Spellbreaker's shot).
- **Reload**: at the offer, the cast in flight is lost (Flow class B, Spellbreaker's precedent) and the notice says no
  card was discarded and no attack was made; at the ally pick, it says a card was discarded but no attack was made
  (the use stays spent). A recalled spell's notice says the card is banished; a cancelled spell's says it was already
  cancelled. At the attack's own die roll (review fix F7), the notice says the card was discarded but the ally does
  not attack, and the spell is lost as above; at a Spellbreaker shot's die roll, it says the Hunter stays exhausted and
  does not attack (and names the Hunters that already attacked), and the cast is lost.
- **The bot** discards its least valuable card (`discard_order`) when the best ally's attack is a likely kill
  (`Bot.MAY_KILL_P`), when that card is dead or unaffordable and the attack does any damage, or when the expected
  damage reaches `Bot.BLOODBOIL_DAMAGE` (4) and the card's echo cost; it picks the ally with the best kill chance,
  then the most expected damage. It always takes Stone's Dominance's draw.
- **The agent** sees the offer's facts (the spell, the active enemy, the allies, what a decline keeps), a warning on
  the caster's cast rows and own swift window while the enemy's Bloodboil can answer (never naming the enemy's hand),
  and the legacy's two skills in its legacy rows. The connector keys the offer "bloodboil": 'end all!' declines it
  (declining is free), 'end all' sent at it declines it, and a standing 'decline optional_discard' (meant for cast
  costs) never answers it; 'decline bloodboil always' does.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 11 (Warana, Ritual of the Bloodfruit, Break the Striga; the
owner may overturn). Warana: "During this activation, an ally's next attack deals 2 extra damage. Harvest 2: Whenever
you play a spell, you may discard this card. If you do, reduce the cost of that spell by 2." Break the Striga: "During
this activation, an ally's next attack deals X extra damage, where X is the number of spells in the discard pile of the
defender's owner." Ritual of the Bloodfruit: "Until the end of this activation, an ally gets +1 POW, +2 SPD, and +3
ACC." Code: `lua/effects/nartak_spells.lua`. Guarded by `spec/s208_nartak_buff_spells_spec.lua`,
`spec/s208_warana_harvest_spec.lua` and `spec/s208_nartak_spells_bot_spec.lua`.
- **Warana and Break the Striga read as Rites of Might**, whose text is the same ("During this activation, an ally's
  next attack deals X extra damage"): the ally is chosen when the spell is cast (any ally, the "allies" filter), and the
  bonus is a one-shot on the attack's `bonus_damage` read. It applies to every result (hit, graze, critical hit,
  critical graze: "extra damage" is bonus damage, game_rules 6.3), is used up by that one attack, and expires unused at
  the end of the activation. A preview does not use it. A retaliation by that ally is an attack, so it is "its next
  attack" if it comes first. Different spells stack on one attack; two casts of the same spell on one ally apply once
  (contributions by name, the Forced March ruling), and both are used.
- **Break the Striga's X is read when the attack is made**, from the attack's defender: the channel and swift cards
  in the discard pile of the defender's owner (its true owner under Entrap the Mind). The caster's own pile does not
  count; banished cards are not in a discard pile. X may be 0 (the bonus is still used up). An attack on several units
  reads the defender of the first `bonus_damage` read, as Rites of Might.
- **Warana's Harvest 2** is the definition's `harvest = 2` (stage 7's seam): one offer per other copy in hand, never
  the copy being played, after Syphon. The taxonomy keeps Harvest marked unsupported, as stage 7 left it: no card's
  skill list names it (it is a spell keyword), and `SKILL_DB["Harvest"]` stays nil.
- **Ritual of the Bloodfruit** targets one ally the caster owns (the Seeker included; not an Entrapped enemy). It is a
  swift with no reaction window: cast from the hand or the menu on its owner's activation, or at a quiet-point window
  during either activation (on its own unit, then the buffs end with that activation). "Until the end of this
  activation" is the current activation. Three named stat records (`damage_and_buff`, POW is `pow_mod`), cleaned at
  the activation's end, dropped by a reload if the ally is gone, and rebuilt by a reload otherwise. +2 SPD in the middle
  of a move follows Forced March and Raptor's Lift: the move check reads the buffed SPD.
- **Ritual's "an ally" uses the `allies` filter**, the same as Warana, Break the Striga and Rites of Might (fix
  round, F6; the builder first used `owned_allies`). The difference (`Phases._get_valid_spell_targets`): `allies` is
  every unit the caster's seat controls, `owned_allies` drops a unit the seat controls but does not own (an enemy
  taken through Entrap the Mind, `_entrapped_true_owner`). The card prints "an ally", not "an ally you own", and the
  July 2026 FAQ (Entrap the Mind) calls a controlled enemy "just an ally", so a controlled unit is a legal target.
  Raptor's Lift prints "an ally" too and still uses `owned_allies`; that older card is left as it is and noted for
  the owner.
- **Same-name bonuses apply once** (fix round, F4): a second Warana / Break the Striga on a unit whose latch is
  unspent, or a second Ritual on a unit holding its buffs, adds nothing. The cast stays legal; the resolver says so in
  chat ("... already has Warana's bonus: a second cast adds nothing"), the agent view's cast step carries it as a
  note (`AB.held_notes`), and the bot never plans it (`NartakSpells.bonus_held`, read by the three cast plans).

Builder's rulings of 2026-12-08, Nar'Tak deck stage 12 (Speak no Evil; the owner may overturn). "Choose an enemy that
is being activated. During this activation, that enemy cannot use action abilities and spells cannot be played." Code:
the resolver in `lua/effects/nartak_spells.lua`; the ban's readers `Spells.spell_ban` and
`Spells.action_abilities_banned` (`lua/effects/spells.lua`). Guarded by `spec/s208_speak_no_evil_spec.lua` and
`spec/s208_nartak_spells_bot_spec.lua`.
- **Timing**: only as an enemy's activation starts, the window Curse of Lethargy uses (`enemy_activation_start`).
- **The ban** is a record on the activation (`speak_no_evil = { unit_id, by }`). It starts when the spell resolves, so
  a counter against Speak no Evil itself (Runefold Ward) is legal, and the reaction step (Spellbreaker, Bloodboil)
  applies to it. It ends with the activation on every path (End Activation, the unit's defeat, an early teardown) and
  survives a reload.
- **"Cannot use action abilities"**: the chosen enemy uses no AP-cost ability: an APSkills skill, a charge skill
  (Rushdown), or a granted AP skill use (Discharge Spell is one of these, so it is blocked for that enemy only). Move,
  attack, charge and shift are actions, not abilities, and stay legal.
- **"Spells cannot be played"**: by either player, through every door: channel, swift, a reaction swift (the window
  closes without a prompt), Spell Recall, Runefold, Liastrum Transmuter, Echo of Sarstan, a hand drop (refused with
  "Speak no Evil: spells cannot be played this activation"). A Mystic Reverberation copy is not played and still
  resolves.
- **Spell Immunity**: if the chosen enemy ignores the spell, the whole spell is ignored (no ban at all).
- **A sub-activation** (Last Wail, Entrap the Mind) happens during the banned activation: no spell may be played in
  it. The ability ban stays with the chosen unit, so another unit's sub-activation may use its abilities.
  A skill that PLAYS a spell (Spell Recall, `plays_spell`) is not offered to any unit under the ban
  (`APSkills.can_use_skill`, fix round F2); Discharge Spell discards a spell and plays none, so another unit keeps it.
- **The bot** casts it (code keys `normal` and `hard`) when the activating enemy has an AP skill to deny, or its owner holds at least
  `Bot.SPEAK_MIN_HAND` (2) cards and `Bot.SPEAK_MIN_ECHO` (2) echo. The hand's count is public; its cards are never
  read.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 13 (For Hate's Sake; the owner may overturn). "An ally performs an
attack. If an opponent played a channel this activation, this spell gains Quicken and an ally may perform an attack or
charge against the active enemy instead. (This spell may be played at any time you could play a swift.)" Code: the
definition and resolver in `lua/effects/nartak_spells.lua`; the Quicken condition `opponent_channel_played` in
`Spells.quicken_holds` and its record `Spells.mark_channel_played` (`lua/effects/spells.lua`); the attack-or-charge
grant's gates in `Phases._run_granted_ap_action` / `Phases._granted_charge_shift_offer` (`lua/phases.lua`) and
`Actions.execute_granted_ap_action` (`lua/actions.lua`). Guarded by `spec/s209_for_hates_sake_spec.lua` and
`spec/s209_last_spells_bot_spec.lua`.
- **The base mode** is Valorous Command's granted attack: free (no AP), no exhaustion, an exhausted ally may attack, a
  Decline is offered. The ally listed is one that can attack an enemy now.
- **The Quicken condition**: an opponent of the caster played a channel during the current activation. Recorded per
  seat on the activation (`channels_played_by`), so it ends with the activation and survives a reload. A channel counts
  once played: a cancelled one counts, and so does one played through Spell Recall or a free cast (every channel takes
  the channel door). A swift does not count; a Mystic Reverberation copy is not played, so it does not count either.
  A channel played by EITHER seat counts for that seat, the non-active one too (review fix F3): when Blue plays a
  quickened channel (Consume Carcass, Ravenous Swarm, For Hate's Sake) in Red's activation, Red's own For Hate's Sake
  is then quickened, so Red may play it in that activation as an extra channel (not blocked by, and not counting
  toward, the one-channel limit). Red's own unit is the active one, so only the base mode exists: an ally attacks.
  The proactive swift door marks a channel too, although no channel reaches it today (review fix F1).
- **Quickened**, the card is offered where Consume Carcass and Ravenous Swarm are (the non-active seat's quiet point)
  and does not count against the channel limit. With an active ENEMY, the grant is ONE action out of both modes: an
  attack on any enemy (the base mode), or an attack or a charge against the active enemy. No move, no skill, no shift;
  a charge on another enemy is refused. No new decision type: the granted AP prompt (`action_granted_ap_choose`)
  carries `attack_or_charge`, `charge_target_id` and `source`. Choosing the base mode or the second mode first and then
  acting gives the same set of choices as this one prompt. With no active enemy (the caster's own activation) only the
  base mode exists.
- **Reactions**: For Hate's Sake is itself a spell played, so Spellbreaker and Bloodboil may answer it (both only in an
  enemy's activation of their owner, so only a cast in the caster's own activation can be Spellbroken). The granted
  attack counts for Stone's Dominance. Speak no Evil's ban blocks it.
- **A granted attack or charge that defeats the active enemy** ends that activation, and the seat is handed off (the
  grant drain's hand-off).
- **The bot**: the base mode is valued as Valorous Command (an ally that can attack). Quickened (code keys `normal` and
  `hard`, key `plan_gaps`), it is cast at the quiet point of an enemy activation when an own ally can attack or charge the active
  enemy with expected damage above 0 (`M7.hates_sake_plan`); the granted prompt's answers are the attack or the charge
  (the charge at code key `normal` too), never a move. Easy never casts at the quiet point.

Builder's rulings of 2026-12-08, Nar'Tak deck stage 14 (Triumph Over Weakness; the owner may overturn). "Defeat an ally
you own. You may deploy another unit that costs up to its cost plus 3 in its place without spending echo. The deployed
unit equips any attachments the defeated unit had." Code: the definition and resolver in
`lua/effects/nartak_spells.lua`; the deploy in place `ConvokeFallen.deploy_in_place` (`lua/effects/convoke.lua`,
shared with Convoke Fallen); the successor seed `opts.successor` of `Combat.process_defeat` (`lua/combat.lua`).
Guarded by `spec/s209_triumph_spec.lua` and `spec/s209_last_spells_bot_spec.lua`.
- **The ally** is one the caster OWNS (an enemy controlled through Entrap the Mind is not), never a unit already being
  defeated. The caster's Seeker may be chosen (owner's ruling, Mad Jonru stages 11-12 fix round, restoring the plan's
  ruling 19). Stage 14 had excluded it, but that limit rested on a wrong premise: that defeating your own Seeker ends
  the game. It does not. A defeated Seeker returns to its Seeker zone, the opponent gains its cost in mastery, and the
  game goes on. The replacement takes its place and its kit as for any ally.
- **The defeat is a real defeat**: `Combat.process_defeat`'s async arm, so on_unit_defeated triggers fire and the
  opponent gains mastery equal to the ally's cost. If the spell is cancelled (Spellbreaker), nothing is defeated.
- **The replacement** is a UNIT card from the caster's HAND (never a Seeker, never a spell) with printed cost at most
  the ally's printed cost + 3; another copy of the same name is allowed. The slot is optional (Cancel = none) and is
  checked again at resolution: a card no longer in hand or over the cap is not deployed (the defeat still happens).
- **Where**: on the defeated unit's centre, else the nearest legal point within 1" (Convoke Fallen's rule); with no
  room it is not deployed and the card stays in hand. It arrives as `Spells._deploy_unit` deploys a unit: refreshed
  (the text does not say exhausted). Deploy limits: the engine has no uniqueness or army-size check on a spell deploy
  (`Spells._deploy_unit` checks neither), so none is applied.
- **The kit**: every attachment moves to the new unit, a relic included (a relic that moved was never dropped, so no
  husk and no relic-loss penalty). One the new unit cannot carry goes where a defeat sends it.
- **A Mashr defeated by Triumph with a replacement**: its own Convoke Fallen is not offered (the place is taken). With
  no replacement chosen, Convoke Fallen is offered as for any defeat. Review fix F4 (builder's ruling): the
  replacement takes the place only when it can. If Triumph's deploy will fail (its card is no longer in the hand, or
  there is no room within 1"), the defeated unit's own Convoke Fallen is offered as on any defeat, and its unit
  deploys only if Triumph's did not. This is judged when the defeat's triggers are offered and again when Convoke's
  offer is raised (`can_take_place` on Triumph's successor, read by `ConvokeFallen._seeded_taker`). With no room,
  neither deploys and both say so. As built, a deploy that fails after that (a trigger resolved later changed the
  hand or the board, or the deploy itself failed) is not followed by a Convoke offer: the offer cannot be raised
  inside the defeat's mastery-to-removal steps without breaking the reload settle.
- **The active unit**: its activation ends and is handed off; the new unit does not inherit it.
- **A reload during the defeat** (a defeat trigger's prompt was up, such as Death's Whisper's): the reload finishes
  the defeat without the replacement (review fix F6). The unit is defeated, the replacement is not deployed and stays
  in the hand, and the spell does not finish (the card is in the discard, its echo stays spent). The reload says so:
  "Reloaded: Red's Triumph Over Weakness was caught mid-defeat by the reload: ...".
- **Hidden information** (review fix F8, as built; flagged for the owner): the replacement is named when the spell is
  cast, as Decree of Valcaris names its card, so a Triumph that is then cancelled (Spellbreaker) has shown that hand
  card to the opponent. This follows Decree; the owner may prefer the replacement chosen at resolution instead.
- **Discards** (review fix F0, seen live): Triumph's own steps discard nothing. The played spell reaching the pile is
  not a discard (S160), and neither is the defeated unit's card or the deployed hand card. A seat with Effigy of Chaos
  (In'Gor's deck) gains 2 echo through Cursed Resolve when the defeat triggers Chaotic Impulse and the revealed card
  is not a spell ("Otherwise, discard it" is an effect's discard): 10 echo, Triumph paid, ends at 9. Correct play.
- **The bot** (code keys `normal` and `hard`, key `plan_gaps`; never Easy) casts it only for a DAMAGED (health at most a third of its
  max) or CHEAP (cost at most 2) ally, never its own Seeker (an explicit fence, `PP.is_seeker_unit`, since the engine
  allows it; the agent view says what a Seeker costs: the mastery the opponent gains), never a borrowed unit, never
  when the mastery paid would reach the
  winning total, and only with a hand unit that fits and costs strictly more (the costliest such; `PP.triumph_plan`).
  Review fix F5: never a relic carrier unless the replacement can equip the relic (a Clumsy unit cannot); a
  replacement that keeps the whole kit is preferred to a costlier one that drops an item, and so is an ally whose kit
  its replacement keeps; never the bot's own active unit while it has AP left, and a non-active ally is preferred.
- **The agent view** notes, for the seat's own cast step only: per ally, the cost cap and the legal replacements in
  hand, and that the defeat is certain and pays the opponent mastery (`AB.last_spells_notes`). The opponent never sees
  the candidates.

Builder's rulings of 2026-12-08, Mad Jonru deck stages 0-2 (Arcane Precision; Liastrum Mindcage, Tormented Head;
Corpseleech, Abyssal Hybrid, Preserved Atrocity; the owner may overturn). The plan's rulings 1, 9-13
(`docs/dev/jonru_deck_plan.md`) are built as written. Code: `lua/effects/stat_mods.lua` (Arcane Precision,
Invigorated), `lua/effects/templates.lua` (Aura of Fear, Unnerve, Mind Drain, `Templates.mill`), `lua/bridge.lua`
(`Bridge.deploys_exhausted`, Drained). Guarded by `spec/s75_p1_spec.lua`, `spec/s211_jonru_items_spec.lua` and
`spec/s212_jonru_simple_units_spec.lua`.
- **Arcane Precision is +X Accuracy** (plan ruling 1, card face and Herald Helper). RNG is untouched, so Thaumite
  Mercenary (RNG 0) stays melee only and a printed-null RNG bearer of the Magnifier gains the ACC too.
- **Unnerve answers every attack resolution that scores a graze against the bearer**: an enemy's own attack, a
  retaliation, and the card attacks that fire `on_attack_outcome` (Trial of Stone, Rebounding Throw, Divine
  Retribution, Tempest Scepter). "Whenever a graze is scored against this unit" names no kind of attack. A graze
  Clean Strike made of a critical graze is a graze; a hit Distract turned into a critical graze is not.
- **Unnerve fires when the graze defeats the bearer** (session owner's ruling, 2026-12-08). The card says "Whenever a
  graze is scored against this unit" with no "after the damage resolves" clause; Riposte has that clause, and its FAQ
  "No" rests on it. Every attack path fires `on_attack_outcome` after the damage and the defeat, and the defeat's
  removal deregisters the bearer's handlers, so Unnerve also listens on `on_unit_defeated` (fired while the bearer is
  still in play) and reads the attack from the lethal damage context (`source_context.attack`, or `dealt_for` on
  Trial of Stone's swings). The attacker's controller discards once per graze (a mark on the attack's result); a
  lethal hit discards nothing; nothing lingers once the bearer has left play.
- **A card with no `CARD_DB` row** (an unsupported card in an imported deck, which the deck scan names at the start,
  S197) is not a spell for Mind Drain or Arcane Precision: it is discarded like any card but costs no echo and adds
  no Accuracy. This is the engine's convention for an unknown card in a type test (`CARD_DB[name]` nil fails it, as
  in `Legacies.arks_vision_is_spell`); no behaviour changed.
- **"The attacker's owner"** (Unnerve) and **"its owner"** (Mind Drain) are the unit's controller when the effect
  happens (`unit.owner`), as Arcane Precision's "your" (S75 F2).
- **A deck shorter than N discards what it has** (Unnerve and Mind Drain, through `Templates.mill`); an empty deck
  discards nothing and is not a loss: a discard is not a draw (Salvage's SV-a).
- **Mind Drain's "spell"** is a channel or swift card (Arcane Precision's reading). The echo loss is per trigger and
  floored at 0, so two Corpseleeches engaged with the activating enemy discard four cards and may cost 4 echo.
- **Drained applies to every deploy**, the deploy phase's included: an Atrocity deployed in the deploy phase is
  exhausted, does not activate that round, and its model wears the exhausted mark.
- **Invigorated under Spirit Master** reads the Spirit that attacks, as Berserk does (FAQ p32, Berserk; the
  complement of the same condition, `StatMods.half_hp_state`).
- **A second Single Minded** (Liastrum Mindcage on a unit that prints it) is the same ability: one instance.
- **The bot**: Liastrum Mindcage is an "attack" item (Single Minded's free action), Tormented Head a "guard" item (a
  bearer in the enemies' reach), Invigorated tags its unit "brawler" (the Hybrid's stats give it no job), Mind
  Drain "tarpit" (as Dire), Drained "none". These are judgment calls, not rules.

Builder's rulings of 2026-12-08, Mad Jonru deck stages 3-5 (the banish seam and Echoing, Jonru's Collector;
Transmuter, Experiment 2, Alekia; Reclaim Spell and Death's Whisper, Epitaph Librarian; the owner may overturn). The
plan's rulings 7, 8, 14 and 17 are built as written. Code: `Spells.note_banished`, `Spells.channel_limit_reached`,
`Spells.transmuter_extra_holds`, `Spells.cast_from_discard`, `Spells.reclaim_spell_offer` (`lua/effects/spells.lua`),
`Templates.echoing_*`, `Templates.transmuter_offer` and the `reclaim_spell` handler (`lua/effects/templates.lua`),
`Legacies.register_deaths_whisper_net` (`lua/effects/legacies.lua`). Guarded by `spec/s213_jonru_banish_seam_spec.lua`,
`spec/s214_jonru_alekia_spec.lua` and `spec/s215_jonru_librarian_spec.lua`.
- **Echoing pays the card's owner** (the seat that owns the banished or defeated card), not the seat that banished
  it. A reload's settle of a lost banish pays too (corrected in the fix round: it was "never pays, the live terminal
  may already have paid", which is wrong: a terminal that ran closed its record, so a settle only completes a banish
  nothing reported and nothing paid). Today only spell cards are ever settled, so it pays nothing in practice.
- **Echoing's banish half reads the printed skills** (`CARD_DB`), so a Collector banished from a pile (where it is no
  unit) pays as one on the table does. Defeat plus banish in one event pays once (ruling 14).
- **A declined Transmuter draw does not use up "once per activation"**: a later kill in the same activation offers
  it again. Only a draw spends it.
- **Transmuter's extra channel is for an activation of a unit the seat controls** (ruling 8). A kill in an enemy's
  activation (a retaliation) still offers the draw, without the extra channel, and the prompt says so.
- **The extra channel is spent only by a channel that needs it**: the first channel of the activation does not spend
  it, nor Dual Spell's second channel from the hand; the next channel over the limit does.
- **Reclaim Spell lists each spell its seat could play right now** (paid at the current price, the one-channel limit
  ignored, a spell ban respected). A spell its seat cannot pay for, a unique or legendary spell, a reaction-only
  swift and a spell the engine has not implemented are not listed; with nothing to list there is no prompt.
- **A Reclaim Spell cast that is refused or whose target pick is cancelled** spends nothing and leaves the card in its
  owner's discard. A countered one stays in the discard with its echo spent (ruling 17). A resolved one is banished
  into its owner's banish pile and reported to the banish seam (Echoing, Salvage read it).
- **Reclaim Spell does not count toward the one-channel limit, and the activation's channel count is unchanged after
  it.** A reload inside its cast before payment sends the card home to its owner's discard; after payment the card
  is banished, as a live resolve would.
- **Death's Whisper is live for every unit that prints it** (plan finding 2). It was registered only through a
  legacy's skills, and no legacy prints it, so In'Gor's and the Librarian's did nothing in a real game. It is now
  registered for both seats by the engine (as Necrophage), at module load as well as at setup (the module-load call
  is what a game loaded from a save has; `spec/s215_jonru_librarian_spec.lua` FX8 needs it).
- **Death's Whisper fires once per bearer** (fix round; card text: "Whenever a unit within 6 inches of this unit is
  defeated, look at the top card of your deck. You may place it on the bottom of your deck."). Two of a seat's units
  with the defeated unit in range each look, in unit-id order, as one trigger with several items. It used to fire
  once per seat. "A unit" is any unit, an ally included, and by judgment the bearer's own defeat counts too (it is
  within 6 inches of itself); `spec/s215_jonru_librarian_spec.lua` DW2b and DW2c. (The quote here used to read "an
  enemy unit", which the card does not say; corrected 2026-12-09.)
- **Reversion returns the countered card to its OWNER's hand.** A spell played from another seat's discard pile
  (Spell Plunder, Reclaim Spell / `Spells.cast_from_discard`) is the owner's card: Reversion takes it from the owner's
  discard into the owner's hand. The caster's own copy of the same name does not move, nothing is banished and the
  banish seam reports nothing (`Spells.cast_card_owner`). The doors that play another seat's card are those two; Spell
  Recall, Runefold Acquisition, Echo of Sarstan, Rippling Potential and Chaotic Impulse play the caster's own card.
- **After a Reclaim Spell cast the seat may still cast its own spell this activation.** The cast left the "a spell was
  played" mark set, which only the bot reads (its one-spell budget, Spell Focus, the Runefold pick), so the bot
  stopped casting. The door now puts the mark back as it was (`Spells.cast_from_discard`, and the reload settle).
- **Reclaim Spell lists only spells with a legal target now** (`Spells.spell_target_live`: the first target slot has
  a candidate); with nothing left there is no prompt.
- **Molech's Augury does not fire on a Reclaim Spell from the enemy's discard** (review finding A7, declined). Its
  text is "a spell played from your discard pile"; the enemy's pile is not yours. `on_spell_played_from_discard` fires
  only when the pile is the caster's own (`spec/s215_jonru_librarian_spec.lua` FX7 pins it).
- **Banish piles have one writer**, `State.banish_cards` (`lua/state.lua`): it adds the cards and reports them. The
  game log and the agent view name each banish (the pile is face up), not a reload's settle and not a defeat that
  banishes (its defeat line says so); Echoing's echo has its own game-log line.
- **The bot**: Echoing tags its unit "screen", Transmuter and Reclaim Spell "finisher". The bot always takes the
  Transmuter draw and then offers its extra channel; it takes a Reclaim Spell only for a spell it would cast anyway
  within its echo reserve, the best value tier first, then the costliest. These are judgment calls, not rules.

Builder's rulings of 2026-12-08, Mad Jonru deck stages 6-8 (Mad Jonru and Graft, Chimer Fleshgrafter; Malwat
Cauldron; Chimer Improvement, Body Harvest; the owner may overturn). The plan's rulings 2-6, 15, 16, 18 and 24 are
built as written. Code: `APSkills.graft_*` and `_skill_resolvers["graft"]` (`lua/effects/skills.lua`),
`Combat.stat_lease` (`lua/combat.lua`), `Legacies.feverish_*` / `Legacies.salvage_*` (`lua/effects/legacies.lua`),
`lua/effects/jonru_spells.lua`. Guarded by `spec/s216_jonru_graft_spec.lua`, `spec/s217_jonru_cauldron_spec.lua` and
`spec/s218_jonru_swifts_spec.lua`.
- **Graft's leased stat replaces the ally's printed value** inside `Combat.effective_stat`, before the modifier
  pipeline, so the ally's own modifiers still apply (ruling 4). The plan's "priority 4 of on_compute_stat" would have
  come after the modifiers.
- **The Graft ally must be able to act now**: another unit its seat owns (an Entrapped enemy is not one), not being
  defeated, within 3" with line of effect. An exhausted ally is allowed (ruling 5).
- **A Seeker card is not a "unit card" for Graft or Body Harvest** (`card_type` "unit" only).
- **Graft's banish from the hand is face up** (the banish pile is public).
- **Graft never offers DEF or HP, nor an RNG or SPD of 0** (ruling 2: there is no action "using" them).
- **A Graft "ability"** is a skill with an engine definition costing at most 1 AP that the granted-action loop can
  run; any other named skill is a passive, held for one action of up to 1 AP (ruling 3).
- **Graft does not offer a passive that can never act on the ally's action** (playtest fix, 2026-12-09; census of
  every passive a unit card prints, by its SKILL_DB text; `APSkills.GRAFT_INERT_PASSIVES`). The ally acts inside the
  Graft user's activation, never its own, takes one action of up to 1 AP, and is already on the table, so these are
  not offered: "during this unit's activation" (Essence Binder, Reclaim Spell, Empower Spell, Witchcraft, Syphon,
  Dash, Single Minded); "whenever this unit activates / you activate this unit" (Regeneration, Decaying, Stance,
  Necrophage, Command Beast, Frenzied); another unit's activation start (Bestow Regeneration, Mind Drain, Dire,
  Draining Presence, Noxious Fumes, Unleash); deployment or play only (Drained, Undertaker, Rally). Anything doubtful
  stays offered (Spell Strike, Reload, Clumsy, Man-at-Arms and the rest). The menu, the bot and the agent view all
  read `APSkills.graft_uses`.
- **Graft's banish triggers resolve before the ally's action** (playtest fix, 2026-12-09): the banish is a cost paid
  first, so the "[Graft] ..." line comes first, then Echoing and Salvage the Flesh (with two or more wounded allies
  its pick is answered at once, as one ally heals at once), then the granted action. It used to raise Salvage's pick
  after the action with two candidates (`ev.salvage_then`, `Legacies.salvage_on_banished`). The grant's entry is
  written before the pick is asked (review fix, 2026-12-09): a reload at the pick makes the pick's default heal and
  says the Graft action was lost ("Reloaded: Red's Graft action grant was abandoned."), as a reload with the action
  open does.
- **Feverish Study counts the units after the draws**; the discard is mandatory, and a junk answer discards the last
  card in the hand. A reload that lost the prompt raises it again (the debt is saved with the seat,
  `players[pk].feverish_discard_owed`; corrected in the fix round: it said the reload discards the last card). The
  initiative seat discards first.
- **Salvage the Flesh offers up to 4 allies** (Bloodboil's precedent), the most wounded first, then the Seeker; with
  one candidate it heals without a prompt, and a reload that lost the choice heals the first offered ally, whether
  the choice was on screen or still queued behind another prompt (fix round: a queued one used to be dropped; the
  same holds for Stance's mandatory choice).
- **Body Harvest takes one card per defeat**: the casts of one activation can banish at most as many copies of a
  card as were defeated in it (a per-activation tally, `current_activation.harvested`); another copy in the discard
  pile from an earlier round is not one (fix round). The bot and the agent view read the same test. A cast that
  finds its defeat already used (a second copy cast with nothing left) resolves with nothing to act on: the echo
  stays spent, and the chat and the game log say so (second fix pass).
- **Chimer Improvement on an ally that already holds the ability**: the highest level applies once (the rulebook's
  "same ability twice"; Resistance 1 plus the granted 2 reduces by 2). Its grant ends with the activation it was
  cast in, the opponent's included (it is cast at that activation's quiet point).
- **Body Harvest's "may search" is the second prompt**: declining it is not searching, so the deck is neither
  searched nor shuffled. A taken card is revealed to both seats and the deck is shuffled (ruling 24: "a search always
  shuffles"). The prompt lists card names only, never the deck order.
- **Body Harvest re-checks the search at resolution**: a named card that no longer matches or left the deck is not
  taken; the banish (already paid for) still happens.
- **The bot**: Graft is planned for stat uses only; Feverish Study discards its least valuable card; Salvage takes
  the default. Chimer Improvement: Berserk 2 on its active unit at half HP or lower that can attack now, or Resistance
  2 at the opponent's quiet point on a unit the active enemy could defeat (`Bot.CHIMER_MIN_KILL`). Body Harvest only
  when the deck holds a match, taking the costliest. Easy casts neither. Judgment calls, not rules.

Builder's rulings of 2026-12-08, Mad Jonru deck stages 9-10 (Whispers from the Epitaph; Lobotomy; the owner may
overturn). The brief's rulings are built as given: X counted at resolution without the card itself, and 0 allowed;
the opponent chooses what to reveal; revealed cards are public; the caster may decline; Lobotomy in any player's
activation on any non-Seeker enemy; every named ability lost, grants gained later included (this overrules the
plan's ruling 20, which kept them); unnamed relic effects stay; a lost Max Health can defeat; Spell Immunity may
ignore it; a reload keeps the loss. Code: `lua/effects/jonru_spells.lua`, `EffectRegistry.abilities_lost` /
`lose_abilities` / `restore_abilities` (`lua/effects/registry.lua`), `SpellsSwift._activation_start_window`
(`lua/effects/spells_swift.lua`). Guarded by `spec/s221_jonru_whispers_spec.lua` and
`spec/s222_jonru_lobotomy_spec.lua`.
- **Whispers reveals one card at a time**: the opponent answers one prompt per card (X prompts), each listing what
  is left in their hand. With X at least their hand size the whole hand is revealed with no prompt, and when only one
  card name is left to reveal (copies count once) it is revealed with no prompt too (fix round). Judgment: the
  existing prompts pick one item, and this keeps the opponent's hand off the caster's screen.
- **Whispers' kept card is named only where the other seat cannot read it** (fix round): online, to a human caster
  (a line to that seat's colour). At a hot-seat table, which every game against a bot is, a private line falls back
  to the public chat, so there it names nothing; nor for a bot caster. The caster sees the card arrive in the hand;
  the public line says only "adds one of the N cards looked at". Hidden information.
- **A prompt before a cast is committed never names the card to the other seat** (second fix pass): a swift's own
  prompts (its target picker) come before the cast commits and can be cancelled with nothing public, so the waiting
  seat reads "Waiting for the other player" there, in either seat's pass (`UI_Decision._is_swift_slot_prompt`), as
  it does for the offer. Whispers' three steps come after its cast is public (the card played, the look or the
  reveal said in chat), so they keep their named waiting lines; its mode pick reads "is activating", like any
  channel's. The agent view already made no line for a swift's prompts before its cast (`cast_named`). Hidden
  information.
- **Whispers' discard prompt defaults to "none"**: a timeout or a fault exit discards nothing (the card says "may").
  Card text.
- **Whispers with X = 0, an empty deck or an empty hand does nothing** and says so; the echo stays spent. Card text
  ("X cards" of nothing).
- **Whispers' look fires Ark's Vision** like Hunter's Sense (it is a look at the top of the deck), before the keep.
  Judgment, following the Hunter's Sense precedent.
- **A reload with a Whispers prompt open**: a lost keep is made with the first card looked at, if the deck top still
  holds the window (otherwise nothing moves, never a duplicate); a lost reveal or discard prompt moves nothing.
  Judgment (the stated default the brief allows).
- **Undriven bot seats** (a bot seat while no bot drives it) keep the first card, reveal their hand's first cards and
  discard nothing, with no prompt. Judgment.
- **Lobotomy's two passes**: at `enemy_activation_start` the activating unit's opponent is asked first, then the
  activating unit's owner. A cast in the second pass does not reopen the first (the Landshift / first-activator
  window precedent). Judgment; the card says only "a player".
- **A second Lobotomy on a unit that already lost its abilities does nothing** (the card is spent, the chat says
  so). Card text: there is nothing left to lose.
- **Restoring an item's Max Health raises the unit's health by the same amount** (the normal Max Health sync, the
  same as equipping the item). Rulebook / engine precedent.
- **An aura that grants a named ability (Aura of Swarm) grants nothing to a lobotomized unit**; a plain stat aura
  from another unit still applies (it is that unit's ability, not the target's). FAQ (stat keywords are abilities);
  judgment on the split.
- **Frenzied lost**: when the target is the activating unit, its compulsion to charge is lifted for that activation.
  Card text.
- **A lobotomized Clumsy unit can be equipped** while the loss lasts (Clumsy is an ability). Card text.
- **A lent or granted ability is an ability the unit gains during the loss, so it is lost too** (fix round,
  coordinator's ruling): Arcane Mirroring's lent skill and a Graft ability or passive are refused to a lobotomized
  unit (`EffectRegistry.LOBOTOMY_REASON`, on both granted-skill doors, as Speak no Evil's ban is), and neither card
  offers it as the ally. A stat is no ability: a Graft of ACC, POW, RNG or SPD (a move or an attack) stays usable,
  and the unit's printed stats stay. The FAQ's "stat increases are keywords" covers stat BONUSES (an item's
  "Defense +1"), which are lost; the printed values are not abilities.
- **The loss ends first** (fix round): Lobotomy's restore is an `on_activation_end` handler at priority 1, before
  every other handler of that event. At priority 3 it ran after the owned priority-3 ones (the initiative seat's,
  then the other seat's, then unowned), so Soul Mimicry's restore read the unit still marked, missed its
  Man-at-Arms and discarded an item for good. The other handlers that read abilities (Soul Mimicry's restore; the
  ungrants of Necrophage, Soul Tethering, Chimer Improvement, Raptor's Lift and Graft's passive, which re-sync Max
  Health from the registry) are at priority 3 or 4. Engine rule, not a card ruling.
- **Soul Mimicry on a lobotomized unit**: the copies go on the unit's record but do not apply (the unit has no
  abilities); both effects end with the activation, the loss first, so the copies never apply: Lobotomy's restore
  leaves them unregistered (`EffectRegistry.restore_abilities`' skip) and Soul Mimicry's restore then takes them off
  the record. The chat line says so. Judgment, following the order above.
- **A unit that leaves play during the loss gets nothing back** (fix rounds): a defeat, Gift of Flesh, Decree of
  Valcaris, Deadly Bargain, a return to hand, the Everlasting Heart. Each ends the activation through
  `State.end_activation_if_active`, which marks the unit as leaving (`State.is_leaving_play`) while the
  activation's records are dropped: the mark is cleared, nothing is re-registered (no Max Health change on a
  parked standee) and no "regains its abilities" line is said. A non-active lobotomized unit still gets its
  abilities back when the active unit leaves play.
- **Catch-up grants that do not stack** (Undying Will's Persist, Umberland Lantern's Flying and Phasing) read the
  unit's own record while it is lobotomized (`EffectRegistry.holds_skill`), so a unit that prints the ability gets
  no second copy; a unit without it gets the grant on its record, which applies after the restore. Judgment.
- **The bot**: code keys `normal` and `hard` cast Whispers in reveal mode while the opponent holds a card, else look mode with 2 or
  more deck cards; they keep their best card, reveal their least valuable, discard the opponent's costliest.
  Lobotomy (rewritten in the fix round): the loss ends with the activation it is cast in, so on an ENEMY's
  activation the bot values what that unit would do in it (`Bot.lobotomy_threat`: AP skills 2, offensive passives
  and attack auras by `Bot.LOBOTOMY_OFFENSE`, Regeneration by the HP it would recover, drawbacks -2; its defences
  count nothing) and casts at 4 or more; on its OWN activation it values the defences (`Bot.LOBOTOMY_GUARD`) of the
  enemies its unit can attack now and takes the highest, at 3 or more. A Truestone Exemplar merely activating is not
  worth the card. Holding Speak no Evil too, Speak no Evil comes first when it applies. Never on a unit that may
  ignore the spell (Spell Immunity, a Spelleater Mask: `PP.spell_proof`), in either pass, and Spell Immunity adds
  no defensive worth (second fix pass). Easy keeps its generic answers. Judgment calls, not rules.

Builder's rulings of 2026-12-08, Mad Jonru deck stages 11-12 (Expropriate; Jonru's Mastercraft; the owner may
overturn). The brief's rulings are built as given: only an opponent's spell is answered; a card of the same rank is
banished, then the spell is cancelled and its caster's echo stays spent; the replay is optional, free, made by the
Expropriate seat with its own choices; a channel replay is allowed in the enemy's activation and does not use the
channel limit; a reaction-only spell is cancelled but not replayed; the replay can be answered like any played spell.
Mastercraft: any owned ally may be the first (the Seeker too, fix round); the others are within 3" with line of effect; the defeats are real
(mastery for each, defeat abilities fire); a cancelled Mastercraft defeats nothing; the cap is the sum of the defeated
allies' printed costs; the unit comes from the deck and the deck is always shuffled; the first ally's attachments move
to it where it can carry them; a Drained unit arrives exhausted. Code: `lua/effects/jonru_spells.lua`, the
after-cancel step (`Spells.queue_after_cancel` / `Spells.run_after_cancel` in `lua/effects/spells.lua`, run by the
channel, proactive swift and reactive swift doors, `Spells.cast_from_discard` and Spell Plunder), the new options of
`Spells.cast_from_discard` (`any_rank`, `grant_extra`, `banish_after = false` with a nested record that sends the card
home on a reload). Guarded by `spec/s223_jonru_expropriate_spec.lua` and `spec/s224_jonru_mastercraft_spec.lua`.
- **Expropriate answers an opponent's spell only**, although the card says "a spell". The brief's ruling: it is
  played in the counters' window, whose responder is the caster's opponent.
- **The banished card may be any card of the spell's printed rank** (a unit, an item or a spell). Card text ("a card
  of its rank").
- **No banish, no cancel**: the resolver re-checks the card; if it is gone, the spell is not cancelled and Expropriate
  is spent. Card text ("If you do").
- **The replayed card goes back to its owner's discard pile**, never banished. The card text says nothing; the brief's
  ruling, and the same "not yours to keep" rule as Spell Plunder.
- **Any rank can be replayed**, a unique or legendary spell too ("play that spell"). Card text. The stage 5 door
  (`Spells.cast_from_discard`) is limited to basic and elite for Reclaim Spell; Expropriate passes `any_rank`.
- **A channel replay is RB p14's extra channel** (`_extra_channel_for`): playable in the enemy's activation and not
  counted toward the limit. Rulebook p14, as Chaotic Impulse. A swift replay needs nothing extra.
- **An X spell replayed free**: the Expropriate seat chooses X over the free range (Liastrum Decimation's free X, the
  S199 / S204 precedent). Judgment.
- **Spells with choices at cast** (modes, targets, X, card picks) are chosen afresh by the replaying seat. The brief.
- **A cast played out of another seat's pile** (Spell Plunder, Reclaim Spell) and cancelled by Expropriate: the card
  goes home to its owner first, then the offer plays it from there. A Runefold Acquisition cast leaves its card in its
  caster's own discard pile (Runefold's countered rule), and the replay plays it from there. Judgment.
- **Spell Recall casts and Mystic Reverberation copies cannot be expropriated**: neither opens the counters' window
  (Spell Recall never has; a copy is not played). Engine precedent and card text.
- **Speak no Evil's ban**: no spell can be played, so the counters' window does not open and there is no replay. Card
  text.
- **Disruptor**: a free replay stays free (Disruptor is added before the free price, S199). Engine precedent.
- **Salvage the Flesh and Echoing fire on the banished card** (it goes through the banish seam). Card text.
- **Whispers from the Epitaph replayed**: X is the replaying seat's discard pile when it resolves; the replayed card
  is out of every pile then, so it never counts itself (stage 9 ruling 9a).
- **The offer defaults to "decline"**; an undriven bot seat declines with no prompt. A reload at the offer abandons it
  with a notice (the spell stays cancelled in its owner's discard pile). A reload between the cancel and the offer
  (another prompt raised first, such as Warding Insight's) loses the offer too: the queued step is a closure and cannot
  be restored, but its plain data rides the save (Flow's record, `after_cancel`), so the reload says so ("Reloaded:
  Blue's Expropriate replay of Healing Light was lost: ..."). Fix round F4: the earlier text claimed the same notice
  as the offer, which no code printed. A reload inside the replay sends the card home. Judgment.
- **Expropriate counts as a prevention for Warding Insight** (fix round F1): it cancels a spell, so the legacy is
  offered once when Expropriate cancels (with or without a replay), and never when it banished nothing (no cancel).
- **Your own spell cannot be answered** (fix round F6, a known limit kept as built): the counters' window is opened
  only for the caster's opponent. Expropriating your own spell would only cost 5 echo and a card for a free replay of
  a spell you had already paid for, so nothing is lost by leaving it out.
- **The Seeker may be any of Mastercraft's allies, the first included** (fix round S1, owner's ruling): the card
  excludes nobody. The earlier "the first ally is never the Seeker" followed Triumph's stage 14 limit, which rested on
  a wrong premise (that defeating your own Seeker ends the game). A defeated Seeker returns to its Seeker zone, the
  opponent gains its cost in mastery and the game goes on. As the first ally, its attachments move to the new unit (a
  relic it carries follows the kit rule). The bot never chooses its own Seeker for Mastercraft or Triumph, first or
  other ally: an explicit fence (`PP.is_seeker_unit`), tested with a stubbed cost so that only the fence stops it. The
  agent view note for both cards states the mastery the opponent gains for a Seeker; it counts only a Seeker the
  seat owns by the engine's own rule (`NartakSpells.triumph_ally_refusal`), never an enemy Seeker held through Entrap
  (second fix pass, F-B).
- **The agent seat takes the bot's own Lobotomy, Warana, Break the Striga and Ritual of the Bloodfruit rows** (second
  fix pass, F-C): their plan's `why` is checked by format like the other deck plans (`Bot.deck_plan_why`); until
  then the agent bridge refused those rows ("argument 3 / 2 is not of its shape"). Free text is still refused.
- **The deck pick is the caster's private choice** (fix round F3): until the unit is deployed, chat, the game log and
  the opponent's view say only that the deck is searched ("... defeats X, Y and searches the deck."); a unit that is
  not deployed (no room, over the cap, gone, a reload mid-defeat) is never named. A deployed unit is public. Second
  fix pass (F-A): that claim was untrue for the opponent's view until then. The counters' window carried the cast's
  whole target list, the pick included, as the `trigger_context` of the opponent's own `swift_reaction` (and of its
  reply's prompts and resolution frame), and the agent snapshot ships a seat's own decision whole. Triumph Over
  Weakness's hand card leaked the same way, and so did every spell with a card slot (a deck, hand or peek pick). Now
  every cast door gives the window `Spells.public_targets(targets)`: unit ids, mode words, positions and numbers
  stay; every card name reads `Spells.HIDDEN_CARD` (a discard pick too: no reader of the window reads a card name).
  The spell itself still resolves with its own full list. **Superseded 2026-12-23 (S289):** the window carries no targets at all (December
  2026 FAQ pp27-29); `Spells.public_targets` and `Spells.HIDDEN_CARD` are gone.
- **The 3" is rim to rim with line of effect** (`Movement.is_within`). Rulebook p11 ("Every measurement also requires
  LoE"); the card says only "within 3 inches".
- **"Any number" of other allies is asked in two steps**: "only that ally" or "also other allies", then the multi
  pick (the seat's multi pick needs one click). With no other ally within 3" the question is skipped. Engine shape.
- **Resolution re-checks**: an ally no longer within 3" (or gone) is not defeated; the cap is the printed costs of the
  allies actually defeated, the first included; a pick that no longer fits or left the deck is not deployed. Card
  text ("defeated this way").
- **Order**: the other allies are defeated first (one at a time, in id order), then the first ally, whose defeat
  deploys the new unit in its place (Triumph Over Weakness's successor). Judgment: the new unit needs the total.
- **The unit is a unit card** (not a Seeker card) of printed cost up to the cap, played free and refreshed unless
  Drained. Card text.
- **The search is optional** (no pick = nothing deployed), and the deck is shuffled whatever happens. Card text ("If
  you do"; "Shuffle your deck" stands alone).
- **No room in the first ally's place** (its centre or a point within 1", Convoke Fallen's rule): nothing is deployed
  and the card stays in the deck, which is shuffled. The brief and the Triumph precedent.
- **Spell Immunity is all or nothing** (Triumph's filing): an immune ally that ignores it voids the whole spell.
  Judgment.
- **A reload mid-defeat** (a defeat trigger's prompt open) finishes the defeats with no new unit and says so; the card
  stays in the deck. Judgment, the Triumph precedent.
- **The bot**: code keys `normal` and `hard` answer an enemy spell of printed cost 4 or more (the counters' threshold) with
  Expropriate after any plain counter, banishing a card with Echoing first, then the cheapest; they replay the spell
  when they would cast it themselves. Mastercraft trades a damaged or cheap first ally and at most one such ally
  within 3" (never the Seeker, never the active unit with AP left) for the costliest unit in the deck that fits, costs
  at least 4 and at least the total minus 1, never past the opponent's winning mastery. Easy casts neither. Judgment
  calls, not rules.

Mad Jonru deck stage 13, 2026-12-09 (the deck is selectable). Code: the `SEEKER_LIST` row (`lua/setup.lua`, key
`jonru`, box `ec27f7`, Conclave group after Londriel; the panel is 646 high), the harness deck
(`scripts/bot_match/seeker_decks.lua`), `Game.TERRAIN_STAND_INS = { jonru = "vorendal" }`, the connector's
`session.SEEKERS`, `decks.jonru` and `COMBOS["jonru"]`. Guarded by `spec/s225_jonru_deck_spec.lua`.
- **Terrain stand-in**: the box's Terrain bag holds Vorendal's five Deathshroud Mire tokens (texture URL and scale
  equal, token for token, in the mod JSON), so the harness and the connector's mirror world borrow Vorendal's live
  capture until Jonru's own. Captured live on 2026-12-09 and merged into `terrain_fixture.lua`; the stand-in row is
  gone (`Game.TERRAIN_STAND_INS` is empty).
- **One faction per card** (checked, no change): `CARD_DB` stores one `faction` string; Jonru's deck mixes Conclave
  and Legion rows, and the printed Jonru's Collector shows both marks while its row says Conclave. Only two readers
  exist. The bot's `PP.opp_answers` compares the opponent Seeker's faction with its `PP.PREVENT_CARDS` (Ward of
  Valcaris only, Order of the Shattered Throne), so a Conclave Jonru reads "no prevention", which is right for his
  box. `Spells.passes_faction_filter` serves only Mend the Dead's "Fallen", which matches the subtype (no faction
  string is "Fallen"). No card text reads a unit's faction. Deck sigil legality (where two marks would matter) is not
  built (`docs/TODO.md`).
- **The bot answers each of Whispers' reveal prompts as a new question** (fix, found by the stage 13 matches: a
  Normal Vorendal bot stuck on "every answer it knows was refused"). The reveals come one prompt per card, back to
  back, and a reveal moves no card, so the bot's watchdog read each next prompt as a refusal of its last answer and
  stepped down its list (the wrong card revealed, then stuck). The prompt's cards revealed so far are now part of the
  bot's question key (`_item_key` in `lua/bot.lua`, as Hammerhaft's per-item offers). Guarded by
  `spec/s225_jonru_deck_spec.lua` W1-W2.
- **The harness's use counters** also book `deploy:<card>` and `equip:<item>` (`scripts/bot_match/usage.lua`), so a
  unit or item the bot never plays shows up as missing.

### Owner rulings built 2026-12-12 (spells)

The owner's answers of 2026-12-10 (`docs/TODO.md`). Guarded by `spec/s235_spell_rulings_spec.lua`.
- **Swap Spellbound and Amblis Transposition need no line of effect for their 10 inches.** Both cards say "ignoring
  obstacles", and the card wins over RB p11 (every measurement needs line of effect). The 10 inches are measured
  rim to rim as before, without line of effect: Swap Spellbound's definition carries `range_ignores_loe`
  (`APSkills.is_valid_target`, and the agent view's "NOT OFFERED" line no longer blames line of effect); Amblis
  Transposition's second slot and its resolver use `Movement.is_within_distance`. Room to swap and Heavy are
  unchanged.
- **Spell Immunity is offered in four more cases** (the owner: "Why wouldn't they?"). Fortune's Favor asks an immune
  attacker, as Brewing Fate does; an ignore means the original roll stands. Disembody also asks the ally that was hit
  (after the attacker), even though it is the caster's own unit; an ignore means the hit stays a hit and no move.
  Thunderous Devastation asks an immune defender before the push; an ignore means no push (the upgrade to a
  critical hit is the attacker's and stays). Rites of Might asks an immune defender about its extra damage when the
  attack's damage is about to be dealt (the bonus is read inside the attack roll, where no prompt can be raised);
  an ignore takes the extra damage off. Code: `_ATTACKER_IMMUNE_EFFECTS` / `_DEFENDER_IMMUNE_EFFECTS`
  (`lua/effects/spells_swift.lua`), the two builders in `lua/effects/spells.lua`. Warana and Break the Striga, which
  read as Rites of Might, are not changed by this ruling (not named; ask before extending). **Extended by the owner,
  2026-12-16** (S257): Warana and Break the Striga ask an immune defender too, as Rites of Might does
  (`Spells.ask_bonus_immunity`), and all three questions now come first, before Protection's absorb and Persist read
  the damage (see "Owner rulings of 2026-12-16" below).
- **Barter's found item is public.** "Search your deck for an item and reveal it": when Barter resolves, the item is
  named to the whole table and in the game log ("[Barter] Red reveals X from the deck."). The AI agent's view already
  showed the pick to the other seat (`AB.REVEALED_PICKS`).
- **Liastrum Transmuter's spell does not count as Dual Spell's channel from the hand.** The hand's channel, the
  Transmuter's spell and Dual Spell's second channel are all allowed in one activation, in any order (owner, from the
  Seeker rulings page). Before, the Transmuter's cast left Dual Spell's count at 2, so a hand channel then the
  Transmuter's spell left no second Dual Spell channel. The Transmuter's door now restores
  `channels_played_from_hand` with `channel_played` after its cast (also on a reload inside it).

### Owner rulings built 2026-12-12 (legacies and triggers)

The owner's answers of 2026-12-10 and 2026-12-12 (`docs/TODO.md`). Guarded by `spec/s236_legacy_rulings_spec.lua`.
- **A spell kill is defeated by the seat that cast the spell.** Call the Fallen and Liastrum Transmuter ("whenever
  you defeat an enemy") now fire when your spell's damage defeats an enemy. The engine records the casting seat at
  the lethal spell hit (`Combat._lethal_caster`, from the resolving spell frame or Retribution's `caster`) and
  `Combat.process_defeat` passes it as the defeat's `killer_owner`. No unit becomes the killer (`killer_id` stays
  nil), so nothing else changes: mastery still goes to the defeated unit's opponent, Reaper's Edge does not banish a
  spell kill, and the "whenever this unit defeats an enemy" skills (Reap, Triumphant, Hit and Run, Alekia's
  Transmuter) and Protection's "defeated nearby the attacker" still need an attack or the unit's own ability. A
  spell that kills its caster's own unit is not defeating an enemy. Defeats without damage (a sacrifice) and hazard
  damage during a spell are not spell kills. The agent's journal now also names the mastery on a spell kill.
- **Cursed Resolve pays for a cancelled spell's card** (reverses the cancelled half of delegated ruling 25). "Whenever
  you discard a card" now covers every discard whatever the reason, and a countered spell's card is one: it pays 2
  echo once. A spell that is played and resolves is not a discard (owner, 2026-12-12), and nor is a spell voided by
  Spell Immunity (it was played and resolved with no effect). A cancelled card played from somewhere other than its
  caster's hand (Runefold Acquisition, Reclaim / cast from a discard, Spell Plunder, Expropriate's replay, Spell
  Recall) goes back where it came from and does not pay. Units dying, items falling off or destroyed, and Soul
  Mimicry's shed item are not discards (no card text says "discard"). Every effect's discard already paid once
  (costs such as Syphon, Harvest, Soul Tethering and Andravon's Protection, Jinx, Enforce Balance, Drown in
  Oblivion, Feverish Study, the deck discards of Chaotic Impulse, Molech's Augury and Salvage). Code: the three cast
  doors mark `on_card_discarded` with `cancelled`, read by `Legacies._register_cursed_resolve`.
- **Martyr's Vexillum absorbs as Protection does** (FAQ p34, both points): it absorbs the damage before the target's
  own reductions, up to the bearer's health, and the bearer's own Resistance (Shielded, the Aegis aura) reduces what
  it suffers; the rest goes on to the target with the target's reductions. A bearer with Resistance therefore
  cannot be defeated by an absorb. The prompt carries `reduced_by`; the agent view (`AB.absorb_result`) and the bot
  (`M5.damage_absorb`, for Protection too: it now checks what the protector would suffer and that the rest does
  not kill) use the same numbers, and the bot's Caldera's Fist check counts a Vexillum bearer only within 3 inches.
- **The trigger-order prompts never show the other side's hand-gated trigger.** Soul Tethering, Liastrum
  Transmuter, Call the Fallen and Convoke Fallen are queued only when a hidden card (hand or deck) allows them
  (`Events.HIDDEN_TRIGGERS`). The "which side resolves first" question lists only public triggers (its chat line, the
  HUD and the agent's text), and it is not asked at all unless both sides hold a public trigger, since asking would
  tell that the other side holds one; the order is then the default (the initiative side first). Each side's own
  order prompt still lists its own triggers, and the agent's journal already hid an order with a hidden trigger.
- **The AI agent may read the enemy's standard deck list.** When the game starts, a seat that unpacked a Seeker box
  gets a copy of its deck list (`State.players[pk].standard_list`, `Setup.record_standard_lists`); an imported deck
  (the Deck Importer) gets none. The agent view's `deck enemy` query and its list-based facts read it in the mod; it
  is the list of card names, never what is left in the deck, the hand or the order. A reload during setup loses the
  seat's selection, so such a game records no list.

### Player reports built 2026-12-12 (attachment swap, Martyr's Vexillum Regeneration)

- **The deploy-phase attachment swap moves one attachment at a time.** Three players reported the old swap, which
  exchanged everything both units carried: a player who wanted to move only a relic also lost the item, and no pair
  with Auric (two items and a relic) was offered at all because a whole exchange broke the other unit's limit. Now
  the player picks the unit, then one attachment (asked only when more than one can move), then the ally. The ally
  takes it when it has a free slot. With no free slot it gives one of the same kind back (item for item, relic for
  relic). When both are possible the player chooses. Each attachment still moves once per deploy phase. Two copies
  of one card on one unit are told apart by their bound card; unbound copies still share one ledger entry.
- **Martyr's Vexillum: the bearer regenerates.** The card: "Regeneration skill is active only when other allies are
  within 3 inches of the unit." Owner, 2026-12-12: the Regeneration 2 the relic grants works for the BEARER, and only
  while another ally of its seat is within 3 inches (rim to rim). Before, the engine healed the other allies near
  the bearer and never the bearer, and still listed the bearer's dead Regeneration in the trigger-order prompt
  (player report). Only the relic's own Regeneration is switched off: a bearer's printed Regeneration, another
  item's, or a Bestow Regeneration in range still heals (the highest one, as for any unit). With the relic's
  Regeneration off it is not queued, so no order prompt is raised for it.
- **Cursed Resolve and a played spell** (owner, 2026-12-12): a spell that is played and resolves is not a discard and
  pays nothing. Details under "Owner rulings built 2026-12-12 (legacies and triggers)".

### Owner rulings of 2026-12-16

The owner's answers to the open rule questions (they were in `docs/TODO.md`). Built in S257; guarded by
`spec/s257_rulings_combat_spec.lua` and `spec/s257_rulings_followup_spec.lua`.
- **Every attack opens the "declares an attack" window** (the owner: "any attack is an attack regardless if its
  granted"). Rush of Salvation and Shifting Winds answer an engagement free hit, an Overwatch shot, Cleave's free
  attack, Fang of the Damned's free attack, Spellbreaker's attack and Bloodboil's attack as any attack. Overrules
  delegated ruling 30's "does NOT open" half (`docs/reference/game_rules.md` 6.6). A ranged free attack that provokes
  free hits is declared first, then the free hits (rules 6.3). Spellbreaker: a redirected shot that hits still cancels
  the spell (builder's reading: the card says "On a hit", the attack hit). The engine's `undeclared` option is gone.
  Built in S258 for the attacks built on their own roll (the AP skill attacks, Trial of Stone, Rebounding Throw,
  Divine Retribution's attack, Tempest Scepter's path attacks): each opens the three windows
  (`spec/s258_*_attack_windows_spec.lua`).
- **Fortune's Favor and Brewing Fate are offered to the attacker's seat too** (the cards say "After a player makes an
  attack roll"; before, only the defender's seat was asked). Order: the defender's seat first, then the attacker's
  seat, each once per roll; the attacker's seat is not asked when the defender's cast cancelled the attack, when a
  unit is gone, or when both units have one owner. The attacker's seat sees the die that stands (a Fortune's Favor
  from the defender already applied). A Spell Immune attacker is still asked whether to ignore its own seat's card.
  The built-in bot passes on its own roll (its reaction policy has no arm for this window). Code:
  `SpellsSwift._after_roll_window`.
- **Reaper's Edge against Everlasting Heart**: the initiative seat chooses (see the Heart entries under Rule
  rulings).
- **Entrap the Mind**: no free hits from the real owner's units; the caster gets the mastery; the real owner pays the
  relic penalty (see the Heart entries under Rule rulings).
- **Warana and Break the Striga ask a Spell Immune defender** (see "Owner rulings built 2026-12-12 (spells)").
- **Duplicate's "no copy left" line stays public**, and **Warding Insight's top-or-bottom placement stays public**.
  Confirmed as built; no code change.

#### Built on the owner's behalf while he was away (2026-12-16), for his review

Calls made in S258 and its review where the texts were silent or only implied the answer. Each is code he can
overrule; the open questions are marked.
- **Skill-attack bonus damage follows the damage to a Rush of Salvation absorber; riders naming "the defender" stay
  with the defender.** Rush of Salvation: "... it absorbs the damage that would be dealt to the defender." Smite's
  "deals 5 extra damage" is part of that damage. Overwhelm: "If the defender is of this unit's rank or lower, exhaust
  the defender."; Bombardment: "On a hit, it deals 3 damage to each other unit within 3 inches of the defender." --
  the defender is exhausted / the centre, not the absorber. After a Shifting Winds redirect the new target is the
  defender. Code: `_run_skill_attack` (`lua/effects/skills.lua`); spec: `spec/s258_skill_attack_windows_spec.lua` W2,
  R1-R3.
- **Onslaught and Sweep are separate attacks, each with its own windows; Bombardment's splash is not an attack.**
  Onslaught: "up to three separate melee attacks"; Sweep: "two separate melee attacks". Spec: s258 skill M1, M3.
- **Wild Strike's +2 is read after the hit window.** "On a hit, this attack deals 2 extra damage." A Disembody graze
  ("treat that hit as a graze") gets none. Spec: s258 skill W5 (Wild Strike).
- **Rebounding Throw: the item returns even if the target leaves during a window; a redirect keeps the +2 POW and the
  6 inches are not re-checked.** "After resolving the attack, return the equipped item to its owner's hand."; FAQ p23
  (Shifting Winds: range and LoS not re-checked). Spec: `spec/s258_spell_attack_windows_spec.lua` RT3, RT6, RT7.
- **Trial of Stone: damage absorbed by Rush of Salvation counts as damage dealt** ("The owner of the unit that dealt
  the highest damage draws a card"; extends FAQ p24). Spec: s258 spell TS2.
- **Tempest Scepter: one attack per path unit** ("a free ranged attack against each unit"), each with its windows.
  Its path damage was tagged relic damage here; overruled by the owner on 2026-12-17 (see the rulings of that day
  below). Spec: `spec/s258_legacy_attack_windows_spec.lua` T1-T9.
- **Divine Retribution's attack still fires no on_attack_resolved** (so no Tempest Scepter path attacks, Hit and Run
  or Cleave from it; Hit and Run is offered at the removal instead, S176). Confirmed by the owner, 2026-12-17.
- **The relic penalty for a relic carrier defeated while controlled by Entrap the Mind is charged to the real owner**
  (rules 11: "Owner loses 10 mastery"; FAQ: a controlled unit is "just an ally"), as the Entrap entry above says.
  Confirmed by the owner, 2026-12-17 ("yes, of course"). Code: `combat.lua` (`_entrapped_true_owner or owner`).
- **"As an opponent declares" cards are not offered on a same-owner attack** (Rush of Salvation, Shifting Winds; a
  Tempest Scepter path ally, a redirect onto the attacker's own unit). The roll window (Brewing Fate: "After a player
  makes an attack roll") and the hit window (Disembody: "As a hit is scored against an ally") stay open. The
  controller counts for an Entrap the Mind unit ("it is an ally while using its actions and abilities"), so an
  attack between it and its controller's units opens no declared window. Code: `Actions.open_attack_window`; spec:
  `spec/s258_review_fixes_spec.lua` SO1-SO3.
- **Safety nets, not rules.** (1) The reaction nesting stop: `Actions.ATTACK_WINDOW_MAX_DEPTH = 8` attack windows open
  inside each other; past it the window is not opened and one line is printed per chain ("Reaction chain too deep
  (N): no further reactions are offered for this attack."). (2) The Divine Retribution chain stop:
  `Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 6` answers chained from one attack; past it no further attack is offered,
  one line per chain ("Divine Retribution: the chain of answers is too long (N), so no further attack is offered.").
  Both counters are zeroed by State.init (new game, load), Actions.reset and an activation start; neither is saved.
  Specs: `spec/s258_reaction_depth_spec.lua`, `spec/s258_review_fixes_spec.lua` DR1-DR9. Every way an attack can
  cause another, and what bounds it:

  | Loop | Bound |
  |---|---|
  | Rush of Salvation run -> Overwatch shot on the runner -> Rush ... | Rush cards in hand; Overwatch exhausts; the depth stop |
  | Hit and Run move -> Overwatch | Overwatch exhausts |
  | Cleave (a kill gives a free attack) | one kill per link |
  | Counterattack / Riposte | a retaliation fires on_retaliation_resolved, never answered in turn |
  | Tempest Scepter path attacks | they fire no on_attack_resolved (no new path) |
  | Trial of Stone | two swings, one answer each |
  | Feign Opening | one retaliation, one attack |
  | Fang of the Damned, Spellbreaker, Bloodboil, Arcane Mirroring, Echo of Sarstan, Retribution, Brewing Fate, Fortune's Favor, Shifting Winds, Disembody | one per trigger, or a card each |
  | Divine Retribution <-> Divine Retribution (both seats, Phasing or another full prevention; also through a Counterattack / Riposte retaliation) | only the dice; now the chain stop |

#### Owner rulings of 2026-12-17 (S259)

The owner's answers to the questions left open above. Spec: `spec/s259_rulings_1217_spec.lua`.
- **The real owner's units do not Overwatch, Counterattack or Riposte their own unit while Entrap the Mind controls
  it.** Asked: "May the real owner's units Overwatch or Counterattack their own unit while the enemy controls it?"
  Owner: "No". Riposte is included by the developer as the same kind of answer as Counterattack (both go through
  `Templates.retaliation_reaches`, so the answer to a card attack and Divine Retribution's counter step follow).
  Not covered, left as they were: the controlled unit's own Overwatch against its real owner's units, and the real
  owner's Spellbreaker and Bloodboil against it. Code: `State.is_real_owner_unit_of_controlled` (`lua/state.lua`),
  used by `lua/effects/templates.lua` (Overwatch's three gates, `retaliation_reaches`), `lua/engagement.lua` and the
  agent's Overwatch warning (`AB.overwatch_at`).
- **Rebounding Throw by an engaged thrower gives its engaged enemies their free hits first.** The owner asked
  whether the FAQ settles it; it does. FAQ p11: "Can units make ranged attacks while engaged? A: Yes, provoking
  retaliation."; FAQ REBOUNDING THROW: "If a unit performing an attack as the result of this spell is defeated
  before resolving that attack (such as by suffering retaliation), can I still return the item to my hand? A: No."
  A thrower defeated by a free hit does not throw and the item does not return. Order: the declared window, the
  free hits, then the +2 POW, Penance and the roll (the order of the ranged skill attacks). The agent seat's
  thrower rows say who hits first. The built-in bot never casts the card. Code: `_spell_attack`
  (`lua/effects/spells.lua`), through `Actions.ranged_free_hits_then`.
- **Overwhelm exhausts the defender on every result** (hit, graze, crit hit, crit graze), when the defender is of
  the user's rank or lower. Owner: "if the card doesnt specify then on a hit, graze or even crit graze". Card:
  "This unit performs a ranged attack. If the defender is of this unit's rank or lower, exhaust the defender."
  Before, only a hit exhausted. The built-in bot's scoring of Overwhelm is unchanged. Code: `overwhelm`
  (`lua/effects/skills.lua`).
- **Bombardment's splash does not also hit the Rush of Salvation runner that absorbed the attack.** Asked: "does the
  runner also take the splash?" Owner: "No". Other units within 3 inches of the defender take the 3 as before.
  A runner that absorbed nothing (a Relentless attacker's damage cannot be absorbed; an attack for 0) is a unit
  standing within 3 inches like any other and takes the splash. Code: `bombardment` (`lua/effects/skills.lua`).
- **Tempest Scepter's path attacks deal attack damage.** Owner: "it should work then, its a regular attack". Card:
  "Whenever this unit performs a ranged attack, it resolves a free ranged attack against each unit through which
  line of sight was traced." Each path attack is now answered like any ranged attack: Retribution and Echo of
  Sarstan are offered to the path unit's seat, Caldera's Fist to either side, Divine Retribution when a path attack
  on an enemy is fully prevented (FAQ ANDRAVON: it "allow[s] ranged attacks"; the chain stop bounds it), and Hit
  and Run after a path kill. A path attack still fires no "attack resolved" effects (no new path, no Cleave), and
  a "next attack" bonus is spent by the main shot, never by a path attack. The bearer's own unit on the path is
  treated as an own unit hit by a redirected shot is. The chat and the agent's journal no longer mark the damage
  "(relic)". Code: `Legacies._register_tempest_scepter` (`lua/effects/legacies.lua`); spec: s259 TS0-TS6.
- **Gift of Flesh and a controlled unit: nothing to decide.** The owner left it to the developer. The card says
  "Choose an ally you own", and the FAQ says a controlled enemy is "just an ally", so the controller cannot choose
  it (built in S121); the real owner cannot cast a channel spell during the controller's paused activation. The
  unit stays its real owner's card throughout. No code change.

#### Built with the rulings of 2026-12-17 (S260, S261)

- **Call to Arms reveals first, then asks.** Card: "Reveal one card at a time from the top of your deck until you
  reveal an item. You may play it without spending echo or add it to your hand. Shuffle the rest of the cards
  revealed this way into your deck." Before, the caster chose play or hand and the ally before anything was
  revealed. Now: the reveal (public), then "play <item> or add it to your hand", then "equip <item> to which ally?"
  with only the allies that may carry that item (FAQ: not an engaged unit). No legal bearer: the item goes to the
  hand with no question. A cancel no longer undoes the cast (the questions come after it is paid): a declined
  question ends in the hand. A reload with a question open takes the hand branch and shuffles. If the deck changed
  while a question was open, the reveal runs again. The Normal bot's (code key `hard`) planned bearer is matched by
  `ctx.equip_aid_item` (the one bot.lua change; its play is as before). Spec: `spec/s261_call_to_arms_order_spec.lua`.
- **Tempest Scepter's path units are attacked nearest first**, ties by unit id (it was table order). The order
  matters since a path attack can draw a lethal answer onto the bearer. Spec: s259 TS8, TS8b, TS9.
- **Caldera's Fist's recount knows the attack type on every attack path** (free, granted, Fang, skill, absorbed,
  retaliation, Divine Retribution's): a destroyed Hunter's Bow's Ranged Expert +1 now leaves with it there too
  (FAQ WILL OF THE FORGE). Spec: `spec/s261_caldera_attack_type_spec.lua`.
- **The Knockback prompt after a skill attack shows the damage that lands** (Wild Strike's +2, Smite's +5
  included); the push still comes before the damage. The built-in bot reads the same figure, so it no longer
  pushes a unit the hit will defeat.
- **Trial of Stone, Rebounding Throw and Call to Arms survive an engine error mid-cast**: one "[Engine] <spell>
  failed" line, what the cast holds is released, and the game goes on (`_spell_attack_guard`,
  `lua/effects/spells.lua`). Spec: `spec/s260_trial_of_stone_guard_spec.lua`.

Owner rulings of 2026-12-24 (S292; from the 72 Hard-against-Hard games' pilot reports; spec
`spec/s292_engine_ringfix_spec.lua`). Each was asked with the card and FAQ text in front of the owner:
- **Distract is asked before Knockback's push; the final result counts.** When a Knockback attacker scores a hit on
  a unit a Distract carrier can answer for, Distract is asked first. If it turns the hit into a critical graze there
  is no push ("a graze is not a hit"). Knockback still pushes before the damage (FAQ KNOCKBACK) and the attacker
  loses Swarm's bonus after the push (FAQ KNOCKBACK + SWARM). The prompt shows the damage that would land (Devastate
  and Rend added without spending them, Resistance, Shielded, Aegis and an armed ward taken off), so a scripted bot
  answers as it did when Distract was asked in the damage step. Attackers without Knockback are unchanged.
  `Templates.distract_before_push`, `Templates.distract_figure`. Was: the push happened, then Distract was asked.
- **Thunderous Devastation's push is always the damage the attack actually dealt** ("X is equal to the damage
  dealt by that attack"), Distract or not: a fully prevented hit pushes 0, a reduced hit pushes by what landed; the
  share an absorber took for the defender counts. Was: the scored damage.
- **Divine Retribution is offered after a fully prevented attack made by a spell** (Trial of Stone, Rebounding
  Throw): "any attack is an attack" (owner, 2026-12-16). A spell's own damage does not open it; a partial prevention
  does not.
- **Cleave fires on a kill by any melee attack of the unit, whatever granted it**: a granted attack in another
  unit's activation (Battle Cry, Valorous Command, Adrenaline Rush, Arcane Mirroring, Dreadful Command, Last Wail:
  FAQ IHRENIV + CLEAVE), a melee Overwatch, Spellbreaker, Bloodboil or reactive-charge attack, a Trial of Stone
  swing. Card: "Whenever this unit defeats a nearby enemy with a melee attack". Once per kill. Not on Divine
  Retribution's attack (owner, 2026-12-17). Rebounding Throw's attack is ranged, so never.
  After a Trial of Stone swing, the swinger's Cleave and the attacked unit's Counterattack or Riposte trigger
  together: the initiative player chooses the order (FAQ CLEAVE + PROTECTION + COUNTERATTACK), through the usual
  "which side resolves first" prompt; the card's "Then the defender performs a melee attack" stays after both. A
  nearby Protection absorber that dies to the swing gives Cleave, one that is not nearby gives none (FAQ CLEAVE +
  PROTECTION; `Templates.absorber_fell_nearby`, one rule for both attack paths). A Martyr's Vexillum bearer that dies absorbing
  counts the same way (owner, 2026-12-24).
- **Dreadheart's Presence bars every attack by the chosen unit during that activation.** Card: "During this
  activation that enemy cannot perform attacks"; the FAQ has no entry on what counts. So: no attack or charge, no
  attack skill, no Fang of the Damned, no granted attack, no attack a spell would make it perform (it cannot be
  chosen; a refused cast costs nothing), no retaliation, no free hit, no Divine Retribution attack, no Cleave. The
  ban follows the banned unit's activation, also while another unit's Last Wail action runs inside it. Other units
  are unaffected. A Frenzied unit under it is not forced to charge. Was: only the plain attack was refused, after
  the unit had moved and taken free hits.
- **Call Spellbound's deploy costs the unit's printed echo** ("if it doesn't say for free then you pay"). Deploy is
  offered only when the seat can pay; if the echo is gone at resolution the card's "Otherwise" applies (to hand).
- **A skill with no stated cost costs 1 AP** (Swap Spellbound: the card data's 0 was a scrape error).
- **Kept as they were:** a unit that defeats itself with a spell ends its activation at once (no last swift or
  Quicken window); Speak no Evil does not stop Single Minded's extra attack (an attack action, not an ability);
  Rites of Might's and Break the Striga's X is counted when the spell resolves; a lone unactivated unit must
  activate even with Overwatch (there is no pass).
- **Hold when the deck clock is yours.** A seat whose opponent's deck runs out first, and which is not behind on
  mastery, is told that holding position and denying claims wins at that Refresh (`PLAY_HOLD`, core.py); every
  other seat keeps "never wait the opponent out".

Faults fixed in the same round (not rulings): Price of Devotion is not offered when no other ally is within 6
inches of the dying ally (`offer_check` on the card, read by `SwiftSpells.is_reaction_live`); `done` while placing
deploy models returns the unplaced units and still opens the item step (rules 4.2); a second Martyr's Vexillum
bearer is asked when the first is out of reach; Reforge lists only items an ally can bear; the Runefold cancel line
says the echo was spent. **Scripted bots**, as a result of these rules: a Frenzied unit under Dreadheart's Presence
no longer charges; the banned unit does not retaliate; the `done` fallback while placing reaches the item step;
Call Spellbound's deploy is taken only when affordable; a Cleave prompt follows melee kills by free and granted
attacks; Divine Retribution is offered after a prevented spell-made attack; Price of Devotion and Reforge offer
less.

## Design calls

At the table:
- **An agent game opens with the agent's planning step** (2026-12-23). Owner: "The terrain placement prompt should not
  show up if we're waiting for the agent to write the plan, it should go into agent planning its move immediately.
  It should also say above a general 'Agent is preparing its game plan, please wait' or something like that, during
  entire planning phase." With the connector's game plan on, Start the Game raises one decision of the agent's seat
  (`agent_plan`) before the terrain-order roll; the prompt bar reads "Blue (Agent) is preparing its setup plan, please
  wait" over the narration line (2026-12-24: the step is the setup plan's; the game plan comes at R1 deploy). It ends
  when the setup plan is stored, on `plan skip`, or on Switch to Normal (the 90 s
  popup); a connector without the plan, or an older one, starts the game as before. A reload drops the step (Start
  the Game again raises it only once paired again). `docs/dev/agent_bridge.md` "The planning step".
- **Taking back a granted move takes back only the move**: the unit goes back and the grant is open again; the card
  or ability that granted it stays used (discarded, echo paid). A move that something answered (a free hit, an
  Overwatch, a Hazardous tick, a later action) stays final, as for the basic move; a granted move the engine refused
  (nothing moved) offers no take-back. Owner, 2026-12-03 ("only the move part can be retracted, card usage stays").
- **The move preview has three colours.** Green: within range, the drop is accepted as held. Amber (the same amber
  as "Long detour"): held past the limit, but the drop is accepted and shortened (a basic move inside the clamp
  tolerance, or a capped grant); the hint reads `Beyond range: the move will stop at N"`, and only once that stop
  point was checked (while the route is "Checking route..." or "Long detour", those lines stay). Red: the drop is
  refused (too far, blocked, no AP ...). Owner, 2026-12-03.
- **A drop beyond the clamp tolerance is refused, not shortened**: a basic move held more than 0.5 in
  (`Config.PLACEMENT_AUTOCORRECT_TOLERANCE`) past its speed reads "Too far" in red and the drop is refused, as
  before. Owner, 2026-12-03.
- **Husk-stage keep-out lines mark where the husk's base must stay outside, not its centre**: obstacle regions are
  drawn on their own edges, a placed husk's ring at 10.4" (`Placement.husk_keepout_ring_radius`). The rule and the
  validator are unchanged. Owner, 2026-12-05 ("it should be 1:1 where impassable parts are").
- **A cast's line is said as its effect begins** (playtest fix, 2026-12-09): "Red casts X ..." comes before any line
  the spell's own effect prints ("[Chimer Improvement] ...", "[Body Harvest] ...", Whispers, Speak no Evil,
  Mastercraft). The channel door, the proactive swift door and Spell Recall (review fix, 2026-12-09) print it at
  dispatch, after the counter window and the Spell Immunity gate, with the targets as dispatched
  (`Spells.announce_cast`: a unit that ignored the spell is not named), and mark the resolved event `announced`, so
  the resolved-time printer does not say it twice. A cast that never dispatches (countered, voided) keeps its line
  at resolution, as before; a reactive swift has no cast line, as before.
- **Essence Binder says its echo** (playtest fix, 2026-12-09): "Essence Binder (<bearer>): <unit> was defeated --
  <seat> gains N echo (a -> b)." in chat and a game-log line (`Templates.essence_binder_gain`), as Echoing does. The
  defeat itself has no chat line, as no defeat has (the game log has it).
- **Mind Drain at 0 echo says nothing about echo** (playtest fix, 2026-12-09): no echo is lost, so neither the
  chat nor the log has a "loses 0 echo" line; the mill's own line stays.

The release:
- **The rules engine is ON on a fresh table** (owner, 2026-12-03; it was off by default from 2026-11-08). One
  switch on the menu turns it off, and then the table is the official mod, unchanged. A table saved with the switch
  off loads with it off; a hand-played game in progress (the author's state with its menu closed) never loads with
  the engine on; choosing a non-Clash mode turns it off. `EngineMode.DEFAULT_ENABLED`.
- **The author's Global script ships verbatim**, wrapped in its own environment (`EngineMode.author_env()`); the
  engine never edits it. So the author can diff it and an official update is a file copy. Release design, 2026-11-08.
- **The two mod patches that change manual play** (Max Health, HP clicks) apply only while the engine is on; the
  CardID renumber and name-typo fixes are unconditional (they change nothing a player can do). 2026-11-08.
- **Choosing a non-Clash mode turns the engine off**; Allegiance, Nemesis and Dominion are always played by hand.
- **Switching a running game to manual is one-way, human games only**, refused while a bot seat is on, and not
  offered during setup. Rebuilding engine state from the table is not feasible. Owner, 2026-11-08.
- **Our own Workshop item**, not a change to the official one. Content the engine lacks is listed as not
  implemented and not waited for. Bug reports go to this repo's issues. Owner, 2026-12-03.
- **GPL-3 covers our code only**; the game, card texts, rules text and the original mod's scripts belong to their
  owners and are included with permission (`NOTICE`). Owner, 2026-12-02.

Levels and the connector:
- **Menu levels: Easy = the old Easy; Normal = the bot that used to be called Hard; Hard = the chat agent.** The old
  Normal left the menu ("it was just Hard with fewer options"). Internal keys stay `easy` / `normal` / `hard`, so an
  old Hard save reads "Normal" and an old Normal save loads as the new Normal. Owner, 2026-11-20.
  **Level names** (decisions.md, 2026-11-20):
  - **Easy**: the scripted Lua bot, code key `easy`.
  - **Normal**: the scripted Lua bot with code key `hard` (key `normal` is the old Normal, harness only).
  - **Hard**: the chat agent playing through the connector (Claude today; in-game text says "the agent" where other providers may plug in later); not a Lua bot.
  Bullets on this page that say "Normal and Hard" about what the bot does mean the code keys `normal` and `hard`
  (every level but Easy, `Bot.tuned`); the menu's Normal runs `hard`.
- **The agent plays Blue only.** The connector stays in this repo because the bridge reads the engine's own files
  and both sides must be the same version. Owner, 2026-11-19 / 12-02.
- **No automatic take-over of an agent seat.** After 90 s a popup offers switching Blue to Normal; nothing ever
  answers for the agent by itself. Switching to the bot is final for that game, across reloads. Owner, 2026-11-19.
- **The pairing token is never saved** (saves are plain files and get shared); after a reload the player pairs
  again. **No agent lines in the TTS chat**: the agent's own chat window is the commentary. Owner, 2026-11-19.
- **An agent answer never skips the physical card move**: deploys, bids and equips go through the listed options
  so the table shows what happened. Delegated, 2026-11-20.
- **The agent may take actions the built-in bot would not** (relic actives, Runefold); its options come from the
  engine's legal lists, not the bot's. Owner, 2026-11-30.
- **The agent's text states facts, gains as well as risks; the PLAY line is the one deliberate steer**, towards
  proactive play even at poor odds. Owner, 2026-11-22 ("the bot is supposed to play, even if it's highly likely it
  will lose").
- **`lupa` is required** (replaces "optional", 2026-11-24). Without the mirror the mod built every decision itself
  and froze the game on each AI turn, so the connector does not play without it: the installer stops when lupa
  cannot be installed, no TTS game starts without it, and a pairing the mirror cannot serve (other game code, another
  `MIRROR_PROTOCOL`) is refused with the fix; after repeated mirror build failures the mod pauses the seat
  instead of building the decisions itself. `AGENT_BRIDGE_ALLOW_SLOW=1` is for developers and tests only. Owner,
  2026-12-05.
- **The mirror runs the installed mod's engine code**, on the repository's own host and mock, so a player's clone
  and the Workshop mod need not be the same commit, only the same `MIRROR_PROTOCOL`. Owner, 2026-12-05.
- **The mirror runs its engine code sandboxed** (security review, 2026-12-05): the code may come from a file on disk,
  so the lupa runtime has no Python bridge (no `python.eval`, no builtins, no attribute access, the `python` table
  removed), chunks load as text only, and the globals are cut to what TTS's MoonSharp offers (no `io`, `os` but
  `time` / `clock` / `date`, no `load`, `require`, `package`, `debug`, `getfenv`, `dofile`, `string.dump`; `print`
  is silent). Only the mirror's own host keeps the real functions, in an environment no global reaches. Residual
  risk, accepted: a malicious mod can still compute wrong answers for its own game, and burn CPU or memory within
  bounds: 3 GB per runtime (`max_memory`), 120 s per snapshot load or body build and the query budget per query
  (count hooks). Code that loops inside a coroutine, or in a LuaJIT-compiled trace, escapes the count hook; the mod's
  own stall timers then hand the decision to the built-in bot and, past the fail cap, pause the seat.

Hidden information (anything an AI seat reads):
- **An AI seat sees only what a player in that seat could see.** Every choice type and spell slot is classified
  (`AB.CHOICE_CLASS` / `AB.SLOT_CLASS`); unclassified means hidden. Public only where card text reveals it or the
  result shows on the board. Delegated, 2026-11-21; details in `docs/dev/agent_bridge.md`, "Hidden information".
- **Nothing of a cancelled cast is public**: not that it started, its targets or its refusals. Delegated.
- **A mulligan is not public** (RB 3.6 does not make it so). Delegated.
- **A paid Andravon's Protection is public** (the discarded card and the damage prevented; discard piles are face
  up). **A passed initiative bid is public at once** (no card goes down). Delegated.
- **A standard Seeker deck list is public; an imported deck is not** (only cards seen in play). Delegated.
- **Deck-search lists are shown in name order**, never deck order. Delegated, 2026-11-25.
- **A seat's Legacy, Molech's Augury's revealed card and Chaotic Bargain's roll are public by card text.**

Bots:
- **A bot change ships only if it is at least neutral** in paired games against the unchanged bot. Performance
  work must be exact: same decisions, faster. Owner, 2026-11-14.
- **Easy reads as beginner mistakes, not a crippled army** (no deploy cap). Items are played at every level, Easy
  included. Owner, 2026-11 (M4, M6).
- **The bot accepts a losing-looking trade to start a fight** rather than wait to be engaged; a returning Seeker
  deploys near the fight unless it is ranged; units that can strike activate first. Owner, 2026-11-22.
- **The bot always accepts Persist**, at every level: declining kills its own unit. 2026-11-06.
- **The bot does not use granted charges or shifts** (switch kept, off): measured together over 400 games they
  fired 3 times, so "at least neutral" could not be shown. Players and the agent keep the options. 2026-11-20.
- **The bot never composes engine internals**: every bot action goes through the same door a human's click does.
- **Moves route round Hazardous terrain when a hazard-free route fits**; a "straight line" switch to cross on
  purpose was built and removed. Owner, 2026-11-29 ("in theory no need for the button").
- **A unit that cannot claim is never placed by its husk distance** (playtest fix, 2026-12-09, a legality fix, not
  tuning): the deploy plan scores a flanker (the "claimer" class) by the nearest open husk; for a Clumsy unit
  (Hunter's Scenthound) it scores the distance to the objective, as a front unit (`PP.dp_base_score`).
- **The headless world has no card objects** (playtest fix, 2026-12-09): a discard-to-banish move counts as done
  there (no Necrophage "physical card not found" line and table check), and the play console does not show the two
  relic-card lines no headless display claim can avoid (`World.headless_only`). Live, all three paths find their
  card.

- **The loading overlay** (`lua/loading.lua`) is a dim, not a blur (XmlUI cannot blur): 85% black, full screen,
  `raycastTarget`, the last panel of the engine block so it draws on top. It is up from Confirm Seekers until the
  Start the Game prompt is raised (every deck unpack done; the first input after that, the terrain-order roll, is
  raised in the same call as Start), and on load with the engine on until `UI.loading` is false (after the same
  30-frame settle as the menu repaint) and a game in progress is restored. It is declared active in the onLoad XML,
  because a write before the document is in is lost. It only covers the screen: nothing waits on it. A 40 s
  failsafe hides it with one chat line. Owner's request, 2026-12-05.

Online play (two human seats; how it works: `docs/dev/online_play.md`; found in the owner's two-machine test of
2026-12-05):
- **One seat predicate, `Bridge.seat_ok`.** Every drop, roll, button and prompt door asks it; callers keep their own
  bot arm in front. Hot seat, a nil colour (a script) and an owner with no colour or no seated player fall open: a
  wrong "yes" only shows a prompt to both players, a wrong "no" freezes the game. Two exceptions: the HUD's
  `_prompt_owner_ok` refuses a nil colour while the owner is seated, and an absent seat in a locked game refuses.
- **Online stays online for the game (`State.online_locked`).** Set when a game in progress has had two seated
  humans; cleared by a new game, Play Again and the manual hand-over; saved with State. While set, a changed seat or a
  disconnect does not drop the table to hot seat: nobody is moved into the empty seat, no card is revealed, and a
  prompt owned by the empty seat waits ("Waiting for <Color> to return to their seat") instead of opening to the other
  player. A bot seat lifts the lock, so Red can hand an absent Blue to the bot with the usual toggle. The manual-play
  vote needs only the seated players. Reason: a fall to hot seat showed the remaining player the other hand.
- **Hidden cards are hidden from every colour but the owner's** (`setHiddenFrom`), spectators and Black included.
  They are revealed only when they go public (pile, table, the bid reveal, an accepted spell cast), and stay hidden on
  the way back into a hand. Staged deploy cards and bid cards enter face down. The hide set is not saved; after a
  reload a hidden card may show until it is picked up again.
- **A bid card let go in the hand takes the bid back (2026-12-22, a player's report of card backs in his own hand).**
  The bid area's enter event fires while a card is still held, so a card dragged over it during a bid prompt is
  stored as the bid and a turn face-down is armed for its release. Let go over the hand, it used to be turned
  face-down there and stayed unreadable to its owner. Now that release cancels the confirm prompt as its Return
  button does (slot cleared, face up, the bid prompt shown again), and the armed turn never acts on a card that is
  in a hand. Only the card the confirm prompt is about: another stored bid card is a confirmed bid and is left alone.
- **The waiting panel is an allowlist and says nothing during a reaction window.** Any line about a reaction tells
  the other seat that a reaction exists. One exception: Andravon's Protection is a legacy, face up from the start, so
  its waiting line is sent. Not to be widened to a reaction that can come from a hand.
- **Roll prompts belong to the roller online**, with their badge; the other seat reads "Blue is rolling the d20".
- **Manual play online is a vote of both seated players.** Either may decline; an open vote is kept when the button is
  pressed again. Hot seat is unchanged. Owner, 2026-12-05 (online findings 6.9b).
- **Seat-specific lines go to that seat only (`Bridge.tell`)**, in hot seat to everyone. A line that names a card in
  a hand (an equip refusal, a failed cast, Hunter's Sense) is never public. Debug traces (husk claims, relic return)
  are behind `Config.DEBUG_BEACONS`.
- **Dice are the roller's.** Once a roll is armed, a pickup, a typed number or a re-roll by the other seat is
  refused or cancels the settle; the roller rolls again. Review of 2026-12-05.
- **A game log (`State.game_log`) records every resolved event**: attacks with dice and damage, prevention, spells
  played, reactions, claims, Mastery and Echo, in plain public lines. Kept beside State in `onSave`, not inside it
  (Undo snapshots State), shown in the Grey Notebook tab "Game log", readable with `GameLog.text(n)`. It never names
  a card still hidden: draws, peeks, staged cards and bid cards before the reveal are left out.
- **Path search falls back to sub-cell probing** when the lattice search finds no path (a gap a hair wider than the
  base). It runs only on a refusal, shares the node cap, and never changes a route the lattice finds; the cost is
  extra passes on a move that would be refused anyway. It is sound, not complete: some tight slots stay refused.
- **Fix all online findings before bot setup play.** Owner, 2026-12-05: the two-machine test's findings come first.
  The clip-deeper rule (above, Rule rulings) came from the same test.
- **Setup play (Normal = code key `hard`, per seat `Bot.setup_v2`).** Owner, 2026-12-03/04. `lua/setup_eval.lua`
  measures, on a 1" grid with the move search's own legality, how far each corner's units travel to each husk
  (`husk_race`) and gives each corner a value. The bot picks a target corner, places terrain to help it and hinder
  the opposite corner, places husks that keep both diagonal pairings level with a small lean (at most 3") to the
  target, and bids by expected value for the corner it values most. The corner pick (not the husk spot) counts the
  first-turn tempo of the side that picks (3") and husks just outside the zone edge (claim weight 16 within 10").
  Easy and remote (agent) seats are unchanged; the agent is shown the same facts as text.
- **The setup target is the corner the bot would pick, re-chosen at every placement turn** (2026-12-06). It was
  the best `corner_value` at the first turn, kept for the game; the pick uses other weights (tempo, claim), and in
  the 200-game ship-bar run the bot won the bid 167 times but took its target in 6. Now `Bot.setup_target` is the
  argmax of `Bot.setup_pick_values` on the board as it stands, and a husk spot is scored in that same measure: the
  leans are half the pick edges, plus a penalty (x2) when a side corner comes within 1 of out-picking the target.
  The lean toward the target stays capped at 3", so when the opponent wins the bid and takes the target, the loss
  is small. The terrain value needs no change: with no husks down the pick value is the exit term it already uses.
- **Second judge round on the aimed setup** (2026-12-06, run `shipbar_aim2_200`, 15 of 20 all good). Two faults
  fixed: the corner pick's claim radius is 12" (was 10", still inside the fitted 10-12): a husk 7" out had counted
  about as little as one 15" out, so a corner of 0.2" + 6.9" lost to one of 0.2" + 15.2", and a clear 0.2" + 5.9"
  corner drew only the cheapest bid; and a husk spot no corner can walk to scores far below every other (the balance
  terms alone had ranked it among the best). Judgment calls left as they are: Boosting is not part of the terrain
  value, and a board the bot reads as level still gets the cheapest bid.
- **The aimed setup shipped on the owner's ruling** (2026-12-06): "ship this ... we can always tune it following
  PRs"; a different corner from the terrain's aim is normal, since half the terrain and husks are the opponent's.
  Final round (`shipbar_aim3_200`): 48.5% against old Normal (Wilson 41.7-55.4; the two rounds before, 50.5% and
  54.5%; with 200 more games of the final version, `shipbar_aim3b_200` at 51.0%, pooled 199 of 400 = 49.75%,
  Wilson 44.9-54.6), target corner taken 144 of 200 (before: 17). Blind judges 15 of 20 all good in rounds 2 and 3, against 17
  of 20 for the previous setup judged by the same panel as a control (and 4-7 of 20 for old Normal), so below the 16
  of 20 bar by one game. Tuning goes to follow-up PRs (`TODO.md`).
- **SetupEval probes sub-cells** (2026-12-06), as the path search does: a cell whose centre is illegal tries the
  eight half-inch offsets (skipped when a smaller "core" base does not fit; along the board edge, offsets toward a
  legal cell are skipped). The node's edges are checked by legal waypoints a quarter radius apart, and the straight
  move that closes on a husk (up to 1.5 pitches, unchecked before) is checked the same way past half a pitch. The
  first judge round on these boards failed the corner pick 8 times: with sparser samples and an unchecked closing
  move, bases squeezed through wall gaps the engine refuses (a husk read 7" away against a 22" walk). On all 32 judged boards every husk walk now lies within
  2" shorter to 3" longer than the dossiers' 0.5" grid. Exit room still counts lattice cells only. A cold
  four-corner build costs about 25% more work. Known limit, from before: a lattice step between two legal centres
  is not swept, so a wall bulging less than 0.11" into it is missed.
- **Setup play's ship bar** (owner, 2026-12-04): (a) at least even against old Normal over 200 seat-swapped games;
  (b) an independent blind judge, one seat at a time, rules terrain, husks and corner choice all good in at least 16
  of 20 games, and clearly above old Normal. Rubric: `docs/dev/setup_judge_rubric.md`. Result 2026-12-06 (third
  round): (a) 103 of 200 (51.5%, 95% CI 44.6 to 58.3); (b) new 19 of 20, old 1 of 20. Earlier rounds failed (b) at 7
  of 20; the judges' reasons led to the husk balance, the expected-value bid and the pick tempo. The judges are
  noisy (old Normal scored 12, then 1, then 1 of 20), so (b) is a guide, not a proof.

The loading overlay at the opening menu (owner, 2026-12-07):
- **It ships inside the release save's own XmlUI**, declared active, between the sentinels `lua/main.lua` strips. TTS
  shows a save's stored XmlUI from the first frame and applies a `UI.setXml` document seconds later, so an overlay
  that lives only in the engine's document appears when the wait is over (the blip the owner reported).
- **Its bar runs on a clock** (to 99% over one second, then it waits): nothing measurable happens while TTS applies
  the document. No script runs for the first 1.3 to 1.5 s after the table appears, so the bar stands at 0 that long.
- **A release build does not run the mod-patch check in the game.** One frame after onLoad it read every object's
  data: 4.1 s with the game frozen (timers too). `make_release.py` runs the same check on the save it builds.
  Measured on the release save: table visible to engine menu 6.5 s before, about 2 s after.
- With the engine off the overlay still shows for that first 1.4 s (no script can hide it sooner).

**The DECK IMPORTER button opens the official mod's New Importer tiles.** (Since 2026-12-27 the engine's Clash flow
no longer shows the button: a custom deck is imported on the Decks screen, see below. It stays on the old path.)
Owner, 2026-12-07: "it should work the
same as in official mod". The official deck builder moved to malediction.gg/play-network/decks; its Export Deck
window copies a full "JSON URL" and its cards carry word card types, which is what the New Importer tiles read. The
old tiles (bare hash, op-api.carde.io) are still summoned by `showDeckSpawner` and still import a code from the old
builder while that site answers. A card with a face on `malediction.gg/wp-content` is an importer card
(`Config.IMPORTER_FACE_MARKS`), like one on `cardeio-images`: it resolves by name, never by its CardID. Checked live
on a release build: two public decks from the new site (Auric Evenhand, Thundersteps) imported, 30 cards each, every
name known, seeker and legacy recorded, the game went on to the terrain roll.

**A Deck on a seat's sideboard spot is the sideboard, whatever its name.** The importer names its piles ("Main
Deck", "Side Deck") by a Physics.cast a fixed number of frames after spawning. Measured live on 2026-12-07 with two
player-built decks from the new deck builder: on a first download the casts ran before the cards had merged, both
piles kept an empty name, and the deck scan gave each seat 37 cards (30 + the 7-card sideboard). With the images
cached the names arrived in time. `Setup.populate_decks_from_table` now skips a Deck within `SIDEBOARD_RADIUS` of
`SIDEBOARD_SPOT`, as it already did a single loose card there. Do not make the scan depend on the pile names again.

**A card can have a row before its rules are built: `unsupported = true`** (2026-12-07). The 34 cards of the two
November 2026 Seeker decks are in `data/card_database.json` with their stats, skills and text, marked
`"unsupported": true` (and `"pack": "seeker_decks_2026_11"`); the 25 new skills carry the same mark in
`data/skill_taxonomy.json`, and new levels of older skills wait under `levels_unsupported`. `scripts/gen_card_db.py`
keeps all of it OUT of `CARD_DB` and `SKILL_DB`, so the engine treats these cards as unknown (the deck scan names
them at game start) and every census of the tables stays true: with the rows in `CARD_DB`, three guards failed
at once (rank vocabulary, the equip gate's implemented-or-declared list, the bot's item roles). Building a card's
rules starts with removing its mark, and those guards then say what is owed. The two Seekers are not in
the seeker menu until their decks are built. Their CardIDs are in `lua/card_id_map_overrides.lua` (faces matched to
the deck builder's images, identical pictures); the Mad Jonru ids are the renumbered 92800-92831.

**When the deck builder and the printed card disagree, the printed card wins** (2026-12-08, Nar'Tak stage 15 fix
round). `data/card_database.json` came from the official deck builder, and the builder has been wrong; Herald Helper,
the second source `scripts/crosscheck_cards.py` compares with, has been wrong too. The tiebreaker is the card face
itself (the mod's cached card images). Settled this way:
- **Striga Hunter: Defense 13, Health 12** as printed. The builder (and our data until this fix) had them swapped,
  12 and 13.
- **Disgraced Kinship: graze 1** as printed (ours); Herald Helper's 2 is wrong (the cross-check's allowlist).

**Thrice Murdered: Speed 8**, as its printed card face says (ours was 9, the builder's value). Builder's ruling
(2026-12-08, the owner may overturn): an unrecorded errata could explain the builder's 9, and none is known, so the
printed card stands.

### Charge aid (2026-12-13)

Owner, 2026-12-13: show who a unit can charge and why, without loading the HUD. Two overlays, no new button or panel:
- **Rings while Charge mode is on.** Every enemy within charge range (2x SPD plus melee reach, rim to rim) gets a
  ring just outside its base: green when the charge door would accept a landing on it, red when it would not (no
  line of sight, already engaged, the lane is blocked for every landing ...). Enemies out of range get none.
  Shown only for a human seat's active unit, while its range circle is up; gone when the mode is left, the
  activation ends or the charge is committed. Worked out once per board position, not every frame.
- **The lane while the charger is held in Charge mode.** Two lines a base radius either side of the straight line
  from the unit to the held point, and a ring at the landing. Green exactly when the drop would be accepted, red
  when it would be refused; a blocking unit or husk gets a red ring, terrain only turns the lane red. A red lane
  puts one short reason on the hint line ("Charge lane blocked by Helena, Battle Sister", "No enemy in reach at
  this landing"); a green one adds nothing. The answer comes from the same check the drop runs, so the two cannot
  disagree.
- **Limits.** The lines are seen by every seat (vector lines are table-wide, like the range circle). The granted
  charge (a "Charge (n)" button) has no lane and no rings. A green ring means some landing works, not the one the
  player is about to pick. Colours and thickness: the move preview's green and red, 0.08.
- **The same gate as the drop.** A unit that may not charge at all (Single Minded, an armed Rushdown it cannot use,
  under 2 AP) gets every ring red with that one reason, and a red lane saying it. Frenzied never blocks a charge.
- **Several enemies in reach of one landing.** The drop offers only the enemies whose landing the door accepts:
  several -> the pick, one -> charged at once, none -> refused with the reason. The lane is green when at least
  one remains. (This changed the drop: before, the pick could offer an enemy the charge then refused. The bot's and
  the agent's charges go through the same drop, so an agent seat that would have cancelled the pick now charges when
  exactly one enemy is valid. Accepted.)

The refused-charge chat line now names a blocking unit by its card name instead of its internal id.

**Click to charge** (owner, same day). In Charge mode every ringed enemy gets a "Charge" button (green or red, the
tooltip saying why) in place of the attack Target button; leaving the mode brings the Target buttons back.
- **A green click arms; Confirm charges** (owner, round 4: a charge cannot be undone). The first click spends
  nothing and moves nothing: the green lane and landing ring are held, only that target keeps a button, now
  "Confirm" (green), and the prompt row reads "Charge <name>?" with Confirm and Cancel in place of End Activation
  and Undo. Either Confirm runs the same path; a second confirm does nothing. Cancel, a Charge or Shift toggle, the
  end of the activation, another prompt, picking the charger up, or the board changing so the landing is no longer
  accepted all cancel and bring back the normal buttons and row. A board change seen only at Confirm arms again on
  the new landing, or refuses. The armed state lives in the running script only and is never saved. The other seat
  can neither arm, confirm nor cancel. The charge uses the engine's landing: the straight-in one, else one round
  the target -- the landing the ring was worked out with, checked again at Confirm (and worked out once more if the
  board moved). Round 5 (owner, seen live: a click-charge stopped 1" short of Thundersteps): the click
  prefers base contact -- the straight-in contact point, then a contact point round the target nearest the charger
  -- and stops in melee reach only when no contact landing is accepted. Which enemies are green does not change, and
  the bot, the agent, Frenzied, the reactive and granted charges and the drag keep the old order. A ring or button is green only when that same check accepts its landing, so the two cannot
  disagree. It answers the menu exactly as a drag dropped on that landing, through the same checks. The standee
  glides along the straight line (the bot's glide, 1.5 s), and the green lane and landing ring appear when it starts
  to move, after any free hits from engaged enemies; a free hit that pushes the charger interrupts the charge with
  no lane. The attack follows as it does for a bot's charge. Dragging still works and is how to choose the exact
  landing.
- **A red click** spends nothing and leaves the prompt as it was: a red lane toward the enemy (to the straight-in
  landing, else to where the bases would touch), the blocking unit or husk outlined, and the chat line "Cannot
  charge <name>: <reason>". The red lane lasts 4 s, or until the next click, a pickup, or leaving Charge mode.
- **Plain reasons** (round 4). The ring and button tooltip, the click line and the drag hint say it short: "path
  blocked by Dead-at-Arms", "no line of sight (Astarian Pathways in the way)", "no room to land (Astarian
  Pathways)", "already engaged with it", "not enough AP", "out of charge range", "ranged attacks only". The drop's
  own "Invalid charge: ..." line and the reasons the bot and the agent read are unchanged.
- **Blockers outlined.** A blocking unit or husk gets a red ring; a blocking terrain piece (in the lane, in the line
  of sight, or under the landing) gets its footprint outlined in red, in the drag lane and the refused click's lane.
  Obscuring terrain is named but not outlined (its check does not say which piece).
- **One button size.** A Charge button is scaled to the size a 0.591" base standee gets, whatever the base (a
  Thundersteps base: half). The attack Target buttons still grow with the standee.
- The Charge buttons follow the rings: repainted when the classification changes, gone when Charge mode is left
  (by the Charge or the Shift toggle) and never painted while the menu waits behind another prompt. A Charge button
  is never read as a target by any other picker.
- A bot's or the agent's charge is unchanged: no buttons for a bot seat, and their `target_id` is still not read.


### The bots charge with the charge aid's landings (2026-12-16, S250)

Owner, 2026-12-15: the step after the 2.0 release. Before it the bots used only the straight-in landing and
refused charges a player could make.

- When a bot's straight-in landing is refused, `Bot.charge_landing` takes the landing the player's click-to-charge
  offers (`Movement.charge_aid_landing`): round the target's side, or by a route round a blocker. The menu and
  four plan reads use it (`PP.s186_real_strike`, the S187 opening, `PP.s177_takes_strike`, `PP.joint_feasible`),
  so what the bot plans and what it can do agree. It is scored like any other charge; no weight changed.
- A unit that Frenzied compels reads `Movement.charge_door_landing_any`, the set its menu reads.
  `Bot.SIDE_CHARGES = false` restores the straight-in landing only; specs that replay games written before S250
  use it.
- The answers are kept per charger and target for one board (`Bot._side_memo`) and dropped when the board changes
  or the bot closes its query memo. The field is a cache the connector's mirror never receives (the review found
  it trapped: the mirror refused its builds and fell back to the slow path).
- Cost limits: (1) a geometry-only pre-check (`Movement.charge_ring_open`) skips the search when no candidate
  point can work; a spec over 100+ boards shows it never refuses a pair the search accepts. (2) Reads made for
  units that are not the active one get at most `Bot.SIDE_AID_BUDGET = 6` full searches per board, then the
  straight-in answer; the active unit's own menu is never capped. (3) The connector's own legality read asks
  the menu without the aid.
- Measured in plain Lua, a seed-7 game of the Normal bot against itself (code key `hard` on both seats): searches 178 to 113, landings found 39 to 39, at most 6
  searches in a decision (was 9). On a crowded board (5 against 5 with 4 behind) one decision makes 9 searches
  (was 12), about 0.025 s, which is about 1.2 to 1.4 s at the game's speed; there the budget drops one side
  landing a follower would have had. In 9 headless Normal games 18 of 86 charges used a side landing.
- **A unit on its own claim does not leave it by a side charge.** CI caught it: with side landings a bot (code
  key `hard`, the menu's Normal) on its own husk claim charged off it to deny an enemy claim of equal stake, which S109 (BLOCKER 1) forbids for
  a walk. A side charge that leaves the unit's own claim is now ranked behind every answer that keeps the claim
  and is not a deny answer (under `plan_gaps`, like the S109 rule). The straight-in charge is ranked as before
  S250. s109 BLOCKER 1 and s112 M2 cover it (both red with the rule removed).
- Specs: s250 (32 cases), s250_side_memo_mirror (3). Built, reviewed and fixed by three separate agents.

### Equip aid (2026-12-13)

Owner's request: when a seat picks which unit takes an item, show which units can and why the others cannot.

- **Where.** Every picker where a human clicks a friendly unit to receive, give or claim an attachment: the deploy
  equip picker and Reforge's ally pick (first round), then Barter's and Call to Arms' ally slot, the attachment
  swap's source and partner pickers, and the relic claim's unit pick (second round, below).
- **One classification.** `Phases.equip_targets_verdict` gives every own unit a row, "ok" or "blocked" with a plain
  reason: "engaged with <enemy>", "Clumsy", "already carries <item or relic>". `Phases._get_equip_targets` is built
  on it and returns the same list as before, so the bot and the agent are unchanged. Reforge adds "more than 6"
  from <caster>" and "<item> is above <caster>'s rank" (`Phases.reforge_targets_verdict`).
- **On the table** (human seats only): a green ring and the Target button on each unit that can take it; a red ring
  and a small red hover area on each one that cannot. "Why?" spends nothing and keeps the prompt; only that seat
  reads "Cannot equip <item> to <unit>: <reason>", and the enemy a unit is engaged with is outlined in red for 4 s.
  A bot or agent seat gets the Target buttons only, as before.
- **Prompt.** "EQUIP — Click a highlighted friendly unit to equip <item> (<n> of <m> can take it), or Cancel";
  Reforge: "Reforge — equip <item> onto an ally (<n> of <m> can take it)".
- Rings and buttons go when the prompt is answered, cancelled, or the equip-confirm dialog opens. That dialog's
  Cancel still returns the card to the hand (deploy) or reopens Reforge's item pick, as before.
- **Second round (same day): four more pickers**, same rings, same "Why?" (it answers through `onUnitTargetClick`
  whatever the picker's own buttons are, spends nothing, keeps the prompt), same bot/agent rule. Each list is read
  off one verdict that also gives the reasons; the old list functions are built on it, and
  `spec/s241_equip_aid_more_pickers_spec.lua` checks them against the old code on swept boards.
  - *Call to Arms' ally slot*: its `candidate_filter` (`Spells.call_to_arms_bearer_verdict`) returns the reason with
    the refusal: "engaged with <enemy>" (FAQ: no engaged bearer), "Clumsy", "already carries <items>". Line:
    "Cannot equip the revealed item to <unit>: <reason>".
  - *Barter's ally slot*: "Clumsy", "already carries <items>" (an engaged ally may take it, FAQ). Line names the
    revealed item. The spell picker gets the aid only when the slot names its item (`equip_aid` slot field);
    `Phases._get_valid_spell_targets` hands back the refused units with their reasons as a second value.
    Prompt: "SELECT TARGET for <slot prompt> (<n> of <m> can take it)".
  - *Swap source* (`Phases.swap_sources_verdict`): "carries no attachment", "already swapped <names> this deploy
    phase", "engaged with <enemy>", "Clumsy", 'no ally within 1"', 'every ally within 1" is engaged or Clumsy',
    'no ally within 1" has room for <names>, or one of the same kind it may still swap'. Line: "Cannot swap from
    <unit>: <reason>". Prompt "(<n> of <m> can)".
  - *Swap partner* (`Phases.swap_partners_verdict`): "engaged with <enemy>", "Clumsy", 'more than 1" from
    <source>', "already carries <names> and has nothing of the same kind it may still swap". Line: "Cannot swap
    <attachment> with <unit>: <reason>". Prompt "(<n> of <m> can)". Called with no attachment picked
    (`give_index` nil), the last reason reads "has no room for anything <source> may still swap"; the prompt never
    does that (it resolves the attachment first), so no seat sees it.
  - On the swap and claim pickers the hover area's tooltip is that picker's own line (as the click prints); the
    equip pickers (deploy, Reforge, Barter, Call to Arms) kept "Cannot take it: <reason>" (S242 replaced both the button and this wording: see the S242 entry). A "Why?" never counts as
    a painted button for the mandatory-slot freeze guard: a compelled slot whose Targets cannot paint still offers
    Cancel.
  - *Relic claim* (`Endgame.claim_verdict`): units that can claim, plus each unit within 2" of a husk that cannot,
    with the end phase's own words (the private lines are built on the same verdict): "it is engaged", 'an enemy
    is within 1" of the husk' (that enemy is outlined), "it already carries a relic", "it has Clumsy", 'too far:
    <x>" from the husk, the limit is 1"', "no line of effect to the husk (tall terrain in the way)". Line: "<unit>
    cannot claim a relic: <reason>." Prompt "(<n> of <m> can claim)", counting units (it counted unit + husk
    pairs). The rings go when the claimant is picked.
- **S242 (2026-12-14, owner reviewed the design): the red ring is the hover area.** The hover area is gone (it
  sat over the Claim button of a neighbour). Each blocked row gets an invisible button on its standee (label "",
  colour and font alpha 0) whose tooltip is the reason; a click still tells only that seat and outlines the enemy,
  spends nothing. Tooltip and click line come from one function (`Bridge.equip_why_line`), so the equip pickers'
  tooltip now names the item too ("Cannot equip <item> to <unit>: <reason>"). The area is centred on the unit at
  y = 0.1 (`Bridge.EQUIP_WHY_Y`), square, as wide as the red ring: width = floor(2 * ring radius * 416 / scale.x),
  because a button of width W on an object of scale.x s spans about W * s / 416 world units (measured live,
  `Bridge.BUTTON_UNITS_PER_WORLD`). It is never spread and takes no spot from the painter's real buttons. All
  three painters paint it through `Bridge._paint_why`. Two facts measured live in TTS decide the shape:
  - on the SAME object a large invisible button takes the click from any other button on that object, whatever
    their heights or creation order -- so a unit that has a Target / Claim button never also gets an area;
  - across DIFFERENT objects the higher button wins -- so an area at y = 0.1 loses to a neighbour's Target or Claim
    at y = 2 where they overlap, which is what we want.
  - *Swap source*: a unit that carries no attachment is no longer a row (no ring, no area, not counted); the verdict
    still lists it, marked `no_attachment = true`, and the offered list is unchanged.
  - *Swap partner*: the chosen source gets an amber ring (`Bridge.EQUIP_AID_CHOSEN_COLOR`) and no area.

### Lessons: the scripted tutorial (2026-12-15)

Owner's decisions: scripted lessons on a prepared game (fixed decks, forced dice, scripted opponent); a wrong click
is refused and the pointer shows the target again; the whole game is covered; a foldable step list with Skip step;
the narration is optional, so every step must work with the sound off.

- **Where it lives.** `lua/lesson.lua` (runner), `lua/pointer.lua` (arrow, ring, ghost base, number pops),
  `lua/lessons/ch0_table.lua` to `ch7_first_game.lua` (one file per chapter), `lua/lessons/drive_setup.lua`
  (scripted answers). Entry: Learn to play, then "Lessons (start here)"; the old coach is "Guided first game".
- **One real game, not staged scenes.** A lesson is a real Sigrith against Auric game started by the normal menu
  chain. Starting at chapter N fast-forwards chapters 0 to N-1 with each step's own `do_it`. The same `do_it` serves
  Skip step, the fast-forward and the self-playing test, so a step that cannot be performed fails all three.
- **A step** has a title, a caption of at most two lines of 62 characters, a pointer, an input picture (which mouse
  button, wheel or key), a camera, the inputs it allows, the event or state that completes it, and `do_it`.
  One physical action per step. The opponent shows each kind of action first (a watch step), then the player does it.
- **Who answers a prompt.** While teaching, the lesson never answers the human's own prompt during a hands-on step
  (its `when` holds), nor a prompt type the chapter lists in `expects`. Measured live: with a default answer after
  1.2 s the lesson staged cards and bid for a player still reading the caption. Every other prompt needs a claim,
  a driver or an `INCIDENTAL` row; an unplanned human prompt prints "[Lesson] unplanned prompt" and the self-playing
  test fails on it.
- **Turn-order prompts are relative to the holder.** `deploy_order` and `action_first_activator` are repainted so
  that button 1 means "the initiative holder first". A scripted answer must look at who holds the prompt.
- **Dice.** The player rolls the real die with R; the lesson sets the face in `Combat._on_die_settled`.
  `Combat._die_override` is not used: it skips the die prompt and the retaliation offer.
- **Decks.** The opening shuffle is replaced by a fixed order (`Lesson.DECK_TOPS`). Leaving a lesson keeps that
  order and says so in chat.
- **Measured in TTS (2026-12-14 and 15).**
  - Lines drawn with `obj.setVectorLines` scale with the host object's scale; thickness is divided by it.
  - Ground lines need y 1.15 to be seen; a spawned 3DText is a readable floating number.
  - A button on an object with `interactable = false` still takes clicks, so pieces can be locked safely.
  - Red's natural camera yaw is 0. The human may sit on any colour after a load: use `Lesson.human_player()`.
  - A UI panel blocks clicks on pieces under it; the camera aims so the target is in the upper half of the screen.
  - The pointed HUD button is painted gold. A tag beside the panel alone left two buttons to choose from.
  - TTS has no camera getter, so the zoom step completes on time, not on a zoom.
  - After a reload, anything painted before the engine XML is set is lost; the resume offer is painted after it.
- **Checks.** Specs `spec/s243_pointer_spec.lua` and `spec/s244_lesson_*_spec.lua`. In the game:
  `run_test lesson.plays_itself`, then `run_test lesson.plays_itself_result` (name-only tests: they replace the
  live game, so "all" skips them).
- **The capture driver** (not in the repo's gates) plays the lessons with real mouse input. It computes the screen
  position of a table point from the framing the lesson asked for (`Lesson.last_camera`; focal length 934 px at
  1080p, a 60 degree field of view) and checks it with `Player.getPointerPosition()`.
- **After the owner's playtest (2026-12-15).** The first build was "clunky, ugly and confusing". What changed:
  - **Pointers stand still.** Every world line is drawn on the battlefield tile, not on the pointed piece, and is
    rewritten only when the drawing changes. A pointer is hidden while its piece is held or moving. A drag is one
    still line to a green ring; a card in a hand gets its glow only (a line from a hand card crossed the screen).
    A bare spot is a green ring with no arrow.
  - **HUD.** Only the pointed button turns gold, with a small arrow above it (a Text in a zero-size panel just
    before the button: a child inside a `<Button>` replaces the button's label).
  - **Panel.** One left column: the step card, the step list, the chapter buttons; it folds in three sizes. The
    bottom caption bar is gone.
  - **Next and Back.** A step with `confirm = "free"` waits for Next; `confirm = "after"` shows Next once the task
    is done (the title, the list row and Next turn green). Back goes one step back: at once over a step that
    changes nothing, otherwise the chapter is set up again and run to that step. Back is hidden, not greyed: a
    button switched back to interactable kept its disabled look.
  - **Scripted answers for the player's seat** wait 3 s behind a note that says what is being done for them; the
    turned die says so too.
  - **The view moves less.** A new framing is skipped when the current one already shows the target
    (`Lesson.camera_covers`: within a quarter of the distance, and from 0.4 to 1.1 times as far). A hand card is
    never framed, only where it goes. The deploy steps share one view.
  - **Deploy.** A unit card is paid for on the card row below the battlefield; only the model goes into the zone.
  - Specs: `spec/s245_lesson_feedback_spec.lua`.

- **Tabletop Simulator 2.0 (v20.0, 2026-12-15): what was changed for it.** (1) The standee and husk scripts no
  longer install a script on their aura ring (`scripts/fix_aura_script_write.py`, a mod-side patch with an on-load
  warning): 2.0 stops the Global script for copying code that can write scripts, at the moment a game mode is
  chosen, in the author's own mod too. The model moves its ring itself. "Allow (Unsafe)" was not an answer: it
  covers one table session. (2) `Placement._set_tts_turn_indicator` no longer writes `Turns.turn_color`: on 2.0 a
  turn colour puts a large "End Turn" button over the table although Turns are off. (3) The Lesson panel starts
  172 px from the left: 2.0's tool column is 160 px wide. (4) 2.0 holds a mod's first request to a service on the
  same computer (the agent connector, 127.0.0.1:8766) until the player clicks "Allow for This Mod" in the game's
  own Permissions panel; the request's callback does not run meanwhile, so the pairing panel sat on "pairing..."
  for ever. A pairing request with no reply after 3 s now shows "Open Permissions (bottom left) and click Allow
  for This Mod" (`AgentLink.PERMISSION_HINT`), and the panel's help has a fifth step. The permission is kept per
  mod id, and the id changed between two builds of the same save name, so players are probably asked again after
  an update (not measured across a Workshop update). (5) The charge dodge search (S246) is remembered in the open
  query memo (`memo.dodge`, dropped with the other answers when the board changes): inside TTS one search costs
  101 ms on average and 395 ms at the worst (v20.0.6, a Normal-against-Normal game: 620 searches, slowest tick
  7.3 s, 6 of 2,082 ticks over 4.5 s), against 2 ms in plain Lua, and a bot repeats the same search within one
  decision (headless: 1,408 searches a three-game sample without the memo, 713 with it). Coarser search settings
  were measured and not taken: 3 traced lines with 1" steps cut the work to a quarter but lose 18% of the routes.
  The same pairing played again in TTS with the memo: 435 searches, 272 answered from the memo, slowest tick 4.5 s
  (a deployment, not a charge), 1 of 2,283 ticks over 4.5 s. Bot decisions on 2.0 are not faster than on the old
  version, and the game still stops while a bot thinks. (6) The "Start the Game" button has a minimum width of
  120 px: the two-line prompt squeezed it and cut its label on both sides.
  Measured on v20.0.6 with the patched build: the in-game suite 193 of 193; games against Easy, Normal and Hard
  (through the connector) and a hot-seat start with real rolls, a real terrain drag and a real Confirm click, all
  played to the end with no Lua error; the lessons played through. Details: `docs/dev/mod_patches.md`.


### Lessons: the WATCH / YOUR TURN banner and the narration (2026-12-16)

Owner, 2026-12-15, after playing the Lessons: say and show clearly when the lesson plays a part itself, and add
voice narration.

- **One banner under the panel's header says whose turn it is** (`Lesson.turn()`: watch, act or idle). Blue WATCH
  while the lesson plays, sets the table up, moves things or answers a prompt for the player; gold YOUR TURN when
  the step waits for the player; green when the step is done and waits for Next. A click during a watched part
  is refused with "Wait: the lesson is showing this part."
- **"WATCH 3 of 11" counts captioned beats over the whole run of watched steps**, not per step, so the number
  rises until the player's turn. "Your turn comes next." is said only when a step for the player follows in the
  chapter. A beat with no caption does not count.
- **A prompt is the lesson's to answer only while no step claims it.** A prompt raised on one step and claimed by
  the next used to keep the WATCH banner while the lesson waited for the player (found by the review, before any
  player saw it; chapter 2, Confirm placement, then Equip).
- **Narration is optional by design**: every step has a caption that is enough with the sound off. Each step and
  watched beat has a voice key and a spoken text (`say`) beside its caption; `scripts/lesson_voice_manifest.py`
  lists them (131 lines, 1,807 words) and `scripts/lesson_voice_clips.py` voices them (ElevenLabs, the older
  Tutorial's voice). The clips are in the voice repo's `lessons/` folder (`Lesson.AUDIO_BASE`).
- **Lines wait for each other.** The game has one music player and it cannot say when a clip ends, so the lesson
  queues lines and waits each clip's real length (`lua/lessons/voice_len.lua`, written from the clips; a word-count
  estimate was up to 2.6 s short). A watched beat waits for the line before it, 15 s at most. "Watch this part."
  and "Your turn." go ahead of a waiting step line and do not delete it.
- Specs: s251 (45 cases). Built, reviewed and fixed by three separate agents; the fix round's 22 mutations were
  red on a repo copy.

## Dead ends worth not repeating

- **Spreading a bot decision over frames** (S184): proven exact, but the worst freeze only halved (about 2.4 s to
  1.3 s) and total thinking time nearly doubled (x1.8 a game, x7.7 at deploy). Owner: better to wait 2 to 3 s.
  A useful version needs pure planner scorers that can be memoised.
- **A learned policy for the bot** (parked 2026-11-19): no variant beat the hand-written bot. Learned seats were
  level (51 to 58 of 100) or worse; one-step look-ahead 57 of 100 against a 56 of 100 control; two-step 22 of 40
  against 21 of 40; an intent model 146 of 300 against 141 of 300. Team outcome labels were too noisy, and
  imitation of agents learned "end". A local 7B model was not a sensible player.
- **Building the agent's options inside TTS** after the outside build failed: four review rounds found flow faults
  in that fallback. A decision the outside build cannot serve is taken by the built-in bot once, and counted.
- **Bot lever tuning by target-choice or combat-choice levers**: each moved the win rate under 3.5 points (noise).
  Objectives (husks), activation order and army size dominate. Same-seed harness runs share 50 to 70 percent of
  games: compare paired results, never two 200-game rates. A noise coin at 100 percent makes its switch inert.
- **`busted --lpath` for mutation testing** is silently inert for specs that `require("lua.X")`; mutate a full copy
  of the tree instead (see `CLAUDE.md`).
- **The Linux mirror defect was not LuaJIT against Lua 5.2**: it was a reach memo left switched on
  (`AB.first_strike_facts`). Lua's seeded random numbers come from the system library, so one seed plays a
  different game on Linux; that is how it surfaced.
- **A monkey-patch of engine functions from the mod**, as the headless bridge does, is not possible inside TTS (no
  `debug.getinfo`, no `io`); the agent seat is a second roster (`State.remote_players`) instead.

Seeker menu as a portrait picker, 2026-12-10 (owner's design). The seeker menu is a wide panel with one row of
large portraits (84 px tiles) per seat, Red above Blue: the twelve Seekers in menu order, then a custom-deck tile
for the Deck Importer (key `none`; the tile was removed on 2026-12-27, the Decks screen's Custom replaces it). A click picks that Seeker for the seat and frames the tile in the seat's colour.
Each seat has a name line (badge and name in the faction colour) that shows its pick. The portrait under the
pointer pops out at 150 px over its tile with a name plate under it (`Setup.hover_seeker`, from `onMouseEnter` /
`onMouseExit`; one hidden pop-out panel per seat, moved over the tile). The owner chose this from three mockups
(a small grow; a fighting-game layout with big side previews; this one). The button ids and click handlers are the
old ones (`seekerRed_<key>`, `onSeekerRed_<key>`), so every driver still works. Guarded by
`spec/s231_seeker_faction_icons_spec.lua`.
- **Hover is shared.** The pop-out is shown by the script, so every player sees it. Each seat has its own, so two
  players do not fight over one. Nothing in a pop-out takes the pointer, or the tile under it would lose its hover
  and flicker. The brighter tint under the pointer is the button's own and is local.
- **The images** (`PORTRAIT_ART`, `BADGE_ART`, `CUSTOM_DECK_ART` in `lua/setup.lua`; asset names
  `engineSeekerPortrait_<key>`, `engineSeekerBadge_<key>`, `engineSeekerTile_custom`) are on the owner's Steam Cloud,
  uploaded through TTS's Cloud Manager. A portrait is a rounded square cut from the Seeker card art; Auric's and
  Polinore's come from the deck box front, because the card's name banner covers their foreheads. A badge is the
  diamond printed in the top-right corner of the Seeker card, single or mixed; Liena's is on her Seeker card,
  Kar-Mamok (her Legacy card has none). The custom-deck tile was drawn for the engine. The first version's four
  round crops of the faction box art are no longer used.
- **Two ways in.** `make_release.py` declares them in the release save's `CustomUIAssets`
  (`build_lua.add_faction_assets`, reading the addresses from `lua/setup.lua`), as the mod declares its own.
  `Setup.ensure_faction_assets` (called in `onLoad` before the engine's XmlUI is set) adds them at run time when a
  save lacks them (a dev push), keeps every asset already there, and writes only on a change, because
  `UI.setCustomAssets` reloads the whole UI.
- **Seen live:** on the very first load after the upload, the run-time path drew white squares (the chat showed
  "WWW Image Error: Unable to complete SSL connection" for the new addresses); once the files were in TTS's image
  cache they drew. The release save does not depend on that path.

Relic refills go to a free spot, 2026-12-11 (owner's game on the Mac, 2026-12-10: refilled relics landed on relics
already in the display and stacked). `Bridge.refill_relic_display_slot` no longer trusts the slot list alone. It
picks, in order: the spot the claimed card lay on (`Bridge.relic_card_spot`, read before the card moves), the slot
asked for, any other free slot, a free place of the display as Setup dealt it (the deck's z + 3, 6, 9, 12), and
only then the slot asked for. A spot is free when no resting card or stack lies within 1 in of it and no refill
is flying to it (`Bridge._relic_refill_reserved`, held from the take until the card rests). Guarded by
`spec/s45_ca57_spec.lua` ("picks a free spot").
- **A scan no longer moves a slot onto a flight path.** `Bridge.discover_relic_display` keeps the slot list in hand
  while any card it found is still moving. Before, a scan that ran during a refill could commit a point on the
  card's path as a slot, in another order; this is the cause found in code. The live cause on the Mac was not
  observed directly.
- **Measured live:** `takeObject`'s callback comes only when the card has landed (24 frames on, none yet), and the
  scan binds a card in flight before that. The reservation therefore takes the card's GUID from the take's return
  value, so a card claimed while flying in (a bot claims within frames) is replaced at the spot it was flying to.
- **Live check:** four claims 8 to 24 frames apart on a slot list set wrong on purpose (all four entries one
  position), one of them on a card in flight: four cards on four places, no stack. Not driven: a real end-phase
  claim round against a bot.
- **A claimed card that could not be moved keeps its place** (the claimer has no card to dock it under): nothing
  was vacated, so the refill takes a free place, and with all four full one of two places past the row
  (`Bridge.RELIC_DISPLAY_OVERFLOW`). Before, it landed on the card that had stayed.

Seeker menu art is asked for again, 2026-12-11. Measured on a cold start of the release save (TTS restarted, the 25
cached images moved away): 13 of the 25 downloads failed with "Unable to complete SSL connection" (some of the
official mod's own images failed the same way) and their tiles stayed blank white. Handing TTS its own asset list
again (`UI.setCustomAssets(UI.getCustomAssets())`) fetched the missing files, and a second call drew them; picks
already made stayed. `Setup.schedule_seeker_art_retries` therefore does this 4, 10, 20 and 35 seconds after the
menu opens and stops when it closes (`Setup.refresh_seeker_art`; spec s231 B5, B6). Not measured: the built-in
retries on a second cold start with failing downloads (it needs a TTS restart and a bad connection).

Player feedback before the release, 2026-12-11.
- **One Regeneration per unit.** Regeneration 3 from a relic and Regeneration 2 from a Revalis Penitent in range
  healed 5 and asked for an order. Bestow Regeneration gives the ally Regeneration N, and the same ability twice
  uses only the highest modifier (game_rules.md, Replacing / Stacking Abilities). Only the winning instance queues
  a heal now (`_regeneration_winner` in `lua/effects/templates.lua`): the highest level; on a tie the unit's own,
  then the bearer first by id. Two Penitents in range heal once. Spec s71 S22r1 to S22r5.
- **A bot seat keeps the custom-deck tile** (superseded 2026-12-27: the tile is gone, and a bot half has no Custom).
  The auto-pick replaced a bot's "none" with a random seeker; it now
  picks only for a bot seat with nothing picked. Checked live to the Deck Importer step (both seats on the custom
  tile, Blue a Normal bot); a full bot game on an imported deck was not played.
- **Not changed: a claim by an engaged unit.** The report: a unit on a husk in contact with an enemy that is not
  near the husk could not claim. That is the rule (RB p16: the unit must not be engaged). The table now shows it: see the husk halo below.
- **Husk halo: an edge and a band, coloured by what the end phase would do** (owner's design, same day). Each husk
  has a thin strong line whose outer rim is the claim range (husk radius + 1 in) and a soft fill over the whole
  circle, drawn just above the board so the husk's base covers it. The
  old halo was one 0.4-wide band centred on the range, half of it outside. Gold: no unit near. Green: a unit
  there can claim. Red: units are there and none can (an enemy is near too, or the unit is engaged, carries a
  relic, has Clumsy or has no line of effect). The state is `Placement.husk_halo_state`, read from
  `Endgame.can_claim_relic`, repainted on a move, a deploy, a defeat, an activation's end and a phase change.
  Spec s232. Checked live with seeded husks and units; not watched through a played round.

Hard is the highlighted level, and its pairing panel has a help block, 2026-12-11 (owner).
- On the vs-bot menu Hard is the bright button (Normal is muted like Easy) and a line under the three says what it
  is: "Hard: play against Claude (needs the Claude desktop app, 2 min setup)".
- The pairing panel has a "Need help?" button: the setup steps, the connector's latest-release address and the
  video address as read-only text fields to copy. It opens by itself when no digit has been typed 10 s after the
  panel opened. No way to open a browser from the game was found, so the addresses are text, not links.
- `Wait` is userdata in the game: a `type(Wait) == "table"` test kept the 10 s timer from ever starting (measured
  live). Spec s156 H.

The landing menu, 2026-12-11 (owner: "display only things we support, with some nice icons or art").
- `engineLanding` (`lua/ui.lua`) covers the mod's `mainMenu` and takes the place of the engine's vs-bot panel
  (`engineVsBotMenu` stays declared and hidden). Home page: Learn to play (`setupTutorial`), Play vs Friend
  (`setupVeteran`, the 1v1 Clash start), Play vs Bot. Bot page: Easy, Normal, Hard: Claude, through the same start
  handlers as before, and Back. The engine on/off switch is no longer on the menu; the switch to manual play in a
  game is unchanged.
- It is shown and hidden by `UI_Engine.set_vs_bot_menu`, which every site that shows or hides the mod menu already
  calls.
- Art: three banners cut from Seeker card art (Sigrith; Nar'Tak against Mad Jonru; Griza) and three level icons
  drawn for the engine (`MENU_ART` in `lua/setup.lua`, asset names `engineMenu_<key>`), on the owner's Steam Cloud
  and declared the same two ways as the seeker menu's art. Every card carries its words on a dark strip, so it
  reads when a picture has not loaded.
- Spec s233. Seen live: both pages, Back, and Play vs Friend opening the Seeker picker.
- Music: the trailers' theme (made with ElevenLabs), a copy 9 dB quieter on the owner's Steam Cloud
  (`UI_Engine.MENU_MUSIC_URL`). TTS has one music player for the table and no volume call, so the file is quiet and
  the "Music: on/off" button is for everyone. It plays while the landing menu is open and pauses when a game starts
  (`UI_Engine.menu_music_sync`; heard state read live: Play on the menu, Pause after Play vs Friend).
- Not built: a "Claude app detected" line on the Hard card. The game learns of the connector only when it pairs.

## Releases are made by a script from a commit on main (2026-12-16)

Owner, 2026-12-15: the update should be "less finicky and more pinned to current version of the repo ...
foolproof", without "artifacts from previous games".

- `scripts/workshop_release.py` is the release route ([dev/workshop_release.md](dev/workshop_release.md)). The
  upload stores the running table, so the script loads the built save itself, audits the table, uploads, and then
  compares the installed item with the built save and plays a bot game from the item.
- The build carries its commit (`ENGINE_BUILD`). It is added by the release script, not by `make_release.py`, so
  two `make_release.py` runs still give the same bytes and specs that read the build are unchanged.
- The upload stays behind an explicit flag (`--yes-upload`): the owner's yes is still needed for each upload.
- The aura objects are exempt from the GUID comparison because the official mod re-makes them on every load; every
  other object is compared exactly.

**After the owner's playtest on the Workshop copy (2026-12-16, same day):**
- **"Watch this part." and "Your turn." are not spoken** (`Lesson.VOICE_CUES = false`). Said at every hand-over
  they sounded odd. The banner, its colours and the pointer's pulse carry the turn state. The steps' own narration
  and the "the lesson answers this for you" lines are still spoken. The two clips stay in the voice repo and the
  code that queues them stays behind the switch; do not delete them as dead code.
- **A loading bar while the table is prepared.** A jump to a chapter plays the chapters before it by script.
  Measured on the PC: about 50 s for chapter 4, with no freeze over 1.2 s, but only the static line "Preparing the
  table" on screen, which the owner read as a freeze. The step card now shows "Loading: N%" with a bar, and the
  banner says LOADING instead of WATCH. The bar counts the scripted steps done, weighted: a watched step counts 4,
  chapter 2's round 1 counts 16 (`load_weight`), the start takes the first fifth. It never moves back within one
  run. Measured after the change: the bar rose about 2% a second, longest stand 2 s.
  The preparation itself is not faster; that would need saved chapter scenes, which the Lessons deliberately do
  not have (a staged state the engine may not be able to reach).

### Connector: Claude waits for the pairing by itself (2026-12-16)

Owner: after showing the pairing code, Claude told him to come back to the chat and say when it was typed.
- That was deliberate on 2026-12-07: a model that called `wait_for_turn` right after `start_mod_game` never showed
  the code. The fix then was "write the code and end your turn".
- Now: the start reply, the tool description and the handbook say to write the code first and then call
  `wait_for_turn` in the same turn. The 2026-12-07 guard stays: the first wait of a code that has not paired is
  answered at once with the code, so a model that skipped writing it gets a second chance before it waits.
- A wait that began before the pairing ends as soon as the player pairs (it used to run to its timeout) and says
  PAIRED; the next waits run until the game's first decision.
- The status line of a wait with no game yet is its own: waiting for the code, paired and not started, or no live
  code. With no live code (expired after 5 minutes, unused) the agent is told to stop and ask, so an absent player
  does not leave it waiting for ever. Do not change that back to "wait again".
- No protocol change: an old connector still pairs with a new mod and the other way round.

## Seeker picking panel: the picked cards are part of the panel (2026-12-16)

- The owner chose design "A2, duel frame" from sketches: a wing on each side of the panel holds the seat's card
  in a gold frame, the seat's colour fades in from that edge, and a VS medal sits between the two rows. Cards
  beside the panel (outside it) were tried first and refused.
- The card must be readable in the panel; an Alt-zoom was dropped by the owner for that reason. Card 270 x 378.
- The card face is cut out of the deck's own image sheet with a `<Mask>`, and the sheet is given by its address,
  so only a picked Seeker's sheet is loaded. The Seeker's card is the one whose CARD_DB type is "seeker", read
  from the deck box (the cards have no names). Nar'Tak's cards each have a sheet of their own (1 x 1).
- Three things the game's interface does that cost a build each: a Panel with padding lays out every child, so a
  part placed by hand needs `ignoreLayout`; a gold `outline` on the panel tints the whole panel olive, so the
  frame is four thin panels; there is no gradient, so the fade is sixteen strips.
- The portraits are 76 (were 84): with 84 the panel was 1800 wide and a 16:10 screen is 1728.
- After the owner's first look (same day): the pointer on a card slot shows that card enlarged (430 x 602)
  over its own slot (beside the wing was tried and refused), because Nar'Tak's text was hard to read in the slot; the panel is solid, because the table's
  edges showed through it as stray lines; the plate behind the rows has no outline and covers both rows.

- Second look (same day): the gold frames and the boxed gold VS medal were refused as not matching the main
  menu. The panel now uses the main menu's colours (panel #141012, frames #5B4F52), and VS is small muted text
  between two short rules. Do not bring gold frames back here.

- Third look (same day), the look that was approved: no outlines at all (the panel's frame, the card's, the
  enlarged card's). One background image over the whole panel (`PANEL_ART`, on the owner's Steam Cloud): the
  mod's card back twisted into a round vortex at each side, red on the left and blue on the right. Past each
  vortex its arms die out into one even colour that shades from red to blue. A picked card sits on its vortex's
  centre; an empty slot shows the seat's name under the vortex. The plate behind the rows is half see-through.
- Refused by the owner on the way, do not offer again: anything that moves (a turning sigil was tried live); a
  face-down card in the slot; a drawn smoke vortex; the vortices stretched sideways; vortex lines running across
  the middle of the panel.
- Three earlier images of this work are on the owner's Steam Cloud and unused (seeker_empty_red, seeker_empty_blue,
  seeker_panel_flow). They were not deleted.

## Husk tray label: text above its block, scaled back to shape (2026-12-16)

- A button on a scaled block takes the block's scale, and a button at height 0.2 on a block 0.02 thick is inside
  the block. The label's button now sits above the block and is scaled by the inverse of the block's scale.
- It lies below the tray's last husk, turned to read from Red's side. Its size was chosen in the game.

## Table cues: quiet visual feedback for effects (2026-12-17)

The owner chose every cue from animated mockups; the rule was "a nice quality of life addition, not something that
distracts you from the game". The big numbers stay in Lessons only.

- Damage: red glow and a small "-N" rising from the model. Heal: green glow and "+N". The number is the damage
  dealt, overkill included, like the game log line.
- Critical hit and critical graze: the word first, then the number. No word for a hit or a graze.
- Channel spell: light blue glow on its unit targets, nothing when it has none. Swift: orange (lilac until 2026-12-18) glow on the unit it
  affects. The glow shows when the spell is played, also when it is countered afterwards.
- Item equipped: white glow. Relic claimed: gold glow and a small "+10 MASTERY" on the unit; nothing on the husk
  (the claim removes it). Everkeep Reliquary's trade: gold glow, no text.
- Defeat: "DEFEATED", then a small "+N MASTERY" where the unit stood, then "-N MASTERY" when a relic penalty was
  really charged (the amount charged, nothing for 0).
- Echo and mastery: the HUD figure counts to its new value, blue for echo, gold for mastery. Nothing else on the
  HUD moves.
  Since 2026-12-18 the figure also grows and snaps back on every number change (about 1.6 times its size, 0.15 s),
  and after the last number the highlight fades into the line's own colour over 0.4 s. The enlarged figure is a
  second Text drawn over the line while the line's own figure is hidden, so the words beside it never move.
  Refused on the way (owner, 2026-12-18): a glow made of four offset copies of the digit ("looks like something
  is bugged"), and one fainter, larger copy behind the digit. A Text outline cannot be used: TTS 2.0 outlines
  transparent glyphs too.
- The glow spreads from the standee's own outline and from its base and fades in 0.8 s. Red, green and white are
  at half opacity; blue, orange and gold at full.
- Refused by the owner, do not offer again: a ring on the ground instead of the glow; a glow on the HUD line; the
  change written beside the HUD figure; a number flying from the table to the HUD (TTS cannot do it smoothly); a
  separate cue on the husk.
- One HUD button, "Cues: ON / OFF", saved with the game. Cues are silent in Lessons, the Tutorial and with the
  engine off. Online, each seated player gets their own copy of a text, facing them.
- `lua/cues.lua` only observes: it never writes game state. Damage reaches it from the game log's three loss
  writers, because the damage event fires late and carries no attack result.
- Not built: "EXHAUSTED" and stat-bonus texts. The engine has no single place where an effect exhausts a unit or
  grants a bonus (eleven exhaust writes; bonuses are computed when read).
- TTS 2.0: `TextTool.setFontColor` does nothing; text is coloured by BBCode in its value. Lesson pops were white
  because of it and are coloured again.

## Table cues, second round (2026-12-18)

Owner's requests after the first release of the cues.

- Skill used (a unit actively uses a skill: AP skills, granted skills, charge skills): the skill's name rises above
  the unit, with a glow in the Skills panel's purple. Passive triggers get no cue (owner: "only active skills and
  active effects of legacies").
- Legacy used: a teal-green outline (the Legacies panel's colour) around that seat's legacy card and the ability's
  name rising from it. Always-on legacy bonuses get no cue.
- Die: the value rises above the die when the engine reads a roll, for every roll and every kind of seat.
- Bids: at the reveal each bid card shows its value (the card's echo cost) in gold. Size as damage numbers (owner:
  "bid numbers are ok").
- Swift spells glow orange, not lilac: lilac was too close to the skill purple.
- The HUD echo highlight is cyan (00E5FF); the light blue did not stand out on Blue's line.
- The HUD's left button column is laid out from the rows that are shown: up to three rows full size, four rows
  compact, never an empty slot. The Cues button used to hang under an empty slot.

## Terrain placement is judged against what lies on the mat (2026-12-18)

A player reported the Normal bot placing its terrain on top of theirs, and a piece stuck tilted through the mat
later in that game. Reproduced: a tray piece lying on the mat with no record (no pending drop, not placed) was
invisible to the placement check, so the bot built over it; such a piece is never locked, so the two collide.
How the player's piece lost its record is not known. One way is confirmed: a drop released with the piece's
centre more than 0.5" past the mat edge is ignored on purpose, yet the piece can lie partly on the mat.

- Owner's rule: at each terrain placement moment (a drop, a confirm, Skip rest, a turn change, the bot's search
  and its carry) every unplaced terrain piece on the mat goes back to its tray, with one chat line. Left alone:
  a piece a player holds, the piece waiting for Confirm, the bot's carried piece, and pieces resting in their
  tray slots.
- Until a returned piece has left the mat it still blocks placement, for the bot and for players.
- With no such piece the bot's search and picks are unchanged.
- Not covered: the agent opponent's offered terrain spots (`AB.place_check`) use the records only; its real drop
  is checked like any other.

## The agent's game plan: two plans, the round check and the rules (2026-12-24)

The owner's decisions of 2026-12-24, after the 72-game plan check (planeval: the setup-bid winner won 35 of 72; most
recorded plan text named nothing of its game). They replace the three free-text parts (plan / combos / threats) and
the whole-plan reprint each round of 2026-12-22.

- **Two plans.** A SETUP PLAN at the seat's first decision (`plan setup`: `bid: max <N>`, `corner:` for both outcomes,
  `r1:`, optional `terrain:` / `husks:`), when the board and the hand are still empty; a GAME PLAN at its first deploy
  decision of R1 (`plan game`: `win:`, `targets:`, `carrier:`, `echo:`, `husks:`, up to 5 `rule:` lines, `note:`), when
  terrain, husks, corner and hand are known. One stop of the first act per plan kind and game, never more; a
  connector started again in R1 setup after the seat's first decision shows the start line but stops no act. In
  the TTS planning step `plan game` is refused while no setup plan is stored.
- **The round check.** From R2, at the seat's first decision of the round (not at a reaction inside the enemy's
  activation): the plan with names resolved to current codes and what changed since the last check. The answer rides
  in the next act (`plan keep`, `plan amend <field>: <text>`, `plan rule <n>: <rule>`, `plan rule <n> off`); a whole
  new `plan game` answers it too, and reaching the change limit (3 changes a round) closes it as a keep. `plan keep`
  with no check open counts nothing. An act whose leading plan step is refused sends none of its game steps.
  Session owner's interim choice (spec open question 1): "an act sent without `plan keep` while the check is open is
  stopped once per round, then counted as a keep" (an implicit keep; an act that starts with a plan step is never
  stopped).
- **The single nudge.** A rule line is checked before each step is sent; its first breach in a round stops the step
  once ('!' does not skip it), the same step sent again goes through and is recorded as an override, and later
  breaches that round are sent with a one-line note (recorded `rule_again`, neither a nudge nor an override). The
  nudge is keyed on the rule's text. A focus rule is judged when the activation ends (an 'end', the step that spends
  the last AP) or when another enemy is attacked. The echo rule does not see a paid skill (its echo is chosen at a
  later amount prompt). A rule that cannot be checked because a deck list is unknown is stored with a "cannot be
  checked" note. A seat with no rule written plays exactly as before.
- **Game-specific content only.** A field is refused when it names nothing of this game (a husk, a card, a unit, a
  round, a number), holds more than one such sentence, or copies the handbook, the deck guide or the sheet. Names
  are read as a pilot writes them: short Seeker names, plurals, unit codes, husk numbers (`husk 2`); the `echo` field
  may name the enemy card the echo answers.
- **Lessons pooled by matchup, with card checks.** Notes of both sides of a matchup are read together (each marked
  with its side); a note whose checkable card fact is wrong is refused. Session owner's interim choice (spec open
  question 2): "old lessons notes stay on file, ones the card check refuses are hidden at display" (nothing stored is
  changed or deleted; the footer `(+N not shown: a card fact in them is wrong)`).
- **Sheets for every seat.** All twelve Seekers have a sheet; every agent seat gets it once in its first decision reply
  (plan or not), and `combos sheet` shows it again; bare `combos` answers as before the rework (the active unit's
  verbs with the lookups off). It is not in the handbook, which stays under the reply cap: the handbook carries the
  short plan and lessons help, `plan help` and `lessons help` the full texts.
- **No steering on the setup bid.** The setup plan asks for a ceiling, not a win; the plan help and the lessons'
  fact line state the record (winners won 35 of 72); the setup-bid INFO and HANDBOOK.md state the mechanism only (the
  winner picks the corner or round-1 initiative, the other seat gets the other; the bid card is banished).

How it is built: docs/dev/agent_game_plan.md, docs/dev/agent_bridge.md ("The game plan rework").

## The per-Seeker combo blocks are on for players (2026-12-26)

The per-Seeker combo blocks (`scripts/agent_bridge/DECKS_TUNED.md`) are on for players as suggestions, for
Griza, Jonru, Kar-Mamok (Liena), Londriel, Nar'Tak, Sigrith, Thundersteps and Vorendal: the plays the recorded games showed the agent rarely or
never makes (among them Thundersteps' Cleave chain, never played in 84 games, and Kar-Mamok's Mystic
Reverberation, never repeated in 44). A seat with the lookups on reads the released section instead (its combo
sheet is the home of its combos there, and both together pass the handbook's size limit). A 12-game test showed the agent carries out a concrete entry (Sigrith's Answer the Call +
Smite) but no gain in results. They are kept on by the owner's decision, because the Hard opponent otherwise never
plays its Seeker's signature combo. Off switch: `AGENT_BRIDGE_TUNED_GUIDES=0` (`serve --released-guides`,
`mcp_server.py --released-guides`). How it is built: docs/dev/agent_game_plan.md ("The tuned deck guides").

## Owner rulings from the plan and notes test rounds (2026-12-24 to 2026-12-26)

- **Mind Harvest**: the unit taken is deployed by the opponent under the normal deploy rules.
- **Spell Recall** (Ring of Time): a spell played through it is played, so the opponent's counters get their
  window. This replaces the older line above that a Spell Recall cast never opens it.
- **Answer the Call**: the reinforcement rule's "from a previous round" condition does not apply to it; any
  engaged ally can anchor the deploy.
- **Single Minded gained in the middle of an activation** (Necrophage, an item) gives no free action in that
  activation.
- **A skill with no printed cost** costs 1 AP.
- **A push always uses the damage actually dealt.**

Open, with the engine's current behaviour kept until there is a text or a ruling: Devastation's push on spell
attacks; whether Brutal Charge's +2 POW applies to Cleave's free attack after a charge kill (engine: no);
whether Kar-Mamok counts as exhausted during his own activation for Mystic Reverberation (engine: yes); whether
Dreadful Command fires when the damage spell hits your own unit (engine: yes).

## Warding Insight after Ark's Vision drew the card: it stops there (2026-12-23)

The texts (Ark of Lamentation): Warding Insight, "Whenever a spell you play prevents, cancels, or redirects an effect,
look at the top card of your deck. Place it on the top or bottom of your deck." Ark's Vision, "Whenever you look at one
or more cards from the top of your deck, you may reveal one of them. If it is a spell, draw that card. Otherwise, place
it on top of your deck and gain 2 echo." FAQ (ARK OF LAMENTATION): the reveal comes "Before" the triggering effect
finishes; "Does that mean I can then place it at the bottom of the deck afterward? A: Yes."

- Owner's ruling (2026-12-23, yes): when Ark's Vision DRAWS the card Warding Insight looked at, Warding Insight stops:
  "place it" is the card looked at, now in hand; there is no second look at the next card. The engine used to re-peek
  and offer the next card. A log line says why ("Warding Insight: ... looked at the top card and Ark's Vision drew it;
  nothing left to place ...").
- When the revealed card is not drawn (not a spell: +2 echo, it stays on top), the player still places that card top
  or bottom, as before (the FAQ's follow-up).
- Open for the owner: Death's Whisper (In'Gor and Epitaph Librarian: "look at the top card of your deck. You may place
  it on the bottom of your deck."). The ruling named Warding Insight only, and the FAQ's ARK OF LAMENTATION entries
  (July p16 and December) say only this: "Do you reveal cards for Ark's Vision before or after you finish resolving the
  effect that triggered it? A: Before." (December: "Does Ark's Vision resolve before the effect that triggered it has
  finished resolving?? A: Yes."); "Follow-up question: Does that mean I can then place it at the bottom of the deck
  afterward? A: Yes."; "If a spell I play prevents/cancels/redirects damage from an attack, do I look at the top card of
  my deck because of the Warding Insight ability? A: Yes."; "Can I reveal a card from the top of my deck that had
  already been previously revealed? A: Yes." None names Death's Whisper. So the engine keeps its behaviour before this
  ruling: after Ark's Vision draws the card looked at, Death's Whisper shows the new top card. Whether it should stop
  there, as Warding Insight now does, is a question for the owner.
- Open for the owner: a Warding Insight prompt held in the queue re-reads the top card when it comes back (the
  `revalidate` of an entry raised over and re-shown: s286 W5). After a reveal that was not drawn, a top card changed
  meanwhile is the card then offered, not the card looked at. Unchanged; whether it should is a question for the owner.
- Not changed: Molech's Augury ("reveal the top card of your deck. If it is a spell, draw that card. Otherwise, you may
  place it on top of the deck or discard it.") and Chaotic Impulse ("reveal the top card ... If it is a spell, you may
  play it. Otherwise, discard it."): after Ark's Vision draws, they go on to the new top card. Whether they should is a
  question for the owner.
- Not changed either, and already stopping: the spells that look at several cards (Rewrite Destiny, Hunter's Sense,
  Choice of Brutality, Whispers from the Epitaph) never act on the new top card after Ark's Vision draws. They act on
  the looked-at cards that are left, and stop when the one card looked at was the one drawn
  (`Spells._rewrite_destiny_after_look`, `Spells._hunters_sense_after_look`, `Spells._choice_of_brutality_after_look`
  in `lua/effects/spells.lua`; Whispers from the Epitaph's look in `lua/effects/jonru_spells.lua`).
- `lua/effects/legacies.lua` (`Legacies._look_drawn_by_arks_vision`), `spec/s286_warding_insight_after_arks_vision_spec.lua`.

## Deck options and Hard styles: Box deck, Male Lab, Base and the two Strategists (2026-12-29, S407)

The owner's decision of 2026-12-29 (his words condensed). Code: `lua/decks_ui.lua` (`D.ICONS`, `D.ROLE_ICONS`),
`scripts/agent_bridge/malelab_decks.json`, `scripts/gen_deck_lists.py` (`malelab`), `core.STYLES` /
`core.content_path`; specs `spec/s407_male_lab_spec.lua`, `scripts/agent_bridge/tests/test_s407_styles.py`.

- **"Base", not "Official", for the style.** The Hard opponent's default style is not made by the game's company;
  it is how we instruct the model. The first deck icon reads "Official Box Deck" on one line (owner's look at the
  live captures: "Box deck / the deck from the box" read repetitive).
- **The Strategist is ours; the deck and the advice are credited apart.** The badge row (below) shows the play
  style as its own badge, beside the deck's and the advice's sources, so the Strategist reads as part of the mod's
  AI connector, not as Malediction Stats' work.
- **One order everywhere: Malediction Stats before Male Lab** (owner, 2026-12-29, final: theirs is the original,
  ours is built on it). Player half: Official Box Deck / Malediction Stats / Male Lab pick / Custom; bot half the
  first three; Hard half Base / Strategist (Malediction Stats) / Strategist (Male Lab pick).
- **A row of credit badges, not a description line** (owner, 2026-12-29, round 5: the long line and the cut-off
  label lines read ugly). Under every half's icons (player, bot, Hard), for the chosen icon, centred groups, each a
  grey word then 36 px badges: Deck [box | mstats | mgg | custom], Advice [one per creator], Tuned [malelab], Play
  style [base | strategist]. Official Box Deck: Deck box; Malediction Stats: Deck mstats; Male Lab pick: Deck mstats
  or mgg (by the pick's `from`), Tuned malelab; Custom: Deck custom (hidden while the link row shows); Base: Deck
  box, Play style base; Strategist (Malediction Stats): Deck mstats, Advice mstats, Play style strategist;
  Strategist (Male Lab pick): Deck mstats or mgg, Advice per the generated `malelab_advice_keys` (mstats, sotm),
  Tuned malelab, Play style strategist. Each badge has one short hover text ABOVE it ("Deck: a top-ranked list from
  malediction.gg", "Advice: Seekers of the Malediction videos", ...). A tooltip shows only when DECLARED in the XML
  (one written at run time never showed, live), so every (group, badge) is its own element with a fixed text. The
  icons themselves carry no popup; a list's title and author stay on the half's source line. The second label
  lines are short enough for the label box ("from a top-ranked list", "same as Stats list").
- **Clear bands, and a link from the row to its icon** (owner, rounds 6-8, after the live captures: the rows
  overlapped, then a light band read as a slab). Top to bottom: the labels (two 15 px lines in a 44 px box), 16 px,
  the frame round the badge row (5 px round the 36 px row), the count line, the wall (its bottom stays above READY;
  its cards are a little smaller). The link is six plain panels that take no pointer (`DecksUI.LINK_PARTS`,
  `DecksUI.link_rects`): a dark grey, slightly visible band behind the row (`#10101266`), a 2 px darker frame round
  the whole row (`#0A0A0BA0`) and a line of the same stroke from just under the chosen icon's label text down to the
  frame. While the pointer is over the badge row the frame and the line grow to 3 px and turn light grey
  (`#B4B4B8D0`; `onDecksLinkHover_<Red|Blue>` / `onDecksLinkHoverEnd_<Red|Blue>`). With Custom picked the frame and
  line stay, round the link row. There is no tab and no switch between looks.
- **Every half opens on the option we recommend** (owner, 2026-12-29: "so player uses the one we want, but still
  can switch"; "we want to encourage players to play with best decks"). `DecksUI.DEFAULT_ORDER`: the first
  available of Male Lab pick, Malediction Stats, Official Box Deck on a player's and a scripted bot's half (a Male
  Lab pick greyed as the same cards opens on the Malediction Stats list, which is that deck); Strategist (Male Lab
  pick), Strategist (Malediction Stats), Base on the Hard half. One fixed order for all Seekers, from the pooled
  AI vs AI results, not a win rate per Seeker. Nothing is locked: any other icon can be clicked. A driver that
  confirms the screen without choosing (`onConfirmDecks()`) now plays these decks; one that needs the box deck
  calls `DecksUI.choose(side, "official")` first.
- **Credits come from the data.** `scripts/gen_deck_lists.py` maps COMMUNITY_PLAN.json's source files to creator
  keys (`mstats`, `sotm`) in one table and fails on a file it cannot map; it writes each Seeker's
  `malelab_advice_keys` and each list's `credit` into `lua/data/deck_lists.lua`. Never a file name on screen.
- **The same deck twice is one option, on a deck half only.** On a player's or a bot's half the Male Lab pick is
  greyed ("same as Malediction Stats list") while its cards are the Malediction Stats list's, by cards, so it comes
  back the day our tuning changes a card; on the Hard half both Strategists stay, as their advice differs.
- **Male Lab pick, in place of Top ranked.** Male Lab is the owner's channel. Its deck option is the best
  community deck per Seeker (`malelab_decks.json`, one table read by both the mod's generated data and the
  connector), shown with the channel's icon. Start: the Seeker's first Malediction Stats list where there is one
  (six Seekers: +9.0 mean margin over the box deck in 24 AI vs AI games, all Seekers pooled), else its top-ranked
  malediction.gg list. Tuned continuously on AI vs AI games. The top-ranked lists stay in the data for the Deck Workshop's counter pick, whose
  column still shows "Top ranked".
- **The Hard styles: Base, Strategist (Malediction Stats), Strategist (Male Lab pick)**, each an icon with its picture
  above a two-line label (no pills). Both Strategists play WITH the Strategist (game plan, lookups, notes) as the
  measured `community_plan_deck` arm did: Male Lab with the Male Lab pick and our community advice (the mixed
  community files), Malediction Stats with their first list and only their guidelines (the `*_MSTATS.*` files, each
  falling back to its community file while missing). The box-deck Strategist and the Top ranked style left the
  menu.
- **Wire names**: `official` (Base), `malelab`, `mstats`. An older mod's `mstats` (with its community deck) now gets
  the Strategist (Malediction Stats) on the same list; an older mod's `strategist` keeps its meaning (box deck,
  plan and lookups). A new mod's `malelab` on an older connector is refused with a 400 and plays Base.
- **No Seeker is barer than its Base seat.** Malediction Stats' authors assume the reader knows the game, so where
  their guidance is thin or absent the Strategist seat still reads everything a Base seat reads: the Base handbook
  (less the five passages the content set's swaps replace) and the Seeker's Base deck guide (less only the lines on
  box cards the played list does not hold, S350), with the advice stacked on top. Tested for all twelve Seekers.
- **A "Malediction Stats" list we built from their guide is fine** (Nar'Tak's `guide-built`: their guide prints no
  full list; its credit reads "Built from the card choices in the Malediction Stats Nar'Tak guide (the guide prints
  no full list)"). Every other Malediction Stats list is published by them.
- **Nar'Tak's timing serves the guide's goal, in both sets** (owner: "I would correct it in both, probably we take
  it too strictly in theirs"). AI-vs-AI games showed the agent holding her back to round 3 and missing the round-2
  kill. The guide (article and deep-dive video) plans to win by round 3; her timing line now leads with that goal:
  round 3 at the latest, round 2 when a kill is lined up for her, the caution only for an early deploy with no kill
  lined up (COMMUNITY_PLAN.json / MSTATS_PLAN.json `seeker_timing`, DECKS_COMMUNITY.md / DECKS_MSTATS.md).
- **No comparison run of the two Strategists** (owner, 2026-12-29): the eval arm `mstats_plan_deck` stays in the
  harness but is not run.

## Hard on a built counter (2026-12-29, S409)

The owner's decision of 2026-12-29 (approved design). His words: "it needs to be strategist with additional
instructions that ensure that the specific changes introduced by the deck building agent to counter given deck are
actually executed if available, so there is clear connection between how counter is constructed and how its leveraged
during play later on"; and on the reminders: "it could be displayed only when it enters bots hand to remind it".
Code: `scripts/agent_bridge/workshop.py` (`uses`), `core.counter_of` / `counter_brief_lines` / `Core._counter_lines`,
`http_adapter._r_setup`, `lua/decks_ui.lua` `DecksUI.counter_style`, `lua/analyser_ui.lua`, `lua/workshop_play.lua`,
`lua/agent_link.lua` (`AL._counter_into`); specs `spec/s409_hard_counter_spec.lua`,
`scripts/agent_bridge/tests/test_s409_counter.py`.

- **The building agent states a use for every change.** The Workshop answer's `counter` has `uses`: one line (at
  most 140 characters, the mod-safe text of the other fields) for EVERY card the counter adds, that is holds more
  copies of than its base candidate's list: when and how to use it against this player's deck, written as a
  suggestion. The connector refuses an answer that adds a card with no line (naming the cards) and one with a line for
  a card it does not add (refused, not dropped: a line for a card the agent did not choose would remind Hard of the
  wrong card); the usual three refusals apply. A counter that adds nothing needs none. The completeness check runs
  only once the list itself is legal (its own problems come first). Tonight's `request_text`, WORKSHOP_GUIDE.md (with
  its worked example) and the reply to the mod carry the field.
- **The mod keeps it with the built counter**: the reply's `uses` (read by `AgentLink._workshop_done_data`: a card of
  the counter's list, a line of at most 140 characters), the base candidate's kind and its NAME as the connector knows it
  (`based_name`, beside tonight's `based_kind` / `based_title`), whether that list is its Seeker's Male Lab pick
  (`based_pick`, by cards as the counter column's slots are), the use lines and the why-lines.
- **One table for the style** (`DecksUI.counter_style`), read by the Workshop's Play style badge
  (`AnalyserUI.hard_style`) and sent by the test game (`WorkshopPlay.preset_of` -> `DecksUI.preset`'s `style`):

  | Counter shown | Hard style sent | Deck sent |
  |---|---|---|
  | (a) ready-made Malediction Stats list | `mstats` | `{kind="community", name}` (unchanged) |
  | (b) ready-made top-ranked list, the Male Lab pick | `malelab` (was `official`) | `{kind="ranked", name}` |
  | (c) ready-made top-ranked list, not the pick | `official` (unchanged: no written plan) | `{kind="ranked", name}` |
  | (d) built on a Malediction Stats list | `mstats` (was `official`) | the built counter (below) |
  | (e) built on a top-ranked list, the pick | `malelab` (was `official`) | the built counter |
  | (e) built on a top-ranked list, not the pick | `strategist` (was `official`) | the built counter |

  A Malediction Stats list that is also the pick keeps `mstats` (the brief named only top-ranked picks). `strategist`
  is the S3 box-deck Strategist's switches (game plan, lessons, lookups, the tuned guide, no community content): a
  Seeker's Base advice is its floor, and the S407 "kept for an older mod" style is reused rather than a new one; the
  Male Lab style was not used for a list that is not the pick, as its label and advice name the pick.
- **The carrier is the existing `/setup`**: the deck gains, for a built counter only, `built = true`, `cards`
  {card = n}, `base` {kind, name}, `uses` {card = line} and `why` [line]; its `kind` / `name` stay "custom" / "Built
  counter". The connector notes the real list (`deck_switch`: the handbook's deck block, the plan's own list, the
  notes' lists; never the base list's cards) and answers `counter: true`. It refuses the whole counter (not noted,
  `counter: false`) when the Seeker is not one it knows, the list is not a deck (30 to 50 cards, whole copies of 1 to
  3) or any card name is not a deck card of the card data (`workshop.resolve_name`) or holds a control character (a
  line break could forge a line of the agent's reply). Compatibility both ways: an older mod sends no cards and plays
  as today (Base); an older connector drops the new fields and never says `counter`. Either way the mod posts `/setup`
  again with `official` and `{kind, name}` (today's message) and says once in chat why: with no `counter` field that
  the connector does not know the built counter (update it), with `counter: false` that it did not take this counter
  (the game is played without its brief). On a counter the style label names the advice only ("advice: ...", never
  "deck and advice") and the Strategist keeps its notes words. The save carries the counter as one JSON text (`setup_counter`), so a reload sends it
  again.
- **The COUNTER BRIEF** (`core.counter_brief_lines`): in the handbook's deck block after the list (so the agent can
  read it all game, and the style NOTICE tells it to read the handbook again) and once in the first decision reply:
  the list it was built from, the why-lines, each added card with its copies and the builder's line, the cards taken
  out. Its head says the lines are suggestions and that the board decides; nothing refuses or holds back an action.
- **A reminder once per arrival** (`Core._counter_lines`): when the copies in hand of a card with a use line go up
  (the opening hand after the seat's mulligan, a draw, a search), the next reply gets "COUNTER CARD IN HAND: <card>:
  <line> (the counter brief's note: a suggestion, the board decides)"; not again while it stays in hand; a second copy,
  or the card back after it left, reminds again. Nothing at the mulligan prompt or before it in setup. Its marks ride
  with the plan's state (`Core.PLAN_STATE`): a re-pairing in the same game repeats nothing, a new game starts again; a
  connector restarted mid-game shows the brief again and reminds of the cards in hand then, once. Known limit: the
  count is per reply, so a reminded card played and another copy drawn between two replies (the same count in hand)
  reminds nothing.
- **Play vs Normal is unchanged**: the bot's half reads no style and no counter.

## Hard faults from the built-counter game (2026-12-30, S411)

The Hard agent's seven reports from the first live game on a built counter (Blue Thundersteps against the bot's
Sigrith). Each was checked against the code first; all seven were real. Specs `spec/s411_hard_faults_spec.lua`,
`spec/s411_bot_answer_spec.lua`, `scripts/agent_bridge/tests/test_s411_hard_faults.py`; every new test was seen red
with its fix broken on a copy of the tree.

- **A use line never stands alone** (`core.counter_card_text`, `counter_note_text`). The builder's line for Nature's
  Wrath spoke of units "close together"; the card hits the units on one terrain piece. The COUNTER BRIEF and the
  COUNTER CARD IN HAND reminder now give the card's printed text first (`CARD TEXT: "..."`, cut at 260 characters; a
  unit with no text of its own: its type, cost and skills), then `BUILDER'S NOTE: ...`, and say the card text rules
  where they disagree. No check refuses a line on its wording. WORKSHOP_GUIDE.md and the request text tell the
  builder that a use line is written for the agent who PLAYS the deck, speaks of the opponent as "they" / "their",
  agrees with the card's text and names its real condition (targets, range, terrain piece or husk, timing).
- **The brief names its reader.** The `why` lines are written to the player; the brief now labels them "what the
  builder told the PLAYER about the player's own deck (there "you" and "your" mean your opponent)". The plan material
  keeps the enemy list hidden as before, and its sentence says why the brief is no contradiction: the list is not
  shown to the seat; the brief was written in the Deck Workshop by the agent that read the deck the player showed
  there.
- **The terrain pick says who stands where** (`AB.terrain_occupants_text`). A spell slot whose options are terrain
  pieces (Nature's Wrath today; any slot whose option value is a terrain piece's guid) gives each option "on this
  piece: enemy E3 Knight of Astaris hp 12; yours M1 ... hp 16" or "on this piece: no unit", by
  `Terrain.is_on_terrain`, the predicate the resolver picks its victims with.
- **The trigger-order rows are ASCII, and the order matches whatever the separator.** The engine labels a trigger
  "Regeneration — Bloodfrenzy Berserker" (an em dash). The game's row reached the agent as "Regeneration ?
  Bloodfrenzy Berserker [M1]": the trail of the connector (Python strings) already held a plain "?", so the
  character was lost between the mod and the connector, in the snapshot's trip (TTS's `WebRequest.custom` body, by
  every sign), not in the test tooling. `Orders.trigger_key` then never matched 'trigger order regeneration first',
  which is why that order did not apply. Fixed on both sides: the view rebuilds the row as "<ability> - <unit's
  card>" from the unit it names (`AB.trigger_row_label`, also for a label that arrives with a "?"), the heal-only
  order test reads the "?" form too, and `Orders.trigger_key` (also used by the rule that answers an order when every
  other trigger is declined) splits at any one-character separator (dash, en or em dash, "?", U+FFFD, "--") and at a
  bracketed code. The cause itself is fixed in the mod's escapers (the last bullet of this section).
- **A Relentless Surge prompt that opens nothing is declined, as the handbook says.** The connector also kept a
  straight-line husk band (S402) that woke the seat at husks its own moves reach (R1 of that game: M3, two moves from
  husk_1). The band is gone; the husk fact is the game side's now (`AB.surge_husks`): an open husk the unit's two
  moves do not bring into claim range and the 3" move does (claim or deny), by the route search husk_reach uses, adds
  "its 3" move brings husk_N into claim range this round, to claim or to deny, ..." to the INFO, and an INFO with that
  tail is not the "nothing" sentence the default declines.
- **The bot's answer for the seat is in EVENTS.** When the mirror cannot build a decision, the built-in bot answers it
  and the agent's next reply says "the built-in bot took a decision of your seat ...; what it did is in EVENTS". The
  seat's own answers are left out of its journal lines, so nothing showed. The view now notes the bot's answer to
  that one decision (`Bot.remote_bot_once`'s) as a private line of that seat (`AV.note_bot_answer`): "the built-in
  bot answered this decision of yours (<type>): <answer>", once, before any of `AV.on_decision`'s early returns. The
  game's decision was one the snapshot could not ship (`Phases._deferred_walks`, during a move).

- **The lost dash, found and fixed (checked live).** A long dash sent by `WebRequest.custom` arrives intact. The
  loss was in the mod's own escapers (`AgentSnapshot.esc`, the view's `json_esc`): in TTS a character past Latin-1
  matches `%c` and reads as byte 63, so it left as `\u003f`. They now escape true control characters only. On the
  old build `esc` of a dash gave 8 characters with `u003f`; on the new build it gives the 3 characters back.

## Deck Workshop review rounds (2026-12-30, S412 and S414)

The owner reviewed a recording of the Workshop ("the UI is way too clunky", "Less text on initial UI is better, then
we invite user to explore the UI and press around, and not overwhelm with text").

- **Counter column.** Its rows stand apart from named constants (`A.counter_blocks`): the Seeker header, the list
  icons with their labels, the badge row, WHY THIS COUNTER, the count line, the wall, the status line. The rows sit
  24 px lower under the header than in round one. The room came from the why box: three lines show and the rest
  scrolls. The counter's wall shows 4 rows (28 cards; your deck's wall keeps 35).
- **Built counter is the default choice.** Once the agent is asked, the column's choice is the Built counter. Until
  it comes, the column says "The agent is building your counter. Wait, or pick a ready-made list above." and Play vs
  Hard is refused with a reason. A ready-made list picked meanwhile stays picked. A refusal, a failure, an answer
  with no usable counter, or no pairing: the best ready-made list, with one line on the status line.
- **FINDINGS.** The analysis column's stats lines and text blocks went. One row of icons: the deck's computed
  strengths (caption "strong"), its openings ("weak"), then the agent ("AI analysis"). A press shows that finding's
  text in one small scrolling box; a second press hides it. Nothing is selected on a new deck ("Press an icon to see
  what we found."). Hover texts sit above the icons and are declared per label, because a tooltip written at run time
  never shows. The agent's icon pulses while it reads and selects itself when its answer arrives and nothing else is
  selected. The pictures come from one table, `A.FINDING_ICONS` ("+" and "!" for now). The analysis sent to the agent
  is unchanged.
- **SUGGESTED CHANGES** is its own section: one row a swap, a red "-" mark with the card that goes, an arrow, a green
  "+" mark with the card that comes, and Apply changes under it.
- **One test game.** The Workshop has Play vs Hard (agent) only (owner: "Deck Workshop requires the hard bot
  connection anyway"). The other buttons keep their numbers (`A.ACTION_IDS` = 2, 3, 4).
- **No Decks screen after Play vs Hard.** It runs the Decks screen's own confirm at once with the preset marked
  automatic; the loading bar shows and START THE GAME is pressed for the player. A failed confirm shows the Decks
  screen with its reason. The menu's route to the Decks screen is unchanged.
- **Edit this counter** opens the existing builder over the counter column (Seeker fixed; USE AS COUNTER / Cancel).
  The result is the built counter marked `edited` ("Built counter, edited by you", badge "YOU"); it keeps its base
  list and the use lines of cards still in it. Editing is locked while the agent works on the counter. The agent's
  new counter always replaces the built one, an edited one included; the next request names the cards the player
  added and removed (`counter_edits`), and the guide tells the builder to keep those that fit its plan and say which.
  "Build another counter" asks nothing of the agent, so it does not lock editing.

## Plan wait (2026-12-30, S413)

- **No "Switch to Normal / Keep waiting" popup on the planning step while the link is paired** (owner: "we want the
  agent to plan, thats the whole point"; "We can offer it as small greyed out button in bottom right corner as a way
  out"). At the popup's time (90 s) a strip under the prompt bar reads "The agent is planning the game. This is its
  longest step; play starts as soon as it is done.", with a small grey "Switch to Normal" (the popup's own handler).
  A lost link or no pairing keeps the popup. Every other wait keeps its popup and timing.
- **The setup plan is not started during loading** (owner asked, then: "leave it"). The engine knows both decks only
  at Start, and the step is the pending decision, which `setup_ready` holds at the end of loading. The way to do it,
  if wanted later, is on the connector: `/setup` carries Red's Seeker and public list, and the agent writes the plan
  from that. It saves at most the load time.

## Deck Workshop and Decks screen, second review (2026-12-30 and 2026-12-31, S415 to S422)

The owner's review rounds before the shorts were recorded. Each item is the owner's decision.

- **Full walls (S415).** Both Workshop walls show every distinct card of their deck and scroll when it does not
  fit ("We have to show full deck").
- **Nothing is analysed until asked (S416).** A loaded deck shows empty analysis and counter columns and one button,
  "Analyse deck & build counter". After a change to your deck, the old analysis and counter sit under a cover with
  "Keep this counter" and "Analyse the new deck".
- **Waiting parts shine (S417).** While the agent works, a light band crosses each waiting element from its left
  edge to its right edge. The earlier pulse went.
- **We recommend lists, we do not claim them (S418, S421).** The deck contents are the authors'; only the Hard
  opponent's play style is ours. So the option reads "Recommended" everywhere (not "Male Lab pick", "we didnt pick
  it, its just a deck we recommend"), its icon is the SOURCE's mark with our mark small at the corner, and its
  second line names the source ("Malediction Stats list" / "top-ranked list").
- **Hard: deck and play style are chosen apart (S419).** The Hard half has "OPPONENT DECK" (box deck, Malediction
  Stats, Recommended) and "PLAY STYLE" (Base, Strategist), the recommended pair picked when the half opens. The
  Strategist needs notes for the deck: with the box deck it is greyed and the style is Base. The Workshop's counter
  column has the same two-way style choice; a built counter with Base says so in one line.
- **Base on a list (S421).** Base with a list that is not the box deck tells the agent which list it plays; the
  list is in its handbook, without our notes.
- **The Workshop works without the connector (S420).** The menu card asks first: "Pair with Claude" or "Continue
  without". Unpaired, everything the mod computes works (findings, ready-made lists, the test game against the
  Normal bot); only the AI analysis icon and the built counter say what they need, with one button "Pair with
  Claude for AI analysis". No text says "unlock" and nothing implies a subscription is required ("we don't want to
  block available info just because user has no claude").
- **Workshop ready-made lists (S421).** Each slot keeps its own source icon and name. The slot that scores best
  against your deck is marked "best vs your deck" and is the one the unpaired column opens on. The built counter
  still starts from the best-scoring list the scorer finds (the agent picks among its top three).
- **One permission visit (S422).** Pairing for the Workshop sends the deck builder's check first, so Tabletop
  Simulator's Permissions panel holds both requests (the connector on this computer, malediction.gg for deck links)
  and the waiting card names both. A Hard game's pairing asks for the connector only. Online the host's line says
  "for both addresses" as well (S424, checked in a forced online state with one player).
- **Button names.** "Play vs Hard Bot (agent)" and "Play vs Normal Bot".
- **No automatic start.** Both routes end on START THE GAME; nothing starts the game for the player.
- **Later, before the release:** test games for every deck and play style option give the win rates; the best
  option then carries our mark (docs/TODO.md, item 4).

Code: `lua/analyser_ui.lua`, `lua/decks_ui.lua`, `lua/agent_link.lua`, `lua/workshop_counter.lua`,
`scripts/agent_bridge/core.py`. Specs: `spec/s415_*` to `spec/s422_*`,
`scripts/agent_bridge/tests/test_s421_base_on_a_list.py`.

Checked live (2026-12-31, real mouse, four recorded routes): the Hard route with the split half to START THE GAME;
the paired Workshop from a clean permission state (one card, two requests, both allowed, no second card) through
analysis, the counter, both styles, to START THE GAME; the unpaired Workshop to START THE GAME against Normal; the
Normal route through the Decks screen. Not checked live: the online form of the two-address card, pairing from
inside the Workshop with an edited counter kept, and a Hard game played with Base.

## The loading bar waits for the game's own loading (2026-12-31, S423)

The owner saw START THE GAME under Tabletop Simulator's own percentage still running ("shouldn't our progress bar
wait for the TTS own loading to finish?"). The bar used to fill when both deck boxes had unpacked; the game was
still loading the pictures and models of the objects just spawned.

- After the unpack the bar holds at 95% with "Loading card pictures and models...". The mod reads each object's
  `loading_custom` and `spawning` four times a second (`Loading.assets_busy`). When none has been loading for four
  seconds the bar fills and `setup_ready` is raised (`Loading.when_assets_ready`).
- Nothing loading at the first look: as before, no wait.
- After 30 seconds it goes on anyway: a dead picture address must never block a game.
- Both routes that raise `setup_ready` after an unpack wait (the Decks screen, the older Seeker confirm). Their
  failsafes, the Deck Importer path, the retry after a failed deck scan and the reload path do not.
- Why four seconds (live, one PC, pictures cached): the game's indicator stayed on screen 2.1 to 3.7 s after the
  last object stopped loading. With 0.5 s the Start button showed under a 96% indicator, with 3 s under 99% for
  one frame, with 4 s never (24 frames). The game releases the objects' physics at that same moment.
- Cost: the Start button comes about 5 s later than before on that PC (13.5 s after READY, was 8.1 s).
- Not measured: the tail on a slower PC or a first download. `UI.loading` is no signal (false throughout).

Code: `lua/loading.lua`, `lua/setup.lua`. Spec: `spec/s423_loading_waits_spec.lua`.

## Permission notice (2026-12-30, S410)

The owner, 2026-12-30: "do we somehow notify user they have a permission to grant and why its requested? It should
be transparent" and "Can't we automatically detect its pending and make the UI smaller and ask them to approve it
(and give reason why its asked)? Like it is when loading custom deck". Tabletop Simulator 2.0 holds a mod's first
request to an address until the host clicks "Allow for This Mod" in the game's Permissions panel (bottom left, drawn
UNDER the mod's XmlUI); the callback does not run meanwhile, and the mod cannot read the permission. Code:
`lua/deck_build.lua` (`DeckBuild.probe`, `host_of`, `host_answered`, `host_pending`, `mark_answered`,
`answer_listeners`), `lua/decks_ui.lua` (`_probe_open`, `_on_host_answer`, `_arm_timeout`, `wait_note`, the card's
texts), `lua/analyser_ui.lua` (the same), `lua/agent_link.lua` (`host_ok`, `_host_answered`, `_arm_pair_timeout`, the
card's texts), `lua/ui.lua` (the pairing panel's line); spec `spec/s410_permission_notice_spec.lua`.

- **Detected early by a probe.** No answer after 1.5 s (was 3 s, and only after a LOAD or a Pair) reads as "the
  permission is pending"; any answer, an error or a 404 included, proves the address allowed for the rest of the load
  (session memory, never saved; one probe per address per load). The connector: the pairing panel's own `/pair_request`
  is the probe (it sends only the protocol number and asks the connector for a fresh code in the agent's chat); every
  reply from 127.0.0.1 in any link generation counts. malediction.gg: one GET to the deck API with no deck code
  (`https://malediction.gg/wp-json/malediction/v1/deck`) when a link import opens: Custom picked on a human half of the
  Decks screen, the Deck Workshop opened (it opens on its link import) or switched back to it; a LOAD sends it too if
  none went yet. The real LOAD's own answer also counts.
- **While pending: the small wait card with the reason**, the same card everywhere (`DecksUI.wait_card_xml`, now
  260 px high for a four-line note). Title "Permission needed". Line: "Open Permissions (bottom left) and click Allow
  for This Mod." Owner, same day: "Drop the host": only in an online game does the line start "The host: open
  Permissions ...", decided each time a card is shown by one rule for all three cards (`DecksUI.wait_line`: more
  than one player connected, `Player.getPlayers()`, or a table already found online, `State.hot_seat == false`).
  Note, connector: "Tabletop Simulator asks before a mod first connects to an address. This connection goes to the
  connector on this computer (127.0.0.1) only: the pairing code, then the game as the agent's seat sees it and, in
  the Deck Workshop, your deck's card list." Note, malediction.gg: "... goes to malediction.gg (the official deck
  builder) only: one check that sends nothing, then the deck link you paste, to read that deck's card list. Nothing
  else is sent." A LOAD of a link to another address (the LOAD reads any http(s) link) names that address instead.
  "Once per loaded save" was not written: the permission was measured kept across reloads of the same save.
- **It goes on by itself.** The answer takes the card down and the screen comes back. A Pair pressed meanwhile pairs
  when its own held answer comes. A LOAD pressed meanwhile loads when its held answer comes: while the permission is
  pending no timeout counts (the old dead end: 20 s, a line telling the player to press LOAD again); the 20 s start
  when the address answers, and a timeout after that is a real failure ("The deck builder did not answer in 20 s.
  Check the link and your connection, then press LOAD again."; the pairing's "No answer from the connector: check it
  is running, then Pair again"). Chosen over a retry: the held request is the one that completes, so nothing is sent
  twice.
- **An allowed address never shows the card**: a slow answer from it is no permission matter (the status line says
  "Reading the deck..." until the reply or the timeout).
- **Back** keeps its behaviour; on a probe card it also puts that card away until the screen is opened again (a
  LOAD's card still shows). A new LOAD while pending takes the card over. Timers are generation-guarded (a close, a
  reset or a reopen makes an older one do nothing); nothing repeats.
- **The pairing panel says it before anything is asked**: an always-visible line under its instruction, "Tabletop
  Simulator may ask you to allow this connection (Permissions, bottom left). It goes only to the connector on this
  computer, for the agent." (the panel is 40 px taller: 340 / 645); the help's first step is kept.

## The Decks screen, the Start button and the Deck Analyser (2026-12-27)

The owner's design, confirmed 2026-12-27. Code: `lua/decks_ui.lua`, `lua/deck_build.lua`, `lua/analyser_ui.lua`,
`Setup.open_decks` / `Setup.confirm_decks` in `lua/setup.lua`; specs s350 to s354; driver in
`docs/dev/driving_the_game.md` Step 0.

- **The flow, in every game mode** (play a friend hot seat or online, Easy, Normal, Hard): pick Seekers, then the
  DECKS screen, then a loading bar on the same menu card, then one big START THE GAME button. Lessons and the
  tutorial skip the Decks screen (`Setup.decks_screen_wanted`).
- **Loaded behind the bar, revealed by Start.** The board, the HUD's values and the pile labels are loaded while the
  bar shows; Start reveals them (`Setup.reveal_board`). The small `setup_ready` prompt on the HUD is not painted in
  this flow; the decision stays, and the big button answers it. Online either player may press Start: a colour
  that is neither seat's (a spectator) is refused. No bot or agent reveals the board for a human: the decision
  belongs to Red unless only Red is a bot seat (`State.setup_ready_owner`).
- **Layout: a half per side.** Each half: the Seeker's portrait and name; round icons with a small label under
  each (Official / Malediction Stats / Top ranked / Custom; four since 2026-12-28, see below; since 2026-12-29 Official
  Box Deck / Malediction Stats / Male Lab pick / Custom, see the S407 entry above); a wall of card
  pictures with a count on each (the pointer on a card enlarges it; a coloured bottom edge by card type); a READY
  button. A player clicks only in their own half (hot
  seat: anyone). A greyed icon means there is no list for that Seeker.
- **Against Hard** the opponent's half shows STYLE icons instead: Official (the box deck, plays from the
  board), Strategist (experimental: plan, lookups and notes, box deck), Malediction Stats powered (their deck and
  their strategy), and since 2026-12-28 Top ranked (the top-ranked deck with the Official advice); since 2026-12-29
  Base / Strategist (Malediction Stats) / Strategist (Male Lab pick), see the S407 entry above. The style goes
  to the connector in a new mod-to-connector message sent at READY (not in `/hello`, which leaves at pairing, before
  the Seekers are picked); an older connector ignores it.
- **Against Easy / Normal** the bot's half shows its deck, and the human may pick Official, Malediction Stats or
  Top ranked for the bot too (no Custom).
- **Custom** is a deck imported from a deck-builder link inside the half. The mod's own DECK IMPORTER button and the
  custom-deck tile on the Seeker panel are removed from the engine flow (an old driver's `none` seat still takes
  the old path). If the imported deck's Seeker differs from the one picked, the half switches to the deck's Seeker
  (this is also how a Seeker with no box tile, such as Kar-Mamok, is played); picking Official or Malediction Stats
  afterwards brings the picked Seeker back. A custom deck's wall is visible only to its owner online; box and
  community lists are public.
- **The Strategist stays the choice for community decks, for every Seeker (owner, 2026-12-29).** In the three
  24-game arms (`docs/dev/community_content_test_plan.md`) the Strategist with the Malediction Stats list had the
  highest margin (+17.25, 17 of 24) against the list alone (+9.00, 16 of 24) and the top-ranked list alone (+8.46,
  16 of 24); the intervals overlap. Nar'Tak is no exception although her results are the weakest (even with a
  community list, 4 of 18 on the box deck): she keeps the Strategist like the others, and it is tuned later.
- **The Deck Workshop** (the code's "Deck Analyser"; renamed for players 2026-12-28): a main menu card, then the
  connector pairing, then one screen in three columns: your deck | analysis | counter deck. For solo play against
  the bot or the agent, not online. Updated 2026-12-29 (S395) to what the screen does now:
  - **Your deck** comes two ways, side by side: *Import by link* (a malediction.gg link; the wall of the deck in use,
    and *Edit this deck*, which opens the builder with that list) and *Build here*. The builder: a row of the twelve
    Seekers (a pick sets the pool; switching Seeker keeps only the cards the new Seeker may play and says how many
    copies left), then a row per rank (basic, elite, unique) of small card tiles with copy counts and ONE "+"
    outline after the row's last card, which moves right as the row fills and goes when the row can take no more.
    Rows wrap to more lines; 50 tile slots are shared by the rows (a deck holds 50 cards, so 50 different cards at
    most), so a row's limit is the pool's and the deck's, never the screen's. A "+" shows that rank's pool in the
    middle column; a click on a pool card adds a copy (a refusal says why on the builder's line; a right click
    takes one out), the card's magnifier shows it full size, a click on a tile takes one copy out. USE THIS DECK is
    live only when the deck is legal; it makes the list your deck in the same shape as an import (every card the
    builder offers has a card-face row, so a built deck is built on the table as an imported one is).
  - **The builder's rules** (`lua/workshop_build.lua`): 30 to 50 deck cards, copies by rank (3 / 2 / 1), and the
    faction rule of the rules' section 18: a card with a sigil only for a Seeker who bears it, a card with no sigil
    for anyone. The sigils come from `data/seeker_sigils.json` (through `lua/data/workshop_data.lua`), which is
    partly inferred from the shipped lists: it may hide a legal card, never allows an illegal one. An imported deck
    is still taken by the Decks screen's check; one that breaks the faction rule shows the reason and cannot be
    played in a test game until it is edited.
  - **Analysis**, deterministic (`lua/workshop_analysis.lua`): cards by type, the echo curve, up to eight short lines
    (ranks, units' average cost, most copies by effect, traits), two lines on what the deck does well and two on
    where it is open (from the counter rules). The agent's view is kept apart: its comment and its suggested changes
    show "No agent comment yet." / "No suggested changes yet." until the link stage gives them; its own well / open
    lines then replace ours (marked "the agent"). *Apply changes* makes the agent's changes when the result is
    legal, else says why.
  - **Counter deck** (`lua/workshop_counter.lua`): every community and top-ranked list of every other Seeker is
    scored 0.4 x the Seeker's record against yours ((wins + 10) / (games + 20) from Malediction Stats' matchups,
    0.5 without one) + 0.3 x the list's own record (the lower bound of its win rate over its games) + 0.3 x how well
    it meets the counter rules your deck triggers; ties go to the list with more games. The column shows the best
    one with its source line and up to three "why" lines; *Build another counter* shows the next (and says which of
    how many). Icons: *Built counter* (greyed with "not built yet" until the agent builds one), *Malediction Stats*
    and *Top ranked* (the candidate Seeker's two lists; greyed where it has none, or where the two are one list).
  - **The counter column's look (owner, 2026-12-29).** Header words over the icon row: TUNED TO YOUR DECK over the
    Built counter, READY-MADE LISTS over the two lists. The *Built counter* shows the Strategist picture (the brain
    in a card, `engineMenu_badge_strategist`; the old "C" when the asset is not known); its second line is "made for
    your deck", "for your previous list" (a counter kept across a change of your deck: it stays, and stays picked,
    until the agent's next counter replaces it; it goes only when its Seeker is now yours) or "not built yet". Slot 2
    is the candidate Seeker's Malediction Stats list, slot 3 its top-ranked malediction.gg list, each shown by its
    source (the Malediction Stats logo; the malediction.gg mark, the Workshop's own icon `counter_mgg`) with "ready-
    made list", or, where that list IS the Seeker's Male Lab pick (by cards; where both are, the Malediction Stats
    one), by the Male Lab icon with "from Malediction Stats" / "from a top-ranked list". Greyed as before ("no list
    yet"; "same as Stats list"). The candidate pool, the choices (`community` / `ranked`) and what the test game and
    the connector are sent are unchanged.
  - **While the agent is building** (a Workshop request asked and not yet answered, refused or failed; a cancel, a
    close or a new deck ends it) the Built counter's picture pulses (100, 106, 112, 106% of its size, a step every
    0.35 s; one timer at most, a timer of an older pulse paints nothing; only its picture's size and offset are
    written) and its line says "agent is building..." ("agent is updating..." while a counter is shown, which stays
    clickable). Not paired: nothing pulses.
  - **The badge row replaces text.** Under the icons a row of the Decks screen's badges, with their own hover texts:
    *Deck* (Malediction Stats, or malediction.gg; the built counter: the list it started from), *Tuned* (Male Lab on
    the Male Lab pick; the Strategist art, "Adapted to your deck by the agent", on the built counter, stale or not),
    *Play style* (how Hard plays the deck in a test game, "Hard plays it as: ..."). The source line and the hint's
    words went: the line under the column title is the list's readable title only ("Built from <list>" for the built
    counter, "Built by the agent" when the agent named no candidate). "Counter k of n" moved to the badge row's
    right, Build another counter beside WHY THIS COUNTER; the wall did not move. **The style Hard is sent**: since
    S409 `DecksUI.counter_style` (see "Hard on a built counter" above; was `DecksUI.PRESET_STYLE` by the counter's kind:
    a Malediction Stats list: Strategist (Malediction Stats); a top-ranked list, the Male Lab pick or not: Base; the
    built counter: Base).
  - **Play vs Normal** and **Play vs Hard (agent)** start a test game of your deck against the counter shown; both
    are greyed, with the reason, until your deck is legal.
  - **The test game (S400, `lua/workshop_play.lua`).** Play vs Normal / Play vs Hard (agent) close the Workshop
    (its agent request is cancelled) and run the very start the main menu's Play vs Bot runs for that level: Normal
    = the menu's Normal button (the engine on, `Bot.setup_vs_bot(player, "hard")`, the Lua bot keyed `hard`); Hard =
    the menu's Hard button on the pairing the Workshop already made (`AgentLink.reuse_start`). Then both Seekers are
    picked and the Decks screen opens preset: Red your deck (a custom deck), Blue the counter shown (that very
    Malediction Stats or top-ranked list, or the agent's built counter as a custom deck on the bot's seat), both
    halves locked (no icon, style or link changes them) with the line "Deck Workshop test game". The player presses
    READY; the loading bar and START THE GAME follow as in any game. Nothing changes how a game from the menu starts
    or plays: an unpreset Decks screen behaves as before. Hard without a paired agent, or with the agent still
    attached to a game, is refused with the reason and the Workshop stays as it was.
  - **What the Hard agent is told of its deck.** (Superseded by S409, "Hard on a built counter" above: the built
    counter now goes with its list, base list, use lines and why-lines, to a Strategist; kept as the record of what it
    was.) At READY the connector gets the style and the deck as for any Hard
    game: a Malediction Stats counter as the `mstats` style with that list's name (the connector finds the list and
    its strategy by name, any of the Seeker's lists); a top-ranked counter as the Base style with `{kind="ranked",
    name}`; the built counter as the Base style with `{kind="custom", name="Built counter"}`. **Known gap:** the
    connector does not learn a built counter's cards through `/setup` (it carries kind and name only); the agent
    built that list in the Workshop itself, but in the game it reads its cards only through the game view, as it
    draws them. Sending the base list's name instead was refused here: the connector would then note the base
    list's cards, which differ from the deck played.
  - **The agent link on the screen (S400).** Asked on opening the Workshop with a deck in use and on every change of
    the deck in use (an import, USE THIS DECK, Apply changes; the builder's clicks never change it), 1.5 s after the
    last change, so a quick run of changes sends one request; the old request is cancelled at once and on closing.
    Its states fill the agent's line (a text too long for the short line shows in the agent's comment box while the
    agent has given no comment, never cut); its answer fills the agent's analysis and offers its counter as the
    Built counter (checked again; one that breaks a rule is not taken, and the counter column says why). Not paired:
    nothing is sent, the line says the agent's comment and counter need a paired agent, and everything else works.
  - **The counter reasons speak to the player (S400).** The rule texts (`COUNTER_RULES.json`) say "your" for the
    player's deck and "its" / "this deck's" for the counter, with `{mine}` and `{its}` for the two counts, and each
    fits the 90-character why line whole. A recorded Seeker-vs-Seeker figure is shown as a reason only when the
    counter's Seeker won at least half of at least 10 recorded games (the score uses the prior either way). "Heavy on
    <effect>" (what your deck does well) needs at least 2 copies and a lead of at least 2 over the typical shipped
    list.
  - **The Top ranked icon** draws its "#1" glyph until its picture is uploaded and registered (`MENU_ART` "ranked" in
    `lua/setup.lua`). (Owner, 2026-12-29: the Workshop no longer shows it; its slot 3 is the malediction.gg mark.)
  - **Fix round after the independent review (2026-12-29).**
    - *A card bearing two sigils needs a Seeker who bears both.* The card data records one faction per card; the
      printed Jonru's Collector bears Conclave and Legion (see "One faction per card" above), so
      `data/seeker_sigils.json` lists it under `_cards` with both, `WORKSHOP_DATA.card_faction` holds the list, and
      the builder, the connector's check (`workshop.py legal`, the card pool text) and the generator's check of the
      shipped lists all need every sigil. Jonru and Morrida may take it; Polinore, Londriel and Vorendal may not. No
      other card is documented as bearing two sigils.
    - *A Seeker pair recorded one way only* is read the other way as (games - wins, games) of that entry: every pair
      the data holds both ways adds up exactly so (the same games, seen from the two Seekers' pages).
    - *The counter column after a list icon* shows that list's own why-lines (`WorkshopCounter.why_of`) and no
      "Counter k of n"; the candidate's lines and place belong to its own list. A Malediction Stats list is named by
      its readable title ("Veloma oct 2026"), never its id.
    - *Closing the Workshop tells the connector.* Back, or a test game starting, posts `/workshop_cancel {req_id}`
      (token, no game id) for a request that was sent; the connector drops it and its news, and a game's `/hello`
      drops one still pending. The agent's `workshop request` then says there is no open request.
    - *Request ids are unique per Lua VM* (`w<n>-<tag of the VM token>`), and the connector keys a request by (vm,
      req_id), so a reloaded mod's first request is never the old "w1". The same request posted again (a retry after
      a stalled callback) keeps the current one and its answer. An answer whose reply cannot be built is refused,
      never "done" without a reply.
    - *A test game that fails after the Workshop closed* says why in chat ("[Workshop] The test game could not
      start: ..."); the Workshop comes back when the failure came before the table was set up (no new game epoch).
      A Hard start goes on to the Seekers only when the agent's game really started (a new game epoch, a game id on
      the link and the agent's flag on Blue).
    - *Smaller ones:* a LOAD still waited for when USE THIS DECK or Apply changes puts a deck in use is dropped (its
      late reply no longer replaces that deck); Apply changes keeps the deck's own "built here" or "imported"; the
      status lines are painted through the repaint's cache (no stale line after an icon); reopening the Workshop with
      the agent's answer for the deck in use still held does not ask the agent again.
    - *Open design question (behaviour unchanged):* "Edit this deck" replaces the builder's list with the deck in use
      without a word, so an unsaved build list is lost.
- **Technical choices (deliberate):** the deck lists reach Lua through a generated file (`scripts/gen_deck_lists.py`
  writes `lua/data/deck_lists.lua`: box lists from `data/card_effect_tags.json` `decks`, community lists with their
  source credit from `scripts/agent_bridge/community_decks.json`). `lua/data/card_spawn_db.lua` is no longer a
  debug module: it holds the card faces and ships in every build. A non-box deck is built by unpacking the Seeker's
  box as before, then replacing the box's 30-card deck by ONE deck made with `spawnObjectData` from the spawn DB
  (each card with its own GUID), then topping up the models; no network for community lists. A custom deck is
  fetched in engine code (`WebRequest`) and built the same way. `State.players[pk].deck_source` records `kind`
  (official / community / ranked / custom), `name` and `seeker`; it is saved and reset for a new game. The card wall
  is made of pre-declared slots repainted by `setAttribute`, never `setXml` or a custom-asset write at run time; the
  enlarged card has a panel per viewer colour, so one player's pointer is not shown to the other.
- **The fourth option, Top ranked (owner, 2026-12-28).** Each Seeker's top-ranked public list of the malediction.gg
  Play Network deck listing, read 2026-12-28 and kept in `scripts/agent_bridge/ranked_decks.json` (one list per
  Seeker, all twelve; main deck only; every card checked against the card data). The ranking rule: the win rate
  weighted by the number of games (the lower bound of the win-rate range; within 0.05 the list with more games
  wins), so a list with a high rate over few games does not beat a well-tested one. Where a Seeker has no
  well-tested list, the best there is (several lists rest on 3 to 7 games; the source line on the screen gives the
  rate and the game count). `scripts/gen_deck_lists.py` writes them into `lua/data/deck_lists.lua` as `ranked`,
  checked by the same rules as the community lists. The icon sits between Malediction Stats and Custom (a bot half:
  third of three); it plays the list as Malediction Stats plays its list (the wall, the count line, the source line,
  the Seeker coming back after a custom deck switched it). **Where the ranked list is the very list of the Seeker's
  first Malediction Stats one, the two are one option:** Top ranked is greyed there with "same as Stats list"
  (Griza, as read on 2026-12-28). Against Hard, Top ranked sends the connector the default style (`official`, the
  pill labelled Base) and the deck `{ kind = "ranked", name }`; the connector reads the deck from the game as it
  does any deck. The icon's picture is the custom UI asset `engineMenu_ranked` (`DecksUI.RANKED_ICON_URL`);
  until it is registered the icon draws "#1". Code: `lua/decks_ui.lua`, `lua/deck_build.lua`,
  `Setup.confirm_decks`; spec s394.
