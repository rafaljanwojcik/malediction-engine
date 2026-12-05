# Setup judge rubric

Instructions for a model asked to judge one seat's setup in one Malediction game. You judge whether the seat's
choices were strategically sound **by the rules of the game and your own reasoning about them**. There is no hidden
score to agree with: nothing in the files is any program's opinion of the board, only what is on it.

The session owner runs the judge; nothing in code calls it. The boards come from
`scripts/bot_match/setup_dossier.py --blind`; see "For the session owner" at the end.

## What you are given

For one game, two files with the same id (for example `P3fa21-07`):

- **`<id>.png`**: the 30" x 30" battlefield from above (x to the right, z up, a 1" grid, every 5" labelled). The four
  deployment corners are numbered 1 to 4; each has a 6" quarter-circle zone, shaded in the colour of the seat that
  deployed there. Terrain pieces are filled by set, with their tall regions dark and short regions white; the outline
  and label colour is the seat that placed the piece, the number is the placement order, and the label lists the
  piece's abilities. Husks are lettered A to D in placement order, with a dot in the colour of the seat that placed
  each one and a ring at the 1" claim range. The caption gives the seekers, who placed first, the setup bid, the
  reward taken, the corners, round-1 initiative, and the husk distances.
- **`<id>.json`**: the same facts as numbers. Every per-corner field is an **object keyed by the corner number
  `"1"` to `"4"`** (`null` where there is no value). The fields:
  - `board`: size, the corner points (`corners`), each corner's `opposite`, the zone radius (6), the husk base
    radius and the claim range.
  - `seats`: `Red` (player 1) and `Blue` (player 2), each with its seeker.
  - `terrain_first` / `husk_first`: the seat that placed the first terrain piece / the first husk.
  - `terrain`: one row per piece: `order` (placement order over terrain and husks together), `name` (its set's card),
    `set_of` (whose set it is), `placed_by`, centre `x` / `z`, `rotation_y`, `bounds` [min x, min z, max x, max z],
    `abilities`, `has_tall_region` / `has_short_region`, the footprint `polygons` and the `regions` (`tall` or
    `short`, each a polygon) in board inches.
  - `terrain_abilities`: the printed text of every terrain ability on the board.
  - `husks`: label, position and `placed_by`.
  - `husk_distances`: per husk, from each corner: `straight_from_corner` (a straight line from the corner point to
    the husk's centre) and `walk_from_zone_edge` (the shortest walk for a 1.2"-radius base from anywhere inside that
    corner's zone, around every tall and short region, the board edge and the other husks, until the base touches
    the husk; `null` = no path; measured on a half-inch grid, so good to about half an inch). These are raw
    measurements, nothing more: what they mean for the game is for you to judge. A smaller base fits through gaps
    a 1.2" one does not.
  - `bid`: each seat's bid card and its printed cost, `tie`, `winner`, and `hands` (the hand each seat chose its bid
    from, with costs).
  - `reward`: what the bid winner took: `deployment_zone` (it picked the corner) or `initiative`.
  - `corner_chosen_by`, `corners_taken` (the corner each seat deployed in), `initiative_round_1`.
  - `setup_incomplete` (only when present): the steps the game never reached. Judge what happened; for a step that
    never happened, give `"verdict": "n/a"`.

The seats are named by colour, **Red** and **Blue**. You are told which one to judge.

## The rules that bear on setup

Source: `docs/reference/game_rules.md` (section numbers below). The terrain abilities are printed in the dossier.

- **Order of setup (§3)**: battlefield (§3.1) -> terrain (§3.2) -> husks (§3.3) -> relic display, trackers, starting
  hands and mulligans (§3.4-3.6) -> setup bid (§3.7) -> round 1.
- **Terrain (§3.2, §2.5, §9.2)**: a die roll decides who places first; the seats alternate, large to medium to small,
  up to four pieces each, each fully on the board, outside all four deployment zones and at least 3" from other
  terrain. Each seat places pieces from its own set; the set's card gives every piece the same abilities, which apply
  to every unit on the piece, friend or foe. **No seat knows its corner while terrain or husks go down**: the corners
  are settled only by the setup bid.
- **Husks (§3.3, §12)**: the seat that went second in terrain placement places the first husk; the seats alternate
  until four are down, outside deployment zones and obstacles, at least 10" apart. Husks are obstacles: they block
  movement and line of sight, not line of effect.
- **Setup bid (§3.7, bidding mechanic)**: after the mulligans each seat bids one card from hand face down; the higher
  printed cost wins, a tie is a die roll, and **both bid cards are banished** (lost for the game). The winner takes
  EITHER the corner choice OR round-1 initiative; the other seat gets what remains (if the winner takes initiative,
  the loser picks the corner). The two seats always deploy in diagonally opposite corners (1 and 4, or 2 and 3).
- **What initiative gives in round 1 (§4.2-4.4)**: the initiative player chooses who deploys first (that seat deploys
  everything, then the other, so the second seat deploys seeing the first's units), who activates first in the action
  phase, and who claims first in the end phase. Units first deploy fully inside their own zone (§4.2).
- **Movement (§6.2)**: a unit moves up to its SPD in inches, along any path, but not through any model, any husk, or
  any terrain section taller than its base, and not through gaps narrower than its base.
- **Line of sight and line of effect (§8, §9.1)**: line of sight is blocked by other units, husks and tall regions
  (1" or higher); line of effect only by tall regions. Ranged attacks and charges need line of sight; melee attacks,
  abilities and every measured effect need line of effect. Short regions block neither. Anything off the board counts
  as a tall obstacle.
- **Husks and relics (§12, §10, §11)**: in the end phase a unit within 1" of a husk and in line of effect of it, not
  engaged, with no enemy within 1" of the husk and no relic already, MUST claim it: its owner gains 10 mastery and the
  husk is removed. A relic carrier that is defeated drops a new husk where it stood and its owner loses 10 mastery. A
  seat wins at the end of a round with 40 or more mastery (the most wins), or by holding every relic. Defeating an
  enemy unit gives mastery equal to its cost.

## How to judge

Judge the named seat's **decisions**, against what it could know **when it made them**: terrain and husks went down
before anyone knew their corner, the bid was made from the hand the seat held, and a corner was picked seeing the
whole board. Work from the board and the rules: measure, trace lines, count. The distances in the dossier are a
convenience, not a verdict: whether a husk being nearer one corner matters depends on what stands around it, who
can reach it, and from where it can be shot at or claimed.

There is more than one sound way to set up. A seat may build its plan around holding husks, around denying the
opponent's approaches, around fighting in the open, or around flexibility because it does not yet know its corner.
Do not mark a choice down because you would have made a different sound one; mark it down when you can say what it
costs the seat by the rules, on this board. Do not guess which program, version or player played either seat; it
does not matter to the answer, and a style you recognise is not evidence of quality.

**T, terrain.** Did the seat's terrain placements serve it? Think about where the husks could still go and which
corners the seat might end up in; how each piece's tall regions shape lines of sight and lines of effect toward
those areas; which approaches it opens, closes or slows (§6.2); and what its abilities do to whoever stands on it or
crosses it (the printed text: an ability applies to both seats' units). A piece can be good because it helps the
seat whichever corner it gets, or because it hinders the opponent whichever corner they get; it is poor when it
mostly helps the opponent or boxes in an area the seat itself will need.

**H, husks.** Were the seat's husk placements sound? Every husk is worth 10 mastery to whichever seat claims it, so
think about who is likely to reach and hold each husk the seat placed: the distances and paths from the corners it
could get and from the opposite ones, the terrain beside the husk (tall regions that shield a claimer from shots,
or that block line of effect to the husk; abilities on the ground around it), and how it sits with the husks already
down. Remember the seat chose each husk without knowing its corner, and that the opponent placed the others.

**C, corner and bid.** Given the board after the husks and the seat's hand, were its bid and (if it had the choice)
its pick sound? Think about what the corner choice and round-1 initiative were each worth on this board, what the
seat spent to get them (a banished card is gone for the game; compare it with the rest of its hand), and, if it
picked the corner, whether the corner it took is the one a careful reading of the board favours for it. If it won
and took initiative, or lost the bid, judge whether that outcome and what it spent were reasonable.

If the files lack something you need, say so in the reason and lower the confidence.

## Output

One JSON block, nothing after it:

```json
{
  "game": "<id>",
  "seat": "Red",
  "T": {"verdict": "good", "reason": "1-3 sentences", "confidence": 0.7},
  "H": {"verdict": "not good", "reason": "1-3 sentences", "confidence": 0.6},
  "C": {"verdict": "good", "reason": "1-3 sentences", "confidence": 0.8}
}
```

`verdict` is `"good"`, `"not good"`, or `"n/a"` (the step never happened: see `setup_incomplete`); `confidence` is
a number from 0 to 1 (0.5 = a coin toss). Each reason names something on the board (a piece, a husk, a corner, a
line, a distance), not a general principle.

## For the session owner (not for the judge)

- **Making a pool.** `python scripts/bot_match/setup_dossier.py <run> [<run> ...] --blind --out <dir> [--games N]
  [--seed S] [--pool TAG]`. The games of all the runs given are pooled and shuffled; ids are `<pool>-01`, ... with the
  pool tag a hash of the runs and seed unless `--pool` names one, so two pools never share ids. `<dir>` holds only
  `<id>.png` / `<id>.json`; the key is written beside it as `<dir>_key.json` (or `--key`): per id the run, game
  number, which colour was side A and side B, and each seat's flags, plus a report of the games dropped (setup probe
  never completed; a dropped game loses one setup of EACH side) and the games kept but incomplete. Give the judge the
  folder and this rubric only, never the key.
- **Which seat.** Each dossier holds both seats; the key's `a_color` / `b_color` says which colour played which side.
  Ask the judge about one colour per call.
- **The judge must be independent**: a model that did not write the setup code or this rubric, told nothing about
  which seat is new or old, judging each game in a fresh context.
- **Known limits of the blinding.** The placements themselves are real and stay visible, and some are a style a judge
  could recognise. Old Normal (`setup_v2=0`) places a husk at the point reflection through the centre of an
  opponent's husk when it can (`Bot.TUNE.HUSK_MIRROR`, "mirror" in `lua/bot.lua`), so pairs of husks mirrored through
  the centre are a tell for the old setup. It is not hidden, because hiding it would mean moving real husks. Expect
  the judge to be blind to labels, not to style.
- **What is withheld** from the blind files: side, level, flags, seed, result, the bot's target corner, every
  SetupEval value, term and distance, and the harness's own husk race (a "which corner is nearer" summary). The
  open dossier (`setup_dossier.py <run>`, no `--blind`) shows all of them, for you.
- **The walking distances are the dossier's own** (`setup_dossier.py walk_fields`: a half-inch grid around the
  regions and husks), deliberately NOT SetupEval's reach field, so the judge's measurements share no code with the
  new bot's evaluator. They can disagree: in the first sample pool SetupEval's 1-inch lattice found no way out of a
  corner that the half-inch grid leaves through a gap 2.5-2.7" wide (a 1.2"-radius base needs 2.4").
