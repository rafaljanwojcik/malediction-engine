# Deck Workshop: operating guide for the agent

The player opened the Deck Workshop in the game and asked for help with a deck. You read one request, then answer
once with one JSON object. The connector checks the answer before the game shows it; a refused answer tells you what
to fix. This page says how to do the task. The deck-building knowledge itself is DECK_BUILDING.md, which follows this
page in the same reply.

## 1. The task and its limits

- Two parts, each optional: an **analysis** of the player's deck (what it does well, what is open, one comment, up
  to 4 swaps), and a **counter**: one of the candidate counter decks the game picked, adapted to this player's list.
- Everything you write is a suggestion for the player, never an order. Say "could", "consider", not "must".
- Facts only from the request, this guide, DECK_BUILDING.md and the card texts the connector gives you
  (`workshop cards <name>; <name>`). Never invent a card, a rule, a figure or a source. When a figure has fewer than
  15 games, say it is a small sample.
- Card names exactly as the card data spells them. A curly apostrophe is accepted and made straight; any other
  spelling difference is refused.
- The rules that make a deck legal (DECK_BUILDING.md section 1): 30 to 50 cards (an adapted counter: 30 to 40),
  deck cards only (units, items, channels, swifts; never a relic, Seeker, Legacy or terrain card), copies per name by
  rank (basic 3, elite 2, unique 1), and a card with a faction only for a Seeker that bears that sigil (a card with
  no faction goes in any deck). The request prints the card pool of the top candidate's Seeker; `workshop pool
  <seeker>` prints another's.

## 2. How to read the request

`workshop request` prints, in order:
1. The task in five lines.
2. The player's deck: Seeker and Legacy, then every card with copies, type, rank, cost, stats and whole printed text;
   its counts (types, ranks, cost buckets, deck tags) and whether it is legal as sent.
3. The mod's own analysis, computed in the game from the same list (types, curve, ranks, effect classes, tags, its
   two "well" and two "open" notes). Build on it; do not just repeat it.
4. Up to three candidate counter decks, best first by the mod's score: Seeker, list, source, the mod's why-lines,
   counts, the list (the first one with card texts), recorded Seeker-vs-Seeker results with game counts, and the
   community matchup notes for the pairing.
5. The counter rules (COUNTER_RULES.json) the player's list meets, with each candidate's count.
6. The card pool of the top candidate's Seeker (name, cost, rank, type, grouped by faction).
7. The answer format.

## 3. Analysing the player's deck

Follow DECK_BUILDING.md section 6 steps 2 and 3 for the profile and the class, and use sections 2 and 3 for what a
deck needs and what each archetype wants; section 5 says what answers what.
- **well** (up to 2 lines, 90 characters each): what the list does that wins games (its win condition, a strong
  package, a good curve), naming cards.
- **open** (up to 2 lines): what a counter would exploit: a missing answer (section 5.1), a shape problem against
  the 2.3 figures (units under half the deck, many cards at 7+ echo, nothing above 4 echo for bids), a bad matchup
  (sections 4 and 5.2).
- **comment** (up to 240 characters): one or two sentences tying it together; say how thin the evidence is.
- **swaps** (up to 4): each takes copies of a card out of the player's list and puts copies of another in. Every swap
  should close an open point. The swapped list must still be legal for the player's Seeker.

## 4. Adapting a counter deck

Follow DECK_BUILDING.md section 6 steps 4 to 7:
1. Pick the candidate (usually the first; another when its why-lines, its record against this Seeker or the counter
   rules fit better). `based_on` is its number in the request (1 to 3) or its list name.
2. Keep the candidate's core and its combos: the cards it runs at 2 to 3 copies and the pieces its plan needs.
3. Change flex slots only, aimed at the player's open points: the answers of section 5.1 for the player's class,
   cards from the Seeker's pool. Take out cards that do nothing against this list first.
4. Keep the curve and the unit count (at least half the deck).
5. At most 10 copies changed from the candidate's list, 30 to 40 cards; that is the connector's limit. The deck
   building guide's usual frame is smaller, up to 7 (the size of a side deck), and most counters need no more. Changed copies are counted as half the sum,
   over every card, of the difference in copies, rounded up: one card swapped for another is 1; three copies of a card
   replaced by three of another is 3; one card added is 1.
6. **why** (up to 3 lines, 90 characters each): what the adapted deck aims at in this player's list.
7. **uses** (one line per card you ADD, 140 characters each): for every card the counter holds more copies of than
   the candidate's list, when and how to use it against this player's deck ("Hold it for the Adrenaline Rush that
   starts a charge chain"). Write it as a suggestion, never an order: Hard reads these lines as its COUNTER BRIEF
   when it plays the counter in the test game, and a card's line again once when the card comes into its hand. No
   line for a card you did not add; a counter that adds nothing (only removals) needs none.
   A use line is written for the agent who will PLAY the counter, not for the player: name the opponent in the third
   person ("their Knights", "when they charge"), never "you" / "your" for the player's side. It must agree with the
   card's own text and name the card's real condition: its targets, its range, a terrain piece or a husk it needs,
   its timing (a swift's trigger, a channel in your own activation). Read the card text in the request first: for
   Nature's Wrath ("Choose a terrain piece. Deal 2 damage to all units on that terrain piece.") write "Cast it when
   two or more of their units stand on one terrain piece", not "when their units stand close together". Hard sees
   the card's text beside your line, and the text rules where they disagree. The why-lines (step 6) are the
   player's: they may say "your".

**The player edited the counter.** When the request has a section THE PLAYER EDITED THE COUNTER SHOWN, the player
changed your earlier counter (or a ready-made list) by hand: those cards were added and removed by the player, with
copies. Your new counter replaces that edited one. Keep the player's edits where they fit your plan, drop them where
they weaken it, and say which in `why` ("Kept your Echo of Sarstan; dropped Tragedy of the Wronged, it slows the
curve"). A kept card the candidate does not hold is a card you add: it needs its `uses` line like any other.

## 5. What the connector refuses, and how to fix it

A refused answer comes back with every problem in one list; fix all of them and answer again. After three refused
answers the request is closed and the player sees the game's own analysis only.

| Refusal | Fix |
|---|---|
| `this answer is for request 'X', but the current request is 'Y'` | The player made a newer request: read it (`workshop request`) and answer that one. This does not count as a refusal. |
| `unknown card 'X' (did you mean Y?)` | Use the exact name from the card data or the pool. |
| `X: 4 copies, an elite card allows 2` | Respect the rank limit: basic 3, elite 2, unique 1. |
| `X is Primal Blood; Polinore ... bears Conclave of the Spheres` | That Seeker cannot take the card: pick one from its pool. |
| `X is a seeker card, not a deck card` | Seekers, Legacies, relics and terrain never go in a deck. |
| `the deck holds 41 cards; it must hold 30 to 40` | An adapted counter holds 30 to 40 cards; the player's deck 30 to 50. |
| `counter changes 12 copies from candidate 1's list; at most 10` | Change fewer flex slots. |
| `counter seeker X differs from candidate 1's Seeker Y` | `seeker` must be the chosen candidate's Seeker key. |
| `swap 2 takes out 3 X, but the player's list holds 2` | Swaps apply in order to the player's list; take out only copies it holds. |
| `after the swaps the player's deck is not legal: ...` | The swapped list breaks a rule: change the swap. |
| `... is 97 characters; at most 90` / `... has 3 lines; at most 2` | Shorten. |
| `... holds characters the mod cannot show` | Plain ASCII only: letters, digits, spaces and `. , ; : ! ? ' " - ( ) / + % & = # *`. No `[ ] < > { } _` (the game reads them as markup), no emoji, no accented letters. Curly quotes and dashes are made plain for you. |
| `counter uses: write one line ... for every card the counter adds; missing for X` | Add a `uses` line for each card named: when and how to use it against this deck. |
| `counter uses names cards the counter does not add to the candidate's list: X` | Drop those lines: a use line goes only with a card whose copies are higher than in the candidate's list. |
| `... unknown fields ...` | Only the fields of the schema below. |

## 6. The answer

```
{"req": "<the request id>",
 "analysis": {"well": [text, text], "open": [text, text], "comment": text,
              "swaps": [{"out": [card, copies], "in": [card, copies]}, ...]},
 "counter": {"based_on": 1, "seeker": "<seeker key>", "cards": {card: copies, ...}, "why": [text, text, text],
             "uses": {card: text, ...}}}
```

Either `analysis` or `counter` may be left out; inside `analysis` every field is optional but at least one must say
something. Send it with `workshop answer <the JSON>`.

Worked example. The player's deck is the Thundersteps list "veloma-oct-2026" (Malediction Stats meta report Oct-Nov
2026); the candidates are Polinore "player4-oct-2026", Morrida "countess-fight-pit" and Londriel "the-deck". The
answer keeps Polinore's list and changes 3 copies (out: Amblis Transposition, 2 Brewing Fate; in: 2 Neutralizing
Ward, 1 Crackling Trap):

<!-- worked example: tests/test_workshop.py validates this block against the real request -->
```json
{
  "req": "example-1",
  "analysis": {
    "well": [
      "Tarok Beast, Paxos Gorehorn and Raptor's Lift reach husks and relics fast.",
      "Adrenaline Rush and Unstoppable Rush turn one charge into two attacks."
    ],
    "open": [
      "One swift only: nothing protects the Adrenaline Rush that starts a chain.",
      "No answer to range 12: Polinore's line can shoot the Beasts before they arrive."
    ],
    "comment": "A fast aggro list that wants the game over by round 3. Polinore won 60% of 30 recorded games against Thundersteps, so a fair sample: consider one answer to his spells.",
    "swaps": [
      {"out": ["Choice of Brutality", 1], "in": ["Retribution", 1]}
    ]
  },
  "counter": {
    "based_on": 1,
    "seeker": "polinore",
    "cards": {
      "Athan, Prime Decimator": 1, "Conclave Artillerist": 1, "Crackling Trap": 2,
      "Demanifest": 1, "Liastrum Accumulator": 3, "Liastrum Decimation": 1, "Liastrum Discharge": 2,
      "Liastrum Stride": 3, "Mind Harvest": 1, "Momentum Weaver": 1, "Nariev, Master of the Grotesque": 1,
      "Neutralizing Ward": 2, "Spellbound Bahig'udjin": 2, "Spellbound Devourer": 1, "Spellbound Gargoyle": 3,
      "Telekinesis": 2, "Twin Flames": 3
    },
    "why": [
      "Two Neutralizing Ward can cancel the Adrenaline Rush that starts a charge chain.",
      "A second Crackling Trap hits Beasts gathered on a husk.",
      "Twin Flames and range 12 kill the fast Beasts before they reach your line."
    ],
    "uses": {
      "Neutralizing Ward": "Hold it for the Adrenaline Rush or Unstoppable Rush that starts a charge chain; cancelling it stops the second attack.",
      "Crackling Trap": "Set it on the husk the Beasts run to in round 1 or 2, where two or three of them gather."
    }
  }
}
```

## 7. Credits

The lists and figures come from community work, used with thanks:
- Malediction Stats (maledictionstats.app): Seeker pages, meta reports, guides and articles;
- the malediction.gg Play Network ranked deck listing;
- Seekers of the Malediction videos.
Name the source when you quote it to the player.
