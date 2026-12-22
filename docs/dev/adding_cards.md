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

**Step 0: cross-check the card data** before building on it. `python scripts/crosscheck_cards.py fetch` saves
Herald Helper's page (scripts/cache, untracked), then `python scripts/crosscheck_cards.py compare` (offline) lists
every cost, stat, skill or text where `data/card_database.json` and their table disagree, and exits 1 if any is
unsettled. Two sources, and each has been wrong: the official deck builder (where our data came from: Striga Hunter's
Defense and Health swapped) and Herald Helper (Disgraced Kinship's graze). The printed card face, the mod's cached
card image, is the tiebreaker. Fix our data when the face says so (`docs/decisions.md`, "the printed card wins"),
or add the difference to the script's `SETTLED` table with the reason; a `SETTLED` entry that no longer differs is
reported as stale.


**Every card.** Remove its `unsupported` mark, regenerate `lua/cards.lua` (`scripts/gen_card_db.py`), and bump
the counts the specs pin (`cards_spec`, `validation_spec`, `s35` rank counts, `test_harness.lua`). Edit the two
data files with a JSON load and dump that keeps their format (checked: `card_database.json` round-trips with
`json.dumps(obj, indent=2, ensure_ascii=False) + "
"`, `skill_taxonomy.json` with
`json.dumps(obj, ensure_ascii=False) + "
"`, both with LF line ends). A skill held back as `"unsupported": true`
in the taxonomy is unmarked the same way, and a level held back under `levels_unsupported` moves into `levels`
(drop `levels_unsupported` when it empties). The generator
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

**A new unit card** (checked, stage 3, 2026-12-07) also changes:
- `PP.SKILL_TAGS` in `lua/bot.lua` needs a row for each new skill name. The unit also needs a job tag, from its
  stats or from a skill's tag, or `s104`'s completeness check fails.
- `s104`'s TAG COUNTS move with every new unit. Its stats alone can add `mobile`, `striker`, `flanker` or
  `claimer`, so run the spec and update the counts it prints.
- `Bot.SKILL_KINDS` (an AP skill; `s82_bot_verifier` pins the whole table) and `Bot.SKILL_MODEL` (an attack
  skill, `s88`).
- `Bot.COPY_SKILLS`, when a copier (Soul Tethering, Necrophage) should value the skill.
- `spec/cards_spec.lua` and `spec/effects/validation_spec.lua` (counts), and `s35` (rank counts).
- `lua/card_id_map_overrides.lua`, when the deck bag's id is not in `CARD_ID_MAP` (Nar'Tak's were already there).

`data/card_effect_tags.json` lists only deck cards; it needs an entry when the deck lands.

**A new Seeker unit** (checked, stage 4, Nar'Tak Bluebane, 2026-12-08) needs nothing a unit does not, plus:
- `s35`'s `legendary` count (every Seeker is rank `legendary`), and `s104`'s `king` count (a Seeker is a king).
- Nothing keys a Seeker by name except the deck lists below. Recognition is generic on
  `CARD_DB[name].card_type == "seeker"`. It covers the deck unpack and the Deck Importer's loose cards
  (`Setup.populate_decks_from_table` -> `Setup._record_asset_card` records it as the seat's `seeker_card`), the
  defeat (`Combat.process_defeat` sends it to `seeker_zone` and scores Seeker mastery), and the bot's and the
  agent's reads.
- `spec/s197_unknown_cards_warning_spec.lua` names unsupported Nar'Tak cards by id (For Hate's Sake, 18800, since stage 11); when one becomes supported,
  move that test to a card still unsupported.
- Until its legacy is supported, an imported deck starts with no echo (the starting echo is the legacy's), and the
  legacy card is shuffled into the deck and named by the "does not support yet" line.

**A skill that performs a charge** (Rushdown) is an `APSkills.DEFINITIONS` row with `charge = true` and no resolver.
`Phases._action_charge_skill` arms the seat's next charge drag, and the bot and the agent put `skill_name` on a
charge answer. A hit is offered through Cleave's prompt, labelled by `current_activation.free_melee_source`.

**An area skill with no target** (Tremor, stage 5) is an `APSkills.DEFINITIONS` row with a resolver that finds
its own victims. `_skill_entries` offers a utility skill only when there is no attack, so the bot needs its own kind:
`Bot.SKILL_KINDS` value `"area"`, gated by a gain function (`Bot.tremor_gain`) and placed by the menu. Damage to
several units in the owner's order reuses `Spells._damage_in_caster_order(..., opts)` with `killer_id`, `label` and
`order_pick` (so the bot's `_damage_order_answers` and the agent's prompt line recognise a non-spell pick).

**A skill that changes a line of sight or a charge path** goes through `Movement.los_opts_for` (Pinpoint and
Spotter) rather than a new `has_skill` read at each site; the agent's blocker texts and the bot's fire post read it
too. The query memo (`Movement._board_snapshot`) sees a skill gained or lost through `EffectRegistry._gen`, which
`EffectRegistry.register` and `deregister` bump. That covers everything `has_skill` answers only if every change
goes through them: `has_skill` reads the registry first and then FALLS BACK to the unit's serialized `unit.skills`,
so any change to what it answers (a skill gained, lost or re-levelled) must go through `register_unit_skills`,
`register` / `deregister`, `grant_skill` / `ungrant_skill` or the attachment equip / unequip (all of which end in a
bump). A direct write to `EffectRegistry._effects` or `_by_unit`, or a direct edit of `unit.skills` during play, is
invisible to an open memo: it keeps serving answers computed before it. The Spirit Master view
(`EffectRegistry.with_spirit_master_view`) is the one in-place writer, and it is safe for another reason: it puts
the registry back exactly and sets the memo aside (`Movement._query_memo = nil`) while it is open (fix round F4).

**A cost reducer** (checked, stage 7: Syphon, Harvest) joins Catalyst in the cast-cost seam's first stage,
`Spells.offer_cost_reducers` (`Spells.offer_catalyst` is its alias), which every door that charges a cast calls before
any payment: `Spells.pay_cast_cost` (the channel door and both swift doors) and the Liastrum Transmuter and
Runefold Acquisition doors. Offers come in a fixed order (Catalyst bearers, Syphon, each Harvest copy), each only
while the price is above 0; an accepted reduction is applied by the `commit()` the door runs once the cast has
paid and before it resolves (`Spells.pay_cast_cost` runs it at the payment; Liastrum Transmuter and Runefold, which
charge their own price and then make a free nested cast, arm it with `Spells.commit_at_payment` so it runs at that
nested cast's payment, and disarm it on a refusal). Add its potential to `Spells.catalyst_min_cost` (through
`Spells.discard_reduction` for a discard), so the affordability readers see it: `Spells.cast_cost_affordable`
(`Spells.can_play_spell`), the reactive scan, Transmuter's list, Runefold's list and gate, Liastrum Decimation's X
range, the unit pickers of Dimension Breach, Answer the Call and Back for More, the bot's `_cast_route` and
`Bot.discharge_fodder`, and the agent's price line; they pass the spell's name. A discard reducer never takes a card
the spell itself needs from the hand (a `card_name` slot with `source = "hand"`): the doors pass those answers as
`reserved` (`Spells.hand_reserved`), and a reading before the answers keeps `Spells.hand_slot_need` cards out. A
bot seat counts a discard only where it would be asked (`Spells.discards_offered_to`, the offer's own gate; a door
that never asks a bot passes `bot_ask = false`). A spell keyword such as Harvest is a field on the spell's
definition (`harvest = N`).

**`optional_discard`** (stage 7) is the generic "you may discard a card" prompt: a pick from the seat's own hand plus
a decline, `context.source` naming the ability and `context.candidates` the cards offered; the answer is
`{ card_name = X }` or `"decline"`. A cost offer also carries `card_name` (the spell), `cost`, `reduced_cost`,
`reduction`, `cancel_on_no` and `cast_cost = true`. It is hand-gated in the agent view (an offer can reveal a card in
hand), declines by default for the bot (`M5.optional_discard` decides), and is class B on reload.

**An attack skill paid with a card** (Discharge Spell) is the Fervor shape with a `card_name` slot from the hand
(`APSkills.skill_slots`); gate it in `APSkills.can_use_skill` (no such card, no target) so the menu never offers a
walk that aborts, and check both answers in the resolver before the card moves.

**An area skill's bot gate** (fix round F1 of stage 5): `Bot.tremor_gain` prices each victim with
`Bot.hazard_value` (a defeat costs the victim's whole `Bot.kill_value`, a survivor its chip share), after the bot's
static damage read (`_defence` / `_mitigate`: Resistance unless the source is Relentless), and vetoes a use that
defeats the bot's own Seeker. Reuse it for the next area skill rather than comparing raw health.

**A new prompt (decision type)** (checked, stage 3, `ability_choice`) needs about 11 edits in 6 files, and no
tutorial lesson (`Tutorial.lesson_key` falls back to `"effect"`):
- `lua/flow.lua`: `Flow.CLASS`, and the `LOST_WHAT` label (or `_lost_what`) for a class-B notice;
- `lua/ui.lua`: a `UI_Decision.show` arm, a show function, and `DECISION_BTN_CHOICES`. A card-pick panel
  registers its type through `_show_card_pick_panel`'s `decision_type`. A `waiting_text` entry is needed when the
  other seat should see more than nothing; `TURN_OWNER_TYPES` only for a seat's own turn prompt, never for a
  reaction. Routing to the owner's seat is the default, and only the roll prompts are exempt;
- `lua/test_harness.lua`: the `S37_RENDERABLE_TYPES` list;
- `lua/agent_view.lua`: `AB.CHOICE_CLASS` (`s164` scans for every raised type), a `FULL.<type>` row builder,
  `AB.CHOICE_INFO.<type>`, and `AB.GIVE_UP_LAST` when there is a decline;
- `lua/bot.lua`: `Bot.GENERIC` (it needs an answer that works with an empty context, for `s81`), and
  `Bot.SPECIFIC`;
- `scripts/agent_bridge/core.py`: `PROMPT_HELP`.

The counts in `s68` and `s81` then change. A generic choice that several cards can use exists:
`Templates.ability_choice` (`ability_choice`, labelled buttons by `context.source`).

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
`EffectRegistry._dispatch_legacy_skill`; handlers must be safe to register twice (reload): `Events.on` does not
dedupe by source id, so call `Events.off(source_id)` first (Stone's Dominance), or register nothing and read
`State._legacy_effects` (serialized) where the effect runs (Bloodboil, `Legacies.seat_has_legacy_skill`). A
once-per-activation latch belongs on `State.current_activation` (it is saved with it); a check that runs after the
attack's retaliations (a priority-4 `on_attack_outcome` continuation) must use the activation the attack was made in,
`result.activation` (stamped by `Combat.note_attack_dealt`; `false` for none), not the one current when it runs: a
retaliation may have ended it (stage 10 review fix). A legacy "draw a card" goes
through `Legacies._draw` (the s37 fence allows one `Phases.draw_card` in legacies.lua). To read how much damage one
attack dealt, use `Combat.attack_dealt(result)` on `on_attack_outcome` at priority 4 (after Rend's extra damage);
an apply that is part of an attack but names no attack context passes `dealt_for = result` (stage 10). Check
`spec/s197_unknown_cards_warning_spec.lua`: a test there may use the legacy as the "unsupported" example.

**A Seeker deck** (making it selectable, once its cards are built): see "Adding a Seeker deck" below.

**The bots** need explicit entries: an AP skill missing from `Bot.SKILL_KINDS` is never used (kinds: attack,
heal, utility, grant, point, charge, area); every unit skill
needs a `PP.SKILL_TAGS` row (`s104`); attack skills need `SKILL_MODEL` (`s88`); a spell with no definition is
excluded.

**An unknown card today is inert** (no error found): a deploy or equip drop says "Unknown card." and returns
the card; an action drop says "Not a spell card"; an unknown seeker or legacy sits in the deck and gives no echo.

## Adding a Seeker deck

(checked, Nar'Tak stage 15, 2026-12-08: every place a seeker key is read, found by searching the whole repo for
`ingor` and `liena`; amended in its fix round.) Do this after every card in the bag is supported (no `unsupported`
row left), because the bot's auto-pick draws from the menu. Mad Jonru's values are given (done in his stage 13, S225,
2026-12-09, following this list).

0. **Cross-check the deck's cards** (step 0 above): `scripts/crosscheck_cards.py compare` with no unsettled row for
   any card of the box. Nar'Tak's fix round found Striga Hunter's Defense and Health swapped this way.

The engine (one row does most of it):
1. **`SEEKER_LIST` in `lua/setup.lua`**: `{ key, name, faction, guid }`, inside its faction's group (the panel prints
   a heading at each faction change, so a row away from its group prints a second heading). The key is
   `[a-z_]+` (`scripts/gen_seeker_decks.py` parses the table with a regex); `guid` is the box in the mod
   (`nartak_deck_box` / `jonru_deck_box` in `mod_extracts/global_script.lua`'s `setupVeteran` table: `c6c7e7`,
   `ec27f7`); it must be a top-level object of the mod's save (`getObjectFromGUID` finds it; the mod keeps the boxes
   off table at x = 180). Mad Jonru's cards are Conclave (`CON-`), so his row goes in the `spheres` group. From that
   row, with no other edit:
   - the panel row and its two buttons: `Setup.init_ui()` builds the panel from `SEEKER_LIST` at load and
     `main.lua` appends it to the UI. **No XML file holds it**, so nothing is synced into the mod and no live step
     is needed beyond a normal build;
   - the button handlers `onSeekerRed_<key>` / `onSeekerBlue_<key>` (the loop at the end of `setup.lua`); no
     `.luacheckrc` entry (they are assigned through `_G`);
   - the confirm button's unpack (`SEEKER_BY_KEY[key].guid` -> `Setup.unpack_deck_box`);
   - the bot's auto-pick (`Setup._auto_pick_bot_seekers` draws from `SEEKER_LIST`);
   - the teardown's refusal set (the box is never destroyed by a new game).
2. **The panel's height** (`seekerPanel` in `Setup.init_ui`): a row is 28 + 3 spacing, a faction heading 20 + 3.
   `spec/s225_jonru_deck_spec.lua` D2 computes the need from the XML: 643 for 12 seekers in five groups (the panel
   is 646; 11 needed 612); a thirteenth row needs 674. The seeker count is pinned in more places, all moved by a
   new seeker: s210 and s225 D2 (13 rows = 12 seekers + Skip, 5 headings), s210 and s225 D4 (the auto-pick's pool,
   11 = every seeker but the other seat's, and the index it picks), `s87` (12 decks), and the docs below.
3. **Every card in the box's Deck resolves** through `CARD_ID_MAP` to a `CARD_DB` row (`lua/card_id_map_overrides.lua`
   for the bag's own sheets). Mad Jonru's need `scripts/fix_pack_card_ids.py` to have patched the mod JSON BEFORE
   `gen_seeker_decks.py` (step 7) reads it: his box ships the official ids 18000-18031, which collide with older
   cards, and the patcher renumbers them 92800-92831 (`docs/dev/mod_patches.md`). The Seeker card must
   be `card_type = "seeker"` and the legacy `"legacy"` (`classify_seeker_deck_card`: anything else stays in the
   deck); the legacy's `echo_cost` is the starting echo (20 for both new decks) and its handlers are registered by
   the unpack itself (`EffectRegistry.register_legacy`).
4. **The Models bag**: each standee's nickname, less TTS's " <n>" suffix, must be its card's name, or the deploy
   cannot bind it (`Bridge.STANDEE_NAME_ALIASES` for a mod typo, and its two copies named there). The Nar'Tak bag's 16
   all match.
5. **The Terrain bag**: each token's nickname must be a `CARD_DB` terrain row (`Placement.NICKNAME_ALIASES` for a
   mod spelling). Nar'Tak's five are Astarian Pathways; Mad Jonru's five are Deathshroud Mire, the same five tokens
   (texture and scale) as Vorendal's box.
6. **Bot tables** are per skill and per card, never per seeker (M7's seeker-specific play at code key `hard`, the menu's Normal, is keyed on skills
   and card names), so nothing is added for the seeker as such; the per-card work is in the sections above.

The headless harness (`scripts/bot_match/`):
7. **`python scripts/gen_seeker_decks.py`** (reads `SEEKER_LIST` and the mod JSON, read only) rewrites
   `scripts/bot_match/seeker_decks.lua`: the box's 32 CardIDs in its own order and its standees' scales. Diff it:
   only the new key should appear. `scripts/bot_match.py` takes its seeker list from that file, so a new seeker
   changes its seeded pairing draws (`rng.choice` over the list): a run made before it is not comparable seed for
   seed with one made after. Pass the old list with `--seekers` to reproduce an earlier baseline.
8. **Terrain**: `scripts/capture_terrain_fixture.py` needs a `PAIRS` entry holding the key (with an odd count the
   new one pairs with one already captured; `plan()` keeps each seeker once; Mad Jonru pairs with Vorendal). The capture is LIVE (the session
   owner's): `python scripts/capture_terrain_fixture.py --seekers <key> --out scripts/cache/terrain_fixture_<key>.json`,
   then `python scripts/gen_terrain_fixture.py scripts/cache/terrain_fixture_<key>.json --keep-existing` (the other
   seekers' blocks are kept word for word, and the file's header then names which seekers came from which capture).
   Until then a box whose tokens equal another box's can borrow its pieces: `Game.TERRAIN_STAND_INS` in
   `scripts/bot_match/game.lua` (Nar'Tak borrowed Auric's until his capture of 2026-12-08; Mad Jonru borrows
   `"vorendal"`'s since 2026-12-09, his tokens being the same five), read through `Game.terrain_of` by the harness and the connector's mirror world;
   remove the row once the capture is in (`s87` checks that every deck but jonru has its own capture and that the
   table holds only jonru's row: move that test back to "empty" with the capture).
9. **Do not add the key to `V.SEEKERS` in `scripts/bot_match/value.lua`**: those are the learned value model's
   one-hot inputs, trained on the first ten; a new seeker reads as all zeros there. Its deck-profile inputs `p_own_*`
   / `p_opp_*` are worse: the model's `profiles.lua` has no row for it, so for the look-ahead seat they are absent,
   which the model reads as missing (NaN), not as zeros. Expect that seat to judge a game with the new seeker
   poorly until a model is trained with it.

The connector (`scripts/agent_bridge/`):
10. `SEEKERS` in `session.py` (the CLI's `--*-seeker` choices and the MCP tool's enum read it).
11. `data/card_effect_tags.json`: a `cards` entry per new card (type, cost, tags from the vocabulary at the top,
    `why` = the card text that earns each tag, a `doubts` entry for a judgment call) and `decks.<key>` (the 32 cards
    of the box, Seeker and legacy included). `scripts/bot_match/intent.lua` reads the tags too.
12. `COMBOS[<key>]` in `scripts/agent_bridge/decks.py` (card text only), then `python scripts/agent_bridge/decks.py`
    to rewrite `DECKS.md`; `test_r16` caps the file's size (raise it by the new guide's bytes).

Specs and tests:
13. `spec/s87_bot_match_smoke_spec.lua` pins the deck count (12) and which deck borrows terrain (jonru, until its
    capture);
    `spec/s210_nartak_deck_spec.lua` (and `spec/s225_jonru_deck_spec.lua`) is the pattern for the new deck's own spec (menu row, handlers, auto-pick pool,
    the confirm's GUID, the bag's counts, the real unpack's legacy / echo / Seeker); `scripts/agent_bridge/tests/
    test_seeker_deck_tools.py` checks that the menu, the harness, `session.SEEKERS` and the tags' `decks` name the
    same seekers.
14. Docs: the key lists in `docs/dev/driving_the_game.md` (Step 0 and the seeker table) and `docs/TODO.md`; the
    seekers line of `docs/release/workshop_description.md` ("Seekers: the ten before Fury and Dread, Nar'Tak
    Bluebane and Mad Jonru, Starving Maw"); the seeker count in `docs/architecture/game_sequence.md` (step 3, "12
    seekers").

Live (the session owner's): start a game the way a player does with the new seeker on a seat, check the panel row,
the unpack (the deck count, the Seeker and legacy slots, the starting echo, the standees on the tray, the terrain on
the tray), then the terrain capture above.

## Discarding off the top of a deck, and units deployed exhausted

(checked, Mad Jonru stages 1-2, 2026-12-08)
- **A mill** ("discards the top N cards of their deck": Unnerve, Mind Drain) goes through `Templates.mill(pk, n,
  source, on_done)` (`lua/effects/templates.lua`): min(n, #deck) from the top to the discard at once, the physical
  cards through `Phases.mirror_deck_takes_no_shuffle`, `on_card_discarded` per card with `source`, one chat line, and
  `on_done(names)` once with the cards that left. An empty deck discards nothing and is no loss. The harness counts
  it (`milled:<source>`, `scripts/bot_match/usage.lua`). Salvage (`pack_spells_b.lua`) predates it and keeps its own.
- **A unit deployed exhausted by its own text** (Drained) is read from the card by `Bridge.deploys_exhausted(name)`,
  ORed into every unit constructor's `exhausted` (`Bridge.place_unit`, `Bridge.deploy_unit`, `Spells._deploy_unit`,
  skills.lua's summon). A new constructor (a table literal with `deployed_this_round = true`) must call it too:
  `spec/s212_jonru_simple_units_spec.lua` DR6 is the census. `Bridge.place_unit` marks the model
  (`HudCompat.set_activated`); the summon paths' claim already syncs the model to the flag.

## Forced movement and Heavy

(checked, stage 8, 2026-12-08) Heavy ignores a push, pull, place or swap that an enemy's effect makes
(`docs/decisions.md`, Nar'Tak stage 8). The gate is inside the primitives, so **a new forced-move effect must pass
its controller**:
- `Movement.force_push(unit_id, from, inches, { by = <seat or unit> })`, `Movement.force_pull(unit_id, toward,
  inches, standoff, { puller_id = ..., by = ... })` and `Movement.teleport_unit(unit_id, dest, { by = ... })`. `by`
  is the seat whose effect it is (the attacker's or bearer's owner, the caster's seat), or a unit (read as its owner).
  With no `by` nothing is gated. `spec/s205_heavy_spec.lua` F1 lists every `lua/**/*.lua` file (a recursive
  listing; the build order as the fallback), takes each `Movement.force_push(` / `force_pull(` / `teleport_unit(`
  call with its balanced argument text (a line commented out before the call, and the three definitions in
  `movement.lua`, are skipped) and fails on a call whose arguments have no `by` field (`[{,%s]by%s*=`: `pushed_by =`
  does not count) or pass `by = nil`. It does not check that the value is the right seat.
- An effect whose ONLY result is moving the unit (Telekinesis, both Amblis Transposition slots) does not offer an
  enemy Heavy unit as a target: a `candidate_filter` on the slot (`Spells.heavy_move_refusal(uid, pk)`) and a
  `refused_note` (`Spells.heavy_move_note(pk)`) that tells the caster's seat why ("... -- Heavy: ignores forced
  movement (not a target)"; on an empty slot it rides on the "No valid targets" line). The resolver's gate stays as
  the backstop. An effect that also deals damage (Knockback, Tremor, Heartstab Blast, Thunderous Devastation) keeps
  the Heavy unit a legal target.
- An ignored move returns `{ moved = false, heavy = true, moved_inches = 0 }`, writes nothing, fires no
  `on_move_resolved` and prints the line itself (`Movement.heavy_note`). Do not treat it as a blocked push.
- An effect that asks the controller how far to move (Knockback, Pull, Thunderous Devastation) checks
  `Movement.heavy_ignores(target, by)` first and raises no prompt.
- A swap that writes both positions itself (Swap Spellbound, Amblis Transposition) asks
  `Movement.heavy_blocks_swap(a, b, by)` before writing; `Movement.fire_swap_moves` is not gated.
- The current sites: Knockback (`registry.lua`), Pull and Repelled (`templates.lua`), Heartstab Blast, Telekinesis,
  Amblis Transposition and Thunderous Devastation (`spells.lua`), Teleport, Relocate, Swap Spellbound and Tremor
  (`skills.lua`). Not forced movement: granted moves, Trample Through, Rush of Salvation, Overrun's own move,
  charges.
- A bot or agent reader that predicts a push or a place should skip an enemy Heavy unit
  (`Movement.heavy_ignores(uid, seat)`), as `S3.forced_choice`, `P.plan_telekinesis`, `PP.deny_options` and the
  agent's area facts do.

## Reactions to a spell being played

(checked, stage 10, 2026-12-08) A reaction to a spell after it is played and paid that may **stop** it or must
**wait for an answer** (Spellbreaker; Bloodboil) is a provider on the seam, not an `on_spell_played` handler
(`Events.fire` cannot wait for an answer):
- Add `{ name = "...", offer = function(ctx, done) ... end }` to `Spells.SPELL_PLAYED_REACTIONS`
  (`lua/effects/spells.lua`), with `cancels = true` when the reaction exists to cancel the spell. The list is walked
  in order. After the first `{ cancelled = true }` the `cancels` entries are skipped and the others are still asked,
  with `ctx.cancelled = true` (Bloodboil: the spell was still played); the result stays that first cancel.
- `ctx` is `{ player_key (the caster), card_name, card_type, targets, door ("channel" | "proactive" | "reactive" |
  "recall"), cost (the echo paid), async, trigger_context (reactive only) }`. The active unit is `State.current_activation`.
- Call `done(nil)` (no effect) or `done({ cancelled = true, by = <unit or source> })` exactly ONCE on every path: a
  decline, a refused or clobbered prompt, a throw. The seam ignores a second call and reads a throw as nil, but a
  provider that never calls `done` stalls the cast.
- **Never call `done` from inside your own `pcall`**: the cast's continuation (resolution, the counter window) runs
  inside `done`, and a pcall around it swallows a throw that S138's stranded-card returns need to see. The seam
  holds a `done` given while the provider is still running; Spellbreaker's `guarded` / `flush` hold one given
  inside its own guards (`spec/s206_spellbreaker_spec.lua` SB6d, `spec/s138_owner_rulings_spec.lua`).
- A prompt is an ordinary decision (`Templates.ability_choice` serves for a pick of units or a yes/no). Its reload is
  class B and loses the cast in flight; give it a line in `Flow._settle_record` (Spellbreaker's is the pattern).
- Four doors call the seam: channel, proactive swift, reactive swift, and Spell Recall (`door = "recall"`, cost 0;
  S206 fix round, builder's ruling: a recalled spell is played). Runefold and Liastrum Transmuter go through the
  channel door. Spell Recall still opens no counter window; a cancel there leaves the card in the discard it came
  from, not banished. Mystic Reverberation's copies are not played and do not call it.
  `spec/s206_spell_reactions_seam_spec.lua` checks each door's order and exactly-once.
- An undriven bot seat (`State.bot_undriven`) is not asked: answer `done(nil)` before raising the prompt.
- Readers to update: the bot's `M5.ability_choice` (or the prompt's own `Bot.SPECIFIC` entry), the agent view's
  `CHOICE_INFO` facts and a mark for core.py's `prompt_key`, and `UI_Decision.waiting_text` for the caster's seat.

## A new effects file

(checked, stage 11, 2026-12-08, `lua/effects/nartak_spells.lua`) A file of spell definitions and resolvers, loaded
after `spells.lua`, `spells_swift.lua` and the pack files:
- `lua/_build_order.txt` (the build and the connector's mirror read it), `.luacheckrc` (its global),
  `scripts/bot_match/game.lua`'s `Game.MODULES`, and a `require` after `require("effects.pack_spells_b")` in every spec
  that has one (the specs that walk `CARD_DB` against `Spells.DEFINITIONS` fail without it). `spec/s73_f2_fixes_spec.lua`
  F-A reads the resolver files' source text: add the file there too.
- Channel resolvers go in `Spells._resolvers`; a swift's in `SpellsSwift._swift_resolvers`, or in `Spells._resolvers`
  when the swift has no reaction window (Brutal Outburst's route through the swift wrapper).
- Each basic or elite spell needs a `MysticReverberation.CLASS` row (`spec/s73_mystic_reverberation_spec.lua` F1).
- A no-target swift that affects a unit (the activating enemy) needs a row in `spells_swift.lua`'s
  `_ATTACKER_IMMUNE_EFFECTS` and `_affected_unit`, or Spell Immunity is never asked.
- `bot.lua` loads in specs that do not load the new file: name its cards by string there, and guard any call into it.

## An activation-wide ban and its readers

(checked, stage 12, Speak no Evil) A rule that forbids something for the rest of an activation lives on the
activation record (so it ends with the activation on every path and rides a save) and is read through one predicate
(`Spells.spell_ban`, `Spells.action_abilities_banned`). Readers that do NOT go through `Spells.can_play_spell`, and so
need their own gate: the reactive scan in `_check_timing_window_once` (gate before the hand scan: no prompt, no stalled
window), Spell Recall's resolver (above the `table.remove`), `Legacies.get_runefold_spells` (the picker), and for AP
abilities `APSkills.can_use_skill`, `get_grantable_skills` and `use_skill_from_grant`. Everything else (the hand drop
and its refusal line, the quiet-point and step lists, Echo of Sarstan, Liastrum Transmuter, the bot's castable list and
skill menu, the agent's hand rows) inherits through `can_play_spell` / `can_use_skill`. A sub-activation is a fresh
record (S276: except Protection's uses, Stone's Dominance's latches and, in the unit's own activation, `skill_usage`,
shared with the activation it happens in: `Actions.share_with_outer`):
decide whether the parent's ban holds in it (`Actions._saved_activation`). Show it at the HUD
(`action_context` in `Phases._prompt_action`, the banner in `UI_Decision._show_action_choose_action`, and drop the
hint for what is banned). A spell ban also binds skills that PLAY a spell for every unit, not only the banned one: mark
the definition (`plays_spell`, Spell Recall) so `can_use_skill` never lists it. The agent's note must reach the agent:
a field the view sets is not shown until `scripts/agent_bridge/core.py` prints it.

## A new Quicken condition

(checked, stage 13, For Hate's Sake) A condition is a branch of `Spells.quicken_holds(pk, def)` named by
`def.quicken.condition`, reading a record on the activation (it ends with the activation and rides a save). Record it
at the door where the event happens, per seat when the text says whose (`channels_played_by`,
`Spells.mark_channel_played`: the channel door `_cast_after_payment`, Spell Recall, and the proactive swift door's
channel branch, which no channel reaches today, `spec/s79_rulings_spec.lua` QK4'). Everything else inherits: the channel-limit skip and the
owner's-activation skip in `can_play_spell`, the quiet-point list (`SpellsSwift.proactive_window_swifts`) and the
agent's `AB.window_triggers` (add the field to its `castable_without` list so the window says why the card is
castable). The bot's quiet-point policy (`Bot.proactive_swift_choice`) casts a quickened card only on a plan.

## A granted action fixed on one target

(checked, stage 13) An `ap_action` grant (one action, the door consumes it) can be narrowed by flags on the entry:
`attack_or_charge` (attack or charge only: no move, no skill, no shift) and `charge_target_id` (the charge targets
listed and accepted). Each flag is read in four places, all needed: `Phases._granted_charge_shift_offer` (the list),
`Phases._run_granted_ap_action` (the prompt's context, the refused move and skill answers), the door
`Actions.execute_granted_ap_action` (before the debit), and the readers of the prompt:
`UI_Decision._show_action_granted_ap_choose` (no "move" verb), the bot's `_granted_ap_answers_normal` (no move rows;
the charge at code key `normal`) and the agent's `granted_options` / `AB.grant_check`. A grant cast outside the caster's own activation is
driven at once through `Spells.drive_grant_if_out_of_turn`.

## Deploying a unit in a defeated unit's place

(checked, stage 14, Triumph Over Weakness) Use `ConvokeFallen.deploy_in_place` (`lua/effects/convoke.lua`): the point
(the centre, else the nearest legal point within 1"), the card out of the deck or the hand, `Spells._deploy_unit`, the
kit moved equip-first, and the physical dock once the card is bound. It must run inside `Combat.process_defeat`'s
`_after_defeat_window` (after the mastery award, before the relic and discard sweep): a continuation registers a
successor in `data.in_place`, or the defeat's own caller passes one as `opts.successor` (async arm only; it goes
first). A spec of the physical mirror spies `Bridge.take_card_to_deployed_area`, `Bridge.move_card_to_attachment_slot`
and `Bridge.attach_relic_to_unit`.

## The live check of a card: a short set-up scenario

The default since the first content sweeps (the legacy repository's driving notes say the same): one short scenario
per card or skill, in a real game, with the real buttons. Not a whole game played to reach the card.

1. **Reach the phase honestly.** Start through the menu chain (`docs/dev/driving_the_game.md`, Step 0) and let the
   game run to the phase the card needs. The quick way: a vs-bot game with `State.bot_players.player1 = true` so the
   bot does both setups, then `State.bot_players.player1 = nil` and `UI_Decision.show(State.pending_decision)` at
   your first prompt. Setup, the mulligan and the bid are then real.
2. **Seed only the thing under test**, on top of that game: the card in the hand, the echo to pay for it, a unit
   moved into range, health low enough for the branch to be reachable, `Combat._die_override` (the value) with
   `_die_override_persist` (true) when the branch needs a hit or a graze. Say in the hand-off what was seeded.
3. **Check the preconditions before firing**: the attack validates, the target is in range, the handler is
   registered. A scenario that cannot trigger reads as a bug.
4. **Fire it the way a player does**: the button's own global through the bridge, or a real click or drag with
   `scripts/mouse/` when the path under test is the click itself (hit areas, covered buttons, drops).
5. **Read the result twice**: live state and the game log (`GameLog.lines(n)`) from the VM, and a screen capture of
   what the player sees. They fail differently.
6. **Clean up**: clear the die override, remove seeded units, and say what is left on the table.

Make the assertion able to fail: a hand where the chosen card is not the last card, a target that is not the only
legal one, a second copy of the unit so "each" and "one" differ.

A whole game by hand is still worth one run per deck (Nar'Tak: 2026-12-08, five rounds by real mouse). It found what
no scenario looked for: the bot mulligan losing cards in flight, a dragged unit staying where it fell in hot seat,
the ACTIVATING marker covering the Target button. It is the wrong tool for covering every card: about an hour a
game, and the dice decide which cards come up.

Real-mouse notes (top-down camera `lookAt({position={0,0,0}, pitch=89, yaw=0, distance=52})`, 1920x1080: screen =
(960 + 18.4 x, 541 - 18.4 z)):

- Grab a standee by the lower half of its base. The health bar above it takes the grab on the upper half.
- A drag that does nothing: the game may have switched to another tool (the line tool was seen twice). F1
  (`key.ps1 -Vk 112`) selects the grab tool again. Or the move is refused: tall terrain on the path.
- The prompt's buttons move with their number and labels. Capture the panel before clicking.
- The full busted run on all cores starves the game: bridge calls time out and clicks are lost. Do not drive the game
  while it runs.
- `screenshot_tts.ps1` without `-NoActivate` can hang the game window when the game already has focus. Prefer
  `-NoActivate` and put a `timeout` on the call.

## Banishing a card

(checked, Mad Jonru stages 3-5) A banish pile has ONE writer: `State.banish_cards(by, owner, cards, opts)`
(`lua/state.lua`). It adds the cards to `owner`'s banish pile, then reports them through the seam,
`Spells.note_banished` (`lua/effects/spells.lua`), which fires `on_cards_banished` with
`{ by, owner, cards, from, source, phase, defeated, settle, unit_id }`: `by` is the seat whose effect banished,
`owner` the seat whose banish pile took the card, `from` the zone (`"discard"`, `"deck"`, `"table"`, `"hand"`),
`source` the effect's name, `defeated` for a unit banished as it is defeated (Reaper's Edge), and `settle` for a
reload's settle of a terminal the save caught before it ran. A settle completes a banish nothing reported yet, so
Echoing pays it; the game log, the agent view and the harness counter skip it (a load is no event at the table).
Echoing (`Templates.echoing_on_banished`), Salvage the Flesh, the game log, the agent view and the harness counter
(`banished:<source>`) read it. Move the physical card after the call (the Bridge stacks it by `#banish`).
`spec/s213_jonru_banish_seam_spec.lua` BS11 reads every engine file and fails on any other write to a banish pile,
however it is spelled (`table.insert`, `b[#b + 1] =`, an alias of the pile, a player record indexed by a computed
key such as `odata[e.pile]`); reads (`#...banish`, `ipairs(...banish)`) pass, and a line that names a `banish` field
that is no pile carries `-- banish-census: not a pile`. `opts.report = false` adds without a report; BS11 allows it at
two sites only: the bid (`lua/bidding.lua`, a cost, reported per card on the older `on_card_banished`) and Choice of
Brutality (reported after its physical take confirms the banish).

To play a spell out of a discard pile (Reclaim Spell; Expropriate later), use `Spells.cast_from_discard(pk, owner,
name, opts, on_done)`: it stages the card in the caster's hand, raises its own target picker, plays it through
`Spells.play_spell` (paid unless `opts.free`), ignores the one-channel limit with `opts.extra_channel`, and banishes the
card to its owner's banish pile after it resolves (unless `opts.banish_after == false`). Its nested record settles a
reload.

## Known traps

- Fervor's echo limit is the level since stage 3 (`APSkills.echo_max`).
- A spec that answers a prompt by type at activation start (`Phases._action_activate`) now meets Stance first
  when a Knight of the Takras is activated.
- Level-blind constants remain: Overwatch +2, Catalyst -2 (`templates.lua`). Syphon, Harvest and (since S211) Aura of
  Fear read their level (a `stat_aura` with `per_level = true, negate = true` is a penalty of the level).
- Specs that pick "some card" by iteration order may start picking a new card (`combat_spec`, `endgame_spec`,
  `s35`, `s50`, `s193`).
- Griza and Liena are deck keys, not both Seekers: Liena, Who Dreams is a legacy (its Seeker is Kar-Mamok), and
  Griza's legacy is Ihreniv.
- Card faces in a deck bag carry no names. They can be named by comparing each face with the deck builder's card
  image; in November 2026 the pictures were identical. A bag whose ids collide with older cards needs
  `scripts/fix_pack_card_ids.py` first (`docs/dev/mod_patches.md`).
