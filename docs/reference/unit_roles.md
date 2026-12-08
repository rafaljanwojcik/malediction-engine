# Unit roles: a taxonomy every unit and Seeker card can be read into

**What this is.** A role vocabulary for the bot, derived **mechanically** from `CARD_DB` stats and skill names
(no hand list), cross-referenced against all **76** unit and Seeker cards in `lua/cards.lua` (66 units + 10 Seekers).
**64** of them appear in the ten shipped Seeker decks (`scripts/bot_match/seeker_decks.lua`, resolved the way
`Game.resolve_deck` does); 12 units are in no shipped deck (Athan, Behemoth Khuyakine, Champion of Drav, Discordant
Voice, Gilded Sentries, Irynia and Aratan, Liastrum Accumulator, Masarin Deathsinger, Mashr, Murder of Shriekers, Siro,
Thaumite Mercenary) and are covered anyway.

**Executable form.** `roles.lua` (next to this file while it is in the scratchpad) implements every derivation rule
below and fails loudly on any skill it has not classified (`UNCLASSIFIED SKILL ...`). `lua roles.lua table` prints the
Deliverable 1 table, `lua roles.lua dist` the durability / offense rankings, `lua roles.lua decks` the per-deck roles.
It ends with `NO JOB TAG: none` -- every card holds at least one job tag (a tag other than king, mobile, slow,
claimer, cannot_claim, early, hold). `dump.lua` dumps cards, skill texts and deck lists; `dist.lua` the raw stat
distributions.

Read with: `docs/reference/positional_play_principles.md` section 3-4 (the principles), `docs/progress/phase_3l.md`
section 6 (the catalogue of what the bot gets wrong), `docs/reference/game_rules.md` (rules).

---

## 0. Measurements every rule below uses

**Distances.** "Nearby" is **within 1"** (rules section 6.3; the engine's stat aura for Shield Wall is `range = 1`,
`lua/effects/templates.lua:99`). Every "within N" is rim to rim (`Movement.is_within`).

**Threat range** of an enemy unit e (how far away it can hurt you before you act again):
- melee threat `M(e) = 2 x SPD + 1"` (a charge), `+ SPD` with Dash, `+ 3"` under Thundersteps' Relentless Surge,
  ignoring walls with Flying; `0` for a stationary unit or a `Ranged Only` one (it has `RNG + 0`).
- ranged threat `R(e) = SPD + RNG` (move, then shoot), or RNG alone if stationary; `+ 6` for Athan's Focused Blast.
- The **danger** of a spot = the set of unactivated enemies whose M or R reaches it.

**Durability** (`roles.lua: durability`) = the average number of enemy attacks needed to defeat the card, against a
reference attacker of **ACC 3, POW 4/2** (the card medians: ACC mode 3, POW-hit modes 3 and 4). `p_hit = (24 - DEF)/20`;
per attack `4 p + 2 (1 - p)`; Phasing removes the graze term; Resistance / Shielded L subtract L from both terms;
Regeneration L, Energy Drain (+2), Persist (+1) add to HP.

**Offense** (`roles.lua: offense`) = expected damage of one activation (2 attacks) against DEF 12 with the card's own
ACC, flat printed bonuses added (Ambush, Melee Expert, Ranged Expert), Wild Strike when better, Devastate as a crit
bonus, Onslaught = 3 attacks, Rend L added on the second hit, Smite as its own 2-AP line, Reload = 1 shot,
Bombardment + one splash victim. **Swarm is not counted** (it is conditional; see the swarm tag).

### Distributions (all 76 cards)

| Stat | Distribution (value:count) | What it justifies |
|---|---|---|
| DEF | 8:2  9:1  10:7  11:19  12:21  13:19  14:4  15:2  16:1 | 12 is the mode; 13+ is the top third (26) |
| HP | 6:3  8:14  9:1  10:13  12:15  14:10  15:1  16:12  18:5  20:2 | 12 is the median; 16+ is the top quarter (19) |
| ACC | -:3  1:11  2:18  3:25  4:15  5:4 | reference attacker ACC 3 |
| POW hit | -:3  2:2  3:26  4:23  5:17  6:4  7:1 | reference attacker POW 4/2 |
| RNG | -:5  0:47  4:3  6:7  8:6  10:4  12:4 | **three bands**: 4 (3 cards, melee-plus), 6 (7 cards, every one a 3/1 support unit or a Seeker), 8+ (14 real shooters) |
| SPD | -:2  3:1  4:4  5:16  6:35  7:1  8:15  10:2 | 6 is the mode (35); **8+ is the top 17**; 4- is the bottom 5; null = 2 stationary |

**Durability ranking** (attacks to kill; full list: `lua roles.lua dist`): top Kar-Mamok 11.7 (Shielded 2), Gateway
Guardian 8.4, Thrice Murdered 7.1, Muq'Tovor 6.6 ... **rank 26 = 4.5** (top third) ... **median 3.8** (DEF 12 / HP 12 =
3.75 is the modal body: Armored Revenant) ... rank 57+ <= 3.0 ... bottom Cursehost Boar and Mashr 1.8.
**Offense ranking**: top Vorendal 15.3, Sestinar 12.8, Thundersteps 11.9, Muq'Tovor 11.8 ... **rank 27 = 7.3** (top
third) ... median 6.4 ... the 3/1 bodies 4.0-4.2 ... three non-combatants 0.

---

## 1. The tag list (derivation in one line each)

Notation: `has(X)` = the card prints skill X; `SPD`, `RNG`, `POW` = printed stats, **`nil` = the printed "-" (null)**;
`melee` = POW not nil, SPD not nil, RNG nil or < 6, and not `Ranged Only`.

| Family | Tag | Derivation (code) | Count |
|---|---|---|---|
| Value | **king** | `card_type == "seeker"`; at runtime also **every relic carrier** (principles 15) | 10 |
| Body | **front** | `melee and (dur >= 4.5 or (dur >= 3.7 and has(Counterattack/Riposte/Protection/Shield Wall/Distract/Ironclad)))` | 23 |
| Body | **bodyguard** | `has(Protection) or has(Shield Wall) or has(Distract)` (all three work on allies within 1") | 7 |
| Body | **tarpit** | `has(Dire) or has(Draining Presence)` (punishes the enemy engaged with it) | 4 |
| Damage | **striker** | `melee and off >= 7.3 and dur > 4.0` | 20 |
| Damage | **glass_cannon** | `POW and off >= 7.3 and dur <= 4.0` | 4 |
| Damage | **brawler** | `has(Onslaught/Rend/Smite/Sweep/Feign Opening)` -- its best attack line cannot follow a charge | 8 |
| Damage | **swarm** | `has(Swarm)` (or within 6" of an Aura of Swarm unit) | 3 |
| Damage | **finisher** | `has(Essence Binder/Hit and Run/Cleave/Triumphant)` -- pays off on a kill | 12 |
| Ranged | **shooter_long** | `RNG >= 10` | 8 |
| Ranged | **shooter** | `RNG == 8` | 6 |
| Ranged | **shooter_short** | `RNG == 6` (support range) | 7 |
| Ranged | sub-flags | `Reload` one shot; `Pinpoint` LoS through units; `Overwatch` reaction fire; `Ranged Only` no melee; `Deadly Shot` +1 within RNG/2; `Bombardment` 3" splash; `Repelled` self-push 4"; `Focused Blast` +6 RNG | -- |
| Move | **stationary** | `SPD == nil` | 2 |
| Move | **mobile** | `SPD >= 8 or has(Flying/Dash/Nimble/Hit and Run/Overrun/Relocate)` | 20 |
| Move | **slow** | `SPD <= 4` | 4 |
| Move | **flanker** | `melee and mobile and not front and not glass_cannon` | 9 |
| Support | **aura** | `has(Inspire/Aura of Fortitude/Shield Wall/Bestow Regeneration/Aura of Swarm)` (radius table below) | 7 |
| Support | **healer** | `has(Heal) or has(Bestow Regeneration)` | 4 |
| Support | **economy** | `has(Pray) or has(Soul Tithe)` | 3 |
| Support | **commander** | `has(Battle Cry/Spirit Master/Command Beast)` -- "an ally performs an action" | 4 |
| Support | **caster** | `has(Empower Spell/Spell Strike/Witchcraft/Dual Spell/Soul Sacrifice/Catalyst/Spell Focus/Mystic Reverberation/Arcane Precision)` | 10 |
| Disrupt | **controller** | `has(Knockback/Pull/Overwhelm)` | 4 |
| Disrupt | **hostile_aura** | `has(Aura of Fear/Noxious Fumes/Mockery/Curse)` -- wants ENEMIES within 6" | 6 |
| Life | **summoner** | `has(Necromancy/Call Spellbound/Swap Spellbound/Reforge/Necrophage)` | 4 |
| Life | **anchor** | `has(Rally) or SPD == nil` -- a reinforcement point that never walks away | 2 |
| Life | **death_effect** | `has(Death Throes/Martyr's Blessing/Convoke Fallen)` | 4 |
| Life | **compelled** | `has(Frenzied/Single Minded/Decaying/Recoil)` -- the card dictates part of its play | 4 |
| Objective | **cannot_claim** | `has(Clumsy)` (Clumsy = "cannot equip attachments": no relic, no item) | 8 |
| Objective | **claimer** | `not Clumsy and not seeker and not Frenzied and cost <= 6 and (SPD >= 8 or Flying or Dash)` | 6 |
| Body | **screen** | `cost <= 3 and POW and not (RNG >= 6) and not seeker` -- a cheap body | 14 |
| Timing | **hold** | `has(Overwatch/Distract/Sentinel/Unleash/Catalyst/Persist/Shielded)` -- works only while REFRESHED | 8 |
| Timing | **early** | `has(Ambush)` -- +POW against REFRESHED enemies | 3 |
| -- | **non_combatant** | `POW == nil` (never attacks: Totem, Revalis Penitent, Murder of Shriekers) | 3 |

**Every skill printed on a unit or Seeker card (93) is classified** in `roles.lua: SKILL_TAGS`. These have **no
positional meaning** and feed no tag (they only change damage or card flow): Accuracy, Berserk (state; section 4),
Death's Whisper (6", but deck manipulation only), Devastate, Expertise, Fervor, Jinx, Man-at-Arms (item count),
Melee Expert, Reach (a sub-flag of front/striker: hits from 2-3"), Spell Immunity, Undertaker (cost; deploy timing
only), Wild Strike (in offense).

### Radius of every "within N" skill on a unit card

| Radius | Skills (who) | Wants |
|---|---|---|
| 1" (nearby) | Protection (Knight, Truestone, Akhenzan, Gateway, Bahig'udjin, Herald), Shield Wall (Knight, Truestone), Distract (Custodian), Unleash, Necromancy deploy (Morrida), Relocate splash, Heal when RNG 0 (Sigrith -- see 4.5) | allies in base contact |
| 3" | Death Throes (Boar 3, Fleshripper 4: **all units**, allies too), Martyr's Blessing (Herald), Bombardment splash (around the defender, **allies too**) | the right crowd at the right moment |
| 6" ally | Inspire (Totem 1, Commander 2), Aura of Fortitude (Sigrith), Aura of Swarm, Bestow Regeneration (Penitent), Battle Cry (Commander, Spirit Shaman; **rank <= own**), Spirit Master (Griza; Spirit allies), Command Beast, Pray (Totem, Priest), Catalyst, Mystic Reverberation (Kar-Mamok), Reforge (Auric), Soul Tithe, Call Spellbound deploy (Nariev), Triumphant count | allies inside 6" |
| 6" enemy | Aura of Fear (Vorendal), Noxious Fumes (Penitent), Mockery, Curse (Morrida 4, Disciple 3, Soulwhisperer 3) | enemies inside 6" |
| 10" | Swap Spellbound (Nariev), Overwatch (Sentinel: within RNG 10) | a lane |
| RNG | Heal (Priest, Spirit Shaman 6) | -- |

---

## 2. Each tag: where it stands, what it does, what it is worth, when to buy it

(a) is the derivation in the table above; members are those in the Deliverable 1 table. "Front line" = the
line of own front-tagged units nearest the enemy; "group centre" = the mean position of own non-stationary units
within 12" of each other; "enemy reach" = the union of unactivated enemies' M / R threat ranges (section 0).
Where a unit holds several tags, **the order of precedence is**: compelled > king > stationary > hold >
the job tags (bodyguard, commander, aura, healer, economy, shooter, controller ...) > front / striker > screen.
A compelled behaviour is a rule of the card, so it wins; king safety wins over every job.

### king (10 Seekers, plus every relic carrier at runtime)
- **(b)** Inside the formation: behind or in the middle of the front line, never the nearest own unit to the enemy
  unless the fight is already won locally (more own damage than enemy HP in reach). A carrier steps behind the front
  after a claim. Never ends an activation where two or more unactivated enemies reach it while it is below half HP.
- **(c)** Its own job tag first (Sigrith heals / smites, Morrida curses / raises, Polinore casts), but an attack only
  "with support": the target must be engaged with, or within 6" of, an own unit. A wounded king (<= 50% HP) moves
  away before it attacks. **Never** walks alone to a husk with enemy activations left (phase_3l A, three times).
- **(d)** Worth its cost + every attachment + 10 per relic (the -10 on loss). Enemy kings and carriers are the top
  focus target; trade a unit worth less than the king's value for a kill on it gladly.
- **(e)** Seekers are played from the Seeker zone. Round 1 deploy is safe in the zone; later, only as a reinforcement
  BEHIND an anchor, never into an engaged position (Answer the Call is the exception, and is an engine gap today).
- Note: the king tag must not make the decks' best fighters passive -- Thundersteps (off 11.9), Vorendal (15.3) are
  their decks' best strikers; they fight, but last into a fight, not first.

### front (23)
- **(b)** The line nearest the enemy: on the edge of enemy reach at the end of own activations (so the enemy must come
  in), between the enemy and the group centre, within 1" of the next front unit or bodyguard so no charge lane passes
  between them (the base is 0.6-1.2" wide: two fronts 2" apart leave a gap). On the husk the group will claim.
- **(c)** Hold the line: move to the line, then attack only what is in reach; charge only to kill, to deny a claim,
  or when the enemy is already engaged with an own unit. A Counterattack / Riposte front WANTS to be attacked --
  never charges into a fresh unit, stands where the enemy must hit it. Never leaves the line for a far husk while the
  king or a carrier is behind it (F26).
- **(d)** Mid value: trade it for anything worth more; its loss opens a lane, so keep it above the danger
  of its spot (durability x enemy damage).
- **(e)** First buy each round of contact; deployed in front of the group (zone corner nearest the enemy in round
  1; as reinforcement next to the current front in later rounds). Do not buy a front when the round's fight is
  out of its 2 x SPD reach and a claimer is missing.
- Sub-flags: **Reach** (Epher 3, Gilded Sentries 2) hits from 2-3" -- it can stand in the SECOND rank and strike
  over a screen; **Ironclad** (Truestone) faces the enemy shooters; **sustain** (Regeneration, Energy Drain,
  Triumphant) can hold alone a round longer than the others.

### bodyguard (7: Knight of Astaris, Truestone Exemplar, Gateway Guardian, Herald, Akhenzan Shieldmage, Spellbound Bahig'udjin, Brighthold Custodian)
- **(b)** **Within 1" and in LoE** of the unit it protects -- Protection, Shield Wall and Distract are all "nearby"
  (July 2026 RB p27 "Nearby: Within 1" and in LoE."); at 1.5", or across a tall wall, they do nothing. Protection
  works while the protector is EXHAUSTED (S123: "Once per activation, this unit may absorb damage that would be dealt
  to a nearby ally." -- no refreshed condition), so a Protection unit is not hold and may activate at any time. Protect, in order: the king, a relic carrier, a shooter, the commander. Stand on the enemy side of
  the protected unit when possible (it then also blocks the charge lane).
- **(c)** Move to stay adjacent; attack only what is engaged with it. **Brighthold Custodian is hold**: Distract
  exhausts it, so it must not be activated while its ward has enemy attacks coming (activate it last).
- **(d)** The enemy kills the bodyguard first to reach the king -- so the bodyguard's HP is the king's extra HP.
  Protection L absorbs L times per activation; at <= 4 HP a Protection absorb is a near-certain kill on it.
- **(e)** Buy with or right after the unit it guards; reinforce it next to that unit. Not worth buying with nothing
  to guard. Bahig'udjin (2 echo, Protection 2) is the cheapest guard in the game.

### tarpit (4: Tragedy of the Wronged, Bloodfeast Raptor, Cursehost Boar, Discordant Voice)
- **(b)** Engaged with the enemy's best unactivated unit (Draining Presence: that unit spends <= 1 AP; Dire L: it
  takes L at each activation). Raptor flies over walls to reach a back-line shooter.
- **(c)** Engage (move into base contact or charge), then stay. Never moves away (it would provoke and release).
- **(d)** Cheap to trade: worth the enemy damage it prevents. The Wronged with Phasing (grazes do nothing) is hard to
  kill for low-ACC units.
- **(e)** Buy when the enemy has one unit that decides the fight (a striker, a carrier).

### striker (20) and glass_cannon (4: Sestinar, Duskwood Prowler, Twinblades Skirmisher, Athan)
- **(b)** Striker: second rank, just behind the front, inside its own 2 x SPD of where the enemy will be -- it goes in
  after the front has taken the charge. Glass cannon: **outside enemy reach** at the end of every activation that
  does not kill; behind terrain from shooters.
- **(c)** Attack the best kill in reach; a glass cannon attacks only when it kills or when no unactivated enemy can
  reach its end spot. With Hit and Run (Sestinar, Twinblades) the kill also buys the retreat.
- **(d)** Glass cannons are the cheapest damage for the enemy to remove (dur <= 4.0 at 7-9 echo); keep them unseen.
- **(e)** Strikers: buy when a fight will happen next round within reach. Glass cannons: buy when a target exists in
  reach next activation; never as the first unit of a round with no screen.

### brawler (8: Onslaught / Rend / Smite / Sweep / Feign Opening)
- **(b)** **Starts its activation already in base contact** (1" / Reach) with a target, because its best line costs
  the whole 2 AP (Onslaught = 3 attacks, Smite +5) or needs two hits in one activation (Rend). A charge (2 AP)
  leaves no AP for it: a brawler that charges is a plain attacker.
- **(c)** Engaged: use the skill. Not engaged: move to 1" of a target if the move does not end in more danger than
  it can take, else wait (do NOT spend the round walking short distances: Muq'Tovor, F6/F16). Under Thundersteps'
  Brutal Charge (+2 POW, Knockback 5 on charges) a charge may beat standing engaged -- compare the two lines.
- **(d)** The enemy should not be allowed to start an activation beside one: move out (Nimble / shift) or kill it.
- **(e)** Buy when the front will be in contact next round.

### swarm (3: Tarok Beast, Stitched Corpse, Dead-at-Arms; + anyone within 6" of Irynia's Aura of Swarm)
- **(b)** Behind or beside the front, within 2 x SPD of enemies the front will engage.
- **(c)** **Second in**: attack only an enemy already engaged with another ally (+1/+2 POW); never the first to
  charge a fresh unit (Tarok Beasts x3, F4). Activate after the unit that engages.
- **(d)** Cheap (2-3 echo); trade freely, but not alone.
- **(e)** Buy in numbers alongside a front; never as the only units of a round.

### finisher (12: Essence Binder, Hit and Run, Cleave, Triumphant)
- **(b)** Within reach of wounded enemies, behind the line.
- **(c)** Activates AFTER the damage dealers, to take the kill: Essence Binder gives echo only for a kill during ITS
  activation; Cleave gives a free melee attack after a melee kill (keep a second enemy nearby); Hit and Run a free
  move after a kill.
- **(d)/(e)** As its other tags.

### shooter_long (RNG 10-12), shooter (RNG 8), shooter_short (RNG 6)
- **(b)** At the end of every activation: inside RNG of a target (or of where one will come), **outside every
  unactivated enemy's melee threat M**, with line of sight; behind the front (Pinpoint traces LoS through units, so
  a Pinpoint shooter stands directly behind its own front; a non-Pinpoint one needs a lane beside it). Long range:
  10-12" behind the front; RNG 8: 6-8"; RNG 6 is **support range**: every RNG-6 card (Priest, Spirit Shaman,
  Scholar, Disciple, Masarin, Siro, In'Gor) is a 3/1 support unit or a Seeker, so it stands with the group and uses
  its skill first.
- **(c)** Shoot first, then **step away** from enemy melee reach (kite) -- never toward it (F21). Never shoots while
  engaged unless the shot kills (each engaged enemy retaliates first, F24). Charges only to kill or to deny a claim
  (F20). **Reload** (Crossbowman): one shot, so the second AP is a move -- away. **Ranged Only** (Deadeye): never
  charges, cannot retaliate; it must never end within 1" of an enemy. **Deadly Shot**: +1 POW within RNG/2 = 4" --
  only when that spot is out of melee reach. **Overwatch**: see hold. **Repelled** (Athan) kites itself 4".
  **Bombardment** (Sek'Takar): the 3" splash hits own units too -- never target an enemy with an ally within 3".
- **(d)** Low durability (2.4-3.1 for the basics): the enemy's flanker and flyer targets. Protect with a bodyguard.
- **(e)** Buy when there is a lane and something to shoot within RNG next round; deploy in the rear arc, never as a
  forward reinforcement next to an engaged unit.

### mobile (20), flanker (9), slow (4)
- **mobile (b)**: wherever its speed pays -- a far husk, the enemy's back line, a flank. Flying ignores walls
  (Herald, Raptor, Thrice Murdered, Shade, Gargoyle, Murder); Nimble moves out of contact without retaliation (Boneclaw,
  Duskwood, Gargoyle, Uncaged); Dash adds a free move (threat = 3 x SPD: Rogarth 24").
- **flanker (b)**: on the side of the formation, at the edge of enemy reach; **(c)** goes for shooters, supports and
  carriers that stand alone; contests husks; returns to the group when the target is gone. **(d)** cheap to medium;
  do not let it be caught alone. **(e)** buy when the enemy has a back line or there is a far husk.
- **slow (SPD <= 4: Epher, Stitched Corpse, Revalis Penitent, Siro)**: deploy where it must be (front, a husk), it
  will not get there later; never assigned a husk more than 2 x SPD away.

### stationary (2: Primal Totem, Arcane Sentinel) and anchor (the same 2)
A stationary unit is terrain you paid for, and **a permanent reinforcement anchor wherever it stands** (reinforcement
deploys within 1" of an unengaged own unit present since a previous round; Rally lets the Totem anchor even
engaged). It reaches a forward spot only by being **reinforced next to a forward unit** (or, for the Spellbound
Sentinel, by Nariev's Call Spellbound / Swap Spellbound).
- **Primal Totem** (ACC/POW/RNG/SPD all null, DEF 8, HP 8, Clumsy, Inspire 1, Pray 3, Rally) -- **what it is FOR:**
  (1) a forward deploy anchor (Rally), (2) Pray: +1 echo per other ally within 6" (cap 3, provokes retaliation, so
  pray only while unengaged), (3) Inspire +1 ACC within 6". **(b)** Reinforced within 1" of the forward-most own unit
  that is not about to die, on the line toward the husks; never in the home corner after round 1 (F28). **(c)**
  Activate it FIRST in the round, while allies are still within 6" (F7: it prayed after its allies had left); its
  second AP has no use. **(d)** 2 echo, 2 mastery: trivially traded; the enemy kills it to cut the anchor.
  **(e)** Round 1: one in the zone only if the group starts around it; from round 2: buy one per round as a
  reinforcement next to the front when echo allows -- it moves the deploy zone forward for the rest of the game.
- **Arcane Sentinel** (RNG 10, Overwatch 2, Pinpoint, Clumsy, 4/2) -- **what it is FOR:** a turret that denies a lane
  or a husk: Overwatch fires (+2 POW) when an enemy resolves a move within 10". **(b)** Where a husk or the enemy's
  approach lane is within 10" (Pinpoint: through units). **(c)** **hold**: do not activate it while enemies can still
  move within 10" -- activation exhausts it and Overwatch needs to exhaust it; at the end of the round, if Overwatch
  did not fire, shoot with it. **(d)** 4 echo, dur 3.1. **(e)** Buy only when a deploy point (the zone, an anchor,
  Nariev's 6") puts a husk or lane within 10"; else do not buy (F28: five rounds in the home corner, never acted).

### aura (7) -- ally auras
| Unit | Aura | Radius | Stand |
|---|---|---|---|
| Warfront Commander | Inspire 2 (+2 ACC) + Battle Cry | 6" | **the middle**: the point covering the most allies, 3-5" behind the front so front and shooters are both inside 6" |
| Primal Totem | Inspire 1 | 6" | see stationary |
| Sigrith | Aura of Fortitude (+1 DEF) | 6" | middle of the front line |
| Knight of Astaris, Truestone | Shield Wall (+1 DEF; +2 with Great Shield) | **1"** | in base contact with the most allies: a shield wall is a literal wall |
| Revalis Penitent | Bestow Regeneration 2 | 6" | the middle (it is also a hostile aura) |
| Irynia and Aratan | Aura of Swarm | 6" | behind the swarm units |
- **(c)** Move first into the spot that covers the most allies, then act; activate it **before** the allies whose
  attacks need the buff, and do not let allies move out of it. **(d)** Its value = buff x allies covered: kill an
  enemy aura carrier when it covers 3+ units. **(e)** Buy when 3+ allies will stand within its radius.

### healer (4: Valcarist Priest, Spirit Shaman, Sigrith, Revalis Penitent)
- **(b)** Within Heal range -- max(1", RNG): 6" for Priest / Shaman, **1" for Sigrith** (S123: "An ally nearby or
  within RNG"; the healer may heal itself, FAQ July 2026) -- of the front, outside enemy reach, behind the front.
- **(c)** Heal (1 AP; provokes retaliation, so not while engaged) the most valuable wounded ally first, then Pray /
  shoot; never charges. **(d)** Priests are 2.4 durability: a flanker's target; guard them. **(e)** Buy when a front
  is already in play and will take damage.

### economy (3: Primal Totem, Valcarist Priest, Siro)
- **(b)/(c)** Pray: before the allies move away, with 3 (4 with Sacred Prayerbook) other allies within 6", unengaged;
  Siro's Soul Tithe hurts a healthy own ally within 6" for echo. **(e)** Echo pays off only if it is spent: buy when
  the hand holds cards worth casting (phase_3l F: five spells unplayed).

### commander (4: Warfront Commander, Spirit Shaman, Griza, Irynia and Aratan)
- **(b)** **The middle**: within 6" of the most allies of the right kind -- Battle Cry orders an ally **of its rank
  or lower** (elite Commander: basic + elite; basic Spirit Shaman: basics only), Spirit Master a Spirit ally, Command
  Beast a Beast. Behind the front, out of melee reach.
- **(c)** Its order first (1 AP each, once per ally): the ally that gains most from an extra attack (engaged
  brawler, striker in reach of a kill) or an extra move (a claimer one move short). Its own attack is weak.
- **(d)** Worth an extra action per activation: a priority enemy target if it can be reached safely.
- **(e)** Buy with 2+ eligible allies on the table.

### caster (10)
- Spell-platform units: the deck's damage / utility spells are cast DURING their activation (Empower Spell / Witchcraft
  +1 spell damage, Spell Strike +1 POW if a spell was played, Dual Spell a second channel, Soul Sacrifice pays in HP,
  Catalyst -2 echo within 6", Spell Focus -1, Mystic Reverberation copies a spell within 6").
- **(b)** As its other tags (Artillerist a shooter, Lancer a flanker); Catalyst and Mystic Reverberation units within
  6" of the unit that will be activated to cast. **(c)** Plan the activation as "cast, then attack"; Spell Strike
  units are activated only in a round where a spell is in hand (Liena's legacy gives EVERY non-Seeker ally Spell
  Strike). **(e)** Buy when the hand holds spells.

### controller (4: Cabra Mauler, Momentum Weaver, Reckless Researcher, Spellbound Devourer; + relics/items)
- **Knockback** (on any hit, push up to L): push an enemy **off a husk** (> 1" denies its claim), out of a carrier's
  reach, or into a hazard. **Pull** (ranged hits only): drag an enemy off a husk, out of its formation, or into own
  melee (Devourer: pull 4 then Melee Expert). **Overwhelm** (RNG 4, 2 AP): exhaust an enemy of rank <= elite before
  it acts -- a removed activation.
- **(b)** Within RNG / 1" of the enemy that is ON a husk or about to act. **(c)** The control shot first, when an
  enemy claim or a big enemy activation is pending this round (prophylaxis, principles 20). Knockback is never left
  unused (F8). **(e)** Buy when husks are contested.

### hostile_aura (6: Vorendal, Morrida, Disciple, Soulwhisperer, Masarin, Revalis Penitent)
- Wants **enemies** within 6": Aura of Fear (-2 ACC), Noxious Fumes (2 dmg on enemy activation), Mockery, Curse
  (-1 echo per enemy, cap 3-4; 1 AP; provokes retaliation).
- **(b)** Within 6" of as many enemies as possible while outside their melee reach: 6" in front of a line whose own
  threat is 2 x SPD + 1 >= 9" is NOT safe -- Curse units stand at 6" only when the enemies there are activated or
  engaged; Vorendal (front) stands in the line. **(c)** Curse before shooting; never curse while engaged. **(e)** Buy
  when the enemy has 3+ units in one area.

### summoner (4: Morrida, Nariev, Auric, Barrow Defiler)
- **Necromancy** (Morrida, 2 AP): a basic Fallen from the discard deployed **nearby (1")** -- Morrida is a mobile
  deploy point; keep her 2-4" behind the front so the raised unit lands in the line. **Call Spellbound** (Nariev,
  2 AP): a Spellbound from the deck deployed **within 6"** of Nariev; **Swap Spellbound**: Nariev swaps places with a
  Spellbound ally within 10" -- the only way a stationary Arcane Sentinel ever moves. **Reforge** (Auric, 2 AP):
  replay an item from the discard on an ally within 6". **Necrophage** (Barrow Defiler): its role is the banished
  unit's abilities for one activation.
- **(c)** The summon is the activation (both AP); summon where the unit is needed next round. **(e)** Buy when the
  discard / deck holds something worth summoning.

### death_effect (4: Cursehost Boar, Fleshripper, Herald, Mashr) and Jinx (no position)
- **Death Throes** (Boar 3, Fleshripper 4): **all units** within 3" take L -- it wants to die among enemies and >3"
  from own units; its allies must not stand within 3" of it when it is low. The Boar (2 echo, 6 HP, Dire, SPD 8) is a
  bomb: run it into the enemy cluster. With In'Gor's Heartstab Blast / Gift of Flesh / Corpse Explosion the bot can
  set it off itself.
- **Martyr's Blessing** (Herald): allies within 3" recover 5 when it dies -- it wants to die beside wounded allies;
  Protection 3 makes that its natural death. Do not retreat it from a spot where 2+ wounded allies are within 3".
- **Convoke Fallen** (Mashr): a dying Mashr is replaced in place by a Fallen unit from the deck -- a screen that
  turns into a better unit; push it forward.

### compelled (4: Paxos Gorehorn, Uncaged Experiment, Revalis Penitent, Athan)
- **Frenzied** (Gorehorn): activates before non-Frenzied allies; unengaged, it must charge if able. Its only control
  is **deployment**: place it where the forced charge lands on a target worth it, never where the only target is a
  Counterattack / Riposte unit; RNG null, DEF 9 -- the bot should treat it as a guided missile.
- **Single Minded** (Uncaged Experiment): move actions only (two moves + the free one: 15") or attack actions only
  (a charge counts as attack in the engine, `lua/phases.lua:2065`; + a free attack). Never both. Decide per
  activation: in reach of a target -> attack mode; else -> run (a claim runner with Nimble).
- **Decaying** (Penitent: -2 HP per activation, 9 HP): a 4-5 activation clock; deploy it late and close to the fight.
- **Recoil** (Athan; Goredrinker Axe): -1 HP per attack resolved.

### cannot_claim (8: Clumsy) and claimer (6)
- **Clumsy = "This unit cannot equip attachments"** (SKILL_DB): no item, no relic, so no claim
  (`lua/endgame.lua:458`). **It still contests**: an enemy cannot claim with a Clumsy unit within 1" of the husk.
  **(c)** Escort, screen, contest, pin; never given a husk to claim (F25); never the target of an item play.
- **claimer (Boneclaw Raider, Spellbound Gargoyle, Twinblades, Umberland Shade, Warden's Lancer, Murder of
  Shriekers)**: the preferred husk runner -- reaches husks fast and is cheap. **(b)** Within one move of an open husk
  at the end of the round's activations, unengaged and with no enemy within 1" of the husk. **(c)** Claim, then go
  behind the front (it is now a king). **(d)** A carrier is worth cost + 10: protect it. **(e)** Buy when a husk is
  open and no own unit reaches it this round. Every other non-Clumsy unit can also claim; claimer only ranks first.
- Decks with **no claimer**: Sigrith, Vorendal, Griza, Liena (Thundersteps and In'Gor have Boneclaw, Auric
  Twinblades, Morrida the Shade, Polinore the Gargoyle, Londriel the Lancer) -- they must claim with fronts and
  screens, i.e. with the group, which suits principles 21.

### screen (14: cost <= 3 bodies)
- **(b)** In the lane between the enemy and what it protects; on the husk to contest; first into a fight to take the
  charge. **(c)** Block, contest, die usefully (Jinx, Last Wail, Convoke, Persist). **(d)** Lowest value: the trade
  token. **(e)** The echo-filler: buy with the round's leftover echo, as reinforcement into the lane.

### hold (8) and early (3)
- **hold** = its skill works only while the unit is **refreshed** (Overwatch, Distract, Sentinel, Unleash and
  Catalyst exhaust it; Persist exhausts it to survive; Shielded applies only while refreshed). **(c)** Activate it
  LAST in the round (or at the end with what is left) while the enemy still has activations its skill answers. Under
  Vorendal's Undying Will **every Fallen** ally gains Persist -- the whole deck becomes hold.
- **early** = Ambush (+1/+2 POW vs refreshed enemies): activate it before its target acts; it is the reason to bid
  for initiative in Vorendal's deck (Duskwood, Sestinar) and Thundersteps' (Farsight Ambusher).

### non_combatant (3)
- POW null: never attacks (Totem, Penitent, Murder of Shriekers -- whose damage is Overrun only). Its AP go to its
  skills; a move that would leave its job undone is wasted.

---

## 3. The ten shipped decks: roles and the game plan the cards imply

Units by role (tags from `lua roles.lua decks`); legacy skill texts from SKILL_DB. "Spells for position" lists the
deck cards that move units, demand a spacing, or reward one.

### Sigrith Andravos (Throne) -- legacy Andravon
- **Seeker**: king, front, striker, brawler (Smite), aura (Aura of Fortitude +1 DEF 6"), healer (Heal 3).
- **Units**: front/bodyguard/aura Knight of Astaris x3 (Protection, Shield Wall 1"); front/finisher Armored Revenant
  x3 (Counterattack, Cleave); aura/commander Warfront Commander x2 (Inspire 2, Battle Cry); healer/economy Valcarist
  Priest x3; shooter Citadel Crossbowman x3 (RNG 8, Reload, Ranged Expert 2); front/bodyguard/death Herald x1.
- **Legacy**: Andravon's Protection -- discard a card to prevent up to 3 from a source dealing damage to an ally;
  Divine Retribution -- whenever you FULLY prevent an enemy attack's damage, that ally may attack the attacker.
- **Plan**: the **turtle / counter-punch block**. Knights in base contact with each other and with Revenants on the
  front (Shield Wall is 1"), Sigrith in the middle of the front line (her 6" covers the block), the Commander 3-5"
  behind its centre (Inspire 2 + Battle Cry reach front and shooters), Priests and Crossbowmen 6-8" behind with a
  lane. Every full prevention (Protection absorb, Ward of Valcaris 5, Shield of Andravos 10, Andravon 3) gives a free
  attack, and Revenants counterattack: **the deck wants to be attacked** -- it holds and lets the enemy come.
  Great Shield on a Knight (Shield Wall 2); Rites of Might rewards many allies engaged at once; Healing Light 5;
  Answer the Call deploys onto an engaged ally (engine gap, phase_3l H). No claimer: claim with the block.

### Auric Evenhand (Throne) -- legacy Will of the Forge
- **Seeker**: king, front, striker, summoner (Reforge: replay an item from the discard on an ally within 6");
  Counterattack; Man-at-Arms (2 items).
- **Units**: glass/brawler/claimer Twinblades Skirmisher x3 (Onslaught, Hit and Run, SPD 8); stationary Primal Totem
  x3; controller Cabra Mauler x3 (Knockback 4, Wild Strike); front/brawler Astaris Battlemaster x2 (Onslaught,
  Man-at-Arms); front/bodyguard/aura Truestone Exemplar x2 (Protection 2, Shield Wall, Ironclad 2); front/striker
  Rogarth x1 (Dash, Cleave, Devastate 2; 24" threat).
- **Legacy**: Hammerhaft's Heritage -- draw on each item played; gain its cost in echo when an own item is destroyed;
  Caldera's Fist -- destroy an item on an ally being attacked / attacking for +2 or -2 damage.
- **Plan**: an **item engine around two Onslaught carriers**. Battlemaster and Auric carry two items each (Feral
  Gauntlets: Rend 3 + ACC 2 on a triple Onslaught; Horned Helmet: Knockback 4 + POW); they start activations engaged.
  Truestone faces the enemy shooters (Ironclad) and guards the item carrier. Totems are reinforced forward as anchors
  (Inspire 1, Pray). Twinblades claim and finish. Rebounding Throw (6" ranged attack +2 POW, item back to hand ->
  replayed -> card drawn), Valorous Command, Endless Rage add attacks; Caldera's Fist turns items into damage /
  armour, and Hammerhaft refunds them.

### Thundersteps (Primal) -- legacy Storm's Eye
- **Seeker**: king, front, striker, finisher (Berserk 2, Cleave, Devastate 3; POW 7/3, the highest).
- **Units**: swarm/cannot_claim Tarok Beast x3 (SPD 10, Clumsy); stationary Primal Totem x3; controller Cabra Mauler
  x3; shooter_long/early Farsight Ambusher x2 (RNG 12, Ambush, Pinpoint); flanker/claimer Boneclaw Raider x2 (Dash,
  Nimble); front/striker Bloodfrenzy Berserker x2 (SPD 8, Berserk, Wild Strike); front/brawler Muq'Tovor x1
  (Regeneration 3, Rend 5).
- **Legacy**: Relentless Surge -- on activating an ally, discard a card to move it up to 3"; Brutal Charge -- while
  charging, allies get +2 POW and Knockback 5.
- **Plan**: a **charging wave that arrives together**. Every charge is +2 POW and pushes 5": the whole deck threatens
  2 x SPD + 1 (+3 with a discard), so it waits just outside enemy reach and goes in on the same round (phase_3l A: it
  went in one at a time). Tarok Beasts charge second (Swarm). Ambushers fire early at refreshed targets from 12" behind
  the Totems. Totems reinforced forward are the deploy anchors (Rally). Adrenaline / Unstoppable Rush give an extra
  1-2 AP action (Muq'Tovor's second Rend hit); Thunderous Devastation upgrades a hit and pushes; Winged Sandals
  (Flying +2 SPD) on Muq'Tovor or the carrier.

### In'Gor, the Spiritbound (Primal) -- legacy Effigy of Chaos
- **Seeker**: king, shooter_short (RNG 6, 5/3), finisher (Essence Binder 3); Regeneration 2; Death's Whisper 6".
- **Units**: bomb Cursehost Boar x3 (Clumsy, Dire, Death Throes 3, SPD 8); front/death Fleshripper x2 (Clumsy, Death
  Throes 4, Energy Drain 2, HP 18); shooter_long/hostile Soulwhisperer x2 (RNG 12, Curse 3, Essence Binder 3, Pinpoint);
  healer/commander Spirit Shaman x3 (Heal 2, Battle Cry -- basic, so basics only); flanker/claimer Boneclaw x2;
  front/striker Berserker x2; tarpit/flyer Bloodfeast Raptor x1 (Dire 3, Flying, Hit and Run, SPD 10, Clumsy).
- **Legacy**: Chaotic Impulse -- whenever a defeated unit enters your discard, reveal the top card: a spell may be
  played, else it is discarded; Cursed Resolve -- each discard gains 2 echo.
- **Plan**: a **death engine**. Boars and Fleshrippers go INTO the enemy (Dire punishes, Death Throes hits everything
  within 3" on death); Heartstab Blast (3 to all units nearby an ally, push 2"), Gift of Flesh (defeat own ally for
  echo), Ravenous Swarm (Quicken after an ally died) and Cataclysmic Blast (5 within 3" of a point) set them off; every
  own death reveals a free spell (Chaotic Impulse) and Death's Whisper sorts the deck. Keep In'Gor, Shamans and
  Soulwhisperers > 3" from own bombs. Entrap the Mind (6 echo) borrows an enemy for 2 AP: use it on an enemy beside
  its own carrier.

### Vorendal, the Dreadheart (Fallen) -- legacy Heartlock
- **Seeker**: king, front, striker, brawler (Onslaught), hostile_aura (Aura of Fear 2: enemies within 6" -2 ACC);
  Regeneration 2; offense 15.3, the highest in the game.
- **Units**: swarm/screen Stitched Corpse x3 (SPD 3, Clumsy, Resistance, Swarm 2); shooter/hold Deadeye Archer x3 (RNG
  8, Ranged Only, Deadly Shot, Persist); swarm/hold Dead-at-Arms x3 (Persist, Swarm); shooter_short/hostile Disciple of
  Anush-Vah x3 (Curse 3, Essence Binder 2 -- **Human, not Fallen**); glass/early Duskwood Prowler x2 (Ambush 2,
  Nimble); glass/early/finisher Sestinar x1 (Ambush 2, Hit and Run, Spell Immunity).
- **Legacy**: Undying Will -- Fallen allies gain Persist 1; Dreadful Command -- during an ally's activation, each
  damage-dealing spell lets a non-Seeker Fallen ally attack or move.
- **Plan**: **Vorendal in the centre of a wall of cheap Fallen**. His 6" Aura of Fear sits on the enemy line; the
  Corpses / Dead-at-Arms swarm what he engages; every Fallen has Persist, so the deck activates its wall LATE (hold).
  Duskwood / Sestinar strike EARLY at refreshed targets and leave (Nimble, Hit and Run). Damage spells (Forced March,
  Brutal Outburst, Corpse Explosion) each give a free Fallen attack / move. Corpse Explosion (3 within 3" of an own
  ally, ally defeated) on a Stitched Corpse in the middle of the enemy; Death's Call hits every non-Fallen unit --
  **including the deck's own Disciples**. Deadeyes shoot from 4" (Deadly Shot) behind the wall.

### Countess Morrida Umberland (Fallen) -- legacy Soul-Stitcher
- **Seeker**: king, shooter (RNG 8), hostile_aura (Curse 4), summoner (Necromancy: a basic Fallen from the discard
  deployed nearby).
- **Units**: flanker/claimer Umberland Shade x3 (Flying, Phasing, SPD 8); Stitched Corpse x3; Deadeye Archer x3;
  Dead-at-Arms x3; Fleshripper x2; front/flyer Thrice Murdered x1 (Flying, Phasing, Energy Drain 3, SPD 8).
- **Legacy**: Call the Fallen -- on each enemy defeated, tutor a basic/elite Fallen to hand; Soul Tethering -- a
  basic Fallen ally borrows one ability of a discarded basic Fallen unit for the activation.
- **Plan**: **attrition with recursion**. Morrida 2-4" behind a cheap Fallen front: Curse catches enemies within 6"
  (4 echo a turn), Necromancy (1") puts the dead basics straight back into the line, Call the Fallen refills the hand.
  Shades fly to the husks (Phasing makes them hard to shift off). Thrice Murdered and Fleshrippers are the hitters.
  Sacred Prayerbook on Morrida = Inspire 2 + Pray 4 (she becomes the middle). Telekinesis (place 5"), Disembody (hit ->
  graze + free move), Duplicate, Unmake 10.

### Polinore, Prime Archivist (Spheres) -- legacy Runefold Gauntlet
- **Seeker**: king, shooter_long (RNG 12, Pinpoint), caster (Dual Spell, Empower Spell).
- **Units**: bodyguard/screen Spellbound Bahig'udjin x3 (Protection 2, 2 echo); flanker/claimer Spellbound Gargoyle x3
  (Flying, Nimble); shooter_short/caster/finisher Conclave Scholar x3 (Empower Spell, Essence Binder 2); shooter_long/
  controller Momentum Weaver x2 (RNG 10, Knockback 5, Pull 5); bodyguard/shooter Akhenzan Shieldmage x2 (RNG 8,
  Protection, Resistance); front/striker/controller Spellbound Devourer x1 (Pull 4, Melee Expert 2, Essence Binder 3).
- **Legacy**: Runefold Acquisition -- replay basic/elite spells from the discard for +1 echo (then banished);
  Molech's Augury -- after a spell from the discard, reveal the top card, draw it if a spell.
- **Plan**: a **gun line with bodyguards**. Polinore and the Weavers at 10-12" behind a thin screen, a Bahig'udjin
  or Akhenzan within 1" of each; Polinore's activation casts two channels (Dual Spell) each +1 damage (Empower) --
  Twin Flames, Liastrum Discharge (4 after a hit) -- and Runefold replays them. Weavers pull enemies off husks or into
  the Devourer. Gargoyles claim. Amblis Transposition (swap within 10") and Demanifest (return to hand) are the
  positional spells; Liastrum Stride a retaliation-free move.

### Londriel, Spellwarden (Spheres) -- legacy Ark of Lamentation
- **Seeker**: king, shooter (RNG 8); Riposte; Spell Immunity.
- **Units**: flanker/claimer/caster Warden's Lancer x3 (SPD 8, Riposte, Spell Strike); Valcarist Priest x3;
  shooter_long/caster Conclave Artillerist x3 (RNG 10, Pinpoint, Spell Strike); caster Virtahn Battlecaster x2
  (Empower Spell, Spell Strike); Akhenzan Shieldmage x2; front/bodyguard Gateway Guardian x1 (DEF 15, Protection 2,
  Resistance, Spell Immunity; durability 8.4, the best non-Seeker tank).
- **Legacy**: Warding Insight -- each prevent / cancel / redirect spell looks at the top card; Ark's Vision -- whenever
  you look at the top cards, reveal one: a spell is drawn, else +2 echo.
- **Plan**: a **reactive castle**. Gateway Guardian front centre with Protection on the carrier, Akhenzans guarding the
  Artillerists (Pinpoint shoots over the front from 10"), Priests praying behind. Echo is held for swifts: three
  counterspells, Resonant Guard (prevent X = spells in discard, gain that echo), Death Undone. Cheap channels (Liastrum
  Stride 1 echo) during a Spell Strike unit's activation buy +1 POW and a free move. Lancers claim.

### Griza, Lingering Wound (neutral) -- legacy Ihreniv
- **Seeker**: king, front (DEF 16, the highest), striker, commander (Spirit Master: a Spirit ally within 6" attacks
  with Griza's ACC 4, POW 5/3 and abilities), caster (Soul Sacrifice: pay a spell with HP).
- **Units**: screen Tragedy of Greed x3 (Jinx; **Spirit**); bodyguard/hold Brighthold Custodian x3 (Distract,
  Riposte; no subtype); healer/hostile/compelled Revalis Penitent x2 (no attack; Noxious Fumes 2 on enemies within 6",
  Bestow Regeneration 2 on allies within 6", Decaying 2); slow/front/brawler Epher x1 (Reach 3, Sweep; **Spirit**);
  brawler/screen Disgraced Kinship x3 (Onslaught; **Fallen, not Spirit**); tarpit Tragedy of the Wronged x2 (Draining
  Presence, Phasing; **Spirit**); striker/summoner Barrow Defiler x1 (Necrophage, Undertaker 2).
- **Legacy**: Last Wail -- a Spirit ally you own, when defeated, first performs an action of up to 2 AP; Essence Burst
  -- when allies recover health from your spell, deal that spell's cost to one enemy engaged with one of them.
- **Plan**: **Griza commands Spirits in contact**. Griza in the middle, 6" behind Spirits that are engaged: each Spirit
  Master attack hits with POW 5/3 through a Tragedy of the Wronged that is draining an enemy. Spirits go forward (their
  death is a free 2-AP action); Umberland Lantern makes any unit a Spirit (+Flying, +Phasing on basics). Custodians
  stay unactivated beside Griza / the carrier (Distract). Penitents walk with the block (both its auras are 6").
  Heals (Dilemma of Fate, Somber Surrender; Tear of Gold +1) fire Essence Burst at the engaged enemy; Rush of Salvation
  moves an ally 2 x SPD to absorb a hit.

### Kar-Mamok (neutral; the deck is "liena" -- Liena, Who Dreams is the LEGACY)
- **Seeker**: king, front (durability 11.7 with Shielded 2 -- the toughest card in the game while refreshed), striker
  (POW 6/4), caster (Mystic Reverberation: while EXHAUSTED, a basic/elite spell affecting it may be repeated on another
  unit within 6"), hold.
- **Units**: compelled/flanker Uncaged Experiment x3 (Single Minded, Nimble; **Spellbound**); stationary/turret/hold
  Arcane Sentinel x3 (RNG 10, Overwatch 2, Pinpoint, Clumsy; **Spellbound**); controller Reckless Researcher x2
  (Overwhelm, RNG 4); shooter_long/summoner Nariev x1 (Call Spellbound, Swap Spellbound); compelled Paxos Gorehorn x3
  (Frenzied; RNG null; DEF 9); caster Woe-Caster Shaman x2 (Witchcraft); shooter Sek'Takar x1 (Bombardment 3, Pinpoint).
- **Legacy**: Fevered Surge -- non-Seeker allies gain Spell Strike 1 (+1 level if they have it); Liastrum
  Transmuter -- once per activation, after defeating an enemy, play a spell for 2 less.
- **Plan**: **Nariev places the turrets**. Call Spellbound deploys a Sentinel (or an Uncaged Experiment) within 6" of
  Nariev mid-board; Swap Spellbound moves a Sentinel 10" -- the only ways a stationary unit advances. Sentinels must
  cover husks / lanes (Overwatch 10"). Gorehorns are guided missiles (Frenzied: placed so the forced charge is good);
  Researchers Overwhelm the enemy's next big activation. Every spell gives each attacker +1 POW (Fevered Surge): cast a
  cheap channel (Trial of Stone, Trample Through) in each attacker's activation; Seal of the Nexi on a Woe-Caster.
  Kar-Mamok fronts while refreshed and amplifies spells after it acts (section 4.1).

---

## 4. The hardest cases (ambiguous or state-dependent roles) and the recommended handling

| # | Card(s) | Why it is hard | Recommended handling |
|---|---|---|---|
| 4.1 | **Kar-Mamok** | Shielded 2 works only while REFRESHED (a tank: durability 11.7); Mystic Reverberation only while EXHAUSTED (a spell amplifier, 6"). The two halves of the card want opposite activation timing. | Role by state: refreshed = front/hold (activate late, take the hits); in a round where the hand holds a basic/elite buff or heal for it, activate it EARLY, then cast on it so the effect repeats on an ally within 6". |
| 4.2 | Berserk (Thundersteps, Berserker; Goredrinker Axe, Helm of Wrath), Witchcraft (Woe-Caster) | Better at <= half HP (+2 POW / +1 spell dmg) exactly when it is easiest to kill. | No role change; damage reads use the effective POW. A Berserk king still obeys the king retreat rule; a non-king Berserker at half HP becomes a finisher (attack only when it kills or when nothing reaches it after). |
| 4.3 | Melee units gaining RNG: Tempest Scepter (RNG +6, Pinpoint), Trapjaw Chain (RNG +6, Pull 6), Veilpiercer (+3), Hunter's Bow (+3). (Arcane Precision was listed here until S211; it is +ACC, not +RNG.) | A melee Revenant with Tempest Scepter is a 6" shooter; a null-RNG unit (Totem, Gorehorn, Penitent, Discordant Voice, Murder) can never gain range. | Compute shooter tags from the **effective** RNG at each activation (as `S2.role` already does), printed RNG only for buy decisions. Null stays null (`Combat.printed_stat_is_null`). |
| 4.4 | Clumsy fast units: Tarok Beast (SPD 10), Bloodfeast Raptor (SPD 10, Flying), Cursehost Boar (SPD 8) | They look like the best husk runners and cannot claim. | Never a claim target; their husk job is **contest** (stand within 1" of a husk the enemy can claim: it blocks the claim) and pin the enemy claimer. |
| 4.5 | Healers with a gun: Valcarist Priest, Spirit Shaman (RNG 6, 3/1); **Sigrith's Heal 3** | Their shot is weak and every RNG-6 card is support. Sigrith has RNG 0: the card text says "an ally nearby or within RNG", i.e. **1"** -- the engine since S123 (owner ruling 2026-11-15: reach max(1", RNG), `range_floor = 1`; the old 6" fallback is gone). | Skill before shot, never charge (section 2). Sigrith heals only allies in base contact (or herself): she does not walk 6" away to heal. The bot reads `APSkills.is_valid_target` for the target and `PP.heal_reach` for its posts (S124). |
| 4.6 | Herald of Salvation | Front, bodyguard (Protection 3), flyer AND a martyr (5 HP to allies within 3" on death); 8 echo. Saving it and spending it pull in opposite directions. | No retreat when 2+ wounded allies are within 3"; otherwise a front/bodyguard. Its Protection naturally kills it beside the ward -- let it. |
| 4.7 | Fleshripper (front, HP 18, Energy Drain) with Death Throes 4 | A front wants allies adjacent; Death Throes hits all units within 3", allies too. | It fights ahead of / beside the line, not in it; own units keep > 3" from it once it is at <= 8 HP (2 hits). Same for the Boar at any HP. |
| 4.8 | Sek'Takar's Bombardment | The 3" splash hits own units too, so it conflicts with Swarm and with any melee ally engaged with the target. | Exclude defenders with an own unit within 3" unless the splash value on enemies exceeds the own damage x 2. |
| 4.9 | Uncaged Experiment (Single Minded) | Either three moves (15", Nimble) or charge + free attack (charge = attack kind, `phases.lua:2065`); never move-then-attack. | Decide at activation start: target in charge reach -> attack mode; else a claim/contest run. |
| 4.10 | Paxos Gorehorn (Frenzied) | Must activate before non-Frenzied allies and must charge when unengaged and able; RNG null, DEF 9. The bot controls only WHERE it is. | Treat deployment as its aiming: deploy so the nearest legal charge target is a good one (not a Counterattack/Riposte unit, not into 3+ enemies alone). |
| 4.11 | Revalis Penitent | No attack; two 6" auras of opposite sign (enemies 2 dmg on activation, allies Regeneration 2); Decaying 2 kills it in 5 activations. | Stand where both auras count (between the lines, in the group); deploy it late and close (it is a clock); never deploy into an empty board. |
| 4.12 | Barrow Defiler (Necrophage) | Its abilities are whatever it banishes from a discard pile at activation. | Recompute its tags each activation from the borrowed abilities; banish the unit whose abilities fit the spot it stands in (a Counterattack if it is in contact, Ambush if it can strike). |
| 4.13 | Persist units (Dead-at-Arms, Deadeye; every Fallen under Vorendal's Undying Will) | Persist exhausts the unit to survive, so it works only while refreshed; but the unit needs to activate to attack. | Activate Persist units LAST when they are engaged with unactivated enemies; activate them early only to make a kill. |
| 4.14 | Arcane Sentinel | Overwatch needs it refreshed; its own activation shoots twice at RNG 10 but kills the reaction for the round (F28: "activated five rounds and never acted"). | Hold it to the end of the round; shoot then if Overwatch did not fire. Buy only where a husk/lane is within 10". |
| 4.15 | Primal Totem | Pray needs 3 allies within 6" at ITS activation; it cannot follow them; DEF 8 / HP 8 dies to one charge; but a forward Totem moves the deploy zone. | Activate it first; place it as a reinforcement next to the front, not at home; accept trading it. |
| 4.16 | Umberland Lantern (Griza) | Makes any unit a Spirit (Spirit Master, Last Wail) and gives basics Phasing, elites Flying -- the subtype is not printed on the unit. | Read the subtype from the runtime unit (attachments), not from CARD_DB. Note Epher's subtype is misspelled `Constuct` in CARD_DB (harmless: only "Spirit" is read). |
| 4.17 | Seekers as kings and strikers (Thundersteps 11.9 offense, Vorendal 15.3) | King safety and "best fighter of the deck" collide. | The king rule governs WHEN (last into a fight, with support, retreat when wounded), not WHETHER. |
| 4.18 | In'Gor (RNG 6, POW 5/3, melee capable) | Both a short shooter and a decent melee Seeker; `S2.role` says "ranged". | Treat as shooter_short + king; it melees only to finish (Essence Binder). |
| 4.19 | Momentum Weaver | Pull 5 only on RANGED hits, Knockback 5 on any hit: a hit can push or pull. | Choose per hit: pull an enemy off a husk toward own units; push an enemy off a husk away or out of reach of a carrier. |
| 4.20 | Reach units (Epher 3", Gilded Sentries 2") | Can attack from beyond engagement (1"): an engaged-at-1" test misreads them. | Use the unit's melee range (1 + Reach bonus) in every "can it attack from here" read. |

---

## 5. How this relates to the role-like reads already in `lua/bot.lua`

| Existing read | What it does | Relation to these tags |
|---|---|---|
| `_speed(uid)` (l.575) | effective SPD, **`nil` for a printed-null speed** | Identical to `stationary` (`SPD == nil`). Keep it as the stationary predicate; Forced March / Winged Sandals cannot touch a null stat. |
| `_wants_relic(uid)` (l.1745) | false when the unit has a relic or **Clumsy** | Its Clumsy half IS `cannot_claim`; "has a relic" is the runtime half of `king` (carrier). `claimer` is a PREFERENCE inside the `_wants_relic` set, not a replacement. |
| `S2.role(uid)` (l.15150) | "ranged" when EFFECTIVE RNG > 0, else "melee" (for the relic value table) | Coarser: it calls the three RNG-4 units (Researcher, Woe-Caster, Devourer) and the seven RNG-6 support cards "ranged". Fine for relic values; positional play needs the RNG bands (4 = melee-plus, 6 = support, 8, 10+). Both should read the effective RNG. |
| `M6S1.ITEM_ROLES` (l.8425) + `item_role` | an ITEM's role from its first listed skill: guard / ranged / attack / mobility / caster / aura / support | A parallel taxonomy for attachments. Mapping: guard -> front/bodyguard; ranged -> shooter; attack -> striker; mobility -> mobile; caster -> caster; aura -> aura **but** it also files Pray (economy) and Battle Cry (commander) as "aura"; their positions differ (Pray: before allies move away; Battle Cry: the middle, rank-limited). Shield Wall as "guard" is right (it is 1", not a 6" aura). `AURA_RANGE = 6` is right for Inspire / Pray / Battle Cry but not for Shield Wall. |
| Skill kind table (l.3709: heal / utility / grant / point) | how an AP skill is AIMED | Orthogonal (targeting), not position. |
| Frenzied / Single Minded gate (l.10084) | compelled units act first / take the free action | Same as `compelled`. |

Recommendation: one `Bot.roles(uid)` returning the tag set from the rules in section 1 (printed stats for buying,
effective stats + runtime attachments for play), cached per activation; `_speed`, `_wants_relic` and `S2.role` stay
as the primitives it is built from.

---

## 6. What the briefing got wrong (or left loose)

1. **"Clumsy (cannot claim)"** -- the skill text is **"This unit cannot equip attachments"**: no item, no relic.
   Cannot-claim follows from it (and `lua/endgame.lua:458` refuses the claim directly), but Clumsy also means **no
   item may ever be played on it** -- a deck-building and item-targeting fact, and the Totem and the Sentinel are
   both Clumsy. It still contests husks.
2. **Shield Wall is not a 6" aura** -- it is "while other allies are **nearby**" = 1" (`templates.lua:99`,
   `range = 1`), as is Protection. The Knight of Astaris (the briefing's "astatis") must stand in base contact with
   the units it protects, not "in range" of them in the 6" sense.
3. **"Liena" is not a Seeker** -- the liena deck's Seeker is **Kar-Mamok**; Liena, Who Dreams is its legacy.
4. **"Entrap-like" controllers** -- no unit has such a skill; Entrap the Mind is a 6-echo channel in In'Gor's deck.
5. **"Martyr's Blessing = support/healer"** -- it is a death effect (3", on defeat). The healers are Heal and Bestow
   Regeneration.
6. **"Shooter = RNG >= 6"** (principles 12, phase_3l 7.2) -- all seven RNG-6 cards are 3/1 support units or Seekers;
   RNG 6 is support range. The real shooters are RNG 8+ (14 cards).
7. **Primal Totem** has no ACC, POW, RNG or SPD at all (all null), DEF 8 / HP 8 -- it cannot attack, ever.
8. **Sigrith's Heal** -- the briefing's healer list is right; the engine healed at 6" from RNG 0 where the text says
   nearby (4.5). Settled by the owner's ruling (S123): 1".
9. **Battle Cry is rank-limited** ("of this unit's rank or lower"): the Warfront Commander (elite) cannot order the
   Herald (unique) or Sigrith; the Spirit Shaman (basic) orders basics only.
10. "Pray: 1 echo per ally within 6"" is right, but it **provokes retaliation** and is capped per activation (3; 4 on
    the Prayerbook) -- an engaged Totem that prays is hit first.

---

## 7. Deliverable 1: every unit and Seeker card (generated by `lua roles.lua table`)

Dur = durability (attacks of an ACC 3 / POW 4/2 attacker to kill it); Off = offense (expected damage of one activation vs DEF 12). Stats "-" = null. Decks: the shipped Seeker decks holding the card, with copies.

| Card | Type | Cost | Rank | ACC | DEF | HP | POW | RNG | SPD | Skills | Dur | Off | Decks | Role tags |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Akhenzan Shieldmage | unit | 7 | elite | 2 | 13 | 12 | 3/2 | 8 | 6 | Protection, Resistance | 5.7 | 5.1 | polinore x2, londriel x2 | bodyguard, shooter |
| Arcane Sentinel | unit | 4 | basic | 3 | 12 | 10 | 4/2 | 10 | - | Clumsy, Overwatch 2, Pinpoint | 3.1 | 6.4 | liena x3 | stationary, shooter_long, hold, cannot_claim, anchor |
| Armored Revenant | unit | 5 | basic | 2 | 12 | 12 | 4/2 | 0 | 5 | Cleave, Counterattack | 3.8 | 6.2 | sigrith x3 | front, finisher |
| Astaris Battlemaster | unit | 6 | elite | 3 | 13 | 14 | 4/2 | 0 | 5 | Man-at-Arms, Onslaught | 4.5 | 9.6 | auric x2 | front, striker, brawler |
| Athan, Prime Decimator | unit | 8 | unique | 4 | 13 | 12 | 5/2 | 12 | 5 | Focused Blast, Recoil, Repelled 4 | 3.9 | 7.9 | (not in a shipped deck) | shooter_long, glass_cannon, compelled |
| Auric Evenhand | seeker | 10 | legendary | 4 | 13 | 20 | 5/3 | 0 | 5 | Counterattack, Man-at-Arms, Reforge | 6.5 | 8.6 | auric x1 | king, front, striker, summoner |
| Barrow Defiler | unit | 8 | unique | 3 | 12 | 14 | 6/3 | 0 | 5 | Necrophage, Undertaker 2 | 4.4 | 9.6 | griza x1 | striker, summoner |
| Behemoth Khuyakine | unit | 6 | elite | 4 | 12 | 14 | 5/2 | 0 | 4 | Relocate 2, Resistance, Clumsy | 6.4 | 7.9 | (not in a shipped deck) | mobile, front, striker, cannot_claim |
| Bloodfeast Raptor | unit | 8 | unique | 4 | 12 | 16 | 5/3 | 0 | 10 | Clumsy, Dire 3, Flying, Hit and Run | 5.0 | 8.6 | ingor x1 | mobile, front, tarpit, striker, finisher, cannot_claim |
| Bloodfrenzy Berserker | unit | 7 | elite | 3 | 11 | 16 | 4/2 | 0 | 8 | Berserk 2, Devastate 2, Wild Strike | 4.8 | 8.2 | thundersteps x2, ingor x2 | mobile, front, striker |
| Boneclaw Raider | unit | 6 | elite | 2 | 12 | 12 | 4/2 | 0 | 6 | Dash, Nimble | 3.8 | 6.2 | thundersteps x2, ingor x2 | mobile, flanker, claimer |
| Brighthold Custodian | unit | 5 | basic | 2 | 11 | 10 | 4/2 | 0 | 6 | Distract, Riposte | 3.0 | 6.2 | griza x3 | bodyguard, hold |
| Cabra Mauler | unit | 4 | basic | 3 | 11 | 12 | 3/2 | 0 | 6 | Knockback 4, Wild Strike | 3.6 | 7.0 | auric x3, thundersteps x3 | controller |
| Champion of Drav | unit | 9 | unique | 4 | 13 | 16 | 4/2 | 0 | 8 | Feign Opening, Triumphant | 5.2 | 6.6 | (not in a shipped deck) | mobile, front, brawler, finisher |
| Citadel Crossbowman | unit | 3 | basic | 3 | 11 | 8 | 3/1 | 8 | 6 | Ranged Expert 2, Reload | 2.4 | 4.2 | sigrith x3 | shooter |
| Conclave Artillerist | unit | 4 | basic | 2 | 11 | 8 | 3/1 | 10 | 6 | Pinpoint, Spell Strike | 2.4 | 4.2 | londriel x3 | shooter_long, caster |
| Conclave Scholar | unit | 4 | basic | 1 | 10 | 8 | 3/1 | 6 | 6 | Empower Spell, Essence Binder 2 | 2.4 | 4.0 | polinore x3 | shooter_short, finisher, caster |
| Countess Morrida Umberland | seeker | 10 | legendary | 3 | 13 | 14 | 4/2 | 8 | 6 | Curse 4, Necromancy | 4.5 | 6.4 | morrida x1 | king, shooter, hostile_aura, summoner |
| Cursehost Boar | unit | 2 | basic | 1 | 11 | 6 | 3/1 | 0 | 8 | Clumsy, Death Throes 3, Dire | 1.8 | 4.0 | ingor x3 | mobile, tarpit, death_effect, cannot_claim, flanker, screen |
| Dead-at-Arms | unit | 3 | basic | 2 | 12 | 10 | 3/1 | 0 | 6 | Persist, Swarm | 3.4 | 4.2 | vorendal x3, morrida x3 | swarm, hold, screen |
| Deadeye Archer | unit | 3 | basic | 2 | 11 | 8 | 3/1 | 8 | 6 | Deadly Shot, Persist, Ranged Only | 2.7 | 4.2 | vorendal x3, morrida x3 | shooter, hold |
| Disciple of Anush-Vah | unit | 3 | basic | 1 | 11 | 8 | 3/1 | 6 | 6 | Curse 3, Essence Binder 2 | 2.4 | 4.0 | vorendal x3 | shooter_short, finisher, hostile_aura |
| Discordant Voice | unit | 2 | basic | 1 | 10 | 8 | 3/1 | - | 6 | Unleash, Dire | 2.4 | 4.0 | (not in a shipped deck) | tarpit, hold, screen |
| Disgraced Kinship | unit | 3 | basic | 2 | 11 | 10 | 3/1 | 0 | 6 | Onslaught | 3.0 | 6.3 | griza x3 | brawler, screen |
| Duskwood Prowler | unit | 7 | elite | 4 | 12 | 12 | 4/2 | 0 | 8 | Ambush 2, Nimble | 3.8 | 10.6 | vorendal x2 | mobile, glass_cannon, early |
| Epher, the Setting Sun | unit | 8 | unique | 3 | 13 | 16 | 5/3 | 0 | 4 | Reach 3, Sweep | 5.2 | 8.4 | griza x1 | slow, front, striker, brawler |
| Farsight Ambusher | unit | 6 | elite | 3 | 12 | 10 | 3/1 | 12 | 6 | Ambush, Pinpoint | 3.1 | 6.4 | thundersteps x2 | shooter_long, early |
| Fleshripper | unit | 6 | elite | 3 | 12 | 18 | 5/2 | 0 | 5 | Clumsy, Death Throes 4, Energy Drain 2 | 6.2 | 7.6 | ingor x2, morrida x2 | front, striker, death_effect, cannot_claim |
| Gateway Guardian | unit | 9 | unique | 3 | 15 | 16 | 5/3 | 0 | 5 | Protection 2, Resistance, Spell Immunity | 8.4 | 8.4 | londriel x1 | front, bodyguard, striker |
| Gilded Sentries | unit | 7 | elite | 3 | 14 | 14 | 5/2 | 0 | 5 | Sentinel, Reach 2 | 4.7 | 7.6 | (not in a shipped deck) | front, striker, hold |
| Griza, Lingering Wound | seeker | 10 | legendary | 4 | 16 | 14 | 5/3 | 0 | 6 | Soul Sacrifice, Spirit Master | 5.0 | 8.6 | griza x1 | king, front, striker, commander, caster |
| Herald of Salvation | unit | 8 | unique | 3 | 13 | 18 | 5/3 | 0 | 8 | Flying, Martyr's Blessing 5, Protection 3 | 5.8 | 8.4 | sigrith x1 | mobile, front, bodyguard, striker, death_effect |
| In'Gor, the Spiritbound | seeker | 10 | legendary | 3 | 12 | 16 | 5/3 | 6 | 6 | Death's Whisper, Essence Binder 3, Regeneration 2 | 5.6 | 8.4 | ingor x1 | king, shooter_short, finisher |
| Irynia and Aratan | unit | 8 | unique | 4 | 12 | 14 | 4/2 | 0 | 8 | Command Beast, Aura of Swarm, Dash | 4.4 | 6.6 | (not in a shipped deck) | mobile, aura, commander, flanker |
| Kar-Mamok | seeker | 10 | legendary | 2 | 12 | 14 | 6/4 | 0 | 6 | Mystic Reverberation, Shielded 2 | 11.7 | 10.2 | liena x1 | king, front, striker, caster, hold |
| Knight of Astaris | unit | 5 | basic | 2 | 13 | 12 | 4/2 | 0 | 5 | Protection, Shield Wall | 3.9 | 6.2 | sigrith x3 | front, bodyguard, aura |
| Liastrum Accumulator | unit | 3 | basic | 1 | 10 | 8 | 3/1 | 0 | 5 | Spell Focus, Catalyst 2 | 2.4 | 4.0 | (not in a shipped deck) | caster, hold, screen |
| Londriel, Spellwarden | seeker | 10 | legendary | 4 | 14 | 16 | 5/3 | 8 | 6 | Riposte, Spell Immunity | 5.3 | 8.6 | londriel x1 | king, shooter |
| Masarin Deathsinger | unit | 5 | elite | 2 | 11 | 10 | 3/2 | 6 | 6 | Mockery 2, Jinx | 3.0 | 5.1 | (not in a shipped deck) | shooter_short, hostile_aura |
| Mashr | unit | 2 | basic | 1 | 10 | 6 | 2/1 | 0 | 6 | Convoke Fallen | 1.8 | 3.0 | (not in a shipped deck) | death_effect, screen |
| Momentum Weaver | unit | 6 | elite | 3 | 13 | 10 | 4/2 | 10 | 6 | Knockback 5, Pull 5 | 3.2 | 6.4 | polinore x2 | shooter_long, controller |
| Muq'Tovor, Bodybreaker | unit | 9 | unique | 4 | 12 | 18 | 5/3 | 0 | 6 | Regeneration 3, Rend 5 | 6.6 | 11.8 | thundersteps x1 | front, striker, brawler |
| Murder of Shriekers | unit | 3 | basic | - | 12 | 6 | -/- | - | 8 | Overrun 2, Flying, Phasing | 2.5 | 0.0 | (not in a shipped deck) | mobile, non_combatant, claimer |
| Nariev, Master of the Grotesque | unit | 7 | unique | 3 | 13 | 12 | 3/2 | 10 | 6 | Call Spellbound, Swap Spellbound | 3.9 | 5.2 | liena x1 | shooter_long, summoner |
| Paxos Gorehorn | unit | 3 | basic | 3 | 9 | 12 | 4/2 | - | 8 | Frenzied | 3.4 | 6.4 | liena x3 | mobile, compelled, flanker, screen |
| Polinore, Prime Archivist | seeker | 10 | legendary | 4 | 13 | 14 | 4/3 | 12 | 6 | Dual Spell, Empower Spell, Pinpoint | 4.5 | 7.3 | polinore x1 | king, shooter_long, caster |
| Primal Totem | unit | 2 | basic | - | 8 | 8 | -/- | - | - | Clumsy, Inspire, Pray 3, Rally | 2.2 | 0.0 | auric x3, thundersteps x3 | stationary, non_combatant, aura, economy, anchor, cannot_claim |
| Reckless Researcher | unit | 6 | elite | 3 | 11 | 12 | 3/2 | 4 | 6 | Overwhelm | 3.6 | 5.2 | liena x2 | controller |
| Revalis Penitent | unit | 5 | elite | - | 10 | 9 | -/- | - | 4 | Bestow Regeneration 2, Decaying 2, Noxious Fumes 2 | 2.6 | 0.0 | griza x2 | slow, non_combatant, aura, hostile_aura, healer, compelled |
| Rogarth, the Breaker | unit | 9 | unique | 4 | 14 | 16 | 6/2 | 0 | 8 | Cleave, Dash, Devastate 2 | 5.3 | 9.4 | auric x1 | mobile, front, striker, finisher |
| Sek'Takar, Scarred Arsonist | unit | 9 | unique | 3 | 11 | 16 | 5/3 | 8 | 6 | Bombardment 3, Pinpoint | 4.8 | 10.2 | liena x1 | shooter |
| Sestinar, the Silent | unit | 9 | unique | 5 | 13 | 12 | 5/3 | 0 | 8 | Ambush 2, Hit and Run, Spell Immunity | 3.9 | 12.8 | vorendal x1 | mobile, glass_cannon, finisher, early |
| Sigrith Andravos | seeker | 10 | legendary | 5 | 15 | 18 | 5/3 | 0 | 5 | Aura of Fortitude, Heal 3, Smite | 6.2 | 9.6 | sigrith x1 | king, front, striker, brawler, aura, healer |
| Siro, Hand of Law | unit | 8 | unique | 3 | 13 | 16 | 4/2 | 6 | 4 | Fervor 2, Soul Tithe 3 | 5.2 | 6.4 | (not in a shipped deck) | slow, shooter_short, economy |
| Soulwhisperer | unit | 7 | elite | 4 | 12 | 10 | 4/2 | 12 | 6 | Curse 3, Essence Binder 3, Pinpoint | 3.1 | 6.6 | ingor x2 | shooter_long, finisher, hostile_aura |
| Spellbound Bahig'udjin | unit | 2 | basic | 1 | 10 | 8 | 3/1 | 0 | 5 | Protection 2 | 2.4 | 4.0 | polinore x3 | bodyguard, screen |
| Spellbound Devourer | unit | 8 | unique | 4 | 13 | 16 | 4/2 | 4 | 5 | Essence Binder 3, Melee Expert 2, Pull 4 | 5.2 | 10.6 | polinore x1 | front, striker, finisher, controller |
| Spellbound Gargoyle | unit | 3 | basic | 1 | 12 | 8 | 3/1 | 0 | 8 | Flying, Nimble | 2.5 | 4.0 | polinore x3 | mobile, flanker, claimer, screen |
| Spirit Shaman | unit | 4 | basic | 1 | 10 | 12 | 3/1 | 6 | 6 | Battle Cry, Heal 2 | 3.5 | 4.0 | ingor x3 | shooter_short, healer, commander |
| Stitched Corpse | unit | 2 | basic | 2 | 8 | 8 | 2/1 | 0 | 3 | Clumsy, Resistance, Swarm 2 | 3.1 | 3.1 | vorendal x3, morrida x3 | slow, swarm, cannot_claim, screen |
| Tarok Beast | unit | 2 | basic | 2 | 11 | 10 | 3/1 | 0 | 10 | Clumsy, Swarm | 3.0 | 4.2 | thundersteps x3 | mobile, swarm, cannot_claim, flanker, screen |
| Thaumite Mercenary | unit | 4 | elite | 3 | 12 | 12 | 3/2 | 0 | 6 | Expertise, Arcane Precision | 3.8 | 5.2 | (not in a shipped deck) | caster |
| Thrice Murdered | unit | 8 | unique | 4 | 12 | 15 | 5/3 | 0 | 8 | Energy Drain 3, Flying, Phasing | 7.1 | 8.6 | morrida x1 | mobile, front, striker |
| Thundersteps | seeker | 10 | legendary | 5 | 12 | 20 | 7/3 | 0 | 6 | Berserk 2, Cleave, Devastate 3 | 6.2 | 11.9 | thundersteps x1 | king, front, striker, finisher |
| Tragedy of Greed | unit | 3 | basic | 2 | 11 | 8 | 4/2 | 0 | 6 | Jinx | 2.4 | 6.2 | griza x3 | screen |
| Tragedy of the Wronged | unit | 7 | elite | 3 | 11 | 10 | 4/2 | 0 | 6 | Draining Presence, Phasing | 3.8 | 6.4 | griza x2 | tarpit |
| Truestone Exemplar | unit | 7 | elite | 3 | 14 | 16 | 4/2 | 0 | 5 | Ironclad 2, Protection 2, Shield Wall | 5.3 | 6.4 | auric x2 | front, bodyguard, aura |
| Twinblades Skirmisher | unit | 4 | basic | 2 | 12 | 10 | 3/2 | 0 | 8 | Hit and Run, Onslaught | 3.1 | 7.6 | auric x3 | mobile, glass_cannon, brawler, finisher, claimer |
| Umberland Shade | unit | 3 | basic | 1 | 11 | 10 | 3/1 | 0 | 8 | Flying, Phasing | 3.8 | 4.0 | morrida x3 | mobile, flanker, claimer, screen |
| Uncaged Experiment | unit | 3 | basic | 2 | 11 | 8 | 3/1 | 0 | 5 | Nimble, Single Minded | 2.4 | 4.2 | liena x3 | mobile, compelled, flanker, screen |
| Valcarist Priest | unit | 4 | basic | 1 | 11 | 8 | 3/1 | 6 | 6 | Heal 2, Pray 3 | 2.4 | 4.0 | sigrith x3, londriel x3 | shooter_short, healer, economy |
| Virtahn Battlecaster | unit | 6 | elite | 3 | 13 | 12 | 4/2 | 0 | 6 | Empower Spell, Spell Strike | 3.9 | 6.4 | londriel x2 | caster |
| Vorendal, the Dreadheart | seeker | 10 | legendary | 5 | 13 | 18 | 6/3 | 0 | 5 | Aura of Fear 2, Onslaught, Regeneration 2 | 6.5 | 15.3 | vorendal x1 | king, front, striker, brawler, hostile_aura |
| Warden's Lancer | unit | 5 | basic | 2 | 13 | 10 | 3/2 | 0 | 8 | Riposte, Spell Strike | 3.2 | 5.1 | londriel x3 | mobile, caster, flanker, claimer |
| Warfront Commander | unit | 6 | elite | 2 | 13 | 12 | 4/2 | 0 | 6 | Battle Cry, Inspire 2 | 3.9 | 6.2 | sigrith x2 | aura, commander |
| Woe-Caster Shaman | unit | 6 | elite | 3 | 11 | 14 | 4/2 | 4 | 7 | Witchcraft | 4.2 | 6.4 | liena x2 | caster |

    TAG COUNTS: anchor 2; aura 7; bodyguard 7; brawler 8; cannot_claim 8; caster 10; claimer 6; commander 4; compelled 4; controller 4; death_effect 4; early 3; economy 3; finisher 12; flanker 9; front 23; glass_cannon 4; healer 4; hold 8; hostile_aura 6; king 10; mobile 20; non_combatant 3; screen 14; shooter 6; shooter_long 8; shooter_short 7; slow 4; stationary 2; striker 20; summoner 4; swarm 3; tarpit 4
    NO JOB TAG: none
    CARDS: 76
