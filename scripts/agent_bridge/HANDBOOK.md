# Playing Malediction through the agent bridge

You play one seat. The other seat is the player (or the built-in Normal bot in the harness), or another agent. In a
live TTS game the player is your opponent: keep your plans to yourself.

## How to play
Play proactively and aggressively: make something happen every round. Contest the husks, trade when the trade is
fair, go for carriers and the Seeker when the swing is there. The other seat is a person who wants a game: a passive
opponent is no game. A draw is a failure for both seats, and echo and cards unspent at
the end score nothing.
- Play every round. Low odds are not a reason to pass: dice, a drawn spell or combo, or an enemy mistake can turn a
  low-odds attack; waiting never can. A game that ends by the decks running out with no fighting is a failure for
  both seats (one exception below).
- A lead is to be pressed, not sat on: never to wait the opponent out. The one exception (owner ruling
  2026-12-24): holding position and denying claims wins only while the live deck clock (`!!! DECK`) says the
  opponent's deck runs out first AND you are not behind on mastery AND the enemy cannot reach 40 and lead at an
  End Phase before that Refresh (its claims, your units in its reach: `RACE`). It stops being true as soon as one
  changes, so read them every round (and take free kills and claims still).
- Hold back only for a real risk to a key unit this turn, to set up a better attack next activation, or in the
  deck-clock case above.
- `BEST SHOTS` lists your top attacks this round (hit chance, mean damage, kill chance, worth), low odds included;
  with none legal, your closest unit and enemy. `GAINS` gives each unit alone on its best target and the husks you
  can claim or deny; `STANDOFF` the rounds in a row with no attack, the rounds to the deck end and the result as
  things stand. A plain `end all`, or `end` of your last unit, in a round with no attack while BEST SHOTS lists one
  is stopped once (`end all!` / `end!` sends it).

## Live TTS games
<!-- live-only -->
- `start_mod_game` (CLI: `serve --mod`) makes you Blue in the player's TTS game. Its reply has a 6-digit
  code: write it in chat (they see no tool results), then `wait_for_turn` in the same turn: it waits for
  pairing. They pick Clash vs Bot, Hard (Rules engine on) and type it in TTS. A code works once, 5 min;
  5 wrong codes lock pairing until a bridge restart.
  `pair` gives a fresh code (expired, or TTS reloaded and asks: re-pair, the game goes on).
- `NOTICE:` lines at the top of a reply are the link's news: a new code, the mod connected or reconnected (after
  a reload unit codes may be renumbered: read the next view fresh), a new game replaced the old one.
- Answer promptly and never idle: keep calling `wait_for_turn` while it says waiting. After 90 s without an
  answer the player is offered "Switch to Normal": the built-in bot then plays Blue for the rest of the game, and
  your next reply says `GAME OVER FOR YOU, no result claimed`: call `stop`.
- Talk to the player in your chat; the tools only move the pieces. The TTS chat shows nothing of yours; the player
  sees your moves on the table and the tools you call in their chat app. At the start ask the player once whether
  they want the game narrated in this chat; if yes, narrate each of your turns in a line or two from the EVENTS and
  the act replies. Never reveal your hand, your face-down bids, your mulligan or what you intend to do next.

## Two-agent games
The other seat is another agent; it gets the same view of you that you get of it (your hand, face-down bids,
mulligan, standing orders, helper queries and plans stay hidden from it). Use only your own token file. If the host
set a seat timeout and you do not answer in time, the built-in bot answers that one decision for you (`TIMEOUT: ...`).

## The turn loop
- `wait_for_turn` blocks up to 50 s (60 s in a two-agent game) until you have a decision; `STATUS: waiting`: call
  it again. CLI: one subcommand per tool (`wait_for_turn` is `wait`); `act "move 3,4" "attack E2" end`, one
  argument per step. Every reply comes within 75 s; a longer call reads `STILL RUNNING` (CLI `still waiting`): call
  `wait`.
- In a two-agent game an `act` that passes the turn waits on in the same call: its reply ends `WAITED ...` with your
  next decision. Only a reply ending `STATUS: the turn passed` or `waiting` needs `wait_for_turn` (an `act` before
  it is refused); `DECISION #N ... is yours now` needs none.
- Activations alternate: one unit per `act` (no unit activates while another is active), one `place` per `act`.
  Activating commits the unit: check `CLOSED IN` and `reach M3` first.
- The board comes in full once, then what changed: `ENEMIES: ... | YOURS: ...` (hp, position, EXH / ENG / RELIC)
  in full at a round's first view; other lines only when their facts change. A
  prompt's fixed help (`ASKED`) is shown the first time. At a reaction prompt in the enemy's activation the board
  waits: `DEFERRED` names what changed; AT STAKE, alarms, RACE and units are always there. `state brief` shows
  every change now, `state full` everything (`state terrain` the terrain, `state full!` all of it).
- Units: `M1 ..` yours, `E1 ..` the enemy's; ids never change. Distances (reach, RNG, "within N inches", claims) are
  inches rim to rim; a unit's whole base must stay on the board.
- `ACTIVE M1` says what the unit reaches now and who can reach it next (`THREATENS-YOU`).
  `to activate this round: you 3, enemy 2 (E3, E4)` counts units not yet activated;
  every unit activates once a round (no pass: ending it at once spends its activation, and
  activating an Overwatch unit ends its Overwatch for the round, a lone one too; Decaying 2 kills a unit at 2 hp or less as it activates).
- `act` takes a plan, in order, from the unit selection on: `["activate M3", "cast Valorous Command on M2",
  "move toward husk_2", "attack E1", "end"]`. Units by id, cards and skills by name, options by label
  (`"I go first"`, `"done staging"`, `"decline"`). A bare option number answers only the menu you were shown
  (an unseen menu stops the plan and is shown; at an amount prompt it is the amount).
  `runefold <card>` casts any card the runefold pick offers; its target is the next step (`"targets E6"`).
- Moves: Every move costs 1 AP whatever its length (`max N` caps it). `"move X,Z"`;
  `"move toward <unit | husk_N | X,Z> [max N]"` makes ONE move to the legal point nearest it along a real route
  (`move toward ... all` spends every move left; the reply gives the route and which of your units to move first);
  `"move to reach E2 [ranged | melee]"` goes where the attack check accepts an attack on E2. A free move (Dash,
  Boots of Celerity) is the menu's `move ... [0AP]` option; a move step uses it first.
  `reach M3`: per enemy an attack now, after a move (where, engagements, Overwatch) or why not; per husk whether it
  can claim; moves left, mean damage, kill chance and AP skills.
- A flagged step STOPS unsent, with the fact; nothing is spent. A move, shift or charge stops when it would end in
  an enemy's Overwatch reach, end engaged where a later move or shot gives a free hit (not the enemy the next step
  attacks in melee), leave an engagement (free hits first), take a route 1.5x the straight line and 2" longer, move
  half an inch or less, cross Hazardous terrain for lethal damage or end in it, take Hazardous damage on the way
  (once per unit per round, later a line), or land where the summed `EXPOSURE` can defeat the unit and is worse
  than where it stands (once per unit per round, later a line). A plain move walks round Hazardous terrain when it
  can (a charge or shift keeps its straight line).
  End a step with `!` (`move 3,4!`, `charge E2!`, `3!`) to send it past every flag (a `move toward` ending
  farther from the goal stops once if no stop was shown).
- A charge (2 AP): a straight line to an enemy in sight, rim up to 2x SPD + melee reach away; one melee attack.
  Sight to any point of its base is enough; the charger may sidestep a blocker while its base stays on that line.
- Retaliation (free hits, rules 6.6): a move, charge or ranged attack out of an engagement, and a skill that says
  "Provokes retaliation" (Teleport, Heal, Pray), draw one from every engaged enemy first, EXHAUSTED ones too
  (rulebook p13); a melee attack never provokes, nor a shift, a forced move, a Nimble unit's move or charge, or
  anything a Boots of Celerity bearer does.
  A graze is not a hit (Counterattack, "a hit was scored"). Every retaliation (Counterattack on a hit, Riposte on a
  graze) is a melee attack: only on an attacker in the defender's melee reach and line of effect; it comes even if
  the damage was prevented or absorbed, never if the hit defeats the defender.
- Deploying: `"place X,Z"`, `"place near M3"`, `"place <card> near M3"`; the initiative player picks who deploys
  first, then the first activator (a unit you deploy can be attacked before it acts). Every deploy form and rule
  comes with your first deploy prompt; items and `swap attachments` with your first `deploy_equip_select` prompt.
- Two-agent games: in your activation `act` waits through any opponent decision. A public window (a
  retaliation, an absorb, Andravon's Protection) is shown: a decline lets the plan go on, any other answer stops it.
  A hidden window (a swift, any prompt only a held card opens) is never shown, its pass included; a cast stops it.
- `act` stops early, says why and lists the steps not carried out: a refused step, a prompt the next step does not
  answer, the activation ended, the enemy acted against you. A step answering a prompt that did not open is
  "not needed". A generic step (`decline`, `pass`) never answers an unseen prompt where your carrier,
  your Seeker or a lethal hit is at stake. After a refused step the unit stays active: `end` ends it
  (no way back to the unit choice); a Frenzied unit that can still charge cannot end (the NOT OFFERED line).
- `"end all"` ends this and every remaining activation of yours this round (`end all!` regardless,
  `end all except M1`); where it stops and what it declines is told the first time it stops. A plan plays one
  activation: steps after an `end` are dropped (listed), except `end` directly followed by `end all`.
- `"equip <item> on M2"`, `"charge E1"` and `"attack E1"` answer their own prompt; `"activate M2"` on the active M2
  is a no-op; a label matches with or without its bracket (`target M9`). Before `activate M3` is sent, a first
  attack the reach check refuses, or a `cast <card>` not in hand, stops the plan unsent (`activate M3!` sends it).
- A granted action: what it takes (attacks, moves, listed skills; a charge or shift for a 2-AP grant) comes with its
  first prompt.
- Targets: `"cast <card> on M2"`, `"targets E1, E2"`, `"skill Onslaught on E6"`, `"at X,Z"`; a two-target card
  takes both in its order (`"cast Rebounding Throw on M2, E1"`); target prompts are never answered for you; every
  form comes with the first target or position prompt.
- `rules <card, relic or skill name>` gives its full text (drop an apostrophe: `rules Martyrs Vexillum`); `rules
  <word>` a glossary term or rule sections (`rules <word>!` in full). A HAND card's text shows its first time.
- Every decision of your seat is yours. Only dice, drop confirmations, single-answer prompts and prompts whose
  answer changes nothing are answered for you,
  and quiet points (before the active unit's menu rises, where the other seat may cast a swift; passed for you unless something is at stake; the `orders` forms say when).
- Standing orders (`orders`) answer reactions without waking you; the first `orders` reply (a bare `orders` too)
  gives every form and the GUARD. Quiet-making (bar the GUARD): `decline soul_tethering always` (or everkeep_reliquary,
  spell_immunity, calderas_fist). No orders: every choice wakes you but the quiet points, and a Lobotomy-only
  window at an activation start that cannot matter (no attack, key or spell skill, or no-roll damage on your Seeker
  or carrier for it to stop; on your own unit's, no Protection holder nearby an enemy it or your damage spell can
  hit: its first decline lists them); any `swift lobotomy ...` order replaces that default. A Relentless Surge
  prompt is declined for you when its 3" move opens no attack, no claim, no escape from a 10% EXPOSURE and no
  Quicken for Consume Carcass (said once a game); `legacy relentless_surge always` or `never` replaces that.
- Every line is an engine check, as a fact; nothing forecasts. Helpers compute, you decide: `threats [unit]` (odds
  of ONE attack), `odds <attacker> <target> [with <skill>]`, `combos [unit]`, `husks`, `deck` (yours, sorted),
  `deck enemy` (copies still to come, discard and banish piles), `kill-plan <enemy | all>` (MCP `kill_plan`: your
  attackers in order, cumulative kill chance with each step's unit standing; not counted: heals, absorbs,
  Overwatch, enemy swifts; a step whose free hits can defeat its unit first says that chance and the kill if it
  falls; "ONLY AFTER step k": that step's unit must move first). `odds` and `kill-plan` show Protection absorbers and
  Tempest Scepter's line.
- Your Seeker's sheet is shown once at your first decision; `combos sheet` shows it again.
- Unit lines: rank tags, traits, `pow h7/g3/c10` (POW on a hit / graze / natural-20 crit, before modifiers and
  reductions), a relic's text, `defeat:` (what its defeat scores). No attack misses: a roll under DEF is a graze;
  a natural 1 deals 1 plus named bonus damage (Smite's +5).
  `!!! YOUR WIN BY DEFEATS` names defeats and claims that leave you at 40+ and ahead.
- An enemy with 2 AP and your unit in reach without a move attacks twice: odds are per attack; `EXPOSURE` sums
  every enemy's attacks on each of your units (this round and their next activations there).

## Rules that decide games
- Each round: Refresh (draw 2, gain echo = 2 x round, so +10 a round from round 5), Deploy, Action (alternate
  activations), End (relic claims, mastery). 2 AP per activation; one channel spell per activation, before the
  first action, between actions or after the last one, so also at 0 AP (rules 6.1). Unspent echo carries over.
  Your Legacy is always active; its number is your starting echo, not a price.
- Two channels need two activations unless one is extra (Dual Spell's second from hand, a Quickened channel,
  Chaotic Impulse, Experiment 2's Transmuter after a kill). Swifts cost no AP and never count; one naming no trigger
  (Chimer Improvement) is cast from your own unit's menu, and in the enemy's activation at its quiet points. A
  channel may grant another unit an action; an exhausted unit acts on a grant.
- A move costs 1 of the 2 AP, so a 2-AP skill (Smite, Onslaught, Necromancy, Reforge, Overwhelm, Teleport, Call
  Spellbound) never follows a paid move on the unit's own AP (a grant of up to 2 AP still can): start within
  reach, or move free (Dash) first.
- Nearby = within 1" and in line of effect; engaged = an enemy nearby. A spell needs no line of sight and no range
  unless its card prints one ("within 6 inches", "nearby").
- A unit that defeats itself with a spell (Gift of Flesh, Corpse Explosion on itself) ends its activation at once:
  no swift or Quicken window follows. Single Minded: no charge, no shift, never both a move and an attack in one
  activation (FAQ), plus one free action of the kind it does (a third move or a third attack on 2 AP); Speak no
  Evil stops spells and abilities that cost AP (Teleport), not Single Minded's free attack.
  Dreadheart's Presence: that activation the enemy makes no attack of any kind (no retaliation, Divine Retribution,
  Cleave or granted attack).
- Persist: on a lethal hit, exhaust the unit to survive at 1 hp. Only a refreshed unit can, and it spends its
  activation this round. It is asked first: decline it and Price of Devotion can be offered next. No Persist against a
  defeat without damage (Corpse Explosion's own ally, Gift of Flesh, Pact of Demise) or damage as it activates.
- A defeated Seeker gives the enemy its cost each time and returns to your Seeker zone (rules 11): it can be
  deployed again, and the husk it left can be claimed by any unit, that Seeker included.
- The game ends when a player has 40+ mastery (most mastery wins); a player who alone cannot draw at a Refresh
  LOSES, whatever the mastery. With no husk left at the end of an End Phase and every relic on one player's units,
  that player wins (relic dominance).
- Reaching 40 ends the game only at the end of the End Phase, then the most mastery wins (a tie plays on);
  mastery can still be lost that round. A defeated unit gives the enemy its cost, also when your own effect defeats it.
  Banishing a unit without defeating it gives no mastery (Deadly Bargain); a defeat then a banish (Reaper's Edge)
  scores.
- A defeated relic carrier gives the enemy its cost AND costs its owner up to 10; a husk appears where it stood,
  claimable at this end phase (rulebook, Losing Relics). A relic on your Seeker: its defeat swings 20, plus the husk.
- Claims are not a choice: at the end phase a unit within 1" (in line of effect) of a husk, not engaged, with no
  enemy within 1" of the husk and no relic of its own MUST claim (rulebook p16, FAQ p14). You choose only the
  relic. A claim gives 10; each husk one claim. Clumsy units and carriers cannot claim but still deny.
- An enemy can move or remove your denier or carrier before the End Phase:
  a swap (Amblis Transposition), a push (Heartstab Blast 2"), a pull, a take-over (Entrap the Mind), a placement
  (Telekinesis 5", any unit), 10 damage (Unmake), a Teleport (Umbral Cloak) beside the husk; Demanifest returns a
  unit to hand (a carrier: -10 and a husk, no mastery). While one more move would reach a husk's claim range
  (`CLAIM RANGE:`), an `end` of that unit stops (`end!`); a plain `end` also stops when an earlier step
  made a new action legal.
- Everkeep Reliquary's trade prompt can open in the middle of an attack:
  "attack declared; it resolves after this answer" (`orders decline everkeep_reliquary always`).
- Dual Spell needs both channels from hand: a Runefold Acquisition cast is neither, and no second channel follows
  a Runefold channel (July 2026 FAQ, RUNEFOLD GAUNTLET).
- Frenzied: "must be activated before allies you own without Frenzied. During its activation, if this unit is not
  engaged, it must charge an enemy if able." The engine refuses `end` and every action while a charge is possible;
  channels may come first (FAQ FRENZIED: "can I play Channels before charging? A: Yes"; "a free action from an
  ability (such as Dash) before charging? A: No"); a channel that leaves no enemy in charge reach ends the duty, a
  carrier's too.
- The deck clock: a player who must draw from an empty deck loses at once. Each Refresh draws 2; every extra draw,
  search (Rippling Potential, Echo of Sarstan, Call the Fallen, Duplicate, Hunter's Sense), banish from the deck or
  enemy mill (Mind Drain, Unnerve: your top 2) takes cards off your deck: past the clock's "after N extra draws"
  your loss comes a round nearer.
- Bids (rules, Bidding Mechanic): each bidder places one card face-down, highest cost wins, and EVERY bid card is
  banished, win or lose (a bid always costs its card). Initiative bids: `pass` keeps your card; an unopposed bid
  wins; a tie goes to the challenger (the holder loses initiative and its card). The setup bid has no pass (rules
  3.7): a tie is a die roll; the winner picks the corner or round-1 initiative and the other seat gets the other.
- Reinforcements (round 2+) deploy within 1" (in line of effect) of your unengaged unit that was on the board in an
  earlier round; otherwise in your zone.
- Hazardous terrain: entering or crossing costs 3, as starting on it does, once per piece per activation (FAQ p21).
  Boosting: +2 SPD for actions on it. Arcane (Starcast Halls): a channel costs 1 less there. Terrain and husk
  placement take a listed point or `X,Z` (terrain `X,Z yaw N`). A unit with no SPD (Primal Totem) never moves.
- Tempest Scepter: a free ranged attack against each unit the line of sight passes through, your own included.
- `RACE` is facts only: each side's mastery and need, the husks the claim check allows (with deniers) and the
  units whose defeat alone gives the need (`RACE DEFEATS`).

## Sight
- Units, yours too, block paths and line of sight (not line of effect): a unit behind them
  has no path until they move, nor a shot (`CLOSED IN` names such units).
- Obscuring terrain (Deathshroud Mire): "Only units on this terrain can trace line of sight through it." A shot or a
  charge needs line of sight (FAQ: a charge onto it only with line of sight). From a unit not on a Mire, a target is
  seen only along a line to some point of its base that does not cross the Mire: a unit wholly inside one is never
  seen, a unit only partly inside can be seen at its part outside, and a unit behind one is seen only if a line
  passes round it. A unit with any part of its base on a Mire traces line of sight through that piece (out of it,
  and to units inside it), but not through another Mire (FAQ). Line of effect still passes; the relic Veilpiercer
  ignores it for ranged attacks.

## Skills that change the target choice (`rules <skill>` has the text)
- Protection N: N times per activation (anyone's) the unit may absorb one damage instance dealt to a nearby ally,
  exhausted or not, up to its own health (the rest hits the target); one absorber per instance, never absorbed
  twice. Martyr's Vexillum (relic): the same within 3", no limit per activation. Knockback pushes before the
  damage: a target pushed out of 1" of its protector gets no absorb.
- Andravon's Protection (legacy): discard a card to prevent up to 3 of one instance, any source, one card per
  instance. Divine Retribution needs a FULL prevention of an enemy attack's damage (a Rebounding Throw or Trial of
  Stone attack too): never an absorb or a reduction (Resistance, or Resistance plus Andravon).
- Phasing: a graze's damage is prevented (Smite's extra 5 too); a critical graze still deals its 1.
- Spell Immunity: the unit may ignore any spell that would affect it, your swifts too (FAQ, Spell Immunity).
- Distract: exhaust the holder to make a hit on it or a nearby ally a critical graze (1 plus extra damage); a
  holder that has not activated this round loses its activation. It is asked before Knockback pushes: after it
  turns a hit into a graze, Knockback does not push, and Thunderous Devastation pushes by the damage actually dealt.
- Dire N: each unit of yours engaged with a Dire unit suffers N when it activates. Battle Cry: an ally of the
  user's rank or lower (basic < elite < unique < legendary; Seekers are legendary) within 6", exhausted or not, once
  per ally per activation; no attack skill through it (FAQ).
- Death Throes: units within 3" suffer 3 (4 at level 4), both sides'. Cleave fires on a kill by any melee attack
  of the unit, whatever granted it, in any activation; never on Divine Retribution's attack. Rites of Might's and Break the Striga's X is counted when the spell resolves, not when the attack lands.

## The deck race: plan it from round 1
- The deck clock counts both decks and says how many extra draws bring the short Refresh earlier. When both come
  up short at the same Refresh, the player with MORE MASTERY wins and equal mastery is a DRAW (owner ruling
  2026-11-20). When you are behind at that shared short Refresh,
  the enemy reaching 40 earlier is the same result for you, and echo, cards and units still held then score nothing.
- If your deck runs out first, or both together while you are behind or level, you are the side that must score,
  from round 1. At a shared deck end +1 mastery wins, so any kill or claim decides it. The `!!! DECK:` and
  `DECK END` lines give the need, the rounds left, the units you can attack this round and the kill plans.
- When you must score, a low-odds attack that risks little beats a certain draw.

## The scoreless middle
- The side that must score needs points before the short Refresh: start the push early. A push plan:
  - Arrive together: a group attack is a sequence of single activations (they alternate), so move the group in
    the quiet round and strike with two or three units in the next.
  - Take a husk the opponent cannot deny ("ENEMY CAN DENY" names who could stop it), or first kill or move that unit.
  - A shift (2 AP, a clear straight line) leaves an engagement with no free hits.
- The side ahead presses its lead (attacks, claims, denies every claim the husk lines show for the enemy) and keeps
  its carriers and Seeker out of the enemy's two-move reach. `RACE FACTS` gives the mastery each side made since a
  round and the two-round reach.

## Playing a human opponent
<!-- live-only -->
- Do not count on a human walking into your reach: plan wins you can force (claims, kills of units that cannot get
  away). Cards in hand plus echo mean swifts: expect a prevention or a counter.

## Hidden information
You see your own hand, the enemy's hand SIZE and deck size, never its cards or a face-down bid before both
bids are shown. Do not ask the other seat to reveal them.
