# Per-Seeker guides and hints: the method

How a Seeker's guide and hints for the Hard opponent (the agent) are prepared, checked and measured. Griza was the
pilot Seeker (2026-12-18 to 12-19); every rule here comes from something that went right or wrong in that round.
The registry, the limits and the tools are described in [agent_hints.md](agent_hints.md); this page is the process
around them.

**Level names** (decisions.md, 2026-11-20):
- **Easy**: the scripted Lua bot, code key `easy`.
- **Normal**: the scripted Lua bot with code key `hard` (key `normal` is the old Normal, harness only).
- **Hard**: the chat agent playing through the connector (Claude today; in-game text says "the agent" where other providers may plug in later); not a Lua bot.

In every run on this page the Seeker under test is played by Hard (Claude pilots through the connector) and the
opponent by the Normal bot (the harness's `bot_level="hard"`).

## The steps for one Seeker

1. **Community and public data first.** Read the Seeker's page on the stats site (overall win rate, the matchup
   table with game counts, terrain, card inclusion in winning lists) and any tournament report. Write it to
   `docs/dev/seeker_notes/<key>_community.md` with the date read and the sources. From it take: the best and the
   worst matchup among Seekers in the mod (with enough games to mean something), and how the deck wins according to
   the people who win with it.
2. **Baseline games, both matchups.** Ten seeds against the worst matchup and the same ten against the best, no
   guide and no hints, on the code as it stands. The worst matchup shows the deck's weaknesses and almost none of
   its own game; the best shows what its strong game looks like. One matchup alone misleads.
3. **Read the records.** For each set write down what decided the games: what this Seeker did in its wins, what
   beat it in its losses, and what the OTHER Seeker did that decided games
   (`docs/dev/seeker_notes/<other>_observed.md`; this is the start of that Seeker's own notes).
4. **Fix the view before writing advice.** Pilots report what in the replies was wrong, missing or misleading.
   Triage those reports against the code and fix the real faults first, then record the baseline again. For Griza
   the fixes moved the mean margin from -23.2 to -4.2 on the same seeds; the first guide moved it by nothing
   measurable.
5. **Write the guide, wins first.** The round card and the full notes lead with how the deck wins, then what beats
   it (the format and the tests: agent_hints.md, "Adding a Seeker").
6. **Choose the hints.** At most three plays and three risks (below).
7. **Review, then verify.** A separate review by agents that did not write the code, then fixes, then an
   independent check by mutation.
8. **Measure.** The same seeds with the guide and hints on, both matchups, blind pilots.
9. **Record the result** in this page's table and in the Seeker's entry in agent_hints.md, and keep the game
   results in the shape the final chart needs (per Seeker: matchup, seed, mastery both sides, with and without).

## Choosing hints

A hint stays only if it passes both tests:

- **The model misses it without the hint.** Measured on recorded games with `audit_hints.py`: how often the
  situation came up and what the agent did. A strength the agent already plays unprompted gets no hint; adding one
  "to enforce it" only costs context and pushes play toward a fixed line.
- **It decides games.** A relic carrier, the Seeker, a kill, the game ending, or a swing of about ten mastery.
  Positional and economy notices do not qualify.

Further rules:

- **Plays as well as risks.** A complex Seeker is played through its combos. Count plays against risks before
  building; the first Griza set had ten risks and two plays because it was derived from lost games.
- **Judge risks on the worst matchup and plays on the best.** Do not drop a play because the worst matchup never
  let it come up.
- **A hint is a fact with its numbers**, taken from the view (never recomputed beside it), never an order, never
  anything hidden (the enemy's hand, deck order).
- **Name effects, not enemy cards**, so nothing is fitted to the matchup the evaluation happens to use. A deck
  the tags do not classify gets "cannot be counted", never "none".
- **Loose triggers, hard budget.** A trigger checks that the situation is possible and the model judges whether
  it matters; a missed hint costs a game and a needless one costs a line. The budget keeps the noise down: a hint
  fires when its condition becomes true or worsens, a reply shows one play and one risk at most, and the limits
  per Seeker and per game are enforced by a test.
- **Early notices** (a round or two ahead, when a precondition appears) are allowed, at lower priority.
- **Check every claimed combo against the rules before building it.** Two of Griza's proposed plays did not
  exist: Deadly Bargain banishes, and a banish is not a defeat, so it does not trigger Last Wail.
- **General or per-Seeker:** a hint that gates itself on what the board shows is general, even if one Seeker
  prompted it.

## The three parts

Owner, 2026-12-19, after run 3: the mechanism should be universal, not a set of lines written per matchup, and
the playing agent should be able to look things up instead of being told everything. Built 2026-12-20, off unless
switched on: [agent_lookups.md](agent_lookups.md) and [agent_lookups_combos.md](agent_lookups_combos.md). A new
Seeker needs only a `combos` sheet; `threats` reads any deck from printed text.

| Part | Delivery | Content |
|---|---|---|
| General hints | pushed, capped | decisive facts in any game |
| `threats` | a lookup, and a pointer in the view when it matters | what the enemy's deck can do to you, by effect class |
| `combos` | a lookup; one line at the start says it exists | how to play the Seeker in hand |

- **Keys are effect classes with no Seeker attached.** Each card gets its classes from its printed text, so a
  deck's profile is computed and every Seeker and any imported deck is covered. A Seeker's name is a key only for
  a legacy no class describes.
- **Tag quality decides it.** A class is trusted only after a check against the printed text of every card that
  carries it (run 3's heal hint named a card that does not heal, from a tag that was too broad).
- **Public information only:** the deck list, cards seen cast, the face-up piles.
- **A lookup helps only if it is used.** Count the calls, and have the view point at it at the moment it applies.
- **A plan for a matchup is derived from the two profiles where it can be** (their deck outlasts yours: end
  early); hand-written text is the exception.
- **The combo sheet is cheap and is built for every Seeker,** though run 3 gives no reason to expect a gain for
  Griza (her main play was used in 55% to 86% of its chances unprompted). Its case is the more intricate Seekers.

## Measuring

- **The main figure is the lead through the game** (owner, 2026-12-19): this Seeker's mastery minus the
  enemy's after every round's End Phase, averaged over the game, and the share of rounds it was ahead. The
  final margin is lopsided: a win stops near 40 while a loss by relic dominance can run past -60. Report the
  lead, the final margin, the median and the wins side by side.
- **Outcomes only:** wins and mastery margin over matched seeds, a blind read of play quality, and the owner's
  own read. Whether the agent followed the guide is NOT measured; it is free to stray when the game calls for it.
  (The audit measures whether the model needed a hint, which is a different question.)
- **Same seeds, same code.** The baseline is recorded again whenever the view or the engine changes; servers run
  from a frozen copy of one commit.
- **Blind pilots.** The pilot's brief is the same in every arm and says nothing about guides or hints.
- **Ten games are noisy.** The spread of the margin was about 27 points; a difference of a few points proves
  nothing either way. Say so in the report.
- **The opponent is the Normal bot's version of its deck.** It may never play that deck's strongest lines (the Normal
  bot never cast three of Polinore's cards in twenty games). Community data covers what the bot does not show.
- **Count from the records, by the real wording.** Scores come from the "GAME OVER" line of each record, not from
  pilot reports. A count of how often a line appeared must search for the line's own words: a search for the
  trigger's name once reported "never fired" for a line that appeared in nine of ten games.

## Building and checking

- **Fixtures are real captured views** (`capture_fixtures.py`), from both seats. Fixtures written from the code's
  own expectations pass while the live path fails.
- **A trigger that raises is counted and shown** in `summary`, never silent.
- **Review by agents that did not write the code**, each on one concern, plus one reading the whole diff and one
  asking what is shaped around this Seeker only; an adjudicator re-checks each finding against the source. Then an
  independent verifier mutates the fixes in a full copy: delete, write a wrong value, move past the call the
  claim names.
- **Every subagent runs on Opus (building, review) or Sonnet (research)**, set on every call.
- **A filter may refuse a legal action only on proof.** The Rush of Salvation fix first hid a castable card from
  a human player because a sample of points found nothing; "not found" is not "impossible".

## Recording a run

Owner, 2026-12-19: every game is kept so that it can be read again later, for how it went and how the model
decided. A game cannot be replayed from its seed (the dice and the bot's choices diverge as soon as the pilot
chooses differently), so the records are the only copy.

Kept for every game, under `scripts/cache/seeker_runs/<seeker>/` (untracked, local):

| What | Where | Holds |
|---|---|---|
| The game record | `games/<arm>_s<seed>/` | every call the pilot made and the full reply it read (`agent_trail.jsonl`), the views sent, positions per decision |
| The pilot's transcript | `pilot_transcripts/` | the model's whole session: its thinking, every call and result. This is the only place the reasons for a move are written down |
| The pilot's report | `pilot_reports/` | what it says decided the game and what it found unclear |
| The brief | `games/briefs/` | the exact text the pilot was given |
| The server's console | `server_logs/` | |
| Metrics and audits | `metrics/`, `notes/` | `mine_games.py` output, hint audits, lead curves |
| The manifest | `run<N>_manifest.json` | commit, date, model, the flags of each arm, seeds, and for each game its score and the paths above |

Rules:

- **Copy out the same day.** The game folders live in a temporary folder while the run plays, and the pilots'
  transcripts live in the assistant's session store, which is cleaned after a number of days. Copy both when the
  run ends, then check the manifest lists no missing file.
- **Check the model from the transcripts,** not from what was asked for, and write it in the manifest.
- **Write the manifest before reading the results,** with the primary metrics and the stopping rule of the run.
- **Tracked docs carry the tables and the lessons; the cache carries the raw games.** Nothing with a local path or
  a user name goes into a tracked file.

### How to run a plan-against-no-plan pairing

Two agents play each other (`serve --two-seats`), one seat with the game plan (and, if wanted, the lessons) and the
other without (`--game-plan-seat`, `--lessons-seat`; `agent_game_plan.md`, "Per-seat switches"). The seat without
the plan reads what a host without the switches gives, so both pilots get the same brief.

`scripts/agent_bridge/eval_pairs.py` prints the launch plan; it starts no game. The evaluation plays 12 games per
ring pairing and 10 per mirror:

```
python scripts/agent_bridge/eval_pairs.py all <the 12 Seekers in ring order> --ring-games 12 --mirror-games 10 \
    --token-dir DIR --workdir-base DIR [--lessons --lessons-dir DIR]
python scripts/agent_bridge/eval_pairs.py ring <the 12 Seekers in ring order> --games 12 --token-dir DIR --workdir-base DIR
python scripts/agent_bridge/eval_pairs.py mirrors --games 10 --index-base 144 --pairing-base 12 --token-dir DIR --workdir-base DIR
python scripts/agent_bridge/eval_pairs.py pairs griza:polinore --games 12 --token-dir DIR --workdir-base DIR
    common: [--seed 1] [--port-base 9900] [--json]
```

For each game it gives the seed, the two Seekers, which seat has the plan and the exact `cli.py` argument list, in a
fixed order (pairing by pairing, the two games of a pair together).
- **Pairs on one seed.** The games of a pairing come in pairs with the same seed and seats, differing only in which
  seat has the plan, so they compare seed by seed. Every second pair swaps the seats.
- **The balance.** Any even number of games works. The plan's header says, per pairing, who holds the plan from
  which seat how often: with 10, `a: p1 x3, p2 x2; b: p1 x2, p2 x3`; with 12 (a multiple of 4) each Seeker holds it
  three times from each seat. In a mirror each seat holds it in half the games.
- **Seeds.** Pair k of pairing i plays seed `seed + 100 * i + k`, so no two pairings share a seed.
- **`all`** gives the ring, then the 12 mirrors, numbered on. Two separate invocations of one run take
  `--index-base` (games planned so far) and `--pairing-base` (pairings so far), as the `mirrors` line above does after
  a 12-game ring (144 games, 12 pairings).
- **Per game:** its own port (`--port-base` plus its index; default 9900, never 8765, 8766 or 9800), token file and
  game folder. `--token-dir` and `--workdir-base` are required.
- **Lessons.** `--lessons` gives them to the seat with the plan, and every game of the run shares one file,
  `<lessons-dir>/lessons.json` (`--lessons-dir` is required with it). The file is locked on every read and write and
  keeps its notes per pairing, so sharing it is safe, and it is how a later game reads an earlier game's note. With
  the lessons carried over, the order matters: a note reaches only the games started after the game that wrote it
  ended. Start the games in the listed order; the plan prints a NOTE saying so.
- **No seat timeout.** With `--seat-timeout`, a pilot's thinking time between calls counts against it, and planning
  takes about 25 seconds: leave the timeout off (as `eval_pairs` does) or set it well above that.

To mine a two-agent game, `mine_games.py <folder>` reads each seat apart (or `--seat player1|player2`): that seat's
requests, answers and trail, with its `game_plan` and `lessons` switches in the output; `--by plan` groups the games
by plan seat against control.

Attribute each result from the record, not from the launch command: the first row of each seat's trail and each
seat's `summary_<seat>.json` hold `seat_switches`, and the host's console prints them at the start.

## Results

| Seeker | Matchup | Arm | Wins | Mean lead through the game | Rounds ahead | Mean final margin | Mean rounds |
|---|---|---|---|---|---|---|---|
| Griza | Polinore (worst) | baseline | 4 of 10 | -2.7 | 33% | -15.2 | 5.4 |
| Griza | Polinore (worst) | guide and hints | 4 of 10 | +0.3 | 38% | -12.4 | 6.3 |
| Griza | Auric (best) | baseline | 10 of 10 | +10.8 | 71% | +24.5 | 4.9 |
| Griza | Auric (best) | guide and hints | 7 of 10 | +11.0 | 71% | +12.9 | 5.7 |

Griza, run 3 (2026-12-19, commit 24598e4, seeds 1 to 10, blind Opus pilots). Paired by seed, hints minus
baseline: against Polinore the lead through the game is +3.0 (standard error 5.2) and the final margin +2.8
(13.4); against Auric +0.2 (4.6) and -11.6 (8.2). **No measurable difference in play.** Against Auric the hints
games ran longer and three were lost late. An earlier run of the first guide alone, on earlier code, gave
5 wins / -7.4 against 4 wins / -4.2.

The audit replayed every game through the triggers, the baseline games included, and compared what the agent
did in the same situation with and without the line:

| Situation | Line shown | No line |
|---|---|---|
| Spirit Master available, taken | 10 of 36 | 9 of 29 |
| A lone unit engaged, then lost | 41 of 67 | 36 of 60 |
| A carrier's husk would land for the enemy, then lost | 24 of 53 | 28 of 51 |
| One defeat from 40, then it happened | 17 of 23 | 16 of 20 |

What this run taught:

- **A hint that repeats a fact the view already shows changes nothing.** All nine did.
- **The losses came from what the view does not know:** the enemy's reach after a move, forced movement taking
  a unit off a husk it denies, damage without a roll finishing a low carrier, free attacks and refreshes that
  make "not attackable" false, and a newly deployed unit whose defeat ends the game. A hint is worth its place
  only when it carries knowledge of this kind.
- **Key such hints on what the enemy's deck can do** (an effect class present in its deck, hand or discard),
  not on the enemy Seeker's name; a name is the exception, for a legacy no other deck has. The limits hold
  across all layers together.
- **A hint that states something false costs more than no hint.** Two play lines did (a card said to heal that
  does not; a trade figure without the carrier's -10). Every figure a hint prints needs a test against the
  card's real effect.
- **A warning about losing the game must not be crowded out** by the per-round limit, and must count a unit
  about to be deployed.
- **In the best matchup the agent needed nothing**, so the best-matchup baseline is the test of whether hints
  cost anything.

### Griza, run 4: the lookups (2026-12-20)

Commit 374e671, Hard's Griza against the Normal bot's Polinore, blind Opus pilots, the same brief in both arms. Baseline: the
defaults (general hints on, lookups off). Lookups: the same plus `--lookups`. Ten seeds first; the stop rule
fired on one primary metric (risky ends per round, -0.20, about 0.6 standard deviations in the expected
direction), so fifteen more seeds were played per arm. Paired by seed, lookups minus baseline:

| Primary metric | Baseline | Lookups | Difference, seeds 1-25 | Seeds 1-10 | Seeds 11-25 |
|---|---|---|---|---|---|
| Mean lead through the game | -5.7 | -4.2 | +1.6 (sd 16.5) | +3.2 | +0.5 |
| Own units lost per round | 0.85 | 0.83 | -0.02 (sd 0.29) | -0.06 | +0.01 |
| Risky ends per round (50% or more this round) | 0.93 | 0.96 | +0.03 (sd 0.41) | -0.20 | +0.18 |
| Share of 80% kills taken | 0.78 | 0.66 | -0.12 (sd 0.42, 18 seeds) | -0.12 | -0.13 |

Wins: 5 of 25 in each arm. Mean final margin -21.4 against -22.1. **No practical difference.** The gap that
triggered the extension reversed in the new seeds: it was noise. The one metric that moved the same way in both
halves is the share of 80% kills taken, and it moved the wrong way; it is a small effect on 18 seeds and is not
a finding, but it is the thing to watch if the lookups are ever switched on by default.

How much the lookups were used, in the lookups arm, over 25 games: the `combos` sheet was read in 18 games;
`threats <own unit>` was called 23 times in 17 games; `threats deck` 4 times in 4 games; the pointer was shown 9
times in 8 games. The baseline pilots called the old `threats` forms 17 times in all.

What this run taught:

- **Being able to look a thing up did not change play either.** The pilots read the sheet once and asked about a
  unit about once a game. The losses were not for want of that information.
- **The pilots' reports name the same few causes in both arms,** and none is covered by a lookup:
  - A dying relic carrier's Last Wail move or charge moves where its husk drops, and a carrier's defeat anywhere
    leaves a husk the enemy can claim in the same End Phase. Many games turned on this; the prompt shows only
    the defeat's own figures.
  - Damage without a roll (Twin Flames, Liastrum Discharge, recast from the discard) reaches at any range, so a
    low carrier or Seeker is not safe by distance. The shown kill chance counts attacks only.
  - Forced movement (Knockback, Pull) takes a lone denier off its husk.
  - A relic on a cheap or low unit, or on the Seeker, makes that unit's defeat a swing of 13 to 20.
  - Spirit Master was reported as never usable in many games: the Spirit must have the enemy within Griza's
    own 1 inch reach and be within 6 inches of her with line of effect, and the view offers it "after a move"
    without saying where Griza must stand.
- **These are facts for the view at the moment of the decision,** in its own figures (the swing of a defeat with
  the husk it leaves, the kill chance with the spells counted), not for a hint line or a lookup.

Records: `scripts/cache/seeker_runs/griza/run4_manifest.json` (local): every game's folder, brief, server log,
pilot transcript and report, the summaries with the call counts, the metrics, and the decision to extend,
written before the new seeds were started.

### Griza, run 5: the faults fixed and the defeat figures (2026-12-21)

One arm, ten games (seeds 1 to 10), Hard's Griza against the Normal bot's Polinore on main `213e2e6`: the faults the
recorded games showed are fixed (pull requests #151 and #152) and the view carries the defeat figures (#153; see
`agent_bridge.md`, "Defeat figures"). Default settings, lookups off, run 4's brief text. Compared with run 4's
stored baseline arm on the same seeds; the baseline was not played again, so day and pilot sessions differ, and a
seed fixes the setup only. The manifest was written before the first game.

| Metric (seeds 1 to 10, paired by seed) | Run 4 baseline | Run 5 | Difference (sd) |
|---|---|---|---|
| Wins | 3 of 10 | 3 of 10 | 0 |
| Mean lead through the game | -3.5 | -0.6 | +2.9 (9.3) |
| Own losses per round | 0.80 | 0.71 | -0.08 (0.26) |
| Risky ends per round | 1.02 | 0.91 | -0.11 (0.32) |
| Share of 80% kills taken | 0.89 | 0.48 | -0.41 (0.34) |
| Share of reachable claims claimed | 0.58 | 0.86 | +0.28 (0.28) |
| Own carriers lost | 0.8 | 0.9 | +0.1 (1.5) |
| Enemy mastery from husk reclaims | 10 | 7 | -3 (11.6) |
| Final margin | -10.0 | -13.4 | -3.4 (33.3) |

**Reading.** No practical difference in results. The three risk metrics moved the expected way by about 0.3 of a
standard deviation each, which ten games cannot tell from noise. The stop rule did not fire and the run was not
extended. Two things did move by about one standard deviation, in opposite directions: more of the reachable claims
were taken, and fewer of the kills shown at 80% or more were taken. The second may not be like for like (the new
build showed 30 such kills against 22), but two pilots also wrote that the exposure stops and figures pushed them
into a passive standoff against Polinore's ranged units.

**The new lines in play.** All four reached the pilots: the husk clause 12 times in 3 games, the Last Wail husk
texts 70 times in 5 games, the no-roll tail 18 times in all 10 games, the forced-movement tail 20 times in 3 games
(a line repeated in a later reply is counted again). In seed 3 a carrier at 3 health and a 99% kill had no husk
clause, and the enemy claimed its husk that End Phase; the cause has not been looked into.

**What the pilots named** (reports in `pilot_reports/Pilot_n5p_seed_*.md`): no plan in the guide for an all-melee
deck against a ranged one (three reports); the kill-plan total reads too high because it counts a unit's later
attacks although it may die between them (three); Spirit Master needs the Spirit within 1 inch of the target and
Reach does not count, said only after a refusal (three); Soul Sacrifice paying for a swift at no echo, and the
Somber Surrender heal that sets off Essence Burst, are not in the guide as combo lines (two); the echo lines after
Dilemma of Fate read "6 -> 3" and then "3 -> 3" (three).

**Records.** `scripts/cache/seeker_runs/griza/run5_manifest.json` lists every game with its record, brief, server
log, summary, pilot transcript and report; the mined metrics are in `metrics/run5/metrics.json`. All ten pilots ran
on `claude-opus-5-5`.

### Griza, run 6: run 5's faults fixed and the melee-against-ranged hint (2026-12-21)

One arm, ten games (seeds 1 to 10), Hard's Griza against the Normal bot's Polinore on the content of pull request #156
(main `5bb06a1`): the faults run 5's games and reports showed are fixed (`agent_bridge.md`, "Run 5's faults") and
the general orientation hint `melee_vs_ranged` is on (`agent_hints.md`). Default settings, lookups off, run 5's
brief text. Compared with the stored arms of run 5 and run 4 on the same seeds; neither was played again. The
manifest was written before the first game. Two changes were tested together, so a difference could not have been
put on one of them.

**Where the hint came from.** Run 5's games, read round by round: the three wins made five or more melee attacks in
rounds 2 and 3 and none of the seven losses did; five of the seven losses pulled back more than 3 inches towards
their corner in those rounds, which did not take them out of reach; units left at a shown kill chance of 80% or
more died that round 22 of 47 times. Over runs 3 to 5 (80 games) five or more early attacks won 10 of 21 against 11
of 59 otherwise.

| Metric (seeds 1 to 10, paired by seed) | Run 4 baseline | Run 5 | Run 6 | Run 6 minus run 5 (sd) |
|---|---|---|---|---|
| Wins | 3 of 10 | 3 of 10 | 3 of 10 | 0 |
| Mean lead through the game | -3.5 | -0.6 | -1.9 | -1.3 (7.4) |
| Final margin | -10.0 | -13.4 | -14.9 | -1.5 (23.2) |
| Own losses per round | 0.80 | 0.71 | 0.76 | +0.05 (0.20) |
| Risky ends per round | 1.02 | 0.91 | 1.00 | +0.09 (0.47) |
| Share of 80% kills taken | 0.89 | 0.43 | 0.81 | +0.38 (0.32) |
| Share of reachable claims claimed | 0.58 | 0.86 | 0.61 | -0.25 (0.39) |
| Own carriers lost | 0.8 | 0.9 | 1.1 | +0.2 (1.4) |
| Enemy mastery from husk reclaims | 10 | 7 | 7 | 0 (13.3) |
| Rounds | 5.3 | 5.4 | 6.1 | +0.7 (1.6) |
| Melee attacks in rounds 2 and 3 | not counted | 3.3 | 3.5 | +0.2 |

(Run 5's share of 80% kills taken reads 0.43 here and 0.48 in run 5's own table: the miner was run again over all
three arms.)

**Reading.** No practical difference in results, for the fourth run. The stop rule did not fire and the run was not
extended.

- **The hint did not change the early play.** It reached every pilot twice a game; attacks in rounds 2 and 3 stayed
  where they were. The association it rested on did not repeat: of the three games with five or more early attacks
  one was won (seed 9), and the other two wins had 3 (seed 6) and 0 (seed 10).
- **The result follows the seed more than the build.** Seeds 9 and 10 were won in all three arms; seeds 1, 2, 3, 5
  and 7 were lost in all three. Only seeds 4, 6 and 8 changed hands, one win each to a different arm.
- **Run 5's passive reading did not repeat.** Kills shown at 80% or more were taken again at run 4's rate and
  reachable claims were taken less, also at run 4's rate. So that pair of figures in run 5 reads as noise between
  pilots, not as an effect of the defeat figures.
- **The fixed lines printed.** The kill plan's "falls first" clause 39 times in 9 games, the "is itself at kill"
  clause on a held husk claim 116 times in 9 games (repeats in later replies counted again), the NOT TOGETHER line
  26 times in 10 games. No pilot met the one-step target form or a Last Wail menu with one reading.

**What the pilots named** (run 6 reports; none triaged): EXPOSURE's kill % stands near 100% on most units on most
turns and stops informing (two, and one more asks what to protect first); Decaying kills a unit on its forced
activation and nothing says so at deployment (two games lost a husk denier this way); Deadly Bargain moving a relic
to a fresh Spirit is not in the guide, and what a banished carrier costs is not said (four); a planning line
suggested Spirit Master through a Spirit whose own Reach does not count, and the engine refused it (one); Rush of
Salvation covers only the first of an attacker's two attacks (two); exactly 1.0 inch reads as in claim range in one
line and not in another (three); Sweep offered under Last Wail with one target in reach (one); Teleport not offered
under Last Wail (one).

**Records.** `scripts/cache/seeker_runs/griza/run6_manifest.json` lists every game with its record, brief, server
log, summary, pilot transcript and report; the mined metrics of the three arms are in `metrics/run6/metrics.json`.
All ten pilots ran on `claude-opus-5-5`.

### Looking for a second tuning matchup (2026-12-21 and 22)

Three more sets of ten games, each Hard with one Seeker against the Normal bot (code key `hard`), on the build of
PR #158 with the connector's defaults (general hints on, per-Seeker lines off, lookups off), seeds 1 to 10, one
blind Opus pilot per game.

| Hard plays | The Normal bot plays | Wins of 10 | Losses |
|---|---|---|---|
| Londriel | In'Gor | 9 | seed 8 (36-41) |
| Auric | Vorendal | 9 | seed 4 (20-44) |
| Auric | Polinore | 8 | seeds 3 (20-43) and 5 (12-42) |

- **None has room.** Hard beats the Normal bot with almost any Seeker, so a matchup at 8 or 9 of 10 cannot show
  that a change helps. The Seeker ranking from bot-against-bot games (Auric 23%, Polinore 82%) says how the Normal
  bot plays each Seeker and does not predict Hard's results.
- **A five-game probe is not enough to pick a matchup.** Auric against Polinore split 3-2 on seeds 1 to 5 and then
  won seeds 6 to 10. Probe with ten.
- **Griza against the Normal bot's Polinore stays the tuning matchup** (3 of 10 in runs 3 to 6, the same seeds
  lost each time). Owner, 2026-12-22. If it does not improve, the next one is Griza against Auric with Hard on both
  seats (`serve --two-seats`), recorded fresh.
- **The baseline never includes what is being tested** (owner, 2026-12-22): it is the fixed build with the
  defaults, without the planning step or any new guide.
- Auric against Polinore, mined: mean lead 3.8 mastery, ahead in 51% of rounds, four wins by 7 or less. Both losses
  had Auric's melee units worn down by ranged fire and no-roll spells, then relic carriers lost.

**What the pilots named.** The 30 reports of these sets and the ten of run 6 were triaged together against the
records: 29 faults, 35 gaps, one rules question left to the owner (Warding Insight when Ark's Vision draws the card
it looked at), about 50 misreadings. The faults and gaps are fixed in the same build (see `agent_bridge.md`, "The
faults of four sets").

**Records.** `scripts/cache/seeker_runs/londriel/run1_manifest.json`, `.../auric/run1_manifest.json` and
`.../auric/run2_manifest.json`, with each game's record, brief, server log, summary, pilot transcript and report;
mined metrics under each Seeker's `metrics/`. All thirty pilots ran on `claude-opus-5-5`.

## The agent's own game plan and lessons, first measurements (2026-12-22)

Matchup: Hard's Griza against the Normal bot's Polinore, ten games an arm, Opus pilots, serve defaults
unless stated. Records, plans, lessons, transcripts and metrics are kept locally under
`scripts/cache/seeker_runs/griza/` (`run7_manifest.json`, `run8_manifest.json`, `run9_manifest.json`).

| Seeds | Arm | Wins | Mean lead | Final margin | Own carriers lost | Own Seeker defeats |
|---|---|---|---|---|---|---|
| 1-10 | baseline (the fixed build of PR #160) | 2 | -1.5 | -26.1 | 1.9 | 0.8 |
| 1-10 | game plan | 2 | -6.4 | -18.7 | 1.6 | 0.4 |
| 11-20 | baseline | 2 | -9.0 | -30.9 | 1.5 | 0.5 |
| 11-20 | game plan with lessons | 3 | -1.9 | -9.5 | 1.1 | 0.2 |

What these show:

- **The baseline is steady at 2 of 10** on both sets of seeds (and 3 of 10 in the four older runs), but which
  seeds are won changes from run to run. Compare totals and the lead, never seed by seed.
- **The plan alone did not help.** Every agent wrote a plan in 9 to 27 seconds, 6 of 10 wrote one part only,
  none amended it and ten games had one read. Eight of the ten plans said to close the distance fast on a
  ranged spell deck, which is the line that lost the baseline games. Seeing the enemy's cards by effect is
  not the same as knowing what works against them.
- **Lessons moved every outcome measure**, the win count least (one game, within chance at this size). The
  five lessons were written by an agent from its own twenty after-game reports of seeds 1-10, with no
  conclusions of ours, imported through the connector's checks, and tested on seeds none of them came from.
- For that arm the plan step had two changes: the start line asks for all three parts, and the plan is shown
  once a round instead of only naming the command. All ten then wrote three parts. Still no amends.
- Lessons are read and not always followed, as the owner's rule intends: two of the seven losses put a relic
  on Griza with the lesson against it read; one overcorrected and never deployed her.
- Planning took 25 to 39 seconds from the first call to the first act, inside the mod's 90-second idle offer.

Practices this adds: lessons come from the agent's own reports, never from us; test them on new seeds with
a fresh baseline on those seeds; each parallel game gets its own copy of the lessons file; write the
manifest and briefs before any game.

### Second and third rounds: seeds 21-30, before and after the husk forecast fix (2026-12-22 and 23)

Same matchup and method (`run10_manifest.json`, `run11_manifest.json`). Run 10 is on the build with the
view faults of the run 7 baseline fixed (PR #162); run 11 adds the husk forecast fix (PR #163) and changes
nothing else. Both lessons arms read the same six lessons.

| Run | Arm | Wins | Mean lead | Final margin | Rounds ahead | Own carriers lost |
|---|---|---|---|---|---|---|
| 10 | baseline | 0 | -12.5 | -32.9 | 6% | 1.1 |
| 10 | game plan with lessons | 3 | -3.6 | -14.1 | 25% | 1.1 |
| 11 | baseline | 2 | -5.4 | -23.1 | 30% | 1.5 |
| 11 | game plan with lessons | 4 | -1.5 | -8.8 | 39% | 0.9 |

What these show:

- **Three rounds, one direction.** Plan with lessons won 3, 3 and 4 of 10; the baseline 2, 0 and 2. Together
  10 of 30 against 4 of 30 (Fisher, one-sided, 0.06). The final margin is the stronger measure: over the
  first two rounds, paired by seed, +20.1 points a game (18 of 20 seeds better, sign-flip p 0.003); in the
  third round alone +14.3 (5 of 10 seeds better, p 0.22). Ten games an arm cannot confirm a gain of this
  size; twenty can.
- **The view fixes alone did not lift the baseline** (run 10: 0 of 10). Fixing what the agent is shown is
  needed for the record to be trusted, but it is not what wins games here.
- **The husk forecast fix:** both arms had a better margin after it on the same seeds (baseline -32.9 to
  -23.1, lessons -14.1 to -8.8). The baseline has moved between 0 and 2 wins with no change at all, so ten
  games do not separate this from run-to-run noise. The new clause was shown in every game.
- **The lessons were consolidated before the second round.** Fifteen notes no longer fit the 2,500
  characters the agent is shown, so an agent rewrote them into six (2,437 characters), by effect, with both
  sides kept where the notes disagreed; they were imported through the connector's checks. The connector
  has no consolidate step of its own yet.
- **Planning takes 22 to 32 seconds**, once per game; the first move comes about 35 seconds in against 13
  without a plan.
- **What still loses:** low-health relic carriers and Griza herself to damage spells that need no roll and
  reach any range, cast twice a round. The lessons say so and carrier losses did not fall until run 11.
  It remains a losing matchup at 30 to 40%.

