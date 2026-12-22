# Londriel community research (read 2026-12-21)

All statistics were read on 2026-12-21 from public pages of maledictionstats.app. The site is a JS app, so plain fetch returns only the title; I used the Chrome browser tool in a new tab (no login, no cookie or terms banner accepted; the tab is closed). The page shows two toggles, "Data Source: Competitive / Casual", and a time window (All Time / 12 / 6 / 3 Months). I changed none of them, and the page text does not say which was active. The sentence on the page says "in the last 6 months", the same wording as for Griza; the project began in July 2026, so the 6-month window is probably the whole data set. Treat the pool as unspecified. The site's own caveat (https://www.maledictionstats.app/data-sources, read for the Griza notes on 2026-12-18): fewer than 1,000 games were recorded when written; tournament data is the reliable part, casual data only reinforces it.

## BRIEF CORRECTIONS (read first)
- **Liena has no data.** The site lists 12 Seekers (no Liena) and Londriel's matchup table has 11 opponents without her. The brief's ten mod Seekers therefore give eight usable opponents (Sigrith, Auric, Thundersteps, In'Gor, Vorendal, Morrida, Polinore, Griza); Londriel is the mirror and is not listed, Liena is absent. Best/worst below are among those eight.
- **Londriel is not a pure single-faction deck in competitive play.** Her Seeker card is Conclave of the Spheres, but every tournament list I read runs a large block of Order of the Shattered Throne cards (Valcarist Priest x3 in all of them, Brighthold Custodian, Truestone Exemplar, Herald of Salvation, Ward of Valcaris, Shield of Andravos). Our DECKS.md key cards mix both too (Priest), so this is consistent, but "Conclave deck" would be an incomplete description.
- **The standard deck's key-card list differs from what wins** (Warden's Lancer x3 and Liastrum Stride x3 appear in none of the seven tournament lists I read). See the discrepancies section.
- The deck is a **control / ward deck, not a ranged-damage deck.** DECKS.md's tag line ("good at ranged units, boosting attacks") describes the card pool by tags; the winning lists and the publisher's overview both describe defence, counter-spells, healing and echo.
- Our scripted bot's seat rate (code key `hard`, today's Normal; `deck_profiles.md`) for Londriel (50%) is close to the site figure (52% over 286 games). No gap to explain.
- Not in the brief but worth knowing: the stats site's own writers treated Londriel as a September flop that recovered in October (32% to 57-61%), so a "she is weak" prior from older material is out of date.

## (a) STATISTICS (source: https://www.maledictionstats.app/seekers/londriel, /decks?seeker=londriel, read 2026-12-21)
Overall: win rate **52%** over **286 games**, meta share **9%** (5th most played of 12; fair share 8.3%). Mastery per win 44.19, per loss 15.45. Relics per win 2.57, per loss 1.00.

Matchups (Londriel's win rate, games). The page shows them as "best" and "worst" cards; together they cover all 11 opponents.
- vs Mad Jonru 67% (6, too few); vs Kar-Mamok 67% (15); vs Nar'Tak 64% (11)
- vs **Auric 59% (22)**; vs Polinore 57% (21); vs Countess Morrida 53% (15); vs Thundersteps 51% (49); vs Griza 50% (24)
- vs Sigrith 48% (33); vs Vorendal 46% (39); vs **In'Gor 43% (37)**
A win rate at n=20-40 carries roughly 8-11 points of standard error, so every gap in this table between 43% and 59% is within noise except as a direction: she is near 50% against everything common and the tails are small samples. Thundersteps (49 games, 51%) is the best-measured matchup.

**Best and worst among Seekers in our mod, with games:**
- BEST: Auric 59% over 22 games (next: Polinore 57% over 21). Both samples are thin; Auric is also the weakest Seeker in the scripted bot's figures (23%) and 42% on the stats site, so the direction is plausible but not firm.
- WORST: In'Gor 43% over 37 games (next: Vorendal 46% over 39, Sigrith 48% over 33). Three-way tie within noise; In'Gor is the lowest and has the larger sample.
- Context from the scripted bot's seat rates: In'Gor 61% and Sigrith 71% as seat win rates are consistent with Londriel being at or below 50% against them; Vorendal at 47% is middling.

Terrain: Starcast Halls 57% (174 games); Astarian Pathways 55% (20); Noxious Fleshgardens 44% (36); Deathshroud Mire 40% (5, too few). Starcast Halls vs Fleshgardens is a 13-point gap on 174 vs 36 games, borderline.

Going first/second: NOT published. Win-rate and meta-share trend charts exist (4-week average) but the plotted values are not readable as text; I did not guess them. Per-card win rates: NOT published (only inclusion rates).

Top tournament Londriel lists shown on the page (8; I read 7): 3-0 II Juegos de los Eternos (13 Dec 2026); 3-0 Tournament at The Forge (12 Dec, 32 cards); 4-1 Veloma Grand Championship (7 Nov); 3-0 Malediction Scotland (10 Oct, 31 cards); 3-0 Trials of the Everlasting August (29 Aug); 4-0 GenCon 2026 Official 1v1 Tournament (1 Aug); 3-1 Lone Star Open (1 Aug) twice (the second Lone Star list was not opened).

### Tournament lists (counts read from the page; card names are in image alt text, the number follows each card)
The common skeleton (II Juegos, Veloma, Trials August, GenCon are near-identical, 30 cards):
- Units (10-12): Valcarist Priest x3, Akhenzan Shieldmage x2, Truestone Exemplar x2, Gateway Guardian x1, Herald of Salvation x1, plus Brighthold Custodian x1 (or Armored Revenant x3 in the Dec 13 list, which also has Truestone x2 and no Custodian).
- Swift (10-11): Resonant Guard x2, Reversion x2, Ward of Valcaris x2, Neutralizing Ward x2 (x1 in the Dec 13 list), Runefold Ward x1, Shield of Andravos x1, Echo of Sarstan x1 (Dec 13 list: Enforce Balance x1 instead).
- Channel (7-9): Rewrite Destiny x3, Telekinesis x2, Convoke x1, Demanifest x1, Duplicate x1, Rites of Healing x1 (Veloma and Dec 13: Liastrum Decimation x1 instead of Convoke).
- Variants: The Forge (32 cards) runs Brighthold Custodian x3, Rush of Salvation x1, Telekinesis x2, Convoke x1. Scotland (31) is the unit-heavy outlier: 15 units (Custodian x3, Knight of Astaris x3, Priest x3, Gilded Sentries x2, Revalis Penitent x2, Herald, Siro) with Rush of Salvation x2 and Rewrite Destiny x3 as the only channel. Lone Star (3-1) is the spell-light build: Convoke x2, Demanifest, Rites of Healing, Ring of Vitality, Sacred Prayerbook, Epher.
- Sideboards (common): Shifting Winds x2, Citadel Crossbowman x2-3, Rogarth the Breaker, Healing Light x3, Telekinesis, Rush of Salvation x2, Demand Confession x2.
- Not in any list I read: Liastrum Stride, Warden's Lancer, Death Undone, Conclave attackers (Conclave Artillerist, Virtahn Battlecaster, Momentum Weaver).
- GenCon and Trials August lists are identical including the sideboard, probably the same deck entered twice. Do not count them as two independent samples.

### Card inclusion
Two tables on https://www.maledictionstats.app/decks?seeker=londriel. The first covers "30 decks" (which 30 is not stated; it behaves like the tournament-type subset), the second "Based on 113 decks" (all submitted).

30-deck table, inclusion rate (average copies): Runefold Ward 100% (1); Resonant Guard 93% (2); Valcarist Priest 90% (3); Ward of Valcaris 87% (2); Neutralizing Ward 80% (2); Telekinesis 73% (1.9); Reversion 70% (2); Herald of Salvation 70% (1); Shield of Andravos 70% (1); Gateway Guardian 63% (1); Rites of Healing 63% (1); Demanifest 60% (1); Rewrite Destiny 57% (3); Akhenzan Shieldmage 50% (1.9); Brighthold Custodian 50% (2.5); Warden's Lancer 43% (2.4); Echo of Sarstan 43% (1); Duplicate 43% (1); Rogarth 40% (1); Rush of Salvation 37% (1.9); Liastrum Stride 37% (2.2); Athan 33% (1); Momentum Weaver 30% (2); Truestone Exemplar 30% (2); Valorous Command 30% (2); Rippling Potential 27% (1); Liastrum Decimation 23% (1); Convoke 20% (1.5); Conclave Artillerist 20% (3); Virtahn Battlecaster 20% (2); Twin Flames 20% (2.2); Liastrum Discharge 17% (2.4).

113-deck table: Neutralizing Ward 89%; Runefold Ward 88%; Resonant Guard 87%; Valcarist Priest 86%; Ward of Valcaris 85%; Reversion 82%; Gateway Guardian 77%; Shield of Andravos 75%; Rewrite Destiny 64%; Telekinesis 61%; Rites of Healing 58%; Herald of Salvation 56%; Akhenzan Shieldmage 55%; Demanifest 55%; Brighthold Custodian 45%; Truestone Exemplar 45%; Shifting Winds 41%; Warden's Lancer 41%; Echo of Sarstan 39%; Duplicate 37%; Liastrum Stride 35%; Athan 34%; Liastrum Decimation 32%; Rogarth 27%; Spellbound Gargoyle 24%; Citadel Crossbowman 23%; Knight of Astaris 23%; Warfront Commander 23%; Conclave Artillerist 22%; Siro 22%; Convoke 20%; Triumvirate Liturgy 20%. (Lower rows, down to 1%, were not transcribed.) The newest cards (Helena Bane of the Striga 12%, Striga Hunter 9%, Experiment 2 Alekia 8%, For Hate's Sake 7%) are flagged "New" by the site.

Site-wide articles, read 2026-12-21:
- September meta report (https://www.maledictionstats.app/archive/malediction-stats-meta-report-september-2026): Londriel went 8-17-1 (32%), last of all Seekers, and lost all four games against Polinore; the author warns against reading this as "Londriel is bad". Liastrum Accumulator and Crackling Trap together appeared in three lists (a Kar-Mamok, a Polinore and a Londriel list) that went 7-2 combined.
- October/November report (https://www.maledictionstats.app/archive/malediction-stats-meta-report-october-november-2026, 288 games, author says do not read as fact): Londriel rose from 32% to 57% in tournaments (+25 points, the biggest mover) and to the best combined (tournament + casual) rate of the month, 61%; she went 13-10 in tournaments and 15-8 in casual games in October, and turned the Polinore matchup to 3-0 after 0-4 in September. A 3-0 win at the Scotland event beat In'Gor and then Polinore twice.
- Convoke article (https://www.maledictionstats.app/archive/convoke-the-illegal-fourth-copy-nobodys-playing, read 2026-12-21): says Londriel plays Convoke as insurance; her opening hand wants a Valcarist Priest, or a way to fetch one as early as possible (echo from Pray early). Brighthold Custodian is called good in her list.

## (b) WHAT COMMUNITY / PUBLISHER SOURCES SAY
1. Publisher overview (https://malediction.gg/?p=8547, read 2026-12-21): game plan is to deploy threats, protect them from attacks and spells, and use magic as a defence that magic does not easily break. She wins a long game through individual trades, gaining echo, ordering the deck and keeping answers in hand. The legacy pulls order out of chaos (the opposite of how liastrum usually behaves). Tips: swift spells are strong because they work regardless of unit count and need specific counters. Order and Conclave both rely on strong elite units; be patient, take calculated risks, pair protection with healing. Pitfalls named: elite decks can be overwhelmed by activation counts or the loss of key units, so remove weak units to close the activation gap and protect strong ones; opponents can bait, forcing you to waste a resource or let lesser threats through.
2. Adepticon report (https://malediction.gg/?p=12600, read 2026-12-21; 2026-04-17): a strong player took 2nd place with Londriel, his signature warband refined over time, running only 10 units and cycling the deck with Convoke, Duplicate and Rewrite Destiny for a steady, controlled board. Nothing on matchups.
3. Stats-site meta reports above (Sept/Oct-Nov): the analyst's reading is that her bad September was variance plus a Polinore wall that disappeared in October; she is a tournament-capable deck.
4. Video: "Thundersteps Falls, Londriel Rises | October Meta" (https://youtu.be/Q4g67XJ_rB0, 20 Nov 2026), a YouTube page title was readable ("Malediction October Meta Review: Londriel Is Back"); the description and content were not readable and I did not watch it.
5. Nothing found on BoardGameGeek or Reddit (not fetchable in earlier research on Griza, same tools; not retried), and web search found no Londriel strategy threads. The stats site's archive has no Londriel guide (the archive list ends in a Jonru guide, a Thundersteps guide, and general articles); "8 Lessons From 100 Games" and "Why 30 Cards Is Always the Right Number" were not read for Londriel content.

## (c) HOW THE DECK WINS AND LOSES (synthesis; sources are the lists, the publisher page and the stats data, the reading is mine)
Wins:
1. **Counter-spell and prevention wall.** Nearly every list runs 10-11 swifts that cancel or prevent: Runefold Ward (cancel a spell), Neutralizing Ward (cancel a channel), Reversion (cancel a spell, it returns to the owner's hand at the end of the activation), Ward of Valcaris (prevent 5), Shield of Andravos (prevent 10), Resonant Guard (prevent up to the number of spells in your discard pile, and gain that much echo). The opponent's best action is answered at near parity of echo, and the Resonant Guard echo gain pays for the next answer.
2. **The legacy turns every answer into card selection and echo.** Warding Insight: when a spell you play prevents, cancels or redirects, look at the top card and keep it on top or bottom. Ark's Vision: whenever you look at cards from the top, you may reveal one; a spell is drawn, anything else stays on top and gives 2 echo. Rewrite Destiny (look at top two, reorder or bottom) is the active trigger and is a 3-of in every list. So each ward cast replaces itself or pays 2 echo. (All three texts confirmed in cards.lua; engine handling not confirmed here.)
3. **Protection frontline of elites.** Gateway Guardian (Protection 2, Resistance, Spell Immunity), Truestone Exemplar (Protection 2, Ironclad 2, Shield Wall), Akhenzan Shieldmage (Protection, Resistance) and Herald of Salvation (Protection 3, Martyr's Blessing 5) absorb damage for nearby allies; Valcarist Priest heals 2 per ally per activation and, with Pray, turns nearby allies into echo (1 per ally within 6", up to 3). Healing and absorbing keep the few big units alive, which is the publisher's plan against activation count.
4. **Consistency and attrition tools.** Convoke (2 echo, fetch any basic unit, most often Priest), Duplicate (5, a free copy of an ally you own, deployed nearby it), Demanifest (6, return a non-Seeker unit to hand: rescues a damaged elite or re-uses a deploy trigger), Rites of Healing (heal 10, or 5 on three units), Telekinesis (move a unit up to 5"). Win by trades and a longer game, not a fast clock; Liastrum Decimation (X damage, X+2 if X is 6 or more) is the occasional finisher.
5. Echo of Sarstan (swift): as an ally would suffer attack damage, fetch a basic or elite spell and cast it free. From the card ranks, that can fetch Neutralizing Ward, Ward of Valcaris, Resonant Guard, Reversion (all elite) but not Runefold Ward or Shield of Andravos (unique).

Loses (inferred from the matchup table, the publisher pitfalls and the one deck-building tell):
- Low-spell or non-spell pressure, where Runefold, Neutralizing and Reversion have nothing to cancel, and attrition through unit count: the three worst matchups (In'Gor 43%, Vorendal 46%, Sigrith 48%) are melee-heavy / unit-heavy decks. This is my reading; none of the sources states it.
- Being baited into wasting a counter or a prevention on a minor threat (publisher page).
- Activation-count disadvantage: ten-unit lists have few activations, and losing a Protection unit costs the whole shell (publisher page).
- Early game without a Priest or the echo to cast the wards (the Convoke article points at the opening hand).
- September: Polinore (0-4); October: 3-0. The Polinore matchup is open on the data; with 21 games at 57% overall it is not a loss.

## (d) DISCREPANCIES vs DECKS.md (listed, not resolved)
Note DECKS.md names only key cards and not the full 30; whether the standard 30 contains the missing cards is for the repo owner to check.
1. **Warden's Lancer x3** (key card, Riposte + Spell Strike): inclusion 41-43%, average 2.4 copies; in none of the seven tournament lists read. Top lists run no Conclave attackers at all.
2. **Liastrum Stride x3** (key card): inclusion 35-37%, average 2.2; in none of the seven lists read. Top lists use Telekinesis x2 (positional channel) instead.
3. **Valcarist Priest x3** (key card): matches (90%, avg 3, in all seven lists). **Rewrite Destiny x3**: matches (57-64%, in all seven lists but the Lone Star one, which had none, and in 3 copies elsewhere). **Reversion x2**: matches (70-82%, x2 in all seven lists).
4. **Core of the winning lists that DECKS.md does not name**: Resonant Guard x2 (listed only as a combo piece; 87-93%), Ward of Valcaris x2, Neutralizing Ward x2, Runefold Ward x1, Shield of Andravos x1, Gateway Guardian, Akhenzan Shieldmage, Truestone Exemplar, Herald of Salvation, Telekinesis x2, Demanifest, Duplicate, Rites of Healing. The deck's identity is the ward/prevention shell plus protection elites.
5. **Death Undone** (listed as a combo in DECKS.md and marked "unverified"): not in any tournament list I read; in the lower rows of the 113-deck table it was not visible in the part I transcribed (rows under 20% were not fully read). Treat it as a rare card and say so in the guide.
6. Shape: standard is 14 unit / 9 swift / 7 channel; tournament lists run 10-12 units (15 in one), 10-13 swifts, 3-9 channels. Close except for the unit-heavy Scotland list and the channel-light one.
7. Faction: see the corrections; her competitive lists lean on Order cards.

## Combos checked against cards.lua
Confirmed from card text (strings in lua/cards.lua), engine behaviour not tested here:
- Warding Insight + Ark's Vision chain (above). Any of Reversion, Runefold, Neutralizing, Ward of Valcaris, Shield of Andravos, Resonant Guard or Shifting Winds when it prevents / cancels / redirects looks at the top card. "Cancels" for Neutralizing Ward and the Runefold/Reversion pair is in the card text; "prevents" for Ward, Shield and Guard likewise.
- Rewrite Destiny (2 echo) into Ark's Vision: reveals one of the top two; spell is drawn, otherwise on top and +2 echo.
- Reversion: cancelled spell returns to its owner's hand at the end of the activation (the opponent keeps the card; it is a tempo play, not card loss for them). Confirmed text.
- Resonant Guard: prevent up to X (spells in your discard), gain echo equal to the prevented amount. Confirmed text.
- Pray 3 (1 AP, Valcarist Priest): +1 echo per other ally within 6", up to 3, provokes retaliation; Heal 2 (1 AP): 2 health to one ally per activation, provokes retaliation. Confirmed text.
- Protection skill: absorb damage to a nearby ally; the excess over the protector's health goes back to the original target. Confirmed text.
- Echo of Sarstan fetches an elite swift spell free (see ranks above). Confirmed by card ranks.
Could not confirm: that a prevented-damage swift counts as "preventing an effect" for Warding Insight in the engine; the Convoke-then-Priest opening (Priest is rank basic, so Convoke can fetch it: confirmed at the card level only); Death Undone returning the defeated unit with the opponent keeping mastery (marked unverified in DECKS.md; not tested).

## Method notes
Real content: maledictionstats.app in a real browser (Chrome tool): `/seekers/londriel` (get_page_text and read_page give the matchup cards, terrain, win rate; tournament list names are only in image alt text, read with a DOM walk; each list expands one at a time on click), `/decks?seeker=londriel` (inclusion tables, names again in alt text), `/archive/<slug>` (innerText of the body works; get_page_text can return nothing). malediction.gg pages via WebFetch.
Not obtained: per-card win rates, first/second splits, chart values, the contents of the play-network decks, video content, the second Lone Star list, rows of the 113-deck table below 20%, anything from Reddit or BoardGameGeek.
