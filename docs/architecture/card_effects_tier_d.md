# Tier D — Complex Interaction Mechanics

**~15% of all mechanics. Each needs substantial custom code and complex player interaction.**

These are the hardest mechanics to implement. They involve multi-step resolution flows, timing-sensitive interrupts, deck browsing, control transfer, or complex conditional branching. Most are spells (especially swifts) and legacy global effects.

---

## Complex Deployment Spells

These spells put units onto the battlefield mid-game, often with conditions and attachment transfer. Each is a multi-step flow.

| Spell | Type | Cost | Steps |
|-------|------|:----:|-------|
| Answer the Call | Channel | 2 | 1) Select unit card from hand 2) Select engaged ally for reinforcement anchor 3) Validate unit can be deployed as reinforcement to that ally 4) Place unit 5) Pay echo for unit |
| Dimension Breach | Channel | 4 | 1) Select unit from hand 2) Select any point on battlefield 3) Deploy unit there 4) Pay echo for unit |
| Duplicate | Channel | 5 | 1) Select ally on battlefield 2) Search deck for copy of that unit 3) Deploy copy nearby selected ally 4) Shuffle deck |
| Decree of Valcaris | Channel | 6 | 1) Select non-Seeker ally to return to hand 2) Select unit of same rank or lower to deploy in its place 3) Transfer attachments from returned unit to deployed unit 4) No echo for deployed unit |
| Deadly Bargain | Channel | 2 | 1) Select basic/elite ally to banish 2) Optionally return a unit from discard to hand 3) Optionally play a Spirit unit, deploying in banished ally's place 4) Transfer attachments from banished ally to deployed Spirit |
| Back for More | Swift | 2 | **Timing**: As an enemy is defeated. 1) Select Fallen unit from discard 2) Deploy in defeated enemy's place 3) Equip any relic the defeated unit had |
| Consume Carcass | Channel | 2 | **Conditional**: If a unit entered discard this activation, gains Quicken (becomes playable as swift). 1) Banish unit from any discard 2) If banished, an ally recovers 3 health |
| Ravenous Swarm | Channel | 3 | **Conditional**: If an ally was defeated this activation, gains Quicken. 1) Deal 4 damage to enemy 2) Deal 2 damage to ally |

**Implementation challenges**:
- Attachment transfer: need to move equipped items from one unit to another, respecting slot limits
- "Play a unit without spending echo": bypass the normal echo cost check
- Decree of Valcaris: the rank comparison is between the returned and deployed units
- Back for More fires at a specific timing point (enemy defeat) — requires swift interrupt window.
  ✅ **SHIPPED in S32** and driven live: the `enemy_defeated` emitter was converted, cast door 9
  walks the card's `card_name` slot, and the defeated unit's relic is **transferred** to the
  redeployed unit rather than dropped (owner's ruling — see `answer_protocol.md` §8 ruling 5).
  It is the first reaction-only swift with a target shape that works from a seat.
- Consume Carcass/Ravenous Swarm have conditional type changes (channel → swift timing) — the engine must track whether their Quicken condition is met and change their playability window

---

## Multi-Step Resolution Spells

These spells require branching logic, multiple sequential choices, or complex conditional effects.

| Spell | Type | Cost | Resolution |
|-------|------|:----:|------------|
| Entrap the Mind | Channel | 6 | Pause current activation. Select non-Seeker enemy. That enemy can spend up to 2 AP on actions as if it were an ally (using its own stats but treated as ally for targeting). After 2 AP or done, resume original activation. **This is the most complex spell in the game.** |
| Rippling Potential | Channel | 5 | Search deck for up to 2 different basic/elite channels. Add both to hand. Play one without echo. Shuffle deck. **3 sequential choices**: pick card 1, pick card 2, choose which to play free. |
| Rites of Healing | Channel | 4 | Choose one: (A) ally recovers 10 health, or (B) up to 3 allies each recover 5 health. **Branching**: mode A needs 1 target, mode B needs up to 3. |
| Choice of Brutality | Channel | 3 | Look at top 2 cards. Add 1 to hand, banish the other. Deal damage to enemy equal to banished card's cost. **3 steps**: view cards, choose, deal damage. |
| Dilemma of Fate | Channel | 3 | **Opponent** chooses which effect: (A) ally recovers 8 health, or (B) up to 2 enemies take 4 damage. In solo training, engine must present the choice (or player picks for "opponent"). |
| Mind Harvest | Channel | 2 | Look at opponent's hand. Choose a unit. Opponent must deploy it exhausted without echo. You gain echo = its cost. **Requires seeing opponent hand + forced deployment.** |
| Pact of Demise | Channel | 2 | Select own non-Seeker ally + engaged enemy of same rank or lower. Both are defeated. **Two targets with mutual constraints** (must be engaged with each other, rank comparison). |
| Spell Plunder | Channel | 3 | Play basic/elite spell from opponent's discard without echo. Banish after. **Browse opponent's discard → select spell → resolve it → banish.** |
| Death's Call | Channel | 5 | Deal 3 damage to each non-Fallen unit. For each defeated, draw a card. **Mass damage + conditional draws.** |
| Demanifest | Channel | 6 | Return non-Seeker unit + its non-relic attachments to hand. It loses any relic. **Requires detaching relic, returning other items to hand.** |

**Implementation challenges**:
- Entrap the Mind: temporarily gives control of an enemy to the active player. Needs a "controlled enemy activation" mode where the enemy's actions are chosen by the player but still follow rules (AP limit, valid actions). Activation state must be saved/restored.
- Dilemma of Fate: in solo mode, who makes the opponent's choice? Options: (a) always pick worst for the player, (b) let the player pick, (c) random.
- Mind Harvest: needs a UI to display the opponent's hand cards.

---

## Swift Spells — Timing Windows

Swifts are reactive spells played at specific moments. The engine must recognize when a timing window opens and prompt the player.

### Counter-Spells (highest priority — can negate entire spells)

| Spell | Cost | Timing | Effect |
|-------|:----:|--------|--------|
| Neutralizing Ward | 3 | As a channel is played | Cancel the channel before it resolves |
| Runefold Ward | 4 | As a spell is played | Cancel the spell before it resolves |
| Reversion | 3 | As a spell is played | Cancel it. Return to owner's hand at end of activation (not discarded). |

**Implementation**: After a spell is declared but before resolution, check if opponent has counter-spells in hand with enough echo. If so, prompt: "Counter [spell] with [Neutralizing/Runefold Ward]? Cost: [X] echo. [Yes/No]". If countered, spell goes to discard (or hand for Reversion) without resolving.

### Attack-Reaction Swifts

| Spell | Cost | Timing | Effect |
|-------|:----:|--------|--------|
| Brewing Fate | 2 | After attack roll | +3 or -3 ACC to the attack |
| Fortune's Favor | 2 | After attack roll | Roll extra die, use either result |
| Shifting Winds | 2 | As ranged attack target declared | Redirect to different unit within 6" of original target |
| Disembody | 2 | As a hit is scored | Hit becomes graze. At end of activation, ally may move (no retaliation). |
| Retribution | 3 | As unit suffers attack damage | Reflect equal damage back to attacker |
| Arcane Mirroring | 3 | After enemy resolves 1AP action | Ally performs same action |

**Timing windows needed in the attack flow**:
1. Attack declared → **Shifting Winds window** (can redirect target)
2. Attack roll → **Brewing Fate / Fortune's Favor window** (modify roll)
3. Hit/graze determined → **Disembody window** (downgrade hit to graze)
4. Damage calculated → **Retribution window** (reflect damage)
5. Action resolved → **Arcane Mirroring window** (mirror the action)

### Damage-Response Swifts

| Spell | Cost | Timing | Effect |
|-------|:----:|--------|--------|
| Ward of Valcaris | 3 | As damage would be dealt | Prevent up to 5 |
| Shield of Andravos | 4 | As damage would be dealt | Prevent up to 10 |
| Resonant Guard | 3 | As damage would be dealt | Prevent X (X = # spells in discard). Gain X echo. |
| Price of Devotion | 2 | As ally would take lethal damage | Defeat a different ally within 6". Prevent the damage. Original recovers 5 health. |
| Rush of Salvation | 3 | As attack declared against ally | Another ally moves (2x SPD) to finish nearby defender. Absorbs the damage. |
| Diehard | 3 | Any time during activation | Ally's health can't go below 1 this activation |

**Implementation**: These hook into `on_damage_about_to_be_dealt`. The engine checks if the player has relevant swifts and sufficient echo, then prompts.

### Activation-Disruption Swifts

| Spell | Cost | Timing | Effect |
|-------|:----:|--------|--------|
| Curse of Lethargy | 3 | During enemy activation | Enemy loses 1 AP |
| Dreadheart's Presence | 4 | During enemy activation | Enemy cannot attack this activation |
| Endless Rage | 5 | Any time during action phase | Refresh an ally (can activate again) |
| Seize the Initiative | 3 | As opponent declares first activator | Take initiative, choose first activator instead |

### Economy/Hand Swifts

| Spell | Cost | Timing | Effect |
|-------|:----:|--------|--------|
| Drown in Oblivion | 2 | Any time | Opponent discards random card. If spell, they lose 2 echo. |
| Enforce Balance | 3 | Any time | Opponent discards to match your hand size. |
| Death Undone | 2 | During activation where ally was defeated | Return that ally from discard to hand. |
| Echo of Sarstan | 3 | As ally would suffer attack damage | Search deck for basic/elite spell → add to hand → play it free → shuffle. **Extremely complex**: triggers mid-damage, searches deck, resolves a spell, then resumes damage. |

**Implementation challenge for Echo of Sarstan**: This interrupts the damage flow to search the deck, play a spell (which may itself have targets and effects), and then resume. Needs a proper resolution stack.

---

## Legacy Global Effects

Legacies are revealed at game start and provide persistent player-wide effects. They register handlers that apply to ALL the player's units/actions, not just a specific unit.

### Passive Global Modifiers

| Legacy Skill | Effect | Implementation |
|-------------|--------|----------------|
| Undying Will 1 | All Fallen allies gain Persist 1 | On any Fallen unit deployment, add Persist 1 to its skills |
| Fevered Surge 1 | Non-Seeker allies gain Spell Strike 1 (or +1 level) | On any non-Seeker deployment, add/upgrade Spell Strike |
| Brutal Charge 1 | Allies get +2 POW and Knockback 5 while charging | Modifier on `on_attack_declared` if attack is part of charge |

### Triggered Global Effects

| Legacy Skill | Trigger | Effect | Complexity |
|-------------|---------|--------|:----------:|
| Dreadful Command 1 | Damage-dealing spell resolves | Non-Seeker Fallen ally may attack/move (once per ally per activation) | **High** — fires after each damage spell, needs ally selection |
| Relentless Surge 1 | Activate any ally | May discard a card for that ally to move up to 3" | Medium — prompt on every activation |
| Call the Fallen 1 | Defeat an enemy | Search deck for basic/elite Fallen unit → hand → shuffle | Medium — deck search on defeat |
| Soul Tethering 1 | Once per activation | Discard a basic Fallen unit to copy one of its abilities onto a basic Fallen ally | **High** — ability copying |
| Chaotic Impulse 1 | Unit enters discard (yours or opponent's) | Reveal top card. If spell, may play it. Otherwise discard. | **High** — triggers on every discard event |
| Cursed Resolve 1 | You discard a card | Gain 2 echo | Low — simple trigger |

### Resource/Deck Manipulation Legacies

| Legacy Skill | Trigger | Effect |
|-------------|---------|--------|
| Runefold Acquisition 1 | Whenever you could play a spell | May play basic/elite spells from discard for +1 echo. Banish after. |
| Molech's Augury 1 | After resolving spell from discard | Reveal top card. If spell, draw. Else top or discard. |
| Hammerhaft's Heritage 1 | Play an item / item destroyed | Draw a card / gain echo = item cost |
| Caldera's Fist 1 | During attack (self or being attacked) | May destroy item for +2 or -2 damage |
| Andravon's Protection 1 | Damage about to be dealt to ally | Discard a card to prevent up to 3 damage |
| Divine Retribution 1 | Fully prevent enemy attack damage | Ally attacks that enemy |

### Information/Card Flow Legacies

| Legacy Skill | Trigger | Effect |
|-------------|---------|--------|
| Death's Whisper 1 | Unit within 6" defeated | Look at top card, may place on bottom |
| Warding Insight 1 | Spell prevents/cancels/redirects | Look at top card, place top or bottom |
| Ark's Vision 1 | Look at cards from top of deck | Reveal one. If spell, draw. Else top of deck + gain 2 echo. |
| Essence Burst 1 | Allies recover health from your spell | Deal damage = spell cost to one enemy engaged with healed ally |

**Implementation challenges for legacies**:
- They interact with EVERYTHING — Chaotic Impulse fires on every discard, Relentless Surge prompts on every activation, etc. Must be efficient.
- Interaction between legacies can create chains: Chaotic Impulse triggers on discard → plays a spell → Molech's Augury triggers → reveals card → Ark's Vision triggers → etc. Needs a resolution stack with loop detection.
- Solo training implication: both players have legacies. The engine must track both sets of global effects simultaneously.

---

## Complex Relic Abilities

| Relic | Effect | Complexity |
|-------|--------|:----------:|
| Tempest Scepter | On ranged attack, free ranged attack against each unit in LoS path | **High** — needs LoS path tracing, multi-target attack resolution |
| Everkeep Reliquary | During action phase, may claim relic from display (then return this relic to deck) | Medium — opens relic claiming outside end phase |
| Martyr's Vexillum | May absorb damage for allies within 3". Regeneration while allies within 3". | Medium — Protection variant with larger range + conditional Regen |
| Everlasting Heart | On defeat (non-Seeker), return to hand instead of discard | Medium — modifies defeat flow |

---

## Channel Spells — Deck Manipulation

| Spell | Cost | Effect | Steps |
|-------|:----:|--------|-------|
| Barter | 1 | Search deck for item. May swap with equipped item of same rank+. Play found item free to any ally. Shuffle. | 1) Browse deck (items) 2) Select item 3) Optionally select equipped item to return 4) Select ally to equip 5) Shuffle |
| Call to Arms | 2 | Reveal from top of deck until item found. Play free or add to hand. Shuffle rest back. | 1) Reveal one at a time 2) When item found, choose play or hand 3) If play, select equip target 4) Shuffle non-items |
| Rippling Potential | 5 | Search deck for 2 different basic/elite channels. Add both to hand. Play one free. Shuffle. | 1) Browse deck 2) Pick channel 1 3) Pick channel 2 4) Both to hand 5) Choose which to play free 6) Resolve chosen spell 7) Shuffle |
| Gift of Flesh | 1 | Defeat own ally. Opponents gain half mastery (rounded down). Gain echo = that amount. | Select ally → defeat → calculate half mastery → award echo |
| Decree of Valcaris | 6 | See deployment spells above | Multi-step |

---

## Total Count

| Category | Mechanics | Avg Implementation Effort |
|----------|:---------:|:-------------------------:|
| Complex deployment spells | 8 | High (30-60 lines + multi-step UI) |
| Multi-step resolution spells | 10 | High (30-80 lines) |
| Swift counter-spells | 3 | Medium (timing hooks + prompt) |
| Swift attack-reaction | 6 | Medium-High (per-step timing) |
| Swift damage-response | 6 | Medium (damage interception) |
| Swift activation-disruption | 4 | Medium |
| Swift economy/hand | 4 | Medium-High |
| Legacy passives | 3 | Low-Medium |
| Legacy triggered effects | 6 | Medium-High |
| Legacy resource/deck | 6 | Medium-High |
| Legacy info/card flow | 4 | Medium |
| Complex relics | 4 | Medium-High |
| Deck manipulation channels | 5 | High |
| **Total** | **~69 mechanics** | **Medium-High** |

---

## Key Architecture Requirements for Tier D

1. **Resolution stack**: Multiple effects can trigger during a single action. Need a LIFO stack to track "what we're resolving" and "what we return to after."

2. **Swift timing windows**: The attack/damage flow needs defined interrupt points where the engine checks for playable swifts. Not every point needs a prompt — only when the player actually has a relevant swift in hand with enough echo.

3. **Card browsing UI**: Several mechanics require browsing a deck or discard pile. Need a generic "show cards matching [filter], let player pick [N]" component.

4. **Forced deployment flow**: Some spells deploy units mid-game. Need a sub-flow that handles: card selection → position selection → validation → placement → attachment transfer.

5. **Legacy handler registration**: Legacies register at game start and persist all game. Their handlers must be efficient since they fire on very common events (every activation, every discard, every spell).

6. **Solo mode opponent choices**: For spells like Dilemma of Fate and the initiative-related swifts, need a policy for "how does the absent opponent decide?" Options: (a) player decides for both sides, (b) simple heuristic (choose worst for active player), (c) random.
