# Deck profiles: what each standard Seeker deck is good at

Written 2026-11-18 for the learned policy (`docs/progress/learned_policy.md`). Three layers: numbers computed from the
cards, a hand rating (DRAFT, for the owner to correct), and measured results (public and our own).

## 1. Computed from the standard deck (`scripts/policy/study6.py`, `profile`)

| Seeker | Units | Mean unit cost | Ranged share | Mean speed | Fliers | Healing cards | Prevention cards | Damage spells | Counters | Spells | Seeker hp / def / range |
|---|---|---|---|---|---|---|---|---|---|---|---|
| Auric | 14 | 4.64 | 0.00 | 5.00 | 0 | 1 | 2 | 0 | 0 | 11 | 20 / 13 / 0 |
| Griza | 15 | 4.87 | 0.00 | 5.53 | 0 | 9 | 0 | 7 | 0 | 10 | 14 / 16 / 0 |
| In'Gor | 15 | 5.20 | 0.33 | 6.80 | 1 | 4 | 0 | 6 | 0 | 15 | 16 / 12 / 6 |
| Kar-Mamok (`liena`) | 15 | 4.67 | 0.60 | 5.13 | 0 | 0 | 0 | 5 | 0 | 10 | 14 / 12 / 0 |
| Londriel | 14 | 5.29 | 0.57 | 6.36 | 0 | 4 | 5 | 2 | 5 | 16 | 16 / 14 / 8 |
| Morrida | 15 | 3.53 | 0.20 | 5.87 | 4 | 0 | 3 | 3 | 2 | 14 | 14 / 13 / 8 |
| Polinore | 14 | 4.36 | 0.57 | 6.14 | 3 | 0 | 5 | 6 | 3 | 14 | 14 / 13 / 12 |
| Sigrith | 15 | 4.73 | 0.40 | 5.73 | 1 | 7 | 8 | 5 | 0 | 12 | 18 / 15 / 0 |
| Thundersteps | 16 | 4.44 | 0.12 | 5.88 | 0 | 4 | 0 | 3 | 0 | 13 | 20 / 12 / 0 |
| Vorendal | 15 | 3.73 | 0.40 | 5.80 | 0 | 3 | 5 | 10 | 0 | 13 | 18 / 13 / 0 |

The healing, prevention, damage, counter and draw counts are keyword matches on card text and skill names: crude.
Counters read 0 for decks whose answers are worded differently.

## 1b. What the cards do (2026-11-18, `data/card_effect_tags.json`, `scripts/policy/deck_tags.py`)

All 147 unique cards of the ten decks were read and tagged by effect (19 tags; each tag keeps the card or skill text that justifies it; 22 judgement calls are listed under `doubts` in the JSON). Counts are cards carrying the tag, copies counted. They count cards, not strength: Morrida's defence figure is mostly Persist and Phasing on cheap units.

## Effect tags per deck (cards carrying the tag, copies counted)

| deck | damage_direct | damage_area | attack_buff | defence_buff | heal | reposition_own | reposition_enemy | control_enemy | free_move | free_action | hex_debuff | card_advantage | echo_advantage | counter | summon | objective | mobility_trait | ranged_trait | retaliation_trait |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| auric | 0 | 0 | 14 | 3 | 1 | 0 | 5 | 0 | 4 | 12 | 0 | 7 | 10 | 0 | 0 | 0 | 0 | 0 | 1 |
| griza | 5 | 5 | 1 | 9 | 11 | 0 | 0 | 2 | 2 | 6 | 0 | 6 | 3 | 2 | 2 | 0 | 2 | 0 | 3 |
| ingor | 12 | 9 | 2 | 0 | 6 | 0 | 3 | 1 | 6 | 6 | 0 | 3 | 7 | 0 | 0 | 3 | 3 | 6 | 0 |
| liena | 3 | 3 | 4 | 1 | 0 | 3 | 0 | 2 | 0 | 10 | 0 | 5 | 6 | 0 | 1 | 0 | 3 | 9 | 0 |
| londriel | 0 | 0 | 8 | 6 | 6 | 0 | 0 | 0 | 3 | 0 | 0 | 3 | 6 | 5 | 0 | 0 | 0 | 9 | 4 |
| morrida | 3 | 2 | 10 | 15 | 4 | 2 | 2 | 2 | 2 | 0 | 2 | 4 | 4 | 2 | 2 | 0 | 4 | 4 | 0 |
| polinore | 6 | 3 | 3 | 5 | 0 | 1 | 4 | 0 | 3 | 1 | 0 | 1 | 4 | 3 | 0 | 0 | 3 | 11 | 0 |
| sigrith | 0 | 0 | 8 | 12 | 8 | 0 | 0 | 0 | 2 | 6 | 0 | 1 | 3 | 0 | 3 | 0 | 1 | 6 | 4 |
| thundersteps | 2 | 0 | 17 | 0 | 4 | 0 | 5 | 0 | 3 | 5 | 0 | 3 | 3 | 2 | 0 | 0 | 3 | 2 | 0 |
| vorendal | 8 | 4 | 16 | 13 | 3 | 0 | 0 | 3 | 2 | 2 | 1 | 1 | 3 | 0 | 0 | 0 | 2 | 6 | 0 |

## Cards per type

| deck | attachment | channel | legacy | seeker | swift | unit |
|---|---|---|---|---|---|---|
| auric | 5 | 10 | 1 | 1 | 1 | 14 |
| griza | 5 | 5 | 1 | 1 | 5 | 15 |
| ingor | 0 | 15 | 1 | 1 | 0 | 15 |
| liena | 5 | 8 | 1 | 1 | 2 | 15 |
| londriel | 0 | 7 | 1 | 1 | 9 | 14 |
| morrida | 1 | 8 | 1 | 1 | 6 | 15 |
| polinore | 2 | 11 | 1 | 1 | 3 | 14 |
| sigrith | 3 | 8 | 1 | 1 | 4 | 15 |
| thundersteps | 1 | 11 | 1 | 1 | 2 | 16 |
| vorendal | 2 | 8 | 1 | 1 | 5 | 15 |

## Most distinctive tags (count minus ten-deck mean)

- auric: free_action (+7.2), attack_buff (+5.7), echo_advantage (+5.1), card_advantage (+3.6), reposition_enemy (+3.1)
- griza: heal (+6.7), card_advantage (+2.6), defence_buff (+2.6), damage_area (+2.4), retaliation_trait (+1.8)
- ingor: damage_direct (+8.1), damage_area (+6.4), free_move (+3.3), objective (+2.7), echo_advantage (+2.1)
- liena: free_action (+5.2), ranged_trait (+3.7), reposition_own (+2.4), card_advantage (+1.6), echo_advantage (+1.1)
- londriel: ranged_trait (+3.7), counter (+3.6), retaliation_trait (+2.8), heal (+1.7), echo_advantage (+1.1)
- morrida: defence_buff (+8.6), mobility_trait (+1.9), hex_debuff (+1.7), attack_buff (+1.7), reposition_own (+1.4)
- polinore: ranged_trait (+5.7), damage_direct (+2.1), reposition_enemy (+2.1), counter (+1.6), mobility_trait (+0.9)
- sigrith: defence_buff (+5.6), heal (+3.7), retaliation_trait (+2.8), summon (+2.2), free_action (+1.2)
- thundersteps: attack_buff (+8.7), reposition_enemy (+3.1), mobility_trait (+0.9), counter (+0.6), free_move (+0.3)
- vorendal: attack_buff (+7.7), defence_buff (+6.6), damage_direct (+4.1), control_enemy (+2.0), damage_area (+1.4)

## 2. Hand rating, 1 to 5 (DRAFT from the numbers above; the owner corrects)

| Seeker | Aggression | Ranged | Mobility | Sustain and defence | Spell control |
|---|---|---|---|---|---|
| Auric | 4 | 1 | 2 | 2 | 1 |
| Griza | 3 | 1 | 3 | 4 | 3 |
| In'Gor | 4 | 3 | 5 | 3 | 3 |
| Kar-Mamok | 3 | 4 | 2 | 1 | 2 |
| Londriel | 2 | 4 | 4 | 4 | 5 |
| Morrida | 4 | 2 | 5 | 2 | 3 |
| Polinore | 3 | 5 | 4 | 3 | 4 |
| Sigrith | 2 | 3 | 3 | 5 | 2 |
| Thundersteps | 5 | 1 | 4 | 3 | 1 |
| Vorendal | 3 | 3 | 3 | 3 | 4 |

Axes are a first guess. Candidates the owner named: tempo, control, hexing, arcane, defensive, tactical.

## 3. Measured

| Seeker | Humans, competitive: win rate (meta share) | Our bot's seat, code key `hard` (today's Normal): win rate |
|---|---|---|
| Thundersteps | 54 % (12 %) | 61 % |
| In'Gor | 54 % (9 %) | 61 % |
| Morrida | 54 % (9 %) | 64 % |
| Polinore | 53 % (10 %) | 82 % |
| Sigrith | 52 % (11 %) | 71 % |
| Londriel | 51 % (9 %) | 50 % |
| Vorendal | 50 % (14 %) | 47 % |
| Griza | 45 % (11 %) | 29 % |
| Auric | 43 % (7 %) | 23 % |
| Kar-Mamok | 39 % (7 %) | 40 % |

- **Humans:** maledictionstats.app, "Competitive", all time, 1,224 matches, read 2026-11-18. Players build their own
  lists, so this is the Seeker, not the standard deck. The site also lists Mad Jonru (60 %) and Nar'Tak (33 %) at
  1 % of the meta or less; neither is in the mod's ten. Its own note says casual data is subjective and the picture
  is still forming. Terrain win rates there: Starcast Halls 53 %, Deathshroud Mire 53 %, Astarian Pathways 50 %,
  Noxious Fleshgardens 49 %. It also gives per-Seeker matchups (for example Vorendal against Sigrith 41 % in 46
  games, against Kar-Mamok 61 % in 36).
- **Bot:** 2,389 hard seats in decided games of batches 010, 011, 012 and 020, standard decks, with 15 to 30 % random
  choices on both seats (`docs/progress/learned_policy.md`).
- **Reading:** the order agrees (the same three at the bottom, Polinore and Sigrith near the top), but humans span
  39 to 54 % and the bot 23 to 82 %. The bot plays its good decks much better and Griza and Auric much worse than the
  field does; those two are the all-melee decks.
- Other public material: no official playstyle or difficulty tags. The official Play Network deck page ranks lists on
  6 to 12 matches each. The Adepticon 2026 write-up calls the winning Sigrith list a "resilient defensive core built
  on healing and prevention" and the second-placed Londriel list 10 units with card cycling.

## Hidden information

A seat's own profile is its own deck. The opponent's exact list is hidden: use its Seeker's standard profile and the
cards it has revealed. In the harness and the console both are the standard decks, so the two coincide there.
