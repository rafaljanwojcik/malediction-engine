# Mining recorded games: the metrics

`scripts/agent_bridge/mine_games.py` reads recorded agent-bridge games (read-only) and reports, per game and per set,
much more than the outcome: the lead through the game, a mastery ledger that must reconcile with the final score, the
own losses and their circumstances, per-situation rows, mechanical misplays and resource use. Ten games per arm cannot
be read from one number; this is what each game gives beyond it.

    python scripts/agent_bridge/mine_games.py <game folder or packed record> [...] [--json out.json] [--by set]
        [--summary summary.md]
    python scripts/agent_bridge/mine_games.py <game folder> --pack fixture.json.xz      # a trimmed test fixture

Tests: `python -m unittest scripts.agent_bridge.tests.test_mine_games` (four records read by hand, packed under
`tests/fixtures/mine_*.json.xz`; the planeval extracts `mine_setup_*` and `mine_s292_*` are packed the same way). Griza run 3's output: `scripts/cache/seeker_runs/griza/metrics/` (untracked).

## What it reads

A game folder (a console game's workdir) holds three records; the tool prefers the structured ones.

| Record | What it gives | Used for |
|---|---|---|
| `req/<n>.json` + `out/<n>.txt` | every request the bridge sent the game side and its answer, in order: decisions (type, unit, options with `kind` / `price`, a reaction window's `stakes`), answers (`delivered` label, `alarm` such as `M5 defeated`, `moved_to`), the engine's `events`, and the structured views (`view`: round, phase, both masteries and echo, every unit with hp, carrier, `defeat` text and `exposure`, husks with `mine` / `could` / `used` / `by`, BEST SHOTS and GAINS rows) | almost everything |
| `agent_trail.jsonl` | the pilot's calls and the text replies it read | the GAME OVER line, the `=== ROUND N` headers, the move-plan / warning exposure figures, the `STOPPED ... '!'` warnings |
| `decisions.jsonl` | the seats (`me`, `p1`, `p2`) | which Seeker is whose |

Every metric is computed from these by the rules below. A metric the record cannot give is `None` ("not available").

## A. Through the game

- **Lead after each round** (`through.lead_after_round`): own mastery minus the enemy's after each round's End Phase.
  Rounds before the last: the trail's header `=== ROUND N (since your last view R..'s end phase passed: mastery you a
  -> b, enemy c -> d` (b and d, booked to round N-1); the last round: the `GAME OVER` line. Checked against the
  structured views (the first view of each later round; the last view): `views_agree` was true in all 40 run-3 games.
- **Mean lead**, **share of rounds ahead** (lead > 0), **decided after round** (the round from which the sign of the
  lead never changes again: ahead / behind / level for good), **rounds**, **result**, **ended by** (mastery,
  relic_dominance, deck), **final margin**: from the same curve and the GAME OVER line.
- Blind spots: the lead is sampled once a round; a swing inside a round and back is invisible. A level round (lead 0)
  is neither ahead nor behind.

## B. The mastery ledger

Every change of either side's mastery between two consecutive structured views is attributed:

| Cause | Rule |
|---|---|
| `relic_claim` | a claim event `Red/Blue claims <relic> with <unit>: +10 Mastery` at one of the original husks (those in the first deploy / action view) |
| `husk_reclaim` | the same at a husk that appeared later (a defeated carrier's), by the husks newly `used` in the later view |
| `unit_defeat` / `seeker_defeat` | a unit in the earlier view and not in the later one: the gain is the `defeat: you/enemy +N` text the view gave that unit (the unit's worth; a Seeker by card name) |
| `carrier_lost` | the `, you/enemy -10` part of the same text (the relic carrier's owner) |
| `banished (no mastery)` | a gone unit named by `[banished] ...: Red/Blue banishes <card> from the table`; worth 0. A banished carrier's -10 is booked only when the owner's mastery shows it: taken in plan_pol_s5 and base_pol_s3 (the carrier left a husk); none in h3p_s8, because there the Deadly Bargain deployed a Spirit (M7) in the carrier's place, which equips the relic (the card's text), so no -10 was due. Not evidence of an engine difference |
| `other` | what is left of the interval's change |

**Reconciliation**: the named causes plus the starting mastery must equal the final score from the GAME OVER line,
for both sides; `ledger.reconciles` and `ledger.check` say so per game, and the summary lists any game that does not.
`check.other_gross` sums the `other` rows that cancel out: a change the views showed one interval later than the
unit's removal (older records drop a unit waiting on Last Wail from a view; a unit that reappears with the same code
and card in the same round is not counted as gone). All 40 run-3 games reconcile; their `other` rows cancel within each game (32
points gross over the 40 games, a change the views showed one interval away from the removal; per round such a pair
can fall either side of a round boundary). The 40 older-set games (base_pol, base2_pol, strat_pol, plan_pol)
reconcile too, and their lead curves from the headers and from the views agree.

Blind spots: the cause is inferred from the views and events, not read from an engine log (there is none in the
record). A code reused by a later unit, removed and redeployed between two views, would hide a defeat (not seen in
run 3: it would show as `other`). A mastery effect of a card no rule above names is booked as `other` and breaks the
reconciliation visibly.

## C. Own losses

One row per own unit defeated (`losses`; a banished unit is a row with `banished: true` and is not counted as a loss):

- **round, unit, card, worth** (to the enemy), **carrier**, **Seeker**;
- **killed_by** / **killer**: the last event before its removal that hurt or removed it: `attack` (`<side> X vs
  <card> — ... damage=N`, qualifiers such as `(free attack)`, `(Fang of the Damned)` kept in `killer`), `retaliation
  (free)` (`retaliates vs`), `free hit` (`free-hits`), or a `[damage] Mx ... lost N health to <source>` line, classed
  from the event text alone (no card list):
  - `spell (no roll)`: the source is `a spell (...)`;
  - `attack rider`: damage an attack carried beyond its own line (Rend, Devastate; the older engine printed such a
    rider as `an effect`): the nearest attack line before it in the same reply has this unit as its target (by the
    unit the source names, when it names one), or, for an unnamed `an effect`, this unit as its attacker;
  - `own effect`: the source is the unit or its own side's: `its own ...`, a named own unit (`... of Mx (...)`), a
    bare skill or relic name (`Decaying`, `Recoil`, `Fang of the Damned`) in the unit's own attack or activation or
    right after its own side's cast;
  - `effect (no roll)`: any other source (an enemy unit's aura such as `Noxious Fumes of Ex (...)`, a Death Throes,
    an effect after an enemy cast, an unnamed effect with nothing telling before it).
  A cast that removes the unit with no damage (`Red|Blue casts <spell> on <targets>.`, the unit's code in the
  `[spell]` line before it, no later damage or heal line for it that round) is `own effect` for its own side's cast
  (Pact of Demise; a banished unit is its own `banished` row, not classed) and `spell (no roll)` for the enemy's; a cost paid in
  health instead of echo (`[<card>] X takes N damage instead of N echo`) is `own effect`. `hurt_in_killing_activation`
  lists every hurt in that activation in order. The search runs from the
  last view that showed the unit alive to the end of the reply that carried its last `defeated` alarm; a Last Wail
  unit stays on the board at 0 health until it acts, and an attack shown before a reaction window lands after it;
- **hp_when_killing_activation_began**: the unit's health in the view just before the activation that killed it
  (an enemy activation's `[OPP] Ex (...)` header, or the own `activate` answer); when damage behind a reaction window
  landed after that view, the first view after the start is used if nothing touched the unit in between;
- **risk_at_last_view_before_{this_round, next_round, this_or_next}**: the view's kill figure for the unit in that
  view's exposure text, by half (0: no exposure entry, i.e. no enemy reach shown). The text has two halves: `rest of
  this round: ...` (the enemy activations left this round) and `their next activations there: ...` (next round), each
  followed by its conditional figures (`with Liastrum Stride (seen played): ...`); when the two are the same the view
  writes one part, `each of this round and their next activations: ...` (before S273: without `each of`), which
  counts for both (the same figures for each half alone, never added). `this_round` is the highest
  `together kill N%` of the first half (0 when the text has none: no enemy attack left this round), `next_round` of the
  second, `this_or_next` of all (the single figure of the earlier versions);
- **risk_where_left_{this_round, next_round, this_or_next}**: the same three for where it ended its own last
  activation before the death (see D4 for how). `losses_flagged_50_this_round` / `_this_or_next` count losses whose
  figure there was 50% or more.

Blind spots: an attack line names the target's card, not its code; with two own units of one card the code comes from
the bot's answer next to it (`-> attack M6`) or the reaction window's `stakes.unit`, and `name_shared` marks the row.
In run 3 one of 142 losses (13 banishes aside) found no event (a unit removed inside Last Wail's grant). The exposure figure counts
attacks, not the enemy's spells: a unit killed by Liastrum Discharge from across the board can show risk 0. The
`[damage]` classes read the event text, not an engine log: an unnamed `an effect` (records before fix round 5) is an
`attack rider` only by its place right after an attack the unit was in, and could be another effect landing then; a
bare name is `own effect` by its place in the own reply, so an enemy effect with a bare name landing in the own
activation with no enemy line before it would be counted as own (none seen in run 3). In run 3 the two losses classed
`effect (no roll)` before (b3a_s4 M7, h3a_s4 M5) are `attack rider`.

## D. Per-situation rows

Each is a list of rows (game, round, unit, what the view showed, what was done, what followed) in the JSON.

1. **Kill rated 80% or more** (`kill_chances`): each (round, unit, target) the first time a BEST SHOTS or GAINS row
   gave `kill` >= 80 while the unit could still act (not exhausted, or active). `taken`: an answer in that unit's
   activation that round attacks, charges or uses a skill on the target; `killed`: the target is absent from the first
   view after the activation. `target_gone_first`: another unit killed the target before this one activated (no choice
   left; excluded from the shares, as are units that never activated after the row). `kill` is the view's figure with
   Protection absorbing (`kill_unabsorbed` ignored).
2. **A claim in reach** (`claim_chances`): each (round, husk) where, in any action-phase view, an own unit was in the
   husk's `could` (can get to claim range this round) or `mine` (claims as things stand); `claimed_by_me`: the husk is
   `used` by this seat in a view of that round or the next. None for the last round (no later view).
3. **Spirit Master available** (`spirit_master`): core's own proxy_attack test (`Core._hint_proxy_attack`, the one
   `audit_hints.py` replays) on each decision and the view read right after it, first time per round and (master,
   proxy, target); a "one move away" row has target `move`. `taken`: the master's activation that round uses `skill
   Spirit Master` (on any target). This differs from the audit, which reads the activation of the unit whose menu fired;
   counts here are therefore not the audit's.
4. **Activation ended at kill risk >= 50%** (`risky_ends`): the risk at the unit's end spot: if it moved, a figure shown
   for exactly that spot (the trail's move-plan line `Mx at (x,z): ... together kill N%`, a `STOPPED` warning's
   `EXPOSURE Mx at (x,z)`, a `toward` reply), else a view read after its last move; if it did not move, the last view
   before its `end activation`. Each row carries the figure by half (`risk_this_round`, `risk_next_round`,
   `risk_this_or_next`, as in C); a row is listed when either half is 50% or more. `died`: a `Mx defeated` alarm, or a
   view without it, before its next activation (which can be next round); `died_this_round`: the same before the
   round ends. Scalars: `risky_ends_50_this_round` (and `_per_round`, `_died_this_round_share`): the rest-of-this-round
   figure at 50% or more, the choice made against the enemy activations still to come; `risky_ends_50_next_round`;
   `risky_ends_50_this_or_next` (and `_per_round`, `_died_share`): either half, the single figure of the earlier
   versions. In run 3, 130 of the 260 either-half rows reached 50% this round. `risky_ends_cover` says how many
   activations had a figure at all (run 3: 65-96% a game, 81% on average); the others are not rows.
5. **Seeker at half health or less ending in reach** (`seeker_low_exposed`): the same end-of-activation figure for the
   own Seeker, its hp at most half its max, risk > 0 in either half; `died` as above.

## E. Mechanical misplays

- **AP left with an attack on the menu** (`ap_left_with_attack`): an `end activation` answer (not auto) at an
  `action_choose_action` whose options listed an attack, a charge or a skill on an enemy. Estimated cost: the best
  kill x worth the last view gave that unit (BEST SHOTS / GAINS); usually 0, since most such attacks had kill 0%.
  Claims are not included: a claim is a move to claim range, never a menu option.
- **Warning overridden** (`overrides`): a step the bridge stopped on (`STOPPED at step N ('<step>')`) with an
  EXPOSURE kill figure >= 50% (either half: the warning's own figure, not split) or `LETHAL`, resent by the next act
  as `<step>!`. `died`: the named unit died during that
  activation or before its next. A `!` sent without a preceding warning is not counted.
- **A husk left for the enemy in the last round** (`last_round_husks`): an own carrier defeated in the last round
  played (it leaves a husk); `enemy_reclaimed_that_round`; cost = its worth + 10 + 10 if re-claimed.
- **Echo unspent** (`unspent_echo_rounds`): a round in which the own activation menu offered a spell (option kind
  spell / swift, its `price`), this seat cast none, and the echo left at the round's last view was at least the
  cheapest price. **No mastery cost**, and not a loss in itself: unspent echo carries over (game_rules.md 3.2, "Echo is
  cumulative (added to unspent echo)"); and Soul Sacrifice lets Griza pay with health, so a spell is offered with 0
  echo. `echo_at_end` (the last view's own echo) is the part that scores nothing.

## F. Resource use

- **Spells cast per round, each side**: `[spell] / [swift] Red|Blue casts <card>` events by round (a reaction swift
  counts; a spell played free by Echo of Sarstan counts).
- **Echo spent, each side**: the sum of drops in that side's echo between consecutive views of one round (deploys,
  equips, spells). A gain and a spend between the same two views cancel (Essence Binder's echo, for one).
- **Cards spent as bids**: `BID REVEAL — Red bid X (echo N)   vs   Blue bid Y (echo M)` lines, per side and round.
- **Health paid by the Seeker** (Soul Sacrifice): `[Soul Sacrifice] <Seeker> takes N damage instead of N echo for
  <spell>.`, per game and round.

## G. The setup, scored apart from play (`setup`)

The setup bid decides the corner or round-1 initiative before a unit moves. In the 72 planeval games the plan seat
bid more and won the bid 2:1, and the bid winner won the game 35 of 72 (recap C §2). So the setup is scored on its
own and never mixed into the play measures.

| Measure | Rule |
|---|---|
| `setup_bid_cost`, `setup_bid_cost_opp` | the echo of each side's card in the round-1 `BID REVEAL` line |
| `setup_bid_won` | this seat got the `setup_bid_choice` decision (true), or saw `[OPP] setup_bid_choice -> ...` (false). A tie is settled by a die roll; the winner is the seat that chose |
| `took`, `took_by` | what the winner took (`zone` or `initiative`) and who won (`me` / `opp`) |
| `corner`, `corner_value` | this seat's corner: its own `deployment_zone_choice` answer, or the corner diagonally opposite the enemy's `[OPP] deployment_zone_choice -> chooses corner N`. The value is that corner's `value +X` in the setup decisions' CORNER VALUE text (the record keeps the INFO of `setup_bid`, `setup_bid_choice` and `deployment_zone_choice` for this) |
| `r1_claims_me`, `r1_claims_opp` | relic claims in round 1 (claims, not points), from the ledger |
| `lead_after_r1` | the lead after round 1's End Phase |
| `bid_cap`, `bid_over_plan_cap` | the setup plan's `bid: max N` in force at the reveal (the last `setup_write`, or `amend` of `bid`, before the first trail reply that shows a `BID REVEAL`), and whether the bid cost more. None without a setup plan |
| `setup_bid_nudges`, `setup_bid_overrides` | the `rule_nudge` / `rule_override` rows of rule 0 (`n` 0, `kind` `bid`: the setup plan's `bid: max N`, checked at the setup bid). Scored here, never in play's `nudges` / `overrides`. None for a seat without two-plan rows |

Checked by hand on three records: 002 player1 (2 against 2, lost on the die, the enemy took the zone at corner 4, so
corner 1 at -3.6); 048 player1 (3 against 1, won, chose corner 1 at -1.3); 008 player1 (won 2 against 1 and took
initiative; corner 4 at +2.8). Packed records made before this rule keep no INFO, so `corner_value` is None for the
seat that did not choose.

## H. Play: the lead from round 2 and the plan's use (`play`)

- `lead_by_round`: the lead after each round, in order (A); `mean_lead_r2_on`: its mean over rounds 2 on, the
  measurement's main outcome. Round 1 is left out because the setup bid shapes it and it does not predict the end
  (r = 0.04 with the final margin, C §2). Read from any record.
- The plan's use, from the trail's `plan` rows (core writes `{"event": ..., "round": ..., "decision": ...}`; spec
  2.10). `plan_format` is `v2` when a plan was stored (a `setup_write` or `game_write` row); `none` for a plan seat
  whose rows (`start`, `first_act_stop`, `check_stop`, `skip`, `refused`, ...) show no plan ever stored: every
  measure below is then 0; `legacy` for an older trail (`write` of the parts plan / combos / threats, `shown`,
  `material`; read as version 0, `legacy_parts` lists the parts) and None without a plan row (a control seat). For
  `legacy` and None every measure below is None; the old measures do not change.
- The setup bid's rule (rule 0) is scored with the setup (G), not here.

| Measure | Rule |
|---|---|
| `plan_versions` | the highest version named (`v` of `setup_write` / `game_write` / `keep` / `check_shown`, `v_to` of `amend`) |
| `amends`, `checks_shown` | `amend` and `check_shown` rows |
| `keeps_explicit`, `keeps_implicit` | the `keep` rows that answer a round check, by `how`: the first `keep` after a `check_shown` row of the same round (an `amend`, a `rule_set` that parsed, a `rule_off` or a `game_write` there answers the check instead). A `keep` with no check open, or a second one, is not counted |
| `keeps_limit` | the `keep` rows with `how` `limit`: the change limit (a fourth change in the round) closed the check as a keep. A check answered, neither explicit nor implicit; core writes it only while a check is open, so it counts once per check in that check's round, after the round's changes too |
| `nudges`, `nudges_by_form` | `rule_nudge` rows of play's rules (rule 0 left out), by the rule's form |
| `overrides`, `overrides_by_form`, `override_rate` | `rule_override` rows; the form is its nudge's (same rule `n` at `nudge_decision`, else that rule's last nudge before it); the rate is overrides per nudge |
| `rule_again` | `rule_again` rows of play's rules (rule 0 left out): a later breach that round of a rule already nudged, sent with its one-line note. Never a nudge or an override, and not in `override_rate` |
| `overrides_then_lost` | overrides whose nudge named an own unit (`M<n>`) that was defeated before its next activation (`_died_before_next_activation` from the start of its activation in that round). `override_rows` has each |

## I. The opponent's totals from the other seat

A seat's own record can miss the other side's mastery: in game 005 player2 the winner's last two claims (+20) were
booked as `other` (recap C §7; S292 fixed the cause, the game-over decision's events). When both seats of a
two-agent game are mined together, each seat's `opp_relic_claims`, `opp_husk_reclaims`, `opp_from_defeats`,
`opp_carrier_lost` and `r1_claims_opp` (and the `_per_round` versions of the first three) are taken from the other
seat's own `me_*` figures (`cross_fill`, run by
`main`). The own record's values are kept under `opp_own_record`, and `opp_source` reads `other seat`. The two
records are paired by the game folder's name.

## The paired design (eval_pairs.py)

The agreed measurement compares a plan seat against a control seat in the same games.

- **Unit: the seed pair.** Each seed of a matchup is played twice on the same seats and Seekers: game A with the plan
  on player1, game B with the plan on player2. Every second seed puts the matchup's second Seeker on player1, so seat
  and Seeker are balanced (exactly, with an even seed count).
- **Seeds:** pairing i (in the order given) plays seeds `--seed` + 100 * i + k, k from 0; `--seed` defaults to 2001.
  `design` refuses any seed of the earlier 72 games (1-6, 101-106, ..., 1101-1106) and any seed in `--used-seeds FILE`
  (a manifest, mine_games `--json` output, or a list of numbers), and names them. A matchup takes its own seed count
  as `a:b=N` (else `--seeds`), so one call gives the whole run.
- **Plan seat:** `--game-plan-seat X --lessons-seat X --lessons-file F` (the setup plan, the game plan, the round
  check and the rules, and the lessons; one lessons file for the run). **Control seat:** no plan and no lessons. Both
  get the Seeker sheets and every fix.
- **Briefs:** one per seat, the planeval run's wording. The control seat's command list has no `plan` and no
  `lessons` (two control pilots tried `plan` in that run). The plan seat's brief adds `plan setup`, `plan game` and
  the round check's `"plan keep"` / `"plan amend <field>: <text>"` as the first step of an act.
- **Analysis:** per seed pair, each seat's value with the plan minus its own value as control (same seat, Seeker and
  seed), averaged over the two seats. A lead is zero-sum, so for `mean_lead_r2_on`, `final_margin` and
  `lead_after_r1` that difference is halved: the figure is **the plan seat's lead per game**, the mean of its leads in
  the pair's two games (a plan seat leading by +3 in both games gives +3, not +6). The test statistic does not change.
  The other measures stay plan seat minus control seat. Over the seed pairs: the mean, its standard error (SD / sqrt
  n) and a 95% interval (t with n - 1 df), overall and per matchup. Outcomes: `mean_lead_r2_on` (main),
  `final_margin`, `win`; then the quality measures (losses, claims, kill and claim shares, risky ends, overrides,
  echo), each count per round (`_per_round`: the two games of a pair differ in length, partly by who is winning); the
  setup measures (G) in a block of their own. The plan's own counts (keeps, nudges, overrides, the setup bid's rule)
  exist for the plan seat only and are not paired.
- **Unfinished games:** a game with no result (no `GAME OVER` line: a stall, a crash, a stopped game) leaves its whole
  seed pair out of every measure, the outcomes, the quality measures and the setup alike. `analyze` prints how many
  games and pairs were left out, and which; `stop` counts only complete pairs.
- **Game ids and replays:** each manifest row has an `id`, the Seekers on their seats, the seed and the plan seat
  (`griza_polinore_s2001_planp1`: the folder label without its index). The analysis matches every mined game to its
  id (by its folder label; else its folder's `replay_of` file; else its seed, seats and plan seat), never by a sorted
  Seeker pair. To replay a failed game, run its `command` again with a new `--workdir` folder and write the game's id
  into a file named `replay_of` in that folder before mining. The replay then takes the place of the original. Two
  folders of one id without exactly one `replay_of` among them stop the analysis with an error that names both.
- **Stopping (`stop`), the agreed rule:** a first look at 120 games (60 complete seed pairs) and the final look at
  330 games (165 pairs). Under 60 complete pairs there is no verdict; the line says how many more are needed. From 60
  pairs up to 164 it is the first look, on a 99% interval; from 165 the final look, on a 95% interval (the stricter
  first look keeps the two looks' combined false-positive rate near 5%). The line names the look, the interval and
  the verdict: "clear, the plan seat is better", "clear, the plan seat is worse", or at the first look "not clear:
  continue to 330" (at the final look "not clear at the final look: no difference shown"). Run `stop` once at 120
  games and once at 330; a look in between is not part of the rule.

To run and reproduce (the run agreed for step 3: eight matchups, 60 new seeds, 120 games, in one call):

    python scripts/agent_bridge/eval_pairs.py design auric:vorendal=8 vorendal:thundersteps=8 \
        thundersteps:griza=8 polinore:londriel=8 londriel:morrida=7 morrida:ingor=7 liena:jonru=7 jonru:nartak=7 \
        --token-dir T --workdir-base W --lessons-dir L --manifest run.json --brief-dir B --repo <repo>
    # seeds 2001-2008, 2101-2108, 2201-2208, 2301-2308, 2401-2407, 2501-2507, 2601-2607, 2701-2707;
    # each seed twice, the plan seat swapped; the lessons seat is the plan seat.
    # Start each game with its manifest `command`, in the listed order (the lessons file is shared),
    # and give each seat's pilot its brief (`briefs`). Keep run.json and the folders outside the repo.
    python scripts/agent_bridge/mine_games.py W/* --json mined.json
    python scripts/agent_bridge/eval_pairs.py analyze mined.json --manifest run.json
    python scripts/agent_bridge/eval_pairs.py stop mined.json --manifest run.json
    # the continuation to 330 games: a second design call with --index-base 120 --pairing-base 8 and
    # --used-seeds run.json (no seed of the first 120 games is used again)

The Seeker keys are the ones `cli.py serve --p1-seeker` accepts (auric, griza, ingor, jonru, liena, londriel,
morrida, nartak, polinore, sigrith, thundersteps, vorendal).

The manifest holds, per game: `index`, `id`, `label` (the game folder's name), `matchup`, `seed`, `game` (A / B),
`plan_seat`, `control_seat`, `seekers` (player1 / player2), `plan_seeker`, `port`, `token_files`, `workdir`, `args`,
`command` and `briefs`. Rerunning `design` with the same arguments gives the same manifest.

Tests: `test_mine_games` (`SetupScoring`, `PlanPlayV2`: a recorded game with the spec 2.10 rows added,
`LegacyPlanTrail`, `Review2Mine`: the setup bid's rule, a plan seat without a plan, the keeps that answer a check,
the counts per round, a replay's folder), `test_s292_mine` (the legacy records, the 005 opponent totals),
`test_eval_pairs` (the design's balance and seeds, the briefs, the paired analysis on a hand-made table with a known
answer, unfinished games, replays, the stop rule, the scale).

## Left out, and why

- **Hp at the killing activation for a unit whose damage was pending behind several windows**: handled for one window;
  a chain is not reconstructed.
- **"What killed it" when two effects land at once** (Dual Spell): the last event only; `hurt_in_killing_activation`
  keeps the rest. Which hit was "decisive" is not defined by the record.
- **Mastery cost of most misplays**: the record gives a figure only where a view priced the alternative (BEST SHOTS
  kill x worth); none for echo, overrides or claims not attempted.
- **Claims the agent could have reached with a different plan**: `could` is the view's own reach check for this round;
  anything beyond it (a two-round plan, a move effect) is not knowable from the record.

## What the records cannot tell

- **Intent.** Why the agent chose a line: the trail has the calls and the text it read, not its reasoning.
- **The enemy's hidden hand and deck order**, hence whether a loss was avoidable: the exposure figure leaves out the
  enemy's spells and unseen cards (and says so in the text the agent read).
- **Dice luck separated from choice.** A `died` after a 50% risk is half luck; only the rate over many occasions
  means anything, and ten games give tens of occasions.
- **Counterfactuals.** What the other arm would have done in the same position: same seeds diverge after a few
  decisions (in run 3 the SD of the paired differences exceeded the SD between games for every metric checked).
- **The enemy bot's reasoning.** Only its answers (`[OPP] ...`) are recorded.
- **Positions between views inside a multi-step act**: a plan's steps are answered without views in between; the end
  spot's figure comes from the move-plan line or a later view, and about one activation in five has none.
- **Events not printed by the engine.** Defeats have no event line (only the alarm for own units and the views); a
  mastery change not caused by a claim or a defeat would show only as `other`.
