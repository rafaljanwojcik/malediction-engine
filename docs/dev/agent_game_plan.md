# The agent's game plan and its lessons

Two connector features for the Hard level (the agent playing a seat through the connector). Both are off by
default. With them off, every reply, the handbook, the summary and the MCP tool list are byte-for-byte what they
were. The owner's spec is in `docs/TODO.md` ("The agent's own game plan", "Lessons from earlier games").

- **The game plan.** The agent writes two plans with fields: the setup plan at its first decision and the game plan
  at its first deploy decision of R1. Both are optional. After that the plan is shown again only after a big change
  (below, "Showing the plan again"), and up to five rule lines are checked before each step it sends. Since S296
  (2026-12-25) nothing of the plan stops, delays or refuses a game action: a broken rule adds one reminder line.
- **Lessons.** After a game, the agent writes a few lines on what decided it. They are kept per matchup in a local
  file, and the agent can read them when it writes its next game plan.

Code: `scripts/agent_bridge/game_plan.py` (the plans and their checks, the plan book, the material's text, the
lessons file), `plan_rules.py` (the rule lines' grammar and checks), `card_facts.py` (the card facts a note states)
and `core.py` (the switches, the lines in the replies, the commands, the re-show, the rule reminders, the record;
docs/dev/agent_bridge.md "The game plan rework"); `session.py` (a re-pairing, a concede, the table's narration);
`two_seats.py` and `cli.py` (the per-seat switches of a two-agent game). Tests: `tests/test_game_plan.py`,
`tests/test_plan_rules.py`, `tests/test_plan_wiring.py`, `tests/test_planning_step.py`, `tests/test_card_facts.py`,
`tests/test_lessons.py`, `tests/test_lessons_decks.py`, `tests/test_seat_plan.py`, `spec/s280_enemy_starting_list_spec.lua`
and `spec/s293_rule_facts_spec.lua`.

## Two plans (2026-12-24)

The older three free-text parts (plan / combos / threats) are replaced by two plans with fields. The model is in
`game_plan.py`; core.py wires it. Evidence: the 72 recorded plan games of 2026-12-24 (`planeval`), reports A-D. An
older connector's three-part plan carried over by a re-pairing is kept as `legacy` (version 0) and shown by `plan`.

**The setup plan**, at the seat's first decision (the TTS `agent_plan` step, or the first headless decision,
`turn:placement:terrain_1`). The board, the husks and the hand are empty then (the mulligan comes after placement).
One command, one field a line:

```
plan setup
terrain: tall pieces between the centre husks and corner 4's exits
husks: one central, one 8" from each long edge; never all on one diagonal
bid: max 2
corner: win -> initiative; lose -> no preference
r1: two cheap fast units to the two nearest husks
```

- `corner:` (names `zone`, `corner`, `initiative` or `either`) and `r1:` are required; `terrain:`, `husks:` and `bid:`
  are optional. 600 characters in all, 160 a field.
- S313 (planeval4: 24 of 24 plan seats bid under a cap written before their hand existed): `bid:` is free text (what
  the corner or initiative is worth); no rule is made from it. The card is picked at the bid, from the hand then; it
  is banished and no echo is spent. At the setup bid one line says so, once a game (`BID_STEP_LINE`).
- A `terrain:` or `husks:` field naming "my corner" / "our side" is stored with one more reply line: `the corner is
  decided by the setup bid after husk placement: plan husks for either corner` (53 of 72 recorded plans did this).
- Reply: `plan setup: stored as v1 (246 of 600 characters)`.

**The game plan**, at the seat's first `deploy_order` / `deploy_select` decision of R1 (`GAME_DECISIONS`): terrain,
husks, corner and hand are known; own units have no M-codes yet.

```
plan game
win: claims on husk_2 and husk_4 plus the Sigrith kill, 40 by R6
targets: Sigrith Andravos, Citadel Crossbowman
carrier: Cabra Mauler
echo: keep 3 for Rebounding Throw
husks: take husk_2, husk_4; deny husk_1
rule: carriers no lone charge
rule: keep 3 echo
rule: Seeker out of reach of Armored Revenant
```

Reply: `plan game: stored as v2 (203 of 1,200 characters; 3 rules: 1 carriers no lone charge | 2 keep 3 echo | 3
Seeker out of reach of Armored Revenant)`. A refused write stores nothing and names the field:
`plan game: REFUSED, nothing stored: targets: names no enemy unit or card (an E-code, or a card of the enemy list:
plan material enemy)`.

In a text of several lines a field starts a line (a `terrain:` inside a sentence stays text); a line that starts
with a lower-case word and a colon that is no field is refused (`unknown field 'combos'`). A text of one line may hold
several fields one after the other.

### The fields and their anchors

| field | required anchor | cap |
|---|---|---|
| `win` (required) | a round R2-R13, and a husk id, a card or a number besides the round | 200 |
| `targets` | 1-3 enemy anchors: an E-code, or a card of the enemy list or its Seeker (any card when the list is hidden) | 160 |
| `carrier` | 1-2 own anchors: an M-code or a card of the own list, or `none` | 80 |
| `echo` | `keep <N>` and an own card or the word `counter` | 100 |
| `husks` | a husk id on the table (`husk_1` ...) | 160 |
| `rule` | 0-5 lines, each parsed by `plan_rules.parse` | 90 each |
| `note` | none | 160 |

The plan without its rules is capped at 1,200 characters. A unit code that names no unit on the table now is
refused. A mirror allows the same names on both sides.

Names are read as a pilot writes them (`PlanCtx.loose_names`, any case, while that deck list is known): a card's
whole name, each word also in the plural ("Citadel Crossbowmen", "their Knights of Astaris"); the part before a
name's comma ("Polinore"); a Seeker's short name, each capitalised word of 4 letters or more before its comma
("Sigrith", "Jonru"); a unit card by its first or last word of 5 letters or more after an article ("the Maulers").
Unit codes (`M3`, `E2`) count for `targets` and `carrier`. A husk is `husk_2`, `husk 2`, `Husk_2` or `husk2`. The
`echo` field takes a card of either list: echo kept to answer an enemy card is of this game too (its refusal:
`echo: names no card to keep it for (yours, or the enemy card it answers; or the word counter)`).

A rule line is parsed against the two lists. While one of them is not known (an imported deck), every name parses,
and a rule whose name matches no card is stored with a note in the reply:
`rule 1 stored, but cannot be checked: "E2 and E4" names no card` (`unchecked_said`, after `plan game: stored ...` or
`plan amended: ...`).

### The refusal test (two text checks, every field but `rule`)

1. **Anchorless sentences.** A sentence (split after `.;!?` and a space, and at line breaks) that names nothing of
   this game is generic. Anchors: a card name, a skill one of the two decks prints, a word of a Seeker's own name
   ("Sigrith"), a unit code, a husk id, a round, any number. A field may hold one generic sentence.
   - Measured on the 72 recorded PLAN parts: median 44% of sentences generic with these anchors (the skills and
     Seeker names make it lower than a cards-only count); **67 of 72 parts would be refused**. The five that pass
     (003, 008, 014, 022, 025) name a card, a skill or a number in all but one sentence.
2. **Copied text.** 35% or more of the field's word 3-grams found in HANDBOOK.md + the seat's DECKS.md section + its
   sheet (`ctx`) refuses it. A field of fewer than 5 3-grams is not judged. Measured on the 72 parts: median 1.1%,
   p90 2.8%, max 4.4%: it refuses pasting only. S344 (planeval12 007 p2, the owner's rule): a field whose every
   sentence names something of this game (the anchors of check 1) is refused only at 50% (`COPY_ANCHORED_SHARE`,
   `copy_limit`): the seat's own "husks: two near my side, the others far from the enemy so Nartak's melee must walk"
   reused one advice phrase of the community setup block (38%) and was dropped. A Seeker or card name without its
   apostrophe ("Nartak") and in the possessive ("Nar'Tak's") is an anchor too.

`ctx` (core builds it) is `{lists: {own, enemy, own_seeker, own_legacy, enemy_seeker, enemy_legacy}, husks, units:
{code: card}, handbook_text, guide_text, sheet_text}`; a key left out is not checked.

### The plan book (`PlanBook`, core's `self.plan`)

- `versions`: every write and change appends `{v, kind, round, decision, fields, rules}`; setup is v1, the game plan
  the next.
- `amend(field, text, ctx, rnd, dno)`: the field replaced whole and checked as a write (the game plan's field while
  it is written, else the setup plan's). `set_rule(n, text, ...)`, `rule_off(n, ...)` (the rules after it move up).
  At most 3 changes a round: the fourth says `plan amend: 3 changes this round already; the plan is kept as v4`
  (`plan rule <n>: 3 changes ...` for a rule). Nothing changes.
- `keep(...)`: no check waits for an answer since S296, so `plan keep` is accepted and changes nothing
  (`plan keep: nothing to answer (the plan stays as it is)`). It is counted only for a round check carried in an older
  connector's saved state.
- `apply(text, ctx, rnd, dno)` takes every form: `plan keep`, `plan amend <field>: <text>`, `plan rule <n>: <rule>`,
  `plan rule <n> off`, `plan setup ...`, `plan game ...`. `split_plan_steps(steps, seed=False)` splits an act's
  leading plan steps from the rest (with `seed=True`, in the plan mode, `role:` and `r1:` to `r4:` lines after `plan
  game` join that plan step).
- `rules()`: every rule in force, `{n, text, form, rule, kind}` (the game plan's; the setup plan makes none).
- `events` (drained by `drain_events()`): the trail rows `setup_write`, `game_write`, `refused`, `check_shown`,
  `keep`, `amend`, `rule_set`, `rule_off`, `rule_nudge`, `rule_override`, `rule_again`, each with `round` and
  `decision`, and in the plan mode `round_line` (below). Core adds its own rows: `start`, `skip`. (`first_act_stop`
  and `check_stop` were written before S296.)
- `summary()`: `{versions, setup_at, game_at, keeps{explicit, implicit; limit once one is counted}, amends,
  rules_set, nudges{by_form}, overrides{by_form}, refused, reads, material_reads}`.
- `to_dict()` / `from_dict()`, and `adopt(obj)` for what a re-paired connector carries in PLAN_STATE: a book as it
  is, its data, or an older connector's three-part `Plan` (kept as `legacy`, version 0, shown by `plan`).

### Showing the plan again (the re-show)

There is no per-round check any more (S296, S318). From R2, at the seat's first decision that is not a reaction inside
the enemy's activation, `PlanBook.reshow(snapshot, rnd, dno)` shows the plan again in one short block only when
something big changed since it was last shown (`reshow_changes`): the mastery lead down by 10 or more
(`RESHOW_LEAD_DROP`), the seat's Seeker or a relic carrier gone, or the deck clock's verdict turned. The two-round
timer is off (`RESHOW_ROUNDS = None`). The block (`reshow_block`) names what changed, the game plan's fields (unit
names with their current codes, `(gone)` for a unit no longer on the table), the rules, and that `plan amend` is
there if the plan no longer fits. Nothing waits for an answer.

- `snapshot(view)` = `{round, enemy: {code: card}, own: {code: card}, carriers: [codes], lead, echo_me, echo_opp,
  deck_short: {me, opp}}` (the deck clock's short rounds from the view's `clock`).
- A refused plan step at the start of an act (an amend with no anchor, a rule that does not parse, the fourth change
  of a round) is reported in the reply, and the act's game steps are still sent (`PLAN_STEP_REFUSED`).

### The help

The handbook's sections are short (`help_text`): the plan's (`PLAN_HELP_SHORT`, 284 characters) names the two
commands, that the plan never stops a step, the re-show after a big change, `plan amend` and `plan help`; the
lessons' (`LESSONS_HELP_SHORT`, 250 characters) names
`lessons`, `lessons write`, `lessons consolidate`, that relics come from the shared relic deck, and `lessons help`.
`lessons help` answers with the whole lessons text (`LESSONS_HELP`, 759 characters); an unknown `lessons` form's
usage points to it.
`plan_help_full()` has every form, the caps, the rule forms, and the setup bid's facts: "each seat bids a card from
its hand; the winner picks the corner or round-1 initiative and the other seat gets the other; every bid card is
banished (no echo is spent)."

`plan material` no longer holds the Seeker's sheet (it is in the seat's first decision reply; `combos sheet` shows it
again, for any seat); `plan material sheet` says so. Bare `combos` answers as before the rework: with the lookups
switch off, the game side's answer (the active unit's spells, skills, relic and legacy verbs); with the lookups on,
the sheet (the old answer when the Seeker has none).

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

### The tuned deck guides (S323; on by default since 2026-12-26)

`scripts/agent_bridge/DECKS_TUNED.md` holds the DECKS.md sections of
Griza, Jonru, Kar-Mamok (Liena), Londriel, Nar'Tak, Sigrith, Thundersteps and Vorendal, each followed by a
"Signature combos (suggestions: how to carry them out; ...)" block. A seat with the lookups on reads the released
section by default (the handbook's size limit); `--guide-seat` still decides for its seat. Since 2026-12-26 (docs/decisions.md) a seat
reads its Seeker's tuned section instead of the DECKS.md one wherever a deck guide is served: the `handbook` reply
(its own Seeker or the enemy's), the plan's copy check, and the MCP `malediction://decks` resource (DECKS.md with
those sections replaced). Every other Seeker reads DECKS.md.

| switch | env | CLI host | MCP server |
|---|---|---|---|
| tuned guides OFF (released DECKS.md) | `AGENT_BRIDGE_TUNED_GUIDES=0` | `serve --released-guides` | `mcp_server.py --released-guides` |

With it off the handbook is the released text byte for byte. In a two-agent game `serve --two-seats --guide-seat
{p1,p2,both,none}` sets it per seat: `p1` / `p2` that seat tuned and the other released, `both` both tuned, `none`
both released; without it both seats follow the host's switch. `eval_pairs.py` keeps its baselines on the released
guide: the `tuned` arm passes `--guide-seat <treated seat>` (the other seat released) and every other arm passes
`--released-guides`, so the older arms read what their earlier runs read.

### The community advice (2026-12-26; off by default)

General advice from the Malediction Stats and Seekers of the Malediction community material (permitted for use),
measured in stacked steps on top of what the agent reads today. `scripts/agent_bridge/HANDBOOK_COMMUNITY.md` holds a
credit line, a block of short suggestions (between `<!-- block -->` and `<!-- /block -->`, about 2,500 characters)
and `### SWAP` entries: a `SOURCE` (the community material that contradicts the passage), an `OLD` passage of
HANDBOOK.md (it must stand there exactly once) and its `NEW` text. A swap replaces only what the material directly
contradicts:

| HANDBOOK.md passage | contradicted by |
|---|---|
| "Play proactively and aggressively" (How to play) | Who's the Beatdown (Seekers of the Malediction): the side with the stronger late game is the control side |
| "Play every round. Low odds are not a reason to pass ..." | 8 Lessons From 100 Games, lesson 5; Tips for New Players, tip 5: charging is not always the answer |
| "Hold back only for ..." | 8 Lessons, lesson 5: position for next turn, block a husk, shift a support unit away |
| "## The deck race: plan it from round 1" and its "from round 1" | Why 30 Cards: a 30-card deck lasts to round 12 at two draws a round; most games end around round 5 |

The rest of the deck race and "The scoreless middle" stay as they are (nothing in the material contradicts them).
HANDBOOK.md itself is never edited; a swap whose passage is gone is skipped, and `test_community_mode` fails.

| mode | env | CLI host | MCP server |
|---|---|---|---|
| general: today's handbook for the seat (the tuned guide included, as the host's default gives it) with the swaps and the block (after HANDBOOK.md, before the deck guide) | `AGENT_BRIDGE_COMMUNITY=general` | `serve --community general` | `mcp_server.py --community general` |
| seeker: the same, with the Seeker's section from `DECKS_COMMUNITY.md` where it has one | `AGENT_BRIDGE_COMMUNITY=seeker` | `serve --community seeker` | `mcp_server.py --community seeker` |

The third mode, `plan` (below, "The plan mode"), is a seat's own only: `--community-seat X --community-mode plan` in a
two-agent game. The host switches take `general` or `seeker` only; `AGENT_BRIDGE_COMMUNITY=plan` is treated as off.

A `DECKS_COMMUNITY.md` section stacks on what the seat reads today: every line of the Seeker's `DECKS_TUNED.md`
section (else its `DECKS.md` section) stands in it verbatim, then a community block. A community note may sit beside a
base line (a card the material rates weak) but never replaces it; only a line whose claim the material directly
contradicts may be left out, and `test_community_mode` (TestStacking) lists each such line with its source (none
today). Its `## list advice` part is no Seeker's guide: it is shown only to a seat playing a community deck list
(below).

Unset or `0` is off: every handbook, the decks resource and the MCP handbook are byte for byte as without the mode.
In seeker mode a Seeker without a section (or without the file) reads its tuned or released section as today. The
mode adds no yielding rule: the tuned guide still yields to the lookups as before, and the community mode yields to
nothing. The plan's copy check reads the same handbook and section as the seat.

Two-agent games: `serve --two-seats --community-seat {p1,p2,both,none} [--community-mode {general,seeker,plan}]` (mode
default general; the seats not named off, whatever the host's env says), and `--deck-seat {p1,p2,both,none}
--deck-list NAME` (the seat named plays that community deck list of its Seeker from `community_decks.json` instead of
its box deck, checked before any game; its handbook then carries, after its Seeker's guide, the list and the list
advice whose cards the list holds). `eval_pairs.py design --arm community_general|community_seeker|community_deck --against released` (labels
`cgr` / `csr` / `csd`; no `--notes-file`, refused) measures today's player default plus the community advice against
today's player default. Both seats get `--game-plan-seat none --lessons-seat none --lookups-seat none --guide-seat
both` (the tuned guide on; no plan, no notes, no lookups) and the treated seat `--community-seat X --community-mode
general|seeker` (`community_deck`: seeker, and `--deck-seat X --deck-list` the Seeker's first list; a Seeker without a
list is refused before any game). With the lookups off for a seat, its handbook drops the passages that name
`threats` and `combos` (`core.LOOKUPS_OFF_DROPS`), on both seats. So the other seat's handbook is byte for byte
`core.handbook_text` for its Seeker with every switch unset and `lookups=False` (headless); `released` names the
release's seat here, whose deck guide is today's tuned one.

### The plan mode (step 12; a seat's own, off by default)

The community content moved into the plan, the lookups and the notes, the three places the agent already reads. It
holds only what the community guides teach that the agent would otherwise miss; every item is a suggestion and stacks
on our content (our sheets, threats and notes stay as they are). Nothing of it stops, delays or refuses a game
action. With the mode off, and on every seat without it, every reply is byte for byte as before.

The content, in `scripts/agent_bridge/`, each item with an advice id (`S..` general, `P-<seeker>-N` per Seeker,
`M..` matchups) and its sources; `community_content.py` checks the files (every card, skill and number against the
printed card text, every condition tag known, sources on every entry):
- `COMMUNITY_PLAN.json`: general items with a round range, and per Seeker a role, `r1` to `r4`, Seeker timing,
  relic carriers, and an optional `exclude` (general items left out for that Seeker: Polinore leaves out S10);
- `COMBOS_COMMUNITY.json`: plays (`name`, `how`, `needs`, `fails`, `cards`, `ids`) and watch lines;
- `MATCHUPS_COMMUNITY.json`: entries keyed on the own and enemy Seeker and on effect tags of the starting lists;
- `notes_community.json`: notes in our notes store's schema, with `community: true`.

What the seat reads:
- **The handbook**: the swaps of `HANDBOOK_COMMUNITY.md` and its short setup block only (between `<!-- block setup
  -->` and `<!-- /block setup -->`); the deck guide is the tuned section (not the community copy).
- **The seeded start block.** At the first R1 deploy decision, `COMMUNITY STARTING PLAN (suggestions; yours to
  change)` takes the place of `GAME_START_LINE`: the general items whose range starts in R1, the Seeker's role, `r1`
  to `r4`, Seeker timing and carriers. It is shown also when a game plan is already written (its head then says it
  stands beside that plan). The game plan takes optional `role:` and `r1:` to `r4:`; a field the agent leaves out is
  filled from the seed, and the reply says which; `r1` is kept from the setup plan when that has one. Adopting the
  seed's text, also with small edits, passes the copy check; text copied from the handbook, guide or sheets does not.
- **The round line.** `PLAN R2: ... (community suggestion; plan amend r2: ... to change it)`, at most once a round,
  only in a round with something new: the Seeker's `r2` or `r3` in its round, `r4` once at R4 (labelled `R4+`), and a
  general item once, in the first round of its range when that is R2 or later (an item whose range starts in R1 is in
  the start block only). A round with nothing new gets no line. It comes at the seat's first decision of the round
  that is not inside the enemy's activation; a re-show in that round carries it instead, never twice.
- **The community combos block.** `COMMUNITY PLAYS (...)` after our unchanged sheet (`combos`), a play only while the
  deck holds the cards it names.
- **The matchup trailer.** `COMMUNITY MATCHUP NOTES (...)` after our unchanged `threats deck` profile: the entries
  whose own and enemy Seeker, or effect tags of the two starting lists, match.
- **Community notes.** `notes_community.json` is read beside the frozen notes store and merged into the pick, with the
  same per-decision and per-round limits. Their condition tags are computed in `notes_view.py` from the view and the
  decision; "within 6 in" is rim to rim (the view's `base_r` per unit), line of effect is not checked. A note may name
  notes it `excludes` at the same decision.

What is recorded: kind `community` rows `start`, `combos` and `matchups` (the ids shown and the characters), the plan
row `round_line` (its ids), notes rows `timed` with `community: true`, and the trail-only `cond_log` row (kind
`community`) at each decision on BOTH seats of a game with a plan-mode seat: the community condition tags true then and
the community notes due, from data both seats hold alike (the view, the decision, the starting lists; never a lookup's
cache). It changes no reply. The seat's summary records `community_files` (the hashes of the four files). A plan-mode
seat whose content is missing counts a trigger failure `community`, and `serve` stops before any game when a content
file is missing or the community notes store is refused.

The arm: `eval_pairs.py design --arm community_plan --against released` (label `cpr`, `--notes-file` required). The
treated seat: `--game-plan-seat X --lessons-seat X --lookups-seat X --guide-seat both --community-seat X
--community-mode plan` and the frozen notes store; the other seat is the released seat of the other community arms.
The manifest records the four files' hashes per game, and `analyze` refuses a treated seat that played other content.
How the arm is judged: `community_content_test_plan.md`.

**Size and delivery.** The 29,000-character margin of `test_s292_handbook` exists only because the test pilots read
replies through Claude Code's Bash tool, which keeps an output over 30,000 characters in a file. It is a limit of
the test setup and does not shape the community content: with community off the existing tests are unchanged; with
a mode on `test_community_mode` only checks a 40,000 sanity bound. Headless (measured 2026-12-27), as the arms give it
(lookups off), the general handbook is 27,306 to 29,715 characters and the seeker one 28,319 to 32,253; with a
community list (`csd`) 30,473 to 34,280; the largest with every switch is 35,530. The test setup delivers
it another way: every brief `eval_pairs.py design --brief-dir` writes (both seats, every arm) ends with the seat's
full handbook (`eval_pairs.seat_handbook`: the game's `serve` arguments read as cli.serve reads them, the switches
as Core.set_seat_switches stores them, `core.seat_handbook_kw` of a two-seat Core, `core.handbook_text`) under
`===== YOUR HANDBOOK ... =====`, and tells the pilot it need not run `handbook` first. The manifest records each
seat's handbook (`handbooks`: chars, sha256). `analyze` adds a delivery section per game and seat: the brief found,
the handbook embedded, its hash against the manifest's and against what the server serves now, and from mine_games
(`connector.replies_over_30000`, `connector.largest_reply`, read from the replies in the seat's agent trail) how
many replies went over 30,000 characters and the longest. It does not report whether the pilot opened an over-limit
reply's file: a game with such a reply is checked by hand in the pilot's transcript before its result is read.

**Lessons in a two-agent game.** The seat with the lessons writes its note under the matchup's pair key (below,
"Both sides of a matchup"), with `side` its own Seeker and `opponent` `agent`. A mirror is stored as `griza~griza`,
with both decks' fingerprints recorded (each side's list is known). Give parallel games their own `--lessons-file`.

## The commands (as a pilot types them)

```
cli.py plan                                  the stored plans (setup, game, the rules in force)
cli.py plan help                             every form, the fields' anchors and caps, the rule forms
cli.py plan setup "<fields, one a line>"     the setup plan (corner:, r1:; terrain:, husks:, bid: optional)
cli.py plan game "<fields, one a line>"      the game plan (win:, targets:, carrier:, echo:, husks:, rule:, note:)
cli.py plan keep                             accepted; changes nothing (no check waits for an answer)
cli.py plan amend <field>: <text>            replace one field (at most 3 changes a round)
cli.py plan rule <n>: <rule>                 set rule n (at most 5)
cli.py plan rule <n> off                     drop rule n (the rules after it move up)
cli.py plan material [mine|enemy|threats|sheet|table]
cli.py plan skip                             the TTS planning step only: start the game without a setup plan
cli.py lessons                               notes for this matchup
cli.py lessons write <text>                  once the game is over, conceded or stopped
cli.py lessons consolidate "<text>"          once a game, when a write's reply asks (one note per line)
cli.py lessons-import --from <file> --my-seeker X --enemy-seeker Y [--lessons-file PATH]   offline
```

`plan amend ...` and `plan rule ...` (and the old `plan keep`) also go first in an act: `act "plan amend echo: keep
3 for Rebounding Throw" "pass the bid"`. They are applied in order, each with its reply line, and then the act's game
steps are sent; an act of plan steps alone sends nothing. `plan help` is not an act step. The old `plan write <part> <text>` is answered with the new forms.

The MCP tools `plan` and `lessons` take the same words in `args`. The command names stay `plan`; the text the
agent reads says "game plan", because the connector already calls an act's list of steps "a plan".

The connector writes no advice of its own: the plans' fields are checked for anchors and copies (above), never for
whether the plan is good.

## What the agent sees

- **The Seeker sheet** comes once in the seat's first decision reply of a game, for every agent seat
  (`YOUR SEEKER'S SHEET (once a game; ...)`); `combos sheet` shows it again.
- **In a TTS game the agent plans its setup before anyone plays** (below: "When the agent plans"). Its first decision
  is the table's planning step, `agent_plan`, which shows `game_plan.setup_step_line`.
- **The setup start line** (`SETUP_START_LINE`) comes at the seat's first decision of a headless game
  (`turn:placement:terrain_1`). Nothing waits for the plan: since S296 no act is stopped for want of one.
- **The game start line** (`GAME_START_LINE`, "optional: a game plan before you deploy ...") comes at the seat's
  first R1 `deploy_order` / `deploy_select` decision while no game plan is stored.
- **A Core made later in a game** (a connector restart after setup) shows `GAME_LATE_LINE` once while no game plan is
  stored, and never stops an act.
- **A Core made during R1 setup or deploy after the seat's first decision** (a connector started again, nothing
  carried) cannot know whether a plan was written: it shows the start lines as they fall due (`SETUP_START_LINE` in
  setup, `GAME_START_LINE` at the first deploy decision) but stops no act.
- **The re-show** (above, "Showing the plan again") from R2: the block `GAME PLAN CHECK (...)` after a big change
  only. Nothing waits for an answer.
- **In the plan mode** (below, "The plan mode"): the community starting plan at the first R1 deploy decision, and a
  short round line in a round that has something new.
- **The rule reminders.** Before a step is sent, its facts are checked against the rules in force
  (`plan_rules.check_all`). Since S296 the rules are advisory: the step is sent exactly as without the rule, and the
  first breach of a rule in a round adds one reminder line to the reply (an advisory `rule_nudge` trail row); a later
  breach that round says nothing. The reminders are keyed on the rule's own text, so a rule renumbered by `plan rule
  <n> off`, or a new rule written in its place, is a rule of its own. A game plan's `bid at most N` applies to the
  setup and initiative bids. With no rule written nothing changes.
  - A focus rule (form 7, `focus <enemy> [with <who>]`) is judged when the activation ends: at an `end` / `end all`,
    at the step that spends the unit's last AP, or at a step that attacks another enemy while the focus target is
    offered. It is never judged at the act's start, and an activation that attacked the target gets no reminder.
  - The echo rule (form 1, `keep <N> echo`) sees stages, casts and items. A paid skill (Fervor: the skill step
    carries no cost, its echo is chosen at a later amount prompt) is not seen by it.
- **The end-of-game line** `game_plan.LESSONS_END_LINE` comes in the game-over reply, with the lessons on. A game
  conceded or stopped before it is over ends its `concede` / `stop` reply with the same line.

The cost:
- the start lines: one line each, at two decisions of a game;
- the re-show: the plan's fields (the game plan holds at most 1,200 characters, plus five rules of at most 90) and
  the rule list, after a big change only;
- the consolidation's ask (lessons on, at most once a game, in the reply to a `lessons write` after the game): its
  head (about 750 characters) and at most 15 note lines of at most 700 characters each, so at most 11,500 characters
  (`game_plan.ASK_MAX_CHARS`; 15 notes of 600 characters measure 10,607).

## When the agent plans

Owner, 2026-12-23: the terrain placement prompt should not show up while the agent writes its plan; the game should
go into the agent's planning at once, with "Agent is preparing its game plan, please wait" above the narration for
the whole of it.

- **A TTS game.** With the game plan on, the connector's hello says `game_plan: true` and the mod opens the game with
  the planning step: after Start the Game, before the terrain-order roll, one decision of the agent's seat
  (`agent_plan`). The table waits. The agent reads `lessons` and `plan material` and stores its setup plan (`plan
  setup`); once it is stored the connector tells the table (`plan_done`, with `plan_stage` `setup`) and the game
  starts by itself, so the agent calls `wait` next. `plan skip` starts the game without a setup plan; an `act` on the
  step sends nothing; `plan game` is refused there while no setup plan is stored (`SETUP_STEP_GAME`: `plan game:
  REFUSED, nothing stored: the table's planning step waits for your setup plan (plan setup ...) or plan skip; the
  game plan comes at your first deploy decision`). The game plan, once stored, is told to the table as `plan_stage`
  `game` alone. The step's text, its ends and the popup are in `docs/dev/agent_bridge.md` ("The planning step").
- **A headless game** (the play console, `serve --two-seats`) has no table: no step, and the agent writes its setup
  plan at its first decision (the setup start line; nothing waits for it).
- The material read at the step is the same as at a first decision in setup: the hand is empty before the mulligan,
  so the own starting list is the `deck` answer alone, and it is the whole list (`plan_own_full`).

## Caps and refusals

- **The plans** hold at most 600 characters (setup, 160 a field) and 1,200 (game, without its rules; the field caps
  above). A write or amend over a cap is refused with the count, and nothing is stored.
- **A card in neither deck list** is refused by name (in a plan field, a lesson and a consolidation).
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
  field, with its round and decision number (the `DECISION #N` the seat reads). The plan's rows: `start` (the plan
  parts on), `setup_write`, `game_write`, `refused`, `check_shown` (a re-show, with the changes since it was last
  shown), `keep` (written only for a check carried from before S296), `amend`,
  `rule_set`, `rule_off`, `rule_nudge` (the rule, its form, the step, the unit), `rule_override` (with
  `nudge_decision`), `rule_again`, `skip`. A plan write also has a row with the call's own text and whether it was
  stored (no `event`). A `lessons write` row is written for every write, stored or refused (with `why`), including
  one refused because the game is not over. docs/dev/game_metrics.md (H) reads these rows.
- **`summary.game_plan`** (`PlanBook.summary`): `versions`, `setup_at` and `game_at` (round and decision), `keeps`
  (explicit, implicit), `amends`, `rules_set`, `nudges` and `overrides` by form, `refused`, `reads` (the agent's own
  `plan` calls), `material_reads`, plus core's `first_act_stopped` and `parts`.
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

It is plain JSON, indented: `{"about", "matchups": {"<a>~<b>": [entry]}, "archive": [entry]}` (files written before
2026-12-24 hold `<mine>_vs_<enemy>` keys: still read, never rewritten). Each entry has `date`, `my_seeker`,
`enemy_seeker`, `side` (the writer's Seeker), `opponent` (`agent`, `human` or null), `result`, `score`
(yours-theirs), `round`, `text`, `source` (`game`, `import` or `consolidated`), `checked` (card facts checked) and the
two decks' fingerprints `my_deck` and `enemy_deck` (below). A `result` is `win`,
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

## Both sides of a matchup (2026-12-24)

- **Key.** New notes go under `pair_key(a, b)` = the two Seeker keys sorted, joined by `~` (`auric~sigrith`). A read
  takes the pair key and both legacy keys (`auric_vs_sigrith`, `sigrith_vs_auric`); a legacy note's side is its
  `my_seeker`. The planeval file had 24 keys for 12 pairings: each reader saw half the notes (report D).
- **Display.** `LESSONS for auric vs sigrith (both sides of this matchup; 4 notes: 2 from your side (auric), 2 from
  the sigrith side; 0 with these two decks, then 4 with another or unrecorded deck; ...)`. Each line starts `[your
  side, ...]` or `[sigrith side, ...]`; notes of one date alternate between the sides, the reader's first. A note's
  decks are compared from its writer's side (the other side's `my_deck` is this seat's enemy deck). A note from a game
  against an agent shown in a live game gets `(vs an agent)` (`lessons_view(..., live=True)`).
- **Relics.** Each relic a note names is shown followed once by `(relic: only if claimed)`; the stored text is
  unchanged.
- **Card facts.** `check_lesson` refuses a note whose card facts `card_facts.check` finds wrong, naming the claim. At
  display, a stored note it refuses is left out with the footer `(+N not shown: a card fact in them is wrong)`;
  nothing stored is changed. Without `card_facts.py` nothing is checked.
- **The setup bid.** When a shown note names the setup bid (or a bid and the corner), the line
  `FACT: setup-bid winners won 35 of 72 recorded agent games.` follows the notes.
- **Provenance.** The consolidation's ask numbers its notes `[1]`..`[15]`, each with its side and result. Each line
  of `lessons consolidate` must end with its sources, `[1,3]`; a line without them, or with a number the ask did not
  show, is refused. The stored note gets `games` (a game note counts 1, a consolidated source its own `games`),
  `results` and `by_side` (`{win, loss, draw, unknown}`, each from its writer's side), `sides {seeker: games}`,
  `sources` (`date`, `side`, `result` of each) and `unrecorded` (older consolidated sources, whose games are not
  known). Shown as `[your side, 2026-12-24, consolidated: 4 games, 0-4, auric side]`; an older consolidated note shows
  `consolidated: results not recorded`. Every note the ask showed is replaced, whichever key held it; the archive
  row keeps that key.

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

## The planning step's cost

The mod offers a seat to the built-in bot after 90 seconds idle, the planning step included. The agent's setup
planning costs reading `lessons` and `plan material` (about 10,000 characters) and one `plan setup` write.
