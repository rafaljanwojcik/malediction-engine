# Community content for the Hard opponent: build and test plan

Working plan, agreed 2026-12-26. It records how the work in [TODO](../TODO.md) step 3 is carried out and judged.
It is an intermediate document: when the work is finished, the parts that last move into
[agent_game_plan.md](agent_game_plan.md) and [decisions.md](../decisions.md), and this file is removed.

## Sources

- **Malediction Stats** (site articles, Seeker pages, deck statistics, YouTube channel). The authors gave
  permission on 2026-12-26.
- **Seekers of the Malediction** videos (Who's the Beatdown, Ponza Griza, Tempo Morrida), used as community
  material.
- Copies and notes of the sources are kept locally and are not part of the repository.
- Data that is missing or cannot be reached is reported to the owner, not worked around.

## What is built

1. **General advice** (Seeker-independent), added to the handbook behind a switch that is off by default.
2. **Per-Seeker guide sections for the box deck**: the section the seat reads today (tuned, else released) with
   every line kept verbatim, minus only a line the material directly contradicts (listed with its source in
   `test_community_mode`), plus a community block on top; a community note may sit beside a base line, never
   replace it. The aim is to see whether their
   content adds to ours, not which of the two is better. For the Seekers the material covers:
   Thundersteps, Polinore, Nar'Tak, Mad Jonru, Griza, Morrida, Kar-Mamok, In'Gor. Sigrith, Vorendal, Auric and
   Londriel keep their current sections (too little is written about them).
3. **Custom deck loading for the test games**, then the community deck lists. Advice that only works with their
   cards is kept apart from the box-deck sections.

Known gaps: no complete Nar'Tak list; no lists for Sigrith and Vorendal; which list the authors recommend per
Seeker.

## Test steps

Stacked, 24 games each, against the released Hard opponent:

| Step | The seat under test reads and plays |
|---|---|
| 1 | general advice; current per-Seeker guide; box deck |
| 2 | general advice; rewritten per-Seeker guide; box deck |
| 3 | general advice; rewritten per-Seeker guide; the Seeker's first community deck list (`community_decks.json`) with the advice for that list (`eval_pairs.py design --arm community_deck --against released`, label `csd`) |

- Seekers under test: Thundersteps, Polinore, Nar'Tak, Mad Jonru (step 3: those with a complete list, so not Nar'Tak; the other seat keeps its box deck and today's default).
- Both seats are the Hard opponent; seats are swapped on the same seed; every step uses the same pairings and
  seeds, so the steps can be compared with each other.
- A step that makes results worse is dropped from the stack before the next step.
- Stop and report after a step that shows no gain.

## Analysis: the regular flow

- Games run from the working branch; no pull request or merge before the games show the change is worth keeping.
- 12 games in parallel; an interim look; stop early when there is no gain and do a fix round.
- Mined with `mine_games.py`, analysed with `eval_pairs.py analyze`: mastery lead through the game (rounds 2 on,
  with standard error and 95% interval), final margin, lead after round 1. Wins are a side figure.
- Mechanism counts per Seeker: first-deploy round of the Seeker (by spell or normally), chained charges, largest
  hit, best activation, skill uses.
- Triage of the pilot reports for engine, connector and content faults; a fix round before any re-measure.
- All game records are kept locally.

## Analysis: added for this work

**Adherence by round.** For each instruction the content gives, count from the game record whether it was
followed and in which round. At least:

- the round the Seeker was deployed;
- whether the Seeker ever held a relic;
- units deployed in round 1;
- whether round-2 damage went into one target;
- the round of the first kill;
- for Nar'Tak, the number of hits for 5 or more and of double-hit charges.

**Delivery check.** The test pilots send their commands through a shell tool that moves any reply over 30,000
characters into a file. That limit belongs to the test setup, not to what players get, and must not shape the
content or the results. So in the test games each seat's handbook and Seeker guide are written into the pilot's
brief, and for every game the analysis reports (`eval_pairs.py analyze`, delivery section): that each seat's brief
holds its full handbook and guide, its hash against the manifest's and the server's; how many replies during the
game went over the limit, and the longest. Whether the pilot opened an over-limit reply is not reported: such a game
is checked by hand in the pilot's transcript. A game with a delivery problem is fixed and replayed before its result
is read.

**Reading the result.**

- Early-round advice followed, late-round advice not: the by-round part moves into the game plan (a seeded
  starting plan, with a short line in each round that has something new) and is measured as its own step (below).
- Early advice ignored too: the wording is the problem, not the delivery. Rewrite it; add no machinery.

**Where the content goes if the guide version shows a gain.**

| Material | Function |
|---|---|
| plan by round, Seeker deploy timing, relic carriers | game plan |
| named sequences; matchup advice | lookups (combos; threats) |
| conditional advice ("when behind, do not deploy her") | notes, shown on their condition |

## Plan, lookups and notes version

The community content moved out of the always-read text into the three functions the agent already uses. It is the
community mode `plan`, a seat's own (`--community-seat X --community-mode plan`). Full description:
[agent_game_plan.md](agent_game_plan.md), "The plan mode".

What goes where:

| Content | Where it is shown | File (`scripts/agent_bridge/`) |
|---|---|---|
| role, plan by round, Seeker timing, relic carriers; general items by round | the seeded starting plan at the first round-1 deploy decision, then a short round line in a round with something new | `COMMUNITY_PLAN.json` |
| named sequences (plays) | `combos`, after our sheet, only when the deck holds the cards | `COMBOS_COMMUNITY.json` |
| matchup advice | `threats deck`, a trailer after our profile | `MATCHUPS_COMMUNITY.json` |
| conditional advice | notes, shown when their condition holds, beside our notes | `notes_community.json` |
| a short setup block and the handbook swaps | the handbook | `HANDBOOK_COMMUNITY.md` |

Everything is a suggestion and stacks on our content; nothing stops or delays a game action.

**The arm.** `eval_pairs.py design --arm community_plan --against released` (label `cpr`, `--notes-file` required).
The treated seat gets the game plan, the lessons with the frozen notes store, the lookups, the tuned guide and the
plan mode. The other seat is the released seat of the other community arms.

**What it compares.** Three things at once (plan, lookups and notes, with the community content inside them) against
today's default seat. By the owner's decision there is no arm that separates them, so a result says whether the
whole package helps, not which part does. The manifest records the hashes of the four content files, and `analyze`
refuses games whose treated seat played other content.

**Adherence.** Every community item shown is logged with its id, and a trail-only `cond_log` row on both seats records
at each decision which community conditions held. Adherence is counted only where the condition held, for the treated
and the untreated seat alike, by round. Plan items are judged every round of their range.

## Results so far

Step 1 (general advice in the always-read text against today's default Hard) was played twice. Run data is local
(`scripts/cache/planeval10`, `scripts/cache/planeval11`). Figures are the advice seat minus the other seat, with the
95% interval.

| Measure | First run, 12 seed pairs | After a fix round, 11 seed pairs |
|---|---|---|
| Mean mastery lead from round 2 | +5.03 (-1.06 to +11.12) | -6.16 (-11.43 to -0.89) |
| Final margin | +7.83 (-6.69 to +22.36) | -16.73 (-26.90 to -6.56) |
| Games won by the advice seat | 14 of 24 | 5 of 22 |

The second run used other pairings (one Thundersteps pairing; Griza and Morrida added) and stopped one seed pair
early on the stopping rule. The delivery check was clean in both runs. Pooled, the two runs show no reliable effect
on results.

Adherence in the second run, advice seat against the other seat:

| Behaviour | Advice | Other |
|---|---|---|
| Seeker deployed in round 1 | 59% | 86% |
| Seeker ever held a relic | 23% | 50% |
| Relic claims per game | 1.95 | 2.64 |
| Activations with an attack | 37% | 44% |
| Attacked once, left alive, no follow-up | 51% | 32% |
| Two or more husk claims in round 1 | 68% | 50% |

Reading:

- The opening advice (round-1 claims) was followed in both runs.
- The cautious advice (Seeker late, relics off the Seeker, no charge while carrying) was followed and went with
  fewer claims and attacks. It hurt most on Nar'Tak, whose round-1 deployment fell from 100% to 40%.
- "Finish what you attack" was not followed in either run.
- Steps 2 and 3 were not played: they stack on step 1 only when step 1 shows no drop.
