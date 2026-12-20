# Mining recorded games: the metrics

`scripts/agent_bridge/mine_games.py` reads recorded agent-bridge games (read-only) and reports, per game and per set,
much more than the outcome: the lead through the game, a mastery ledger that must reconcile with the final score, the
own losses and their circumstances, per-situation rows, mechanical misplays and resource use. Ten games per arm cannot
be read from one number; this is what each game gives beyond it.

    python scripts/agent_bridge/mine_games.py <game folder or packed record> [...] [--json out.json] [--by set]
        [--summary summary.md]
    python scripts/agent_bridge/mine_games.py <game folder> --pack fixture.json.xz      # a trimmed test fixture

Tests: `python -m unittest scripts.agent_bridge.tests.test_mine_games` (four records read by hand, packed under
`tests/fixtures/mine_*.json.xz`). Griza run 3's output: `scripts/cache/seeker_runs/griza/metrics/` (untracked).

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
