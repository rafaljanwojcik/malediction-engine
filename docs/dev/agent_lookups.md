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
| `threats deck` | The enemy's profile by class. Classes come in the order of what decides games: removal, damage without a roll, forced movement, extra attacks and refreshes, cancels, reach, healing, cards coming back. Each class line lists:<br>- the cards with copies still possible, most first, each with its echo cost (and the cost from its discard when a reuse effect can play it) and its sentence of printed text;<br>- what is in play: units on the table (their skills and attachments now), its Seeker when it is off the table, its Legacy.<br>Classes with nothing in them share one line. Spell-damage raisers (Empower Spell, Witchcraft and its half-health bound, Frailty) get one line. |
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
  - Resistance and Shielded take damage off, but only text that says "deal" settles that. Helm of Wrath's Resistance
    counts only at half health or less; Shielded only while the unit is refreshed.
  - Persist: if not exhausted, it may exhaust to survive at 1.
- **The card's own limits**: "a non-Seeker unit / enemy" or "non-Fallen" target; Pact of Demise's own ally must be a
  non-Seeker engaged with the target, of its rank or higher (its "non-Seeker" is that ally, so the rank rule is what
  takes a Seeker out: no non-Seeker unit is legendary); Dire only from the unit engaged with it. A unit on the table is
  judged skill by skill (Cursehost Boar: Death Throes needs a position, Dire only an engagement).
- **Positions the view does not measure** ("within 3 inches", "nearby", "of that husk", the swap's 10 inches) are
  stated as conditions and never judged.

`threats <your unit>` sorts each class into groups:
- now;
- not this round, with the enemy's echo;
- cannot affect it (and why);
- depends on what the view does not settle.

How damage without a roll is reported:
- **The verdict** "could defeat it alone this round" uses the unconditional printed amount, plus the most a spell is
  raised by an enemy unit still to activate, less the unit's own reduction.
- **A conditional larger amount** goes under "depends" with its condition. Example: Liastrum Discharge's "deal 4
  damage instead" if a hit was scored on it this activation.
- **A varying amount** is shown with the rule that sets it. It counts toward the verdict only when a stated bound
  reaches the unit's health:
  - X paid in echo: at most the enemy's echo, +2 at 6 or more;
  - the cost of a card from its deck: the dearest card on its known list;
  - that spell's cost: its dearest healing spell.
- **"Suffers N damage"** text (Dire, Death Throes) against a unit with Resistance or Shielded is listed as "not settled
  by the text", with no verdict (questions for the owner).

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
| `forced` forced movement | push, pull, "Place a unit", "Swap the positions of two units", "gain Knockback", a husk moved | 12 |
| `extra` extra attacks and refreshes | "Refresh an ally"; an attack or charge performed by an ally or outside an activation; several attacks in one action; a free attack; an extra action; an enemy unit taken over. Never a unit's own attack skill ("This unit performs ..."). | 38 |
| `cancel` cancels a spell | "cancel it / that spell" | 5 |
| `reach` reach after a move | what extends where a unit can strike beyond the view's reach check (EXPOSURE): a free or extra move, +SPD or +RNG from a card, placing or swapping its own unit, a charge outside the usual one, melee Reach, a deploy anywhere or into contact, an extra action. Never a plain RNG stat, a defensive move, or Brutal Charge (+2 POW and Knockback). | 48 |
| `heal` healing | "recovers N health"; "recovers health equal to / until". Never "1 extra health". | 25 |
| `recover` cards coming back | play or return a card from a discard pile; "Choose ... from your discard pile. Play"; a defeated unit returned to its owner's hand (Everlasting Heart) | 11 |

Two classes go beyond the six first asked for, because both punish a player who does not know they are still in the
enemy's deck:
- `cancel`: a spell cancelled before it resolves.
- `removal`: a carrier defeated or bounced with no damage.

A phrase note (`threats.NOTES`) prefixes Arcane Mirroring's sentence with "copies your own 1-AP action".

Judgement calls the text settles one way, kept for review:
- Bombardment's splash follows a hit, so it is not `no_roll`.
- Overrun and Rushdown are a unit's own move and charge (Rushdown's second attack is `extra`).
- Shifting Winds is in no class.
- Empower Spell, Witchcraft and Writhing Pain raise spell damage and deal none themselves.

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

To measure it, run `python scripts/agent_bridge/audit_hints.py --pointer <game folders>`. On the 82 recorded Griza games
(`scripts/cache/seeker_runs/griza/games`, local data):
- 12 lines, 0.15 a game, in 0.6% of own activation menus;
- reasons: removal 7, forced movement 4, damage without a roll 1;
- 3 lines were judged with a recorded `deck enemy` answer, every class live by the tool's re-check;
- 9 lines were judged with the stand-in, and by the same re-check every class was live. The stand-in is the printed
  list less every card the record's public lines show leaving before that decision (bid, cast, deployed, equipped,
  discarded: `audit_hints.seen_in`). A card that leaves in a way the record does not word is still counted, so these
  9 lines and their live share are an upper bound.

The second fix round removed two lines of the first count: Unmake, bid for the initiative and banished in public before
that decision (base_morrida_s1, round 4; the old stand-in was the printed list with every copy left), and a Demanifest
the enemy could only play after a draw, with an empty hand (strat_pol_s10, round 7).

Before this fix round the pointer gave 84 lines, and by the output review 65 of them rested on reasons that were dead
that round.
