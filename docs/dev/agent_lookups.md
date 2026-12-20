# Agent lookups: `threats` and `combos`

The playing agent calls these two lookups itself, instead of being told everything in every reply. The design is in
[seeker_guides_framework.md](seeker_guides_framework.md), "The three parts".

- `threats deck` says what the enemy's deck can still do, by effect class.
- `threats <your unit>` says what could punish that unit this round.
- `combos` shows a short sheet on how to play the agent's own Seeker. It is built in `combos.py`; its data and writing
  rules are in [agent_lookups_combos.md](agent_lookups_combos.md).
- One pointer line in the view names `threats <your unit>` at the moment it may change a choice.

Code:
- `scripts/agent_bridge/threats.py`: the classes, the profile, one unit this round, and the pointer's condition.
- `core.py`: the switch, the commands and their counts, the start line, the pointer hint, and LOW HEALTH's card set
  while the switch is on.
- `session.py`: what a re-pairing carries.
- `audit_hints.py --pointer`: the pointer's measured rate.

Tests: `tests/test_threats.py` and `tests/test_lookups_wiring.py`.

## The switch

The lookups are off by default. They are turned on by `AGENT_BRIDGE_LOOKUPS=1`, `cli.py serve --lookups` or
`mcp_server.py --lookups`. None of these is in a help text.

While off, every existing reply is byte-identical to the connector without the lookups. `test_lookups_wiring` checks
this in three ways:
- It renders every recorded golden reply (`tests/fixtures/recorded_golden.json.xz`: 241 recorded decisions, each in
  full and as an update, 482 replies) with the switch off and compares them.
- With the switch on, the only added line is the start line, on a fresh seat's first reply.
- On the real views in `strategy_real.json.xz`, every hint line is the same on and off, except the pointer.

## The commands

The old answers stay exactly as they were, with the switch on or off:
- bare `threats`;
- `threats <enemy unit>`;
- `combos <unit>`.

Added while the switch is on:

| command | answers |
|---|---|
| `threats deck` | The enemy's profile by class. Classes come in the order of what decides games: removal, damage without a roll, forced movement, exhausting a unit, extra attacks and refreshes, cancels, reach, healing, cards coming back. Each class line lists:<br>- the cards with copies still possible, most first, each with its echo cost (and the cost from its discard when a reuse effect can play it) and its sentence of printed text;<br>- what is in play: units on the table (their skills and attachments now), its Seeker when it is off the table, its Legacy. When nothing of its deck is left in that class, the count says "in play only" and the units follow with no second "in play:".<br>Classes with nothing in them share one line. Spell-damage raisers (Empower Spell, Witchcraft and its half-health bound, Frailty) get one line. |
| `threats <your unit>` | What could punish that unit **this round**, on public facts (below), class by class, then the old answer for that unit. |
| bare `threats` | The old answer, then one line naming `threats deck`. |
| `combos` | The sheet of the seat's Seeker (`combos.sheet`), or the old answer when the Seeker has no sheet. |

Every call is counted per form and outcome in `summary.lookup_calls`, with the switch on or off, so two arms can be
compared:
- The forms are `threats deck`, `threats <own unit>`, `combos`, `threats`, `threats <enemy unit>` and
  `combos <unit>`.
- The outcomes are `answered`, `refused` (a bad argument, nothing to read, the old answer's error) and `failed` (an
  error; counted in `trigger_failures` and answered as the switch off does).
- `pointer_shown` counts the pointer lines.

`summary.layers.lookups` says whether the switch is on.

The lookups read the last view the bridge rendered and the `deck enemy` answer (`Core._enemy_piles`, one query per
enemy public state and round). They read no view of their own: with no view yet, `threats deck` says so. A re-pairing
(`session.carry_numbering`) carries:
- the last view, so a new Core asks for nothing the old command did not;
- the counts;
- the units looked up this round;
- the start line's flag;
- the pointer's state.

`threats.py` and `combos.py` are loaded when first needed. An install without them answers as the switch off does. The
Claude Desktop bundle ships both, with `COMBOS.json` and the card data they read (`scripts/build_mcpb.py`).
`test_build_mcpb` runs the lookups from a staged bundle alone.

The first decision reply of a game carries ONE start line: `LOOKUPS AVAILABLE: ...`, naming `threats deck` and
`threats <your unit>`, followed by `combos.start_line`'s sentence when the Seeker has a sheet. Its prefix differs from
the pointer's.

## This round, on public facts

A card counts as a threat now only if public facts allow it (`threats.judge`):
- **A way to play it now.** A card of its deck has up to two ways: from hand, at its printed cost, which needs a card in
  the enemy's hand (its PUBLIC hand size, never its contents: with 0 in hand the card is "later, needs a draw"); and
  from a discard through a reuse effect, at that effect's printed cost ("spending 1 extra echo", or "without spending
  echo" plus the playing card's own cost). The enemy picks, so the card is "now" when ANY way is payable with its echo
  (Liastrum Discharge: 3 from hand, 4 from its discard). Its Seeker off the table: its deploy cost. Units, items and
  relics already in play need neither. A unit on the table that has activated cannot attack, move or push again this
  round.
- **The unit's own defences**, where printed text makes them apply:
  - Spell Immunity: it may ignore a spell.
  - Heavy: it may ignore forced movement.
  - Resistance and Shielded take damage off every damage without a roll, "deal N" and "suffers N" alike (below).
    Helm of Wrath's Resistance counts only at half health or less; Shielded only while the unit is refreshed, and a
    verdict never rests on it (below).
  - Persist: if not exhausted, it may exhaust to survive at 1.
- **The card's own limits**: "a non-Seeker unit / enemy" (also "non-Seeker refreshed unit") or "non-Fallen" target;
  Pact of Demise's own ally must be a non-Seeker engaged with the target, of its rank or higher (its "non-Seeker" is
  that ally, so the rank rule is what takes a Seeker out: no non-Seeker unit is legendary); Dire only from the unit
  engaged with it. A unit on the table is judged skill by skill (Cursehost Boar: Death Throes needs a position, Dire
  only an engagement).
- **Exhausting a unit**: an already exhausted unit cannot lose this round's activation again. "Exhaust a basic enemy"
  takes a basic unit only; a row that shows no rank is "depends", never safe. "If it recovered 5 or more health this
  way" needs the unit to miss at least 5 health (Twisted Charity heals it to full first). Overwhelm depends on its
  ranged attack, and only a defender of its rank or lower; for a Reckless Researcher not on the table, its card's
  printed rank decides.
- **A retaliation** (Counterattack, Riposte) depends on this unit attacking that enemy and scoring a hit (or a graze).
  It answers whether that enemy is refreshed or exhausted. For a unit not on the table (in the deck, or its Seeker off
  the table) it reads "once that unit is in play".
- **Left as is, toward warning:** Dire and a retaliation are still listed for a unit that has already activated this
  round, although it does not activate or attack again before the round ends.
- **Heavy** ignores pushing, pulling, placing and swapping. It does not stop a unit being taken over (Entrap the
  Mind).
- **Positions the view does not measure** ("within 3 inches", "nearby", "of that husk", the swap's 10 inches) are
  stated as conditions and never judged.

`threats <your unit>` sorts each class into groups:
- now;
- not this round, with the enemy's echo;
- cannot affect it (and why);
- depends on what the view does not settle.

How damage without a roll is reported:
- **The verdict** "could defeat it alone this round" uses the unconditional printed amount, plus the most a spell is
  raised by an enemy unit still to activate, less the unit's own Resistance. It comes first on its line, so a list cut
  to its first names ("+2 more (3 copies)") still says that the unit can be defeated.
- **A conditional larger amount** goes under "depends" with its condition. Example: Liastrum Discharge's "deal 4
  damage instead" if a hit was scored on it this activation.
- **A varying amount** is shown with the rule that sets it. It counts toward the verdict only when a stated bound
  reaches the unit's health:
  - X paid in echo: at most the enemy's echo, +2 at 6 or more;
  - the cost of a card from its deck: the dearest card on its known list;
  - that spell's cost: its dearest healing spell.
- **"Suffers N damage"** (Dire, Death Throes, Hazardous) is judged like "deal N": the unit's
  Resistance and Shielded take it off, unless the effect's own text says the damage cannot be reduced, prevented or
  ignored, or the dealing unit on the table has Relentless (owner, 2026-12-20). This is what the engine does: every
  such damage goes through `Combat.apply_damage` (`lua/combat.lua`), whose pipeline runs the reduction handlers of
  `lua/effects/templates.lua` whatever the source; Dire and Noxious Fumes (`templates.lua`, the `on_activate_aura`
  handler), Death Throes (the `aoe_damage` handler) and Hazardous (`lua/terrain.lua`) all use it. Relentless is
  `Combat.is_relentless`, read on the dealing unit.
- **Shielded and the unit's own activation.** Shielded holds only while the unit is refreshed (`own_refreshed`), and a
  unit is exhausted the moment its activation starts (`lua/actions.lua`). So damage dealt on its own activation start
  (Dire, Noxious Fumes, a Hazardous tick there) meets no Shielded, and neither does Hazardous damage on entering
  (its own move; a push onto the terrain is the only other way in, and the lookup counts the common case). Death
  Throes, spells and skills meet Shielded while the unit is refreshed.
- **A verdict never rests on Shielded.** A refreshed unit's Shielded holds only until it activates, and the enemy can
  still cast a spell after that, when Shielded does nothing. So a source that is less than the unit's health only
  thanks to Shielded is listed among the lethal ones, with its own words: `Twin Flames x3 [2 echo] (2 +1 raised = 3;
  survives only while refreshed (Shielded 2))`. Resistance holds all round and is subtracted without condition
  (`threats.hard_reduction`). An absorb or area Resistance is named only when it saves the unit without Shielded.
- **Allied absorbs** count where the engine applies them (owner, 2026-12-20). When a source could defeat the unit,
  the verdict stays, and the allies that would save it are named, in the view's way for attacks ("kill X% while E4
  absorbs"):
  - `unless absorbed: M9 Protection 1 (if within 1 inch of it, with an absorb left)`: an ally whose printed text says
    it "may absorb damage that would be dealt to a nearby ally" (Protection: 1 inch, N times per activation) or "to an
    ally within N inches" (Martyr's Vexillum). It takes the damage before the unit's own reductions, up to its own
    health; the rest goes on to the unit, still reduced (`templates.lua` `_create_protection_handler`, FAQ p34). An
    ally whose health is too low to save it is not named.
  - `1 less if within 1 inch of M9 (Guardian's Aegis: area Resistance 1)`: an ally whose text makes "Resistance N
    skill ... active for this unit and all nearby allies" takes N off, like the unit's own Resistance
    (`templates.lua` `_create_damage_reduction_aura_handler`, other allies within 1 inch).
  - When it saves the unit from only some of the sources, the shorter side follows its name: ", enough for: A, B" or
    ", not enough for: C". An ally that saves it from the same sources as the one before it says ", the same". At
    most three allies of each kind are named (those that save it from the most first), and the rest are counted
    ("+2 more"). The lethal list is never written again per ally.
  - Nothing is named for a Relentless dealer, and a unit never absorbs for itself.
  - **Left as is, toward the lethal verdict:** each absorb and each area Resistance is judged alone, so a Protection
    that saves the unit only together with a nearby Aegis is not named.
  - Where the engine offers them: Protection and Martyr's Vexillum answer every damage applied with a continuation
    channel (`Combat.apply_damage` with its fourth argument): spells (`Combat.apply_damage_seq`), skills, Essence
    Burst, Dire and the other activation-start damage (`actions.lua` drains `on_activation_start` on its async arm),
    Death Throes on a defeat the engine waits for, and Hazardous on the unit's own move or activation start. They are
    not offered on a Hazardous tick from a push or other forced move, or on Death Throes from a defeat resolved
    without waiting (`terrain.lua` `apply_hazardous_damage`, the sync arm of the `aoe_damage` handler); both depend on
    a position, so the lookup never gives them a verdict anyway. A printed cost the bearer pays (Fang of the Damned's
    3) is applied without the channel, so nothing absorbs it (`actions.lua`). The area Resistance is a reduction and
    meets every damage.
  - What the view does not carry, so each name keeps its condition: base sizes and line of effect (the engine's
    "within 1 inch" is rim to rim, with line of effect; the view has only each unit's centre), and the absorbs each
    Protection has left this activation (`State.current_activation.protection_uses`; a new enemy activation starts
    them again).

The reply stays within 1,800 characters by construction (`threats.UNIT_STEPS`). Every group names at most four
sources and counts the rest. When the reply is still longer, it is rendered again with less detail, step by step:
three names a group and no phrases, then two names with "not this round" and "cannot affect it" given as counts,
then one name with "depends" counted too. Every deck of `decks.py` as the enemy's list, in the worst state the tests
know (a unit at hp 2 with Resistance 1 and two Protection allies, one with Martyr's Vexillum and Guardian's Aegis;
or every unit of the list on the table), fits within 1,800; the last step stays under 1,500.

A spell resolving now (fix round, S4) is taken out of "still to come" (`threats.adjust_resolving`):
- The game side counts printed copies less the table and the piles, so a spell on its way, in no pile yet, still reads
  as one to come.
- The prompt's `stakes.source` names it ("Liastrum Discharge (spell, cast by E2)").
- The enemy's public counts (`opp.deck` + `opp.hand_size`) show one copy fewer than the list does. Only then is one copy
  of that card taken off.

## Public information only

The inputs are the seat's own view, the game side's `deck enemy` answer and the prompt in front of the seat:
- `deck enemy` is `lua/agent_view.lua` `AB.enemy_deck_list`: a standard deck's printed list less the cards on the
  table, equipped, and in its face-up discard and banish piles.
- A custom deck's list is unknown; only its public zones are given.

Two tests prove that nothing hidden is read:
- `test_threats.TestHiddenInformation.test_no_withheld_field_is_read` plants fields the normal answers never carry (a
  hand, a deck order) as poison that fails on any read. It also records every key the lookups and the pointer read, and
  checks each against the keys the real recorded answers carry.
- `test_the_core_pointer_and_lookup_read_no_withheld_field` does the same through core.py: the pointer and the two
  lookup commands.
- `test_the_enemy_hand_and_deck_order_change_nothing` plays a headless game to the agent's first menu. It swaps a card
  of the enemy's hand with a deck card of another name and reverses its deck, in the game's own state. The view and
  `deck enemy` the connector receives, and every lookup answer and pointer verdict, are the same before and after, while
  the hidden zones really changed. It needs the `lua` interpreter on PATH; without it the test is SKIPPED, and its skip
  message says so (then only the field tests above stand).

A card banished by an initiative bid is out of "still to come" in live play: `Bidding._banish_card` (lua/bidding.lua)
puts it in `State.players[pk].banish` through `State.banish_cards`, and `AB.enemy_piles` subtracts the banish pile
(`AB.pile_tally(opp, "banish")`).

An imported deck's profile counts what is in play and its discard reuse, says "at least N left" and "its deck cannot be
counted", and never says "none left". Missing or broken card data makes every lookup say it is unavailable. A card
outside the card data is named, never counted as none.

## The classes

Each card gets its classes from its printed text in `data/card_database.json`: the ability text, and each skill's text
at its level from `data/skill_taxonomy.json`. A unit on the table is read from its row: its current skills and every
attachment's text.

A class is a table of phrases (`threats.PATTERNS`, regular expressions over one text segment). The phrase shown is the
whole sentence it sits in, so the deciding words stay. No class is keyed on a Seeker or a card name.

Segment rules (`threats.SEGMENT_RULES`) take classes away from the text they sit in, wherever that text is (a deck card,
a relic on any carrier, a Legacy):
- "An opponent chooses an effect" (Dilemma of Fate) takes every class.
- "by being pulled by it" (Trapjaw Chain, also on its carrier) takes damage without a roll: the pull needs a ranged hit.
- "As an opponent declares an attack against an ally" / "As a hit is scored against an ally" (Rush of Salvation,
  Disembody) takes reach: these are defensive moves during your attack, and no attack follows.

On a unit row, its own stat skill ("This unit gets +3 RNG", "+2 SPD") is not reach: the row's stats already hold it, and
the view's reach check reads them.

| class | what it reads | cards tagged (of 246) |
|---|---|---|
| `removal` removal without damage | an imperative "Defeat ... and an enemy"; "Return a non-Seeker unit ... to its owner's hand" | 2 |
| `no_roll` damage without a roll | "Deal N damage to a unit / an enemy / each / all / any number of units"; Noxious Fumes, Dire, Death Throes, Essence Burst, Retribution. Never "to an ally you own", a unit's own recoil, or its own attack's extra damage. | 29 |
| `forced` forced movement | push, pull, "Place a unit", "Swap the positions of two units", "gain Knockback", a husk moved; "choose a non-Seeker enemy to control" (Entrap the Mind: the caster moves your unit with its own actions) | 13 |
| `exhaust` exhausting a unit | "Exhaust a (basic) enemy"; "exhaust that unit"; "exhaust the defender". An exhausted unit loses its activation this round. Never "exhaust this unit" (a unit's own cost), never "Its owner may exhaust that enemy" (the side it hits chooses: Choice of Malady), never a unit deployed exhausted from hand (Mind Harvest). | 3 |
| `extra` extra attacks and refreshes | "Refresh an ally"; an attack or charge performed by an ally or outside an activation; several attacks in one action; a free attack; an extra action; an enemy unit taken over; a retaliation ("it may retaliate after the damage resolves": Counterattack, Riposte). Never a unit's own attack skill ("This unit performs ..."). | 43 |
| `cancel` cancels a spell | "cancel it / that spell"; "it may ignore that spell" (Spell Immunity on an enemy unit); "spells cannot be played" (Speak no Evil) | 10 |
| `reach` reach after a move | what extends where a unit can strike beyond the view's reach check (EXPOSURE): a free or extra move, +SPD or +RNG from a card, placing or swapping its own unit, a charge outside the usual one, melee Reach, a deploy anywhere or into contact, an extra action. Never a plain RNG stat, a defensive move, or Brutal Charge (+2 POW and Knockback). | 48 |
| `heal` healing | "recovers N health"; "recovers health equal to / until". Never "1 extra health". | 25 |
| `recover` cards coming back | play or return a card from a discard pile; "Choose ... from your discard pile. Play"; a defeated unit returned to its owner's hand (Everlasting Heart) | 11 |

Three classes go beyond the six first asked for, because each punishes a player who does not know they are still in
the enemy's deck:
- `cancel`: a spell cancelled before it resolves, ignored by the unit it targets, or not playable at all.
- `removal`: a carrier defeated or bounced with no damage.
- `exhaust`: a unit that loses its activation (owner, 2026-12-20). It is judged for one unit too (`UNIT_CLASSES`).

The owner's rulings of 2026-12-20 on tagging: Counterattack and Riposte are `extra`; Spell Immunity and Speak no Evil
are `cancel`; Entrap the Mind is `forced` by its text (the caster moves the unit), and not `removal`, since control
returns to the owner and nothing leaves the table.

A phrase note (`threats.NOTES`) prefixes Arcane Mirroring's sentence with "copies your own 1-AP action".

Judgement calls the text settles one way, kept for review:
- Bombardment's splash follows a hit, so it is not `no_roll`.
- Overrun and Rushdown are a unit's own move and charge (Rushdown's second attack is `extra`).
- Shifting Winds is in no class.
- Empower Spell, Witchcraft and Writhing Pain raise spell damage and deal none themselves.
- Choice of Malady is not `exhaust`: its owner chooses whether the unit is exhausted.

### The review method

Tag quality is the acceptance bar. `test_threats` walks every card and checks that each tag's phrase is a sentence of
that card's printed text matching one of the class's patterns, with no segment rule taking the class away. A table of
cards read by hand pins both directions (`KNOWN`), and the per-class counts are pinned. The guard test scans
`PATTERNS`, `SEGMENT_RULES` and `NOTES` for card names.

To write the review, run `THREATS_REVIEW=<file> python -m unittest scripts.agent_bridge.tests.test_threats`. It lists,
per class, every tagged card with its phrase, then every untagged card whose text has a related word
(`threats.RELATED`). Read both lists after any pattern change.

Fixes made after the reviews:
- **Wrong tags:**
  - Liena's Liastrum Transmuter and Soul-Stitcher's Call the Fallen were tagged removal, from "whenever you defeat an
    enemy".
  - Brutal Charge was tagged reach.
  - Rush of Salvation and Disembody were tagged reach.
  - Every plain RNG stat was tagged reach.
- **A miss:** Heartstab Blast's "Push damaged units" (capital P).
- **A table keyed on card names** has been replaced by phrase rules. On the table, Trapjaw Chain's text arrived under
  its carrier's name, so the old name key never applied there.

`data/card_effect_tags.json` is not used or changed. It covers the twelve standard decks only, and the built-in bot
reads it (`scripts/bot_match/intent.lua`). With the switch on, LOW HEALTH takes its no-roll cards from this
printed-text class (`threats.no_roll_cards`, each unit row read by its text), so it and `threats <your unit>` never name
different cards. With the switch off, LOW HEALTH is as it was.

### Adding a class

1. Add `(key, label)` to `CLASSES` in its place in the order, its phrases to `PATTERNS`, and a related word to
   `RELATED`. Add it to `UNIT_CLASSES` if it can punish a unit where it stands.
2. Write the review (`THREATS_REVIEW`). Read both lists and fix the phrases (or add a segment rule) until no wrong tag
   and no miss is left.
3. Pin the count in `COUNTS` and a few cards each way in `KNOWN`.
4. If the pointer should read it, add its condition in `pointer_units` and `audit_hints.live_check`, then measure the
   rate (below).

## The pointer

The line reads: `LOOKUP: \`threats M2\` lists what the enemy's cards could do to M2 (relic carrier) this round`. It is
the hint `threats_lookup`, in the hints' table ([agent_hints.md](agent_hints.md)), and it names the command and the
unit, never the answer.

It holds at the activation menu of an own relic carrier or the seat's Seeker when, by the rule above, one of these is
true this round:
- a card or effect's damage without a roll reaches its health, and it has no ready Persist;
- a forced movement can be used while it is in claim range of a husk;
- a removal can take it.

It is a risk line under the same limits as every other hint:
- the reply's two lines;
- the kind's 3 a round and 12 a game;
- its own 1 a round and 3 a game;
- the lowest priority.

It is never shown beside a LOW HEALTH line about the same unit. It is judged at every prompt, so a line left waiting is
dropped away from that menu, and when `threats <unit>` is called for that unit. It asks for `deck enemy` only after the
cheap checks pass (the unit is a carrier or the Seeker at its own menu). Its row sits in `core.LOOKUP_HINT_ROWS` beside
`HINTS`: `tests/test_strategy.py` pins every `HINTS` row to a captured real view on which it fires, and those captures
were made without the lookups. The general hints' limit of 5 counts the pointer. `audit_hints.py` and
`capture_fixtures.py` cover it.

To measure it, run `python scripts/agent_bridge/audit_hints.py --pointer <game folders>`. Measured 2026-12-20 on the
132 recorded Griza games (every folder of `scripts/cache/seeker_runs/griza/games` with a `req` folder, local data):
- 30 lines, 0.23 a game, in 1.0% of own activation menus (30 of 3,131);
- reasons: removal 13, forced movement 9, damage without a roll 8;
- 19 lines were judged with a recorded `deck enemy` answer, every class live by the tool's re-check;
- 11 lines were judged with the stand-in, and by the same re-check every class was live. The stand-in is the printed
  list less every card the record's public lines show leaving before that decision (bid, cast, deployed, equipped,
  discarded: `audit_hints.seen_in`). A card that leaves in a way the record does not word is still counted, so these
  11 lines and their live share are an upper bound.

The code before this date's fix round gives the same 30 lines on the same games, so the Shielded rule above changes no
pointer line there.

The second fix round removed two lines of the first count: Unmake, bid for the initiative and banished in public before
that decision (base_morrida_s1, round 4; the old stand-in was the printed list with every copy left), and a Demanifest
the enemy could only play after a draw, with an empty hand (strat_pol_s10, round 7).

Before this fix round the pointer gave 84 lines, and by the output review 65 of them rested on reasons that were dead
that round.
