# Polinore (Normal bot, code key `hard`) as observed vs Griza, 20 games (11 Polinore wins, 9 Griza wins)

Griza was played by Hard (Claude pilots through the connector); "the agent" below is that Griza.

Folders: b2 = base2_pol_sN, st = strat_pol_sN. Line = line in agent_trail.jsonl. Counts come from the records the agent saw; unit ids are sometimes reused and "carrier" is read from the RELIC tag, so treat small differences as possible. Mastery deltas in a record can mix several events; I say so where it matters.

## What decided the 11 wins

Mastery here is mostly kills plus relic claims at the end phase (10 each). A relic carrier's death also costs its owner 10.

1. **Kill a Griza relic carrier, then keep pressing (11 of 11 wins; a visible -10 for Griza in 7: b2 s2, s5, s7; st s2, s5, s8, s10).** Shape: chip with a spell (Liastrum Discharge or Twin Flames), then several units attack the same wounded carrier, and the Seeker finishes.
   - b2_s7 line 79: Conclave Scholar and Momentum Weaver attack Epher four times (hits 3, 1, 2, crit 6); mastery you 23->13, enemy 23->30.
   - b2_s2 line 143: "Polinore, Prime Archivist vs Disgraced Kinship ... 24 vs def=11 -> crit_hit, rolled damage 8"; you 34->24. Line 160 kills Tragedy of Greed (carrier) too; you 24->14.
   - st_s5 line 54: Discharge on M1, Liastrum Stride, then a Seeker crit for 9 on Tragedy of Greed (carrier) in R2; line 61 you 20->10.
2. **Grind down cheap Griza units by focus fire (all 11).** Griza lost 62 units in the wins (5.6 per game) against 31 in the losses (3.4). Units worth 3 to 8 each; Essence Binder kills seen b2 s3 (87, 93), st s8 (90).
3. **Kill the Griza Seeker (2 wins, +10 each).** st_s7 lines 91-92: Conclave Scholar replays Twin Flames from the discard ("runefold_pick -> plays from its discard Twin Flames"), Griza at 2 hp dies; enemy 35->45, win in R5. st_s5 lines 169-178 (R7): Seeker 6+5, Shieldmage 4+3, Devourer; enemy 34->49.
4. **The end-phase relic claim itself (3 wins: b2 s3, s5, s8).** b2_s8 line 153: "Blue (enemy) claims Tempest Scepter with Akhenzan Shieldmage: +10 (now 42)" against Griza's 40. b2_s5 line 146-148: Griza at 40 carried relics, its carrier M1 fell (-10 to 30), Gargoyle claimed "Everlasting Heart" for 42. b2_s3 lines 127, 136 (R6): two claims, 26 to 49.
5. **A long grind in one game** (st_s10, R9): two claims plus two carrier kills in the last round, 35->58 (line 192-196).

Spell volume tracks results: Polinore cast 8.8 spells per win and 5.1 per loss. In games with 8 or more spells it won 10 of 13; with fewer, 1 of 7. Spell sources: Liastrum Discharge, Stride, Twin Flames, many replayed with Runefold Acquisition (3.6 per win, 1.8 per loss), e.g. b2_s2 line 128: "banishes Liastrum Discharge ... plays from its discard", then Molech's Augury reveals Hunter's Bow. Stride gives free moves so cheap melee units charge (st_s7 line 86, 99). Dual Spell seen once (st_s8 line 122: Twin Flames and Discharge in one Seeker activation). Neutralizing Ward cancelled Dilemma of Fate twice (st_s2 154, st_s4 101).

## Timing

By the round the game ended: R5 two wins, R6 four, R7 four, R9 one. Carrier kills of Griza fell in R6 (6 of 15), R7 (2), R5 (2), R4 (2), R9 (2), R2 (1). Early carrier kills decided three games (b2_s7 R4, b2_s5 R4, st_s5 R2). Both Polinore Seeker kills of Griza came in R5 and R7. Polinore always had at least 10 after R1 (it claims first; 7 of 20 had 20).

## The 9 losses: what failed, and what Griza did

Polinore failures:
- Its relic carriers were cheap units that Griza killed: 8 carriers lost in 6 of 9 Griza wins. b2_s1 R4 (lines 90, 103) lost two carriers, enemy 20->10->0. Also st_s4 (86), st_s6 (57), st_s3 (201), b2_s6 (60).
- Seeker exposed: killed in 5 of 9 Griza wins (b2 s1 R5, s4 R5; st s3 R6, s4 R3, s9 R4), each +10 for Griza, against 2 of 11 Polinore wins.
- Low spell output (under 8 spells in 6 of the 9 losses' games).
- It claims Everlasting Heart often (10 of 51 recorded claims), which pays Griza +2 to +6 when the carrier dies (b2_s2 60 +6, st_s3 201 +3, b2_s8 139 +4).

Griza strengths shown (the baseline mostly shows weaknesses, so these are partial):
- Carriers stayed alive: 3 Griza carriers lost in the 9 wins (2 games) against 15 in the 11 Polinore wins.
- Killing Polinore carriers: 8 (above).
- Seeker kills with Griza's own attack, Spirit Master (b2_s1 112) and Last Wail granted attacks (st_s9 83, st_s3 193-194): 5 of 9.
- Onslaught, 3 attacks, on weak Polinore units (b2_s1 104).
- Jinx forced about 30 discards, 9 of them Wards (Neutralizing 7, Runefold 2).
- Early relic claims: Griza reached 30 by R2-R3 in st_s1, st_s4.

## Caveats: what the bot did not do (card texts suggest a human would)

- Amblis Transposition (4 echo): only used as a bid card; no cast in 20 games.
- Demanifest (6 echo, sends an enemy carrier home and takes 10 off its owner): bid card only; the single ambiguous line is st_s4 78 ("relic spelleater Demanifest"). It never visibly removed a Griza carrier with it.
- Wards: Runefold Ward never played; 9 Wards were discarded to Jinx unplayed.
- Discharge's 4-damage rider (needs a hit first): none of 56 recorded Discharge damage lines on Griza units shows 4 or more (7 at 1, 31 at 2, 18 at 3). It casts the spell before it attacks, so the hit-first order was not seen.
- Dual Spell once; Momentum Weaver push/pull used only a few times (b2_s2 160 push 2; b2_s5 141 pull 1), never visibly to pull a carrier or push one off a husk.
- Seeker averaged 5.6 attacks per win, 3.4 per loss; it stays back when behind.
- Griza's weak points not exploited: cheap carriers left forward, no Seeker protection when Griza's Spirit units can reach.

## Added from run 3 (20 more games, 2026-12-19)

Polinore won 12 of 20. Level with Griza through round 4, ahead from round 5 in both arms.

- **Forced movement breaks husk denial.** A 1" knockback pushed Griza off the husk she denied, twice in one game,
  and the husk was claimed each time. Pull dragged Epher, and later Griza, into the middle of its units.
- **Reach after a move leaves no safe square.** Range 15 on the Seeker (18 with Tempest Scepter), 21 or more
  after a move; Shieldmages at 8 and Momentum Weavers at 10 behind it.
- **Damage without a roll finishes low carriers wherever they stand:** Twin Flames and Liastrum Discharge,
  replayed through Runefold.
- **Husks made late go to it.** At 39 to 35 it claimed three husks in one End Phase, two of them made that round
  by Griza's own unit falling and by a Pact of Demise trade.
- **At a tie near 40 any defeat decides.** At 38 all it killed a newly deployed 3-cost unit and moved out of reach.
- Its Seeker still dies when a Spirit is deployed engaged with it: two Spirit Master attacks through that Spirit
  killed Polinore in two games.

