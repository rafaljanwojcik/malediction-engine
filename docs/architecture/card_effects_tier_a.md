# Tier A — Data-Driven Mechanics

**~40% of all mechanics. No per-card code needed.**

These mechanics are implemented as table lookups. The engine computes `effective_stat(unit, stat)` by iterating all active modifiers. No event handlers required — just data.

## Implementation

```lua
-- Stat modifier table: skill_name → {stat, value, condition}
STAT_MODS = {
    ["Power"]           = {{stat="power", value=1, condition=nil}},
    ["Defense"]         = {{stat="defense", value_per_level=1, condition=nil}},
    ["Speed"]           = {{stat="speed", value=2, condition=nil}},
    ["Accuracy"]        = {{stat="accuracy", value=2, condition=nil}},
    ["Max Health"]      = {{stat="health", value_per_level={[3]=3,[5]=5}, condition=nil}},
    ["Range"]           = {{stat="range", value_per_level={[3]=3,[6]=6}, condition=nil}},
    ["Melee Expert"]    = {{stat="power", value=2, condition="melee_attack"}},
    ["Ranged Expert"]   = {{stat="power", value_per_level=1, condition="ranged_attack"}},
    -- ... etc
}

function effective_stat(unit, stat_name, context)
    local base = unit.base_stats[stat_name]
    for _, mod in ipairs(get_active_modifiers(unit, stat_name, context)) do
        base = base + mod.value
    end
    return base
end
```

---

## Pure Stat Modifiers

No conditions — always active while the source is in play.

| Skill | Levels | Effect | Source Types |
|-------|--------|--------|-------------|
| Power | 1 | +1 POW | Attachment |
| Defense | 1, 2 | +1/+2 DEF | Attachment |
| Speed | 2 | +2 SPD | Attachment |
| Accuracy | 2 | +2 ACC | Attachment |
| Max Health | 3, 5 | +3/+5 HP | Attachment |
| Range | 3, 6 | +3/+6 RNG | Attachment |

**Implementation**: Trivial. When attachment is equipped, add modifier to unit's stat table. Remove when unequipped.

---

## Combat-Context Stat Modifiers

Active only during specific attack types. Condition is checked at `on_attack_declared`.

| Skill | Levels | Effect | Condition |
|-------|--------|--------|-----------|
| Melee Expert | 2 | +2 POW | Melee attacks only |
| Ranged Expert | 1, 2 | +1/+2 POW | Ranged attacks only |
| Deadly Shot | 1 | +1 POW | Ranged attacks within half RNG |
| Ironclad | 2 | +2 DEF | Against ranged attacks (defender) |

**Implementation**: Same stat modifier table, but with a `condition` field checked against attack context.

---

## Conditional Stat Modifiers

Active only when a game-state condition is true. Condition is re-evaluated each time the stat is queried.

| Skill | Levels | Effect | Condition |
|-------|--------|--------|-----------|
| Ambush | 1, 2 | +1/+2 POW | Target is refreshed |
| Berserk | 2 | +2 POW | Own health ≤ half HP |
| Swarm | 1, 2 | +1/+2 POW | Target is engaged with another ally |
| Shielded | 2 | -2 damage received | Own unit is refreshed |
| Spell Strike | 1 | +1 POW | A spell was played this activation |

**Implementation**: Condition is a function reference in the stat mod table. Evaluated at query time. Spell Strike needs a per-activation flag (`spell_played_this_activation`) set by the `on_spell_played` event.

---

## Simple Passives — Movement Modifiers

These change what a unit can do during movement. Checked during move validation.

| Skill | Effect | Implementation |
|-------|--------|----------------|
| Flying | Move over obstacles | Skip obstacle collision check during move |
| Nimble | No retaliation on move | Skip retaliation trigger on `on_move_declared` |
| Reach | Melee range = 3" (instead of 1") | Override melee range in targeting validation |
| Boosting (terrain) | +2 SPD for actions | Stat modifier while on terrain |

**Implementation**: Boolean flags on the unit, checked during action validation.

---

## Simple Passives — Restriction Modifiers

These restrict what a unit can do. Checked during action validation.

| Skill | Effect | Implementation |
|-------|--------|----------------|
| Clumsy | Cannot equip attachments | Block `equip_attachment` action |
| Ranged Only | Cannot perform melee attacks | Block melee attack actions |
| Reload | Max one ranged attack per activation | Counter, reset on activation start |
| Man-at-Arms | Can equip an extra item | Modify item slot count from 1 to 2 |
| Rally | Can call reinforcements while engaged | Skip engagement check during deploy validation |

**Implementation**: Boolean/counter flags checked during action validation. No event handlers.

---

## Simple Passives — LoS/Targeting Modifiers

These modify line-of-sight rules. Checked during LoS calculation.

| Skill | Effect | Implementation |
|-------|--------|----------------|
| Pinpoint | LoS passes through other units | Skip unit-blocking check in LoS trace |
| Obscuring (terrain) | Only units on terrain can trace LoS through it | Terrain flag, checked in LoS |
| Veilpiercer (relic) | Ignore Obscuring for ranged LoS | Override Obscuring check for this unit |

**Implementation**: Flags checked during geometric LoS calculation.

---

## Relic Passives (Data-Driven)

Some relics grant effects equivalent to existing skills.

| Relic | Effect | Equivalent To |
|-------|--------|---------------|
| Boots of Celerity | No retaliation provoked | Nimble |
| Guardian's Aegis | Resistance 1 for unit + nearby allies | Resistance 1 (aura — technically Tier B) |
| Helm of Wrath | Resistance 2 when health ≤ half HP | Conditional Resistance (like Berserk pattern) |

**Implementation**: Same as skill equivalents. Guardian's Aegis is borderline Tier B (aura pattern).

---

## Attachment Skill Grants

Most attachments simply grant skills to the equipped unit. The attachment's skill list is merged into the unit's active skills on equip.

14 of 16 attachments work this way (the other 2 — Great Shield and Umberland Lantern — have conditional logic and are Tier C).

Example attachments and the skills they grant:
- War Horn → Inspire 1
- Buckler → Shield Wall 1
- Arcane Focus → Empower Spell 1
- Totem of Power → Power 1, Resistance 1
- Heavy Armor → Defense 2, Clumsy 1

**Implementation**: On equip, add skills from attachment to unit's skill list. On unequip, remove them. The skill system handles the rest.

---

## Total Count

| Category | Mechanics | Per-Card Code? |
|----------|:---------:|:--------------:|
| Pure stat mods | 6 skills | No |
| Combat-context mods | 4 skills | No |
| Conditional mods | 5 skills | No |
| Movement passives | 4 skills | No |
| Restriction passives | 5 skills | No |
| LoS passives | 3 skills | No |
| Relic data-driven | 3 relics | No |
| Attachment skill grants | 14 attachments | No |
| **Total** | **~44 mechanics** | **None** |

All implemented via stat modifier tables, boolean flags, and action validation checks. Zero per-card handler functions.
