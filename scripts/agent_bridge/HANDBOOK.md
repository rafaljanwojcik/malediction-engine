# Playing Malediction through the agent bridge

You play one seat. The other seat is the player (or the built-in Normal bot in the harness). Talk to the player in the
chat; the tools only move the pieces. In a live TTS game the player is your opponent: keep your plans to yourself.

## How to play
Play proactively and aggressively: make something happen every round. Contest the husks, trade when the trade is
fair, go for carriers and the Seeker when the swing is there. The other seat is a person who wants a game: a passive
opponent is no game. A draw is a failure for both seats, and echo and cards unspent at
the end score nothing.
- Play every round. Low odds are not a reason to pass: dice, a drawn spell or combo, or an enemy mistake can turn a
  low-odds attack; waiting never can. A game that ends by the decks running out with no fighting is a failure for
  both seats.
- A lead is to be pressed, not sat on: never to wait the opponent out.
- Hold back only for a real risk to a key unit this turn, or to set up a better attack next activation.
- `BEST SHOTS` lists your top attacks this round (hit chance, mean damage, kill chance, worth), low odds included;
  with none legal, your closest unit and enemy. `GAINS` gives each unit alone on its best target and the husks you
  can claim or deny; `STANDOFF` the rounds in a row with no attack, the rounds to the deck end and the result as
  things stand. A plain `end all`, or `end` of your last unit, in a round with no attack while BEST SHOTS lists one
  is stopped once (`end all!` / `end!` sends it).

## Live TTS games
- `start_mod_game` (CLI: `serve --mod`) makes you Blue in the player's TTS game. Its reply has a 6-digit
  code: write it in chat (they see no tool results), then `wait_for_turn` in the same turn: it waits for
  pairing. They pick Clash vs Bot, Hard (Rules engine on) and type it in TTS. A code works once, 5 min;
  5 wrong codes lock pairing until a bridge restart.
  `pair` gives a fresh code (expired, or TTS reloaded and asks: re-pair, the game goes on).
- `NOTICE:` lines at the top of a reply are the link's news: a new code, the mod connected or reconnected (after
  a reload unit codes may be renumbered: read the next view fresh), a new game replaced the old one, how long the
  game waited for you, a switch.
- Answer promptly and never idle: keep calling `wait_for_turn` while it says waiting. After 90 s without an
  answer the player is offered "Switch to Normal": the built-in bot then plays Blue for the rest of the game, and
  your next reply says `GAME OVER FOR YOU, no result claimed`: call `stop`.
- The TTS chat shows nothing of yours; the player sees your moves on the table and the tools you call in their
  chat app. At the start ask the player once whether they want the game narrated in this chat; if yes, narrate
  each of your turns in a line or two from the EVENTS and the act replies. Never reveal your hand, your
  face-down bids, your mulligan or what you intend to do next.

## Two-agent games
The other seat is another agent; it gets the same view of you that you get of it (your hand, face-down bids,
mulligan, standing orders, helper queries and plans stay hidden from it). Use only your own token file. If the host
set a seat timeout and you do not answer in time, the built-in bot answers that one decision for you (`TIMEOUT: ...`).

## The turn loop
- `wait_for_turn` blocks up to 50 s (60 s in a two-agent game) until you have a decision; `STATUS: waiting`
  means the other side is still playing: call it again. CLI: each tool is a subcommand
  (`wait_for_turn` is `wait`); `act "move 3,4" "attack E2" end` takes one argument per step (no JSON).
- In a two-agent game an `act` that passes the turn (an `end`, an answer during the enemy's activation) waits on
  in the same call: its reply ends `WAITED ...` with your next decision (no wait needed). Only a reply that still
  ends `STATUS: the turn passed` or `waiting` needs `wait_for_turn` next (an `act` before it is refused). A reply
  showing `DECISION #N ... is yours now` needs no wait.
- Activations alternate: one unit per `act` (no unit activates while another is active), one `place` per `act`.
- The reply gives the board the first time in full, then only what changed since you last saw it: `ENEMIES: ... |
  YOURS: ...` (hp, position, EXH / ENG / RELIC flags) in full at each round's first view, later the units that
  changed; a unit's stats, traits, a husk or a carrier line, and the head line's parts again only when their facts
  change (a distance alone is no change); what happened since; your options with short codes. A prompt's fixed help
  (`ASKED`) is shown the first time. At your unit's own menu `EXPOSURE` shows that unit's line and names the other
  units whose line changed (shown after the menu). At a reaction prompt in the enemy's activation (a swift window,
  an absorb, Andravon's Protection, a retaliation) the board blocks wait: a `DEFERRED` line names those that changed
  and your next other prompt shows them; AT STAKE, alarms, RACE and units are always there. `state brief` shows
  every change now, `state full` everything.
- Units: `M1, M2 ..` are yours, `E1, E2 ..` the enemy's; ids never change. Positions are board coordinates;
  distances are inches, rim to rim (base edge to base edge), as reach, RNG, "within N inches" and claims are
  measured. A unit's whole base must stay on the board.
- `ACTIVE M1 ap 2: E1 3.1" attack now (melee), charge, THREATENS-YOU`: what the active unit reaches now and which
  enemies can reach it next activation. The header's `to activate this round: you 3, enemy 2 (E3, E4)` counts the
  units not yet activated; every unit activates once a round (no pass: ending it at once spends its activation,
  and activating an Overwatch unit ends its Overwatch for the round; Decaying 2 kills a unit at 2 hp or less as it activates).
  `runefold <card>` casts any card the runefold pick offers.
- `act` takes a plan, in order, and may start at the unit selection: `["activate M3", "cast Valorous Command on
  M2", "move toward husk_2", "attack E1", "end"]`. Name things: units by id (`M3`, `E5`), cards and skills by name,
  options by their label (`"I go first"`, `"done staging"`, `"decline"`). A bare option number is accepted only for
  the menu you were shown, or right after another bare number at the next prompt of the same play when neither is
  an action menu (`["2", "1"]` for Deadly Bargain's two menus; the reply names each answer's prompt).
- Moves: `"move X,Z"`, `"move toward <unit | husk_N | X,Z> [max N]"` (the legal point nearest it this activation
  along a real route; the reply says where it ended and the route, and names your own units that lengthen or close
  the way and which to move first), `"move to reach E2 [ranged | melee]"` (a spot from which the attack menu's own
  check accepts an attack on E2, line of effect included). Every move costs 1 AP whatever its length (`max N` caps
  the distance). A free move (Dash: Rogarth, Boneclaw Raider, Boots of Celerity) is the menu's `move ... [0AP]`
  options: a move step uses it first. `reach M3` lists, per enemy, an attack now, an attack after a move (where,
  with the engagements and Overwatch there) or why not, and per husk whether the unit can claim it; for your own
  unit also its moves left, its attacks' mean damage and kill chance on each enemy, and its AP skills with costs.
- A flagged step STOPS before it is sent, with the fact; nothing is spent and the unit keeps its AP. A move, shift
  or charge stops when it would end in an enemy's Overwatch reach (the landing counts, not the route), end engaged
  where a later move or shot gives a free hit (not the enemy the next step attacks in melee), when it leaves an engagement
  (each enemy left gets a free hit first), take a route 1.5x the straight line and 2" longer, move half an inch or
  less, cross Hazardous terrain for lethal damage or end in it, take Hazardous damage on the way (once per unit per
  round, later a line), or land where the summed `EXPOSURE` can defeat the unit and is worse than where it stands
  (once per unit per round, later a line). A plain move WALKS ROUND Hazardous terrain whenever a route round it fits
  the move (a charge and a shift keep
  their straight line); one that still takes the damage has no such route or ends on the piece. The engine's move check refuses a move with the reason and the
  nearest legal point. End the step with `!` (`move 3,4!`, `charge E2!`, `3!`) to send it as written.
- A charge (2 AP): a straight line to an enemy in sight, rim up to 2x SPD + melee reach away; one melee attack.
- Retaliation (free hits, rules 6.6): a move, charge or ranged attack out of an engagement, and a skill that says
  "Provokes retaliation" (Teleport, Heal, Pray), draw one from every engaged enemy first, EXHAUSTED ones too
  (rulebook p13); a melee attack never provokes. A graze is not a hit (Counterattack, "a hit was scored").
- Deploying: `"place X,Z"` or `"place near M3"` (a free legal point next to M3; `place near` fails when M3 has no
  free point beside it and names your units that have one). With several units staged the prompt names the one it
  places first; `"place <card> near M3"`, `"place <card> X,Z"` and `"place <card>@(X,Z)"` place another
  (`"place Knight (staged 2) near M3"` for a card staged twice). Listed points are true; a typed point says its facts and stops when they are flagged
  (`!` places it). A unit deployed within 1" of an enemy is engaged at once (rulebook p9); an Ambush unit may deploy
  wholly inside Concealing terrain (FAQ p18). The initiative player picks who deploys first (`I deploy first`), then the
  first activator (`I go first`): a unit you deploy can be attacked before it acts. `OVERLAPS:` counts listed points whose bases overlap.
  Items: Deploy phase, on a unit deployed now or an unengaged one. Call to Arms also needs an unengaged bearer;
  Barter may equip an engaged one.
- Two-agent games: while your own activation runs, `act` waits through any opponent decision, after the last
  step too. A public window (a retaliation, an absorb, Andravon's Protection) is shown: a decline lets the plan go
  on, any other answer stops it. A hidden window (a swift, any prompt only a held card opens) is never shown, its
  pass included; a cast stops the plan by its public line.
- `act` stops early and says why, and lists the steps not carried out: a step the engine refused, a prompt the
  next step does not answer, the unit's activation ended, the enemy acted against you. A step answering a prompt
  that did not open is "not needed" and the plan goes on. A generic step (`decline`, `pass`, a number) never answers
  a prompt you were not shown where your carrier, your Seeker or a lethal hit is at stake. After a refused step the
  unit stays active: `end` ends it with its AP unused (no way back to the unit choice); a Frenzied unit that can
  still charge cannot end (the NOT OFFERED line).
- `"end all"` ends this activation and every remaining one of yours this round, stopping as above when the enemy
  acts against you, and BEFORE ending a unit that still has a legal attack or charge, or can move and then attack
  (play it, `end` it, or `end all!` to end every unit regardless). It stops with the fact at the deck alarm's kills
  and at a unit whose one defeat takes the enemy to 40+ (`end!`). At an optional prompt it opened (Necrophage) `end
  all` declines it and goes on for the round; `end all!` declines the optional prompts that score nothing by itself.
  `end all except M1` (or `except M1, M4`) leaves those units. In a two-agent game it waits through the opponent's
  activations in between and goes on in the same call (if it says `'end all' is waiting`, your next
  `wait_for_turn` goes on with it); for `end all!` only a defeat, mastery, or damage to a carrier or your Seeker
  stops it. A plan plays one activation: the turn passes at an `end` and later steps are dropped (listed). The one
  exception: `end` directly followed by `end all` (or `end all!`) ends this unit even with a legal attack, then the
  others.
- `"equip <item> on M2"` picks an item by name at the equip prompt; `"charge E1"` and `"attack E1"` answer their own
  target prompt; `"activate M2"` when M2 is already active is a no-op. A label is matched with or without its
  bracket (`target M9`). Before `activate M3` is sent, a first attack step the reach check refuses, or a later
  `cast <card>` not in your hand, stops the plan with nothing sent (`activate M3!` sends it).
- A granted action (the prompt names its grant and its AP budget) takes attacks, moves and the listed skills. Most
  grants are ONE action costing up to their budget; Entrap the Mind is a balance spent across actions. A grant
  worded "an action that costs up to 2 AP" (Unstoppable Rush, Last Wail) and Entrap the Mind as its first action may
  also charge (`"charge E2"`) or shift (`"shift X,Z"`: within SPD on a clear straight line, no free hits), each
  costing the whole 2 AP. A refused answer keeps the grant, but the same refused answer a fourth time ends it.
- A position or granted-move prompt takes `"at X,Z"`, a bare `"X,Z"` or a listed option; a multi-target prompt
  `"targets E1, E2"` (fewer than the maximum is allowed). `"skill Onslaught on E6"` makes all three attacks at E6
  (`on E6, E7` splits them); `"skill Spirit Master on M5, E6"` and `"skill Sweep on E1, E2"` take two different
  units; a two-target card takes both in its order (`"cast Rebounding Throw on M2, E1"`). A cast whose grant its
  target cannot use, whose benefit needs an attack not legal now, or whose area hits
  your own carrier or Seeker stops with the reason (`!` casts anyway). A COULD line is what a public effect in view
  would allow.
- A spell or skill aimed at a unit: `"cast <card> on M2"` or `"skill Heal M9"` answers its target prompt; without a
  target the prompt is shown to you (target prompts are never answered for you).
- `rules <card, relic or skill name>` gives its full text (drop an apostrophe: `rules Martyrs Vexillum`); `rules
  <word>` a glossary term, else the rule sections, cut (`rules <word>!` in full).
- `state full` shows the whole view again (the terrain once a game; `state terrain` lists it; `state full!` sends it
  all); `state brief` only what changed. A HAND card's text is shown the first time it is in your hand. A skill
  step that would do nothing (a Heal at full health) is refused before anything is sent (`!`).
- After a reaction answer the reply says what it left (`AFTER YOUR distract ANSWER: M4 hp 1 -> 0`); after a cast
  or a cancel, `ECHO a -> b` and the units whose position changed meanwhile.
- Every decision of your seat is yours, with every legal answer. Only dice, drop confirmations, prompts where the
  engine has a single legal answer and prompts whose answer changes nothing are answered for you,
  and quiet points (`swift <card> at quiet points` below).
- Standing orders (`orders`): a short reaction policy applied without waking you:
  `absorb never | always | if prevents defeat | if saves N on cost M`, `absorb with M10` (that absorber
  absorbs), `absorb never except M10`, `andravon never | if prevents defeat | if saves N` (discards your cheapest
  card), `swift <card> vs seeker | carrier | any [M3]` (reaction windows only), `swift <card> if lethal | carrier |
  seeker | dmg>=N` (asks you only when one holds, else declines), `swift <card> when <unit | seeker | carrier | any> activates [and can attack <M3 | seeker | carrier | any>]`
  (activation-start windows such as Dreadheart's Presence), `swift <card> at quiet points` (a quiet point or swift
  step is passed for you unless such an order names a card offered, an event of this activation made one castable
  (TRIGGERED line), your Seeker or a carrier lost health this activation, the unit activating can attack one at
  half health or less, or has a 10% kill chance on it, a unit whose defeat takes the enemy to 40 or a sole denier, or
  damage with no roll can defeat your Seeker or a carrier this round:
  a `QUIET POINT` line, once an activation for those units; `QUIET POINTS` names the cards passed, once a round;
  Somber Surrender, with no trigger, is offered ONLY at quiet points), `reserve N` (echo a swift may not go below),
  `retaliate always | never [M3]`, `push max | none`, `claim first | second`,
  `legacy <prompt> never | always`, `decline <prompt> always` (any optional prompt by type, e.g. `decline
  necrophage always`), `swift <card> never`, `decline swifts`, `swift <card> only after attacks` / `only when a unit
  of mine is targeted`, `clear`. Send them as one text (one per line, `;` or `,`). A new order
  replaces the active order of the same kind; each `orders` reply lists the active orders and their
  windows. A swift window is answered by the orders only when they name every swift offered (or say `decline
  swifts`). A prompt no order covers wakes you, and so does a lethal hit that takes either side to 40 or changes who
  leads at 40. The GUARD, for every order: no order declines alone a window where your relic carrier or Seeker is
  hit, targeted or can be attacked by the unit activating, or a lethal hit, and no order absorbs with a carrier, your
  Seeker or a unit the hit leaves at or under the same damage: you are woken with an `ORDER HELD` line. An order
  ending in `!` answers those too. Common quiet-making orders: `decline soul_tethering always` (or
  everkeep_reliquary, spell_immunity). No orders: every choice wakes you but the quiet points above.
- Every line is an engine check, as a fact; nothing forecasts.
- Helpers (they compute, you decide): `threats [unit]` (who can attack each unit this round and how, with the odds
  of ONE attack), `odds <attacker> <target> [with <skill>]` (hit / graze / crit, damage, the chance this attack
  defeats it, retaliation, mastery at stake), `combos [unit]` (spells, skills, relic and legacy verbs usable now),
  `husks` (who claims at the end phase as things stand, who can get there this round and next), `deck` (your own remaining deck, sorted; never
  its order), `deck enemy` (its list's copies still to come, its discard and banish piles, discard reuse).
- `kill-plan <enemy>` (MCP `kill_plan`; `kill-plan all`): your units that can still attack it this round, best
  order first, with the cumulative kill chance, what each needs and who could attack each where it ends. Not
  counted: heals between activations, Protection absorbs (their own line), Overwatch and free hits on the way, the
  enemy's swifts. A step marked "ONLY AFTER step k" needs that earlier step's unit out of the way first.
- `odds` and `kill-plan` show Protection absorbers and Tempest Scepter's line. Unit lines carry rank tags and traits,
  `pow h7/g3/c10` (POW on a hit / graze / natural-20 crit, before POW modifiers and reductions; a natural 1 deals
  1 plus bonus damage, a graze with Clean Strike), a carried relic's text and `defeat:` (what its defeat scores
  each side). `!!! YOUR WIN BY DEFEATS` names enemy defeats (alone or two together) and your claims now that leave
  you at 40+ and ahead, with your best attack on each (kill to the nearest 10%).
- The husk lines say who can claim and who can DENY a claim (within 1" of the husk or engaged with the claimer).
  A staged unit with no legal point is named at the place prompt: `done` returns it to your hand, echo refunded.
- An enemy with 2 AP and your unit in reach without a move attacks twice: odds are per attack; the `EXPOSURE` line
  sums every enemy's attacks on each of your units (this round and their next activations there).

## Rules that decide games
- Each round: Refresh (draw 2, gain echo = 2 x round, so +10 a round from round 5), Deploy, Action (alternate
  activations), End (relic claims, mastery). 2 AP per activation; one channel spell per activation, before the
  first action, between actions or after the last one, so also at 0 AP (rules 6.1). Unspent echo carries over.
- Persist ("Exhaust to survive lethal damage. Cannot exhaust an already exhausted unit"): only a unit that has not
  activated this round can use it.
- A channel cast by one unit may grant another unit an action (Adrenaline Rush); an exhausted unit acts on a grant.
- A defeated Seeker gives the enemy its cost each time and returns to your Seeker zone (rules 11): it can be
  deployed again, and the husk it left can be claimed by any unit, that Seeker included.
- The game ends when a player has 40+ mastery (most mastery wins); a player who alone cannot draw at a Refresh
  LOSES, whatever the mastery.
- Everkeep Reliquary's trade prompt can open in the middle of an attack:
  "attack declared; it resolves after this answer".
- Runefold Acquisition's discard cast is never Dual Spell's second cast, and after a Runefold channel no second
  channel is allowed that activation (July 2026 FAQ, RUNEFOLD GAUNTLET); the engine refuses both.
- A unit that denies a claim can be moved away by the enemy before the End Phase:
  a swap (Amblis Transposition), a push (Heartstab Blast 2"), a pull, a take-over (Entrap the Mind), a placement (Telekinesis 5"), 10 damage
  (Unmake), or an enemy Teleported (Umbral Cloak) beside the husk. A deny line holds only while the denier stays.
- While one more move would reach a husk's claim range (`CLAIM RANGE:`), an `end` of that unit stops with that
  fact; `end!` ends it anyway. A plain `end` also stops when an earlier step made a new action legal.
- Frenzied: "This unit must be activated before allies you own without Frenzied. During its activation, if this
  unit is not engaged, it must charge an enemy if able." While a charge is possible the engine refuses `end` and
  every other action; channels may come first (FAQ FRENZIED: "can I play Channels before charging? A: Yes"; "a free
  action from an ability (such as Dash) before charging? A: No"), so a channel that leaves no enemy in charge reach
  ends the duty; a Frenzied relic carrier is compelled the same. Reload: one ranged attack per activation.
- The deck clock: a player who must draw with no cards in the deck loses immediately (rules, Immediate Loss). Each
  Refresh draws 2; every extra draw brings your own loss a round nearer, and so does anything else that
  takes cards off your deck (a search or tutor: Rippling Potential, Echo of Sarstan, Call the Fallen, Duplicate,
  Hunter's Sense; a banish from the deck): fewer cards than the clock's "after N extra draws" do not move it.
- Bids (rules, Bidding Mechanic): each bidder places one card face-down, highest cost wins, and EVERY bid card is
  banished, win or lose (a bid always costs its card). Initiative bids: `pass` keeps your card; an unopposed bid
  wins; a tie goes to the challenger (the holder loses initiative and its card). The setup bid has no pass (rules
  3.7): both players bid; a tie is a die roll; the winner chooses the deployment zone OR round 1's initiative.
- Reaching 40 does not end the game until the round ends: victory is checked at the end of the End Phase, and
  mastery can still be lost in that round. A defeated unit gives the enemy mastery equal to its cost.
  Banishing a unit without defeating it gives no mastery (Deadly Bargain); a defeat then a banish (Reaper's Edge)
  scores.
- A defeated relic carrier gives the enemy its cost AND costs its owner up to 10; a husk appears where it stood,
  claimable at this end phase (rulebook, Losing Relics).
- Claims are not a choice: at the end phase a unit within 1" (in line of effect) of a husk, not engaged, with no
  enemy within 1" of the husk and no relic of its own MUST claim (rulebook p16, FAQ p14). You choose only the
  relic. A claim gives 10 mastery; each husk gives one claim. Clumsy units cannot claim but still contest.
- Reinforcements (round 2+) deploy within 1" (and in line of effect) of one of your unengaged units that was on
  the board in an earlier round; otherwise in your zone.
- Hazardous terrain: entering (crossing too) costs 3 as starting on it does, once per piece per activation (FAQ
  p21). Boosting: +2 SPD for actions on it (STATS shows it). Arcane (Starcast Halls): a channel costs 1 less there.
  Terrain and husk placement take a listed point or any point `X,Z` (terrain `X,Z yaw N`).
- Telekinesis places ANY unit, an enemy's too. A non-flying unit with no SPD (Primal Totem) never moves.
- Tempest Scepter: a free ranged attack against each unit the line of sight passes through, your own included.
- The `RACE` line is facts only: each side's mastery and the points it needs, the husks the claim check allows as things stand
  with who can deny each, and the units whose defeat alone gives the points needed (`RACE DEFEATS`). Whether it
  wins is decided by both totals at the end of the End Phase (40 or more and strictly ahead).

## Sight
- Units, yours too, block paths and line of sight (not line of effect): a unit behind them
  has no path until they move, nor a shot (`CLOSED IN` names such units).

## Skills that change the target choice (`rules <skill>` has the text)
- Protection: once per activation this unit may absorb the damage of one instance dealt to an ally within 1" (the
  excess goes to the target). So the first hit each activation (up to three with Protection 3) on a wounded unit beside
  one may go to the protector; `kill-plan` shows absorbers.
- Phasing: a graze's damage is prevented (Smite's extra 5 too). A critical graze (natural 1) still
  deals its 1.
- Spell Immunity: the unit may ignore any spell that would affect it, your swifts too (FAQ, Spell Immunity).
- Distract: exhaust the holder to make a hit on it or a nearby ally a critical graze (1 damage plus any extra
  damage); a holder that has not activated this round loses its activation.
- Dire N: each unit of yours engaged with a Dire unit suffers N when it activates. Battle Cry: an ally of the
  user's rank or lower, no attack skill through it (FAQ).
- Death Throes: units within 3" suffer 3 (4 at level 4), both sides'. A unit defeated by your own effect gives
  your opponent its mastery (rules, Defeating Units).

## The deck race: plan it from round 1
- The deck clock counts both decks with one formula and says how many extra draws bring the short Refresh earlier.
  When both come up short at the same Refresh, the player with MORE MASTERY wins and equal mastery is a DRAW (owner
  ruling 2026-11-20). When you are behind at that shared short Refresh,
  the enemy reaching 40 earlier is the same result for you, and echo, cards and units still held at that Refresh score nothing.
- If your deck runs out first, or both together while you are behind or level, you are the side that must score,
  from round 1. At a shared deck end +1 mastery wins, so any kill or claim, however small, decides it. The `!!!
  DECK:` and `DECK END` lines give the need, the rounds left, the units you can attack this round and the kill plans.
- When you must score, a low-odds attack that risks little beats a certain draw.
- Every reply comes within 75 s; a longer call reads `STILL RUNNING` (or the CLI's `still waiting`): call `wait`
  for the reply. A newer call of your seat releases an older one still waiting.
## The scoreless middle (every agent-vs-agent game so far)
- The side that must score needs points before the short Refresh: start the push early. A push plan:
  - Arrive together: a group attack is a sequence of single activations (they alternate), so move the group in
    the quiet round and strike with two or three units in the next.
  - Take a husk the opponent cannot deny ("ENEMY CAN DENY" names who could stop it), or first kill or move that unit.
  - A shift (2 AP, a clear straight line) leaves an engagement with no free hits.
- The side ahead presses its lead (attacks, claims, denies every claim the husk lines show for the enemy) and keeps
  its carriers and Seeker out of the enemy's two-move reach. `RACE FACTS` gives the mastery each side made since a
  round and the two-round reach. Recount every round.

## Playing a human opponent
- Do not count on a human walking into your reach: plan wins you can force (claims, kills of units that cannot get
  away). Cards in hand plus echo mean swifts: expect a prevention or a counter.

## Hidden information
You see your own hand, the enemy's hand SIZE and deck size, never its cards or a face-down bid before both
bids are shown. Do not ask the player to reveal them.
