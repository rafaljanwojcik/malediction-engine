# Positional play: what any experienced player of such games knows, in Malediction's terms

> **Why this exists.** Owner, 2026-11-15, after the first play-test catalogue (`docs/progress/phase_3l.md`): *"much of
> this seems to me like common sense and knowledge for anyone who played games similar to this"*; research "strategies
> for optimal play in positioning games, like chess, Go, and more modern games with hidden information". This file is
> that research plus plain reasoning, written as rules a bot can be checked against. It extends
> `bot_strategy_notes.md` (the Malediction-specific notes the code-key `hard` bot, today's Normal, was built on). Sources at the end; where a rule is my
> own reasoning from the rules of the game it says so. **Each rule ends with a check** -- a question the bot's code
> either answers or does not.

The game, in the terms that matter: alternating activations (one unit each, 2 AP), a round ends when both sides have
activated everything; claims happen at the END of the round from where units STAND; a kill pays its cost, a relic
pays 10 and its carrier's death costs 10; 40 wins. Threat range is known exactly: a melee unit reaches 2 x SPD + 1"
by charge (one attack) or SPD + 1" for two attacks; a shooter reaches SPD + RNG for one shot.

## 1. Force: never fight alone, never fight fair

1. **Concentration / defeat in detail** (every wargame text; chess: "an attack needs the coordination of several
   pieces, isolated attacks are easily repelled"; Go: "make a fist before striking"). A unit that arrives a round
   before its friends fights the whole enemy alone and then the friends do the same. Arrive together or not at all.
   *Check: before a unit enters enemy threat range, does anything count the friends that can act there this round?*
2. **Local superiority.** Fights are decided where they happen, not by army totals. Count, at the place: the damage
   we can deliver this round against the damage they can deliver back before we act again.
   *Check: is there any per-place balance of expected damage?*
3. **The threat-range dance** (Warmachine / Malifaux / Crisis Protocol basics). Know every enemy unit's reach.
   Stand just OUTSIDE it when you cannot strike this round, so that the enemy must step into YOURS to reach you; the
   side that is charged second usually wins the exchange because it strikes with fresh units at an exhausted one.
   *Check: does any move prefer a spot outside enemy reach when no attack is possible this activation?*
4. **Trade up, not down.** An exchange is good when what we kill (cost, +10 for a carrier) is worth more than what
   we expose (the same sum for our unit, times the chance it dies before it acts again). A 2-cost unit may be
   spent to kill or pin a 10-cost one; never the reverse. Bait: a cheap unit placed where taking it exposes the taker.
   *Check: is the attacker's own exposure after the action part of any score?*
5. **Finish what you start** (focus fire). Damage that does not kill buys nothing: a wounded unit still acts at full
   strength. Prefer the target the remaining activations of this round can actually kill.
   *Check: are targets ranked by "can we finish it this round", across units, not per attack?*

## 2. Time: the activation is a resource

6. **Activation economy / the waiting move** (FFG "The Power of Activations"; chess zugzwang; Go sente). With more
   unactivated units than the opponent you get the last moves of the round, which nothing answers. Spend low-value
   activations first (a stationary unit, a unit already where it should be) and keep the strikers for after the
   enemy has committed. Deferring the first activation is the same idea.
   *Check: can the bot activate a unit and deliberately do nothing / hold, and does it order activations by what the
   enemy still has unactivated?*
7. **Urgent before big** (Go). First the activation that will not exist later: the unit about to be killed (act or
   leave), the kill that is only available now, the claim-denial. Then the valuable-but-not-urgent.
   *Check: is a unit's risk of dying before it acts part of the activation order?*
8. **Order inside the group.** Buffs before the units they buff (Pray while allies are near, Inspire, heals before the
   fight), blockers before the units behind them, the screen before the shooters.
   *Check: do aura / economy skills and physical blocking influence the order?*
9. **The last activations decide the claims.** Since claims read positions at round end, the unit that steps on or
   contests a husk should move late, after the enemy can no longer answer; the unit that must be removed from a husk
   should be attacked early.
   *Check (already partly built in S89: "late husk activations").*
10. **Initiative is worth what the first activation is worth.** Bid when going first kills something, saves
    something or secures a claim-denial that going second loses; otherwise keep the card. The first player of the
    next round effectively gets two activations in a row with the unit that acted last.
    *Check: is the bid a function of the first activation's swing?*

## 3. Roles: each piece does one job well (chess piece values; every squad game's tank / shooter / support)

11. **Front line.** Tough melee units (high DEF / HP, Counterattack, Protection) stand between the enemy and
    everything else and are the ones that get charged. They go first into contact.
12. **Shooters** (RNG >= 6, or a ranged skill) deal their damage from where they cannot be charged: behind the
    front, at range, with line of sight. A shooter in base contact has lost its job. It charges only to kill or to
    deny a claim. After shooting it steps AWAY from enemy melee reach (kiting), never toward it.
13. **Support** (Heal, Pray, Inspire, auras, Protection for others) is worth what stands around it. Keep it within
    its aura / range of the group, behind the front, and use its skill before its weak attack.
14. **Stationary units** are terrain you pay for: deploy them only where their reach covers a husk, a lane or the
    group for the rounds that matter; a turret in the home corner is wasted echo.
15. **The king** (chess: king safety before attack). The Seeker and every relic carrier are worth their cost plus
    10 (a carrier) or more; they fight only with support, and when wounded they leave. "A relic claimed is a relic
    to defend": after a claim the carrier goes behind the front.
16. **Units that cannot do a job are not given it**: a Clumsy unit cannot claim (it escorts, screens, contests,
    pins); a unit with no reach to the fight this round is a reserve, not an attacker.
    *Check for 11-16: is there any per-unit role, and does movement, deployment or the action menu read it?*

## 4. Space: where to stand (Go: influence, connection, "stay connected"; chess: outposts, prophylaxis)

17. **Stay connected.** Units within mutual support (one move from each other's fight, inside each other's auras)
    are worth more than the same units apart. A formation has a front, a back and no gaps a charger can pass.
18. **Screening and body-blocking.** Models block movement and line of sight: a cheap unit in the lane stops a
    charge on the carrier behind it; the same fact blocks your OWN units if the order is wrong.
19. **Terrain is the cheapest ally.** Walls hide units from shooters and narrow the approach; Boosting ground
    lengthens your reach when you stand on it BEFORE your activation; Hazardous ground taxes whoever must cross it
    -- make it the enemy.
20. **Prophylaxis** (chess: "see what the opponent wants and stop it first"). Before each activation ask what the
    enemy's best next activation is (a kill, a claim) and whether a cheap action removes it: engage the claimer,
    stand on the husk, block the lane, push it away with Knockback.
21. **Do not overextend.** Ground taken that cannot be held (a husk reached by one unit two rounds ahead of the
    group) is a gift of that unit. Take what the group can reach next round.
    *Check for 17-21: does any move score use distance to friends, enemy reach, cover or the enemy's next best action?*

## 5. The score and the clock (every racing game)

22. **Ahead: simplify and protect.** At or near 40 the only way to lose is to give points back: carriers behind the
    front, no optional fights, deny claims. **Behind: complicate.** Only carriers and the Seeker give enough; go for
    them even at a poor trade.
23. **Count the race.** Claims available to each side this round and next, plus likely kills: if the opponent
    reaches 40 first on the current course, something must change now, not later.
    *Check: does anything read the two mastery totals when choosing actions?*

## 6. Hidden information (cards in hand, face-down bids; poker / Hearthstone "play around it")

24. **Respect what an open hand can do.** An opponent with echo and cards can prevent damage, heal, pull, or strike
    back; do not make a plan that only works if the hand is empty when a slightly worse plan works either way. What
    a deck CAN hold is public (the seeker is known).
25. **Your own hand is tempo too.** Echo spent on a unit that will not act this round buys nothing this round; a
    spell that turns this round's fight does. Keep echo for the reaction when a fight is about to happen; do not
    spend cards on a unit that is about to die.
26. **Bids are a mixed strategy.** Bid by the stake (rule 10), not by habit, and not always the cheapest card, or
    the opponent learns that one extra echo always wins.
    *Check: is echo ever held back, and is the opponent's echo / hand size read anywhere?*

## How this maps onto the catalogue

Every section-A finding of `phase_3l.md` §6 breaks rules 1-4 and 15; section B breaks 11-16; section C breaks 6-10;
section D breaks 14, 17, 21; section F breaks 25; section G breaks 22. What the bot already does well is rule 5
(once in contact), rule 9 and the Malediction-specific claim mechanics.

## Sources

- Fantasy Flight Games, "The Power of Activations" (activation economy): https://www.fantasyflightgames.com/en/news/2015/4/15/the-power-of-activations/
- Frontline Gaming, "In Favor of Alternates" (when to activate under alternating activations): https://frontlinegaming.org/2020/03/04/in-favor-of-alternates/
- Frontline Gaming, Warmachine starter guide part 6 (threat range): https://frontlinegaming.org/2014/04/14/the-betrayer-speaks-warmachine-and-hordes-starter-guide-part-6-2/
- Frontline Gaming, Crisis Protocol primer part 3 (action economy): https://frontlinegaming.org/2020/10/30/fantasy-fisticuffs-marvel-crisis-primer-pt-3-action-economy/
- TripleA Tactical Handbook (concentration of force, defeat in detail): https://triplea-game.org/user-guide/tactical-handbook
- Chess: prophylaxis, https://en.wikipedia.org/wiki/Prophylaxis_(chess) ; positional principles, https://chessfox.com/tactics/list/
- Go proverbs ("make a fist before striking", "urgent before big"): https://gomagic.org/15-essential-proverbs-every-go-player-should-know/
- Game AI: Dave Mark, "Modular Tactical Influence Maps", Game AI Pro 2 ch. 30 (threat / support maps, placing tanks
  between enemies and casters): https://www.gameaipro.com/GameAIPro2/GameAIPro2_Chapter30_Modular_Tactical_Influence_Maps.pdf ;
  a grid-tactics AI built on a danger map + utility scores: https://www.moddb.com/features/our-take-on-grid-based-tactics-ai-overview
- Hidden information: Cowling, Powley, Whitehouse, "Information Set Monte Carlo Tree Search" (2012):
  https://eprints.whiterose.ac.uk/75048/1/CowlingPowleyWhitehouse2012.pdf
- Rules 4, 9, 14, 16, 19, 23 and 25 are my own reasoning from Malediction's rules, not from a source.
