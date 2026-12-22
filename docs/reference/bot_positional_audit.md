# Code audit: lua/bot.lua against the 26 rules of positional_play_principles.md (Hard; Normal where it differs)

> **Names.** Written before 2026-11-20: "Hard" here is the scripted bot with code key `hard` (today's menu Normal) and
> "Normal" is code key `normal` (off the menu); today's menu Hard is Claude through the connector.

Read-only audit, 2026-11-14. Line numbers are lua/bot.lua as it stands at commit 98e1964.
Verdicts: NONE / PARTIAL / EXISTS. Tally: **NONE 12, PARTIAL 13, EXISTS 1.**

How a Hard decision is made, in one paragraph (this explains most of the table): every prompt builds Normal's ordered
answer list, Hard re-ranks or filters parts of it, and `Bot.tick` (16551) sends the FIRST untried answer. There is no
search and no position score. The action menu (`_action_answers_normal` 5621) is a fixed order: [Frenzied charges] ->
at most one spell -> attacks / attack skills (by target) -> charges (ONLY when no attack is possible and AP >= 2) ->
Battle Cry -> heals -> [utilities if AP == 1] -> point skills -> moves (toward `Bot.move_goal`) -> [utilities if AP >= 2]
-> End. `H.action_answers` (4655) only re-sorts the attack block among attack slots and the charge block among charge
slots (H.splice 4433), then DROPS some entries (husk holder's moves/charges, risky engaged shots, Kar-Mamok's non-kill
charges, overlapping damage spells). It never moves a charge below a move, never adds a move, never scores a position.

## The 26 rules

| # | Rule | Verdict | Code (function, line) | What the code actually does |
|---|---|---|---|---|
| 1 | Concentration | NONE | `Bot.move_goal` 1767, `H.move_goal` 4981, `Bot._sample_moves_raw` 2188 | Nothing counts friends before a unit enters enemy reach. Each unit independently walks to its own goal (a husk from `H.assignment`, else the enemy with best `0.5*kill_value/(1+eta)`), stopping 0.5" from contact. |
| 2 | Local superiority | NONE | `Bot.attack_profile` 1010, `H.value` 4256 | Only one-ply attacker->target odds. No per-place sum of damage either side can bring. |
| 3 | Threat-range dance | NONE | `_sample_moves_raw` 2188 (sort by `remaining` 2315) | Move candidates are ranked only by distance remaining to the goal (+ hazard cost). Enemy reach is never read for a destination. |
| 4 | Trade up / own exposure | PARTIAL | `H.retaliation_death_p` 4561; RETALIATION_GUARD 4035/4737; `Bot.HARD.POINT_SKILL_RETALIATION` 11882; Feign Opening 918; M7 Trial/Pact/Bargain plans | Exposure is priced in exactly three places: an ENGAGED unit's ranged shot / ranged attack skill is dropped when the free hits kill it at >= 25%; point skills price leaving engagement; a few spell plans price the ally. Charges and moves carry NO exposure term; Counterattack is never read (the profile explicitly does not model retaliation, 672-676). |
| 5 | Finish what you start | PARTIAL | `H.value` 4256 (chip on CURRENT hp), `H.unit_order` 4786, `H.spell_overlaps` 4614, ONSLAUGHT_SWITCH_P 4000 | Per attack: damaged targets score higher, a kill scores the full kill value; units that can attack well activate first. No cross-unit "can the remaining activations kill X this round". |
| 6 | Activation economy / hold | PARTIAL | `H.unit_order` 4786 (HUSK_LATE 4833), `M7.order_late` 9200 | Some units are pushed to the late tail (can reach a husk this round; a live Shielded unit; a Spirit Master with Spirits to act). End is always the LAST menu entry; no hold. Enemy unactivated count is never read. |
| 7 | Urgent before big | NONE | `H.unit_order` 4786 | Order reads only what a unit can hit now (or charge). Its own risk of dying is not read. |
| 8 | Order inside the group | PARTIAL (one special case) | `M7.order_late` 9211 | Only: a Spirit Master goes after its Spirits. Pray / Inspire / heals / blockers do not affect order; the Totem scores nil and falls to Normal's "distance to goal" tail (5817-5829). |
| 9 | Last activations decide claims | EXISTS | HUSK_LATE 3979 / 4833; `H.value` claimant +20 4258; charge deny 4719; `H.move_goal` claimant +20 5033 | A unit that can reach a husk this round goes last; a claimant is +CLAIM_DENY_VALUE as a target, so units that can hit it rank early. |
| 10 | Initiative by stake | NONE | `H.initiative_card` 9044, `M6S1.initiative_answers` 8990, `Bot.GENERIC` 7398/7417 | Hard bids its costliest SPARE card whenever it holds one; with none it passes (challenger) / forfeits (holder). The stake is never read. (Normal: bids only when behind on mastery, `M6S1.spare_bid` 8954.) |
| 11 | Front line | NONE | -- | No unit role exists for movement, deploy or the menu. |
| 12 | Shooters | PARTIAL (weak) | RETALIATION_GUARD 4737; `S3.value` RANGED_ENGAGED 14506 | The only shooter-aware rules: an engaged shooter does not shoot into lethal free hits; a push/pull prefers not to leave an enemy engaged with a bot shooter. A shooter's move goal is still base contact; charges are offered whenever it has no shot (Q1). |
| 13 | Support | PARTIAL | heals 5746; utilities gate 5749-5776; `M6S1.target_score` "aura"/"caster" 8536-8539 | Heal is offered (after attacks and charges) when an ally is damaged; Pray / Curse etc. only when NO attack or charge is offered. Aura ITEMS go to the unit with most allies near. No support positioning. |
| 14 | Stationary units | NONE | `_deploy_select_answers_normal` 8086, `H.deploy_select` 8137 | Stationary units are staged like any other (cheapest first) and placed by the same corner fan. Nothing asks whether its reach covers a husk. |
| 15 | King safety | PARTIAL | `Bot.kill_value` carrier swing 1137; CAREFUL_RETREAT 4013 (OFF); FRAGILE_CARRIER 4135 (OFF); `M7.shield_seeker` 10672 + karmamok 4739; CONTEST_PENALTY 4005 | Enemy carriers are valued +10 as targets. Own carriers / Seeker: both retreat rules exist but ship OFF (measured worse); the only live rule is that Kar-Mamok (a Shielded Seeker) charges only to kill. |
| 16 | Units that cannot do a job | PARTIAL | `_wants_relic` 1745; `H.assignment` 4929; `H.holding` 4533 | Clumsy units and carriers cannot be claim goals, but Hard DELIBERATELY assigns them husks to contest (+1.5 activations penalty). No "reserve" notion for a unit out of reach. |
| 17 | Stay connected | NONE | -- | No distance-to-friends term anywhere in move, charge or deploy. (Deploy anchors 8239 put reinforcements next to a unit, but only to reach a husk.) |
| 18 | Screening / blocking | NONE | `Bot.route_moves` 1923 | Bases are only obstacles to route around. |
| 19 | Terrain | PARTIAL | `Bot.hazard_cost` 1494, `Bot._hazard_rank` 1584, `Bot._hazard_charges` 1627, `Bot.deploy_points` wet points 7319 | Hazardous is priced (1.5" a damage point) in moves, charges and deploy, except inside a husk goal's claim range (1598). Boosting, walls as cover, LoS denial: not read (Boosting only enters through effective SPD). |
| 20 | Prophylaxis | PARTIAL | claimant terms (H.value, charge deny, deploy DEPLOY_DENY_INCHES 4024/8312); `H.holding` contest 4533; `P.plan_telekinesis` 12138; `S3.value` HUSK term 14481 | The enemy's next CLAIM is answered (target it, engage it, stand on the husk, pull/push it off). The enemy's next KILL is never read. |
| 21 | Do not overextend | NONE | HUSK_MAX_ETA 4004 | Only cap: a husk more than 5 activations away is not assigned. Nothing compares the unit's arrival with the group's. |
| 22 | Ahead: simplify / behind: complicate | PARTIAL (kill side only) | `Bot.kill_value` KILL_WIN_BONUS 1147; `M7.drop_feeders` 10731 | A kill that wins the game is +100; a Decaying unit is not staged when its certain death wins it for the opponent. Nothing changes the bot's own play when ahead or behind. |
| 23 | Count the race | PARTIAL (same reads) | as 22 | No projection of claims/kills for either side. |
| 24 | Respect the open hand | NONE | profile "NOT modelled" 672; S3.landed 14420 | Opponent echo / hand is never read (no `State.players[_other(pk)].echo/hand` anywhere); Protection and swifts are explicitly not modelled. |
| 25 | Your hand is tempo | PARTIAL | `H.deploy_select` 8137; `H.echo_reserve` 4878; `_castable` 3150 | Hard keeps the cheapest DAMAGE spell affordable once 3+ own units are on board/staged. Otherwise the reserve keeps echo FOR the next unit, never for a spell. No check for spending cards on a doomed unit. |
| 26 | Bids as mixed strategy | NONE | `H.initiative_card` 9044 | Always the costliest spare card, deterministic; never echo; the opponent is not read. |

## Q1. Why a ranged unit charges instead of move-then-shoot

1. `Bot.legal_actions` (2397) with `moves_unless_attack = true` (5625): no target in range -> charges are enumerated
   for every enemy the charge door accepts (2422-2437), and moves are sampled.
2. `_action_answers_normal` (5726-5733): charges are inserted when `#attacks == 0 and skill_attacks == 0 and AP >= 2`
   -- BEFORE the moves (5766). No read of RNG, role, or "could I shoot after one move".
3. `H.action_answers` (4701-4725) re-ranks charges only among charge slots by `H.score(uid, t, "melee", nil,
   {charging=true})` -- the shooter's MELEE profile (3 dmg for the Crossbowman), plus hazard and claimant terms. Moves
   stay after the charges. Nothing is dropped for a shooter (the only charge drop is Kar-Mamok's, 4746).
4. `H.unit_order` (4805-4826) also gives a unit with a legal charge `0.8 * charge score`, so the shooter activates early.
5. Even the move answer would not help: the move goal is the enemy itself and the sampler stops 0.5" from contact
   (2203). There is no "stand at RNG" goal. Move-then-shoot happens only by accident (a full-SPD step happens to bring a
   target into range, then the next decision has an attack).

## Q2. Lone charges / walking into groups

No term counts enemies that can reach a destination. Charge score = `H.value` of the charging attack (4256, 4710) +
claimant deny; move score = `remaining` (2294/2315) + hazard. Counterattack/retaliation are not in the attack profile
(672-676: "NOT modelled ... retaliation"). The S89 **retaliation guard** (RETALIATION_GUARD 4035, applied 4737-4763)
guards exactly one thing: a RANGED attack (plain shot, and since fix round 2 a ranged attack skill) by a unit that is
ALREADY ENGAGED is dropped when `H.retaliation_death_p` (4561; the engine's `check_retaliation` set, convolved) kills the
shooter at >= 0.25. S92 reused it for point skills (11882). It says nothing about charges or moves.

## Q3. Move goal for a relic carrier and the Seeker

`H.move_goal` (4981): (1) a held husk -- impossible for a carrier, `H.held_husk` requires `_wants_relic` (4479);
(2) `H.assignment` (4915): carriers and Clumsy units ARE assigned husks (cost eta + CONTEST_PENALTY 1.5), so a carrier is
sent to CONTEST a husk up to 5 activations away (this is F22's 27" husk); (3) CAREFUL_RETREAT corner -- code exists
(5004-5021: carrier or a unit whose death loses the game -> own deployment corner) but the switch ships **false**
(4013, measured 69.0% vs 75.5%); (4) Spirit Master standoff (9229); (5) the enemy with best `0.5*kill_value (+20 if
claimant) / (1+eta)`. The Seeker has no goal rule of its own. `M7.fragile_carrier` (10020: carrier <= 10 hp, unengaged,
stays: its moves and charges dropped, 4728) also ships **false** (4135). `H.holding` (4533) can keep a carrier still only
as a contester (in claim range, unengaged, an enemy claimant within 12"). Normal: nearest enemy, or a nearer husk only
when `_wants_relic` (1789) -- so in Normal a carrier never walks to a husk.

## Q4. What it stages and echo kept

Normal (8086): seeker first, then every deployable card cheapest first, then `done_staging`; tick takes the first, so it
stages until nothing is affordable. Hard (8137): the same list, but once >= DEPLOY_SPELL_UNITS (3) own units are on the
board or staged, a unit is dropped if `echo - cost < cheapest damage spell` (H.cheapest_damage_spell 8119: tier 0, not a
heal, not excluded); then `M7.drop_feeders` (10731). Echo for heals/wards/buffs is never kept. The in-round reserve
`H.echo_reserve` (4878) = cheapest unit card - next round's income, used by `_castable` (3162): it protects the NEXT
unit, not a spell. It never declines a stationary unit and never checks that a staged unit has a legal point (F5).

## Q5. Initiative bid

`M6S1.initiative_card` (8938) -> Hard with BID_INITIATIVE_ALWAYS (4072, true) -> `H.initiative_card` (9044): the
costliest card in hand for which `M6S1.spare` -> `Bot.dead_for` -> `M7.spare` (9120) is true (a spell the bot never
casts, an unplayable reaction swift, a second copy of a shared-plan card), ties by name; as challenger and as holder.
No spare card -> `{}` -> generic "pass" (challenger, 7398) / "forfeit" (holder, 7417). So "bid vs pass" in the
catalogue's games is purely "did the hand hold a dead card". Normal: same card, only when behind on mastery (8954).

## Q6. Hold / pass and H.unit_order

No hold: End is always last (5777) and the tick takes the first answer; the only deliberate "do nothing" is
`H.holding` dropping moves/charges (4744) and the OFF fragile-carrier rule. `H.unit_order` (4786) sorts by:
`M7.order_late` -> late tail; else best `H.plain` value of 2 AP of plain attacks on a current target, descending; else
`0.8 *` best charging score among enemies within 2xSPD that pass `Movement.validate_charge`; else a relic-capable,
non-holding unit whose husk goal is reachable this round -> late tail (HUSK_LATE); else nil -> Normal's order (5814:
attack-now 0 / can-charge 1 / other 3, then distance to move goal). Nothing reads the enemy's unactivated units.

## Q7. After a ranged shot with 1 AP

Next menu: if a target is still in range and Reload is not spent, the attack again (attacks precede moves). With Reload
spent (or no target): with AP == 1 a utility that passes its gate first (5760), then point skills, then moves from
`Bot.sample_moves(uid, Bot.move_goal(uid))` -- toward the goal (an enemy, stop 0.5" from contact). No distance keeping.
This is F21 / F13.

## Q8. Deploy fallback

Confirmed: `H.deploy_place` 8334 `if not entry or #H.husks() == 0 then return normal_fn(d)`. The forward anchor rings
(8239, round 2+) are therefore never even generated with no active husk. Normal's fan (`Bot.deploy_points` 7304):
from the zone corner, radii 2.5, 4.0, 1.6, 5.0" (outer loop) x angles 45, 25, 65, 10, 80 deg (inner), first `limit`
(3) legal points, dry before Hazardous. No role is read anywhere in deploy (the only "role" reads are for ITEMS).
When husks exist, Hard ranks every candidate by centre distance to the nearest open husk (minus 6" for a husk an enemy
claimant would take), nothing else.

## Q9. Short moves / dithering

Code paths that produce short moves:
- the fan's three fractions 1, 0.66, 0.33 of `run` (2265); full-run points are tried first but any that fail
  `validate_move` (path longer than SPD round an obstacle, an overlap at the end point) drop out;
- `run = min(spd, stop)` (2204), `stop` = centre distance - both radii - 0.5" (enemy contact or the husk base, not the
  claim halo);
- MOVE_SAMPLE_CALLS = 10 (59): 7 angles at frac 1 then only 3 more calls (0.66 at 0, +30, -30);
- the budget break `spent + PATH_NODE_CAP(600) > 900` (2273): ONE path search over 300 expansions stops the fan;
- hazard pricing (`_hazard_rank` 1584): with any Hazardous piece on the board, score = remaining + 1.5 x (move damage
  + stay damage); a shorter dry point beats a full wet one, and the fan keeps sampling until 3 DRY points;
- `Bot.route_moves` (1923): walks min(SPD, route length) x {1, 0.66, 0.33}, `remaining` measured ALONG the route, so a
  leg that bends backward can rank first; the route hint (1846) makes a unit ask the route FIRST for the next decision.

(a) SPD-10 Beast moving 6.6" twice toward a husk 23" away (F6, "south of the hazard piece"): 6.6 = 0.66 x 10 exactly,
the second leg at about -30 deg, i.e. the fan's call 8-10 points. Most likely: the Hazardous lever -- every frac-1
point's chord (or end) touched the Hazardous piece and lost to a dry 0.66 point by more than its 3.4". Second
candidate: the frac-1 points failed `validate_move` (or a search tripped the 900 budget). Reproduce by reading
`Bot._last_sample` and each candidate's `hazard` in the play console.
(b) 1.4" then 1.8" back (F16): enemies 4-5" away make `run` ~ 3.5-4.5", so 0.33 of it ~ 1.4" when the contact points are
illegal (bases crowding the target; consistent with no charge being offered: the charge door refused too). The step back
is most likely a routed leg (remaining measured along a detour round a base or wall, the route hint asking it first), or
a goal flip between the two decisions (`H.move_goal` is recomputed every decision; `H.assignment` is a greedy global
pairing, so moving one unit can reassign husks, and `v/(1+eta)` changes when eta's ceil steps).

## Q10. Mastery totals

Read in: `Bot.kill_value` (1136-1148: carrier swing clamped at the owner's mastery; +100 KILL_WIN_BONUS when the kill
reaches 40 with a strict lead -- flows into every H.value, hazard_value, P.unit_value); `M7.drop_feeders` (10735);
`M7.rush_answer` "game" (10354, REACT_RUSH off); CAREFUL_RETREAT (5013, off); Normal's bid `M6S1.spare_bid` (8955; Hard
bypasses it). Nothing changes movement or caution when ahead or behind.

## Q11. Knockback distance

The catalogue's "always no push" is an OUTCOME, not missing code. `Bot.SPECIFIC.knockback_decision` (14218, "no push")
is wrapped by `S3.forced_answers` (14610, 14828) for Normal and Hard: `S3.forced_choice` (14531) tries every whole inch
1..min(max_inches, 5) along the engine's push line (`Movement.forced_move_stop`), scores each stop with `S3.value`
(14473: -10 per husk claim range the target stands in, -3 per damaged bot ally it stays engaged with, -2 per bot shooter
it stays engaged with, +1 per bot unit that can reach it -- +6 each when one of them can kill it), and pushes only when
strictly better than 0. Returns 0 if the pending hit already kills. For F8, a 5" push off the husk should gain +10 unless
the stop stayed in claim range (direction is away from the attacker, possibly across the husk) or the lost REACH terms
outweighed it (+6 per reacher when the target is killable). Needs the board to settle; the code path is there.

## Q12. Existing notions to reuse

- ranged / RNG: `S2.role` 15150 (effective RNG > 0 -> "ranged"); `M6S1.target_score` 8523; `S3.reach` 14450 (SPD + RNG
  or SPD + engagement, exhausted -> nil: a ready-made "can reach next" read); `S3.value` 14506; `_m7` item fit 10056;
  copy-skill rank 13292; relic table rows `{ melee, ranged }` 14991-15026; `Combat.ranged_eligibility` use 2703.
- stationary: `_speed` 575 (nil = stationary).
- carrier: `_wants_relic` 1745; `_m7_carrier` 9285; `Bot.kill_value` carrier flag 1126; `M7.fragile_carrier` 10020;
  CAREFUL_RETREAT block 5006.
- seeker: `_m7_is_seeker` 9280; `seeker_card` reads 5534, 6051, 7974, 8088, 8159, 8830; `M7.shield_seeker` 10672.
- fragile / at-risk: FRAGILE_HP 4136; `H.retaliation_death_p` 4561; `P.engaged_at` 11938 (any enemy engaging a point);
  `P.husk_contested` 12098; `P.nearby_value` 12625; BARGAIN "spent and engaged by a fresh enemy" 9720.
- Clumsy / cannot claim: `_wants_relic` 1756; CONTEST_PENALTY 4929; `H.holding` 4533.
- support / aura: Bot.M6S1.ITEM_ROLES 8425 ("aura": Inspire, Pray; "caster"); aura reach 6" 8462; skill kinds 3709-3711
  (Heal "heal", Pray "utility"); `M6S1.allies_near` (used 8539).
- value scale: `Bot.kill_value` 1114, `H.value` 4256, `Bot.attack_profile` 1010.

## Where the catalogue or the principles file misdescribe the code

1. **Knockback (catalogue F8, proposal item 6 "Knockback as a push" as a bug):** a scored push policy exists since S93
   (`S3.forced_choice` 14531). It chose 0; the fault is in its scoring or the push line, not a missing feature.
2. **Clumsy units to husks (F25):** intended -- Hard assigns non-claimers to CONTEST husks (`H.assignment` 4929,
   CONTEST_PENALTY), not "as if they could claim".
3. **Carrier retreat:** both rules the proposal asks for already exist as switches -- CAREFUL_RETREAT (corner retreat,
   4013) and FRAGILE_CARRIER (stay put, 4135) -- and were measured worse and shipped off. A new carrier rule must beat
   those measurements, or explain why the harness could not see the gain.
4. **Initiative (F14):** not "the wrong moments"; Hard has no notion of moment at all: it bids iff a dead card is in hand.
5. **"It never waits" (section C):** HUSK_LATE / M7.order_late do defer some units; there is no hold, though.
6. **Spells unused (F29):** echo is spent at deploy (cheapest units first until nothing is affordable); only a damage
   spell is ever reserved, and only after 3 units. A heal / buff deck therefore never has echo at activation time.
7. Principles rule 9's "already partly built in S89" is accurate; the proposal's "a shooter ... ends its activation at
   range" has no anchor in current code (no RNG read in movement at all).
8. Easy is not relevant to any rule above; Normal differs from Hard only where noted (goal, order, bid, deploy, no
   re-rank / retaliation guard).
