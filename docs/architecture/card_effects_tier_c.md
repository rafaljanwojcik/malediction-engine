# Tier C — Custom Handler Mechanics

**~20% of all mechanics. Each needs its own handler function, but player interaction is limited to target selection or yes/no prompts.**

These mechanics don't fit neatly into parameterized templates. Each requires a short custom Lua function (typically 5-30 lines). They depend on the targeting subsystem for player interaction.

---

## AP-Cost Action Skills

These are activated abilities that cost AP. The unit must spend AP to use them, and the engine needs to present them as available actions alongside Move/Attack/Charge/Shift.

### Simple Target + Effect

| Skill | AP | Effect | Targeting Needed |
|-------|:--:|--------|-----------------|
| Heal 2/3 | 1 | Ally nearby or within RNG recovers 2/3 health. Once per ally per activation. Provokes retaliation. | Select ally within range |
| Battle Cry 1 | 1 | Nearby ally of same rank or lower performs attack or move. Once per ally per activation. | Select ally → select action type |
| Curse 3/4 | 1 | For each enemy within 6", their owner loses 1 echo (cap 3/4 per activation). Provokes retaliation. | No targeting (auto-AoE), but cap tracking needed |
| Pray 3/4 | 1 | For each other ally within 6", gain 1 echo (cap 3/4 per activation). Provokes retaliation. | No targeting (auto-AoE), cap tracking |
| Spell Focus 1 | 1 | Next spell this activation costs 1 fewer echo. | No targeting |
| Wild Strike 1 | 1 | Melee attack with -2 ACC. On hit, +2 damage. | Select melee target |

**Implementation notes**:
- Heal/Battle Cry need "once per ally per activation" tracking — a set of already-targeted allies, reset each activation
- Curse/Pray are auto-AoE with a per-activation cap counter
- Spell Focus sets a flag consumed by the next `on_spell_played`
- All AP-cost skills that "provoke retaliation" must trigger the retaliation flow before resolving

### Multi-Attack Actions

| Skill | AP | Effect | Targeting Needed |
|-------|:--:|--------|-----------------|
| Onslaught 1 | 2 | Up to 3 separate melee attacks | Select target for each (can be same or different) |
| Sweep 1 | 1 | 2 melee attacks at -2 ACC vs 2 different enemies | Select 2 different melee targets |
| Smite 1 | 2 | Melee attack with +2 ACC, +5 damage | Select melee target |
| Overwhelm 1 | 2 | Ranged attack. If defender rank ≤ own, exhaust defender. | Select ranged target |
| Bombardment 3 | 0 (free) | Ranged attack. On hit, 3 damage to each unit within 3" of defender. | Select ranged target (AoE auto-resolves) |

**Implementation notes**:
- Onslaught runs the attack flow 3 times sequentially, each with target selection
- Sweep forces 2 different targets — validation on second pick
- Bombardment's AoE triggers after the attack resolves (registered on its own `on_attack_resolved`)

### Utility Actions

| Skill | AP | Effect | Targeting Needed |
|-------|:--:|--------|-----------------|
| Teleport 1 | 2 | Place this unit anywhere on battlefield. Provokes retaliation. | Select destination point |
| Reforge 1 | 2 | Play item from discard to ally within 6" without echo. Provokes retaliation. | Browse discard → select item → select ally |
| Necromancy 1 | 2 | Play basic Fallen from discard, deploy nearby without echo. Provokes retaliation. | Browse discard → select unit → select position |
| Spell Recall 1 | 2 | Play basic/elite spell from any discard without echo. Banish after. | Browse discard(s) → select spell → resolve spell |
| Call Spellbound 1 | 2 | Search deck for Spellbound unit. Play+deploy within 6" or add to hand. Shuffle. Provokes retaliation. | Browse deck → select unit → choose deploy or hand → select position if deploy |
| Spirit Master 1 | 1 | Another Spirit ally within 6" performs melee attack using this unit's ACC/POW/abilities. | Select Spirit ally → select melee target |
| Swap Spellbound 1 | 0 (free) | Swap position with Spellbound ally within 10", ignoring obstacles. | Select Spellbound ally |

**Implementation notes**:
- Reforge/Necromancy/Spell Recall/Call Spellbound all involve browsing a card zone (discard or deck) — needs a card-browsing UI
- Spirit Master temporarily overrides the proxy unit's combat stats during the attack
- These are the most UI-heavy skills — each needs 2-3 sequential target selections

---

## Unique Passive Skills

These are always-on but have mechanics that don't fit simple templates.

| Skill | Effect | Implementation |
|-------|--------|----------------|
| Dual Spell 1 | If first channel played from hand, may play a second channel | Track `channels_played_this_activation` counter. If first was from hand, allow second. |
| Empower Spell 1 | During activation, spell damage +1 | Modifier on `on_damage_dealt` filtered to spell sources during this unit's activation |
| Empower Healing 1 | During activation, heals +1 | Modifier on heal amounts during this unit's activation |
| Spell Immunity 1 | May ignore spells that affect this unit | Prompt "Ignore [spell]? [Yes/No]" when spell targets this unit |
| Persist 1 | Survive lethal with 1 HP (once, by exhausting) | `on_damage_about_to_be_dealt` — if lethal and unit refreshed, prompt "Use Persist?" |
| Protection 1/2/3 | Absorb damage for nearby ally (1/2/3 times per activation) | `on_damage_about_to_be_dealt` to nearby ally — prompt "Absorb with [unit]?" |
| Overwatch 2 | When enemy moves nearby or in RNG, may exhaust to attack with +2 POW | `on_move_resolved` — if enemy ends near/in range and unit is refreshed, prompt |
| Distract 1 | When hit scored against self or nearby ally, may exhaust → hit becomes critical graze | `on_attack_resolved` — if hit, prompt "Use Distract?" |
| Frenzied 1 | Must activate before non-Frenzied allies. If unengaged, must charge if able. | Activation ordering constraint + forced action validation |
| Undying Will (legacy) | All Fallen allies gain Persist 1 | On legacy reveal, grant Persist 1 to all current/future Fallen allies |
| Fevered Surge (legacy) | Non-Seeker allies gain Spell Strike 1 (or +1 if already has it) | On legacy reveal, grant/upgrade Spell Strike on all non-Seeker allies |

**Implementation notes**:
- Protection is one of the most important skills (6 units have it) — needs good UX: highlight the protector, prompt clearly
- Overwatch/Distract involve exhausting the unit as a cost — must check refreshed state
- Frenzied is a constraint on the *activation order*, not on the action itself — needs to be enforced at the "choose which unit to activate" step

---

## Moderate Spells

These need per-card handlers but the interaction is manageable (1-2 target selections, straightforward resolution).

### Channel Spells — Action Grants

| Spell | Cost | Effect | Targeting |
|-------|:----:|--------|-----------|
| Adrenaline Rush | 3 | Ally performs 1AP action or ability | Select ally → select which 1AP action/ability |
| Unstoppable Rush | 4 | Ally performs up to 2AP action or ability | Select ally → select which action/ability |
| Trial of Stone | 2 | Ally performs melee attack. Defender retaliates. Highest damage dealer's owner draws. | Select ally → select target → resolve both attacks → compare |
| Rebounding Throw | 2 | Ally with item performs ranged attack +2 POW vs enemy within 6". Return item to hand after. | Select equipped ally → select target → attack → unequip item |
| Second Wind | 3 | If more enemies than allies on battlefield, refresh an ally | Count check → select ally → refresh it |

**Implementation notes**:
- Adrenaline/Unstoppable Rush grant actions outside normal activation — the engine must allow out-of-turn actions with AP limits
- Trial of Stone needs a damage comparison after two attacks resolve

### Channel Spells — Positioning

| Spell | Cost | Effect | Targeting |
|-------|:----:|--------|-----------|
| Telekinesis | 3 | Place unit within 5" of current position, ignoring obstacles | Select unit → select destination within 5" |
| Amblis Transposition | 4 | Swap positions of two units within 10" of each other | Select unit A → select unit B → validate distance → swap |
| Trample Through | 3 | Ally performs a shift through units, dealing 3 damage to each passed over | Select ally → select destination → calculate path → apply damage |

### Channel Spells — AoE Damage

| Spell | Cost | Effect | Targeting |
|-------|:----:|--------|-----------|
| Cataclysmic Blast | 4 | Deal 5 damage to all units within 3" of a point | Select point on battlefield → find units in range → apply damage |
| Heartstab Blast | 2 | Deal 3 damage to all units nearby an ally + push 2" away | Select ally → find nearby units → damage + push |
| Nature's Wrath | 2 | Deal 2 damage to all units on a terrain piece | Select terrain → find units on it → damage |
| Corpse Explosion | 2 | Deal 3 damage to all units within 3" of an ally. Ally is defeated. | Select ally → AoE damage → defeat ally |

**Implementation notes**:
- Cataclysmic Blast targets a *point*, not a unit — needs point-on-battlefield selection
- Heartstab Blast's push needs basic forced movement (push away from center)

### Channel Spells — Card Draw/Search

| Spell | Cost | Effect | Targeting |
|-------|:----:|--------|-----------|
| Convoke | 2 | Search deck for basic unit → add to hand → shuffle | Browse deck (filtered: basic units) → select → shuffle |
| Hunter's Sense | 2 | Look at top 3 → add 1 to hand → shuffle rest | Show 3 cards → player picks 1 |
| Rewrite Destiny | 2 | Look at top 2 → may put any on bottom → rest back on top | Show 2 cards → player chooses arrangement |
| Chaotic Bargain | 2 | Roll die: odd = discard+draw, even = draw 2 | Roll → apply result (no targeting) |
| Shatter | 2 | Deal 2 damage + destroy equipped item | Select enemy with item → damage → destroy item |

### Relic Abilities (Custom Handler)

| Relic | Effect | Implementation |
|-------|--------|----------------|
| Fang of the Damned | Once per activation: suffer 3 damage for free attack. Recover 5 on hit. | Track once-per-activation. Prompt "Use Fang?" → deal self damage → attack → conditional heal |
| Spelleater Mask | Once per activation: discard spell to recover 5 health | Prompt → browse hand (spells only) → discard → heal |
| Reaper's Edge | Non-Seeker enemies defeated by this unit are banished (not discarded) | `on_defeat` handler — redirect to banish instead of discard |
| Trapjaw Chain | Enemy becomes engaged by being pulled → 3 damage | `on_engage` handler with "pulled" source check |
| Helm of Wrath | Resistance 2 when health ≤ half HP | Conditional modifier (like Berserk pattern, but borderline Tier A/C) |

---

## Attachment Special Cases

Two attachments have conditional logic beyond simple skill grants:

| Attachment | Cost | Effect | Implementation |
|------------|:----:|--------|----------------|
| Great Shield | 1 | Grants Shield Wall 1. If unit already has Shield Wall, +1 level instead. | Check existing skills on equip. Merge or upgrade. |
| Umberland Lantern | 3 | Unit becomes Spirit. Elite or lower: gains Flying. Basic: also gains Phasing. | Check rank on equip. Apply conditional skill grants. |

---

## Total Count

| Category | Mechanics | Lines per Handler |
|----------|:---------:|:-----------------:|
| Simple target actions | 6 skills | 5-15 |
| Multi-attack actions | 5 skills | 10-20 |
| Utility actions | 7 skills | 15-30 |
| Unique passives | 11 skills | 5-20 |
| Moderate channel spells | ~20 spells | 10-25 |
| Custom relic abilities | 5 relics | 5-15 |
| Special attachments | 2 | 5-10 |
| **Total** | **~56 mechanics** | **5-30 each** |
