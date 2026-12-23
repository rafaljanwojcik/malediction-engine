# The agent's game plan and its lessons

Two connector features for the Hard level (the agent playing a seat through the connector). Both are off by
default. With them off, every reply, the handbook, the summary and the MCP tool list are byte-for-byte what they
were. The owner's spec is in `docs/TODO.md` ("The agent's own game plan", "Lessons from earlier games").

- **The game plan.** Before it acts, the agent writes its own game plan in three parts. It can read it back and
  amend it during play.
- **Lessons.** After a game, the agent writes a few lines on what decided it. They are kept per matchup in a local
  file, and the agent can read them when it writes its next game plan.

Code: `scripts/agent_bridge/game_plan.py` (the parts, the caps, the refusals, the material's text, the lessons
file) and `core.py` (the switches, the lines in the replies, the commands, the record); `session.py` (a re-pairing,
a concede); `two_seats.py` and `cli.py` (the per-seat switches of a two-agent game). Tests: `tests/test_game_plan.py`,
`tests/test_lessons.py`, `tests/test_lessons_decks.py`, `tests/test_seat_plan.py` and
`spec/s280_enemy_starting_list_spec.lua`.

## The switches

| feature | env | CLI host | MCP server |
|---|---|---|---|
| game plan | `AGENT_BRIDGE_GAME_PLAN=1` | `serve --game-plan` | `mcp_server.py --game-plan` |
| lessons | `AGENT_BRIDGE_LESSONS=1`, `AGENT_BRIDGE_LESSONS_FILE` | `serve --lessons [--lessons-file PATH]` | `--lessons [--lessons-file PATH]` (the path is made absolute at start, as `serve` does) |

None of the switches is in a help text. While a switch is off:
- the host refuses its function (`cli.SWITCHED`): `cli.py plan` and `cli.py lessons` reach the server and print
  `refused: unknown function`. The `plan`, `lessons` and `lessons-import` subcommands are left out of `cli.py`'s
  usage line, but argparse still lists them in the error for an unknown subcommand (`cli.py bogus`);
- its MCP tool is not listed;
- its handbook section is not added;
- its summary key is absent.

The two switches are independent. Lessons are meant to be used with the game plan.

### Per-seat switches (two-agent games)

The switches above are host-wide. An evaluation needs one seat with the game plan and one without, so a two-agent
host takes them per seat:

```
cli.py serve --two-seats --game-plan-seat {p1,p2,both,none} [--lessons-seat {p1,p2,both,none}] [--lessons-file PATH]
```

- **Default: as before.** With neither option, `--game-plan` / `--lessons` turn the feature on for both seats, and
  nothing is recorded differently.
- `--game-plan-seat` turns the game plan on for the seats it names; `--game-plan` is not needed. Without it, the
  plan's seats are both with `--game-plan`, else none.
- `--lessons-seat` turns the lessons on for the seats it names. Without it, the lessons go to the plan's seats when
  `--lessons` is given, else to none. Lessons only go to a seat with the game plan: `--lessons-seat p2
  --game-plan-seat p1` stops the host with `--lessons-seat p2: player2 has no game plan (--game-plan-seat p1);
  lessons go only to a seat with the game plan`.
- `--me both` also counts as two seats (it is the same as `--two-seats`).
- Either option without `--two-seats` (or `--me both`) stops the host with `--game-plan-seat and --lessons-seat are for a two-agent
  game: add --two-seats`. Neither option is in a help text.

**The seat without the game plan reads exactly what a host without the switches gives:** no start block, `plan` and
`lessons` refused as `refused: unknown function 'plan'`, no handbook section, no `game_plan` or `lessons` key in its
summary. `tests/test_seat_plan.py` plays the same seed on two real hosts, one with `--game-plan-seat p1` and one
without, and compares player2's replies byte for byte. A two-agent host has no MCP tool list: it is reached through
`cli.py` only, one token per seat.

How it works: the per-seat options leave the host-wide variables (`AGENT_BRIDGE_GAME_PLAN`, `AGENT_BRIDGE_LESSONS`)
off, even when they were set outside. Each seat's Core is given its own switches before its first call
(`Core.set_seat_switches`, from `two_seats.apply_seat_switches`). The host refuses `plan` / `lessons` by the token's
seat (`cli.switched_on`), and the handbook reads the seat's switches (`core.seat_handbook_kw`).

**What is recorded.** Nothing a seat reads says which seat has what, not even its own summary reply. The record
does:
- the first row of each seat's trail (`agent_trail_<seat>.jsonl`), kind `seat_switches`, with `args`
  `{"seat_switches": {"player1": {"game_plan": true, "lessons": true}, "player2": {"game_plan": false, "lessons":
  false}}}`;
- each seat's summary file (`summary_<seat>.json`, written when the seat stops or concedes), with the same
  `seat_switches` field beside the summary the seat was sent;
- the host's start line in its console: `...; seat switches: player1 game plan + lessons, player2 none`.

A seat that has stopped or conceded keeps its own handbook section (the switches are also kept on its session, since
its Core is gone). `mine_games.py` reads a two-agent folder per seat and reports its switches (see
`seeker_guides_framework.md`, "How to run a plan-against-no-plan pairing").

**Lessons in a two-agent game.** The seat with the lessons writes its note under its own pairing key,
`<my seeker>_vs_<enemy seeker>`, as in a game against the bot. A mirror is stored as e.g. `griza_vs_griza`, with
both decks' fingerprints recorded (each side's list is known). If both seats of one game have the lessons and share
a file, both notes go under the same key; give parallel games their own `--lessons-file`.

## The commands (as a pilot types them)

```
cli.py plan                                  all three parts
cli.py plan <plan|combos|threats>            one part
cli.py plan write <plan|combos|threats> <text>   store a part (replaces it)
cli.py plan amend <part> <text>              add a line marked [R<round>]
cli.py plan material [mine|enemy|threats|sheet|table]
cli.py lessons                               notes for this matchup
cli.py lessons write <text>                  once the game is over, conceded or stopped
cli.py lessons consolidate "<text>"          once a game, when a write's reply asks (one note per line)
cli.py lessons-import --from <file> --my-seeker X --enemy-seeker Y [--lessons-file PATH]   offline
```

The MCP tools `plan` and `lessons` take the same words in `args`. The command names stay `plan`; the text the
agent reads says "game plan", because the connector already calls an act's list of steps "a plan".

The parts:
- `plan`: the whole game. How it means to win and by which round, terrain and husk placement, the bid and the
  corner, deployment order, the first rounds, which relics and objectives to go for.
- `combos`: its own combos and strong plays for this game.
- `threats`: the weaknesses to guard, both its own deck's and what the enemy can punish.

The connector writes no advice of its own. Beyond naming the parts, the help and the empty `plan` reply name the
fields of our own sheets (`game_plan.SHEET_SHAPES`: combos as How it wins / plays with Do, Needs, Fails / Watch;
threats as one line per effect class with its cards). Free text is accepted; nothing is checked.

## What the agent sees

- **In a TTS game the agent plans before anyone plays** (2026-12-23, below: "When the agent plans"). Its first
  decision is the table's planning step, `agent_plan`, which shows `game_plan.step_line` in place of the start block.
- **The start block** comes at the seat's first decision of the game, while round 1 is in setup (a headless game,
  or a TTS game whose connector started late). It is one line
  (`game_plan.START_LINE`), plus `START_LESSONS` when the lessons are on. The line asks for all three parts and
  names the command for each (`plan write plan <text>`, `plan write combos <text>`, `plan write threats <text>`): in
  the ten test games of 2026-12-22, 6 of 10 agents wrote only the `plan` part.
- **The first act** of the game, while no game plan is written, is stopped once with `game_plan.FIRST_ACT_STOP`.
  Nothing is sent. Sending the act again goes through. A forced step (`!`, or a dict step with `force: true`) also
  goes through, but the stop does not suggest it, since `!` also overrides the connector's other stops.
- **A Core made later in a game** (a connector restart after setup) shows no start block and never stops an act. If
  no game plan is written, it shows `game_plan.LATE_LINE` once.
- **The round block** shows the whole stored game plan once a round, at the round's first decision shown: the
  text `plan` prints (all three parts, the amend lines, a part not written yet named with its command), its head
  naming the amend command (`Plan.shown_text`). It is shown only while a game plan is written, first in the round
  after the one it was first written in, never in the start block's round and in no other reply. It replaced a
  reminder that only named the command (``your game plan: `plan` ``): in the ten test games that reminder led to one
  read in all ten games, and no agent ever amended. A showing is not a read: `summary.game_plan.shown` counts them
  apart from `reads` (the agent's own `plan` calls). Example:

  ```
  YOUR GAME PLAN (first written at decision #3, R1; 1 amend; amend: `plan amend <part> <text>`):
  PLAN: Win on relics by round 5; terrain on the left; bid low for the second corner.
  [R2] Their Seeker came out early: hold the centre.
  COMBOS: Somber Surrender twice on the same unit.
  THREATS: (not written: `plan write threats <text>`)
  ```
- **The end-of-game line** `game_plan.LESSONS_END_LINE` comes in the game-over reply, with the lessons on. A game
  conceded or stopped before it is over ends its `concede` / `stop` reply with the same line.

The cost:
- the start block: 232 added characters a game (the line and its line break);
- the round block: the game plan's own length plus about 100 characters (its head), once in each round after the
  one it was written in. At the caps (three parts of 2,000) that is at most about 6,100 characters a round. In the
  ten test games the plans were 300 to 1,700 characters in all, so about 400 to 1,800 a round;
- the two recorded games (`tests/fixtures/recorded_prompts.json.xz`) have 8 and 4 rounds: a game plan written at
  the start is shown 7 and 3 times;
- the consolidation's ask (lessons on, at most once a game, in the reply to a `lessons write` after the game): its
  head (about 750 characters) and at most 15 note lines of at most 700 characters each, so at most 11,500 characters
  (`game_plan.ASK_MAX_CHARS`; 15 notes of 600 characters measure 10,607).

This costs more than the old reminder (23 characters a round) on purpose: a plan nobody reads back cannot guide
play, and the test games had one read in ten games. `TestMeasured` pins the sum over a recorded game and the bound
at the caps.

## When the agent plans

Owner, 2026-12-23: the terrain placement prompt should not show up while the agent writes its plan; the game should
go into the agent's planning at once, with "Agent is preparing its game plan, please wait" above the narration for
the whole of it.

- **A TTS game.** With the game plan on, the connector's hello says `game_plan: true` and the mod opens the game with
  the planning step: after Start the Game, before the terrain-order roll, one decision of the agent's seat
  (`agent_plan`). The table waits. The agent reads `lessons`, `plan material` and writes the three parts; when the
  third is stored the connector tells the table (`plan_done`) and the game starts by itself, so the agent calls
  `wait` next. `plan skip` starts the game without a plan; an `act` on the step sends nothing. The step's text, its
  ends and the popup are in `docs/dev/agent_bridge.md` ("The planning step").
- **A headless game** (the play console, `serve --two-seats`) has no table: no step, and the agent plans at its first
  decision as before (the start block and the first act's one stop).
- The material read at the step is the same as at a first decision in setup: the hand is empty before the mulligan,
  so the own starting list is the `deck` answer alone, and it is the whole list (`plan_own_full`).

## Caps and refusals

- **A part** holds at most 2,000 characters, amends and their `[R<n>] ` marks included, so all three parts hold
  about 6,000. A write or amend over the cap is refused with the count, and nothing is stored.
- **A card in neither deck list** is refused by name.
  - Names are matched exactly against `data/card_database.json`: case and spelling as printed, a curly apostrophe
    reads as a straight one, whole words only.
  - Skill names are taken out first.
  - A single-word name that is also an ordinary word (`game_plan.COMMON_WORDS`, e.g. Salvage, Unmake) counts only
    right after a word (a letter, then a space). After the start of the text or a line, a digit, or any mark (`.`,
    `)`, `#1`, `>`, a dash, a quote, a comma) it is not counted.
  - An amend reads only its own words, never the lines already stored.
  - These may always be named: every Seeker and Legacy, relics and terrain.
  - When a list is not known (an imported enemy deck), nothing is refused.
  - The refusal says how to get past a false hit: "if you mean the words, write them in lower case".
- **A lesson** holds at most 600 characters. Its whitespace is made single spaces, so it is always one line. These
  are refused, with the reason:
  - a seed: `seed 3`, `seeds 1-10`, a game folder name such as `b4p_s5` (not "the seed: 2 rounds");
  - a unit code: M or E and 1 to 20 as a whole word (`M3`, `E12`), unless a name that starts no card follows it
    (`the M1 Garand`);
  - a card in neither list.

  Dice are not checked. `lessons write` is refused until the game is over, conceded or stopped. A second write in
  the same game replaces that game's entry; after a consolidation in the same game a write is refused.

## The material

`plan material` holds what a player has when they sit down. Before the seat's first decision it says the game has
not reached it yet, reads nothing and counts nothing.
- **The seat's own list.** It is the seat's `deck` answer plus its hand, read at its first decision while round 1
  is in setup, with either switch on. A connector started later in a game shows the Seeker's standard list instead,
  and says so.
- **The enemy's starting list, its Seeker and its Legacy.** Each card line has its copies, type, subtypes (Spirit,
  Spellbound...), rank, cost, a unit's stats and its printed text. A deck card's line is cut at 220 characters
  (`rules <card>` gives the whole text). The Seekers' and Legacies' lines are never cut.
- **The enemy's cards by effect.** These are threats.py's classes over the whole starting list. Each class names its
  cards with their printed copies (`x3`), without their text, which is in the list above. With the lookups on, the
  header adds that `threats deck` counts what is left.
- **The seat's Seeker sheet** (`combos.py`). With the lookups on, the material points to `combos` instead of
  printing the sheet twice. The sheet is not the handbook's Seeker notes (a different text), so it is printed.
- **The table now**, from the seat's view: round and phase, mastery to win, echo, deck and hand sizes, the
  initiative, the terrain placed and the husks placed.
- **A pointer to `lessons`**, with the lessons on.

Not in the material, because the game does not expose it at the first decision: the terrain pieces each side holds
(only the piece being placed is in that decision's prompt), and the relics.

Measured for Griza against Polinore at the first decision of a headless game: 10,102 characters in all. Each part
can be asked for alone.

## What the enemy list exposes (hidden information)

Owner's decision, 2026-12-21: players see each other's deck lists before the game.

**What it exposes:** the enemy's starting list. Per card name, sorted by name, it gives the printed copies (`n` of
the game side's `deck enemy` answer, `AgentView.enemy_deck_list`), plus its Seeker and Legacy.

**What it never exposes:** the order of its deck, which cards are in its hand, a face-down card, or what is left.
The material and the refusal check read `n` alone, never `left` or the piles.

The tests:
- `test_game_plan.TestHiddenInformation.test_the_material_reads_the_printed_counts_only`: an answer with every
  `left`, pile and the row order changed gives the same material and the same refusal set.
- `test_game_plan.TestHiddenInformation.test_the_enemy_hand_and_deck_order_change_nothing`: a headless game. The
  enemy's hand card is swapped with a deck card and its deck is reversed in the game's own state. `plan material`
  is the same before and after. It needs `lua` on PATH; without it the test is skipped and says so.
- `spec/s280_enemy_starting_list_spec.lua`: with the enemy's hand and deck raising on any read, the rows are one
  per name, sorted, and the same whatever order the list was recorded in, whatever the hand and deck sizes, and
  whatever was played since.

An imported enemy deck has no public list (ruling 24). The material then says the list is not known and shows
its Seeker and Legacy only.

## What is recorded

- **The trail.** Every call is in the trail as before (`agent_trail.jsonl`: kind = the command, `args` as sent,
  the reply). Besides that, each event writes its own row of kind `plan` or `lessons` whose `args` hold an `event`
  field: `write`, `amend`, `read`, `material`, `first_act_stop`, `shown`. Each event row has its round and decision
  number (the `DECISION #N` the seat reads), except `shown` (a round block shown), which has its round only and not
  the text; a write or amend also has the text and whether it was stored. A `lessons
  write` row is written for every write, stored or refused (with `why`), including one refused because the game is
  not over.
- **`summary.game_plan`**: written (yes or no, at which decision and round), characters per part, writes, amends,
  reads (the agent's own `plan` calls), round blocks shown (`shown`), material reads, refusals, and whether the
  first act was stopped.
- **`summary.lessons`**: reads, writes, refusals and consolidations.
- **The lessons rows** hold enough to rebuild what was shown: a `read` row has this game's two fingerprints
  (`my_deck`, `enemy_deck`), the shown notes' places in the matchup's stored list by group (`same`, `other`), how
  many were left out (`left`) and how many are stored (`in_file`). A `write` row has the two fingerprints and
  `asked` (with `ask_notes`, the number of notes the ask showed, and `ask_left`, the older ones it left for a later
  consolidation). A refused write after a consolidation has `why` `consolidated`. A `consolidate` row has the text, whether it was
  stored (or `why` not), the number of notes and the replaced notes (`date`, `text`).

A re-pairing in the same TTS game carries the game plan and the lessons' state at once
(`session.carry_numbering`): the new connector shows and keeps the game plan before its first decision too. If its
first decision comes from another game, it starts a new game plan. A new game starts a new game plan.

## The lessons file

The file is `scripts/cache/agent_lessons.json`, unless `--lessons-file` names another. `scripts/cache/` is
untracked: this data stays local. In the Claude Desktop bundle that default sits inside the extension's folder,
which an update of the extension may replace; the bundle keeps its game folders there too, and has no per-user
data folder. To keep lessons across updates there, name a file outside it with `--lessons-file`.

It is plain JSON, indented: `{"about", "matchups": {"<mine>_vs_<enemy>": [entry]}, "archive": [entry]}`. Each
entry has `date`, `my_seeker`, `enemy_seeker`, `result`, `score` (yours-theirs), `round`, `text`, `source` (`game`,
`import` or `consolidated`) and the two decks' fingerprints `my_deck` and `enemy_deck` (below). A `result` is `win`,
`loss`, `draw`, `conceded` or `stopped`. Files written before the fingerprints have no deck fields; they load and
show as they are, each note marked "(deck not recorded)". The `archive` (written by the first consolidation) holds
the notes a consolidation replaced, each with `archived` (the day) and `matchup`.

Several connectors may share the file. Every read and write holds a lock file next to it (`<file>.lock`, made with
`O_EXCL`; a lock older than 60 s is taken over). Each writer writes its own temp file and replaces the file, trying
again while another process holds it open. A write says "stored" only after the entry is read back from the file.
A file that cannot be read as lessons, or holds rows of another shape, is never overwritten; on read, rows of
another shape are skipped.

`lessons` prints this matchup's entries only, in the order of the next section. The whole reply is at most 2,500
characters. When every note fits, all are shown and no room is held for a footer. Otherwise it stops at the first
entry that does not fit (room for the footer held) and ends with `(+k lessons not shown: the cap is 2,500
characters)`: not "older", since the groups can put a newer note of another deck after older ones. Notes left out
are never deleted from the file.

`lessons-import` reads one lesson per paragraph from a text file (a byte-order mark is allowed). It makes the same
checks, against the two Seekers' standard lists. A text already stored for the matchup, or archived from it by a
consolidation, is skipped, so running it twice adds nothing and a merged note never comes back. It exits 1 when any lesson was refused. Imported notes record no decks (both fields `null`):
they are shown "(deck not recorded)".

## Decks and consolidation

**What is stored.** Each new note records a fingerprint of both decks of its game: `{"hash", "cards"}`, the first
10 hex digits of the SHA-256 of the list's lines `name<TAB>copies` sorted by name, and the number of cards. The
order of the deck changes nothing; the Seeker and Legacy cards are left out (a standard list holds them, the game
keeps them apart). Nothing else is new in an entry.
- `my_deck`: the seat's own starting list as the material reads it (its `deck` answer plus its hand at its first
  decision), only when it was read before any card left the deck and hand: in the setup stage (placement, the
  mulligans, the bid), or in deploy before the seat has deployed a unit. A list read later (a connector started
  after the seat deployed reads 29 of 30) is not the starting list, and a connector started after round 1 only
  guesses the Seeker's standard list: both are `null`. No card count is assumed (decks need not be 30 cards).
- `enemy_deck`: the enemy's public starting list (the printed copies of the `deck enemy` answer). It is `null`
  whenever the game side gives no public list: an imported deck (ruling 24) and a Seeker with no standard list. The
  fingerprint says no more than the list the agent already has.
- A list with a count that is not a whole number gives no fingerprint; a stored fingerprint whose `cards` is not a
  whole number reads as not recorded.
- The game is asked for the enemy list once a game (the answer is kept); a `lessons` read before the seat's first
  decision, or after a concede or stop when nothing was kept, does not ask the game at all.

**The two groups, in a fixed order.** `lessons` shows the notes of the same two Seekers only (another pair's notes
are never shown), newest first inside each group, within the same 2,500 characters:
1. the notes of the same two decks as this game's (both known, on both sides, and equal);
2. every other note of the matchup, each line marked:
   - `(another deck: weigh it against the cards in play)` when a side known in both differs;
   - `(deck not recorded)` when the note lacks a side;
   - `(this game's deck is not known: weigh it against the cards in play)` when the note has both and this game
     lacks one.

The head line says how many of each are shown, e.g. `LESSONS for griza vs polinore (2 with these two decks, then
3 with another or unrecorded deck; newest first in each; ...)`. There is no query and no search command: the
connector picks, in this order. The owner does not want the notes to grow into a search database; a fixed order
keeps every game's reading the same and the cap keeps it short.

**Consolidation.** The cap shows the first notes in this order and leaves the rest out, so a matchup's notes could
outgrow what is shown. A consolidation never mixes decks. The notes it may merge (`game_plan.in_ask`) are those
that, on each side, record no deck or this game's deck: this game's group 1, and notes with a deck not recorded
(where the other side, if recorded, is this game's). A note recorded with another deck is never asked about and
never replaced. When this game's own or enemy deck is not known there is no group 1, and only notes that record
nothing on that side can be merged.

When a stored `lessons write` leaves those notes, shown alone as `lessons` would show them, over the cap, its reply
adds, once a game, an ask (`game_plan.ask_text`). It shows the newest 15 of them (`ASK_SHOW_MAX`), each line at most
700 characters, and says how many older ones stay for a later game's consolidation:

```
LESSONS: this matchup's notes no longer fit in what `lessons` shows (2,500 characters; the last in this order are
left out). Rewrite them once, now: `lessons consolidate <text>`, at most 6 notes, one per line, each by effect and
situation; where notes disagree, keep both sides; never name a seed or a game. Each note up to 600 characters, all
of them together within what `lessons` shows. They replace the notes below, which are kept in the file's archive
(never shown); notes of another deck are not among them and stay. If you do not, nothing breaks: the last in this
order stay unshown. K older notes of these decks stay for a later consolidation. The N newest notes of <mine> vs
<enemy> with these decks or none recorded, newest first:
- [date, result, round] (mark) text
...
```

(the head is one line in the reply; wrapped here; the "K older notes" sentence only when K > 0).
`lessons consolidate <text>` takes one note per line (a leading `- `, `* `, `1.` or `1)` is dropped). It is
refused, and nothing changes, when:
- the game is not over (as `lessons write`), or the two Seekers are not known;
- no write's reply asked for it in this game;
- a consolidation was already stored in this game (once a game; a refused one does not count);
- there is no note, or more than 6;
- a note fails a written note's checks (`check_lesson`: 600 characters, a seed or game folder name, a unit code, a
  card in neither list), said with its number (`note 2: ...`); a note over 600 characters is also told that
  `lessons consolidate` takes one note per line (a whole consolidation typed on one line reads as one note);
- all of them would not fit in what `lessons` shows, each line counted with the longest mark;
- the notes the ask showed are no longer all in the file (another connector consolidated or replaced them).

Six notes: about 350 characters each fill the 2,500 a reply shows, which is room for the point, its situation and
the other side where notes disagree. Six notes that pass the check, while they are the matchup's only notes, are shown
whole in any later game whatever its decks: the check counts the longest mark, and no footer room is held when
everything fits.

Once stored, the notes the ask showed are replaced by the new ones (`source` `consolidated`, today's date, no
result, score or round): one stored copy per shown row, so of two identical notes of which one was shown, one
stays. Each side's deck is kept only when every replaced note recorded the same one, else `null`; with the notes
that can be merged, that is this game's deck or `null`. The new notes are stored so that `lessons` shows them in
the agent's order. The replaced notes are appended to `archive`, never shown and never deleted. Every other note
is kept as it is: another deck's, an older one the ask did not show, one another connector added after the ask. If
the agent does not consolidate, nothing breaks: the last notes in the order are simply not shown.

A `lessons write` after the consolidation, in the same game, is refused: this game's note is among the merged ones,
and a new write would bring it back as a second copy.

**Several connectors.** A consolidation holds the same lock as a write, writes its own temp file, replaces the file
and says "consolidated" only after the new notes and the archive are read back. It replaces only the notes its ask
showed, and only while all of them are still there; two connectors consolidating the same notes at once store one
consolidation, and the other is refused.

## Not checked yet in a live game

The mod offers a seat to the built-in bot after 90 seconds idle, the planning step included. The agent's planning
costs reading `plan material` (about 10,000 characters) and three writes, measured at 22 to 32 s in recorded games;
the planning step itself has not been driven in TTS yet.
