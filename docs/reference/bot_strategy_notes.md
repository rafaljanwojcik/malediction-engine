# Bot strategy notes — how strong players play Malediction

> **Names.** Written before 2026-11-20: "Hard" here is the scripted bot with code key `hard` (today's menu Normal) and
> "Normal" is code key `normal` (off the menu); today's menu Hard is Claude through the connector.

> **What this is.** Web research the owner asked for on 2026-11-04 (Stage 3 M4): *"When making hard mode, explore
> online Malediction tutorials and recommended strategies, not just handicap normal, so that the Hard bot plays the
> game well, like a player would."* It was handed to the Hard builder as a binding addendum and **the S89 Hard policy
> is built on it** (husk sharing, holders stay put, reinforcement anchors, claim denial, retaliation guard, late
> husk activations). Which notes were implemented, measured and rejected is in `docs/progress/phase_3d.md` §5 and in
> the `Bot.HARD` comments in `lua/bot.lua`. Promoted from the session scratchpad in S91; the body is unchanged (bar the owner's quote, moved up here).

Sources (web research, 2026-11-04): Meeple Mountain review; Board Game Quest preview; rulespal.com rulebook
summary; official malediction.gg rules PDF / How to Play. No published competitive strategy guide was found (the
community channels "Seekers of the Malediction" / "Maladdicted" are video-only). So these are the principles every
source agrees on, translated to engine terms. Verify each against the engine before relying on it.

## The shape of a win
- Mastery race to 40, checked at the END of a round; the leader must be strictly ahead (a tie plays on).
  Sources: relic claim +10 (owner); a defeated unit gives the opponent its cost + its attachments' costs; a
  relic carrier's death costs its owner 10 and drops a new husk where it fell.
- Relics are "the main way to win": four husks x 10 = 40. "Turtling up isn't going to get you relics" — you have
  to push units into husk zones. Pressure the board rather than defend.
- (Engine note: it also implements relic dominance and deck-out; the rulebook summary only names the mastery win
  and deck-out.)

## Husks and relics (the objective)
- A claim happens in the END PHASE: a unit within 1" of a husk, NOT engaged, and NO enemy within 1" of that husk.
  -> So at the end of every round, what matters is where units STAND, not what they did. The last activations of a
  round decide the claims.
- Contesting/denial: one enemy unit within 1" of the husk blocks the claim; engaging the would-be claimer blocks it
  too. Pushing/pulling an enemy off a husk (Knockback/Pull) is a valid contest.
- "Grab a relic and run to a more favorable position, forcing the opponent to chase." After claiming, the carrier
  is worth 10 extra to the opponent (its death costs you 10 and gives them a fresh husk): keep carriers out of
  enemy reach, behind your units/terrain, unengaged.
- Spread: one claimer per husk; don't stack two units on the same husk while another husk is open.

## Targeting (the "trade" economy)
- Kill points scale with cost: prioritise EXPENSIVE enemies and relic carriers (cost + 10 swing); "trading down
  for cheap kills is less efficient". Consider how much mastery YOU give up if your attacker dies to retaliation.
- "Pick targets where you can reliably reach the defense value" — expected value, not lowest HP.
- Kill the unit that threatens your relic control / your carriers.
- Don't throw a valuable unit into a fight it can't win ("think whether it's worth risking your character").

## Tempo, deployment, echo
- Echo income = 2 x round, capped at +10 from round 5: "plan big deployments before the income stops growing";
  balance early investment against later reinforcements; "manage your resources wisely".
- From round 2, reinforcements deploy within 1" of any UNENGAGED unit you own -> keep at least one unengaged unit
  forward (near the husks) as a spawn point; it saves slow marches.
- Each unit has 2 AP: position so a unit can move AND attack; a charge (2 AP) moves 2x SPD then attacks; a shift
  (2 AP) moves without provoking retaliation. Moving out of engagement or shooting while engaged provokes a free
  melee retaliation.
- Activation order is a key decision (alternating activations): activate units that can kill or are about to be
  killed first; keep a unit that can still reach/contest a husk for late in the round.
- Swift spells answer on the opponent's turn (after the roll, before damage): save them for lethal hits and
  key fights (relic contest, a high-cost kill), rather than spending them early.

## End-of-round awareness
- Before the last activations: count who can claim which husk this end phase, and who would reach 40 with a lead.
  Deny the opponent's winning claim/kill; take your own winning claim/kill even at a cost.

## What the harness measured (S93, Stage 3 M6 — `docs/progress/phase_3f.md`)
- Items at deploy cost echo that reinforcements need: Hard paying for items out of its thin in-round reserve equipped
  ~60 % more than Normal and lost ground; keeping echo above the cheapest unit card in hand won it back (M6-S4-1).
- Initiative matters: bidding a card the bot never plays (a spare) is free, and the initiative holder letting the
  opponent deploy first, then activating first, beat both "always first" and "activate second" (M6-S4-2 / -3).
- The new actives (Runefold, Fang, Necromancy, Reforge, Spell Recall) are each worth ~1 point of win rate at most;
  objectives and army size still dominate. Hard's remaining losses to Normal concentrate in specific seekers
  (Griza, Liena) — seeker-specific objective play is where a further gain would be.

## What the harness measured (S96, Stage 3 M7 — `docs/progress/phase_3h.md`)

- **A seeker with uncastable spells is the weakest Hard seeker.** Before M7, Griza cast none of her 10 spells. Plans that cast Dilemma of Fate, Pact of Demise and Somber Surrender took her from 55.5 to 64 % in a paired run, mostly by keeping Griza alive: 0.75 → 0.44 deaths a game.
- **A Spirit Master should act after its Spirits, from behind them** (+7 net games). Shielded units acting late, and the counter threshold, are worth +1.5 to +2 points.
- **Holding a fragile relic carrier still helps the decks it targets but hurts the field** (seed 7: −10). A gate on hit points is too broad.
- **Trial of Stone is not worth casting for Hard**, even with the sequential rule (net −2 over 400 games).
- **Measure per seeker** with `--a-seekers` and judge by paired games gained against games lost. About 20 % of games flip between variants, so a raw rate difference of 2 points is noise at 200 games.
