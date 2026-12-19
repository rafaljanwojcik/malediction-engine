# Agent hints

The connector (`scripts/agent_bridge/`) can add short lines to a reply that point the agent at a fact of the
position: a wounded relic carrier in reach of a damage spell, a defeat that would end the game, a husk that would
fall where the enemy can claim it. Each line states what the bridge saw, with its numbers. It never tells the agent
what to do: the agent judges whether the fact matters.

The code is in `core.py`: the registry `HINTS` (one row per hint), one function `Core._hint_<name>` per hint, and
the engine `Core._hint_lines` that decides which lines a reply shows.

## Two groups

- **General** hints run for every seat and every Seeker. They are about the race, the clock, the husks and the
  enemy's damage, which matter whatever deck the seat plays. The strategy switch (`AGENT_BRIDGE_NO_STRATEGY=1`,
  `serve --no-strategy`) does **not** turn them off; `AGENT_BRIDGE_HINTS_OFF=general` does.
- **Per-Seeker** hints run only for a Seeker whose entry in `decks.py` `STRATEGY` lists them in `when`, and only with
  the strategy switch on. They are about that deck's own weak points (for Griza: lone Spirits, carriers' husks, her
  own self-damage, Spirit Master range, being outranged).

Why each hint sits in its group:

- `low_health`, `one_defeat_to_40`, `last_round_claims`, `reuse_damage`, `swift_unpayable`, `deck_clock`,
  `last_husk_claimed`: general, because each is about the score, the clock, the husks or the enemy's cards, which
  every deck faces.
- `husk_lands`, `self_damage_reach`, `lone_engager`, `spirit_master_reach`: Griza's, because they follow her cards
  (Last Wail, Pact of Demise, Somber Surrender, Spirit Master) and her habit of sending Spirits in one by one.
- `long_range`: per Seeker, because it matters only to a deck whose Seeker has no range.

## How a hint fires

- A hint function returns the facts it sees now. A fact **fires** when it becomes true (it was not true at the last
  reply), or when it gets worse (its number grows: lower health, more damage in reach). It does not fire again while it
  stays the same.
- Fired facts wait in a queue. Each reply shows at most **2**, highest priority first. A round shows at most **4**,
  a game at most **40**, and each hint has its own caps per round and per game (the table). A fact not shown by the
  end of its round is dropped; it fires again only when it becomes true again or gets worse.
- Priorities: a relic carrier or the Seeker dying, or the game ending at the next End Phase, rank above position and
  economy.
- Tiers: **early** hints come a round or two ahead (a card enters a discard the enemy can reuse); **decision** hints
  are about the prompt in front of the agent.
- A hint that raises an error shows nothing, is not run again that round and is counted (below).

## The registry

Generated from `core.HINTS` (`core.hints_table_md()`); `tests/test_strategy.py` fails when this table and the code
differ.

| name | group | tier | priority | per round / game | precondition | line | reads | why |
|---|---|---|---|---|---|---|---|---|
| low_health | general | decision | 100 | 2 / 12 | A relic carrier or the Seeker of the seat is at half health or less while the enemy has damage that needs no attack roll still to come, reachable in a discard or on the table. | LOW HEALTH: carrier M2 at 4/10; the enemy can still deal damage without an attack roll (counts and names) | units hp/max_hp/carrier/seeker; `deck enemy` piles; card tags | Carriers and Seekers at low health died to spells that needed no roll. |
| one_defeat_to_40 | general | early | 95 | 1 / 4 | One defeat of the cheapest unit of a side (its row's defeat worth) takes the other side's mastery to the win total. | NOTE: the enemy 33/40: one defeat of your M4 (Card, +7) gives the enemy 40, 40 or more at the next End Phase if ahead then | me/opp mastery, win_at, units defeat/carrier | Games ended at the End Phase after one defeat nobody had counted. |
| last_round_claims | general | decision | 85 | 1 / 2 | The deck clock's last round before the deciding Refresh, and husk claims in reach change the result. | NOTE: last round by the deck clock (...): mastery you 20, enemy 25, as things stand you lose; husk claims in reach ... change that: ... | clock, race claims, husks could, mastery | Last-round claims were left on the table in games lost by less than 10. |
| husk_lands | seeker | decision | 90 | 2 / 6 | A Last Wail prompt of an own carrier, an own carrier's menu with a move while one attack can defeat it, or a Pact of Demise target prompt with an enemy carrier on the table. | NOTE: M2 carries a relic (why): if it falls, a husk at (x,z): who can claim it | decision type/unit/options, race carriers text | A carrier's husk fell where the enemy claimed it. |
| self_damage_reach | seeker | decision | 80 | 2 / 4 | A prompt asks how much damage to deal to an own unit, and the largest amount leaves it at or below the smallest enemy damage without an attack roll. | NOTE: M3 is at 8; amounts of 6 or more leave it at 2 or less, the smallest enemy damage without an attack roll counted (Card) | decision options/unit, units hp, `deck enemy` piles, card tags | Somber Surrender's damage left the own unit in reach of a small damage spell. |
| lone_engager | seeker | decision | 60 | 2 / 4 | An own non-Seeker unit is engaged and two or more enemy units can attack it. | NOTE: M4 (Card, hp 6) is engaged and 2 enemy units can attack it (E1, E3); its defeat gives the enemy +5 (20 -> 25); your units not yet activated besides it: M2 | units engaged/exposure/defeat/exhausted, opp mastery | Units fed into a fight one at a time against a group. |
| spirit_master_reach | seeker | decision | 50 | 1 / 4 | A Spirit ally is engaged while the Seeker with Spirit Master has not activated. | NOTE: your Spirit M3 (Card) is engaged; M1 has not activated and is 7.2" centre to centre (...); SPD 6 | units traits/engaged/x/z/exhausted/skills; me.spirit_master (wanted from Lua) | Spirit Master went unused while a Spirit stood in melee. |
| reuse_damage | general | early | 45 | 1 / 3 | The ENEMY DISCARD fact names a damage-without-roll card a live reuse effect reaches. | NOTE: the enemy's reuse effect now reaches damage without an attack roll in a discard: Card, Card | opp.discard_reuse, card tags | A damage spell replayed from the discard finished a wounded carrier. |
| swift_unpayable | general | early | 40 | 1 / 3 | No own unit is left to activate this round (or the last one's menu) and a swift in hand costs more than the echo. | NOTE: you hold Card (printed cost 3) with 1 echo and no unit left to activate after this one this round | me.hand/echo/to_activate, decision unit | All echo went on units; the reaction swift could not be paid. |
| deck_clock | general | early | 35 | 1 / 3 | The deck clock first shows which side comes up short first and at which Refresh, or that changes. | NOTE: deck clock: you come up short first, 1 Refresh(es) before the enemy: ... (the R13 Refresh) | clock | Leaders sat still and lost to the deck end. |
| last_husk_claimed | general | early | 30 | 1 / 1 | Every husk is used up. | NOTE: all 4 husks are claimed: from here only defeats and relic losses change the mastery | husks | Pilots kept guarding husks that were gone. |
| long_range | seeker | early | 20 | 1 / 3 | An enemy unit with RNG 8 or more is on the table while the seat's Seeker has RNG 0 (one line per card). | NOTE: E3 (Card) has RNG 12; your Seeker M1 has RNG 0 | units rng/card/seeker | A melee Seeker's Spirits were shot on the way in. |

## Add, tune, disable or remove a hint

- **Add**: one row in `HINTS` (name, group, tier, priority, caps, precondition, line, what it reads, why), one method
  `Core._hint_<name>(d, v)` returning `[(key, metric, text)]` (key: what makes two facts different, such as the unit;
  metric: a number that grows when the fact gets worse, or None), and tests on a real captured view
  (`tests/fixtures/strategy_real.json`). A per-Seeker hint also goes into that Seeker's `STRATEGY` `when` list.
  Then refresh the table above (`python -c "import core; print(core.hints_table_md())"` in `scripts/agent_bridge`).
- **Tune**: change the priority or the caps in its row, or its condition in its method.
- **Disable for a run**: `AGENT_BRIDGE_HINTS_OFF="name1,name2"` (or `general` / `seeker` for a whole group), or
  `cli.py serve --hints-off name1,name2` (not in the help text).
- **Remove**: delete its row and its method (and its name from any `STRATEGY` `when` list).

## Reading the counts

`summary` (the CLI's `summary` command, the MCP `summary` tool) carries:

- `hints`: per hint, the lines shown this game;
- `hints_total`: all of them;
- `trigger_failures`: per hint, how many times it raised an error (also written to each row of the session's
  `agent_trail.jsonl` once non-zero).

A hint that shows 0 for a whole set of games either has nothing to see or is broken: `trigger_failures` tells which.

## Facts the view does not send yet

- `me.spirit_master`: a list `[{spirit, rim, loe, within, one_move}]` for each own Spirit, from
  `APSkills.spirit_proxy_ok` / `Movement.is_within` (rim distance to the Spirit Master, line of effect, within 6" now,
  and whether one move leaves it within 6" with 1 AP left). Without it, `spirit_master_reach` states the centre to
  centre distance from the unit rows.

## Measured

Headless Griza vs Polinore games on 2026-12-19, played by scripted drivers, not by an agent. The drivers play badly
(most games end by round 3), so these counts are a floor, not a forecast. Lines per game (`summary` `hints`):

| game | rounds | hint lines | per hint | hint characters | round card characters |
|---|---|---|---|---|---|
| seed 5, active driver | 3 (lost) | 6 | deck_clock, long_range, low_health, one_defeat_to_40, last_husk_claimed, husk_lands: 1 each | 743 | 1964 |
| seed 7, active driver | 3 (not over) | 4 | deck_clock, long_range, reuse_damage, spirit_master_reach: 1 each | 489 | 1964 |
| seed 1, passive driver | 13 | 1 | deck_clock 1 | 134 | 6383 |
| seed 3, passive driver | 3 (lost) | 1 | deck_clock 1 | 161 | 1473 |

No hint fired more than once in a game; none raised (`trigger_failures` empty). In the two recorded games of the
goldens (`tests/fixtures/recorded_golden.json.xz`): v43 player2 1 line, v44 player1 8 lines.
