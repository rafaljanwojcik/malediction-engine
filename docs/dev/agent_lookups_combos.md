# The `combos` lookup

A short sheet per Seeker on how to play it, which the playing agent calls up with the command `combos`. It is
never pushed into the view; one line at the start of a game says it exists. It is the third part of the design in
[seeker_guides_framework.md](seeker_guides_framework.md) ("The three parts"); the enemy's side is the `threats`
lookup's job.

- Code: `scripts/agent_bridge/combos.py`: `sheet(seeker)` returns the rendered text or None, `start_line(seeker)`
  the one start line or None. A Seeker is named as everywhere in the connector: its key (`griza`), its Seeker card
  or its Legacy card, any case (`core.seeker_key`).
- Data: `scripts/agent_bridge/COMBOS.json`, one entry per Seeker key, validated when it is first read; a bad entry
  raises an error instead of showing a broken sheet.
- Tests: `scripts/agent_bridge/tests/test_combos.py`.

## The shape

| Field | What |
|---|---|
| `wins` | How the deck wins: two or three sentences. |
| `plays` | Three or four entries, each with `name`, `how` (what to do, in order), `needs` (what must be true on the table or in hand) and `fails` (how it goes wrong or what stops it). |
| `watch` | Optional: one or two things about this deck's own weak points. |
| `sources` | Never shown. For every statement field, a list with one source per sentence, in order. |

No other field is accepted. The rendered sheet, header included, is at most **1,800 characters**; the module refuses
a longer entry and a test checks every entry. **Griza's sheet is 1,796 characters: 4 characters to spare.** Any
addition to it needs an equal cut.

### `sources`

Keys are field paths: `wins`, `plays.N.how`, `plays.N.needs`, `plays.N.fails` (N counts from 1) and `watch.N`. A
play's `name` is a title and has none. Each value lists one source per sentence of that field. The module refuses a
missing path, a path for a field that does not exist, an empty source, and a list whose length is not the field's
sentence count. A source names the file and the words that settle the sentence (card text, a FAQ answer, a rulebook
line, a decision), or says "engine only" with the code and the spec or probe, or says "advice" when the sentence is
advice and not a rule.

Sentences are counted at ".", "!" or "?" followed by a space or the end of the text. The full stops of "e.g.",
"i.e.", "vs." and "cf." do not end a sentence; a decimal such as 2.5 does not either.

## Writing rules

- **Strategies and kinds of card, not a fixed list.** Describe a play by what it does and what enables it ("a
  Spirit ally engaged with the target", "a spell that heals a wounded engaged ally"). The Seeker's own printed
  skills and Legacy may be named: they come with the Seeker in any deck. Every sentence must stay true for a deck of
  this Seeker that lacks any one example card. Owner, 2026-12-19: "it shouldn't hardcode specific spells, it should
  hardcode strategies and general types".
- **Card names, as the code enforces them:**
  - A card is written in brackets, `[Pact of Demise]`. The brackets are removed when the sheet is shown.
  - Each bracketed name must be a card in `data/card_database.json`, spelled exactly.
  - A card that is not the Seeker's own Seeker or Legacy card must come **directly after `e.g. `** (with that one
    space) **and inside an open parenthesis**, at any depth: `(e.g. [Pact of Demise], which ...)` and
    `(a swift works (e.g. [Somber Surrender]))` pass; `(e.g. a channel; you must hold [Somber Surrender])`,
    `e.g. [Healing Light]` without a parenthesis and `[Healing Light]` alone are refused.
  - Outside the brackets no card name may appear in any case or form (`pact of demise`, `Pact of Demise's`). Skill
    names that are not card names are removed before this check, so a skill such as Divine Retribution, Convoke
    Fallen or Salvage the Flesh may be named even though it holds a card name. A common word that is also a card
    name (Barter, Unmake) cannot be used in lower case either.
- **Nothing about a particular opponent.** Matchups belong to the `threats` lookup. The module refuses another
  Seeker's key, its Seeker card's name and each word of it of four letters or more ("the Countess"), and its Legacy
  card's full name.
- **Every rules statement has a source**, recorded in `sources`: the printed text in `data/card_database.json`
  (skill text: `data/skill_taxonomy.json`), `docs/decisions.md`, or the rulebook and FAQ summaries in
  `docs/reference/` (`game_rules.md`, `faq_july2026.md`). A statement with no source stays out, however often it was
  said.
- **Never claim more than the engine does.** The agent plays the engine. Where the engine is narrower than the
  text (a defeat path with no offer, a payment it refuses), the sheet says what the engine does, the source says
  "engine only" with the code, and the difference goes to the owner as a question.
- **Where the sheet follows the engine, a test pins the engine's code.** Owner, 2026-12-20: the sheet says what the
  engine does, and changes when the engine does. Griza's Last Wail sentence "Griza's own defeat counts" rests on
  `_last_wail_spirit` in `lua/effects/legacies.lua`, the subject test both Last Wail doors use: a defeated unit its
  seat owns whose card has the Spirit subtype (or that an item made a Spirit), with no Seeker left out, and Griza's
  card is a Spirit. `test_combos.GrizaRulings` reads that function and fails if its condition changes, so the sheet
  cannot drift from the engine unseen.
- **Plain wording**: short sentences, common words, no shorthand the playing agent would have to guess.

## Adding a Seeker's sheet

1. Read the sources: the Seeker's community notes (`docs/dev/seeker_notes/<key>_community.md`), its strategy entry
   in `scripts/agent_bridge/STRATEGY.json` if it has one, its section in `DECKS.md`, and the Seeker card, the
   Legacy card and the skill text of both.
2. Pick three or four plays that the Seeker's own skills or its deck's kinds of card make possible. If `wins` says
   what decides the games (relics, kills), one play should be about that. For each play write what to do, what it
   needs, and how it fails.
3. Check every rules statement against its source and write the source into `sources`. Leave out any statement you
   cannot source.
4. **Check what the engine does.** For each play, read the handler in `lua/` (the skill, spell or legacy, and the
   checks it makes: range, line of effect, timing, payment) and find the spec that covers it. Where the engine
   differs from the text, write what the engine does or leave the sentence out, and ask the owner. When a path is
   in doubt, run a spec in a copy of the tree (copy `lua/`, `spec/`, `.busted`, `mod_extracts/`, `docs/`, `data/`,
   `scripts/bot_match/`, `scripts/play_console/`, `scripts/*.py`, `scripts/agent_bridge/*.lua`; confirm a baseline
   spec is green, then run `busted <file>` from inside the copy, never with `--lpath`).
5. Check each example card: it must be in the card database, and every sentence must stay true without it.
6. Add the entry under the Seeker's key in `COMBOS.json` and run
   `python -m unittest scripts.agent_bridge.tests.test_combos`. The shape, sources, card, Seeker-name and size
   checks run there. Add tests that pin each rules figure in the sheet (inches, AP, costs) to the skill data, as
   the `GrizaNumbers` tests do, so a wrong value goes red.
