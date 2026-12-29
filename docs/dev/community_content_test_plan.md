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

## How runs are versioned, and the index over all runs

**Options key.** Each manifest game carries `options` and `options_key` (`eval_pairs.option_switches`): the arm, the
other seat's arm and every host switch from the game's arguments, sorted. Ports, token files, game folders, seeds and
Seekers are left out. A file or a list name counts only as present (`notes-file=yes`, `deck-list=yes`; `--deck-file`
by its file stem). Seat switches are written as `treated` / `other` / `both` / `none`, so both games of a seed pair
share one key. An older manifest's key is computed from its arguments in the same way, so old and new runs of one arm
fall into one group.

**Run block.** `eval_pairs.py design --manifest M` now writes a `run` block at the top of the manifest:

- `created` (UTC);
- `code`: `git_commit`, `git_dirty` and `tree_hash`. The tree hash is one sha256 over the sorted paths and contents of
  `lua/**/*.lua`, `scripts/agent_bridge/*.py|*.lua|*.md|*.json` and `scripts/bot_match/**`, with CRLF read as LF;
- `content`: the sha256 of each file a seat can be given (handbooks, deck guides, deck lists, combo sheets, the
  community files, `STRATEGY.json`, `COUNTER_RULES.json`, `game_rules.md`), plus the run's frozen notes store and
  deck file;
- `pilot_model`, from `--pilot-model NAME`; leave it out and it is null.

Manifests without the block still work for `analyze`, `stop` and the index.

**The index.** This writes one row per manifest game across every `scripts/cache/planeval*/` folder of each root.
Run it from a checkout (it only reads):

    python scripts/agent_bridge/eval_index.py build --root ../me-games15 --root ../me-games16 --root ../me-fix ...
        --frozen ../me-games15 --frozen ../me-games16 --out scripts/cache/eval_index/games.jsonl --csv games.csv
    python scripts/agent_bridge/eval_index.py summary --index scripts/cache/eval_index/games.jsonl

Each row holds:

- the run, the manifest, the arm, the options key, the matchup and Seekers, the seed, the treated seat and Seeker;
- the code fingerprint, the git commit and the pilot model;
- whether the game was played and finished, the winner, each seat's final mastery and the rounds. These come from the
  game folder's `summary_<seat>.json`, else from a mined record;
- the treated seat's margin and its `mean_lead_r2_on`. The lead comes from the run's `mined*.json`, newest file last,
  and is null when no mined file has the game;
- each seat's deck list (`decks.json`; `box` for the box deck).

Where a fingerprint comes from (`fingerprint_source`):

- `manifest`: the run block's tree hash;
- `backfilled_from_tree`: the root's current files, for a root named by `--frozen` (a copy kept as it was when its
  runs were played);
- `backfilled_from_tree_may_differ`: the root's current files, for a worktree that may have changed since its runs;
- `unknown`: the root has no code files.

Paths in the index are the root's folder name plus the path below it, never absolute. `summary` groups the games by
options key and short fingerprint: planned, played, finished, treated wins, mean margin, mean lead from round 2 on.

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

### Community deck lists with their advice (24 games, 2026-12-27)

The treated seat played its Seeker's community deck list and got the general and per-Seeker community advice; the
other seat was the released default on the box deck. Six pairings, two seeds, both seats. Run data is local
(`scripts/cache/planeval13`). All 24 games finished.

| Measure | Community deck seat minus the other seat |
|---|---|
| Mean mastery lead from round 2 | +3.98 (-4.05 to +12.00) |
| Final margin | +7.46 (-4.94 to +19.85) |
| Games won by the community deck seat | 16 of 24 |

| Pairing | Lead | Won by the community deck seat |
|---|---|---|
| Thundersteps and Jonru | +15.6 | 3 of 4 |
| Nar'Tak and Jonru | +12.8 | 2 of 4 |
| Morrida and Nar'Tak | +10.7 | 4 of 4 |
| Polinore and Jonru | +6.6 | 3 of 4 |
| Griza and Polinore | -5.8 | 3 of 4 |
| Polinore and Nar'Tak | -16.0 | 1 of 4 |

| Seeker | Games on the community deck | Won | Mean lead | Same Seeker on the box deck |
|---|---|---|---|---|
| Thundersteps | 2 | 2 | +25.0 | won 1 of 2 |
| Polinore | 6 | 5 | +7.3 | won 4 of 6 |
| Morrida | 2 | 2 | +9.2 | won 0 of 2 |
| Jonru | 6 | 2 | +3.9 | won 0 of 6 |
| Nar'Tak | 6 | 4 | -0.4 | won 3 of 6 |
| Griza | 2 | 1 | -18.7 | won 0 of 2 |

Reading:

- The best arm so far on these pairings, but not proven: every interval includes zero.
- The deck and the advice changed together, so the games do not say which of the two gave the gain.
- Morrida and Jonru won nothing on the box deck and some games on the community deck. Nar'Tak shows no clear
  benefit (she lost both games against Polinore 0-54); Griza's lead was negative.
- The delivery check was clean; no off-list card was drawn.
- Some guide text named box cards the lists do not hold (Jonru, Polinore, Griza); pilots set it aside.
- The pilots reported about 70 view and connector faults and one engine fault (Tempest Scepter path attacks after
  a lethal main shot). A fix round followed (PR #183); six check games on the fixed version, one per pairing,
  were started on 2026-12-28.

### Strategist with the community deck lists (24 games, 2026-12-28 and 29)

The treated seat played its Seeker's community deck list with that list's advice, and got the community content
through the game plan, the lookups and the notes; the other seat was the released default on the box deck. The same
six pairings, seeds and seats as the run above. Run data is local (`scripts/cache/planeval15` of the games copy).
All 24 games finished, the delivery check was clean in all 24, and no reply went over the size limit.

| Measure | Strategist + deck seat minus the other seat | Plain prompt + deck (the run above) |
|---|---|---|
| Mean mastery lead from round 2 | +7.87 (+1.59 to +14.15) | +3.98 (-4.05 to +12.00) |
| Final margin | +17.25 (+5.70 to +28.80) | +7.46 (-4.94 to +19.85) |
| Games won by the treated seat | 17 of 24 | 16 of 24 |

| Pairing | Lead | Margin | Won by the treated seat (of 4) |
|---|---|---|---|
| griza:polinore | +13.14 | +36.75 | 4 |
| morrida:nartak | +12.73 | +25.50 | 3 |
| polinore:jonru | +7.20 | +10.25 | 3 |
| thundersteps:jonru | +6.94 | +16.75 | 3 |
| polinore:nartak | +3.73 | +5.50 | 2 |
| nartak:jonru | +3.50 | +8.75 | 2 |

- This is the first run of this comparison whose interval stays above zero.
- The two runs are not a clean comparison of Strategist against plain prompt: the fix round of PR #183 and the
  check-game fixes lie between them.
- The gain shows in relic claims (+1.51 a round; +0.18 in the share of reachable claims taken) and in mastery given
  away (1.73 less a round). Part of the lead is there after round 1 (+4.00, +0.50 to +7.50).
- Jonru and Nar'Tak have no Malediction Stats list and played the lists built from the guides.
- The pilots' fault reports (missed no-roll spells and movement in the threat figures, plan forms refused or
  dropped, several possible engine faults) went into the fix rounds S402 to S404.

### Top-ranked malediction.gg lists, no advice (24 games, 2026-12-29)

The treated seat played its Seeker's top-ranked malediction.gg list (`scripts/agent_bridge/ranked_decks.json`) with
the released prompt: no community advice, no list advice, no plan, lookups or notes. The other seat was the released
default on the box deck. The same pairings, seeds and seats. Run data is local (`scripts/cache/planeval17` of the
games copy). All 24 games finished and the delivery check was clean for all 48 seats.

| Measure | Ranked deck seat minus the other seat |
|---|---|
| Mean mastery lead from round 2 | +4.84 (-1.91 to +11.58) |
| Final margin | +8.46 (-3.68 to +20.60) |
| Games won by the ranked deck seat | 16 of 24 |

| Pairing | Lead | Margin | Won by the treated seat (of 4) |
|---|---|---|---|
| griza:polinore | +13.44 | +21.5 | 3 |
| thundersteps:jonru | +10.58 | +16.0 | 3 |
| polinore:jonru | +2.25 | +3.75 | 3 |
| morrida:nartak | +1.91 | +2.0 | 2 |
| polinore:nartak | +1.77 | +10.0 | 3 |
| nartak:jonru | -0.94 | -2.5 | 2 |

- About the same as the Malediction Stats lists with their advice on the plain prompt (+3.98, 16 of 24); no interval
  excludes zero. The ranked lists alone show no clear gain over the lists we had.
- Griza's ranked list is her Malediction Stats list. Nar'Tak's ranked list lost all three of its first-half games
  and won two of three in the second half.

### Malediction Stats lists, no advice (24 games, 2026-12-29)

The treated seat played its Seeker's first Malediction Stats list with the released prompt: no community advice, no
list advice, no plan, lookups or notes. The other seat was the released default on the box deck. The same pairings,
seeds and seats (`scripts/cache/planeval16` of the games copy). All 24 games finished; delivery clean for all 48 seats.

| Measure | Stats deck seat minus the other seat |
|---|---|
| Mean mastery lead from round 2 | +5.59 (+0.94 to +10.25) |
| Final margin | +9.00 (+3.44 to +14.56) |
| Games won by the Stats deck seat | 16 of 24 |

| Pairing | Lead | Margin | Won by the treated seat (of 4) |
|---|---|---|---|
| nartak:jonru | +12.96 | +15.75 | 3 |
| thundersteps:jonru | +10.57 | +7.75 | 3 |
| morrida:nartak | +6.89 | +9.75 | 3 |
| polinore:jonru | +3.23 | +7.75 | 3 |
| polinore:nartak | +0.34 | +5.75 | 2 |
| griza:polinore | -0.41 | +7.25 | 2 |

### The three arms side by side (72 games, 2026-12-28 and 29)

| Treated seat | Lead from round 2 | Final margin | Won |
|---|---|---|---|
| Strategist + Malediction Stats list | +7.87 (+1.59 to +14.15) | +17.25 (+5.70 to +28.80) | 17 of 24 |
| Malediction Stats list, no advice | +5.59 (+0.94 to +10.25) | +9.00 (+3.44 to +14.56) | 16 of 24 |
| Top-ranked malediction.gg list, no advice | +4.84 (-1.91 to +11.58) | +8.46 (-3.68 to +20.60) | 16 of 24 |

- A community list on its own gains over the box deck (the Stats list's intervals exclude zero; the ranked list's do
  not). The two list sources are not told apart by these games.
- The Strategist on top of the Stats list has the highest margin (+17.25 against +9.00), but the intervals overlap:
  24 games per arm do not prove the Strategist adds to the list.
- The three arms ran on two close code states (fix rounds lie between arm 1 and arms 2 and 3); the index of runs
  records which.

### Where the community deck lists come from (state on 2026-12-28)

Six of the twelve Seekers have a list (`scripts/agent_bridge/community_decks.json`). None was chosen by win rate:
each is what an article or a meta report of Malediction Stats printed.

| Seeker | List played by default | Source |
|---|---|---|
| Thundersteps | `veloma-oct-2026` | meta report Oct-Nov 2026, record 4-1 |
| Polinore | `player4-oct-2026` | meta report Oct-Nov 2026, record 3-1 |
| Griza | `pat-sept-2026` | meta report Sept 2026, record 3-0 |
| Jonru | `guide` | the Mad Jonru guide, no record |
| Morrida | `price-of-devotion-article` | an article reviewing that list, no record |
| Nar'Tak | `guide-built` | assembled for the test games from the card choices the guide names (the guide prints no full list) |

The file holds five more lists that were not played: two for Thundersteps, two for Polinore, one for Griza.
Sigrith, Auric, In'Gor, Vorendal, Londriel and Kar-Mamok have no list.

## Next: a base of best decks per Seeker (owner, 2026-12-28)

Agreed order: build the base of best decks, add it as a deck option, measure it against what exists, then build
the Deck Workshop's counter on it.

1. **Gather the decks with the best record per Seeker, from every public source.** A survey of the public sources
   (Malediction Stats' public pages, malediction.gg, tournament result pages, content creators) comes first: which
   lists carry a record or a win rate, and how large the samples are. A Seeker with no public list is reported,
   not filled in with a list built here. What "best" means when samples are small is decided with the owner.
2. **A fourth deck option** on the Decks screen, beside the official box deck, the Malediction Stats list and the
   custom deck: the best deck of the base. Where it is the same list as the Malediction Stats one, the two are
   one option.
3. **Measure.** Three comparisons on the same pairings and seeds, to separate the deck from the advice. The exact
   Seekers, decks per seat and game counts are confirmed with the owner before any game is started.
   - Deck alone: Hard without the advice on the best deck, against Hard without the advice on the box deck.
   - Advice alone: Hard with the advice on the best deck, against Hard without the advice on the same deck.
   - Both: Hard with the advice on the best deck, against Hard without the advice on the box deck (the 24 games
     above, for the lists they used).
4. **The counter in the Deck Workshop** is picked from two sources, the Malediction Stats lists and the base of
   best decks; later the agent adapts the pick to the player's own list.
5. **A deck building rules document** for that: detailed rules for building a deck, from the community's notes,
   statistics and the guidelines of content creators. It also needs the deck size rule (30 to 50 cards) settled.

### First survey of public sources (2026-12-28, not yet checked in a browser)

A read of plain page text only (no browser, no login); every line below still needs a check in a real browser.

- **malediction.gg deck builder, public listing** (`/play-network/decks`, `/play-network/deck-lists/`): the only
  source found with a win rate per list. It has "Highest Ranked Deck Lists" with a win rate and a game count, a
  Seeker filter for all twelve, an "Only Ranked Decks" switch and a sort by win rate. Ranked lists are named
  "<Seeker> #<hash>". Samples seen are 6 to 15 games. No player, date or game version is shown, and how games
  are recorded is not stated. The card lists themselves did not come back as text (probably loaded by script).
  Only the first page of results was read.
- **Seen on that first page**: Thundersteps 100% over 7 games; Vorendal 83.3% over 6 and 71.4% over 7;
  Nar'Tak 75.0% over 12 (its own page said 60.0% over 15) and 71.4% over 7. Nothing ranked was seen for the
  other Seekers on that page.
- **malediction.gg news, Adepticon 2026 recap**: the top three with a description of each list (Sigrith first
  and third, Londriel second); no records and no card lists.
- **maledictionstats.app**: nothing but the page title came back as text; its public pages need a browser.
- **Tournament result sites, Reddit, BoardGameGeek, content creators' channels**: not opened; unchecked.

What follows from it: a win rate per list exists only with small samples, so "best" needs a rule (for example a
minimum number of games) and stays provisional; some Seekers may have no ranked list at all.
