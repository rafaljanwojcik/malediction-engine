# Tier B — Pattern-Based Mechanics

**~25% of all mechanics. A handful of generic handler templates cover everything.**

These mechanics follow repeatable patterns. Rather than writing a unique handler for each, you implement ~5 templates and parameterize them per card.

---

## Template 1: Aura Effects

**Pattern**: While [targets matching filter] are within [range], they get [stat modifier].

Auras are checked whenever a stat is queried. The engine scans nearby units for aura sources and includes their modifiers in `effective_stat()`.

| Skill | Range | Target | Effect |
|-------|-------|--------|--------|
| Aura of Fear 2 | 6" | Enemies | -2 ACC |
| Aura of Fortitude 1 | 6" | Other allies | +1 DEF |
| Inspire 1/2 | 6" | Other allies | +1/+2 ACC |
| Shield Wall 1/2 | 1" (nearby) | Other allies | +1/+2 DEF |
| Bestow Regeneration 2 | 6" | Other allies | Grants Regeneration 2 |
| Noxious Fumes 2 | 6" | Enemies | 2 damage on their activation |

**Implementation**:
```lua
AURA_DEFS = {
    ["Aura of Fear"] = {range=6, target="enemies", stat="accuracy", mod=-2},
    ["Inspire"]      = {range=6, target="other_allies", stat="accuracy", mod_per_level=1},
    ["Shield Wall"]  = {range=1, target="other_allies", stat="defense", mod_per_level=1},
    -- ...
}
```

**Special cases**:
- Bestow Regeneration grants a *skill* not a stat mod — aura check adds Regeneration to nearby allies' active skill list
- Noxious Fumes triggers damage on enemy activation — registered as `on_activate` handler that checks distance to source
- Guardian's Aegis (relic) is an aura: Resistance 1 to self + nearby allies

---

## Template 2: On-Activation Triggers

**Pattern**: When this unit activates → [effect on self].

Registered on `on_activate`. Simple self-effects at activation start.

| Skill | Levels | Effect |
|-------|--------|--------|
| Regeneration | 2, 3 | Recover 2/3 health |
| Decaying | 2 | Suffer 2 damage |
| Dash | 1 | May perform a free move |
| Single Minded | 1 | Can only perform move OR attack actions; gets a free action of that kind |

**Implementation**:
```lua
ON_ACTIVATE_EFFECTS = {
    ["Regeneration"] = {type="recover_health", value_per_level=1},
    ["Decaying"]     = {type="deal_damage_self", value=2},
    ["Dash"]         = {type="grant_free_action", action="move"},
}
```

**Special cases**:
- Single Minded restricts actions AND grants a free one — needs a restriction flag + free action grant
- Dash's free move happens "during" the activation (player chooses when) — tracked as a once-per-activation resource

---

## Template 3: On-Defeat Triggers

**Pattern**: When this unit is defeated → [AoE/effect].

Registered on `on_defeat`. Fires before the unit is removed from play (so position is still available).

| Skill | Levels | Effect |
|-------|--------|--------|
| Death Throes | 3, 4 | All units within 3" suffer 3/4 damage |
| Jinx | 1 | Each opponent discards a card |
| Martyr's Blessing | 5 | Allies within 3" recover 5 health |

**Implementation**:
```lua
ON_DEFEAT_EFFECTS = {
    ["Death Throes"]     = {type="aoe_damage", range=3, value_per_level=1, target="all_units"},
    ["Jinx"]             = {type="opponent_discard", count=1},
    ["Martyr's Blessing"] = {type="aoe_heal", range=3, value=5, target="allies"},
}
```

All straightforward — no targeting decisions, no interaction needed.

---

## Template 4: On-Attack-Resolved Triggers

**Pattern**: When this unit [scores hit / defeats enemy / etc.] → [effect].

Registered on `on_attack_resolved`. The handler checks the attack result and applies effects.

| Skill | Trigger | Effect |
|-------|---------|--------|
| Cleave 1 | Defeat nearby enemy with melee | Free melee attack |
| Hit and Run 1 | Defeat any enemy | Free move |
| Energy Drain 2/3 | Score a hit that deals damage | Recover 2/3 health |
| Devastate 2/3 | Score a critical hit | +2/+3 extra damage |
| Rend 3/5 | Second melee hit vs same enemy this activation | +3/+5 extra damage |
| Counterattack 1 | Hit scored *against* this unit | May retaliate after damage |
| Riposte 1 | Graze scored *against* this unit | May retaliate after damage |
| Recoil 1 | This unit resolves an attack | 1 damage to self |

**Implementation**:
```lua
ON_ATTACK_RESOLVED = {
    ["Cleave"]    = {trigger="defeat_melee_nearby", effect="free_melee_attack"},
    ["Hit and Run"] = {trigger="defeat_any", effect="free_move"},
    ["Energy Drain"] = {trigger="hit_deals_damage", effect="recover_health", value_per_level=1},
    -- ...
}
```

**Special cases**:
- Rend requires tracking "hits this activation against same target" — needs a per-activation counter
- Counterattack/Riposte trigger on being *attacked* (defender perspective) — registered on `on_attack_resolved` with `perspective="defender"`
- Cleave's "nearby" requirement means the defeated enemy must have been within 1"

---

## Template 5: Engagement-Triggered Effects

**Pattern**: While enemies are engaged with this unit → [per-activation effect].

Registered on `on_activate` but only fires if the activating unit is engaged with the source.

| Skill | Effect |
|-------|--------|
| Dire 1/3 | Engaged enemy suffers 1/3 damage when it activates |
| Draining Presence 1 | Engaged enemy limited to 1 AP this activation |

**Implementation**: Check engagement on `on_activate`. If activating unit is engaged with a Dire/Draining Presence source, apply effect.

---

## Simple Spells (Pattern-Based)

These spells follow common patterns and can be implemented with parameterized templates.

### Direct Damage Spells

**Pattern**: Deal [X] damage to [target filter].

| Spell | Type | Cost | Effect |
|-------|------|:----:|--------|
| Twin Flames | Channel | 2 | Deal 2 damage to up to 2 enemies |
| Unmake | Channel | 5 | Deal 10 damage to a unit |
| Liastrum Discharge | Channel | 3 | Deal 2 damage (4 if hit scored this activation) |
| Forced March | Channel | 2 | Deal 2 damage + target gets +3 SPD |
| Writhing Pain | Channel | 2 | Enemy gains Frailty 2 (suffer +2 damage) |

**Implementation**: Target selection → deal damage → apply secondary effect if any. Liastrum Discharge needs an activation-state check (was a hit scored?).

### Healing Spells

**Pattern**: [Target] recovers [X] health.

| Spell | Type | Cost | Effect |
|-------|------|:----:|--------|
| Healing Light | Channel | 2 | Ally recovers 5 health |
| Mend the Dead | Channel | 2 | Fallen ally recovers 5 health |
| Somber Surrender | Swift | 3 | Deal damage to ally, another recovers equal amount |

**Implementation**: Target selection (ally or Fallen ally filter) → recover health. Somber Surrender needs two targets.

### Action Grant Spells

**Pattern**: An ally performs [action].

| Spell | Type | Cost | Effect |
|-------|------|:----:|--------|
| Valorous Command | Channel | 2 | Ally performs an attack |
| Liastrum Stride | Channel | 1 | Ally performs a move (no retaliation) |

**Implementation**: Select ally → grant a free action of specified type. Liastrum Stride adds Nimble temporarily.

### Damage Prevention Spells

**Pattern**: Prevent up to [X] damage from a single source.

| Spell | Type | Cost | Effect |
|-------|------|:----:|--------|
| Ward of Valcaris | Swift | 3 | Prevent up to 5 damage |
| Shield of Andravos | Swift | 4 | Prevent up to 10 damage |
| Diehard | Swift | 3 | Health can't go below 1 this activation |

**Implementation**: Registered on `on_damage_about_to_be_dealt`, reduce incoming damage by up to X. Diehard sets a floor on health instead.

### Simple Debuffs

| Spell | Type | Cost | Effect |
|-------|------|:----:|--------|
| Dark Bindings | Channel | 2 | Exhaust a basic enemy |
| Death Undone | Swift | 2 | Return defeated ally (this activation) to hand |
| Brutal Outburst | Swift | 2 | 2 damage to unit + it gets +3 ACC |
| Disembody | Swift | 2 | Hit → graze + free move later |

---

## Terrain Skills

All terrain skills are Tier A or B.

| Skill | Effect | Implementation |
|-------|--------|----------------|
| Arcane 1 | Channels cost 1 less echo during ally activation on terrain | Modifier on spell cost check |
| Boosting 1 | +2 SPD for actions on terrain | Stat modifier while on terrain |
| Concealing 1 | Units with Ambush can deploy on terrain | Alternate deploy zone check |
| Hazardous 3 | Non-flying units entering/starting on terrain take 3 damage | `on_activate` + `on_move_resolved` check |
| Obscuring 1 | Only units on terrain trace LoS through it | LoS calculation flag |

---

## Total Count

| Category | Mechanics | Template |
|----------|:---------:|---------|
| Aura effects | 6 skills + 1 relic | Aura template |
| On-activation triggers | 4 skills | On-activate template |
| On-defeat triggers | 3 skills | On-defeat template |
| On-attack triggers | 8 skills | On-attack-resolved template |
| Engagement triggers | 2 skills | Engagement template |
| Simple damage spells | 5 spells | Damage template |
| Healing spells | 3 spells | Heal template |
| Action grant spells | 2 spells | Action-grant template |
| Prevention spells | 3 spells | Prevention template |
| Simple debuffs | 4 spells | Mixed templates |
| Terrain skills | 5 skills | Mixed (stat mod + trigger) |
| **Total** | **~46 mechanics** | **~5 templates** |
