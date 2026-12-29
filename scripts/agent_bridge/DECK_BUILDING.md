# Deck building and counter building for Malediction

For the agent (Claude) that reads a player's deck, builds a counter deck to it, and improves a deck after a test game.
Everything below is a suggestion, never an order: the rules in section 1 are the only fixed points.

## 0. How to read this file

Authority: card text first, then rulebook and FAQ, then owner rulings. Rule facts carry a reference; strategy carries a
source tag. If a fact is not settled by those texts it is in section 8, not stated as fact.

Reference tags (rules):
- `GR s2.6` = `docs/reference/game_rules.md` section; `RB p26` = July 2026 rulebook page (via `rules_july2026_diff.md`);
  `FAQ` = `faq_december2026.md`; `DB` = card text, cost, rank in `data/card_database.json`; `TAGS` =
  `data/card_effect_tags.json` (crude keyword tags, count cards not strength).

Source tags (strategy):
- `MS-seeker` = Malediction Stats Seeker page (win rate, matchups, terrain; the page says "last 6 months"; whether
  competitive or casual games are counted was not stated, so treat the pool as unspecified). `MS-decks` = its
  aggregate card inclusion per Seeker (all time). `MS-meta-S` / `MS-meta-ON` = meta reports Sept / Oct-Nov 2026.
  `MS-8L` = "8 Lessons From 100 Games". `MS-30` = "Why 30 Cards". `MS-terrain` = terrain article.
  `MS-guide:<Seeker>` = that Seeker's guide article; `MS-article:<title>` = another Malediction Stats article. `LIST_ADVICE` = a local digest (outside this repository) of advice that needs non-box cards. `MS-pod:<title>` = Malediction Stats podcast video.
- `SotM:<title>` = Seekers of the Malediction video.
- `GG` = malediction.gg Play Network ranked list (win rate over games, read 2026-12-28).
- `ours` = our own measured games (Hard agent through the connector, or the scripted bot where it says so).
- `calc` = computed for this file from `community_decks.json` and `ranked_decks.json`.
- The community material itself (articles, Seeker pages, the decks page, video notes) is kept in local copies
  outside this repository. `DECKS_COMMUNITY.md`, `MATCHUPS_COMMUNITY.json`, `COMBOS_COMMUNITY.json`, `notes_community.json`
  digest the same material per Seeker.

Sample sizes are small everywhere (the largest GG list has 15 games, most Seeker matchups 5 to 60 games). Say so when
you quote a figure to the player.

## 1. Construction rules

| Rule | Text | Reference |
|---|---|---|
| Warband | 1 Seeker and its paired Legacy, 1 Terrain card with its terrain set, a deck of 30 to 50 cards (units, spells, items; no relics), optional 7-card side deck | GR s18 |
| Seeker and Legacy | Not shuffled into the deck; they sit in the Seeker zone. The Seeker is played from there like a unit and returns there if it leaves the battlefield. The Legacy is always active, and sets starting echo (20 or 25 on the cards) | GR s2.1, s2.2, s3.5; DB |
| Deck size | 30 to 50. The rulebook text is the source; "30 to 50, many play 35 or 40" is also how MS-30 states it | GR s18; MS-30 |
| Copy limits | Basic 3, Elite 2, Unique 1; Legendary is the Seeker. The project's list checker applies them per card name | GR s2.6, s18; `scripts/gen_deck_lists.py` |
| Factions | A card with faction sigils may be included only if the Seeker bears ALL those sigils. A card with no sigil goes in any deck | GR s18; RB p26 |
| Dual-sigil Seekers | Only Auric is named in the text: he can take Order, Primal Blood and cards belonging to both. Which sigils the other eleven Seekers bear is not addressed in the texts (see 4.0 for what the lists show) | RB p26 via `rules_july2026_diff.md` item 15 |
| Relics | Never in a deck. They come from the shared 15-card relic deck; 4 sit face up in a display | GR s2.4, s3.4 |
| Attachments | Items are deck cards. A unit can hold at most 1 item and 1 relic. Items are played in the Deploy phase onto a unit being deployed or an unengaged unit on the table | GR s2.4, s4.2 |
| Side deck | Max 7. After seeing the opponent's Seeker and Terrain, before setup, cards may be freely swapped between deck and side deck. The deck must stay 30 to 50. No Seeker cards in the side deck | GR s18; FAQ SIDE DECK |
| Terrain | Each player brings one terrain set (standard: 4 pieces, 1 large, 1 medium, 2 small) and its card; the effect applies to every unit standing on it, yours or the enemy's | GR s2.5, s9.2, s19 |
| Opening | Hand of 7; mulligan up to 5 times, drawing 7 minus the number taken, at least 1 card kept | GR s3.6 |
| Decking | A player who must draw and cannot loses. Both short at the same Refresh: more mastery wins, equal mastery is a draw (owner ruling 2026-11-20) | GR s2.7, s10 |

Legality checks the agent must run on any list it proposes (`scripts/gen_deck_lists.py` enforces only checks 1 and 2; the
faction and side-deck checks are the agent's own):
1. Every name exists in `data/card_database.json`, and is a unit, channel, swift or attachment (not relic, Seeker,
   Legacy, Terrain).
2. 30 to 50 cards. Copies per name within the rank limit.
3. Every card's faction is one the Seeker bears (see 4.0), or the card has no faction in DB.
4. No Seeker card in the side deck; side deck of at most 7.
Deck-out note: at 2 draws a Refresh a 30-card deck with a 7-card opening hand cannot draw at the Refresh of round 13 by our
count; MS-30 says it lasts to round 12. Both are "about" (see 8).

Echo timeline (GR s21, DB): you start with the Legacy's echo (20 or 25), gain 4, 6, 8 in rounds 2 to 4 and 10 a
round from round 5, and echo carries over. Cumulative by round 3: start + 10; round 4: start + 18; round 5: start + 28
(MS-30 quotes 48 total at round 5 for a start of 20, which matches). The Seeker costs 10 echo to deploy (DB).

## 2. How a deck wins, and what that implies for composition

### 2.1 Sources of mastery (GR s10 to s12)
- The game ends at the end of an End phase when someone has 40 or more mastery (most wins).
- Killing a unit gives its cost to the other side (no attachment term). Banishing or returning a unit gives nothing.
- A relic claimed at the End phase gives 10. A unit must claim if it is next to a husk, unengaged, has no enemy within
  1", and holds no relic. Clumsy units cannot claim but still block a husk.
- A relic carrier that is defeated or removed in any way costs its owner 10, leaves a husk where it stood, and its relic
  goes to the bottom of the relic deck. Killing a carrier is therefore the unit's cost plus a 10 swing, plus a husk.
- All remaining relics on one player's allies is an immediate win. 4 husks, at least 10" apart, start the game.
- MS and SotM put it simply: count to 40. Thundersteps wants two relics and about 20 mastery of kills by round 2-3
  (MS-guide:Thundersteps); Nar'Tak wants to win by round 3 (MS-guide:Nar'Tak); most games end near round 5 (MS-30).
  Winners average about 43 to 47 mastery and 2.5 to 2.8 relics per win, losers 13 to 18 mastery and 1 to 1.3 relics
  (MS-seeker, all twelve pages): relics decide more than kills.

### 2.2 What the structure of the game implies (inference from the rules above, flagged as such)
- One channel per activation, swifts any time (GR s6.1, s7): channel capacity grows with the number of units that can
  activate, so a spell-heavy hand needs bodies. This agrees with MS-8L lesson 6: start from 16 to 20 units, most often 18
  to 20, and never below an even unit/spell split.
- Reinforcements from round 2 deploy within 1" of an unengaged unit already on the table (GR s4.2): units placed in
  round 1 are the beacons for round 2, which MS-8L calls the most important deployment of the game.
- Husk claims need a body that is not Clumsy and not engaged: cheap fast units claim and block (Tarok Beast, SPD 10;
  Hunter's Scenthound, SPD 8; Spellbound Gargoyle, SPD 8 and flying; DB).
- Initiative bids banish a card and the higher cost wins (GR s3.7, s4.1): an expensive Unique doubles as a bid card.
  MS-8L: a deck with nothing above 4 echo could not win a bid against Thundersteps. SotM and MS-pod both mention
  bidding Thrice Murdered rather than casting it.
- Deck-out clock: 2 draws a round (Jonru draws 3; Hunter's Sense also takes a card off the deck; DECKS_COMMUNITY).
  MS-30 argues the clock is rarely the problem and that the real cost of a bigger deck is that your best cards come late.

### 2.3 What the lists show (calc)
22 distinct lists: 11 from Malediction Stats (`community_decks.json`, six Seekers) and 11 from GG
(`ranked_decks.json`, all twelve Seekers; the Griza GG list is the same list as the Malediction Stats Pat list, so it is
counted once). 18 are exactly 30 cards; the others are 32, 32, 35 (Auric) and 39 (In'Gor). Main decks only.

Per Seeker, mean over its lists in this set:

| Seeker | lists | cards | units | channels | swifts | attach. | mean cost | mean unit cost | cost 7+ | cost 1-2 |
|---|---|---|---|---|---|---|---|---|---|---|
| Sigrith | 1 | 30 | 17 | 5 | 7 | 1 | 4.2 | 5.2 | 4 | 4 |
| Auric | 1 | 35 | 18 | 7 | 0 | 10 | 3.8 | 5.2 | 3 | 13 |
| Thundersteps | 4 | 30 | 16 | 10.2 | 1.5 | 2.2 | 3.5 | 4.1 | 1.8 | 11 |
| In'Gor | 1 | 39 | 25 | 14 | 0 | 0 | 3.6 | 4.1 | 5 | 12 |
| Vorendal | 1 | 30 | 18 | 7 | 3 | 2 | 3.4 | 3.8 | 2 | 15 |
| Morrida | 2 | 31 | 17.5 | 8.5 | 4.5 | 0.5 | 3.3 | 3.5 | 1.5 | 8 |
| Griza | 2 | 30 | 21.5 | 5 | 3.5 | 0 | 3.7 | 4.0 | 2.5 | 8.5 |
| Mad Jonru | 2 | 30 | 19.5 | 9 | 1.5 | 0 | 4.0 | 4.6 | 5.5 | 7.5 |
| Nar'Tak | 2 | 30 | 17 | 8.5 | 3 | 1.5 | 3.8 | 4.8 | 2.5 | 9.5 |
| Polinore | 4 | 30 | 13.8 | 14 | 1.5 | 0.8 | 3.3 | 4.3 | 2.2 | 10.2 |
| Londriel | 1 | 32 | 11 | 9 | 12 | 0 | 4.1 | 5.9 | 5 | 4 |
| Kar-Mamok | 1 | 30 | 19 | 9 | 1 | 1 | 4.0 | 4.8 | 5 | 9 |

(Auric's list is the only one with a large item package; Londriel's has 12 swifts and the fewest units. "Cost 7+" counts
card copies; costs are from DB, Liastrum Decimation counted as 0 because its cost is X.)

All 22 lists together (mean, range):
- Units 17.2 (11 to 25), i.e. about 56% of the deck. Channels 9.5, swifts 2.7, attachments 1.4.
- Rank mix per list: Basic 16.7 (10 to 27), Elite 8.3 (5 to 16), Unique 5.9 (3 to 9). 16.5 different names per list.
- Cost of every card: 1-2 echo 9.5, 3 echo 9.3, 4-6 echo 9.1, 7+ echo 2.9 per list. Units alone: 1-2 echo 3.0, 3 echo 4.8,
  4-6 echo 6.5, 7+ echo 2.9; mean unit cost 4.4; mean unit health 10.7. Units with SPD 8 or more: 3.5 per list
  (0 to 8). Units with a printed range: 5.9 per list (about a third of the units).
- MS lists vs GG lists: units 16.9 vs 17.5, channels 10.5 vs 8.5, swifts 1.9 vs 3.5, attachments 0.6 vs 2.1, cost 7+
  2.1 vs 3.7. The GG sample includes bigger, more equipment-heavy and swift-heavy builds.
- Tag counts per list (TAGS, crude): defence buffs 6.0, ranged-trait cards 5.1, free actions 3.7, echo advantage 3.6,
  direct damage 3.2, healing 2.9, card advantage 2.3, reposition-enemy 2.2, area damage 1.9, counters 1.5.

Most common cards by faction across the 22 lists (lists containing it of 22, mean copies when included):

| Faction | Cards |
|---|---|
| Order of the Shattered Throne | Valcarist Priest (6, 3.0), Brighthold Custodian (4, 3.0), Herald of Salvation (4, 1.0), Rush of Salvation (4, 1.8), Rites of Healing (4, 1.0), Citadel Crossbowman (3, 3.0) |
| Primal Blood | Spirit Shaman (7, 2.6), Tarok Beast (6, 2.7), Adrenaline Rush (6, 2.8), Trial of Stone (5, 2.0), Behemoth Khuyakine (4, 2.0), Boneclaw Raider (4, 2.0), Ymirian Rage (4, 1.0) |
| Conclave of the Spheres | Demanifest (8, 1.0), Telekinesis (7, 2.0), Athan, Prime Decimator (6, 1.0), Liastrum Accumulator (5, 3.0), Liastrum Stride (5, 2.8), Twin Flames (5, 2.8) |
| Legion of the Fallen | Unmake (8, 1.0), Stitched Corpse (7, 2.6), Thrice Murdered (7, 1.0), Dead-at-Arms (6, 3.0), Masarin Deathsinger (5, 2.0), Deadeye Archer (5, 3.0) |
| No faction in DB | Scout's Boots (4, 2.2), Tragedy of Greed (2, 3.0), Shadow Shroud (2, 2.0), Hunter's Bow (2, 1.5), Horned Helmet (2, 1.5) |

Wider figures (MS-decks, hundreds of decks, per Seeker in 4.x): in the aggregate, Valcarist Priest was the most-included
card (24 of 59 lists in September, MS-meta-S) and lists with it had the best record among the ten most-played cards
in October (MS-meta-ON; MS notes this tracks the Seekers that play it). Unmake and Tarok Beast were the most-included
cards in October.

### 2.4 Composition guidance from the community (suggestions)
- Units: 16 to 20, most often 18 to 20, never below half the deck (MS-8L, MS-pod:Tips for New Players). The lists above
  agree on average (56%); Polinore (13.8 units, 14 channels) and Londriel (11 units, 12 swifts) are the spell-led outliers
  and both lean on a Legacy that rewards spells (Runefold Gauntlet, Ark of Lamentation).
- Curve: a decent handful of 2 to 3 echo, most of the deck at 4 to 6, only a few at 8 or more; too many 5 to 8 and you
  cannot cast it, too many 2 to 3 and your units die too fast and you lose initiative bids (MS-8L, lesson 1). Against
  the figures: our 22 lists carry about 3 cards at 7+ and about 6.5 units at 4 to 6.
- Size: 30. Every extra card is your weakest card; with 30 cards a 3-copy basic is in hand by round 5 in about 93 of
  100 games, with 40 about 82 (MS-30). Side deck holds the matchup cards. Lists above 30 in our set (In'Gor 39, Auric 35,
  Londriel and Morrida 32) are the exception; MS-30 also names Auric and Londriel as the Seekers whose draw makes
  players want more cards, and argues against it.
- Copies: core pieces at 2 to 3 so you see them (one copy of everything gives about a 13 to 14% chance of a given card in
  the early turns, and the hosts aim for 50 to 60% for core cards); one-ofs only for finishers and tricks (MS-pod:Why Your Deck Isn't Winning). Convoke fetches
  any Basic unit for 2 echo, an effective extra copy; MS-guide:Convoke notes it in about 51% of Sigrith decks, 25% of
  Griza and 14% of Auric.
- Roles to cover (MS-pod:Why Your Deck Isn't Winning): win conditions (about six, 99% to see one by turn 3), enablers
  (echo or extra actions, about two seen per game), removal, and protection of the plan (redundant copies, counters,
  replacement units, or for swarm decks simply more bodies). If one of consistency, power and efficiency must give, the
  hosts give up power first.
- Protection differs by Seeker: Order and Conclave have Wards and counters; In'Gor protects by owning more units than
  the enemy can answer; Vorendal by dealing damage and gaining activations (MS-8L lesson 8).
- Items: Auric is the only Seeker whose Legacy rewards them. MS-pod:October Meta Review recommends 4 to 5 items, not 8
  or more, for Auric; the GG Auric list below runs 10. In Polinore the hosts rate equipment poorly (Hunter's Bow the
  worst card, MS-pod:Polinore and In'Gor by the Numbers), while the GG Polinore list with 85.7% over 7 games runs one
  Bow. Both facts stand; the samples are too small to settle it.
- An attachment cannot be played on an engaged unit (GR s2.4, s4.2): items drawn late may have no legal target
  (STRATEGY.json, Griza).
- Mulligan a hand that cannot start the plan: only expensive Uniques and weak spells, or a plan piece missing (MS-8L
  lesson 3; MS-pod:How to Playtest). A mulligan to six is accepted as fine.

## 3. Archetypes seen

Roles come first (SotM:Who's the Beatdown): aggro, control, midrange (most decks, near 50% into everything; the edge
is sideboarding and play), tempo. Indicators of who must press: inevitability (card draw, big late uniques, counters
point to control), reach (direct damage, Pinpoint) marks the aggressor, board count after round 1 deploys, and active
abilities (Swarm, Cleave, free actions) against reactive ones (Protection, Riposte, Spell Immunity).

| Archetype | What it does | Seekers and lists in our data | Notes |
|---|---|---|---|
| Aggro charge | Count to 40 by round 2-3: relics early, charges, Cleave chains | Thundersteps (all four lists), Nar'Tak (guide-built, GG #7a7eb) | Weak when the game goes long; wants protection removed, low-health targets (MS-guide:Thundersteps, MS-guide:Nar'Tak) |
| Swarm | More activations than the opponent; cheap bodies every round | In'Gor (GG list: 25 units, 12 cards at 1-2 echo), Auric swarm build (MS-meta-S), Vorendal Fallen | MS-pod:September Meta: Auric swarm is on a clock, "if not won by about turn 3 you probably lose" |
| Combo | Few bodies, many spells, a death starts a chain | In'Gor Gen Con 3-1 list (Corpse Explosion on a Cursehost Boar, Effigy of Chaos flips a spell, Seal of the Nexi and Woe-Caster Shaman add damage) | MS-article:Malediction's First Combo Deck; one list only, not in our data files |
| Spell and range burn | 2 spells an activation (Dual Spell), replays from discard, range 12 | Polinore (four lists), Kar-Mamok (GG KarmaControl), Jonru (a different, graveyard version) | 14 hp Seeker, no healing: clock on yourself (MS-guide:Polinore via DECKS_COMMUNITY) |
| Ward control | Counters, prevention, healing, Priest echo; stretches the game | Londriel (GG THE Deck: 12 swifts, 11 units), Sigrith (GG MUIE: 7 swifts, healing, Herald) | Control wants more rounds: husks far apart (SotM:Who's the Beatdown) |
| Denial and grind | Slow rounds 1-3, strip echo and cards, win on husks and kills | Griza (Ponza: Custodian, Masarin Deathsinger, Tragedy of Greed Jinx, Drown in Oblivion) | Echo matters most in rounds 1-3 (SotM:Ponza Griza via DECKS_COMMUNITY) |
| Tempo reanimator | Kill by round 2-3 to start Call the Fallen, raise cheap Fallen free | Morrida (GG fight pit, 81.8% over 11) | Mulligan an opener with fewer than two basic Fallen (SotM:Tempo Morrida) |
| Value and graveyard | Discard, banish from discard, one "go moment" a round | Mad Jonru (guide, GG VictusDrake) | 3 draws a Refresh: deck clock at round 9 (DECKS_COMMUNITY) |
| Equipment and extra actions | Items, Battle Cry, Barter, card draw on items | Auric (GG Equipment - Ranged: 10 items, 16 of 18 units ranged) | 35 cards |

## 4. Per Seeker

Each entry: plan; core cards (share of that Seeker's submitted decks, MS-decks, all time); flex; weak points; records.
Records are MS-seeker (6 months, N games) unless tagged. Core and flex lists are what players run, not proof of strength.
Where the list pool is thin the sentence says so.

### 4.0 Which cards each Seeker can take
The texts settle only the rule and Auric (section 1). The sigils each Seeker's box deck and tournament lists draw on,
read from the card factions in DB (`calc`; inference, not a rule):

| Seeker | Factions seen in its box deck and lists |
|---|---|
| Sigrith | Order |
| Thundersteps | Primal |
| Polinore | Conclave |
| Vorendal | Fallen |
| Auric | Order, Primal (stated in RB p26) |
| Nar'Tak | Order, Primal |
| In'Gor | Fallen, Primal |
| Morrida | Fallen, Conclave |
| Mad Jonru | Conclave, Fallen |
| Londriel | Conclave, Order |
| Kar-Mamok | Conclave, Primal |
| Griza | Fallen, Order (the box deck holds 12 cards that have no faction in DB; they are Spirits) |

Treat this table as the working rule for the Workshop, and flag it in the answer when a pick depends on a card whose
faction the Seeker has never been seen with.

### 4.1 Sigrith Andravos (Order)
- Plan: reactive wall: Protection, Priest echo, healing, Ward and Shield. Sigrith has no range. Two roles: stabilise
  against aggressors (side in Twisted Charity, side out Valorous Command) or press in a control mirror (keep Warfront
  Commander, add a second Convoke) (MS-pod:Tournament Recap, SotM:Who's the Beatdown).
- Core (40 decks): Valcarist Priest 3x/100%, Shield of Andravos 95%, Ward of Valcaris 93%, Warfront Commander 93%,
  Herald of Salvation 90%, Citadel Crossbowman 85%, Knight of Astaris 85%, Healing Light 2.7x/83%, Enforce Balance 75%.
- Flex: Valorous Command 58%, Convoke 53%, Rites of Healing 53%, Rush of Salvation 43%, Great Shield 25%, Answer the Call.
- GG list: MUIE, 73.3% over 15 games (30 cards, 7 swifts, 17 units).
- Record: 53% over 379 games, 12% of the meta. Best records: In'Gor 60% (30), Polinore 59% (37), Auric 57% (28),
  Vorendal 56% (57), Griza 56% (36); Nar'Tak 67% on 6 games. Worse: Kar-Mamok 43% (28), Thundersteps 46% (59).
- Weak points: splash and area damage (damage cannot all be redirected), range from a spot she cannot reach (her
  Mire plan in MS-pod:Tournament Recap), single hits that cannot be prevented (Relentless), forced movement that
  separates protector and protected, and no-roll damage. A swarm's 3-power attacks graze into DEF 14 or more (MS-pod:Polinore and In'Gor by the Numbers).

### 4.2 Auric Evenhand (Order, Primal)
- Plan: two builds. Equipment (items, Barter, draw on item play) or swarm (5 to 6 items at most, tutors, a clock)
  (MS-pod:September Meta). MS-pod:October Meta Review suggests 4 to 5 items.
- Core (25 decks): Valcarist Priest 2.9x/64%, Call to Arms 1.9x/64%, Truestone Exemplar 60%, Citadel Crossbowman 56%,
  Barter 2.9x/56%, Rebounding Throw 56%, Horned Helmet 2x/80%, Ring of Vitality 48%.
- GG list: Equipment - Ranged, 100% over 3 games (35 cards, 10 items, 16 of 18 units ranged). Treat the win rate as
  almost no evidence.
- Record: 44% over 236 games, 7%. Best vs Vorendal 65% (23). Worst: Polinore 32% (28), Thundersteps 33% (24), Nar'Tak
  18% (11), Sigrith 43% (28). Terrain: Mire 65% (17), Astarian Pathways 38% (82).
- Weak points: cheap melee relic carriers and an exposed Seeker (ours: the scripted bot's Auric won 3 of 20 games against
  Hard Griza, `docs/dev/seeker_notes/auric_observed.md`), damage that needs no roll, and spell-heavy Seekers (the 32-33% matchups).

### 4.3 Thundersteps (Primal)
- Plan: count to 40 by round 2-3, charge with intent not reflex, push targets out of engagement (Brutal Charge), wound
  a target first so the hit kills and Cleave starts (MS-guide:Thundersteps).
- Core (40 decks): Tarok Beast 2.9x/95%, Boneclaw Raider 90%, Adrenaline Rush 2.6x/90%, Cabra Mauler 80%, Unstoppable Rush
  78%, Behemoth Khuyakine 63%, Spirit Shaman 60%, Ymirian Rage 65%, Cataclysmic Blast 60%, Trial of Stone 60%,
  Retribution 83% (counted in the swift row, many keep it in the side deck).
- Flex: Raptor's Lift (the guide: flies over a wall onto support units), Hunter's Sense, Scout's Boots, Paxos Gorehorn
  (Frenzied: needs terrain or a unit in front of it), Primal Totem, Choice of Brutality, Thunderous Devastation.
  MS-guide:Thundersteps calls Consume Carcass and Winged Sandals the weakest cards in the box.
- Lists: Veloma 4-1 (Oct report), VictusDrake 3-0 (Sept), guide budget, GG Full Agro 100% over 7.
- Record: 54% over 369 games, 11%. Best records: Griza 68% (34), Kar-Mamok 67% (18), Auric 67% (24), In'Gor 64%
  (36). Worse: Polinore 40% (30), Morrida 41% (39), Londriel 48% (48).
- Weak points: Protection and absorb walls (the answer is Knockback onto the protectors, not a bigger hit), Polinore,
  Morrida, counters on the Adrenaline Rush that starts a chain (MATCHUPS_COMMUNITY M7), and any game that goes long.
  Sideboard Trial of Stone out against Sigrith (MS-pod:Sideboarding).

### 4.4 In'Gor, the Spiritbound (Fallen, Primal)
- Plan: swarm: cheap units every round, deaths flip spells off the top of the deck (Effigy of Chaos), Death Throes
  punishes killers. The Seeker is rarely deployed (MS-pod:Polinore and In'Gor by the Numbers). Cohen's six win-condition
  control version (Unmake, Cataclysmic Blast, Unstoppable Rush, Thrice Murdered and a Unique) is a variant
  (MS-pod:Why Your Deck Isn't Winning). The box deck is called a trap: only about three units of it survive (MS-pod:September Meta).
- Core (23 decks): Cursehost Boar 3x/100%, Cataclysmic Blast 91%, Tarok Beast 2.8x/83%, Corpse Explosion 2.5x/83%,
  Fleshripper 78%, Unmake 78%, Ymirian Rage 65%, Chaotic Bargain 61%, Choice of Brutality 57%, Heartstab Blast 52%.
- Flex: Spirit Shaman, Dead-at-Arms, Mashr, Thrice Murdered, Deadeye Archer, Retribution, Entrap the Mind.
- GG list: Try and Deck me out, 75% over 4 games (39 cards).
- Record: 54% over 279 games, 9%. Best records: Kar-Mamok 73% (22), Londriel 59% (37), Griza 59% (32). Worse: Sigrith 40%
  (30), Thundersteps 36% (36). Terrain: Astarian 63%, Starcast 61%, Mire 59%, Fleshgardens 44%.
- Weak points: two Twin Flames kill the fast beacon Boars (MATCHUPS_COMMUNITY M10), walls of high DEF where 3-damage
  attacks graze, a long game. Against Londriel the source plays units rather than spells (M11).

### 4.5 Kar-Mamok / "Liena" (Conclave, Primal)
- Plan: get one or two relics early and fall back; deal damage with spells; keep enough activations so Kar-Mamok moves
  last with Shielded 2 up (guide plan via DECKS_COMMUNITY). A turn-1 four-husk build exists (MS-article:Fastest Deck).
- Core (19 decks): Trial of Stone 68%, Adrenaline Rush 2.9x/63%, Liastrum Stride 63%, Trample Through 63%, Endless Rage 53%,
  Arcane Mirroring 47%, Cataclysmic Blast 47%, Choice of Brutality 47%.
- GG list: KarmaControl, 100% over 4 games (30 cards, 19 units of which 13 ranged).
- Record: 42% over 231 games, 7% (last in the Oct-Nov report, MS-meta-ON). Best: Sigrith 57% (28), Morrida
  55% (20). Worst: In'Gor 27% (22), Nar'Tak 22% (9), Griza 36% (28), Polinore 36% (11), Thundersteps 33% (18), Londriel 33% (15).
- Weak points: echo and card starvation by round 3, few draw sources (MS-pod:October Meta Review), Starcast Halls used by
  an opponent who camps on it (MS-terrain).

### 4.6 Londriel, Spellwarden (Conclave, Order)
- Plan: marathon control: Wards, counters, healing, Priests for echo, a bubble of Order units; she wants more rounds
  (SotM:Who's the Beatdown). Competitive lists share a near-identical skeleton and are not the box key cards
  (`docs/dev/seeker_notes/londriel_community.md`: Warden's Lancer and Liastrum Stride appear in none of the seven lists read).
- Core (31 decks): Runefold Ward 100%, Resonant Guard 2x/94%, Valcarist Priest 3x/90%, Ward of Valcaris 84%, Neutralizing Ward
  81%, Telekinesis 74%, Reversion 71%, Herald of Salvation 68%, Shield of Andravos 68%, Gateway Guardian 65%, Rites of Healing
  65%, Demanifest 61%, Rewrite Destiny 3x/55%.
- GG list: THE Deck, 100% over 3 games (32 cards, 11 units, 12 swifts).
- Record: 51% over 292 games, 9%; 32% in September, 57 to 61% in October (MS-meta-S, MS-meta-ON), so read old material
  with care. Better: Kar-Mamok 67% (15), Nar'Tak 62% (13), Polinore 59% (22). Worse: In'Gor 41% (37), Vorendal 46% (37),
  Sigrith 47% (32). Terrain: Starcast 56% (180).
- Weak points: a fast deck that takes relics and husks and sits back (MS-pod:How to Playtest), a deck of units where
  there is nothing to counter (MS-pod:September Meta), many ranged units (Polinore's own view, MS-pod:Polinore and
  In'Gor by the Numbers), discard that hits a small hand of counters (Jinx, Drown in Oblivion), and slow movement.

### 4.7 Vorendal, the Dreadheart (Fallen)
- Plan: aggressor; Fallen allies get a free attack or move after each damaging spell (Dreadful Command), Fleshripper and
  Archers do the work (MS-pod:Tournament Recap: "you must be the aggressor").
- Core (39 decks): Brutal Outburst 2x/97%, Dead-at-Arms 2.9x/97%, Thrice Murdered 95%, Deadeye Archer 92%, Fleshripper 92%,
  Unmake 87%, Death's Call 85%, Horrific Archery 2.9x/82%, Stitched Corpse 82%, Champion of Drav 77%, Forced March 77%,
  Duskwood Prowler 74%.
- Flex: Price of Devotion (MS-article:Price of Devotion argues its cost is higher than the pick rate suggests), Corpse
  Explosion (46%), Dreadheart's Presence (54%), Back for More, Shadow Shroud, Masher/Mashr.
- GG list: Pile.jpg, 83.3% over 6 games.
- Record: 50% over 391 games, 12% (the most played; MS reads this as testing). Better: Kar-Mamok 59% (39), Londriel 54% (37),
  Griza 54% (52). Worse: Auric 35% (23), Sigrith 44% (57), Morrida 46% (39), Thundersteps 48% (42).
- Weak points: large-base units stuck in terrain (Disgraced Kinship, SotM and MS-pod), Thundersteps eats cheap Fallen bodies
  (MS-pod:September Meta), and damage that needs no attack roll on its low-defence Fallen.

### 4.8 Countess Morrida Umberland (Fallen, Conclave)
- Plan: tempo. A kill by round 2-3 starts Call the Fallen; Necromancy and Soul Tethering raise cheap Fallen for free;
  Telekinesis in the last activation moves an enemy off a husk (SotM:Tempo Morrida via DECKS_COMMUNITY).
- Core (28 decks): Dead-at-Arms 100%, Deadeye Archer 96%, Stitched Corpse 96%, Umberland Shade 96%, Unmake 96%, Thrice
  Murdered 79%, Telekinesis 71%, Neutralizing Ward 64%, Disgraced Kinship 64%, Disembody 61%, Writhing Pain 50%.
- GG list: Countess fight pit, 81.8% over 11 games (32 cards). The same page lists a 60% list over 15 games not read.
- Record: 53% over 270 games, 8%. Better: Griza 68% (34), Polinore 63% (30), Thundersteps 59% (39). Worse: In'Gor 40% (15),
  Kar-Mamok 45% (20), Londriel 47% (15), Nar'Tak 25% (12), Jonru 14% (7). Terrain: Fleshgardens 70% (27).
- Weak points: Necrophage and Graft decks that use her discard, the fast Nar'Tak, In'Gor swarm. MS-meta-ON: her other
  Oct entries went 7-13 while one list went 4-0, so the Seeker is list- and pilot-sensitive.

### 4.9 Griza, Lingering Wound (Fallen, Order)
- Plan: Ponza Griza: slow rounds 1-3, strip echo and cards (Custodian with Masarin Deathsinger, Tragedy of Greed's Jinx,
  Drown in Oblivion), win on husks and kills. Her health pays for spells (Soul Sacrifice) (SotM:Ponza Griza; MS-meta-S).
- Core (32 decks): Tragedy of Greed 3x/97%, Thrice Murdered 91%, Pact of Demise 78%, Valcarist Priest 75%, Rites of Healing
  75%, Unmake 69%, Armored Revenant 63%, Brighthold Custodian 59%, Masarin Deathsinger 56%, Epher 56%, Healing Light 53%,
  Echo of Sarstan 53%.
- GG list: Ponza Griza, 100% over 4 games; same list as the MS Pat list (3-0, Sept).
- Record: 44% over 339 games, 10%; MS-meta-S saw 54% combined in September, 40% combined in October. Better: Kar-Mamok
  64% (28), Auric 54% (35). Worse: Thundersteps 32% (34), Morrida 32% (34), Polinore 35% (31), In'Gor 41% (32), Vorendal 46%
  (52), Jonru 14% (7). Terrain: Starcast 53% (118), Mire 32% (28).
- Weak points: no-roll damage on a wounded carrier (STRATEGY.json), outranging, wide cheap deployment taking husks,
  Jonru (denial does little, MATCHUPS_COMMUNITY M14).
- Ours: the scripted bot's Griza seat on the box deck wins 29% while the field has her at 45%, a deck the bot plays
  worse than people do (`deck_profiles.md`).

### 4.10 Mad Jonru, Starving Maw (Conclave, Fallen)
- Plan: patient value; Graft and Necrophage use cards in any discard; one go moment a round (chip first, then Chimer
  Improvement and Writhing Pain). 3 draws a Refresh, so the deck is short by round 9 (MS-guide:Jonru via DECKS_COMMUNITY).
- Core (6 decks only): Jonru's Collector 3x/100%, Chimer Fleshgrafter 83%, Body Harvest 83%, Unmake 83%, Expropriate 83%
  (a host advises against it, MS-pod:Fury and Dread First Impressions), Barrow Defiler 67%, Experiment 2 67%.
- Lists: MS guide list; GG VictusDrake 50% over 6 games (the only Jonru list on GG with 4 or more games).
- Record: 51% over 72 games, 2% (very small). Better: Morrida 86% (7), Griza 86% (7), Nar'Tak 67% (12). Worse: In'Gor 14% (7),
  Polinore 20% (5), Londriel 38% (8).
- Weak points: little protection (swifts are the protection), units out of position die on the enemy turn, Polinore and
  In'Gor in the few games seen. Evidence is thin, say so.

### 4.11 Nar'Tak Bluebane (Order, Primal)
- Plan: hit for five (Stone's Dominance echo on 5+ damage), win by round 3, Rushdown chains, Seeker usually from round 2-3
  without relics (MS-guide:Nar'Tak).
- Core (16 decks): Helena 94%, Knight of the Takras 3x/94%, Anga Ravager 88%, For Hate's Sake 88%, Break the Striga 81%,
  Triumph Over Weakness 81%, Ritual of the Bloodfruit 75%, Valcarist Priest 69%, Hunter's Scenthound 63%, Striga Hunter 63%.
- Lists: guide-built (assembled for our test games, the guide prints no list), GG #7a7eb 60% over 15 games.
- Record: 50% over 101 games, 3%. Better: Auric 82% (11), Morrida 75% (12), Kar-Mamok 78% (9). Worse: In'Gor 0% (7), Londriel
  38% (13), Jonru 33% (12), Sigrith 33% (6), Griza 33% (6).
- Weak points: range and long games, DEF 11 with 16 health, high-DEF Order (her hits graze), Conclave staying out of reach
  (DECKS_COMMUNITY). Ours: with the guide-built list Nar'Tak won 4 of 6 games, and lost both games against Polinore (0-54 on mastery).

### 4.12 Polinore, Prime Archivist (Conclave)
- Plan: range 12, two spells an activation, replays from the discard for 1 more echo; usually in play round 1 behind a
  screen; Telekinesis and Twin Flames carry the game (MS-guide:Polinore; MS-pod:Polinore and In'Gor by the Numbers).
- Core (25 decks): Twin Flames 2.8x/100%, Spellbound Bahig'udjin 88%, Spellbound Gargoyle 88%, Demanifest 88%, Liastrum
  Discharge 88%, Liastrum Stride 88%, Athan 84%, Telekinesis 80%, Runefold Ward 80%, Neutralizing Ward 76%, Liastrum
  Decimation 76%, Liastrum Accumulator 76%, Crackling Trap 72%.
- Flex and weak slots: Conclave Scholar (60%), Momentum Weaver (52%, a host says under-performing), Arcane Sentinel
  (36%), Shifting Winds (a host: dead in hand), Hunter's Bow.
- Lists: Player4 3-1, guide budget and unlimited, GG Demigra 85.7% over 7 games.
- Record: 52% over 277 games, 9%; the most consistent Seeker in MS-meta-S and MS-meta-ON (about 55 to 65% each month). Better:
  Auric 68% (28), Griza 65% (31), Thundersteps 60% (30). Worse: Morrida 37% (30), Sigrith 41% (37), Londriel 41% (22).
- Weak points: swarms (too many targets; two Twin Flames kill a Boar beacon, but not a wave), area damage and push/pull on
  his clustered units, Morrida (raises what he kills, one counter derails him), a clock from 14 health and no healing.
  Ours: the scripted bot's Polinore seat won 82% with the box deck (the highest), so a human reading this should not
  over-credit the Seeker for a bot's play (`deck_profiles.md`).

## 5. What counters what

### 5.1 By mechanism
Card facts are from DB (cost, rank, faction); the "why" is cited. "Pri" = Primal Blood, "Con" = Conclave, "Fal" = Fallen,
"Ord" = Order. A counter only works if the Seeker can run it (4.0).

| The target does this | Answers (card, faction, cost) | Why and caveats |
|---|---|---|
| Swarm of cheap units | Cataclysmic Blast (Pri, unique, 4): 5 to every unit within 3" of a point, yours too. Heartstab Blast (Pri, 2): 3 to units near an ally and push 2". Crackling Trap (Con, elite, 4): 4 to any number of units within 3" of a husk. Corpse Explosion (Fal, 2): 3 around an ally that dies. Death's Call (Fal, unique, 5): 3 to every non-Fallen unit. Trample Through (no faction, elite, 3): 3 to each unit passed over. Nature's Wrath (Pri, 2): 2 to every unit on a terrain piece | Blast ended a perfect run against a Protection Seeker (MS-pod:Tournament Recap); Crackling Trap is the guide's answer to a swarm round a husk (LIST_ADVICE, MS-guide:Polinore). Area damage also reaches a Protection group, since an absorb cannot take every splash (MATCHUPS_COMMUNITY M13). Death's Call hurts your own Fallen, so it is for a non-Fallen enemy. Killing Boars and Fleshrippers next to your own units hurts you (Death Throes), so kill them from range or when your units are not near |
| Fast beacons (Boar, Tarok Beast) | Twin Flames (Con, 2): 2 to up to two enemies; two in one Polinore activation kill a 6-health Boar | M2, M10 in MATCHUPS_COMMUNITY. Do not rest your own plan on two lone fast beacons against Polinore |
| One big carrier, Seeker, or key Unique | Unmake (Fal, unique, 5): 10 damage. Ymirian Rage (Pri, unique, 3): 5 damage, no roll, and sends the target's relics to the bottom of the relic deck. Liastrum Decimation (Con, unique, X). Entrap the Mind (Fal, unique, 6). Pact of Demise (Fal, unique, 2): trade a cheap ally for an engaged enemy of the same or lower rank. Demanifest (Con, unique, 6): return a non-Seeker unit to hand, it loses its relic | A defeated Seeker costs its owner nothing in cards (it returns to the Seeker zone) but the enemy gains its cost, 10 (GR s2.1, s11). Demanifest gives no mastery but the carrier's owner loses 10 and a husk appears (GR s11) and a 9-cost unit cannot be re-paid at once (MS-pod:Why Your Deck Isn't Winning). Shield of Andravos (Ord, unique, 4) prevents up to 10 from one source, which stops Unmake whole (card texts). Gateway Guardian and other Spell Immunity units may ignore spells (GR s15) |
| Ranged line (Crossbowmen, Archers, Polinore) | Fast gap-closers: Tarok Beast, Hunter's Scenthound (SPD 8, Spotter), Spellbound Gargoyle, Behemoth Khuyakine's Relocate (12", ignores obstacles), Raptor's Lift (Pri, 1), Boneclaw Raider (Dash, Nimble). Telekinesis (Con, elite, 3). Momentum Weaver pull. Shifting Winds (Con, elite, 2) redirects a ranged attack. Retribution (Pri, elite, 3) reflects attack damage | Against range the guide sends the fast units first as deployment beacons and holds slower ones (M3 in MATCHUPS_COMMUNITY). Obscuring terrain (Deathshroud Mire) lets only units on it trace sight through it, so shooters inside cannot be seen from outside, but the enemy can use it too (MS-pod:Tournament Recap, round 4). Nar'Tak and Sigrith are the Seekers weakest to range (DECKS_COMMUNITY, MS-pod:Tournament Recap) |
| Spell-heavy list (Polinore, Londriel, Kar-Mamok) | Drown in Oblivion (Fal, swift, 2): random discard, 2 echo lost if a spell. Speak no Evil (Ord, swift, 3): no spells and no action abilities in one activation. Striga Hunter (Ord, elite unit, 6): Spellbreaker. Mind Harvest (Con, 2), Lobotomy (Con, swift, 3), Enforce Balance (Ord, unique, swift, 3), Spell Plunder (Fal, 3) | MS-pod:Sideboarding names Drown in Oblivion as good against Polinore and Londriel. Ours: Jinx forced about 30 discards in 20 Griza-vs-Polinore games, 9 of them Wards (`docs/dev/seeker_notes/polinore_observed.md`). Against Londriel the source plays units: nothing to counter, expect a long game (M11) |
| Counter-heavy list | Bait with a replayed spare spell (Polinore's Runefold cast stays in the discard if cancelled, COMBOS_COMMUNITY); units instead of spells; Expropriate (Fal, unique, 5, needs a same-rank card in your discard) | Expropriate and Reversion are conditional; hosts advise against Expropriate (MS-pod:Fury and Dread) |
| Healing and attrition (Sigrith, Griza, Londriel) | Kill, do not chip: a unit at 1 health hits as hard as one at full (MS-8L lesson 8). No-roll damage (Twin Flames, Discharge, Unmake, Ymirian Rage). Relentless damage (Anga Ravager, Pri, elite unit, 6; Anga-Kith Fangs, Pri, item, 1) cannot be prevented, absorbed or reduced. Dreadheart's Presence (Fal, unique, swift, 4), Curse of Lethargy (Fal, swift, 3), Dark Bindings (Fal, elite, 2) cut the enemy's activation | Relentless is aimed at Sigrith and Londriel (MS-pod:Fury and Dread). Several small hits on different units achieve less than one kill (STRATEGY.json). Landshift (Pri, swift, 3) moves a husk 6" against turtles (LIST_ADVICE) |
| Protection and absorb walls | Area damage (above). Knockback and pushes onto the protectors (Thundersteps' Brutal Charge), Telekinesis, Momentum Weaver | MS-guide:Thundersteps: answer is isolating the protectors. Ward of Valcaris prevents up to 5 from one source and Resonant Guard prevents as much as the number of spells in its owner's discard (DB) |
| Relic carriers | Demanifest, Pact of Demise, Unmake, Ymirian Rage; Telekinesis or a push to move an enemy off a husk in the last activation | Carrier kill = its cost plus 10 plus a husk (GR s11). Spread your own relics over several carriers and keep a lone Seeker out of a charge into prevention (MS-8L lesson 7) |
| Obscuring terrain (Deathshroud Mire) | Ambush units: Shadow Shroud (item, 2), Duskwood Prowler deploy inside Concealing terrain; far-side Ambushers placed where the enemy cannot see or charge them; a unit deployed on top of the shooters | MS-pod:Tournament Recap (Vorendal side-decks things that suffer from the opponent's deploy on top, MS-pod:Sideboarding). The Mire's text: only units on it can trace line of sight through it (DB) |
| Echo-light or high-curve lists | Echo denial: Curse (Morrida, Soulwhisperer), Mockery (Masarin Deathsinger), Jinx (Tragedy of Greed), Drown in Oblivion | A low curve loses bids (MS-8L); a high curve is slow to start (4.6) |
| Aggro (Thundersteps, Nar'Tak, In'Gor) | Stabilise: Healing Light, Twisted Charity (Ord, 3), Protection units, Retribution, Ward of Valcaris; kill a charger the turn after it overextends; do not leave isolated bait out | MS-pod:Sideboarding: the aggressor sides out reactive cards, the other side sides them in. Trap an overextended charger (MS-8L lesson 5) |
| Fast husk/relic decks | Put your own husks far apart so they need more rounds; take relics early and sit back | SotM:Who's the Beatdown, MS-pod:How to Playtest |

### 5.2 By Seeker (MS-seeker, 6 months)
For each target, the other Seekers with the best record against it, 15 or more games (win %, games). Where nothing reaches
15 games the small samples are marked. These are Seeker results, not list results.

| Target | Best records against it (15+ games) | Small samples |
|---|---|---|
| Sigrith | Kar-Mamok 57% (28), Thundersteps 54% (59), Morrida 50% (32) | |
| Auric | Polinore 68% (28), Thundersteps 67% (24), Sigrith 57% (28), Griza 54% (35) | Nar'Tak 82% (11) |
| Thundersteps | Polinore 60% (30), Morrida 59% (39), Londriel 52% (48) | |
| In'Gor | Thundersteps 64% (36), Sigrith 60% (30), Vorendal 50% (32), Polinore 50% (26) | |
| Vorendal | Auric 65% (23), Sigrith 56% (57), Morrida 54% (39) | |
| Morrida | In'Gor 60% (15), Kar-Mamok 55% (20), Londriel 53% (15) | Jonru 86% (7), Nar'Tak 75% (12) |
| Griza | Thundersteps 68% (34), Morrida 68% (34), Polinore 65% (31), In'Gor 59% (32) | Jonru 86% (7) |
| Mad Jonru | none with 15+ | In'Gor 86% (7), Polinore 80% (5), Londriel 63% (8) |
| Nar'Tak | none with 15+ | In'Gor 100% (7), Jonru 67% (12), Londriel 62% (13), Sigrith 67% (6) |
| Polinore | Morrida 63% (30), Sigrith 59% (37), Londriel 59% (22), Vorendal 51% (35) | |
| Londriel | In'Gor 59% (37), Vorendal 54% (37), Sigrith 53% (32), Griza 50% (24) | |
| Kar-Mamok | In'Gor 73% (22), Thundersteps 67% (18), Londriel 67% (15), Griza 64% (28) | Nar'Tak 78% (9) |

Matchup notes from the material: Thundersteps beats cheap swarms and Fallen and loses to Protection walls; Londriel and Polinore
traded results between September (Polinore 4-0) and October (Londriel 3-0), not settled (MS-meta-ON); Morrida is Polinore's worst
matchup (37%) (MS-pod:Polinore and In'Gor by the Numbers); Sigrith and Thundersteps are In'Gor's two worst records, and the video gives Sigrith's reason (high DEF and shield wall, so 3-power
swarm attacks graze) (same); Kar-Mamok is above 50% against only Sigrith and Morrida and level with Auric, so most plans
beat it.

### 5.3 By terrain (MS meta page, all Seekers, all time)
Starcast Halls 52% over 1011 games (37% of picks), Astarian Pathways 51% over 906, Deathshroud Mire 54% over 455, Noxious
Fleshgardens 49% over 365 (MS meta page, all time). MS-terrain's argument: terrain helps whoever stands on it, so pick
the piece you will use more than the opponent in most matchups, and do not hand a patient opponent the discounted
spells. Aggressive decks (Thundersteps, In'Gor) do better on Astarian (60% and 63%). Fleshgardens hurts non-flying units that
enter or start an activation there (3 damage once per activation, DB), which MS-guide:Thundersteps uses with knockback;
Morrida's best terrain record is also Fleshgardens, 70% over 27 games.
Place key terrain in a V so every deployment zone reaches it in a turn (MS-8L lesson 2).

## 6. Procedure: building a counter deck

Input: the player's list (names and counts) and their Seeker. Output: a legal list, a side deck of up to 7, a terrain, and
a three-line plan.

1. Parse and validate the target list. Resolve every name in DB. Report any unknown name and stop for it. Note rank
   counts, total cards, the Seeker if known. If the Seeker is not given, take the factions of the list and 4.0 to name
   candidates and ask.
2. Profile it (use `data/card_effect_tags.json` and DB; these are the same measures as 2.3):
   - units, share of the deck, cards at cost 1-2, cost 7+, mean unit cost, units with SPD 8 or more, units with a
     range, counters (Neutralizing Ward, Runefold Ward, Reversion, Expropriate, Resonant Guard), prevention (Ward of
     Valcaris, Shield of Andravos, Protection units), healing, area damage, direct damage, discard or echo denial,
     card draw, items.
   - Compare to the 22-list averages of 2.3. Heuristic thresholds taken from those ranges: a swarm shows 12 or more cards at 1-2
     echo (the maximum seen was 15) or 22 or more units; a spell deck shows 11 or fewer units; a control deck shows 5 or more swifts or
     3 or more counters (Londriel had 12 swifts and 6 counter-tagged cards); a ranged deck shows 8 or more units with a range;
     a carrier deck shows 4 or more units at cost 7+. These are our reading of the data, not a published rule.
3. Classify (one or two classes): aggro charge, swarm, combo, spell and range burn, ward control, denial grind, tempo
   reanimator, value graveyard, equipment (section 3). Name the target's win condition (what must go right for them)
   and their protection of it. Decide who is the beatdown by the indicators in section 3, as MS-pod:Sideboarding asks:
   who is the aggressor, which cards would you be thrilled to see in the opener, which main-deck cards would you hate
   to draw.
4. Pick the counter Seeker. Use 5.2 (Seeker records) together with the mechanism table of 5.1 and three checks:
   a. Evidence strength: prefer a record with 15 or more games; below that, say it is a hint.
   b. Does that Seeker have a list in either source? `ranked_decks.json` has all twelve (win rate over games; lower bound
      of the win-rate range, ties within 0.05 go to the list with more games); `community_decks.json` has six.
   c. Do the counter cards of 5.1 sit in that Seeker's factions (4.0)? A Seeker with the record but without the cards
      is a weak pick: record is partly the Seeker, partly the pilot.
   If two Seekers tie, take the one with the more tested list. State the evidence in one line.
5. Pick the base list: the Malediction Stats list if one exists and has a recorded result, else the GG list with the
   best win rate weighted by games; where they are the same list, use it once. Do not build a deck of your own from
   nothing when a tested list exists for that Seeker; where a Seeker has no tested list, say so and build from 4.x core
   cards.
6. Adapt: swap up to 7 cards (the size of a side deck, which is also how MS-pod:Sideboarding frames it; the recap
   uses "take out three, put in three"). For each swap say what it answers:
   - in: the answers of 5.1 for the target's class; the aggressor-or-reactive cards for the role decided in step 3.
   - out: cards that do nothing against the target (counters against a deck with no spells; Trial of Stone against
     Sigrith; Corpse Explosion against a deck that wants your deaths), a conditional card with no target, and the
     weakest copies of a core card before the one-ofs.
   - keep: the base list's unit count at or above half the deck, 16 to 20 units, and its curve (2.4).
7. Check legality and shape (section 1 checks 1 to 4) and the shape checks: size 30 unless the base list is larger on
   purpose (say why); rank copies; units at least half; at most about 3 cards at 7+; a way to see the plan early
   (2 to 3 copies of core pieces, a tutor such as Convoke or a draw if the Seeker has one); at least one answer for
   the target's key unit; not more than about one situational card per slot. If the list fails, fix it and
   re-check; do not return an illegal list.
8. Terrain: choose the piece the counter Seeker uses more than the target does; avoid giving a camping control deck the
   Starcast discount if the counter Seeker is aggressive (MS-terrain); hold Nature's Wrath-type cards for Starcast Halls.
9. State the plan in three lines for the player: (1) role and the target's win condition; (2) the cards in and out and
   the one card that answers their key piece; (3) the opener to keep or mulligan and the round 1 deployment.
   Say what the evidence is (sample sizes), and that none of it is an order.
10. If asked to play against it: a side deck of up to 7 for the player's own swaps, noted but not applied.

## 7. Procedure: improving the player's own deck after a test game

From the game record (units, spells, echo, mastery per round; if the record lacks something, say it is unknown):
1. One game is a story, not a result. Do not change a card after one game; play at least five before cutting
   (MS-pod:How to Playtest). A card that works 2 of 3 times, or only against a type of deck, is side-deck material,
   not a cut.
2. Find the one moment that decided it (MS-8L lesson 7): a lone relic-carrying Seeker charging into a prevention, a
   husk lost in round 1, a hand that could not deploy, a key unit with no answer left. Name the cause as one of:
   plan not found (consistency), plan found but too slow (efficiency), plan met a counter (power or matchup), or
   misplay (not a deck problem).
3. Check consistency first: cards held all game (dead cards: items with no unengaged unit, spells waiting for a
   condition, expensive Uniques in an opener), echo unspent at the end of rounds, rounds with fewer than 2 deployed
   units, mulligan decisions. Cut or cheapen what was held; add a second copy of what you wanted to see by turn 2-3
   (MS-pod:Why Your Deck Isn't Winning).
4. Then efficiency: against the curve of 2.4 and 2.3 (units 16 to 20, about 3 cards at 7+, a handful at 2-3). Sacrifice
   power before consistency or efficiency if a trade is forced.
5. Then matchup: was this the deck's bad matchup (4.x, 5.2)? If so decide whether it is a side-deck problem (swap up to
   7 cards for the Seeker met) rather than a main-deck change.
6. Output: at most three changes, each with the evidence ("held 3 games out of 3", "died to X every time"), the cards
   in and out, and what to watch next game. Re-run the legality checks. Keep the Seeker's plan: if a Seeker's whole
   plan lost, say that and suggest a different archetype from section 3 instead of a patch.

## 8. Open questions and gaps

Rules the texts do not settle:
- The sigils every Seeker bears. Only Auric is named (RB p26). The table in 4.0 is read from box decks and lists,
  not from card text. DB holds one faction per card and no faction for some cards a Seeker plays (Tragedy of Greed,
  Scout's Boots, Shadow Shroud, Hunter's Bow, Horned Helmet): whether "none" means "no sigil" or "not scraped" is open.
  Griza's and Kar-Mamok's own cards have no faction in DB.
- Deck size. GR s18 says 30 to 50 and MS-30 repeats it, but `docs/TODO.md` and the community test plan list "the
  deck size rule (30 to 50 cards) settled" as an open owner decision. Until it is settled the Workshop enforces 30 to 50.
- Whether the copy limit is per card name or per rank pool. The text says copies of a rank; the checker uses per name.
- Whether the Seeker counts toward the 30. GR s18 lists it apart from the deck; the lists in our data hold 30 deck cards.
- Round the deck runs out: 13 by our count (30 cards, 7 in hand, 2 a Refresh), 12 in MS-30. The difference is a counting
  convention; neither affects a recommendation.
- What "Heavy", "Spotter", "Reload" and similar skills do exactly in edge cases: use `rules <skill>` in the game
  view; this file does not restate them.

Evidence gaps:
- GG lists: win rates over 3 to 15 games, no opponent or event stated, dates from August to December 2026 (some before
  the reinforcement packs). Seven of the twelve GG lists have under 7 games. Auric, Londriel, Kar-Mamok, Griza and In'Gor lists
  have 3 to 4 games each.
- Seekers with thin material: Mad Jonru (72 games and 6 submitted decks on MS, one GG list over 6 games), Nar'Tak
  (101 games, 16 decks; the Malediction Stats guide prints no list, our test list was assembled from card names),
  Kar-Mamok (lowest records, one 4-game GG list), Auric (two competing archetypes, small GG sample).
- Malediction Stats pages show only the first five tournament lists per Seeker and only "best" and "worst"
  matchups (they cover all opponents in the cases above); chart values and per-card win rates were not readable. The
  Seeker page pool (tournament vs casual) is unspecified. Card names on lists were read from image alt text; the local INDEX.md of the copy
  flags the Auric and Griza lists of the September report as possibly shifted. Liena/Kar-Mamok is "Liena" in some of our
  files (code key `liena`).
- Our own measured games: the community-deck-plus-advice arm won 16 of 24 against the box deck (mean lead +3.98, interval
  -4.05 to +12.00); advice alone, two runs, gave 14 of 24 and then 5 of 22 after a fix round, no reliable effect
  (`docs/dev/community_content_test_plan.md`). The deck and the advice moved together, so the 24 games do not say which
  helped. The GG lists have no games yet; the night evals of 2026-12-28 will give the first results for them and the
  per-Seeker lines of 4.x do not carry "ours" figures for them.
- The scripted bot's box-deck rates (Polinore 82%, Sigrith 71%, Griza 29%, Auric 23%) measure how that bot plays the box
  decks, not the Seekers; the field spreads from 39% to 54% (`deck_profiles.md`).
- Claims quoted from podcasts come from auto-captions (names may be misspelled); the Jonru and Nar'Tak plans, and the
  Griza and Morrida plans, are the guides' digests in DECKS_COMMUNITY.md, not independent checks.
- Not read: tournament result sites, Reddit, BoardGameGeek, other creators' channels (the first survey of public sources in
  the community test plan lists them as unchecked).
