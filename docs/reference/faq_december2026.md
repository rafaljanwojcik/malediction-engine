# Malediction — Official FAQ, December 2026 (transcription)

> Source: https://malediction.gg/wp-content/uploads/2026/12/FAQ_December2026.pdf
> FAQ cut-off stated in the document: "Questions responded until: 04/12/2026 15:00:00 (forms); 04/12/2026 15:00:00 (discord)".
> Transcribed: 2026-12-23, from the 52-page PDF. Text read from the PDF content streams (decompressed with zlib,
> text runs decoded through each font's ToUnicode map) and checked word for word against `pdftotext`; colours read
> from the fill-colour operator in force for each text run; errata card images extracted from the PDF and read visually.
> The December-against-July comparison is in [rules_december2026_diff.md](rules_december2026_diff.md).

## Transcription conventions

- Text is verbatim from the PDF text layer, line breaks as printed. Typographic apostrophes/quotes are normalised to
  `'` and `"`, the ellipsis character to `...`, and runs of spaces to one space.
- The PDF prints stats as **icons** (a separate icon font). They are written here as `[ACC]`, `[POW]`, `[RNG]`, `[SPD]`,
  `[DEF]`, `[HP]` (the FAQ's own legend: the rulebook Quick Reference names them Accuracy, Power, Range, Speed,
  Defense, Max Health). `pdftotext` shows these icons as the digits 1, 2, 3, 4, 5, 6. Numerals printed in the body
  font (e.g. "Curse 3", "Pray 3", "25 [HP]") are literal numbers, not icons; this was checked against the font of
  each text run.
- The FAQ says: *"Newer entries of the FAQ are colored in magenta, highlighting only the latest changes and answers."*
  Magenta is the fill colour CMYK (0, 1, 0, 0). Body text is CMYK (0, 0, 0, 1) and answers are CMYK (1, 0, 0, 0.34).
  An entry whose heading and every question and answer are magenta is marked **[magenta]** on its heading; a
  question block (a question with its follow-ups) that is wholly magenta has a `[magenta]` line before it; a single
  magenta question or follow-up inside a black block has a `[magenta]` line before that question; where only some
  words are magenta, they are named in brackets after the entry.
- Page numbers are the PDF page numbers (they match the numbers printed on the pages). `(pN)` marks the first line
  read from page N.
- `[Note: ...]` lines are the transcriber's, not the FAQ's. They record layout oddities (a missing "Q:", a question
  printed on the same line as the previous answer, a block printed twice) and describe the two diagrams.
- Nothing was illegible. The errata pages 4–10 carry card images; the card text below is transcribed from those
  images (flavour text omitted; it carries no rules).

---

## INDEX (p2)

- HOW TO USE THIS DOCUMENT .... 3
- ERRATA: RULEBOOK .... 4; SPECIFIC CARDS .... 4; ATTACHMENT CARDS .... 9
- FAQ: RULEBOOK .... 11; CARDS .... 18; ABILITIES .... 34; SPECIFIC INTERACTIONS .... 43

(Page 1 is the cover, an image with no text layer.)

## HOW TO USE THIS DOCUMENT (p3)

Questions responded until: 04/12/2026 15:00:00 (forms); 04/12/2026 15:00:00 (discord)

ERRATA:
The errata section of this document will inform you of any typos on cards as well as any other
possible inconsistencies. Any card or effect stated in the errata replaces all previous versions of
their corresponding cards/abilities/effects/rules.

FAQ:
The FAQ section of this document will clarify rules interactions as well as any possible rules
interpretation. Specific interactions between multiple cards and/or abilities are addressed in a
separate section.

[magenta]
UPDATES:
Newer entries of the FAQ are colored in magenta, highlighting only the latest changes and
answers.

---

# ERRATA

## RULEBOOK (p4)

### ITEMS
In this version of the rules (July 2026), destroying items does not grant mastery. Since this rule
changed by being removed from the rulebook, the Game Design team found it important to
clarify the rule's removal in the FAQ.

### ACTION ABILITIES [magenta]
Rulebook is missing definition.
Action Abilities: An ability that costs AP.

## SPECIFIC CARDS

### DISEMBODY (p4)
Clarified that the hit becomes a graze for all purposes.

Card image (Disembody — cost 2, Spell • Swift):
> As a hit is scored against an ally, that hit becomes a graze. If it does, at the end of this activation that ally
> may perform a move without provoking retaliation.

### ENTRAP THE MIND (p5)
Clarified that the spell does not create a separate activation.

Card image (Entrap the Mind — cost 6, Spell • Channel):
> Choose a non-Seeker enemy to control. You may have that unit use up to 2AP to perform actions or use its abilities
> as if it were its own activation and it is an ally while using its actions and abilities. Then, return that unit
> to its owner's control.

### ENFORCE BALANCE (p5)
Clarified that it may only be used on an opponent who has more cards in hand than you.

Card image (Enforce Balance — cost 3, Spell • Swift):
> An opponent that has more cards in hand than you must discard one card at a time until they have the same number
> of cards in hand as you.

### HEARTSTAB BLAST (p6)
Clarified that it only deals damage and pushes other units, not itself.

Card image (Heartstab Blast — cost 2, Spell • Channel):
> Choose an ally. Deal 3 damage to all other units nearby that ally. Push damaged units 2" away from it.

### CONSUME CARCASS (p6)
Clarified that you may only heal a unit if a card was banished from the discard.

Card image (Consume Carcass — cost 2, Spell • Channel):
> If a unit card entered a discard pile during this activation, this card gains Quicken. (This spell can be played
> at any time you could play a swift.)
>
> Banish a unit card from any discard pile. If you do, an ally recovers 3 health.

### SOUL-STITCHER (p7)
Clarified that the Soul Tethering ability is optional.

Card image (Soul-Stitcher — Legacy • Countess Morrida Umberland, Starting Echo: 20):
> **Call the Fallen:** Whenever you defeat an enemy, you may search your deck for a basic or elite Fallen unit. If
> you do, reveal it and add it to your hand, then shuffle your deck.
>
> **Soul Tethering:** Once per activation, you may choose a basic Fallen ally you own and discard a basic Fallen unit.
> If you do, the chosen ally gains any one of the discarded unit's abilities until the end of the activation.

### MALWAT CAULDRON (p7) [magenta]
Corrected typo from "of" to "or".

Card image (Malwat Cauldron — Legacy • Mad Jonru, Starving Maw, Starting Echo: 20):
> **Feverish Study:** During the refresh phase, draw an extra card. If you have 2 or less units in your discard
> pile, discard a card.
>
> **Salvage the Flesh:** During the action phase, whenever you banish one or more cards, an ally you own
> recovers 2 health.

### PRICE OF DEVOTION (p8) [magenta]
Clarified that the chosen ally must be defeated to resolve the rest of the spell.

Card image (Price of Devotion — cost 2, Spell • Swift):
> As an ally would suffer lethal damage, choose another ally within 6" to be defeated. If the chosen ally is
> defeated, prevent the damage that would be dealt to the original target and it recovers 5 health.

(The magenta marking covers the heading and the one-line clarification; the card images are not coloured.)

## ATTACHMENT CARDS (p9)

### ALL STAT ENHANCING ATTACHMENTS
Clarified that increases in stats are equivalent to keywords

Card images shown on pp9–10 (stat lines written as named abilities), in page order (top row left to right, then
bottom row):
- p9: **Tempest Scepter** (Attachment • Relic): This unit gains: **Range +6:** This unit gets +6[RNG]. **Pinpoint:**
  This unit can trace line of sight through other units. Whenever this unit performs a ranged attack, it resolves a
  free ranged attack against each unit through which line of sight was traced.
- p9: **Veilpiercer** (Attachment • Relic): This unit gains: **Range +3:** This unit gets +3[RNG]. **Ranged Expert 2:**
  This unit gets +2[POW] on ranged attacks. While tracing line of sight during a ranged attack, ignore the Obscuring
  terrain ability.
- p9: **Great Shield** (cost 1, Attachment • Item): This unit gains: **Defense +1:** This unit gets +1[DEF].
  **Shield Wall 1:** While other allies are nearby, they get +1[DEF]. If this unit already had Shield Wall, increase
  it by 1 instead.
- p9: **Everlasting Heart** (Attachment • Relic): This unit gains: **Max Health +5:** This unit gets +5[HP].
  **Regeneration 3:** Whenever you activate this unit, it recovers 3 health. When this unit is defeated, if it's not
  a Seeker, return it to its owner's hand.
- p9: **Everkeep Reliquary** (Attachment • Relic): This unit gains: **Accuracy +2:** This unit gets +2[ACC].
  **Defense +2:** This unit gets +2[DEF]. At any time during the action phase, this unit may claim and equip a relic
  from the relic display. If it does, return the Everkeep Reliquary to the bottom of the relic deck.
- p10: **Trapjaw Chain** (Attachment • Relic): This unit gains: **Range +6:** This unit gets +6[RNG]. **Pull 6:**
  Whenever this unit scores a ranged hit, it may pull the defender up to 6". Whenever an enemy becomes engaged with
  this unit by being pulled by it, that enemy suffers 3 damage.
- p10: **Scout's Boots** (cost 2, Attachment • Item): This unit gains: **Speed +2:** This unit gets +2[SPD].
  **Hit and Run:** Whenever this unit defeats an enemy, it may perform a free move.
- p10: **Scoundrel's Blade** (cost 2, Attachment • Item): This unit gains: **Accuracy +2:** This unit gets +2[ACC].
  **Swarm 1:** This unit gets +1[POW] on attacks against enemies engaged with another ally.
- p10: **Amulet of Vigor** (cost 1, Attachment • Item): This unit gains: **Max Health +3:** This unit gets +3[HP].
- p10: **Feral Gauntlets** (cost 2, Attachment • Item): This unit gains: **Accuracy +2:** This unit gets +2[ACC].
  **Rend 3:** Whenever this unit scores a second melee hit against the same enemy during an activation, it deals 3
  extra damage.

(The card images print the stats as icons; they are written with the same `[ACC]`-style codes.)

---

# FAQ

## RULEBOOK (pp11–17)

### ACCURACY (p11)
Q: Can a unit's [ACC] lower a die roll result? (such as through the Aura of Fear ability)
A: Yes.

### ACTIONS
Q: If a unit gains an extra action (of any kind) during its activation, does that extra action spend
AP?
(such as the Liatrum Stride and Adrenaline Rush spells)
A: No.

[magenta]
Q: Do extra actions granted by spells or abilities cost AP?
A: No.

### ACTIVATION [magenta]
Q: Does exhausting a unit through an ability or effect count as activating that unit?
A: No.

Q: Does performing an extra action outside a unit's activation count as activating that unit?
A: No.

Q: Can an exhausted unit perform an extra action granted by a spell or ability?
A: Yes.

### ALLEGIANCE (GAME MODE)
Q: Apart from each team alternating activations, do players on the same team also have to alternate
activating?
A: Yes.

Q: When a team is choosing their side of the battlefield, do both teammates need to
choose their respective deployment zones before the other team does so?
A: Yes.

[magenta]
Q: Can I deploy a reinforcement nearby an ally owned by my teammate?
A: No.

[magenta]
Q: At the beginning of each action phase, can the team activating first choose which teammate
activates first, regardless of the activation order of previous rounds?
A: Yes.

### ATTACHMENTS (p12)
Q: Can the same attachment be swapped more than once during a single deploy phase?
A: No.

### ATTACK
Q: Are [POW] applied to the damage dealt by a regular graze?
A: Yes.

Q: Are [POW] modifiers applied twice when determining the damage dealt by a critical hit (meaning I
add the power both to the hit and graze before adding them)?
A: No.

Q: Does a unit need LoS to perform a melee attack on an enemy that is nearby?
A: No, just LoE.

Q: When a critical graze is scored, does the unit suffer bonus damage from [POW] modifiers?
A: No.
Follow-up Question: When a critical graze is scored, does the unit suffer extra damage from
effects that say so? (Such as the Smite ability or Rites of Might spell)
A: Yes.

Q: Can ranged units perform melee attacks?
A: Yes.

Q: If a unit with range "0" gains bonus [RNG], can they perform ranged attacks?
A: Yes.

Q: Can units make ranged attacks while engaged?
A: Yes, provoking retaliation.

Q: Can units make ranged attacks against enemies engaged with another unit?
A: Yes.

Q: After declaring a valid ranged attack target, must the attacker maintain [RNG] and LoS to that
target until the attack is resolved?
A: No.

[magenta]
Q: Is extra damage added directly to an attack considered part of that attack's damage?
A: Yes.

[magenta]
Q: If an attacker is defeated before dealing damage, is damage from that attack still dealt?
A: No.

### CARDS (p13)
Q: Is there a maximum hand size?
A: No.

Q: When an ability or effect tells me to look at or reveal cards from my deck (such as in the Rewrite
Destiny spell), are those cards still part of my deck, since they were not drawn or discarded?
A: Yes.

Q: During the refresh phase, do I lose the game if I am required to draw two cards but have only
one card remaining in my deck?
A: Yes.

### CHANNEL SPELLS
Q: Can I play a channel spell before selecting what unit is going to activate?
A: No.

Q: Can I play a channel spell before effects that say "whenever you activate this unit"? (such as the
Regeneration ability)
A: No.

Q: During a charge, can I play a channel spell between the move and the attack of said charge?
A: No.

### CHARGE
Q: Must the bases of the charging unit and its target be touching for the charge to be valid?
A: No.

Q: Is a unit required to maintain LoS to its target for the entirety of the charge movement or only
until the target of the charge is declared?
A: Only until the target of the charge is declared.

### CLAIMING RELICS [magenta]
Q: Can a unit claim a relic from a husk within 1" of it if it cannot trace LoE to that husk?
A: No.

### DEPLOY
Q: Can a unit be deployed engaged with an enemy?
A: Yes.
Follow-up Question: Can that unit be deployed with attachments?
A: Yes.
Follow-up Question: Can that unit swap attachments with other units?
A: No.

[magenta]
Q: Do units deployed through abilities or spells enter the battlefield refreshed? (p14)
A: Yes, unless otherwise specified.

[magenta]
Q: Can I play and equip an item to a unit being deployed during the action phase?
A: No, unless an effect allows you to do so.

[magenta]
Q: Can I swap attachments between units during the action phase?
A: No, unless an effect allows you to do so.

### DISCARD
Q: When a unit leaves the battlefield and its card is placed on the discard pile, does that count as
discarding a card?
A: No.

### DOMINION (GAME MODE) [magenta]
Q: In Dominion, if I defeat an ally I own through a spell or ability I control, do all my opponents
gain mastery based on that unit's rank?
A: Yes.

### ENGAGEMENT
Q: If a unit is nearby two different enemies, is it engaged with both?
A: Yes.

### EXTRA CHANNELS [magenta]
Q: Does playing a channel spell through an effect that grants an extra channel spell count toward
my normal channel spell allowance?
A: No.

Q: Does playing a channel spell from a zone other than my hand inherently allow me to disregard
the normal channel spell restrictions?
A: No.

Q: Does an effect that allows me to play an extra spell inherently allow me to disregard timing
restrictions written in that spell's effect?
A: No.

### FORCED MOVEMENT [magenta]
Q: Does pushing or pulling a unit provoke retaliation from enemies engaged with that unit?
A: No.

Q: Can a unit with Flying pass over obstacles while being pushed or pulled?
A: No.

### HEALTH (p15)
Q: When a unit increases its [HP] by equipping an attachment, does it also recover any health?
A: No.

### HUSK
Q: Are husks obstacles?
A: Yes.

### INITIATIVE
Q: If I have initiative, can I choose to deploy second and activate first?
A: Yes.

### ITEMS
Q: If an item equipped to one of my units is destroyed without that unit being defeated, does my
opponent gain mastery?
A: No.

### LINE OF EFFECT (LoE)
Q: Do abilities require LoE between the source and a target?
A: Yes.

Q: Do all spells require LoE from the active unit to a target?
A: No.
Follow-up Question: Do spells with a source require LoE between the source and a target?
A: Yes.

### LINE OF SIGHT (LoS)
Q: Do abilities require LoS between the source and a target?
A: No, unless specified by the ability.

Q: Do all spells require LoS from the active unit to a target?
A: No.
Follow-up Question: Do spells with a source require LoS between the source and a target?
A: No, unless specified by the spell.

### MASTERY
Q: Does banishing units without defeating them or banishing attachments without destroying
them give mastery to the opponent?
A: No.

Q: If a unit/attachment returns from the battlefield to a player's hand, does it give mastery to the
opponent?
A: No.

Q: If I defeat a unit I own (such as with the Corpse Explosion spell), does my opponent gain (p16)
mastery?
A: Yes.

### MOVE
Q: If, during a move, a unit passes nearby an enemy, is the move interrupted?
A: No.
Follow-up question: During the brief moment of that move where a unit passes nearby an enemy,
are they engaged?
A: No.

Q: Can a unit move through allies?
A: No.

### NEMESIS (GAME MODE)
Q: When a team is choosing their side of the battlefield, do both teammates need to
choose their respective deployment zones before the other team does so?
A: Yes.

### REINFORCEMENT DEPLOYMENT
Q: Can I reinforce nearby any ally or only allies I own?
A: Only allies you own.

Q: Can I reinforce deploy multiple units nearby the same ally I own?
A: Yes.

### RELICS
Q: Can a unit choose not to claim a relic if all conditions for claiming it during the end phase are
met?
A: No.

Q: If a relic has an effect without an ability name, is that effect part of an ability (or even an ability
in and of itself)?
A: No.

Q: Can a unit intentionally drop a relic on the battlefield?
A: No.

### RETALIATION
Q: Can a unit forgo its retaliation when provoked?
A: Yes.

Q: Does retaliation provoked by a move resolve before the unit changes its position? (p17)
A: Yes.

Q: If a unit is engaged with multiple enemies and provokes retaliation, can all enemies retaliate?
A: Yes.

Q: Does passing nearby an enemy during a move, but without being nearby that enemy when
declaring the action, provoke retaliation?
A: No.

### SIDE DECK
Q: Can I include Seeker cards in my side deck?
A: No.

### UNITS
Q: Is there a maximum number of units allowed on the battlefield?
A: No.

Q: Can I exhaust an already exhausted unit?
A: No

## CARDS (pp18–33)

### AMBLIS TRANSPOSITION [magenta] (p18)
Q: If a unit cannot fit in the position it would occupy after resolving Amblis Transposition, must
its owner place it in the nearest possible position where its base can fit?
A: Yes.

### ANDRAVON
Q: Is the attack granted by Divine Retribution a retaliation?
A: No.
Follow-up Question: Does that mean a unit with the Counterattack and/or Riposte abilities can
perform two attacks against their attacker if both conditions are met?
A: Yes.
Follow-up Question: Does that mean that the attack granted by Divine Retribution against a unit
with the Counterattack and/or Riposte abilities would trigger that unit's respective ability?
A: Yes.

Q: Does Divine Retribution allow ranged attacks?
A: Yes.

Q: Does Divine Retribution allow a unit to use an ability that costs AP to perform an attack (such
as Smite)?
A: No.

Q: Does Divine Retribution trigger if damage is redirected or absorbed? (such as by using
Protection)
A: No. Divine retribution only triggers if damage was fully prevented.

Q: Does Divine Retribution trigger if the damage is fully reduced (such as by Resistance)?
A: No. Divine Retribution only triggers if damage was fully prevented.

Q: If a unit with the Resistance ability would suffer more than 3 damage. Would using Andravon's
Protection trigger Divine Retribution?
A: No. Divine Retribution only triggers if damage was fully prevented.

Q: Can I discard multiple cards on a single instance using Andravon's Protection, therefore
preventing more than 3 damage?
A: No.

[magenta]
Q: If an ally you own with the Frailty 2 ability would suffer 3 damage (before applying Frailty), (p19)
would using Andravon's Protection trigger Divine Retribution?
A: Yes.
Follow-up Question: If the damage is fully prevented, does the unit still suffer the extra damage
from Frailty?
A: No.

[magenta]
Q: If I prevent the damage dealt by an ability (such as Overrun), can my unit attack the unit who
used the ability?
A: No.

### ANSWER THE CALL
Q: Do I still have to spend echo to play the unit?
A: Yes.

Q: When a unit is deployed through this spell, can I also play and equip an attachment?
A: No.
Follow-up Question: Can that unit swap attachments with nearby allies?
A: No.

### ARCANE MIRRORING [magenta]
Q: Can a unit use an action ability through Arcane Mirroring even if that unit does not possess
that ability?
A: Yes.

### ARK OF LAMENTATION
Q: Does Ark's Vision resolve before the effect that triggered it has finished resolving??
A: Yes.
Follow-up question: Does that mean I can then place it at the bottom of the deck afterward?
A: Yes.

Q: If a spell I play prevents/cancels/redirects damage from an attack, do I look at the top card of
my deck because of the Warding Insight ability?
A: Yes.

Q: Can I reveal a card from the top of my deck that had already been previously revealed?
A: Yes.

### ASTARIAN PATHWAYS
Q: When determining a unit's charge distance, is the [SPD] bonus from Boosting applied before
doubling its [SPD]?
A: Yes.

Q: Does the bonus from the Speed+ ability provided by some attachments (such as in Scout's (p20)
Boots) stack with the bonus [SPD] from the terrain's Boosting ability?
A: Yes.

Q: If a unit performs a move outside of terrain and, as part of its move, enters the Astarian
Pathways, does it gain the bonus to its [SPD]?
A: No.

### BACK FOR MORE
Q: Do I still have to spend echo to play the unit?
A: Yes.

Q: Does equipping a relic with this spell grant mastery?
A: Yes.

Q: When a unit is deployed through this spell, can I also play and equip an attachment?
A: No.
Follow-up Question: Can that unit swap attachments with nearby allies?
A: No.

### BARTER
Q: Can this spell equip an item to a unit that is engaged?
A: Yes.

Q: If I do not return an item to my hand (either by not having items on the battlefield or by
choosing not to), do I reshuffle the revealed item into my deck?
A: Yes.

### BOOTS OF CELERITY
Q: Does a unit equipped with Boots of Celerity provoke retaliation from actions other than
moves?
A: No.

### BRUTAL OUTBURST
Q: Can I play this card after seeing my attack roll result?
A: Yes.

Q: Can I target an enemy with this spell?
A: Yes.

Q: If this spell defeats an enemy during its activation, does that activation immediately end? (p21)
A: No.
Follow-up Question: Does that mean my opponent can still play a channel spell?
A: Yes.

Q: Can you play this spell before resolving effects that trigger when you activate a unit (such as
the Regeneration ability)?
A: Yes.

### CALL TO ARMS
Q: Can this spell equip an item to a unit that is engaged?
A: No.

### CATACLISMIC BLAST
Q: Does the player who played Cataclysmic Blast determine the order in which its damage is dealt
to affected units?
A: Yes.

### CHOICE OF BRUTALITY [magenta]
Q: If I banish an X cost card through Choice of Brutality, is the damage determined by the
banished card's cost equal to 0?
A: Yes.

### CORPSE EXPLOSION
Q: If this card is canceled, do I still defeat my allied unit?
A: No.

Q: If my unit is defeated as a result of this spell, does my opponent gain mastery?
A: Yes.

### CURSE OF LETHARGY [magenta]
Q: Can I play this spell after the activation of the chosen enemy has begun and all effects triggered
by its activation have resolved?
A: No.

### DEATHSHROUD MIRE
Q: Can a unit inside of a Deathshroud Mire terrain piece trace LoS to another unit through
another Deathshroud Mire terrain piece?
A: No.

Q: Can a unit outside of this terrain trace LoS to another unit that is only halfway inside? (p22)
A: It cannot trace Los to any part of the unit through the mire.
[Diagram (p22, between this entry and the next): a unit with an orange base outside the terrain; a white dashed arrow to a unit with a green base at the left edge of the terrain, and a red dotted arrow across the terrain to a unit with a green base on the far side. Pictorial; no text.]

Q: Can a unit outside of this terrain charge an enemy on this terrain?
A: Only if it can trace LoS. (See example above.)

Q: Can units with the Ambush ability be deployed engaged with an enemy inside this terrain?
A: Yes.

Q: Can a unit with the Ambush ability be deployed partially inside this terrain?
A: No.

Q: Does the Obscuring ability block LoS for abilities and spells?
A: Yes.

Q: Does the Obscuring ability block LoE for abilities and spells?
A: No.

### DECREE OF VALCARIS
Q: Can I play the same unit card that was returned to my hand through Decree of Valcaris?
A: No.
Follow-up Question: Can I play another copy of the unit card returned to my hand through
Decree of Valcaris?
A: Yes.

[magenta]
Is a unit deployed through Decree of Valcaris refreshed even if the unit returned to my hand
through that spell was exhausted?
A: Yes.
[Note: this question is printed without the "Q:" prefix.]

### DEMANIFEST (p23)
Q: If a unit is returned to a player's hand by this spell, is it defeated?
A: No.

Q: If a unit equipped with a relic is returned to a player's hand, is its owner required to place a
husk in the unit's place and lose the 10 mastery from that relic?
A: Yes.

### DIMENSIONAL BREACH
Q: Do I still have to spend echo to play the unit?
A: Yes.

Q: Can I play a Seeker with this spell?
A: Yes.

Q: If I play this spell, can my teammate play a unit instead?
A: No.

Q: When a unit is deployed through this spell, can I also play and equip an attachment?
A: No.
Follow-up Question: Can that unit swap attachments with nearby allies?
A: No.

### DREADHEART'S PRESENCE [magenta]
Q: Can I play this spell after the activation of the chosen enemy has begun and all effects triggered
by its activation have resolved?
A: No.

### DUPLICATE
Q: When a unit is deployed through this spell, can it be deployed even if the target of this spell is
engaged?
A: Yes.

Q: When a unit is deployed through this spell, can I also play and equip an attachment?
A: No.
Follow-up Question: Can that unit swap attachments with nearby allies?
A: No.

### ECHO OF SARSTAN
Q: If a unit would suffer damage from an ability or effect that triggers from an attack (such as
Recoil), may I play Echo of Sarstan in response to that damage?
A: No.

[magenta]
Q: If I play a spell through Echo of Sarstan and the resulting spell defeats the attacker before it (p24)
deals damage, is the damage from that attack still dealt?
A: No.

[magenta]
Q: If I play a spell through Echo of Sarstan and the resulting spell moves the enemy out of range
before it deals damage, is the damage from that attack still dealt?
A: Yes.

### EFFIGY OF CHAOS
Q: If I have already played a channel spell this activation, can I still play other channel spells
through Chaotic Impulse?
A: Yes.

Q: If I play my first channel spell through Chaotic Impulse, can I then play a channel spell from
my hand?
A: Yes.

Q: Can I play channel spells through Chaotic Impulse even during my opponents' activation?
A: Yes.

Q: If a spell is revealed through Chaotic Impulse, do I still need to spend echo to play it?
A: Yes.

Q: If a unit is defeated within 6" of a unit with Death's Whisper (such as In'Gor), do I resolve this
ability before or after resolving Chaotic Impulse?
A: Before.

### ENFORCE BALANCE
Q: Does the opponent affected by Enforce Balance choose which cards they discard?
A: Yes.

### ENTRAP THE MIND
Q: Does an enemy controlled through Entrap the Mind become an ally you own?
A: No, just an ally.

Q: Does this spell exhaust the unit?
A: No.

[magenta]
Q: When resolving the effect of this spell, can the unit being controlled perform only a single
action of up to 2AP or as many as it can while I control it?
A: As many as it can.

[magenta]
Q: While I control an enemy, does that unit cease to be an ally of its owner? (p25)
A: Yes.

[magenta]
Q: Can I play an additional Channel from my hand while resolving Entrap the Mind?
A: No.

### EVERKEEP RELIQUARY
Q: Can I use this relic's ability to claim another relic while resolving an attack?
A: Yes.

### EVERLASTING HEART
Q: When a unit with this relic is defeated, does my opponent gain mastery?
A: Yes.

### FANG OF THE DAMNED
Q: If a unit is defeated by suffering damage from this relic, can it still perform the free attack?
A: No.

### FOR HATE'S SAKE [magenta]
Q: If an enemy declares a charge and For Hate's Sake makes that charge impossible to perform,
does the enemy's charge end without being performed?
A: Yes.

Q: Can I play and resolve For Hate's Sake before resolving the enemy Channel spell that triggered
it?
A: Yes.

### FORCED MARCH
Q: Can I target an enemy with this spell?
A: Yes.

### FORTUNE'S FAVOR
Q: Can I use this spell after resolving the damage from an attack?
A: No.

### GIFT OF FLESH
Q: If this card is canceled, do I still defeat my allied unit?
A: No.

### GUISE OF THE VIDERE [magenta]
Q: Do effects or abilities that deal extra damage apply to determine Stone's Dominance's effect
(such as Wild Strike)?
A: Yes.

Q: Do effects or abilities that deal flat damage to a target apply to determine Stone's Dominance's (p26)
effect (such as Bombardment)?
A: No.

Q: Does entering a terrain with Hazardous, thus dealing damage to the target, apply to determine
Stone's Dominance's effect (such as pushing the target into a Noxious Fleshgardens)?
A: No.

Q: Do effects or abilities that prevent damage apply to determine Stone's Dominance's effect (such
as Ward of Valcaris)?
A: Yes.

### HEARTLOCK [magenta]
Q: Does the extra action granted by Dreadful Command trigger even if the damage-dealing spell
is cancelled?
A: No.

Q: Does the extra action granted by Dreadful Command trigger even if the damage from the spell
is prevented?
A: Yes.

### HORRIFIC ARCHERY [magenta]
Q: If a spell allows me to choose a unit without specifying whether it must be an ally or an enemy,
can I choose an enemy?
A: Yes.

### IHRENIV
Q: When a Spirit I own is defeated, can it perform an ability that costs AP through its Last Wail
action?
A: Yes.

[magenta]
Q: Can a unit perform a move or charge that provokes retaliation while resolving Last Wail?
A: Yes.
Follow-up Question: Does damage suffered from retaliation while a unit is resolving Last Wail
cause that unit to be defeated a second time?
A: No.

[magenta]
Q: Is the damage dealt by Essence Burst determined by the spell's unmodified cost rather than the
amount of echo spent to play it after applying cost modifiers?
A: Yes.
Follow-up Question: Does that mean an X cost spell would have my Essence Burst deal 0 damage?
A: Yes.

### KAR-MAMOK [magenta] (p27)
Q: In a team game, does Mystic Reverberation trigger when my teammate resolves a spell on my
Kar-Mamok?
A: No.

### LANDSHIFT [magenta]
Q: Can I play Landshift outside its specified timing window through effects that allow me to play
additional spells, such as Chaotic Impulse, Rippling Potential, or Echo of Sarstan?
A: No.

### LIENA, WHO DREAMS [magenta]
Q: Does Liastrum Transmuter trigger if an opponent defeats an ally they own through a spell or
ability they control, such as Corpse Explosion or Price of Devotion?
A: No.

Q: Can I play a Channel spell through Liastrum Transmuter if I have already played a Channel
spell from my hand during the same activation?
A: Yes.

### NEUTRALIZING WARD [magenta]
Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
A: No.

Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the
effects of that spell?
A: No. (But Malediction tabletop etiquette advises that both players always give some time for
their opponents to respond before moving to the next step of a spell or action.)

### NOXIOUS FLESHGARDENS
Q: If a unit moves into/through two different pieces of this terrain during the same activation,
does it suffer damage twice?
A: Yes.

Q: Is damage from Hazardous dealt after the movement (forced or otherwise) that triggered it is
resolved?
A: Yes.

[magenta]
Q: If a unit on terrain with Hazardous loses Flying without changing its position, does it
immediately suffer damage from Hazardous as a result of losing Flying?
A: No.

### PACT OF DEMISE [magenta]
Q: Do I need both targets to play the spell and resolve its effect?
A: Yes.

### REAPER'S EDGE (p28)
Q: If during the activation of a unit equipped with this relic, its owner defeats an enemy with a
spell, is that enemy banished by the relic's effect?
A: No.

### REBOUNDING THROW
Q: If a unit performing an attack as the result of this spell is defeated before resolving that attack
(such as by suffering retaliation), can I still return the item to my hand?
A: No.

[magenta]
Q: Can a unit with [RNG] 0 equipped with an item make an attack against a target within 6" through
this spell?
A: Yes.
Follow-up Question: Can a unit with [RNG] - do the same?
A: No.

### RESONANT GUARD
Q: Is the echo gained through Resonant Guard equal to the number of spell cards in my discard
pile, regardless of the amount of damage prevented?
A: Yes.

### RETRIBUTION
Q: Can I play Retribution before suffering damage?
A: No.

Q: If an attack deals more damage than the defender's health ([HP] minus total damage suffered),
does Retribution deal damage equal to the full amount of damage suffered?
A: Yes.

Q: Can I play two copies of Retribution on the same attack, therefore dealing twice the damage
suffered back to the attacker?
A: Yes.

### REVERSION [magenta]
Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
A: No.

Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the
effects of that spell?
A: No. (But Malediction tabletop etiquette advises that both players always give some time for
their opponents to respond before moving to the next step of a spell or action.)

### RING OF TIME (p29)
Q: If I have already played a channel spell this activation, can I still play other channel spells
through Spell Recall?
A: Yes.

Q: If I play my first channel spell through Spell Recall, can I then play a channel spell from my
hand?
A: Yes.

### RUNEFOLD GAUNTLET
Q: If a spell played through Runefold Acquisition is cancelled by Neutralizing Ward, does it
remain in its owner's discard pile?
A: Yes.

Q: During Polinore's activation, can I cast a channel from my hand and then a channel from my
discard pile?
A: No.

[magenta]
Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
A: No.

[magenta]
Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the
effects of that spell?
A: No. (But Malediction tabletop etiquette advises that both players always give some time for
their opponents to respond before moving to the next step of a spell or action.)

### RUSH OF SALVATION
Q: If I play this spell, can the unit absorb more damage than its health?
A: Yes.

### SECOND WIND
Q: Can I play this spell on the active unit to refresh it during its own activation?
A: Yes.
[magenta: the words "refresh it during its own activation"]
[Note: the answer "A: Yes." is printed in black, not in the colour used for the other answers.]
Follow-up question: After refreshing the active unit with Second Wind, can I activate that unit
again before giving my opponent their next opportunity to activate a unit?
A: No.

### SHADOW SHROUD
Q: If I equip this attachment to a unit as it deploys, can it already benefit from the Ambush ability
to deploy on Concealing terrain?
A: Yes.

### SHATTER (p30)
Q: Can I target a unit that has no equipped items?
A: Yes.

Q: If my opponent destroys an item equipped to one of my units, does my opponent gain mastery?
A: No.

### SHIFTING WINDS
Q: Can I redirect the attack to any unit (allies or enemies)?
A: Yes.
Follow-up Question: Can I redirect the attack to the attacker?
A: Yes.

Q: Does the new target of the attack have to be within range and LoS from the attacker?
A: No.
Follow-up Question: Does that mean that if I choose a target that would otherwise be invalid
(due to range and LoS restrictions), the attack would still be performed against the new target
(meaning I would still conclude all the steps of the attack)?
A: Yes.

[magenta]
Q: After a ranged attack is redirected through Shifting Winds, can I play another Shifting Winds
in response to the declaration of the attack's new target?
A: Yes.

### SOMBER SURRENDER [magenta]
Q: Is the damage dealt through Somber Surrender determined by the chosen unit's health ([HP]
minus total damage suffered) rather than its [HP]?
A: Yes.

### SOUL-STITCHER
Q: Can I use the Soul Tethering ability to discard a card without having a basic fallen ally on the
battlefield?
A: No.

Q: When can I use the Soul Tethering ability?
A: Anytime during any activation and in response to any game step.

Q: Can I use Soul Tethering more than once per activation, targeting different basic Fallen allies?
A: No.

### STARCAST HALLS
Q: If I have a unit on the Starcast Halls, does the Arcane ability reduce the cost of spells played
during the activation of other allies I own that are not on the terrain?
A: No.

### STORM'S EYE (p31)
Q: In subsequent actions, does a unit retain the Knockback ability granted by Storm's Eye after
resolving the charge that granted it?
A: No.

Q: Is the 3" move granted by the Relentless Surge ability a move action?
A: Yes.
Follow-up Question: Does that mean it provokes retaliation?
A: Yes.

Q: Is the 3" move granted by the Relentless Surge ability a move action?
A: Yes.
Follow-up Question: Does that mean it provokes retaliation?
A: Yes.
[Note: as printed, the question "Is the 3" move granted by the Relentless Surge ability a move action?" and its follow-up appear twice in a row, and the next question ("Can I use Soul Tethering more than once per activation, targeting different basic Fallen allies?", which also appears under SOUL-STITCHER) is printed under STORM'S EYE. All are transcribed as printed.]

[Note: in the PDF this question is printed on the same line as the preceding answer, with no line break.]
Q: Can I use Soul Tethering more than once per activation, targeting different basic Fallen
allies?
A: No.

[magenta]
Q: Can you activate Relentless Surge at any point of the activation of an ally you own?
A: No, only as the unit is activated.

### TEMPEST SCEPTER
Q: Do allies also suffer the ranged attack from this relic?
A: Yes.

[magenta]
Q: Do the extra attacks from this relic's effect trigger after checking if the target of the attack is
valid or after resolving the attack against the initial target?
A: After checking if the target is valid (within [RNG] and LoS).

[magenta]
Q: If an effect applies to the next attack made by the unit equipped with the Tempest Scepter
(such as dealing extra damage), does it also apply to all extra attacks made through the Scepter's
effect?
A: No, only the first attack.

[magenta]
Q: Does resolving multiple ranged attacks through Tempest Scepter provoke retaliation more than
once from each engaged enemy?
A: No.

### THUNDEROUS DEVASTATION
Q: Does this spell turn a critical graze into a hit?
A: Yes.

### THUNDERSTEPS
Q: What language does Thundersteps speak?
A: If anyone knew how to actually communicate with him, we'd ask...

### TRAMPLE THROUGH [magenta] (p32)
Q: When determining which units are passed over during the shift granted by Trample Through,
do I consider the entire base of the shifting unit rather than only the traced LoS?
A: Yes.

### TRIAL OF STONE
Q: When determining the attack with the highest damage, do I count the damage before or after
it is reduced and/or prevented?
A: After the damage is reduced/prevented.
Follow-up Question: If damage is absorbed, does it still count to determine the highest damage?
A: Yes.

Q: If both units' highest-damage attacks dealt the same amount of damage, does either player
draw a card?
A: No.

[magenta]
Q: Does damage dealt by other attacks (such as a retaliation) triggered during the resolution of
Trial of Stone count toward determining which attack dealt the most damage?
A: No.

[magenta]
Q: Does damage dealt by other spells played during the resolution of Trial of Stone count toward
determining which attack dealt the most damage?
A: No.

### VEILPIERCER
Q: Can a unit equipped with this relic ignore obstacles while tracing LoS?
A: No.

[magenta]
Q: Can a unit equipped with Veilpiercer ignore other units when tracing LoS for a ranged attack
solely because of Veilpiercer's effect?
A: No.

### WILL OF THE FORGE
Q: During the deploy phase, do I draw cards through Hammerhaft's Heritage only after playing all
the cards I wish to deploy?
A: Yes.

Q: May I destroy multiple items equipped to an ally on a single instance using the Caldera's Fist
ability, therefore dealing more than 2 extra/fewer damage?
A: No.

Q: May I destroy the item using the Caldera's Fist ability after knowing if the attack is a hit or a (p33)
graze?
A: Yes.

Q: If a unit is equipped with an item that grants an effect that increases [POW] or damage has that
item destroyed by the Caldera's Fist ability, does the increase in [POW] or damage still apply?
A: No.

Q: If a unit is equipped with an item that grants an effect that increases [HP] has that item destroyed
by the Caldera's Fist ability, decreasing its health to 0 or less, is the unit defeated?
A: Yes.
Follow-up Question: If this unit is attacking, since it was defeated, does it deal damage?
A: No.

Q: If I destroy my own item, does my opponent gain mastery?
A: No.

[magenta]
Q: During the deploy phase, can I replace an item equipped to a unit by playing another item if
doing so would exceed that unit's item limit?
A: No.

[magenta]
Q: Can I intentionally destroy an equipped item during the deploy phase, without an effect
allowing me to do so, to trigger Hammerhaft's Heritage and equip another item?
A: No.

## ABILITIES (pp34–42)

### BATTLE CRY (p34)
Q: Can a unit being targeted by this ability perform an action ability that includes an attack (such
as Wild Strike)?
A: No.

### BERSERK [magenta]
Q: When determining whether a unit meets the health requirement of Berserk, do I use its [HP]
after applying modifiers?
A: Yes.

Q: Does a unit with 25 [HP] need to have 12 or 13 remaining health to meet the health requirement
of Berserk?
A: 12

### CATALYST [magenta]
Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
A: No.

Q: Can multiple units use their Catalyst abilities to reduce the cost of the same spell?
A: Yes.

### CLEAVE
Q: When a unit with this ability defeats an enemy, can they perform their free attack at any future
point of that activation?
A: No. The unit must perform their free attack action immediately after defeating said enemy.

[magenta]
Q: If multiple effects are triggered by an enemy being defeated (including Cleave), can I choose to
resolve Cleave as the last effect?
A: Yes.
Follow-up Question: Can I wait to resolve Cleave at any moment other than upon triggering it,
until the end of the activation (such as playing a Channel before resolving Cleave)?
A: No.

### CLUMSY
Q: If a spell or another ability allows me to equip an attachment to a unit, and that unit has
Clumsy, can it equip said attachment?
A: No.
[magenta]
Follow-up Question: If a spell or another ability allows me to deploy a unit that has Clumsy in (p35)
place of another unit equipped with a relic, and that same spell or ability allows me to equip the
deployed unit with all attachments the previous unit had, does the relic become a husk since it
can't be equipped?
A: Yes.
[magenta]
Follow-up Question: In which order do I place the unit and the husk?
A: The unit first, then the husk.

Q: Does a unit with this ability still contest a husk that is nearby it, even without being able to
claim it?
A: Yes.

Q: If a unit equipped with an attachment gains Clumsy (such as with Necrophage), does it lose its
attachments?
A: No.

### CONVOKE [magenta]
Q: Does this ability trigger if the unit is banished from the battlefield without being defeated?
A: No.

### COUNTERATTACK
Q: If a unit with this ability is defeated as the result of a hit, does it get to retaliate?
A: No.

Q: If a hit is scored against this unit, but the damage was prevented or absorbed, does this unit get
to retaliate?
A: Yes.

Q: If a unit with this ability is hit by a ranged attack, does it get to retaliate against a different
enemy?
A: No.

### CURSE
Q: For Curse 3, in a game with 3 or more players, does the echo loss limit apply to each opponent
separately based on their respective units?
A: Yes.

### DIRE
Q: If a unit activates while engaged with multiple enemies with Dire, does that unit suffer damage
from each instance of Dire?
A: Yes.

### DISRUPTOR [magenta] (p36)
Q: If a unit begins its activation within range of a unit with this ability but moves out of range
before playing a spell, does the ability still increase the spell's cost?
A: No.

### DISTRACT [magenta]
Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
A: No.

### ECHOING [magenta]
Q: Do I gain echo from the unit with the Echoing ability when its unit card is banished from a
zone other than the battlefield, such as my hand or discard pile?
A: Yes.

### EMPOWER SPELL [magenta]
Q: Does this ability increase the damage dealt by spells that make a unit perform an attack (such
as Valorous Command)?
A: No.

Q: Does this ability increase the damage dealt by spells that increase the damage of an attack (such
as Rites of Might)?
A: No.

### FEIGN OPENING
Q: Can a unit forgo its retaliation from this ability?
A: No.

### FRAILTY [magenta]
Q: Does this ability increase the damage suffered from an attack that scores a critical graze?
A: Yes.

### FLYING
Q: Does a unit with this ability still need LoS to perform a charge?
A: Yes.
Follow-up Question: Can the unit with this ability move over the enemy they are charging, to end
behind said enemy?
A: No.
Follow-up Question: Can the unit with this ability move over other enemies while charging?
A: Yes.

[magenta]
Q: Can a unit with Flying pass over obstacles while being pushed or pulled?
A: No.

### FRENZIED (p37)
Q: If a unit with Frenzied is able to charge during its activation, can I play Channels before
charging?
A: Yes.
Follow-up Question: If a unit with Frenzied is able to charge during its activation, can that unit
perform a free action from an ability (such as Dash) before charging?
A: No.

### HEAL
Q: Can a unit with this ability target itself?
A: Yes.

### HIT AND RUN
Q: Can a unit trigger this ability even if it is not its activation? (Such as playing the Adrenaline
Rush spell)
A: Yes.

Q: Can abilities (such as Dire) trigger this ability?
A: Yes.

### KNOCKBACK
Q: When this ability triggers, is the unit pushed before or after suffering damage?
A: Before.
Follow-up Question: Does that mean a unit can be pushed out of the range of other abilities that
would benefit it? (such as being pushed out of range of another unit with Protection)
A: Yes.

Q: Does this ability trigger on ranged attacks?
A: Yes.

### MAN-AT-ARMS
Q: If a unit with this ability equipped with two items loses Man-at-Arms (such as with Spirit
Master), does it lose one of its items?
A: No.

### MIND DRAIN [magenta]
Q: If a unit activates while engaged with multiple enemies with Mind Drain, does that unit's
owner discard 2 cards from their deck for each instance of Mind Drain?
A: Yes.

### MOCKERY [magenta] (p38)
Q: If a unit scores a graze within 6" of two enemies with this ability and triggers both of their
respective abilities, does that unit's owner lose a total of 4 echo?
A: Yes.

### NECROMANCY
Q: Is this ability a reinforcement deployment?
A: No.

Q: When a unit is deployed through Necromancy, can it be deployed even if the unit that used
this ability is engaged?
A: Yes.

Q: When a unit is deployed through Necromancy, can I also play and equip an attachment to it?
A: No.
Follow-up Question: Can that unit swap attachments with nearby allies?
A: No.

[magenta]
Q: Does Necromancy deploy the unit refreshed or exhausted?
A: Refreshed.
Follow-up Question: Does that mean it can be activated later during the current round?
A: Yes.

### NOXIOUS FUMES
Q: If a unit activates while within 6" of multiple enemies with Noxious Fumes, does that unit
suffer damage from each instance of Noxious Fumes?
A: Yes.

### ONSLAUGHT
Q: Can I attack 3 different enemies with this ability?
A: Yes.

Q: Can I attack the same enemy 3 times with this ability?
A: Yes.

### OVERRUN [magenta]
Q: Does performing the move granted by Overrun provoke retaliation from enemies that were
not engaged with the moving unit when the move was declared but were passed over during that
move?
A: No.

### OVERWATCH (p39)
Q: If an enemy performs a charge against a unit with this ability, does this unit perform its
Overwatch attack before the charging unit performs its charge attack?
A: Yes.

Q: If a unit with this ability is engaged with an enemy and another enemy triggers Overwatch by
resolving a move within [RNG] of this unit, but not engaging with it, would performing its Overwatch
attack provoke retaliation from the engaged enemy?
A: Yes.

[magenta]
Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
A: No.

[magenta]
Q: If an enemy resolves a move that triggers Overwatch from multiple units, can each of those
units perform its Overwatch attack?
A: Yes.

[magenta]
Q: Can a unit trigger Overwatch by moving through the [RNG] of an enemy with Overwatch if it ends
that move outside that enemy's [RNG]?
A: No.

### PERSIST
Q: If a unit would be defeated at the beginning of its activation, could it use this ability to stay on
the battlefield?
A: No. To activate a unit, you must exhaust it.

Q: If a unit with this ability would be defeated without suffering lethal damage (such as with the
Corpse Explosion spell), can it exhaust to stay on the battlefield?
A: No.

### PRAY
Q: For Pray 3. Can I gain more than 3 echo during a unit's activation? (by using it twice)
A: No.

Q: May I count the same ally on a second use of this ability during a unit's activation?
A: Yes.

### PROTECTION
Q: Can multiple units use Protection to absorb portions of the same instance of damage?
A: No, all damage must be absorbed by one single unit.
Follow-up Question: Can damage already absorbed through Protection be absorbed a second
time?
A: No.

### RALLY (p40)
Q: Can I deploy units with attachments nearby an ally with this ability?
A: Yes.

Q: Can I deploy attachments on units with this ability that are engaged?
A: No.

[Note: in the PDF this question is printed on the same line as the preceding answer, with no line break.]
Q: Can I deploy a unit with attachments nearby an ally with this ability and then swap that
attachment to the unit with Rally, even though the unit is engaged?
A: No.

### REFORGE
Q: Does Reforge use the rank of the unit performing the ability to determine which items can be
played?
A: Yes.

### RELOAD
Q: Can a unit with this ability perform a ranged attack during another unit's activation? (Such as
gaining an attack by playing the Valorous Command spell).
A: Yes.

### RIPOSTE
Q: If a unit with this ability is defeated as the result of a graze, does it get to retaliate?
A: No.

Q: If a graze is scored against this unit, but the damage was prevented or absorbed, does this unit
get to retaliate?
A: Yes.

Q: If a unit with this ability is grazed by a ranged attack, does it get to retaliate against a different
enemy?
A: No.

### SINGLE MINDED
Q: Can a unit with this ability perform different types of actions during its activation (such as an
attack and a move)?
A: No.

Q: Can a unit with this ability perform actions that are not attack or move (such as a charge or a
shift)?
A: No.

### SPELL IMMUNITY
Q: If one of several units affected by a spell chooses to ignore it through Spell Immunity, is the
entire spell cancelled? (p41)
A: No.
Follow-up Question: Is the unit with Spell Immunity still affected?
A: No, unless they choose to be affected.

Q: Can spells that prevent damage still prevent damage caused by a unit with Spell Immunity?
A: Yes.

Q: Can I target a unit with Spell Immunity?
A: Yes.

### SPELL STRIKE
Q: Does playing multiple spells during the same activation increase the [POW] from a single instance
of Spell Strike?
A: No.

[magenta]
Q: Does a unit benefit from Spell Strike when performing an attack granted by a spell during
another unit's activation?
A: Yes.

[magenta]
Q: Does a spell that was played but subsequently cancelled still trigger Spell Strike?
A: Yes.

### SPIRIT MASTER
Q: If a unit performs its Spirit Master ability making another Spirit ally attack, and that attack
scores a hit against a defender with Counterattack, does the defender perform their retaliation
against the unit with the ability or the Spirit who performed the attack?
A: The spirit who performed the attack.
Follow-up Question: Is this the same case for graze and Riposte respectively?
A: Yes.

Q: If a unit equipped with attachments that grant abilities performs its Spirit Master ability
making another Spirit ally attack, does that Spirit ally gain the abilities granted by the
attachments?
A: Yes.
Follow-up Question: If a unit performs its Spirit Master ability making another Spirit ally attack,
and that Spirit ally is equipped with attachments that grant abilities, does that Spirit ally gain the
abilities granted by the attachments?
A: No.

### UNLEASH [magenta]
Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
A: No.

### WITCHCRAFT [magenta] (p42)
Q: Does this ability increase the damage dealt by spells that make a unit perform an attack (such
as Valorous Command)?
A: No.

Q: Does this ability increase the damage dealt by spells that increase the damage of an attack (such
as Rites of Might)?
A: No.

## SPECIFIC INTERACTIONS (pp43–52)

### BOMBARDMENT + PULL (p43)
Q: If a unit with Pull performs the Bombardment action and scores a hit, does its owner choose in
which order both abilities resolve?
A: Yes.

### ANDRAVON + PHASING
Q: If a graze is scored against a unit with Phasing, does that trigger Divine Retribution since the
damage was fully prevented?
A: Yes.

### NECROPHAGE + REGENERATION
Q: If a unit gains Regeneration with its Necrophage ability when it activates, does it recover health
from Regeneration?
A: No.

### SPIRIT MASTER + BERSERK
Q: If a unit with Spirit Master and Berserk has less health than half its [HP] and uses its Spirit
Master ability on another Spirit with health greater than half its [HP], does that other Spirit gain the
increase in [POW] from Berserk?
A: No.
Follow-up Question: If a unit with Spirit Master and Berserk has its health greater than half its [HP]
and uses its Spirit Master ability on another Spirit with less health than half its [HP], does that other
Spirit gain the increase in [POW] from Berserk?
A: Yes.

### SPIRIT MASTER + POWER+1
Q: If a unit with Spirit Master and Power +1 uses its Spirit Master ability on another Spirit, does
that other Spirit gain the increase in [POW] twice (because it would be +1 from the ability and +1
from the unit with Spirit Master already being affected by this ability)?
A: No. It only gets a total of 1.

### SPIRIT MASTER + SWARM [magenta]
Q: If a Spirit performing an attack through Spirit Master gains Swarm from the unit using Spirit
Master, does it gain the [POW] bonus from Swarm if the defender is not engaged with another ally?
A: No.

### PRICE OF DEVOTION + DEATH THROES
Q: If a unit that would suffer lethal damage is within 3" of another unit that has the Death Throes
ability, would Price of Devotion also prevent the damage from Death Throes if that second unit is
defeated instead?
A: No.
Follow-up Question: Does Death Throes resolve before the unit affected by Price of Devotion (p44)
recovers health?
A: Yes.

### ENTRAP THE MIND + ESSENCE BINDER
Q: If I play Entrap the Mind during the activation of a unit that has the Essence Binder ability, if
the controlled unit defeats an enemy, does it trigger the Essence Binder ability?
A: Yes.

### ENTRAP THE MIND + RING OF TIME [magenta]
Q: While controlling an enemy through Entrap the Mind, can I use Spell Recall from a Ring of
Time equipped to that enemy?
A: Yes.

### ENTRAP THE MIND + CORPSE EXPLOSION [magenta]
Q: Can I choose the enemy controlled through Entrap the Mind as the ally I own required by
Corpse Explosion?
A: No.

### EFFIGY OF CHAOS + REAPER'S EDGE
Q: Does banishing an enemy by defeating it with a unit equipped with the Reaper's Edge stops
Chaotic Impulse from triggering?
A: Yes.

### EFFIGY OF CHAOS + CONSUME CARCASS
Q: Does banishing a unit by playing Consume Carcass after defeating it stop Chaotic Impulse
from triggering?
A: No.

### SHIFTING WINDS + TEMPEST SCEPTER (p45)
Q: Picture this situation:
Unit A is performing a ranged attack with its Tempest Scepter targeting unit B. Unit B's owner
plays Shifting Winds and redirects the attack so it targets unit C. Which unit is used to determine
where LoS is traced through for this attack sequence?
A: Unit B.
Follow-up Question: In the situation above, would unit D be attacked by unit A, due to the Tempest
Scepter's ability, since when LoS was traced to unit B, it went through unit D, and unit D is a valid
target?
A: Yes.
Follow-up Question: So this means that in this situation, unit A would attack exclusively units C
and D?
A: Yes.
[Diagram (p45): units labelled A, D, B on a white dashed line (A to D to B), and a red dashed line from B to C, which stands off to the side on a terrain piece.]

### PROTECTION + PERSIST
Q: Can a unit with Protection and Persist absorb damage exceeding its current health?
A: No.

### PROTECTION + RESISTANCE
Q: If a unit with Protection also has Resistance, does it reduce the damage it absorbs?
A: Yes.

Q: If a unit with Protection absorbs damage from a unit with Resistance, does it absorb the already
reduced damage?
A: No.

### PROTECTION + ECHO OF SARSTAN [magenta] (p46)
Q: If I deploy a unit with Protection through a spell played using Echo of Sarstan, can that unit
use Protection to absorb the instance of damage that triggered Echo of Sarstan?
A: Yes.

### MARTYR'S BLESSING + BRUTAL OUTBURST
Q: Picture this situation: Unit A has 2 health. Unit B has Martyr's Blessing. They are both allies to
each other.
Unit B is defeated.
Can the opponent play Brutal Outburst to defeat Unit A before that unit is healed from Martyr's
Blessing?
A: Yes.

### ONSLAUGHT + HIT AND RUN
Q: If a unit that is using Onslaught defeats an enemy on their first or second attack, can they
perform a move from Hit and Run before performing their next Onslaught attack?
A: Yes.
[magenta: the words "or second"]

### WILL OF THE FORGE + REBOUNDING THROW
Q: If I play Rebounding Throw, can I destroy the item with the Caldera's Fist ability?
A: Yes.
Follow-up Question: If I do destroy the item, does it return to my hand?
A: No.

### RUNEFOLD GAUNTLET + REVERSION
Q: If a spell played through Runefold Acquisition is cancelled by Reversion, is that spell returned
to its owner's hand?
A: Yes.

### RELENTLESS SURGE (STORM'S EYE) + NOXIOUS FLESHGARDENS
Q: When a unit activates on a Noxious Fleshgardens but discards a card to activate Relentless
Surge and move out of the terrain, does that unit still suffer the damage from the terrain?
A: Yes.

### CLEAVE + KNOCKBACK + NOXIOUS FLESHGARDENS
Q: If a unit with both Cleave and Knockback attacks an enemy, and that enemy is hit and
pushed into a Noxious Fleshgardens. If that enemy is defeated by the damage from the Noxious
Fleshgardens, does the attacker gain a free melee attack from its Cleave ability?
A: No.

### SOUL-STITCHER + NOXIOUS FLESHGARDENS (p47)
Q: If an enemy is defeated by the damage from Noxious Fleshgardens, does that trigger the Call
the Fallen ability?
A: No.

### CLEAVE + HIT AND RUN
Q: If a unit with Cleave and Hit and Run defeats an enemy that it was engaged with, can I choose
the order in which both abilities would resolve?
A: Yes.
[magenta]
Follow-up Question: Does resolving one of those abilities prevent the other abilities triggered by
that event from resolving because they were not resolved first?
A: No.
Follow-up Question: If I perform the free move due to Hit and Run to engage with an enemy and
then perform the free melee attack from Cleave and defeat that enemy, does that trigger both
abilities again?
A: Yes.
Follow-up Question: I am engaged to two enemies and I defeat one, then I choose to attack from
Cleave, and defeat the other one. Can I then perform 2 moves due to my Hit and Run being
resolved twice?
A: Yes.

### CLEAVE + PROTECTION
Q: If a unit with Cleave attacks an enemy, and another enemy that is not nearby the attacker is
defeated as a result of using Protection to absorb the damage, does the attacker gain a free melee
attack from its Cleave ability?
A: No.
Follow-up Question: If a unit with Cleave attacks an enemy, and another enemy that is nearby the
attacker is defeated as a result of using Protection to absorb the damage, does the attacker gain a
free melee attack from its Cleave ability?
A: Yes.

### CLEAVE + PROTECTION + COUNTERATTACK
Q: If a unit with Cleave attacks and hits an enemy with Counterattack, and a second enemy that is
nearby the attacker is defeated as a result of using Protection to absorb the damage from the hit,
therefore triggering both Cleave and Counterattack, which of these abilities resolve first?
A: The player with initiative chooses.

### CLEAVE + PRICE OF DEVOTION
Q: If a unit with Cleave attacks an enemy, and another enemy that is not nearby the attacker is
defeated as the result of their owner playing Price of Devotion, does the attacker gain a free melee
attack from its Cleave ability?
A: No.

### CONSUME CARCASS + NECROMANCY (p48)
Q: When a unit uses the Necromancy ability, can I use my Consume Carcass spell with Quicken
to remove the unit card from the discard pile that was targeted by Necromancy, thus banishing
the target and having Necromancy bring nothing to the battlefield?
A: Yes.

### SPELL IMMUNITY + SHIFTING WINDS
Q: Can Shifting Winds redirect an attack performed by a unit with Spell Immunity?
A: No, unless the unit with Spell Immunity allows it.

Q: Can Shifting Winds redirect an attack to a unit with Spell Immunity?
A: No, unless the unit with Spell Immunity allows it.
Follow-up question: If the unit with Spell Immunity does allow the attack to be redirected toward
it, can it then apply its Spell Immunity to suffer no damage?
A: No.

### SPELL IMMUNITY + BREWING FATE
Q: Can Brewing Fate modify an attack performed by a unit with Spell Immunity?
A: No, unless the unit with Spell Immunity allows it.

### SPELL IMMUNITY + RAVENOUS SWARM
Q: If I play Ravenous Swarm, can I deal 2 damage to an ally with Spell Immunity?
A: Yes.
Follow-up question: If the ally with the Spell Immunity ability decides to ignore the spell (to not
suffer 2 damage), will the spell still resolve its effect and deal 4 damage to the enemy unit?
A: Yes.

### SPELL IMMUNITY + DISEMBODY
Q: If an enemy with the Spell Immunity ability scores a hit against an ally, can I play the
Disembody spell to make that hit become a graze?
A: No, unless the unit with Spell Immunity allows it.

### SPELL IMMUNITY + CORPSE EXPLOSION
Q: If I play Corpse Explosion, choosing a unit with Spell Immunity, and I opt for that unit to
ignore the spell, will the spell deal 3 damage to units within 3" of the chosen unit?
A: No.
Follow-up Question: If I play Corpse Explosion, choosing a unit with Spell Immunity, and I opt
for that unit to ignore the spell, will that unit be defeated?
A: No.
Follow-up Question: If I play Corpse Explosion, choosing a unit with Spell Immunity, and I opt
for that unit to be affected by the spell (therefore dealing damage to units within 3" of it), can I
then opt for that unit not to be defeated?
A: No.

### SPELL IMMUNITY + ARCANE MIRRORING (p49)
Q: After an enemy with the Spell Immunity ability resolves an action, can I play Arcane Mirroring
to perform that same action?
A: Yes.

### SPELL IMMUNITY + PRICE OF DEVOTION [magenta]
Q: Can a unit with Spell Immunity choose to ignore Price of Devotion when it would be defeated
by that spell?
A: Yes.
Follow-up Question: If a unit chosen to be defeated through Price of Devotion ignores the spell
through Spell Immunity, is the damage to the original target still prevented?
A: No.

### SPELL IMMUNITY + CHOICE OF MALADY [magenta]
Q: If a unit chosen for Choice of Malady ignores the spell through Spell Immunity, can I draw
three cards because that unit was not exhausted by the spell?
A: No.

### CONVOKE + EVERLASTING HEART [magenta]
Q: If a unit with Convoke is defeated while equipped with Everlasting Heart and its Convoke
ability resolves, is that unit card still returned to its owner's hand by Everlasting Heart?
A: Yes.

### CONVOKE + CLUMSY [magenta]
Q: If a unit equipped with a relic is replaced through Convoke by a unit with Clumsy, does the
relic become a husk because it cannot be equipped to the new unit?
A: Yes.
Follow-up Question: Is the husk placed on the battlefield before or after deploying the unit with
Clumsy through Convoke?
A: After.

### BACK FOR MORE + CLUMSY [magenta]
Q: If a unit equipped with a relic is replaced through Back for More by a unit with Clumsy, does
the relic become a husk because it cannot be equipped to the new unit?
A: Yes.
Follow-up Question: Is the husk placed on the battlefield before or after deploying the unit with
Clumsy through Back for More?
A: After.

### MYSTIC REVERBERATION + CRACKLING TRAP [magenta]
Q: If I play this spell while a unit with the Mystic Reverberation ability (such as Kar-Mamok) is
exhausted, can I deal damage to another unit within 6"?
A: No.

### MYSTIC REVERBERATION + SPELL IMMUNITY [magenta] (p50)
Q: Can a spell effect repeated through Mystic Reverberation affect a unit with Spell Immunity if
that unit chooses to ignore the spell?
A: No.

### LIENA, WHO DREAMS + TRIAL OF STONE [magenta]
Q: If defeating an enemy while resolving Trial of Stone triggers Liastrum Transmuter, can I use
Liastrum Transmuter to play a spell before or after drawing a card from Trial of Stone's effect?
A: Before.

### TEMPEST SCEPTER + RELOAD [magenta]
Q: If a unit with Reload equipped with the Tempest Scepter performs a ranged attack, can it
resolve a ranged attack against every unit from which LoS was traced?
A: Yes.

### TEMPEST SCEPTER + PINPOINT [magenta]
Q: Can a unit that already possesses Pinpoint ignore the additional ranged attacks granted by
Tempest Scepter by choosing to use its own instance of Pinpoint instead?
A: No.

### TEMPEST SCEPTER + RECOIL [magenta]
Q: Does each individual ranged attack performed through Tempest Scepter trigger Recoil?
A: Yes.

### TEMPEST SCEPTER + REPELLED [magenta]
Q: Does each individual ranged attack performed through Tempest Scepter trigger Repelled?
A: Yes.

Q: If Repelled moves the attacker before it has resolved the subsequent ranged attack granted by
Tempest Scepter, must that subsequent target still meet the normal [RNG] and LoS requirements?
A: No.

### HEARTLOCK + CORPSE EXPLOSION [magenta]
Q: Does playing Corpse Explosion trigger Dreadful Command?
A: Yes.
Follow-up Question: Is the ally defeated through Corpse Explosion removed from the battlefield
before performing the extra action granted by Dreadful Command?
A: Yes.

### HEARTLOCK + CONVOKE [magenta] (p51)
Q: Can I choose a Fallen ally deployed through Convoke while resolving the spell that triggered
Dreadful Command to perform the extra action granted by Dreadful Command?
A: Yes.

### DEATH THROES + BACK FOR MORE [magenta]
Q: If Death Throes and Back for More are triggered by the same unit's defeat and are controlled by
different players, does the player with initiative determine which player's effect resolves first?
A: Yes.

### KNOCKBACK + SWARM [magenta]
Q: If a unit with Knockback and Swarm pushes the defender out of engagement with all other
allies before dealing damage, does the attacker still gain the [POW] bonus from Swarm?
A: No.

### IHRENIV + ECHO OF SARSTAN [magenta]
Q: If I play a spell through Echo of Sarstan and the resulting Essence Burst defeats the attacker
before it deals damage, is the damage from that attack still dealt?
A: No.

### IHRENIV + LIENA, WHO DREAMS [magenta]
Q: If a unit's defeat triggers both Last Wail and an opponent's Liastrum Transmuter, does the
player with initiative determine which player's effect resolves first?
A: Yes.

### IHRENIV + CLEAVE [magenta]
Q: If a unit with Cleave defeats an enemy while performing an attack granted by Last Wail, can it
perform the free attack granted by Cleave?
A: Yes.

### SOUL SACRIFICE + REGENERATION [magenta]
Q: When a unit with Soul Sacrifice and Regeneration is activated, can I use Soul Sacrifice to play a
Swift spell before resolving Regeneration?
A: Yes.

### DUAL SPELL + RIPPLING POTENTIAL [magenta]
Q: If I play an additional Channel spell through Rippling Potential during the activation of a unit
with Dual Spell, can I still play a second Channel spell from my hand through Dual Spell?
A: Yes.

### DEADLY BARGAIN + UMBERLAND LANTERN [magenta] (p52)
Q: Can I play and equip Umberland Lantern to a unit while playing it through Deadly Bargain to
meet the spell's Spirit requirement?
A: No.

Q: If the unit banished through Deadly Bargain was equipped with Umberland Lantern, can I play
a non-Spirit unit that would only become a Spirit upon equipping that attachment?
A: No.

### ARK OF LAMENTATION + RUSH OF SALVATION [magenta]
Q: Does Warding Insight trigger when I play Rush of Salvation to have another unit absorb
damage from an attack?
A: No.

### FEIGN OPENING + VENGEANCE AND RETRIBUTION [magenta]
Q: Can a unit equipped with Vengeance and Retribution retaliate in response to a retaliation
provoked by its Feign Opening ability?
A: No.

### PULL + COUNTERATTACK [magenta]
Q: If an enemy with Counterattack is pulled into engagement with the attacker by the attack that
scored a hit against it, can that enemy retaliate through Counterattack?
A: Yes.

### JONRU'S MASTERCRAFT + UNDERTAKER [magenta]
Q: When determining whether a unit can be searched for through Jonru's Mastercraft, do I apply
its cost reduction from unit cards in my discard pile?
A: No.

---

## Page accounting (transcriber's check)

Every page's text layer is accounted for below. "Q/A" counts each question or follow-up question together with its
answer, by the page its question starts on; "magenta Q/A" counts those whose question and answer are wholly magenta.
For the errata pages the "headings" column counts errata entries and the last column counts magenta errata entries.

| Page | Content | Headings | Q/A | Magenta Q/A |
|---|---|---|---|---|
| 1 | Cover (image only) | – | – | – |
| 2 | Index | – | – | – |
| 3 | How to use this document | – | – | – |
| 4 | Errata: Rulebook (2), Specific cards (1) | 3 | – | 1 |
| 5 | Errata: Specific cards | 2 | – | 0 |
| 6 | Errata: Specific cards | 2 | – | 0 |
| 7 | Errata: Specific cards | 2 | – | 1 |
| 8 | Errata: Specific cards | 1 | – | 1 |
| 9 | Errata: Attachment cards (5 card images) | 1 | – | 0 |
| 10 | Errata: Attachment cards (5 card images, no text) | 0 | – | 0 |
| 11 | FAQ: Rulebook | 4 | 10 | 6 |
| 12 | FAQ: Rulebook | 2 | 13 | 2 |
| 13 | FAQ: Rulebook | 5 | 12 | 1 |
| 14 | FAQ: Rulebook | 5 | 11 | 9 |
| 15 | FAQ: Rulebook | 7 | 12 | 0 |
| 16 | FAQ: Rulebook | 5 | 11 | 0 |
| 17 | FAQ: Rulebook | 2 | 6 | 0 |
| 18 | FAQ: Cards | 2 | 10 | 1 |
| 19 | FAQ: Cards | 4 | 12 | 4 |
| 20 | FAQ: Cards | 4 | 11 | 0 |
| 21 | FAQ: Cards | 6 | 10 | 2 |
| 22 | FAQ: Cards | 1 | 9 | 1 |
| 23 | FAQ: Cards | 5 | 12 | 1 |
| 24 | FAQ: Cards | 3 | 11 | 3 |
| 25 | FAQ: Cards | 8 | 11 | 5 |
| 26 | FAQ: Cards | 3 | 11 | 10 |
| 27 | FAQ: Cards | 6 | 10 | 8 |
| 28 | FAQ: Cards | 5 | 10 | 4 |
| 29 | FAQ: Cards | 5 | 10 | 2 |
| 30 | FAQ: Cards | 5 | 12 | 2 |
| 31 | FAQ: Cards | 4 | 13 | 4 |
| 32 | FAQ: Cards | 4 | 10 | 4 |
| 33 | FAQ: Cards | 0 | 7 | 2 |
| 34 | FAQ: Abilities | 5 | 9 | 6 |
| 35 | FAQ: Abilities | 4 | 10 | 3 |
| 36 | FAQ: Abilities | 7 | 11 | 7 |
| 37 | FAQ: Abilities | 6 | 10 | 1 |
| 38 | FAQ: Abilities | 5 | 11 | 4 |
| 39 | FAQ: Abilities | 4 | 11 | 3 |
| 40 | FAQ: Abilities | 6 | 11 | 0 |
| 41 | FAQ: Abilities | 3 | 11 | 3 |
| 42 | FAQ: Abilities | 1 | 2 | 2 |
| 43 | FAQ: Specific interactions | 7 | 8 | 1 |
| 44 | FAQ: Specific interactions | 5 | 6 | 2 |
| 45 | FAQ: Specific interactions | 3 | 6 | 0 |
| 46 | FAQ: Specific interactions | 7 | 8 | 1 |
| 47 | FAQ: Specific interactions | 5 | 9 | 1 |
| 48 | FAQ: Specific interactions | 6 | 11 | 0 |
| 49 | FAQ: Specific interactions | 7 | 10 | 9 |
| 50 | FAQ: Specific interactions | 7 | 9 | 9 |
| 51 | FAQ: Specific interactions | 8 | 8 | 8 |
| 52 | FAQ: Specific interactions | 5 | 6 | 6 |

Totals: 411 FAQ Q/A pairs under 196 headings; 137 of them wholly magenta, and 2 more with magenta words (SECOND WIND,
ONSLAUGHT + HIT AND RUN). 11 errata entries, 3 of them magenta (ACTION ABILITIES, MALWAT CAULDRON, PRICE OF DEVOTION).

| FAQ section | Headings | Q/A |
|---|---|---|
| RULEBOOK | 30 | 75 |
| CARDS | 65 | 169 |
| ABILITIES | 41 | 86 |
| SPECIFIC INTERACTIONS | 60 | 81 |
