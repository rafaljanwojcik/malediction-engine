# The two new Seeker decks (Nar'Tak, Mad Jonru): scope

Measured 2026-12-07. Stages 0 and 1 (data) are built; no card's rules are. Order agreed with the owner: Nar'Tak
before Mad Jonru. This is the scope for adding every card the engine does not support.

## What is missing, and what is not

- **Missing: 34 cards, all from the two new Seeker decks.** The deck builder at malediction.gg lists 246 cards;
  `data/card_database.json` has 212; the difference is exactly these 34 (all uploaded to the site in November 2026).
- **The Reinforcement Packs are already in the engine.** The official mod ships four packs (Hands of the Church,
  Courtly Spectacle, Bestial Advantage, Liastrum Research); their 28 cards were added in September (S34) and are
  among the 212. The site lists no other pack cards. Checked 2026-12-07: each of the 28 has its spell handler or
  its skills' handlers in `lua/effects/`, and specs that name it.
- **The official mod already ships both decks** as bags beside the other ten: "Nar'Tak Seeker Deck" (GUID `c6c7e7`)
  and "Mad Jonru Seeker Deck" (GUID `ec27f7`), each with 32 cards, 16 miniatures and 5 terrain tokens (Astarian
  Pathways for Nar'Tak, Deathshroud Mire for Mad Jonru). The cards in the bags have empty nicknames.

## What stands in the way today

1. **The cards are not recognised.** Neither bag's CardIDs are in `lua/card_id_map.lua`. The official file puts the
   Mad Jonru sheet on ids 18000-18031, which collide with older cards; `scripts/fix_pack_card_ids.py` already moves
   them to 92800-92831 in our builds (checked in the release save), so they are unknown, not misread. The Nar'Tak
   bag (17 sheets, CardIDs 18100-19700) collides with nothing. The same patcher also puts the relics re-issued in
   November back on their old ids.
2. **The seeker menu offers ten decks.** The file-local `SEEKER_LIST` in `lua/setup.lua` needs the two new rows.
3. **An imported deck with these cards started with no warning.** Since 2026-12-07 the deck scan names them per
   seat (`Setup.populate_decks_from_table`). Not measured: what the engine does when one is drawn or played.

## Skills

**25 skills are new to the engine** (no handler, no card that lists them):

| Kind | Skills |
|---|---|
| Action skills (cost AP) | Tremor, Graft, Rushdown, Demand Spell, Discharge Spell |
| Reactions to a spell or a defeat | Spellbreaker, Reclaim Spell, Bloodboil, Transmuter |
| Spell costs | Disruptor, Syphon, Harvest, Quicken |
| Passive and triggered | Invigorated, Stance, Heavy, Drained, Echoing, Relentless, Spotter, Unnerve, Mind Drain |
| Legacy skills | Feverish Study, Salvage the Flesh, Stone's Dominance |

**18 skills on the new cards already exist** on older cards: Accuracy, Arcane Precision, Aura of Fear, Berserk,
Clumsy, Deadly Shot, Death's Whisper, Energy Drain, Essence Binder, Fervor, Flying, Max Health, Necrophage, Nimble,
Rend, Resistance, Single Minded, Undertaker. Each still needs a check on its new card.

**Where the hard work is** (my estimate from the card text, to be confirmed in the plan):
- **Graft** (two cards, one a Seeker): banish a unit from hand or discard, choose one of its abilities or stats,
  and another ally acts with it.
- **Relentless**: damage that cannot be prevented, absorbed or reduced touches every prevention path in the engine.
- **Spotter**: allies ignore other units for moving and line of sight in charges and ranged attacks.
- **Deploy in place with attachments** (Jonru's Mastercraft, Triumph Over Weakness) and **cancel, then replay**
  (Expropriate).
- **Losing abilities** (Lobotomy) and **forbidding spells and action skills** (Speak no Evil).
- **Spell cost changes** during a play (Disruptor, Syphon, Harvest) and a channel played at swift timing (Quicken).

The card text below includes each skill's reminder text, so the rules text is on hand; the site's separate skill
entries are empty. Rule questions that the text does not settle go to the owner before the card is built.

## Work besides the rules

- Card rows and skill definitions (`data/card_database.json`, `data/skill_taxonomy.json`, `scripts/gen_card_db.py`).
- CardID map rows for both bags (`scripts/build_card_id_map.py`); the Mad Jonru renumbering already exists.
- Seeker menu: two entries, their legacies (Guise of the Videre, Malwat Cauldron) and terrain.
- Bots and the Hard opponent: the generic play must not break on the new cards; Hard has per-seeker tuning for ten
  Seekers only; the agent's card texts.
- Specs per card, live checks per deck, docs, a Workshop release.

## How a card is added: what must be touched

From a read of the code on 2026-12-07 (how the September pack cards and the Griza and Liena decks are wired). Line
numbers move; the names are what to search for. Points marked (checked) were re-read by hand; the rest is one
exploration pass and should be confirmed as each is used.

**Every card.** Remove its `unsupported` mark, regenerate `lua/cards.lua` (`scripts/gen_card_db.py`), and bump
the counts the specs pin (`cards_spec`, `validation_spec`, `s35` rank counts, `test_harness.lua`). The generator
emits only fixed fields per kind: a spell gets `echo_cost` and `ability_text` and nothing else, so a spell keyword
(Harvest on Warana, Quicken on For Hate's Sake) must live in the spell's definition.

**A unit skill** must be implemented in exactly one place, or declared in `EffectRegistry.UNIMPLEMENTED_SKILLS`
(checked; empty today), or the equip gate spec (`s56_ca38`) fails:
- a flat stat change: `StatMods.DEFINITIONS` (`lua/effects/stat_mods.lua`);
- a trigger: `Templates.DEFINITIONS` (`lua/effects/templates.lua`);
- an action that costs AP: `APSkills.DEFINITIONS` (`lua/effects/skills.lua`);
- anything else: `BUILTIN_SKILLS` in `lua/effects/registry.lua`, or a `Legacies._handlers` entry.
A skill that reads its level needs the level's text in the taxonomy; without it the agent's view silently shows
another level's text.

**A new prompt (decision type)** needs six places: `Flow.CLASS`, a `UI_Decision.show` arm, the render list in
`lua/test_harness.lua`, `AB.CHOICE_CLASS` (and `AB.SLOT_CLASS`) in `lua/agent_view.lua`, `Bot.SPECIFIC` or
`Bot.GENERIC`, and a tutorial lesson; the counts in `s68` and `s81` then change.

**A spell** needs `Spells.DEFINITIONS[name]` and a resolver (`Spells._resolvers`; swifts use the separate
`SpellsSwift._swift_resolvers`). The pattern is `lua/effects/pack_spells_a.lua`. A definition with
`effect = "unimplemented"` is refused before any echo is spent (checked), which is how the packs were staged. A
swift names one of thirteen existing timing windows; a new window needs a fire point, a responder arm, a UI label,
`AB.WINDOW_NAMES` and the `s178_r9` list. A spell whose text deals damage must be in `Legacies._DAMAGE_EFFECTS`
(`s117`).

**An item** needs its skills as above, a row in the bot's `M6S1.ITEM_ROLES` and in the audit of
`spec/s96_item_roles_spec.lua`.

**A legacy** needs its `echo_cost` (the starting echo) and, per skill, a `Legacies._handlers` entry or an arm in
`EffectRegistry._dispatch_legacy_skill`; handlers must be safe to register twice (reload).

**A Seeker deck** needs a `SEEKER_LIST` row placed next to its faction (the menu prints a header at each faction
change), every bag card resolving through `CARD_ID_MAP` to a `CARD_DB` row (a seeker or legacy that does not
resolve is shuffled into the deck), the harness deck list and terrain capture (`scripts/gen_seeker_decks.py`,
`gen_terrain_fixture.py`; `s87` pins ten decks), and for the agent a `decks.<key>` entry in
`data/card_effect_tags.json`, a `COMBOS` entry in `scripts/agent_bridge/decks.py` and a regenerated `DECKS.md`.

**The bots** need explicit entries: an AP skill missing from `Bot.SKILL_KINDS` is never used; every unit skill
needs a `PP.SKILL_TAGS` row (`s104`); attack skills need `SKILL_MODEL` (`s88`); a spell with no definition is
excluded.

**An unknown card today is inert** (no error found): a deploy or equip drop says "Unknown card." and returns
the card; an action drop says "Not a spell card"; an unknown seeker or legacy sits in the deck and gives no echo.

**Risks seen on the way**
- Arcane Precision is +RNG in the engine and on its two older cards (checked); Experiment 2, Alekia prints
  +Accuracy. To settle against the older cards' faces before Alekia is built.
- Fervor's echo limit is hard-coded to 2 in `lua/effects/skills.lua` (checked); Knight of the Takras has Fervor 1.
- Specs that pick "some card" by iteration order may start picking a new card (`combat_spec`, `endgame_spec`,
  `s35`, `s50`, `s193`).
- Griza and Liena are deck keys, not both Seekers: Liena, Who Dreams is a legacy (its Seeker is Kar-Mamok), and
  Griza's legacy is Ihreniv.

## Proposed stages

| Stage | Content | Size |
|---|---|---|
| 0 | Guard: a warning at game start that names cards the engine does not know (done 2026-12-07) | small |
| 1 | Data: 34 rows marked `unsupported` (kept out of `CARD_DB` until built), 25 skill definitions, the id rows for both bags (done 2026-12-07). The two menu entries wait until each deck is built | medium |
| 2 | Nar'Tak deck: 17 cards, 15 new skills | large |
| 3 | Mad Jonru deck: 17 cards, 10 new skills, the heaviest mechanics (Graft, banish costs, Mastercraft) | large |
| 4 | Bots and the Hard opponent on both decks | medium |
| 5 | Release | small |

Stages 2 and 3 follow the content-sweep order: items, skills, legacies, spells.

## Also found: differences on cards we already have

Compared field by field with the site (stats and costs all agree). To check against the card faces:
- **Wild Strike**: the site says "Wild Strike 2" on Bloodfrenzy Berserker and Cabra Mauler; ours is level 1.
- **Scoundrel's Blade**: the site says Accuracy +1; ours is Accuracy 2.
- **Renamed**: our "Disciple of Anush-Vah" is "Anush-Vah Disciple" on the site and on the mod's miniatures.
- **Wording changed** (July errata, to confirm they are in): Heartstab Blast ("all other units"), Enforce Balance
  ("an opponent that has more cards in hand than you"), Disembody ("that hit becomes a graze"), Price of Devotion
  ("If you do, prevent").

## The 34 cards

Text as the deck builder gives it (`MaledictionCardsDB` in the page at malediction.gg/play-network/decks). The deck
column follows the card's faction; the items' decks were read from the bags (faces matched to the site's images): Intemerate Charm and Anga-Kith
Fangs are in the Nar'Tak bag, Liastrum Mindcage and Tormented Head in the Mad Jonru bag. Each bag holds 32 cards
(64 in all) of 17 different cards. Both legacies say "Starting Echo: 20" on the card.

| Card | Id | Deck | Kind | Stats and text |
|---|---|---|---|---|
| Mad Jonru, Starving Maw | `CON-133-1-CA` | Mad Jonru | Unit, Legendary, 10 echo | ACC 3, POW 5/3, RNG 0, SPD 5, DEF 12, HP 18. Graft (1AP): Banish a unit from your hand or discard pile and choose one of its abilities or stats. If you do, another ally you own within 3" performs an action of up to 1AP using the chosen ability or stat. Necrophage: Whenever this unit activates, you may banish a unit from any discard pile. This unit gains all the abilities of the banished unit until the end of its activation. |
| Malwat Cauldron | `CON-134-1-CA` | Mad Jonru | Legacy, Legendary | Feverish Study: During the refresh phase, draw an extra card. If you have 2 or less units in your discard pile, discard a card. Salvage the Flesh: During the action phase, whenever you banish one or more cards, an ally you own recovers 2 health. |
| Abyssal Hybrid | `CON-135-1-CA` | Mad Jonru | Unit, Basic, 4 echo | ACC 1, POW 3/1, RNG 0, SPD 5, DEF 8, HP 12. Invigorated 1: While this unit's health is greater than half its  Health, it gets +1 Power. Energy Drain 2: Whenever this unit scores a hit that deals damage, it recovers 2 health. |
| Chimer Fleshgrafter | `CON-136-1-CA` | Mad Jonru | Unit, Elite, 5 echo | ACC 2, POW 3/1, RNG 3, SPD 6, DEF 12, HP 10. Graft (1AP): Banish a unit from your hand or discard pile and choose one of its abilities or stats. If you do, another ally you own within 3" performs an action of up to 1AP using the chosen ability or stat. Essence Binder 2: Whenever an enemy is defeated during this unit's activation, you gain 2 echo. |
| Experiment 2, Alekia | `CON-137-1-CA` | Mad Jonru | Unit, Unique, 8 echo | ACC 2, POW 5/2, RNG 10, SPD 7, DEF 12, HP 12. Transmuter: Once per activation, whenever this unit defeats an enemy, you may draw a card. If you do, you may play an extra channel this activation. Arcane Precision: This unit gets +X Accuracy, where X is the number of spells in your discard pile. Flying: While moving, this unit can pass over any obstacle. |
| Chimer Improvement | `CON-138-1-CA` | Mad Jonru | Spell Swift, Basic, 3 echo | Choose one: * During this activation, an ally gains Resistance 2. (Whenever this unit is dealt damage, it suffers 2 fewer damage.) * During this activation, an ally gains Berserk 2. (While this unit's health is lower than or equal to half its  Health, it gets +2 Power.) |
| Lobotomy | `CON-139-1-CA` | Mad Jonru | Spell Swift, Elite, 3 echo | As a player chooses a unit to activate but before that unit is activated, choose a non-Seeker enemy. That enemy loses all abilities until the end of the activation. |
| Jonru's Mastercraft | `CON-140-1-CA` | Mad Jonru | Spell Channel, Unique, 3 echo | Choose an ally you own and any number of other allies you own within 3" of it. Defeat those allies and search your deck for a unit that costs up to the total cost of the allies defeated this way. If you do, play it without spending echo and deploy it in the first chosen unit's place equipped with any attachments that unit had. Shuffle your deck. |
| Intemerate Charm | `ITEM-141-1-CA` | Nar'Tak | Attachment Item, Unique, 3 echo | This unit gains: Max Health +5: This unit gets +5 Health. Disruptor 3: During this unit's activation and the activation of enemies within 3", spells your opponents play cost 3 extra echo. |
| Anga-Kith Fangs | `ITEM-142-1-CA` | Nar'Tak | Attachment Item, Elite, 1 echo | This unit gains: Accuracy +1: This unit gets +1 Accuracy. Relentless: Damage dealt by this unit cannot be prevented, absorbed, or reduced. |
| Liastrum Mindcage | `ITEM-143-1-CA` | Mad Jonru | Attachment Item, Elite, 2 echo | This unit gains: Single Minded: During this unit's activation, it can only perform either move or attack actions. It may perform a free action of that kind. |
| Tormented Head | `ITEM-144-1-CA` | Mad Jonru | Attachment Item, Unique, 2 echo | This unit gains: Aura of Fear 3: While enemies are within 6", they get -3 Accuracy. Unnerve 2: Whenever a graze is scored against this unit, the attacker's owner discards the top two cards from their deck. |
| Corpseleech | `LEG-134-1-CA` | Mad Jonru | Unit, Basic, 2 echo | ACC 1, POW 3/1, RNG 0, SPD 6, DEF 10, HP 7. Mind Drain 2: Whenever an enemy engaged with this unit activates, its owner discards the top two cards of their deck. If a spell was discarded this way, they lose 2 echo. |
| Preserved Atrocity | `LEG-135-1-CA` | Mad Jonru | Unit, Elite, 6 echo | ACC 2, POW 6/3, RNG 0, SPD 6, DEF 13, HP 18. Drained: This unit is deployed exhausted. |
| Epitaph Librarian | `LEG-136-1-CA` | Mad Jonru | Unit, Unique, 7 echo | ACC 3, POW 4/2, RNG 8, SPD 4, DEF 12, HP 16. Reclaim Spell: Whenever an enemy is defeated during this unit's activation, you may play a basic or elite spell from its owner's discard pile. If you do, banish that spell after resolving its effects. Death's Whisper: Whenever a unit within 6" is defeated, look at the top card of your deck. You may place it on the bottom of your deck. |
| Body Harvest | `LEG-137-1-CA` | Mad Jonru | Spell Swift, Basic, 2 echo | Banish a unit that has been defeated this activation from your discard pile. If you do, you may search your deck for a unit of its rank or that shares one of its abilities. If you do, you may reveal it and add it to your hand, then shuffle your deck. |
| Whispers from the Epitaph | `LEG-138-1-CA` | Mad Jonru | Spell Channel, Elite, 3 echo | Choose one (X is the number of cards in your discard pile): * Look at the top X cards from your deck. Add one to your hand and shuffle the rest into your deck. * An opponent reveals X cards from their hand. You may choose one of the revealed cards for them to discard. |
| Expropriate | `LEG-139-1-CA` | Mad Jonru | Spell Swift, Unique, 5 echo | As a spell is played, banish a card of its rank from your discard pile. If you do, cancel that spell, then you may play that spell without spending echo. |
| Jonru's Collector | `LEG-140-1-CA` | Mad Jonru | Unit, Basic, 3 echo | ACC 2, POW 3/1, RNG 0, SPD 6, DEF 11, HP 12. Undertaker 2: This unit costs 2 fewer echo to be played if you have at least 2 units in your discard pile. Echoing 2: During the action phase, whenever this unit is defeated or banished, you gain 2 echo. |
| Hunter's Scenthound | `ORD-127-1-CA` | Nar'Tak | Unit, Basic, 2 echo | ACC 2, POW 3/2, RNG 0, SPD 8, DEF 11, HP 10. Spotter: Allies ignore other units when moving or tracing LoS to perform charges and ranged attacks against enemies within 6" of this unit. Clumsy: This unit cannot equip attachments. |
| Striga Hunter | `ORD-128-1-CA` | Nar'Tak | Unit, Elite, 6 echo | ACC 4, POW 4/2, RNG 8, SPD 5, DEF 12, HP 13. Deadly Shot 1: This unit gets +1 Power on ranged attacks within half 3. Spellbreaker 1: Whenever an opponent plays a spell during the activation of an enemy nearby or within  Range, you may exhaust this unit. If you do, it performs an attack with +1 Power against that enemy. On a hit, cancel that spell. |
| Helena, Bane of the Striga | `ORD-129-1-CA` | Nar'Tak | Unit, Unique, 9 echo | ACC 4, POW 5/3, RNG 0, SPD 5, DEF 14, HP 18. Demand Spell 2 (1AP): This unit performs a melee attack. Before resolving damage, the defender's owner may discard a spell. If they don't, this attack deals 2 extra damage. Heavy: Whenever a forced movement would affect this unit, it may ignore that effect. (Pushing, pulling, placing, and swapping are forced movement effects.) |
| Break the Striga | `ORD-130-1-CA` | Nar'Tak | Spell Channel, Basic, 2 echo | During this activation, an ally's next attack deals X extra damage, where X is the number of spells in the discard pile of the defender's owner. |
| Speak no Evil | `ORD-131-1-CA` | Nar'Tak | Spell Swift, Elite, 3 echo | Choose an enemy that is being activated. During this activation, that enemy cannot use action abilities and spells cannot be played. |
| For Hate's Sake | `ORD-132-1-CA` | Nar'Tak | Spell Channel, Unique, 3 echo | An ally performs an attack. If an opponent played a channel this activation, this spell gains Quicken and an ally may perform an attack or charge against the active enemy instead. (This spell may be played at any time you could play a swift.) |
| Nar'Tak Bluebane | `PRI-136-1-CA` | Nar'Tak | Unit, Legendary, 10 echo | ACC 4, POW 6/2, RNG --, SPD 8, DEF 11, HP 16. Rushdown (2AP): This unit performs a charge. If it scores a hit, it may perform a melee attack after the charge resolves. Disruptor 4: During this unit's activation and the activation of enemies within 3", spells your opponents play cost 4 extra echo. Nimble: This unit can move without provoking retaliation. |
| Guise of the Videre | `PRI-137-1-CA` | Nar'Tak | Legacy, Legendary | Stone's Dominance: Once per activation, whenever an attack of an ally you own deals 5+ damage, gain 1 echo. Once per activation, whenever an attack of an ally you own deals 8+ damage, you may draw a card. Bloodboil: Once per enemy activation, whenever an opponent plays a spell, you may discard a card. If you do, an ally you own performs a melee attack against the active enemy. |
| Anga Pummeler | `PRI-138-1-CA` | Nar'Tak | Unit, Basic, 4 echo | ACC 2, POW 4/2, RNG 0, SPD 6, DEF 11, HP 12. Tremor 2 (1AP): Deal 2 damage to each other unit nearby this unit. It pushes those units 2". |
| Anga Ravager | `PRI-139-1-CA` | Nar'Tak | Unit, Elite, 6 echo | ACC 4, POW 4/2, RNG 0, SPD 8, DEF 11, HP 14. Relentless: Damage dealt by this unit cannot be prevented, absorbed, or reduced. Rend 4: Whenever this unit scores a second melee hit against the same enemy during an activation, it deals 4 extra damage. |
| Ka'Raa, Eyes of Avakra | `PRI-140-1-CA` | Nar'Tak | Unit, Unique, 8 echo | ACC 3, POW 4/2, RNG 8, SPD 6, DEF 12, HP 14. Discharge Spell 2 (1AP): You may discard a spell. If you do, this unit performs an attack that deals 2 extra damage. Syphon 2: Whenever you play a spell during this unit's activation, you may discard a card. If you do, reduce the cost of that spell by 2. |
| Warana | `PRI-141-1-CA` | Nar'Tak | Spell Channel, Basic, 2 echo | During this activation, an ally's next attack deals 2 extra damage. Harvest 2: Whenever you play a spell, you may discard this card. If you do, reduce the cost of that spell by 2. |
| Ritual of the Bloodfruit | `PRI-142-1-CA` | Nar'Tak | Spell Swift, Elite, 3 echo | Until the end of this activation, an ally gets +1 Power, +2 Speed, and +3 Accuracy. |
| Triumph Over Weakness | `PRI-143-1-CA` | Nar'Tak | Spell Channel, Unique, 3 echo | Defeat an ally you own. You may deploy another unit that costs up to its cost plus 3 in its place without spending echo. The deployed unit equips any attachments the defeated unit had. |
| Knight of the Takras | `PRI-144-1-CA` | Nar'Tak | Unit, Basic, 5 echo | ACC 2, POW 4/2, RNG --, SPD 5, DEF 12, HP 12. Fervor 1 (1AP): You may spend up to 1 echo. If you do, this unit performs an attack that deals that much extra damage. Stance 2: Whenever this unit activates, choose one for it to get until the end of the activation: * +2 Accuracy. * +2 Speed. |
