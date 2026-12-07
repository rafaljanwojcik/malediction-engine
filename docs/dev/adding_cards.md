# Adding a card to the engine

What has to be touched when a card, a skill or a whole Seeker deck is added. Written 2026-12-07 from a read of how
the September 2026 pack cards and the Griza and Liena decks are wired. Line numbers move, so this page gives
names to search for. Points marked (checked) were re-read by hand; the rest comes from one exploration pass:
confirm each as you use it and correct this page where it is wrong.

**The data can arrive before the rules.** A row in `data/card_database.json` or `data/skill_taxonomy.json` marked
`"unsupported": true` is skipped by `scripts/gen_card_db.py`, so it is not in `CARD_DB` / `SKILL_DB` and the engine
treats the card as unknown (the deck scan names it at game start). Do not put a card into `CARD_DB` before its
rules are wired: about twenty specs count or walk the tables and fail on a half-wired card. See
`docs/decisions.md`, "A card can have a row before its rules are built".

**Order of work** for a batch of cards: items, then unit skills, then legacies, then spells. Each new behaviour
starts with a spec that fails (`CONTRIBUTING.md`), and ends with a live check in Tabletop Simulator.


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

**An item** needs its skills as above and a row in the audit of `spec/s96_item_roles_spec.lua`. The bot's
`M6S1.ITEM_ROLES` is keyed by SKILL and the item's first listed skill with a row decides its role, so a new row is
needed only when none of its skills has one (Anga-Kith Fangs and Intemerate Charm needed none).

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

## Known traps

- Fervor's echo limit is hard-coded to 2 in `lua/effects/skills.lua` (checked): a card with another Fervor level
  needs it read per level.
- Specs that pick "some card" by iteration order may start picking a new card (`combat_spec`, `endgame_spec`,
  `s35`, `s50`, `s193`).
- Griza and Liena are deck keys, not both Seekers: Liena, Who Dreams is a legacy (its Seeker is Kar-Mamok), and
  Griza's legacy is Ihreniv.
- Card faces in a deck bag carry no names. They can be named by comparing each face with the deck builder's card
  image; in November 2026 the pictures were identical. A bag whose ids collide with older cards needs
  `scripts/fix_pack_card_ids.py` first (`docs/dev/mod_patches.md`).
