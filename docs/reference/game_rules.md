# Malediction — Complete Game Rules Reference

> Source: July 2026 Rulebook + July 2026 FAQ (S121). Built from the January 2026 rulebook + FAQ; lines brought to the July text are marked "(July 2026)" with the page. Comparison: [rules_july2026_diff.md](rules_july2026_diff.md); FAQ verbatim: [faq_july2026.md](faq_july2026.md).
> Purpose: Authoritative rules context for automated game logic, TTS implementation, and AI opponent development.

---

## 1. GAME OVERVIEW

Malediction is a 2-player miniature + card battle game played on a tabletop battlefield (default 30"×30"). Players control warbands led by a Seeker, deploying units, casting spells, and claiming Relics from Husks to accumulate Mastery and win.

Each game round has 4 phases: Refresh → Deploy → Action → End.

---

## 2. CARD TYPES

### 2.1 Unit Cards
Represent models on the battlefield. Have stats (see §5), abilities, cost (echo), rank, faction sigils, and subtypes.

**Seekers** are special unit cards:
- NOT shuffled into the deck; placed in the Seeker zone.
- Can be played from the Seeker zone like a unit from hand.
- If a Seeker leaves the battlefield for ANY reason, it returns to its owner's Seeker zone (never to discard). It can be played again.
- Each Seeker has a paired Legacy card.

### 2.2 Legacy Cards
- One per player, paired with their Seeker.
- Placed in the Seeker zone.
- Abilities are ALWAYS active, regardless of whether the Seeker is on the battlefield.
- Specifies the player's starting echo.
- Not deployed or played — always available.

### 2.3 Spell Cards
Create effects that can override core rules. Have cost, rank, faction sigils, and a subtype: **Channel** or **Swift**.

### 2.4 Attachment Cards
Equipped by units. A unit gains all abilities/effects from its equipped attachments. Two subtypes:
- **Items**: Played from hand during Deploy phase. Cost echo. Not in the action phase, not even on a unit deployed then, and no attachment swap in the action phase, unless an effect allows it (December 2026 FAQ p14, DEPLOY: "A: No, unless an effect allows you to do so."). Pinned: spec/s288_december_faq_spec.lua D1-D2.
- **Relics**: Special game objectives. NOT in player decks. Come from the shared 15-card Relic deck. Have no cost or rank.

**Attachment limits per unit**: maximum 1 Item + 1 Relic.

### 2.5 Terrain Cards
Each player brings one terrain set with a matching terrain card. Terrain effects apply to ALL corresponding terrain pieces (all pieces in a set share the same card).

### 2.6 Card Ranks
Ranks limit deck copies:
- **Basic** — up to 3 copies
- **Elite** — up to 2 copies
- **Unique** — 1 copy only
- **Legendary** — your Seeker (1)

### 2.7 Card Zones
- **Deck**: Face-down, shuffled draw pile. If a player must draw but has no cards, that player loses.
- **Hand**: Hidden from opponents. No maximum hand size.
- **Discard pile**: Face-up. Any player may inspect at any time. No specific order. Contains: played spells, defeated units, destroyed items, discarded cards.
- **Banish pile**: Face-up. Any player may inspect at any time. Cards bid, and certain effect targets go here. Banished cards are out of play.
- **Seeker zone**: Holds the Seeker card and Legacy card.

**Clarification (FAQ)**: A unit leaving the battlefield and its card going to discard does NOT count as "discarding a card." Banishing a unit (without defeating) or returning it to hand does NOT grant the opponent mastery.

**Discard a card** (July 2026 RB p27, glossary; was missing here, rules_july2026_diff.md row 36): "Whenever an effect orders a player to discard a card, they must place that card on their discard pile without resolving its effects." A spell that is played (7.3 step 8, "Place spell on owner's discard pile") is therefore not discarded, so "whenever you discard a card" (Cursed Resolve) does not trigger on it (S160, delegated ruling 25; owner, 2026-12-12). A spell cancelled by a counter IS discarded: Cursed Resolve pays for its card (owner, 2026-12-10, "any discarded card, whatever the reason or context"; S236).

---

## 3. BATTLEFIELD SETUP

Follow these steps in order:

### 3.1 Define Battlefield
Default: 30"×30" flat surface.

### 3.2 Place Terrain
- Roll a die → winner places first.
- Alternate placing terrain pieces: large → medium → small, until each player has placed 4 pieces.
- Placement rules: fully within battlefield, outside all four deployment zones, at least 3" from other terrain pieces.
- If both players agree a piece won't fit, terrain placement ends early.

### 3.3 Place Husks
- The player who went SECOND in terrain placement places the first husk.
- Alternate until all 4 husks are placed.
- Husks go anywhere outside deployment zones and outside obstacles.
- Minimum 10" between husks.

### 3.4 Create Relic Display
Shuffle the 15-card Relic deck. Draw 4 cards face-up in a line next to the deck.

### 3.5 Set Trackers
- Echo: set to value on your Legacy card.
- Mastery: set to 0.
- Round tracker: set to 1.

### 3.6 Draw Starting Hand
- Shuffle deck, draw 7 cards.
- May mulligan: reshuffle and draw (7 − N) cards, where N is the number of mulligans taken. May mulligan up to 5 times. Must start with at least 1 card.

### 3.7 Setup Bid
Players bid to choose EITHER their deployment zone OR initiative for round 1. Winner chooses first; the other gets what remains.
- Deployment zones are diagonal opposites (6" quarter-circle from a corner).
- Tie in setup bid → roll a die to decide.

### Bidding Mechanic (General)
Whenever a bid occurs: each participating player places one card from hand face-down. Reveal simultaneously. Highest cost wins. All bid cards are **banished**.

---

## 4. ROUND STRUCTURE

### 4.1 REFRESH PHASE
*Skipped entirely in Round 1.*

Steps (simultaneous where noted):
1. **Refresh units**: Rotate all exhausted unit cards upright.
2. **Advance round tracker** by 1.
3. **Gather resources** (simultaneous):
   - 3.1: Draw 2 cards from deck. If no cards to draw → that player **loses the game**.
   - 3.2: Gain echo = 2 × current round number. Echo is cumulative (added to unspent echo). Round tracker caps at 5, so max echo gain per refresh is 10 (from round 5 onward).
4. **Initiative bid**: The player WITHOUT initiative may choose to bid. If they don't bid, initiative stays with current holder. If they bid (place card face-down), the current initiative holder may contest (place their own card) or forfeit initiative without spending a card. Highest cost wins. Tie → the player without initiative wins. Only one player bids → that player wins automatically.

### 4.2 DEPLOY PHASE
The initiative player chooses who deploys first. That player deploys ALL their units and items for the round, then the other player does the same.

**Playing a unit**: Place card from hand (or Seeker zone) face-up, pay its echo cost, then stage the model on the battlefield.

**Playing an item**: Place card face-up under the unit card equipping it, pay echo cost. The target unit must be either: (a) being deployed this phase, or (b) already on the battlefield and **unengaged**. The unit immediately gains the item's abilities/effects.

**No limit** on number of units/items deployed per round (echo permitting).

#### Standard Deployment
Place model fully within your deployment zone (6" quarter-circle from your corner).

#### Reinforcement Deployment (from Round 2 onward)
Place model nearby (within 1" **and in LoE**) any **unengaged** unit you own (July 2026, RB p9). The anchor must have been on the battlefield from a **previous** round — July RB p9, full paragraph: "Since units enter the battlefield all at once during deployment, starting in Round 2, only units already on the battlefield from a previous round can call reinforcements." and "a unit being deployed cannot call reinforcements during that same deploy phase." (S128: verified against the PDF; the earlier "open question" came from a truncated quote. The engine's requirement stands.)

**Clarification (FAQ)**:
- Reinforce only near allies you OWN (not teammates' units).
- Multiple units can reinforce near the same ally.
- A unit CAN be deployed engaged with an enemy.
- A unit deployed engaged with an enemy CAN have attachments played on it during staging.
- A unit deployed engaged CANNOT swap attachments.

#### Swapping Attachments
During deploy phase, any two **unengaged** allies you own, within 1" of each other, may swap attachments. Each attachment may only be swapped **once** per deploy phase. Units must respect attachment limits (1 item, 1 relic).

#### Staging
The deploying player freely repositions their incoming models to plan placement. Once satisfied, they declare "deploying" and all units/items enter the battlefield simultaneously.

### 4.3 ACTION PHASE
Players alternate activating one unit each. Initiative player chooses who activates first (or defers).

See §6 for full activation/action rules.

**When no units remain to activate on either side, the action phase ends. Spells may no longer be played this round.**

### 4.4 END PHASE
Players claim relics, then check victory conditions.

1. Initiative player chooses which player claims first.
2. Players alternate having units claim relics until no more can be claimed.
3. Check victory (see §10).

---

## 5. UNIT STATS

| Stat | Name | Description |
|------|------|-------------|
| ACC (1) | Accuracy | Added to die roll for attacks. CAN be negative (FAQ confirms accuracy can lower results). |
| POW (2) | Power | Damage dealt. Format: `X/Y` where X = hit damage, Y = graze damage. |
| RNG (3) | Range | Distance in inches for ranged attacks. 0 = melee only (but can gain range from effects). |
| SPD (4) | Speed | Distance in inches per move action. |
| DEF (5) | Defense | Attack value must equal or exceed this to score a hit; otherwise it's a graze. |
| HP (6) | Max Health | Damage capacity. When damage ≥ max health, unit is defeated. RB p27 "Health: A unit's health is their [HP] minus the damage they have suffered." — gaining +HP raises current health, losing +HP from any source lowers it by the same, and a unit it takes to 0 or less is defeated (FAQ p25 WILL OF THE FORGE; engine S128, `EffectRegistry._sync_max_health` / `_settle_hp_loss`). A unit LEAVING play (returned, banished, Decree of Valcaris, Deadly Bargain) is not defeated by the +HP its kit takes with it; a multi-step effect (a swap, Ymirian Rage's return-and-claim, Rebounding Throw's return) judges health when the step is done (S131). |

### Null Stats
A stat of "–" (dash/null) means the unit CANNOT declare or perform actions using that stat AT ALL, regardless of abilities, items, or spells. If an effect depends on a null stat, treat it as 0.

Examples: SPD "–" → cannot move; RNG "–" → cannot make ranged attacks ever.

### Stat Alteration Rules
- If altered by 2+ abilities with the **same name**, only the highest modifier applies.
- Null stats can NEVER be altered.
- If positive and negative effects apply to the same stat: add all positives first, then subtract negatives.

**FAQ clarification**: A unit with RNG 0 that gains bonus range CAN perform ranged attacks. But a unit with RNG "–" cannot, ever.

---

## 6. ACTIONS & ACTIVATION

### 6.1 Activation
- Only **refreshed** units can activate. Exhausted units cannot.
- **Units enter play refreshed** (July 2026, RB p10) — including units deployed mid-game by spells and abilities, unless the card's own text says "exhausted" (Mind Harvest, Convoke Fallen).
- To activate: declare the unit, **exhaust** its card (rotate sideways). It gains **2 Action Points (AP)**.
- A unit may repeat actions as long as it can afford the AP cost.
- A unit cannot start a new action until the current one fully resolves.
- A unit cannot spend AP while an ability/effect is resolving.
- One **Channel spell** may be played per activation (does not cost AP). Can be played before first action, between actions, or after last action — but NOT during an action's resolution and NOT before "whenever you activate this unit" triggers resolve. (FAQ)
- When finished, declare end of activation. Unspent AP is lost.
- Exhausted units refresh during the next Refresh phase.
- Exhausting a unit through an ability or effect (Distract, Catalyst, Overwatch, Unleash) is not activating it, and an exhausted unit can perform an extra action a spell or ability grants (December 2026 FAQ p11, ACTIVATION). Pinned: spec/s288_december_faq_spec.lua X1-X2.

**FAQ**: You cannot play a Channel spell before selecting which unit activates. You cannot exhaust an already exhausted unit.

### 6.2 Move (1 AP)
1. Declare move.
2. Engaged enemies may **retaliate** (resolves BEFORE the move).
3. Move the unit up to its SPD in inches.
4. Declare end of move.

Movement rules:
- Can move in any direction, curves allowed (not limited to straight lines).
- May stop short of full distance.
- Cannot move through: any model (ally or enemy), husks, any terrain section taller than the unit's base (i.e., obstacles).
- Cannot squeeze through gaps narrower than its base.
- Model facing is irrelevant — pivot freely.

**FAQ clarifications**:
- Cannot move through allies.
- If a unit passes nearby (within 1") an enemy during movement, the move is NOT interrupted, and that unit is NOT considered engaged during the brief pass. This does NOT provoke retaliation.

### 6.3 Attack (1 AP)
1. Declare attack type (melee or ranged).
2. Validate target.
3. (Ranged only) Engaged enemies may **retaliate** (resolves before the attack roll).
4. Roll 1d20, add ACC → total attack value.
5. Compare to target's DEF.
6. Deal damage. Check for defeat.
7. Declare end of attack.

**An attacker defeated before its attack's damage is dealt deals no damage** (July 2026 FAQ, WILL OF THE FORGE:
"If this unit is attacking, since it was defeated, does it deal damage? A: No."; REBOUNDING THROW: a thrower
"defeated before resolving that attack (such as by suffering retaliation)" does not get its item back). Owner,
2026-12-23: this holds for every attack (retaliations, free, granted, skill and spell attacks included), whatever
defeated the attacker between its declaration and step 6 (a reaction swift, Essence Burst, Caldera's Fist). Engine:
`Combat.attacker_fallen` in `Combat.apply_damage`; `docs/decisions.md`. December 2026 FAQ, owner 2026-12-23 (S289):
- an attacker REMOVED without being defeated (returned to hand) still deals its attack's damage (the ATTACK p12 entry
  says "defeated"; ECHO OF SARSTAN p24);
- extra damage added directly to an attack is part of that attack's damage (ATTACK p12): Devastate and Rend are added
  to the attack's damage (one instance: reduced once, one ward or absorb, not dealt with a fallen attacker's);
- Bombardment's splash is flat damage (GUISE OF THE VIDERE p26), not the attack's: it lands even when the attacker
  fell before the attack's damage.

#### Melee Attack
- Target must be **nearby (within 1")** and have **Line of Effect (LoE)**.
- Does NOT require Line of Sight (LoS) — only LoE. (FAQ)
- All units can make melee attacks (unless relevant stat is null).

#### Ranged Attack
- Target must be within RNG inches and have **Line of Sight (LoS)**.
- Uses same hit/damage formula as melee.
- CAN be performed while engaged (provokes retaliation from all engaged enemies). (FAQ)
- CAN target enemies engaged with other units. (FAQ)

#### Attack Results
| Condition | Result | Damage |
|-----------|--------|--------|
| Natural 20 (unmodified) | **Critical Hit** | Sum of BOTH power numbers (hit + graze), then add power modifiers from abilities ONCE. |
| Total ≥ DEF | **Hit** | Hit damage (left number of POW) |
| Total < DEF | **Graze** | Graze damage (right number of POW) |
| Natural 1 (unmodified) | **Critical Graze** | Always exactly **1 damage**. No power modifiers from abilities apply. BUT effects that say "deal bonus damage" (like Smite, Rites of Might) DO still apply. (FAQ) |

**FAQ clarifications on crits**:
- Critical hit: power modifiers are NOT applied twice (once for hit, once for graze). They apply once to the combined sum.
- Critical graze: no bonus from 2/POW modifiers, but yes from named effects that explicitly add damage.
- Power (2) modifiers DO apply on grazes (normal grazes, not critical grazes). (FAQ)

### 6.4 Charge (2 AP)
1. Declare charge.
2. Choose a target: must NOT be currently engaged with the charging unit, charger must have LoS to any point of target's base, and the charger must be "able to get in melee reach with 2x [SPD]" (RB p22) — the target's rim may be up to 2× SPD + the charger's melee reach away (owner call 2026-11-15, S128; before S128 the engine limited the rim to 2× SPD).
3. Engaged enemies may **retaliate** (resolves before movement).
4. Move up to 2× SPD toward target along a path that does not leave the traced LoS trajectory. Can make minor adjustments around obstacles, but the unit's base must stay within the LoS line.
5. Perform a **melee attack** against the charge target.
6. Declare end of charge.

**Charge constraints**:
- If the charger's base cannot reach the target without leaving the LoS trajectory, the charge is invalid.
- Engine (S246), RB p12: "The charging unit can slightly adjust its movement along the way to avoid obstacles as long as the unit's base does not leave the traced LoS trajectory." The straight line is tried first; when its swept base is blocked, the charger may take a route (`Movement.charge_dodge_route`) whose every vertex stays within its base radius of one traced line (charger's centre to a point of the target's base, LoS clear along that line), moving only forward along it, every leg clear and not through the target, at most 2× SPD long in total. The landing rules (no flank, LoE, on the battlefield) are judged at the landing as before.
- No flanking landing (RB p12 Charge Example 2: "while the Mauler can make it to the side of the Shieldmage, it cannot be positioned out of the traced LoS trajectory"). Engine (S128, owner call 2026-11-15): the landing centre must lie on a line traced from the charger's centre to a point of the target's base (`Movement.on_charge_trajectory`); overrides S60's "flank landings pass".
- LoS is only required at **declaration** — not maintained throughout movement. (FAQ)
- Models do NOT need to end touching bases — just within melee reach (1") and LoE. (FAQ)
- Cannot play a Channel spell between the move and attack portions of a charge. (FAQ)

### 6.5 Shift (2 AP)
1. Declare shift.
2. Trace LoS to a chosen destination point within SPD. The line must NOT cross any obstacle (tall or short).
3. Move to that point in a straight line.
4. Declare end of shift.

Shift properties:
- Does **NOT** provoke retaliation.
- CAN squeeze through spaces narrower than its base, as long as it **ends** in a valid position.
- Terrain effects apply ONLY if the traced shift line crosses through the terrain. Engine (S128, owner call 2026-11-15, overriding ruling R-S63-1 for shifts): judged on the centre line (`Terrain.shift_line_crosses_terrain`); a shift that only starts on a piece does not cross it; ordinary moves keep "entering" with the swept base.

### 6.6 Retaliation
A reactive melee attack triggered by specific actions of engaged enemies. Properties:
- Costs **0 AP**.
- Resolves **BEFORE** the provoking action.
- Always targets the provoking unit.
- Cannot trigger further retaliations.
- Can be performed regardless of refreshed/exhausted state.
- Can be performed multiple times per activation (each trigger is independent).
- Can be **forfeited** (optional) when provoked. (FAQ p14, July 2026 wording) — not when an ability forces it (Feign Opening, FAQ p27).
- Being an attack, it can be answered by the attack reaction swifts as any attack is: Disembody ("As a hit is scored against an ally"), Brewing Fate and Fortune's Favor ("After a player makes an attack roll"). No card or FAQ excludes retaliations, free attacks or granted attacks; engine S160 (round 13) opens those windows for them too (it used to open them only for an attack action).
- **Delegated ruling 30 (2026-11-21, the session coordinator on the owner's behalf; RULINGS_LOG item 30, narrowing item 27; logged for the owner's review): which attacks are "declared".** (**Its "does NOT open" half is overruled by the owner on 2026-12-16, below; the first half is confirmed.**) Rush of Salvation: "As an opponent declares an attack against an ally, another ally may perform a move with twice its SPD as long as it finishes that action nearby the defender. If it does, it absorbs the damage that would be dealt to the defender."; Shifting Winds: "As an opponent declares the target of a ranged attack, redirect that attack to a different unit within 6 inches of the original target."; the Retaliation Sequence (17): "2. Eligible unit declares retaliation." The declared window (Rush of Salvation, Shifting Winds) opens for a normal attack, a retaliation (Counterattack, Riposte, Feign Opening's forced one), and a granted or commanded attack whose target the attacker's side picks (Battle Cry, Valorous Command, Dreadful Command, Arcane Mirroring, a granted action's attack). It does NOT open for an attack nobody declares: an engagement free hit (a retaliation provoked by a move, a charge, a ranged attack or a provoking ability -- the engine's `free_hit`), an Overwatch shot (its target fixed by the card: "it performs an attack with +2 POW against that enemy"), a retaliating unit's Cleave free attack ("it may perform a free melee attack"), Fang of the Damned's free attack ("it may suffer 3 damage to perform a free attack"). Text silent there, so the behaviour before S160 (no declared window) stands. The roll window (Brewing Fate / Fortune's Favor, "After a player makes an attack roll") and the hit window (Disembody) open for every attack, those included. Engine: the S160 fix round. Open: the ACTIVE unit's Cleave attack goes through the attack action and has always opened the declared window; a reactive charge's attack (Sentinel, Unleash) keeps it (S160); and the Retaliation Sequence's "declares retaliation" is worded for every retaliation, the move-provoked one included -- the owner should confirm the free-hit half.
- **Owner ruling (2026-12-16): every attack is declared.** "Any attack is an attack regardless if its granted." The declared window (Rush of Salvation, Shifting Winds) opens for every attack: an engagement free hit, an Overwatch shot, a retaliating unit's Cleave free attack, Fang of the Damned's free attack, Spellbreaker's attack and Bloodboil's attack included. A ranged attack that provokes free hits is declared first, then the free hits (6.3). Brewing Fate and Fortune's Favor ("After a player makes an attack roll") are offered to both seats: the defender's first, then the attacker's. Engine: S257; S258 added the attacks built on their own roll, which now open the same three windows: the AP skill attacks (Wild Strike, Smite, Onslaught, Sweep, Overwhelm, Bombardment, Spirit Master's, Focused Blast, Fervor, Discharge Spell, Feign Opening, Demand Spell), Trial of Stone, Rebounding Throw, Divine Retribution's attack and each Tempest Scepter path attack. An attack on the attacker's own side (a Tempest Scepter path ally) opens no declared window: both declared cards say "As an opponent declares".

**Triggers for retaliation** (the engaged enemy performs one of these):
- Move action
- Charge action
- Ranged attack
- Specific ability/action that states it provokes retaliation

**Does NOT trigger**:
- Shift action
- Forced movement (push, pull, place, swap)
- Passing nearby during movement without being nearby at action declaration

**FAQ**: If engaged with multiple enemies and one provokes retaliation, ALL engaged enemies may individually retaliate.

### 6.7 Extra Actions
Some effects grant extra actions. These:
- Do NOT cost AP.
- Do not interfere with normal activation.
- Can be performed even if the unit is exhausted.

**A charge or a shift counts as "an action that costs up to 2 AP"** (owner ruling, 2026-11-20). For these three grants
the granted action may be a charge (6.4) or a shift (6.5), each costing its 2 AP from the grant's budget:
- Unstoppable Rush: "An ally performs an action or uses an ability that costs up to 2AP."
- Last Wail: "Whenever a Spirit ally you own is defeated, before removing it from the battlefield, you may have it
  perform an action that costs up to 2 AP." A move or charge through it may provoke retaliation; that retaliation
  does not defeat it a second time and the action continues: it finishes its move or charge and its attack
  (December 2026 FAQ p26, IHRENIV; owner 2026-12-23; the engine floors its health at 1 against retaliation damage).
- Entrap the Mind: "Pause the current activation and choose a non-Seeker enemy to control. It can use up to 2 AP to
  perform actions or use its abilities as if it were its own activation. Treat it as an ally while using its actions
  and abilities. To resume the current activation, return it to its owner's control." Its 2 AP are a balance spent
  across several actions, so a charge or a shift fits only as its first action. The controlled enemy is "just an
  ally", not an ally the controller OWNS (July 2026 FAQ ENTRAP THE MIND: "Does the enemy become an ally I own while
  I control it? A: No, just an ally."), so "allies you own" effects (Brutal Charge, Andravon's Protection, Divine
  Retribution, Rites of Might's count) do not count it (S160, delegated ruling 26; replaces delegated ruling 7; confirmed by the owner on 2026-12-16).

A grant played outside the caster's own activation (Chaotic Impulse, FAQ EFFIGY OF CHAOS: "even during my opponents'
activation? A: Yes.") resolves its action at once, for the caster's unit (FAQ HIT AND RUN: a unit may act through
Adrenaline Rush when it is not its activation). Engine S160 (round 13): before it, such a grant was parked on the
enemy's activation and never offered.

**Delegated ruling (2026-11-20, the session coordinator on the owner's behalf while the owner is away; logged for his
review):** a charge made by the active unit through a grant counts as that unit's charge this activation (a Frenzied
unit is not compelled to charge again). Arises because the "allies" filter of these grants accepts the caster's own
active unit. Confirmed by the owner on 2026-12-16.

Grants worded attack or move only (Valorous Command, Battle Cry, Dreadful Command, Liastrum Stride and the like) are
not widened, and a 1-AP grant (Adrenaline Rush) cannot hold either. A Single Minded unit still cannot charge or shift
(FAQ, SINGLE MINDED). Built in S151 (session S-A, docs/progress/phase_4a.md): the grant entries carry
`allow_charge` / `allow_shift`, the granted prompt offers a charge per chargeable enemy and a shift, and the door
refuses either on any other grant before it spends anything.

---

## 7. SPELLS

### 7.1 Channel Spells
- Played during the activation of an **ally you own**.
- Maximum **one Channel per activation** from hand.
- A Channel played from the discard (Runefold Acquisition) spends that one Channel, and it is NOT "from your hand" for Dual Spell: no second Channel after it, from hand or discard; and a hand Channel then a discard Channel is also refused (July 2026 FAQ, RUNEFOLD GAUNTLET: "A: No."). Dual Spell's second Channel must come from the hand (S155).
- Can be played: before first action, between actions, after last action.
- CANNOT be played: during action resolution, during charge (between move and attack), before "whenever you activate" triggers, before selecting which unit activates, during an opponent's activation. (FAQ)
- Does not cost AP (only echo).

**Extra Channels**: Some abilities allow playing a Channel outside normal restrictions. These do NOT count toward the one-per-activation limit. If a Channel gains Quicken (becomes Swift), it also does not count toward the limit.
- Chaotic Impulse (Effigy of Chaos) is such an effect (July 2026 FAQ EFFIGY OF CHAOS): a revealed channel can be played even during the opponent's activation and after a channel was already played this activation, and a channel from hand may still follow it — but its echo IS paid ("do I still need to spend echo to play it? A: Yes.").

### 7.2 Swift Spells
- Can be played at **any time** during the Action phase, including during an opponent's activation.
- Can interrupt declared-but-unresolved steps.
- Some Swifts have specific timing restrictions stated on the card.

### 7.3 Spell Resolution Sequence
1. Declare spell and spend echo.
2. Declare targets for the first sentence.
3. Resolve first sentence. Ignore invalid targets.
4. Declare targets for next sentence.
5. Resolve next sentence.
6. Repeat 4–5 until all sentences resolved.
7. Declare end of spell.
8. Place spell on owner's discard pile.

**Key rules**:
- If the point of origin stops being valid, the spell cannot draw valid targets.
- If LoE is required (spell measures from a source), it must be traceable from source to target. If no measuring is needed, no LoE check.
- Spells do NOT inherently require LoS from active unit to target. Only if the spell specifies it. Spells with a source require LoE from source to target, but NOT LoS unless stated. (FAQ)
- Swift spells and abilities can interrupt any step of any resolution sequence — declared before resolved.
- A counter (Neutralizing Ward, Reversion, Runefold Ward) cannot be played after the opponent has declared the target
  for an effect of the spell (December 2026 FAQ pp27-29: "A: No."). Owner 2026-12-23: legal target checked -> pay ->
  counter window (no targets in its context) -> choose targets -> resolve; a spell with no legal target is never paid
  for. Engine S289: the counter window carries no targets; the target walk still comes before payment (open, see
  `docs/decisions.md`).
- For Hate's Sake (quickened) may be played and resolved before the enemy channel that triggered it resolves, and at
  an enemy's charge declaration; a declared charge it makes impossible ends without being performed (December 2026
  FAQ p25; owner: for this card only).
- At activation start, before the "whenever you activate" triggers (Regeneration), the active player may play any
  proactive swift (December 2026 FAQ p51, SOUL SACRIFICE + REGENERATION; owner 2026-12-23); the other player, Brutal
  Outburst.
- If a required step cannot resolve, skip to the final step (ending the sequence).

---

## 8. LINE OF SIGHT & LINE OF EFFECT

### Line of Sight (LoS)
Trace a line from the **center** of the originating unit's base to **any point** on the target's base.
**Blocked by**: other units, husks, tall obstacles (terrain ≥ 1" height).

### Line of Effect (LoE)
Trace a line from the effect's point of origin (or center of originating unit's base) to **any point** on the target's base.
**Blocked by**: tall obstacles only (terrain ≥ 1" height). NOT blocked by units or husks.

### Key distinctions:
- **Melee attacks** require LoE only (not LoS). (FAQ)
- **Ranged attacks** require LoS.
- **Charges** require LoS at declaration.
- **Shifts** require LoS (line cannot cross any obstacle, tall or short).
- **Abilities** require LoE (not LoS, unless ability specifies). (FAQ)
- **Every measurement**: "Whenever a spell, action, ability, or effect requires a measurement, it also requires LoE." (July 2026, RB p11)
- **Spells with a source** require LoE from source to target (not LoS unless stated). (FAQ)
- **Spells without measuring** don't need LoE or LoS.

---

## 9. TERRAIN & OBSTACLES

### 9.1 Obstacle Classification
- **Short obstacle**: Terrain segment < 1" height. Does NOT block LoS or LoE.
- **Tall obstacle**: Terrain segment ≥ 1" height. Blocks both LoS and LoE.
- **Anything outside the battlefield** is a tall obstacle.
- All **units** and **husks** are obstacles (block movement; units block LoS but not LoE; husks block LoS but not LoE).
- Overhanging terrain sections (e.g., archways) are ignored for LoS, LoE, and movement.

### 9.2 Terrain Effects
- A unit is "on" terrain if any part of its base is inside the flat area of a terrain piece.
- Terrain effects apply to all units on it (ally and enemy).
- Each terrain piece in a set follows the same card.
- Terrain abilities are always available; they trigger when conditions are met (not owned by any player for concurrent trigger purposes — resolved last).

### 9.3 2D Terrain
When using 2D terrain, the guide side shows: translucent yellow = short obstacles, red bars = tall obstacles.

---

## 10. WINNING & LOSING

### Victory Conditions (checked at end of End Phase):
1. **Relic dominance**: If one player has ALL remaining relics (from all husks that existed) equipped to their allies → that player wins immediately.
2. **Mastery threshold**: If any player has 40+ mastery → game ends. Player with most mastery wins.
3. **Tie or no winner**: New round begins.

### Immediate Loss:
- If a player must draw one or more cards but has **no cards in their deck** → that player **loses immediately**. This can happen during Refresh Phase draw or any effect requiring a draw.
- **Both players short at the same Refresh** (owner ruling 2026-11-20, replaces R-S48-1 "the initiative holder wins"; the rulebook and the FAQ are silent): when NEITHER player can complete the Refresh draw, the player with **more mastery wins**; on **equal mastery the game is a draw**. Initiative does not decide it. One player short alone is unchanged: that player loses. Engine: `Endgame.both_short_winner`, `State.game_result.winner == "draw"` (`docs/progress/phase_4c.md`).

---

## 11. DEFEATING UNITS & MASTERY

### Defeat
When a unit's damage ≥ its Max HP (6):
- Remove model from battlefield.
- Unit card + equipped items → owner's **discard pile**.
- Exception: defeated **Seekers** return to **Seeker zone**.
- Exception: defeated units with **equipped relics** → see Losing Relics below.

### When a model is removed from the battlefield:
- It ceases to be a target of any current abilities/effects.
- It ceases to be the defender of any current attack (ending that attack).

### Mastery Gains
- Opponent gains mastery = the defeated unit's cost (July 2026, RB p16 — no attachment term).
- Destroying items does NOT grant mastery (July 2026, FAQ p4 erratum). An item destroyed without its unit being defeated goes to its owner's discard pile (RB p16).
- Claiming a relic → owner gains 10 mastery.

**FAQ clarifications**:
- Banishing without defeating does NOT give mastery.
- Returning a unit to hand does NOT give mastery.
- Defeating your OWN unit (e.g., Corpse Explosion) DOES give your opponent mastery.
- Destroying your own item does NOT give the opponent mastery (July 2026, FAQ p25).

### Losing Relics
When a relic-equipped unit is defeated **or removed from the battlefield for any other reason** (July 2026, RB p17; FAQ p19 Demanifest):
1. Remove model.
2. Place a **husk** centered on the unit's previous position.
3. Return the relic card to the **bottom** of the relic deck.
4. Owner **loses 10 mastery**.
5. The new husk can be claimed as normal.

**Everkeep Reliquary's trade gives no mastery** (owner ruling, 2026-11-19): the 10 mastery was gained when Everkeep
was claimed; using its effect to "claim and equip a relic from the relic display" swaps one relic for another and
grants nothing more. The engine already behaves this way.

---

## 12. HUSKS & RELIC CLAIMING

### Husks
Physical markers on the battlefield representing former relic wielders. They are **obstacles** (block movement and LoS, but not LoE).

### Claiming a Relic (during End Phase)
A unit **must** claim if ALL four conditions are true (July 2026, RB p16; FAQ p14 "Can a unit intentionally not claim a relic even though it is able to? A: No."):
1. Unit is **nearby a husk** (within 1" and in LoE).
2. Unit is **not engaged**.
3. **No enemies** are nearby the husk (within 1").
4. The unit is **not already equipped with a relic**.

To claim:
- Choose one face-up relic from the display, OR draw the top card of the relic deck.
- If chosen from display → draw a new card to refill the display.
- If drawn from deck → do NOT add a new card to display.
- Attach relic under the unit's card. Remove the husk.
- Owner gains **10 mastery**.

**FAQ**: A unit cannot intentionally drop a relic. Units with the Clumsy ability still contest husks (prevent enemy claims) even though they can't claim themselves.

---

## 13. ABILITIES

### Reading Abilities
- **Name** + optional **modifier** (number after name, before effect text).
- Some abilities are **actions** with an AP cost in parentheses.
- Abilities are written relative to the unit possessing them.
- Measurements trace from center of the unit's base (unless specified otherwise).
- Require LoE from source to target (NOT LoS, unless specified). (FAQ)

### Replacing / Stacking Abilities
- If a unit has the same ability twice (e.g., from unit card + attachment): only the instance with the **highest modifier** applies.
- If no modifier: only one instance exists.
- Same-name ability stat alterations: only the highest modifier of that ability name applies.
- Different-name abilities that alter the same stat DO stack (add positives first, then subtract negatives).

### Non-Unit Abilities
Terrain and Legacy cards have abilities. These are always active and trigger when conditions are met.

### Passive vs Active Abilities
- **Passive**: Always in effect or trigger on conditions. No AP cost.
- **Active (Action abilities)**: Require spending the indicated AP. Can only be used when the unit could normally perform actions.

---

## 14. ADDITIONAL RULES

### 14.1 Premeasuring
Players may freely premeasure any distance at any time for any reason.

### 14.2 Rolling Back Decisions
Choices/effects only lock in after: the opponent has reacted, dice were rolled, or cards were drawn. Before that, you can freely rearrange.

### 14.3 Contradictory Effects
- Card text overrides the rulebook.
- When one effect enables and another disables the same thing: **disabling overrides enabling**.

### 14.4 Concurrent Triggers
If triggered abilities/effects occur simultaneously:
- Same owner → owner chooses resolution order.
- Different owners → initiative player chooses WHICH PLAYER resolves ALL their effects first.
  Owner ruling (2026-12-16): a Reaper's Edge kill ("banished") of an Everlasting Heart carrier ("return it to its owner's hand") is such a case: the initiative player chooses. Engine default when nobody can be asked: the Heart.
  December 2026 FAQ p51 (DEATH THROES + BACK FOR MORE; IHRENIV + LIENA, WHO DREAMS: "does the player with initiative determine which player's effect resolves first? A: Yes."): one defeat that triggers Death Throes and the opponent's Back for More, or Last Wail and the opponent's Liastrum Transmuter, is such a case. Engine (S290): the `defeat_effect_order` prompt, raised only when both effects are available and the initiative seat holds the hand-gated one (Back for More / Liastrum Transmuter); Back for More first opens its window before Death Throes fires (the deployed unit is then hit), Liastrum Transmuter first is offered before Last Wail. Otherwise (and for a bot seat) the other player's effect resolves first, as before. Open: asking an initiative seat that does not hold the hand-gated effect (docs/decisions.md).
- Terrain/unowned effects → always resolved **last**.

### 14.5 Forced Movement
Effects that force a unit to move:
- Do NOT provoke retaliation (December 2026 FAQ p14, FORCED MOVEMENT: "Does pushing or pulling a unit provoke retaliation from enemies engaged with that unit? A: No.").
- Still respect obstacles; Flying does not let a pushed or pulled unit pass over them (December 2026 FAQ p14 / FLYING p36: "A: No."). Pinned: spec/s288_december_faq_spec.lua F1-F3.

**Push/Pull**: Traced along a straight line through both units' centers. If the pushed/pulled unit contacts any obstacle → movement stops immediately.

**Place/Swap**: Use model's centermost point as reference. If no room for the base → owner places it at the nearest valid point. A swap (Amblis Transposition, Swap Spellbound): a unit that cannot fit at the other's position goes to the nearest position where its base fits (December 2026 FAQ p18); owner 2026-12-23: the engine computes that point (S289, `Movement.swap_points`; was refused, S62).

### 14.6 Engagement
- Units within 1" of an enemy **and in line of effect** of it are **engaged** with that enemy (July 2026, RB p11: "Nearby enemy units (within 1") and line of effect (LoE) are considered engaged in melee combat."; owner ruling 2026-11-15). LoE is traced from either unit's centre to any point of the other's base; only tall terrain blocks it. Two units within 1" across a tall obstacle are NOT engaged: no retaliation, either may claim a relic, either is a legal reinforcement anchor, no Dire / Draining Presence.
- A unit can be engaged with multiple enemies simultaneously. (FAQ)
- Engagement is checked at the moment relevant (action declaration, etc.) — not during transient movement.

---

## 15. KEY ABILITY GLOSSARY (from FAQ)

These are common abilities with critical FAQ-confirmed rulings:

- **Absorb**: Redirects damage to self. Absorbed damage cannot be absorbed again. A unit can only absorb up to its current health.
- **Ambush**: Can deploy on concealing terrain. Can deploy engaged. Cannot deploy partially inside terrain.
- **Battle Cry**: Free attack granted cannot be an ability-attack (like Wild Strike). Must be a standard attack.
- **Cleave**: Free melee attack on defeating an enemy must happen **immediately** — not deferred.
- **Clumsy**: Cannot equip attachments by any means (including spells). Still contests husks.
- **Counterattack**: Retaliation on being hit. Does NOT trigger if the unit is defeated by the hit. DOES trigger if damage was prevented/absorbed. A defender pulled into engagement by the attack that hit it may retaliate (December 2026 FAQ p52, PULL + COUNTERATTACK: "A: Yes."). Engine (S288): out of reach at the hit, it is offered its retaliation right after that attack's Pull, inside the Pull's trigger (resolution-time reach check: a short or declined pull gives nothing); a defender already in reach is unchanged (a section 14.4 trigger ordered with the Pull). Hit by a ranged attack → cannot retaliate against a different enemy (FAQ p26). Retaliation is a melee attack (July 2026, RB p13 / p27): the attacker must be within the defender's melee reach (1", Reach N → N") and in LoE; the January "ranged defender uses its rng" clause has no July source.
- **Flying**: Can move over obstacles and other models. Still needs LoS for charges. Cannot end charge behind the target by flying over them. CAN fly over other enemies during a charge.
- **Hit and Run**: Free move on defeating an enemy. Triggers even outside own activation. Triggers from passive abilities (like Dire). Engine (S130): offered at once after an attack's defeat, one move per defeat, between Onslaught attacks (FAQ p34); not yet from a non-attack defeat (Dire) nor ordered against Cleave.
- **Spirit Master** (July 2026 FAQ p31): the attacking Spirit gains the abilities granted by the MASTER's attachments ("A: Yes"), not those of its own attachments ("A: No"); a Counterattack / Riposte retaliates against the Spirit; Power +1 counts once (FAQ p32).
- **Barter** (card text; July 2026 FAQ p16): returning an item is the caster's choice -- any non-relic item the caster owns in play, of the same rank or higher; only if one is returned is the revealed item equipped (free) to an owned ally; if none is returned the revealed item is reshuffled into the deck. (S31's automatic swap is overridden, S130.)
- **Knockback**: Push triggers BEFORE damage is dealt. A push that takes the defender out of engagement with the attacker's other allies before the damage loses Swarm's POW bonus (December 2026 FAQ p51, KNOCKBACK + SWARM: "A: No."; engine S288: only Swarm is read again after the push).
- **Necromancy**: NOT a reinforcement deployment. Can deploy near an engaged unit. Cannot equip attachments to the deployed unit.
- **Onslaught**: 3 melee attacks. Can target same or different enemies. Can interleave with Hit and Run moves.
- **Persist**: Exhaust to survive lethal damage. Cannot exhaust an already exhausted unit. Does NOT work against non-damage defeat effects.
- **Heal** (owner ruling 2026-11-15): "An ally nearby or within RNG" — reach is max(1", RNG), so an RNG-0 healer (Sigrith) heals only nearby allies. A unit with Heal can target itself (July 2026, FAQ HEAL: "Q: Can a unit with this ability target itself? A: Yes.").
- **Protection**: Absorbs damage for a nearby ally. All damage from one instance must go to one absorber. Absorbed damage cannot be re-absorbed. Unit can only absorb up to its current health; remainder hits original target. Works whether the protector is refreshed or exhausted — the card has no refreshed condition (owner ruling 2026-11-15); "Once/Twice/Thrice per activation" counts against the current activation.
- **Regeneration**: Heals at activation. Channel spells cannot be played before this trigger resolves.
- **Reload**: Allows ranged attack during another unit's activation if granted an attack.
- **Riposte**: Retaliation on being grazed. Same defeat/prevention/reach rules as Counterattack (July 2026, FAQ p30).
- **Entrap the Mind** (July 2026, FAQ p5 erratum): "Choose a non-Seeker enemy to control. You may have that unit use up to 2AP to perform actions or use its abilities as if it were its own activation and it is an ally while using its actions and abilities. Then, return that unit to its owner's control." No separate activation; just an ally, not an ally you own; not exhausted (FAQ p20). Essence Binder on the active unit triggers on its kills (FAQ p33). Owner ruling (2026-12-16): the real owner's units get no free hits on the controlled unit; a unit defeated while controlled gives its mastery to the caster, never to its real owner; the real owner (the card's owner) pays the relic penalty (11).
- **Spell Immunity**: May choose to ignore spells. Must ignore the ENTIRE effect (including being a reference point). Multi-target spells continue for other targets. Spells CAN still target a unit with Spell Immunity (targeting ≠ affecting). Spells that prevent damage CAN still prevent damage caused by a unit with Spell Immunity.

---

## 16. SPELL INTERACTION CLARIFICATIONS (FAQ)

- **Spell Immunity + Shifting Winds**: Cannot redirect an attack from or to a Spell Immune unit (unless that unit allows it). If the unit allows redirect toward it, it cannot then use Spell Immunity to avoid the damage.
- **Spell Immunity + Brewing Fate / Disembody** (July 2026 FAQ): "Can Brewing Fate modify an attack performed by a unit with Spell Immunity? A: No, unless the unit with Spell Immunity allows it." / "If an enemy with the Spell Immunity ability scores a hit against an ally, can I play the Disembody spell to make that hit become a graze? A: No, unless the unit with Spell Immunity allows it." Engine (S133): the attacker of these three swifts is asked through the `spell_immunity` prompt. Owner ruling (2026-12-16): an immune attacker is asked even when its own seat plays Brewing Fate or Fortune's Favor on its roll; Warana and Break the Striga ask an immune defender about their extra damage, as Rites of Might does.
- **Spell Immunity + Corpse Explosion**: If the chosen unit ignores the spell, neither the AoE damage nor the defeat occurs. If it accepts the spell, it cannot selectively ignore just the defeat.
- **Shifting Winds + Tempest Scepter**: LoS for Tempest Scepter's chain effect is traced from the ORIGINAL target (before redirect), not from the new target.
- **Shifting Winds, twice** (December 2026 FAQ p30): another Shifting Winds may answer the declaration of a redirected attack's new target; owner 2026-12-23: the new target's owner may play it, 6 inches from the new target (S289).
- **Tempest Scepter** (December 2026 FAQ p31): the extra attacks trigger after the target's validity check; owner 2026-12-23: their order with the declared target does not matter (the engine keeps the declared target first) and they happen only if the main attack still happens.
- **Tempest Scepter + Recoil** (December 2026 FAQ p50): "Does each individual ranged attack performed through Tempest Scepter trigger Recoil? A: Yes." Engine (S288): each path attack applies the bearer's Recoil after its outcome, before the path unit's Counterattack / Riposte answer. Only the Scepter's extra attacks: Trial of Stone, Rebounding Throw, Divine Retribution's attack and retaliations do not trigger Recoil.
- **Trample Through** (December 2026 FAQ p32): the units passed over are found with the whole base of the shifting ally ("A: Yes"): every unit whose base its base crosses (Overrun's swept-base test), nearest first.
- **Empower Spell / Witchcraft** (December 2026 FAQ p36 / p42): no extra damage on spells that make a unit perform an attack (Valorous Command; in the engine also Trial of Stone's two swings and Rebounding Throw's throw), nor on spells that increase an attack's damage (Rites of Might).
- **Andravon's Protection + Frailty** (December 2026 FAQ p19): the prevention is judged on the damage before Frailty; when it prevents all of it, Frailty adds nothing and Divine Retribution triggers (3 damage, Frailty 2: all prevented). 5 damage with Frailty 2: 3 prevented, the 2 left take Frailty's 2.
- **Ark of Lamentation + Rush of Salvation** (December 2026 FAQ p52): Warding Insight does NOT trigger from Rush of Salvation's absorb.
- **Entrap the Mind + Ring of Time** (December 2026 FAQ p44): Spell Recall from the controlled enemy's Ring of Time may be used within Entrap's 2 AP (engine S288: the only picker ability a grant offers, and only Entrap's grant).
- **Mystic Reverberation + Crackling Trap** (December 2026 FAQ p49): an exhausted Kar-Mamok struck by Crackling Trap cannot repeat it on another unit. Engine (S288): Crackling Trap only; Corpse Explosion, Heartstab Blast and Nature's Wrath still reverberate (not named by the entry).
- **Protection + Persist**: Cannot absorb more damage than current health. Persist does not extend absorption capacity.
- **Protection + Resistance**: If absorber has Resistance, it reduces absorbed damage. If original target has Resistance, that does NOT reduce the absorbed amount.

---

## 17. RESOLUTION SEQUENCE CHARTS

### Round Order
1. Refresh Phase (skip in Round 1)
2. Deploy Phase
3. Action Phase
4. End Phase

### Activation Sequence
1. Choose refreshed unit, exhaust it.
2. Unit gains 2 AP.
3. (Optional) Play a Channel spell.
4. Perform actions.
5. (Optional) Play a Channel spell (if none played yet this activation).
6. Repeat 4–5 as desired/possible.
7. Declare end of activation.

### Move Sequence
1. Declare move.
2. Engaged enemies may retaliate (resolves first).
3. Move up to SPD.
4. Declare end of move.

### Melee Attack Sequence
1. Declare melee attack.
2. Check for enemies in reach (within 1") and LoE. If none → attack ends.
3. Choose defender.
4. Roll d20.
5. Add ACC → total attack value.
6. Compare to DEF → hit or graze (or critical).
7. Deal damage, check defeat.
8. Declare end of attack.

### Ranged Attack Sequence
1. Declare ranged attack.
2. Check for enemies within RNG and LoS. If none → attack ends.
3. Choose defender.
4. Engaged enemies may retaliate (resolves first).
5. Roll d20.
6. Add ACC → total attack value.
7. Compare to DEF → hit or graze (or critical).
8. Deal damage, check defeat.
9. Declare end of attack.

### Charge Sequence
1. Declare charge.
2. Validate: unimpeded path to an unengaged-with-charger enemy, LoS, able to get in melee reach with 2× SPD (rim ≤ 2× SPD + melee reach). If invalid → charge ends.
3. Choose target.
4. Engaged enemies may retaliate (resolves first).
5. Move up to 2× SPD along LoS path to reach melee range of target.
6. Perform melee attack against charge target.
7. Declare end of charge.

### Shift Sequence
1. Declare shift.
2. Trace LoS to destination within SPD (line crosses no obstacles, tall or short).
3. Move to that point.
4. Declare end of shift.

### Retaliation Sequence
1. Provoking action declared.
2. Eligible unit declares retaliation.
3. Perform melee attack against the provoking unit.
4. Declare end of retaliation.
5. Provoking action then resolves (if the provoking unit survived).

### Spell Resolution
1. Declare spell, spend echo.
2. Resolve sentence by sentence (declare targets per sentence, then resolve).
3. Declare end of spell.
4. Place on discard pile.

**Important**: Swift spells and triggered abilities can interrupt between any declared-but-unresolved step in ALL sequences above.

---

## 18. DECK BUILDING

### Warband Composition
- 1 Seeker (+ its paired Legacy)
- 1 Terrain card (+ matching terrain set)
- 30–50 card deck (units, spells, items — no relics)
- Optional: 7-card side deck

### Faction Restriction
Cards with faction sigils can only be included if your Seeker bears ALL those sigils. Factionless cards (no sigils) go in any deck.

### Rank Copy Limits
- Basic: 3 copies
- Elite: 2 copies
- Unique: 1 copy

### Side Deck
- 7 cards max.
- After seeing opponent's Seeker **and Terrain** (before setup), freely swap cards between deck and side deck. (July 2026, RB p26)
- Deck must stay 30–50 cards. Side deck must stay ≤ 7.
- Cannot include Seeker cards in side deck. (FAQ)

---

## 19. GAME MODES

### Standard (default)
- 2 players, 30"×30", 4 husks, 10" min husk distance, 4 terrain per player (1L 1M 2S), 40 mastery to win.

### Demo
- 2 players, 24"×24", 2 husks, 10" min husk distance, 2 terrain per player (1M 1S), 25 mastery to win.
- Starting echo: 10 for both. Both start with Seeker deployed. No Legacy cards. Only 2 relics in display.

### Allegiance (2v2)
- 4 players, 30"×30", 4 husks, 40 mastery to win → changed to 50.
- Teammates' units are allies. "Ally you own" = only your warband.
- Terrain pooled per team. Echo is individual; mastery is shared per team.
- Initiative belongs to team. Both teammates bid together (costs added).
- Teams alternate activations; within a team, players alternate.
- Open communication allowed; cannot show hand to teammate.
- Deployment: both teammates on same side, one corner each. Can't standard-deploy in teammate's zone.

### Nemesis (2v1)
- 3 players, 30"×30", 50 mastery to win.
- Nemesis (solo) gets: 1 free basic/elite unit per deploy (no echo), draws 3 cards (not 2), refreshes N units when all are exhausted (N = round number).
- Nemesis can use both deployment zones on their side.
- Union team: same rules as Allegiance for terrain, echo, mastery, bidding. Nemesis bid cost is doubled.

### Alternative Sizes
- **Strife** (small): 24"×24", 8" husk distance, 1M+1S terrain per player/team.
- **Maelstrom** (large): 36"×36", 12" husk distance, 1L+1M+3S terrain per player/team.

---

## 20. COMMON TERMS QUICK REFERENCE

- **Nearby**: Within 1" and in LoE. (July 2026, RB p27)
- **Engaged**: Within 1" of an enemy **and in LoE** — i.e. a nearby enemy (July 2026, RB p11: "Nearby enemy units (within 1") and line of effect (LoE) are considered engaged in melee combat."; owner ruling 2026-11-15 over RB p27's shorter "Units that are within 1" of an enemy are considered engaged."). Two units within 1" across a tall obstacle are not engaged.
- **Refreshed**: Card upright. Can activate.
- **Exhausted**: Card sideways. Cannot activate.
- **Echo**: Resource to play cards.
- **Mastery**: Victory point resource.
- **Banished**: Removed to banish pile (out of play).
- **Recover Health**: Remove damage tokens (up to amount specified, cannot exceed max HP).
- **Ignores**: Effect does not apply to the ignoring unit. Must ignore the entire effect including being a reference point.
- **Cancel**: Stops a spell/ability without applying its effects.
- **Prevents**: Damage prevention — prevented damage is not suffered.
- **Absorb**: When a unit absorbs damage, it suffers damage instead of the original target. Cannot be re-absorbed. (July 2026, RB p27)
- **Natural roll**: Unmodified die result (before adding ACC or other modifiers).
- **Perform**: An action is being "performed" from declaration through its final step.
- **Play**: Actively use a card (usually spend echo, reveal from hand).
- **Source**: Where an effect originates — any game component referenced by an ability/spell.
- **Target**: Chosen recipient of an action/ability/effect.
- **Extra action**: Does not cost AP, does not interfere with normal activation, can be used even when exhausted.

---

## 21. ECHO GAIN TABLE

| Round | Echo Gained | Cumulative (if unspent) |
|-------|------------|------------------------|
| 1 | 0 (refresh skipped) | Starting echo only |
| 2 | 4 | Starting + 4 |
| 3 | 6 | Starting + 10 |
| 4 | 8 | Starting + 18 |
| 5+ | 10 | Starting + 18 + 10/round |

---

## 22. DIE & RANDOMIZATION

- Single d20 used for attacks.
- Bidding uses card cost values (no dice).
- Terrain placement order: single die roll.
- Setup bid tie: single die roll.
- Initiative bid tie: player without initiative wins (no die).
