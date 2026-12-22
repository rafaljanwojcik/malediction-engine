# Agent hints

The connector (`scripts/agent_bridge/`) can add short lines to a reply that point the agent at a fact of the
position. Each line states what the bridge saw, with its numbers; it never tells the agent what to do. A hint is kept
only if the model misses the thing without it and the thing decides games (the audit below), so the context does not
fill with lines the model does not need.

The code is in `core.py`: the registry `HINTS` (one row per hint), one function `Core._hint_<name>` per hint, and
the engine `Core._hint_lines` that decides which lines a reply shows.

## Two kinds

- **risk** (`NOTE: ...`, `LOW HEALTH: ...`): a loss that is possible now: a wounded carrier in reach of a damage spell,
  a defeat that would end the game, a husk that would fall where the enemy claims it.
- **play** (`NOTE (play): ...`): one of the deck's strong lines is available in the activation in front of the agent,
  with what it needs, costs and gives (kill chance, damage, mastery swing), from the view's own figures (BEST SHOTS,
  GAINS, CARRIERS, the unit rows).

## Two groups

- **General** hints run for every seat and every Seeker; each checks its own condition. The strategy switch does
  not touch them; `AGENT_BRIDGE_HINTS_OFF=general` turns them off.
- **Per-Seeker** hints run only for a Seeker whose entry in `decks.py` `STRATEGY` lists them (`plays` for its plays,
  `when` for its risks), and only with the strategy switch on.

The strategy switch (the per-Seeker layer: the round card, the `handbook <seeker>` notes and the per-Seeker hints)
is **off by default** (owner decision, 2026-12-19: a 40-game Griza comparison showed that the per-Seeker hints and
the guide / round card did not change the agent's play). Turn it on with `AGENT_BRIDGE_STRATEGY=1`,
`cli.py serve --strategy` or `mcp_server.py --strategy`. The old switch (`AGENT_BRIDGE_NO_STRATEGY`, `--no-strategy`)
is still accepted and changes nothing. `summary` says which layers ran (`layers`: `general_hints` and
`general_hints_off`, `seeker_layer` (the switch on and the Seeker has an entry) and `seeker_hints`, `hints_off`).
`audit_hints.py` and `capture_fixtures.py` turn the layer on for their own runs.

**The lookups' pointer** (`threats_lookup`, [agent_lookups.md](agent_lookups.md)) runs only with the lookups switch on
(`AGENT_BRIDGE_LOOKUPS=1`, `serve --lookups`). It names `threats <unit>` for a relic carrier or the Seeker at its
activation menu when a class the enemy can use THIS ROUND bites where it stands. It is a risk line under the same
limits as the others (the reply's two lines, the kind's 3 a round and 12 a game, its own 1 and 3), lowest priority, never
beside a LOW HEALTH line about the same unit, and judged at every prompt, so a waiting line is dropped away from that
menu and when `threats <unit>` is called. Its row is in the table below but sits in `core.LOOKUP_HINT_ROWS` beside
`HINTS` (the real-view tests pin every `HINTS` row to a capture made without the lookups); its function is
`Core._pointer_threats_lookup`; the general hints' limit of 5 counts it. `audit_hints.py --pointer` measures it: 12
lines over the 82 recorded Griza games (0.15 a game); 3 judged with a recorded `deck enemy` answer, 9 with the
stand-in (the printed list less the cards the record shows leaving: an upper bound), every one live this round by the
tool's own re-check.

Why each surviving hint sits in its group: `low_health`, `one_defeat_to_40`, `last_round_claims`, `lone_engager` are
about the score, a carrier, the Seeker or a defeat, which every deck faces. `husk_lands`, `self_damage_reach`,
`proxy_attack`, `heal_burst`, `pact_line` follow Griza's cards (Last Wail, Somber Surrender, Spirit Master, Essence
Burst, Pact of Demise); their functions are general shapes (a proxy-attack skill, an own effect that defeats an own
unit and an enemy, a heal that triggers on-heal damage) that another Seeker's entry can list.

## How a hint fires

- A hint function returns the facts it sees now, or None when it cannot judge at this decision (a phase or a prompt
  it does not read: the facts keep their last state).
- A fact **fires** when it becomes true: a fact never seen, or one that was false at the last judgement (a fact that
  went away and comes back is a new fact). It fires again when it gets worse (its number grows). It does not fire
  while it stays the same.
- Fired facts wait in a queue. Each reply shows at most **2**, highest priority first; **when both kinds wait, the
  top risk and the top play** (a risk never crowds out every play). Per kind, a round shows at most 3 risks and 2
  plays, a game 12 risks and 8 plays, and each hint has its own caps (the table). A fact that is no longer true leaves
  the queue; one not shown by the end of its round is dropped and fires again only when it becomes true again or worse.
- Priorities: a relic carrier or the Seeker dying, or the game ending at the next End Phase, rank top.
- A fact that loses the game at the next End Phase (`DECISIVE_HINTS`: `one_defeat_to_40`'s own-loss side, the
  deploy prompt's included) is exempt from the round caps (the kind's 3 and its own); the two lines a reply and the
  game caps still hold. (h3p_s1: it came true in R6 after three risks had been shown, and was never seen.)
- `one_defeat_to_40`'s standing fact gets worse when every unit's defeat reaches the win total where some did not, or
  when a cheaper unit's does (the enemy at 30 with Griza's +10: said once; at 38, when a +3 unit's defeat ends it too:
  said again). A fact for a unit being placed (`GAME_CAP_FREE`) spends no game cap; the summary counts it as
  `one_defeat_to_40 (deploy)`. (Fix round 5, review s4 F1 / F5.)
- When every own unit's defeat ends the game (`ENDS_THE_GAME`), the line is shown even when the game caps are spent
  (the hint's 4 and the kind's 12; the gain side and the earlier risk lines share the hint's 4). It is shown once each
  time that state is new or gets worse (a cheaper unit), never twice in one round, and never again while it stays the
  same; it still counts in the caps, so no other line gets more room. The two lines a reply still hold: behind two
  higher lines it waits for the next reply that round. Own units worth +3, +5 and +10, the enemy 28 to 39, one reply a
  round: lines at 30, 35 and 37 only. (Fix round 6, review s5 3c: the enemy at 37 and 38 showed nothing once the gain
  and risk lines had spent the 4.)
- A hint that raises an error shows nothing, is not run again that round and is counted (below).
- A re-paired connector in the same game keeps the hints' state, caps and counts, whatever the Seeker and the switch.

## Orientation

An **orientation** hint (`core.ORIENTATION_HINT_ROWS`, function `Core._orient_<name>`) is about the matchup, not the
decision in front of the agent: a short block shown at the first decision reply of round 1 where it can be judged and
once more at round 2's first, never later, and never first at a reaction prompt inside the enemy's activation (it waits
for the seat's next other decision). It is outside the engine above (not one of the reply's two lines, no kind's caps),
is GENERAL (on by default; off by its name or `general` through `AGENT_BRIDGE_HINTS_OFF`), and is counted in
`summary`'s `hints`. Its mark (`hint_round_counts[(name, round)]`) is set when it is judged, shown or not, so a
reconnect or a re-paired connector of the same game does not show it again; a new game does. A reader that raises is
counted in `trigger_failures` and not run again that round.

- `melee_vs_ranged`: the seat's deck has a ranged share under 0.2 and the enemy's 0.5 or more. The share is
  `core.ranged_share`: the unit copies of a deck's cards with a printed range above 0 (data/card_database.json
  `stats.range`; the Seeker card is not a unit card), as `docs/reference/deck_profiles.md` counts it (Griza, Auric
  0.00; Thundersteps 0.12; Polinore, Londriel 0.57; Kar-Mamok 0.60).
  - The seat's own deck (`Core._own_share_now`), in this order: (1) once 20 or more of its own cards are seen (its
    `deck` answer, if the seat read one, with its hand and its own non-Seeker units: `Core._note_own_deck`), the share
    of those cards, so an imported deck is judged by what it holds; (2) else, when every own card seen (the hand and
    own units of the view; a smaller `deck` answer checked apart, since a card drawn after it is in both) is in its
    Seeker's printed list without exceeding its copies, and at least 4 are seen, that printed list; (3) else nothing
    (no fire). A card not in the list, or more copies than it prints, rules the list out for the rest of the game, so
    an imported deck that passed round 1 is caught at round 2 once such a card shows. In the ten run-5 games the setup
    prompts before the hand is dealt (terrain, husks) show 0 own cards, so it is not judged there; the first reply
    with a hand is the mulligan (the seat's DECISION #7 in every game: 7 cards, all in Griza's list, the enemy's
    standard-list fact present), which passes (2): the hint shows there, in round 1 of all ten, with no `deck` read.
  - The enemy's: a `deck enemy` answer another reader already holds (`core.answer_deck`; a hidden list, `standard`
    false, is no list), else its Seeker's printed list when the view's standard-list fact says it plays a standard
    deck. An imported enemy deck never fires it.
  - It sends no query of its own. With the standard decks it fires for Griza, Auric and Thundersteps against Polinore,
    Londriel and Kar-Mamok. Not a per-Seeker hint, so the owner's limit of 5 general hints (`test_the_hard_limits`)
    counts the per-decision rows only.
  - The melee_vs_ranged orientation hint stays, in its own group outside the limit of five general hints (owner,
    2026-12-21).

## The registry

Generated from `core.HINTS` (`core.hints_table_md()`); `tests/test_strategy.py` fails when this table and the code
differ. Hard limits, also tested: per Seeker at most 3 plays and 3 risks; at most 5 general hints; the round card
under 500 characters.

| name | kind | group | tier | priority | per round / game | precondition | line | reads | why |
|---|---|---|---|---|---|---|---|---|---|
| proxy_attack | play | seeker | decision | 92 | 2 / 4 | BEST SHOTS / GAINS name an attack made through another own unit (a proxy-attack skill such as Spirit Master) for the active unit or one that has not activated; or me.spirit_master says one move of the master brings an engaged Spirit within reach. | NOTE (play): M2 can attack E6 through M1 with Spirit Master (now): 2 attacks with M2's profile, kill 99%, mean 4 dmg, worth 4; M1 makes the attack, so a retaliation answers M1, not M2 | me.best_shots / me.gains rows skill/through/n/kill/mean/worth/via; me.spirit_master rows master/spirit/rim/within/one_move; units exhausted/active/engaged/engaged_with | Spirit Master, the deck's main damage, went unused while a Spirit stood in melee. |
| pact_line | play | seeker | decision | 88 | 1 / 3 | A payable channel that defeats an own non-Seeker ally and an engaged enemy of its rank or lower (Pact of Demise), where the enemy carries a relic or the ally is a Spirit with Last Wail (an own carrier's -10 is counted in the net). | NOTE (play): Pact of Demise (2) on M3 and E4 (engaged): both defeated; you +3, the enemy +3; E4 carries a relic: the enemy -10, a husk at (x,z) where it stood; net +10 for you; M3 acts once first (Last Wail) | me.hand/echo/legacy, units engaged/traits/defeat/carrier/x/z (engaged_with when sent), race carriers, best shots, card text | Removal of a relic carrier swings about 20 mastery; the deck's Pact sat in hand. |
| heal_burst | play | seeker | decision | 86 | 1 / 3 | Essence Burst, a payable heal spell, and a wounded own unit engaged with an enemy whose health is at or below the spell's cost. | NOTE (play): Somber Surrender (3) heals M3 (hp 4/10), engaged with E2: Essence Burst then deals 3 to one of them, which defeats E2 (hp 3, +4) (before its reductions); 1 from M4 (10 -> 9) first | me.legacy/hand/echo, units hp/engaged/x/z (engaged_with when sent), card tags and text | The heal-as-damage finisher was not seen by pilots who called it the deck's most reliable kill. |
| low_health | risk | general | decision | 100 | 2 / 12 | A relic carrier or the Seeker of the seat is at half health or less while the enemy has damage that needs no attack roll still to come, reachable in a discard or on the table. | LOW HEALTH: carrier M2 at 4/10; the enemy can still deal damage without an attack roll (counts and names) | units hp/max_hp/carrier/seeker; `deck enemy` piles; card tags | Carriers and Seekers at low health died to spells that needed no roll. |
| one_defeat_to_40 | risk | general | early | 95 | 1 / 4 | One defeat of any unit of a side (its row's defeat worth), or of the unit a deploy prompt places (its option text), takes the other side's mastery to the win total; the losing side's fact is exempt from the round caps. | NOTE: the enemy 33/40: one defeat of your M4 (Card, +7) gives the enemy 40, 40 or more at the next End Phase if ahead then | me/opp mastery, win_at, units defeat/carrier, deploy_place option text | Games ended at the End Phase after one defeat nobody had counted. |
| last_round_claims | risk | general | decision | 85 | 1 / 2 | The deck clock's last round before the deciding Refresh, and the husk claims in reach (one per unit) change the result. | NOTE: last round by the deck clock (...): mastery you 20, enemy 25, as things stand you lose; husk claims in reach ... change that: ... | clock, race claims, husks could, mastery | Last-round claims were left on the table in games lost by less than 10. |
| husk_lands | risk | seeker | decision | 90 | 2 / 6 | A Last Wail prompt of an own carrier, an own carrier's menu with a move or charge while an enemy can attack it this round, or a Pact of Demise target prompt with an enemy carrier on the table. | NOTE: M2 carries a relic (why): if it falls, a husk at (x,z): who can claim it | decision type/unit/options, race carriers text | A carrier's husk fell where the enemy claimed it. |
| self_damage_reach | risk | seeker | decision | 80 | 2 / 4 | A prompt asks how much damage to deal to an own unit up to its health (Somber Surrender's amount), and the enemy has damage without an attack roll. | NOTE: M3 is at 8; amounts of 6 or more leave it at 2 or less, the smallest enemy damage without an attack roll counted (Card) | decision options/unit, units hp, `deck enemy` piles, card tags | Somber Surrender's damage left the own unit in reach of a small damage spell. |
| lone_engager | risk | general | decision | 60 | 2 / 4 | An own non-Seeker unit (its defeat feeds the enemy) is engaged and two or more enemy units can attack it. | NOTE: M4 (Card, hp 6) is engaged and 2 enemy units can attack it (E1, E3); its defeat gives the enemy +5 (20 -> 25); your units not yet activated besides it: M2 | units engaged/exposure/defeat/exhausted, opp mastery | Units fed into a fight one at a time against a group. |
| threats_lookup | risk | general | decision | 40 | 1 / 3 | The lookups switch on; the activation menu of an own relic carrier or the Seeker where, THIS ROUND, a class the enemy can use bites (threats.pointer_units: its echo covers the card, the unit's own defences and the card's own limits do not stop it; one card's damage without a roll reaches its health, a forced movement while it is in claim range of a husk, a removal); no `threats <unit>` for it this round, and no LOW HEALTH line about it in the same reply. Judged at every prompt: dropped away from that menu. | LOOKUP: `threats M2` lists what the enemy's cards could do to M2 (relic carrier) this round | decision type/unit/own_activation, units hp/carrier/seeker/skills/traits/exhausted/engaged_with, husks mine, opp echo, `deck enemy` piles (asked last), card text classes (threats.py) | Run 3: the losses came from what the view does not know (no-roll damage, forced movement, removal); a lookup helps only when it is used at the moment it applies. |
| melee_vs_ranged | orientation | general | start | 0 | 1 / 2 | The seat's own deck has a ranged share under 0.2 and the enemy's 0.5 or more (ranged_share: the unit copies of a deck list with a printed range above 0); the seat's own from its own cards once 20 are seen (its `deck` answer, hand, units), else its Seeker's printed list when every own card seen (4 or more) fits it, a foreign card or an exceeded count ruling the list out for the game; the enemy's from a `deck enemy` answer already read, else its printed standard list when the view's standard-list fact says it plays one; either unknown: never. Shown at the first decision of round 1 and of round 2 that is not a reaction prompt in the enemy's activation. | MELEE AGAINST RANGED (you have almost no range, most of theirs shoot; to weigh, not orders): five lines (MELEE_VS_RANGED) | the seat's `deck` answer, me.hand, own unit rows; opp.standard_list (kept), opp.legacy card, the enemy Seeker's row; a cached `deck enemy` answer (cards n); data/card_database.json stats.range, card_effect_tags.json decks | Run 5, a melee deck against a ranged one: the losses fell back and attacked late; the wins fought by R2-R3 with several attackers on one target. |

## The evidence that kept each hint

The audit (below) on twenty recorded Griza vs Polinore games: ten with no hints (`base2`, the `deck enemy` piles not
in the record, so the enemy's printed list stands in for them) and ten with the first three notes (`strat`). Polinore
is Griza's worst matchup: these records judge the risks; the plays are kept from the community notes and the card
design and are **not yet audited on a favourable matchup**.

| hint | fires per game (base / strat) | what followed | kept because |
|---|---|---|---|
| low_health | 2.4 / 2.6 | the unit lost within the round: 1 of 24 / 10 of 26 | a carrier or the Seeker; lost in 10 of 26 games with real piles |
| one_defeat_to_40 | 1.1 / 1.0 | the side reached 40 by the next round: 10 of 11 / 7 of 10 | the game ends at the next End Phase |
| last_round_claims | 0 / 0 | (never fired: no game reached its last round with a claim in reach) | the game's result; costs nothing until it fires |
| lone_engager | 3.4 / 3.5 | the unit lost within the round: 23 of 34 / 32 of 35 | a defeat the pilot walked into in two of three cases |
| husk_lands | 3.1 / 2.8 | the carrier lost within the round: 7 of 31 / 10 of 28 | a carrier's -10 and its husk |
| self_damage_reach | 0.9 / 0.7 | an amount chosen into the danger: 1 of 9 / 3 of 7 | the own unit left in reach of a no-roll spell |
| proxy_attack (play) | 0.5 / 0.4 | taken in the activation: 3 of 5 / 1 of 4 | the deck's main damage; missed in 5 of 9; not yet audited on a favourable matchup |
| pact_line (play) | 0.4 / 0.3 | taken: 2 of 4 / 0 of 3 | a carrier swing of about 20, or a Spirit's free action; missed in 5 of 7; not yet audited on a favourable matchup |
| heal_burst (play) | 0.2 / 0.2 | taken: 2 of 2 / 0 of 2 | the heal-as-damage finisher; not yet audited on a favourable matchup |

`melee_vs_ranged` (orientation, 2 a game when it applies): run 5, Hard's Griza vs the Normal bot's Polinore, ten games: 5 or
more melee attacks in rounds 2-3 in 3 of 3 wins and 0 of 7 losses; 5 of 7 losses pulled back more than 3" towards
their corner in those rounds against 0 of 3 wins; over runs 3-5 (80 games) 5+ early attacks won 10 of 21 against 11 of
59 otherwise (an association, not proof: falling back does not separate wins from losses outside run 5); units left at
a shown kill chance of 80% or more died that round 22 of 47 times. Measured in run 6 (ten games, seeds 1 to 10): the block reached every pilot twice a game, and the early play did not change (melee attacks in rounds 2 and 3: 3.5 a game against 3.3 in run 5; 3 wins of 10 in both). The association above did not repeat either: of the three games with five or more early attacks one was won, and the other two wins had 3 and 0. The hint has no measured effect; see `seeker_guides_framework.md`, run 6.
Rules in its text: a move then an attack, 1 AP each (game_rules.md 6.1-6.3); a charge's reach 2x SPD + melee reach
with line of sight at the declaration (6.4); tall terrain, units and husks block line of sight (8, 9.1; Pinpoint traces it through units); a ranged attack while engaged
is legal and every engaged enemy may retaliate first, a move away provokes the same, a shift does not (6.2, 6.3, 6.5,
6.6; lua/actions.lua); EXPOSURE's kill % is every enemy that can reach the unit together (lua/agent_view.lua
AB.exposure).

Dropped (do not re-add without new evidence):

| hint | fires per game | why it was cut |
|---|---|---|
| deck_clock | 1.6 / 1.5 | the DECK CLOCK line says it in every reply; not about a carrier, the Seeker, a kill or a swing |
| last_husk_claimed | 1.0 / 1.0 | the HUSKS line says it; no loss follows from it |
| long_range | 2.0 / 1.8 | a property of the enemy's units the unit rows show; no loss of its own |
| reuse_damage | 1.9 / 2.1 | ENEMY DISCARD says it every view; low_health carries the reachable cards when it matters |
| swift_unpayable | 1.1 / 1.0 | economy, not a carrier, the Seeker, a kill or a 10 swing |
| spirit_master_reach | - | replaced by proxy_attack, which reads the Lua side's own Spirit Master rows |

## The audit

    python scripts/agent_bridge/audit_hints.py <game folder> [<game folder> ...] [--json out.json]
    python scripts/agent_bridge/audit_hints.py --pointer <game folder> [...] [--json out.json]

It replays recorded games through the registry, each hint alone, and reports per hint how often it would fire per
game and what followed: for a play, whether the pilot took that line in the same activation (not taken = the model
needed the hint); for a risk, whether the loss it names followed within the round. It measures whether the model
needs a hint, not whether it obeys one. A headless game's folder holds what it needs (the console's `req/` and
`out/`: every decision and view); a TTS mod game keeps no such record unless the connector runs with
`AGENT_BRIDGE_RECORD_VIEWS=1` (it then writes `views.jsonl`, about 40 KB a view; the answers are not in it, so a
play's "taken" cannot be read there). The session record (`agent_trail.jsonl`) names on each reply the hints it
showed (`hints`).

`--pointer` replays each game once with the lookups on and every general hint competing for the reply, each decision
with the `deck enemy` answer recorded most recently before it (else the stand-in below, counted apart), and
re-checks every pointer line shown: was each class it names live this round (a way to play the card now: its echo
covers the cheapest way, and a card from hand needs a card in the enemy's public hand; no Spell Immunity against a
spell; the unconditional printed damage plus a raiser still to activate less the unit's own Resistance reaching its
health; no ready Persist). Without a recorded `deck enemy` answer it judges against a stand-in, the printed list less
every card the record's public lines show leaving before that decision; the lines judged so are reported apart, as an
upper bound.

## Add, tune, disable or remove a hint

- **Add**: one row in `HINTS` (name, group, tier, priority, caps, precondition, line, what it reads, why, kind), and
  one method `Core._hint_<name>(d, v)` returning `[(key, metric, text)]` (key: what makes two facts different;
  metric: a number that grows when the fact gets worse, or None), `[]` when it judged and nothing holds, or None when
  it cannot judge at this decision. Then capture a real view on which it fires (below), refresh the table above
  (`python -c "import core; print(core.hints_table_md())"` in `scripts/agent_bridge`), add tests, and run the audit.
- **Tune**: change the priority or the caps in its row, or its condition in its method.
- **Disable for a run**: `AGENT_BRIDGE_HINTS_OFF="name1,name2"` (or `general` / `seeker`),
  `cli.py serve --hints-off name1,name2`, or `mcp_server.py --hints-off name1,name2` (none of them in a help text).
- **Remove**: delete its row and its method (and its name from any `STRATEGY` list), and add it to "Dropped" above.

## Adding a Seeker

1. Write its entry in `decks.py` `STRATEGY[<key>]`, wins first:
   - `card`: the round card (at most 460 characters): how the deck wins (its strongest lines, in the order they
     decide games), then what beats it; its last sentence `Full notes: \`handbook <key>\`.`
   - `guide`: the full notes, opening with how its wins go, then the results, the losses and what beats it: a title
     line, then only `- ` sentences and headings ending in `:`; facts to weigh, never orders; no card or Seeker name
     of another deck. Check every card fact against `data/` and the rulings in `docs/decisions.md`.
   - `plays` (at most 3, the deck's lines that decide its wins, from the community notes and the card design), then
     `when` (at most 3 risks).
2. `python scripts/agent_bridge/decks.py` writes `STRATEGY.json` (DECKS.md does not change).
3. `tests/test_strategy.py` then checks the new entry by itself: the limits, the card's length, order and last
   sentence, the guide's lines, no order words and no other deck's names, the lists against the registry,
   `handbook <key>` and the "no entry" cases on a Seeker still without one.
4. A new per-Seeker hint: capture a real view where it fires for that Seeker (below), add its tests, and audit it on
   games of that Seeker in favourable and unfavourable matchups.

## The real-view fixtures

`tests/fixtures/strategy_real.json.xz` holds real decisions and views (headless games and recorded games), with the
game side's own `deck enemy` answer, and the lines every hint gives on each. To regenerate:

    python scripts/agent_bridge/capture_fixtures.py capture --seeker griza --bot polinore --seeds 7,11 --seat player1 --hold --out <dir>/p1.json
    python scripts/agent_bridge/capture_fixtures.py capture --seeker griza --bot polinore --seeds 7,11 --seat player2 --out <dir>/p2.json
    python scripts/agent_bridge/capture_fixtures.py record <recorded game folders> --out <dir>/rec.json
    python scripts/agent_bridge/capture_fixtures.py build <dir>/p1.json <dir>/p2.json <dir>/rec.json

`capture` plays games in the process (no port, no TTS) and keeps the first decision of each situation it looks for
(`--hold` keeps Pact of Demise and Somber Surrender in hand for the plays); `record` finds them in recorded games;
`build` writes the fixture and prints every line: read them before keeping the file. A situation no capture reached
stays out (the tests name the hints with no real firing view: last_round_claims).

## Reading the counts

`summary` (the CLI's `summary` command; the `stop` / `concede` replies carry the same record) has `hints` (per hint,
the lines shown this game), `hints_by_kind` (risk, play), `hints_total`, and `trigger_failures` (per hint, how many
times it raised; also in each row of `agent_trail.jsonl` once non-zero). A hint that shows 0 over a set of games
either has nothing to see or is broken: `trigger_failures` tells which.

## The view facts the plays read

- `me.best_shots` / `me.gains` rows (`skill`, `through`, `n`, `kill`, `kill_unabsorbed`, `absorbers`, `mean`,
  `worth`, `via`): `proxy_attack`'s attack in reach, with the figures BEST SHOTS itself shows (never recomputed).
  `kill` is every defence together; `kill_unabsorbed` every one but Protection; `kill_nofist` every one but
  Caldera's Fist. `doomed` (a text): the target is the enemy a Pact of Demise now resolving defeats anyway, so the
  row's expected gain is 0 and `proxy_attack` names no attack on it; `move_x` / `move_z`: the point the unit (a
  Spirit Master's master) moves to on a `via` "move" row, printed "(after a move to (x,z))".
- `me.spirit_master` rows (`master`, `spirit`, `rim`, `loe`, `within`, `one_move`; the engine's own within-6"-with-
  line-of-effect verdict): `proxy_attack`'s line for a Spirit one move of its master away.
- `engaged_with` on each unit row (the codes it is engaged with; absent when not engaged): `heal_burst` and
  `pact_line`; an older view without it falls back to the engaged enemies within 2" centre to centre and says
  "engaged by distance".
- The `defeat` words of each unit row (who its defeat feeds): a unit the seat only controls (Entrap the Mind) is
  never "your" ally or loss in any hint.
- A relic carrier's loss in those words is floored at 0 ("you -3 (10, never below 0)"): `pact_line` floors both
  carriers' losses at the owner's mastery in the engine's order (the ally's defeat first, then the enemy's, which
  so loses at most its mastery plus what the ally's defeat gave it).
- An own relic carrier's EXPOSURE text (`AB.husk_left`, no row field of its own) ends "and the husk it leaves: ..."
  when its kill chance this round is 10% or more and the seat's side cannot stop every enemy that can claim that husk
  at this End Phase (each claimer by its own unit); a claimer that could only walk there instead of attacking is
  named with the kill chance then, and its claim alone adds no swing. A Last Wail's move, charge and give-up options
  carry the same reading of their own point in their `text` ("its husk drops there: ...").
- Facts core.py adds to existing lines from `threats.unit_facts` (the enemy's public piles, `deck enemy`; whatever
  the lookups switch says): EXPOSURE's "; not in the kill %: <card> (N) could finish it with no roll" (with the save
  that would stop it: `unless M5 stays within 1"`) for the Seeker and carriers at half health or less (once per unit
  per round unless the fact changes; `Core._no_roll_tails`), and the "only denier" trait's "; forced movement can /
  may take it off: <source>" (`Core._forced_tail`). They are not hints: no cap or registry entry, no `summary` count;
  the LOW HEALTH hint stays as it is.

## Measured

Two headless Griza vs Polinore games with the final registry, played by a scripted driver (the first option that is
not a pass), not by an agent; it plays badly (games end by round 3 or 4), so these are a floor:

| game | rounds | risk lines | play lines | per hint | hint characters | round card characters |
|---|---|---|---|---|---|---|
| seed 5 | 3 (lost) | 4 | 0 | husk_lands 2, low_health 1, one_defeat_to_40 1 | 665 | 1924 |
| seed 11 | 4 (300 replies) | 4 | 1 | lone_engager 2, low_health 2, proxy_attack 1 | 947 | 2405 |

From the audit's per-game rates, a full game carries about 12 hint lines (risks about 11, plays about 1 against
this matchup). The two recorded games of the goldens (other Seekers, general group only): 74 of 726 replies changed
against the replies before any hint (lone_engager 57 lines, LOW HEALTH 12, plus the EVENTS round span and 4 CARRIERS
lines shown again for a moved husk spot).

## Notes

- Not a fault (fix round 5, review s4 D9; b3p_s5 decisions #30 and #67): a bare option number answered the
  `action_use_spelleater` prompt when the agent had been shown it (#30, its own reply), and was refused at #67 because
  the same plan's step 1 opened that prompt unseen; the numbers of an unseen menu are not known (option 1 was Somber
  Surrender at #30, Deadly Bargain at #67), and the stop names the label to use.
