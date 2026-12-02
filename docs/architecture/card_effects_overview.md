# Card Effect System — Overview

This document describes the architecture for implementing per-card mechanics in the rules engine. It classifies all 200 unique mechanics by implementation complexity and defines the event-driven system that powers them.

## Scope

| Source | Count | Description |
|--------|:-----:|-------------|
| Skills on units/seekers | 150 instances, 80 unique | Combat stats, passives, triggered abilities, AP actions |
| Skills on legacies | 20 instances, 20 unique | Global player-wide effects |
| Skills on attachments | 38 instances, 22 unique | Stat grants, conditional abilities |
| Skills on terrain | 7 instances, 5 unique | Zone-based effects |
| Skills on relics | 17 instances, 14 unique | Equipped unit bonuses (3 relics have skills only, no ability_text) |
| Ability text — channels | 49 cards | Spells played during own activation |
| Ability text — swifts | 26 cards | Reactive spells, often during opponent's turn |
| Ability text — relics | 12 cards | Persistent effects on equipped unit |
| Ability text — attachments | 2 cards | Conditional skill grants |

**Total unique mechanics**: ~200 (110 unique skills + 89 ability texts, with some overlap where relics/attachments have both skills and ability_text).

## Event Bus Architecture

The engine fires events at defined game moments. Cards register handlers on events when they enter play, and deregister when they leave.

### Event Catalog

| Event | When Fired | Example Handlers |
|-------|-----------|-----------------|
| `on_activate` | Unit begins activation | Regeneration, Decaying, Frenzied, Dash, Dire, Draining Presence |
| `on_activation_end` | Unit ends activation | Clean up temporary buffs (Spell Strike, Frailty, etc.) |
| `on_attack_declared` | Before attack roll | Stat modifiers (Ambush, Swarm, Melee/Ranged Expert), retaliation check |
| `on_attack_roll` | After d20 rolled, before resolution | Brewing Fate, Fortune's Favor (swift timing window) |
| `on_attack_resolved` | After damage applied | Cleave, Hit and Run, Energy Drain, Knockback, Pull, Rend, Counterattack, Riposte |
| `on_damage_about_to_be_dealt` | Before damage applied | Resistance, Shielded, Protection, Andravon's Protection, Ward/Shield swifts |
| `on_damage_dealt` | After damage applied | Empower Spell, Empower Healing |
| `on_damage_prevented` | When damage fully prevented | Divine Retribution, Warding Insight |
| `on_defeat` | Unit destroyed | Death Throes, Jinx, Martyr's Blessing, Essence Binder, mastery gain, Last Wail, Everlasting Heart |
| `on_move_declared` | Before move resolves | Retaliation triggers, Overwatch |
| `on_move_resolved` | After move completes | Engagement checks |
| `on_spell_played` | Spell begins resolution | Empower Spell, Spell Strike, Dreadful Command, Dual Spell tracking |
| `on_spell_resolved` | Spell finishes | Molech's Augury, Consume Carcass Quicken check |
| `on_engage` | Two units become engaged | Trapjaw Chain |
| `on_card_drawn` | Card drawn from deck | Empty-deck loss check |
| `on_card_discarded` | Card enters discard | Chaotic Impulse, Cursed Resolve |
| `on_phase_change` | Phase transitions | Refresh (heal, draw, echo), initiative bid window |
| `on_deploy` | Unit placed on battlefield | Register unit's skill handlers, check reinforcement rules |
| `on_item_equipped` | Attachment/relic equipped | Hammerhaft's Heritage draw trigger |
| `on_item_destroyed` | Attachment destroyed | Hammerhaft's Heritage echo gain, Caldera's Fist |

### Handler Priority

When multiple handlers respond to the same event, resolve in order:
1. **Replacement effects** (Persist: survive with 1 HP, Disembody: hit→graze) — checked first, may cancel the event
2. **Prevention effects** (Resistance, Protection, Ward spells) — reduce/prevent damage
3. **Triggered effects** (Cleave, Death Throes, Essence Binder) — react to the resolved event
4. **Cleanup effects** (remove temporary buffs) — always last

Within the same priority, the active player's effects resolve first.

### Handler Lifecycle

```
Card enters play (deployed / equipped / legacy revealed)
  → register_handlers(card) — adds handlers to relevant events

Card leaves play (defeated / returned to hand / banished)
  → deregister_handlers(card) — removes all handlers for this card

Temporary effects (Spell Strike, Frailty, Writhing Pain)
  → register with on_activation_end cleanup, or explicit duration tracking
```

## Mechanic Complexity Classification

### Tier A — Data-driven (~40%)

**No per-card code.** A lookup table maps skill names to stat modifications. The engine reads the table and applies modifiers during stat calculation.

Implementation: `effective_stat(unit, stat_name)` iterates all active modifiers on the unit and computes the final value.

Covers: Pure stat mods (Power, Defense, Speed, etc.), simple passives (Flying, Nimble, Pinpoint), conditional stat mods (Ambush, Berserk, Swarm).

Full list: `tier_a.md`

### Tier B — Pattern-based (~25%)

**A few generic handler templates** cover these mechanics. Each template takes parameters (trigger event, effect type, range, value, filter).

Templates needed:
- **Aura**: `{stat, modifier, range, target_filter}` — e.g., Aura of Fear = `{ACC, -2, 6", enemies}`
- **On-event trigger**: `{event, condition, effect, value}` — e.g., Regeneration = `{on_activate, self, recover_health, 2}`
- **On-attack trigger**: `{event, condition, effect, value}` — e.g., Cleave = `{on_melee_defeat_nearby, self, free_melee_attack, nil}`

Covers: Auras, Regeneration/Decaying, Death Throes, Dire, simple triggered skills, simple spells (Healing Light, Twin Flames, Ward of Valcaris).

Full list: `tier_b.md`

### Tier C — Custom handlers (~20%)

**Each mechanic needs its own handler function** (typically 5-30 lines), but interaction with the player is limited to simple target selection or yes/no prompts.

Covers: AP-cost action skills (Heal, Battle Cry, Onslaught), moderate spells (Telekinesis, Cataclysmic Blast, Convoke), unique passives (Dual Spell, Protection, Persist).

Full list: `tier_c.md`

### Tier D — Complex interaction (~15%)

**Each mechanic needs substantial custom code** and complex player interaction: multi-step targeting, deck browsing, conditional branching, timing interrupts, or control transfer.

Covers: Complex deployment spells (Answer the Call, Decree of Valcaris), swift timing windows (Neutralizing Ward, Rush of Salvation), legacy global effects, Entrap the Mind, multi-search spells.

Full list: `tier_d.md`

## Implementation Priority

Not all cards are equally important for a training tool. Prioritize by **frequency of play**:

1. **Core unit skills** (appear on 4-8 units each): Flying, Regeneration, Protection, Cleave, Onslaught, Pinpoint, Resistance — these come up every game
2. **Common stat mods and passives**: Power, Defense, Ambush, Berserk, Swarm — basic combat modifiers
3. **Auras**: Aura of Fear/Fortitude, Inspire, Shield Wall — affect positioning decisions
4. **Simple spells**: Healing Light, Valorous Command, Twin Flames, Ward of Valcaris — bread-and-butter plays
5. **Action skills**: Heal, Battle Cry, Smite — unit-specific activated abilities
6. **Complex spells and swifts**: implement as you reach them in playtesting
7. **Legacy effects**: add last (global modifiers that interact with everything)

An engine with items 1-5 implemented handles the majority of a typical game. Items 6-7 are polish.
