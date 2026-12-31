# To do

The list of work we have agreed to do, with the detail each item needs. An item is removed when it is built; an
item is added when the owner agrees to it. Deliberate choices that must not be "fixed", and known limits, are in
[decisions.md](decisions.md).

**Level names** (decisions.md, 2026-11-20):
- **Easy**: the scripted Lua bot, code key `easy`.
- **Normal**: the scripted Lua bot with code key `hard` (key `normal` is the old Normal, harness only).
- **Hard**: the chat agent playing through the connector (Claude today; in-game text says "the agent" where other providers may plug in later); not a Lua bot.

## Order of work (owner, 2026-12-25, changed 2026-12-26, 2026-12-27 and 2026-12-28)

1. **Hard opponent content built on community strategy material** (the Malediction Stats site and channel, and
   the Seekers of the Malediction videos; permission received 2026-12-26). Three things, measured by games against
   the released Hard opponent: their general advice, per-Seeker guides rewritten on their material, and their deck
   lists in place of the box deck. Their advice is applied with common sense: a suggestion the agent weighs
   against the board, never a schedule to keep.
   Follow-ups from the same material:
   - **A switch in the Seeker picking menu** that gives every Seeker the community-recommended deck instead of
     the box deck. The lists also feed the deck analysis feature (step 3).
   - **Tutorial Lessons from their general advice** (first-time player lessons, credited to them).
   - **Their general advice in the general directives of all bots.** For the scripted Easy and Normal bots, first
     list which advice would change their play; the owner decides.
2. **Three Hard opponents to choose from (owner, 2026-12-27).** When a game against Hard is started, the player
   picks which one to play against:
   - **Official**: the released Hard opponent on the box deck (the official Malediction logo).
   - **Official + experimental**: the same with the game plan, the lookups (combos and threats) and the notes
     (the Malediction logo with a gear; the name for this design is still to be chosen).
   - **Malediction Stats powered**: their decks and their guidance, delivered by whichever connector mechanism
     measured better (their site's logo).
   The game plan, lookups, notes and tuned guides are kept and released this way, as they are.
   Flow chosen (owner, 2026-12-27): pick the Seekers, then one "Decks" screen, then Start. The Decks screen is
   in every flow, not only against Hard: against a friend it serves both players at once (online too). The
   custom Deck Importer moves into it now, out of the step before "Start the Game". A "Decks" card on the main
   menu (browse decks without starting a game) is added when the deck analyser lands.
   After the decks are confirmed the menu card stays up with the loading progress bar, and ends in a big
   "Start the game" button; the board is not shown while the engine is still getting ready, and the small
   "Start the Game" prompt button goes (owner, 2026-12-27).
   Decks screen layout chosen (owner, 2026-12-27, from a mockup): a half for each side. Each half has the
   Seeker's portrait and name, three round icons with a small label under each (Official, Malediction Stats,
   Custom; against Hard the opponent's half shows the three styles instead), a wall of card pictures with a
   count on each, and a Ready button. A player clicks only in their own half; a greyed icon means no list for
   that Seeker; Custom opens the importer's code box inside the half. The deck analyser, when it lands, uses
   the same parts in a three-column layout: a deck each side and the analysis in the middle.
   Its flow (owner, 2026-12-27, from a mockup): main menu, "Deck Analyser" card, connector pairing, then the
   analyser screen. Left: your deck (icons, card wall, hover to enlarge a card). Middle: the analysis, suggested
   swaps, the agent's comment, and the actions (play a test game, apply changes, build another counter).
   Right: the counter deck. Outlines on the cards tie the walls to the analysis.
   Decided for the build (owner, 2026-12-27): the board, HUD and pile labels are loaded while the progress bar
   shows and are only revealed by Start; online, either player may press Start; a custom deck whose Seeker
   differs from the one picked switches the Seeker to the deck's; the Easy and Normal bots may play community
   lists too, if they play them without errors.
   When this is built, the owner is shown a few design options for the screen and chooses one. Ideas to start
   from (owner liked them, 2026-12-27):
   - The heading is "Hard opponent" or "Opponent style", not "Deck options": two of the three change how the
     agent thinks, not only its deck.
   - The experimental one is named "Strategist" ("Official + Strategist (experimental)"); "Game Plan" is the
     plainer alternative.
   - One line under each option says what changes: Official "box deck, plays from the board"; Strategist "box
     deck, writes a plan before the game and keeps notes"; Malediction Stats "community deck and strategy".
   - The screen says that the two extras are different, not measured stronger, so the list is not read as
     difficulty levels.
   - The choice shows only when Hard is picked, with Official preselected; Easy and Normal stay one click.
   - The Malediction Stats option names the deck the opponent plays, and shows their logo and name as a credit
     (their permission covers the logo).
   - Open: whether the player can take the community deck for their own Seeker on the same screen (the Seeker
     picking switch in step 1).
   - A first step towards the deck analysis feature (step 3), owner, 2026-12-27: the menu flow changes to pick
     the Seeker, then choose the deck and see a preview of it; the agent can already comment on the deck through
     the connector. For that the pairing code is shown before the Seeker picking screen.
     The deck screen is designed with the analyser in mind (room for its analysis, the counter deck and the
     test game), so adding it later does not mean rebuilding the screen.
3. **Deck analysis inside the mod (the Deck Workshop), before any release (owner, 2026-12-28)** (possibly a fourth main branch of the menu): analyse the player's deck, build a
   counter to it, play a game against the counter. Detail under "a deck analyser and builder" below.
   Built on 2026-12-29 (detail: `docs/decisions.md`, the Deck Workshop entry): the fourth deck option "Top
   ranked" (malediction.gg lists; since S407 the Male Lab pick in its place, `docs/decisions.md`), a deck builder in the Workshop (Seeker row, a row per rank with one "+" tile,
   the card pool, the legality check with the faction rule), an analysis from the deck's cards, the counter pick
   from the Malediction Stats and top-ranked lists, the agent's comment, suggested swaps and adapted counter over
   the connector, a test game against the counter on Normal or Hard, and the deck building guide the agent reads
   (`scripts/agent_bridge/DECK_BUILDING.md`). Checked live once on Normal.
   Still to do:
   - The owner's look at the Workshop screen and its wording.
   - A Hard test game against an agent-adapted counter: the agent is not told that deck's cards up front (it
     learns them as it draws). Send the list with the setup.
   - The faction table (`data/seeker_sigils.json`) rests on the shipped lists for seven Seekers' second faction,
     and the card data holds one faction per card and none for 22 cards: confirm against the printed cards.
   - Matchup figures per Seeker pair are read from Malediction Stats pages copied on 2026-12-26; some pairs have
     none.
   - Measure the options: results of the three arms are in `docs/dev/community_content_test_plan.md`.
   - The Deck Workshop is for solo play against the bot, not for online games.
   - Tune the Strategist on community decks (owner, 2026-12-29): it stays the choice for every Seeker; start
     with Nar'Tak, whose results are the weakest.

4. **Release.** A short video that documents every improvement since the last update; a report for the people
   behind Malediction Stats with an overview of everything explored with their material; then the Workshop update.
   The Workshop update waits until the deck analyser (item 3) is fully built (owner, 2026-12-27).
   - **Before the release: win rates for every option** (owner, 2026-12-31). Run AI vs AI test games for every
     deck option and every play style option of every Seeker, to get the release win rate of each. Then mark the
     option with the highest win rate with our icon and say so on the screens. Until then the screens only say
     "Recommended". The run's design and game count are agreed with the owner before it starts.
     Disk space is part of that design (owner, 2026-12-31): the PC's drive had 14 GB free on 2026-12-31, and the
     two earlier runs take 815 MB as whole working copies. A run's folder keeps the game data and the commit id
     it was played from, not a copy of the code; size the run against the free space before it starts.
     After the run lands: measure what it takes on disk. Then decide with the owner on a backup of all game
     data (this run and the earlier ones, about 3.7 GB, mostly per-step files and agent transcripts) in one
     compact database format on the owner's Google Drive, and removal of the local copies after the backup is
     checked.
     Design discussed with the owner, not yet decided (2026-12-31). The run decides the recommended deck and play
     style PER SEEKER; today's "Recommended" is a rule, not a per-Seeker measurement (the Malediction Stats list
     where one exists, on a pooled +9.0 margin over the box deck in 24 games; otherwise the top-ranked
     malediction.gg list). Options per Seeker: decks = official box, Malediction Stats where available, our
     top-ranked malediction.gg list; play styles = Base and Strategist (box deck with Base only: no notes for it).
     That is 48 combinations: 5 each for Thundersteps, Nar'Tak, Morrida, Polinore, Jonru, Griza (both lists), 3
     each for the other six. Proposed: paired games (same opponents, seeds, both seats for every combination of a
     Seeker) against one fixed yardstick opponent (Base on the box deck); 4 / 8 / 16 games per combination = 192 /
     384 / 768 games, about 9 MB a game. **Every Malediction Stats list is in (owner, 2026-12-31: "We want to
     find best deck with highest win rate per seeker")**: Thundersteps and Polinore have three lists and Griza
     two, so five more lists with both play styles make 58 combinations = 232 / 464 / 928 games. Open: the size;
     when to run. Follows from it: the Decks screen needs a slot for the
     malediction.gg list on the six Seekers where the Malediction Stats list holds the Recommended slot today.
     **One run in two stages (owner, 2026-12-31): this run and item 5 are merged.** Stage A is the above: every
     combination against the fixed yardstick, which picks the best combination per Seeker and is all the release
     waits for. Stage B is item 5: the 12 winners of stage A play each other, 66 pairings (264 games at 4 a
     pairing, 528 at 8), from the same setup, with one disk measurement and one backup decision at the end.
     Stage B's size is agreed with the owner with the rest of the design.
5. **Every Seeker against every Seeker.** Stage B of the run under item 4 (owner, 2026-12-31): each Seeker plays
   its best deck and play style from stage A, with the Hard opponent on both seats, for detailed statistics on
   which Seeker does better in the agent's hands. Publish a report and send it to the people behind the
   Malediction statistics website. The report can follow the format their site already uses, with our mod's look.
6. **Trailer 2.0.** A new, much more dynamic trailer of the engine in the new interface: every visual helper, skill
   and spell casts, how the bots work, how the Hard opponent (or the "ultra hard" level) plays, and deck analysis.
   Other tools or models may be used to make it look better and more engaging.
7. The rest of this list.

## Connector (the Hard opponent)

- **Per-seeker instructions for the Hard opponent (owner's idea, 2026-12-13).** A dedicated guide per
  seeker in the connector, so the agent understands how to play each one in detail (its deck's plan, key cards and
  combos, what to protect, how its legacy changes the turn), given to it for the seeker it plays.

**Per-seeker guides and hints for the Hard opponent (owner, 2026-12-18).** Griza is the pilot seeker; the other
eleven follow by the same method (community results, then games against the Normal bot's strongest seeker, measured
against a baseline on the same seeds). Hints are documented in `docs/dev/agent_hints.md`.
The method is written down in `docs/dev/seeker_guides_framework.md`; follow it and add to it for each seeker.
**Final step (owner, 2026-12-19):** when all per-seeker guides have landed, show the result as a minimal data
visualization: before and after, each seeker's best and worst matchups, with the focus on how much the worst
matchups improved.
**Next for the guides.** Griza's run 3 (hints), run 4 (the `threats` and `combos` lookups, 25 games per arm
against Polinore), run 5 (the faults from those games fixed and the defeat figures added, ten games) and run 6 (run
5's faults fixed and the melee-against-ranged orientation hint, ten games) all showed no practical difference in
results: 3 wins of 10 on seeds 1 to 10 each time, with seeds 9 and 10 won and seeds 1, 2, 3, 5 and 7 lost in every
arm. The tables and what the pilots' reports name are in the framework page. The lookups stay off unless switched
on. **Tuning matchup (owner, 2026-12-22):** Hard's Griza against the Normal bot's Polinore. Three other
matchups were recorded and have no room (Londriel against In'Gor 9 of 10, Auric against Vorendal 9, Auric against
Polinore 8). Next: a fresh ten-game baseline on the build with the pilots' faults fixed (defaults only, nothing of
what is being tested), then the agent's own game plan as the arm to test. If Griza against Polinore does not
improve, record Griza against Auric with Hard on both seats. Nothing of this goes to the Workshop before one Seeker
has improved against its baseline.

**The agent's own game plan (owner's idea, 2026-12-21).** Before the game starts the Hard opponent writes its own
plan, which it can look up and amend during play, the way a player plans when they sit down and see the matchup:
the plan for the whole game (how it means to win and by which round, terrain and husk placement, the bid and the
corner, deployment order, what to do in the first rounds, which relics and objectives to go for), its deck's combos
and strong plays, and the weaknesses to guard (its own deck's, and what the enemy can punish). It holds two parts: the plan itself, and the agent's
own versions of the combos and weaknesses sheets for this game (where that makes sense), kept in the same shape as
our written `combos` and `threats` lookups so they are looked up the same way. It is written before terrain
placement, because setup is part of the plan. It is built from the cards actually in play, not only from the two
Seekers, because a combo or a weakness plays out differently with the deck and the enemy at hand. The connector
gives it the material at the start (its deck with card texts, our written sheet for the Seeker as a seed when there
is one, the enemy's likely threats by effect), keeps the plan short (a cap), refuses lines it can prove wrong (a
card not in the deck), and returns it on request instead of pushing it into every reply. The agent is given the
enemy's full deck list before the game (owner, 2026-12-21: assume players see each other's lists; he will confirm
it); the hand and the deck order stay hidden, and the plan is amended as cards are played, discarded and banished. Measured against the
baseline of the tuning matchup on the same seeds. Outcomes only, never
adherence to the plan.

**Lessons from earlier games (owner, 2026-12-22).** After a game the Hard opponent writes a few lines on what
decided it, in general terms (by effect, not by seed or game). They are kept per matchup in a local notes file and
offered as a lookup (`lessons`) when it writes its plan for the next game of that matchup, the way a player gets
better at a matchup. Tested as its own arm after the plan-only arm: learned from the baseline games on seeds 1 to
10, played on seeds 11 to 20 against a fresh baseline on those seeds, so the test is not fitted to its own games.

**Later, as an extension of the lessons: proper search over them, an "ultra hard" level (owner's idea, 2026-12-25).**
Once the stored games are many, keep every recorded decision with what it led to in a simple in-memory base and let
the agent search it while it plays: vector search, keyword search, or both combined the way retrieval systems
usually do it. The agent looks up past situations like the one in front of it to judge the likely outcome. Offered
as an extra level for players who want it, and only if local games show it beats the level below. It comes after
the plan and notes are shown to beat the baseline.

**Later: a deck analyser and builder in the connector (owner's idea, 2026-12-21).** Given the player's deck, it
builds the best counter deck to it, stress tests the player's deck against that counter, and proposes improvements
to the player's deck. All of it rests on the statistics gathered in the per-seeker tuning rounds (the stored games,
metrics and pilot reports), so it comes after those rounds.

**Explore: the Hard opponent from ChatGPT, not only Claude.** Owner's request, 2026-12-12, for after the round of
player-report fixes. To find out first: which ways the ChatGPT apps accept a tool server (the connector is a local
MCP server packaged for the Claude app), whether a local one is accepted or only one reached over the network, and
what the install would look like for a player. Nothing built.

**A route with no Python at all.** The installer still needs Python and a copy of the repository. The owner
leaned to an extension file with no `.exe`; options in `docs/dev/agent_distribution_options.md`. Source: owner,
2026-12-03 (the one-command installer he asked for is built).

**Two design calls for the owner to confirm or overrule** (made while he was away, 2026-12-01): the
`!!! YOUR 42 IS NOT SAFE` line when one own carrier's defeat would drop the seat below the win total; the plan stop
for a planned shot an own unit would block.

**Deferred by the owner:** agent tuning (the later-tuning list, first item: Unstoppable Rush's grant offering no
charge) and the Opus against Fable comparison. Ask before running either.

**Agent interface faults from the pilot's game (2026-12-14).** The exposure guard missed a `move to reach` that
expanded into Dash plus a move (carrier at 94% kill, sent without `!`); `move to reach` gives up after one blocked
destination; a plan stops when the enemy activates between its steps; `summary` reports 0 refusals beside NOT
CARRIED OUT replies; a `?` for an arrow in a standing-order line; a stale piece label at terrain_2; duplicate
cleave options; husk options marked "not evaluated" inside the listed 14.

**The standard deck list the agent reads** is the seat's deck as it stood at the start, so a box deck altered by
hand before the start is shown as altered.

## Bots and the Hard opponent

- **Bots' side charges.** A game of the Normal bot against itself (code key `hard` on both seats) showed one
  deployment decision of 9.1 s (`deploy_place`), with no side-landing search in it; cause unknown. The budget of 6
  searches can drop a side landing a follower would have had on a crowded board.
- **Setup play tuning.** The corner pick still sometimes takes a corner with one husk at its edge over one with two
  husks 4-8" out (judged boards P00359-01, -07, -08); Boosting pieces are not part of the terrain value; a board
  the bot reads as near-even gets its cheapest bid (also at a 10" edge).
- The agent's options at seed 7's decision 5 on the new default setup board offered a move with the S186 keys off
  but not on (`spec/s177_agent_options_spec.lua` now plays that game on the old setup's board). Not investigated.


**The agent boxes in its own units.** Owner, 2026-12-01: in game 4 Thundersteps (base radius 1.18) hardly moved in
round 1, blocked by its own husk, a terrain piece and its own units deployed in front. To build, as facts in the
agent's text: (1) at deployment, each offered point says how far the unit gets in its first activation by a real
path for its base, towards each husk and the nearest enemy, and flags points it can barely leave; (2) after a
placement, a warning when an already placed unit is now blocked; (3) `move toward` by path (above); (4) last and
least certain: which lanes out of each corner a husk or terrain piece narrows for a large base.

**The agent's Seeker wastes an activation, then leaves the fight alone.** Owner, 2026-12-01 (game 4 re-take): a
planned charge stopped by loss text and answered with `end!`, both AP unspent; next round a disengage that took a
free hit and left its units alone. The push to attack was on screen and lost to louder loss text. To build: (1)
when a plan ends with AP unspent and an attack in reach, name it once (target, kill chance, mean damage, exposure
there); (2) a move that leaves an engagement shows the free hits in its OPTIONS row (check first why decision #56
showed none); (3) when a unit leaves a fight, name the units it leaves in reach and their exposure after; (4) one
loss line per carrier, and never write a score where it reads as a chance ("the enemy would have 41 mastery"); (5)
say the exposure figure is the worst case, with the number of enemy activations left; (6) the trigger-order menu
fault above. Re-check with the same seating and the same "aggressive" instruction.

**Normal bot misplays** (for a refinement round; the owner called the S187 game "solid"):
- A lone flank run by a relic carrier with nothing to follow it (the two-round flank role is not built).
- Weak lone attackers into a unit with prevention plus Divine Retribution (Raider, Tarok Beast; in the Workshop
  test game Auric charged Thundersteps on 3 health and died to Retribution). Price the defender's known answer.
- A relic carrier that backs off 12 in or more for three rounds; a wounded Seeker that walks to the corner after a
  kill with the game open; a unit deployed alone in front of the enemy group.
- Primal Totems that only pray, giving free hits and free kills; a Battlemaster that activated and stayed put.
- Normal lost 4-54 in four rounds to a careful player on 2026-12-03.

**Bot judgement from the 2026-12-09 hand-played Nar'Tak and Mad Jonru games** (seed 7, the play console; not
changed, tuning needs the owner):
- Mad Jonru never uses the skills Necrophage gave it (Fervor and Stance, Invigorated and Energy Drain): it moved or
  shifted after the banish, and the Necrophage pick does not weigh whether a gained skill can act this activation.
- Demand Spell: the bot discarded Expropriate (and once Body Harvest) to it after seeing the roll, for +2 damage.
- The bot kept attacking the Tormented Head bearer while Unnerve milled its own deck down to 3 cards.
- The Epitaph Librarian and Mad Jonru shifted instead of acting with AP and targets in reach.
- Lobotomy was only ever seen as a bid card.
- Three bot heuristics read `Movement.validate_charge` without the landing (`H.unit_order`, `PP.s177_strike_raw`,
  `PP.s177_charge_lines`), so they can rate a charge that has no landing point (a husk or Deathshroud Mire blocking
  every landing). Legality is not affected: every door, the bot's enumerator and the agent view pair it with
  `Movement.charge_landing_point` / `charge_door_landing`.

**Play console gaps from the same games** (`scripts/play_console/`):
- `ans()` omits a legal charge (the Scenthound on hybrid_4 with Spotter) while `chg()` refuses an unlisted one, so
  only a raw send could make it.
- The unit line shows printed accuracy, not effective: collector_6's "acc=4" was its Everkeep Reliquary (Accuracy 2).
- The opponent's `deploy_place` is logged twice for one unit (Dead-at-Arms; a third "place Jonru's Collector (plan
  1)" with no deploy line); an opponent attack was logged twice with one result line (Prowler, Jonru game R3).
- The Nar'Tak game left no transcript (only `out/N.txt` and `cmd/N.lua`); a transcript should always be written.
- Replays are not deterministic across processes (Lua string hashing), so a game cannot be re-run to a decision.

**The bot never casts Rebounding Throw** (`Bot.SPELL_EXCLUDED`: "the ally's item returns to hand", a value
call, not a legality one). Since the owner's ruling of 2026-12-06 any ally with an item can throw it (6 inches,
line of sight), so the card is live for every deck with items. Teaching the bot when the throw is worth the item's
return (and its re-play echo) is a tuning change: ask the owner. Source: 2026-12-06.

**Learned policy: parked.** The owner parked it on 2026-11-19 for the connector. No learned variant beat the
built-in bot (see decisions.md, dead ends). Data and code are in the research repo. Pick up only with the owner.

## Engine and table behaviour

- **Last Wail inside a Last Wail (owner, 2026-12-19: not now).** When a Spirit's Last Wail action defeats
  another Spirit whose seat also has Last Wail, the second Spirit gets no offer. It needs a Griza mirror match, or
  a Last Wail action that defeats one of your own Spirits. A fix nests one Last Wail inside another: a rewrite
  across the activation, flow and view code.
- **Bots and the Hard opponent build their own decks (owner's idea, 2026-12-18).** Today every bot and the
  agent play the standard box deck. Players' winning lists differ a lot from it: Griza's strength is mixing her two
  factions (the list that went 4-0 at a December 2026 tournament keeps Brighthold Custodian, Tragedy of Greed, Rush
  of Salvation and Pact of Demise and replaces the rest with Dead-at-Arms, Mashr, Valcarist Priest, Masarin
  Deathsinger, Stitched Corpse, Drown in Oblivion, Unmake and others). Deck lists and inclusion rates per seeker
  are on maledictionstats.app.
- **2v2 Clash (owner's idea, 2026-12-14).** Teams of two in these line-ups: four humans; two humans against two
  bots; one human and one bot against one human and one bot. Today the engine plays 1v1 Clash only.
- **Lessons: not taught yet.** Line of sight, critical rolls (20 and 1), reinforcing beside your own units, a
  defeated seeker returning to its zone, retaliation when walking out of engagement (said in a caption only).
- **Charge aid (player idea, 2026-12-12):** show the swept band of a charge and name the unit that blocks it.

**FAQ features not built** (each needs a design choice first; `docs/reference/faq_july2026_engine_check.md` §1g):
Soul Tethering offered "any time ... in response to any game step"; Shadow Shroud's Ambush when equipped at
staging; Brutal Outburst letting the activation continue after its unit is defeated; Last Wail with Battle Cry or
the picker skills (Teleport, Relocate, Necromancy).

**Headless husk radius.** The match harness falls back to 0.4 in for a husk's base
(`Placement.HUSK_BASE_RADIUS or 0.4` in `scripts/bot_match/`) against a measured 0.59 in. Small; check before
any harness measurement that involves husk claims.

**Built-in bot frame time.** The Normal bot's own decisions still take frames of 1 to 3 s in TTS (worst measured
2.95 s after the path-search speed-up). Only exact speed-ups are wanted (see decisions.md).

## Content

**Deck rules not built.** The side deck; deck sigil legality (`CARD_DB` holds one faction per card, and Auric is
wrong by RB p26); the precon sigils question (waits on sigil data).

## Release routine and checks

**macOS patches have no load-time detector.** `fix_stray_zero_scale_object.py` and `fix_table_render_artifacts.py`
(`docs/dev/mod_patches.md`) have no `ModIntegrity` detector yet, so an unpatched mod does not warn on load; add one per patch if the reconcile runbook
proves easy to forget.

**New logo (owner, 2026-12-18).** Redo our logo by mixing the current logo with the spinning Malediction logo
used on each side of the seeker picking panel.

**README: make it attractive.** Owner, 2026-12-03: a visually stronger front page (banner, badges, screenshots or a
short clip, clear sections).

**Each official mod update:** follow `docs/dev/workshop_release.md`. The local dev save is still made from an
older official version than the release (it has no Nar'Tak or Mad Jonru deck box); rebuild it on the current one.
