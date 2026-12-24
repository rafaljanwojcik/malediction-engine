# Malediction FAQ — December 2026 against July 2026

> December: [faq_december2026.md](faq_december2026.md) (source
> https://malediction.gg/wp-content/uploads/2026/12/FAQ_December2026.pdf, cut-off 04/12/2026 15:00:00).
> July: [faq_july2026.md](faq_july2026.md) (cut-off 23/06/2026 14:20:00).
> Compiled 2026-12-23. The comparison was computed by script over the two transcriptions (each question or
> follow-up, with its answer, compared as one unit; exact match first, then by text similarity within the same
> heading, then a hand-checked pairing for the rewordings the script could not pair) and then checked by reading.
> Magenta is what the December PDF prints in magenta (read from its colour operators), not what is new against July.

## In short

- December is 52 pages against July's 37. The FAQ part has **411** question/answer units against July's **271**:
  234 unchanged, 36 changed (most of them reworded with the same answer), 138 new, 3 printed twice by mistake,
  1 July unit not printed.
- Every unit the PDF prints in magenta is new against July or carries changed words (139 in all). One magenta passage
  is carried over unchanged from July (ONSLAUGHT + HIT AND RUN, the words "or second", magenta in both).
- **None of the 36 changed units is marked in magenta** except SECOND WIND (where only the changed words are
  magenta). The rewordings were done silently. None of them reverses a July answer; several drop explanatory sentences
  (e.g. CHARGE, PROTECTION + PERSIST), one names a different phase (setup became refresh), and one heading moved
  section.
- Three new errata: a rulebook definition of **Action Abilities**, **Price of Devotion** (the chosen ally must be
  defeated for the rest to happen) and a typo in **Malwat Cauldron**.
- One July entry is gone, apparently by a layout slip: STORM'S EYE "Can the 3" move granted by the Relentless Surge
  ability be increased? ... A: No." Its place on p31 holds a repeat of the previous question and a stray copy of a
  SOUL-STITCHER question.

Categories used below: **RULE CHANGE** = the December answer differs from the July answer to the same question;
**CLARIFICATION** = a ruling on a question July did not answer, or July's ruling reworded; **ERRATA** = a change to
card or rulebook text. By that definition this FAQ contains **no RULE CHANGE**.

---

## Errata section

| Entry | July | December |
|---|---|---|
| RULEBOOK / ITEMS | present, magenta | present, same text, black |
| RULEBOOK / ACTION ABILITIES | — | **new, magenta** (p4): "Rulebook is missing definition. Action Abilities: An ability that costs AP." |
| SPECIFIC CARDS / DISEMBODY | present | same text and card image |
| SPECIFIC CARDS / ENTRAP THE MIND | present, magenta | same text and card image, black |
| SPECIFIC CARDS / ENFORCE BALANCE | present | same |
| SPECIFIC CARDS / HEARTSTAB BLAST | present | same |
| SPECIFIC CARDS / CONSUME CARCASS | present | same |
| SPECIFIC CARDS / SOUL-STITCHER | present | same |
| SPECIFIC CARDS / MALWAT CAULDRON | — | **new, magenta** (p7): "Corrected typo from "of" to "or"." Card: Feverish Study "... If you have 2 or less units in your discard pile, discard a card." |
| SPECIFIC CARDS / PRICE OF DEVOTION | — | **new, magenta** (p8): "Clarified that the chosen ally must be defeated to resolve the rest of the spell." Card: "As an ally would suffer lethal damage, choose another ally within 6" to be defeated. If the chosen ally is defeated, prevent the damage that would be dealt to the original target and it recovers 5 health." |
| ATTACHMENT CARDS / ALL STAT ENHANCING ATTACHMENTS | present (10 card images) | same 10 cards, same text |

For reference (not part of the FAQ): this repository's `data/card_database.json` still carries the pre-errata Price of
Devotion text ("... to be defeated. Prevent the damage that would be dealt to the original target, and it recovers 5
health."), while its Malwat Cauldron data already reads "2 or less".

---

## (a) Entries new in December

Full text, grouped by heading. `M` = printed in magenta, `–` = printed in black (not marked as new). A follow-up is listed under its question. Page numbers are December's.

### FAQ: Rulebook

**ACTIONS** (p11)
- M Q: Do extra actions granted by spells or abilities cost AP?
  A: No.

**ACTIVATION** (p11) — new heading
- M Q: Does exhausting a unit through an ability or effect count as activating that unit?
  A: No.
- M Q: Does performing an extra action outside a unit's activation count as activating that unit?
  A: No.
- M Q: Can an exhausted unit perform an extra action granted by a spell or ability?
  A: Yes.

**ALLEGIANCE (GAME MODE)** (p11)
- M Q: Can I deploy a reinforcement nearby an ally owned by my teammate?
  A: No.
- M Q: At the beginning of each action phase, can the team activating first choose which teammate activates first, regardless of the activation order of previous rounds?
  A: Yes.

**ATTACK** (p12)
- M Q: Is extra damage added directly to an attack considered part of that attack's damage?
  A: Yes.
- M Q: If an attacker is defeated before dealing damage, is damage from that attack still dealt?
  A: No.

**CLAIMING RELICS** (p13) — new heading
- M Q: Can a unit claim a relic from a husk within 1" of it if it cannot trace LoE to that husk?
  A: No.

**DEPLOY** (p14)
- M Q: Do units deployed through abilities or spells enter the battlefield refreshed?
  A: Yes, unless otherwise specified.
- M Q: Can I play and equip an item to a unit being deployed during the action phase?
  A: No, unless an effect allows you to do so.
- M Q: Can I swap attachments between units during the action phase?
  A: No, unless an effect allows you to do so.

**DOMINION (GAME MODE)** (p14) — new heading
- M Q: In Dominion, if I defeat an ally I own through a spell or ability I control, do all my opponents gain mastery based on that unit's rank?
  A: Yes.

**EXTRA CHANNELS** (p14) — new heading
- M Q: Does playing a channel spell through an effect that grants an extra channel spell count toward my normal channel spell allowance?
  A: No.
- M Q: Does playing a channel spell from a zone other than my hand inherently allow me to disregard the normal channel spell restrictions?
  A: No.
- M Q: Does an effect that allows me to play an extra spell inherently allow me to disregard timing restrictions written in that spell's effect?
  A: No.

**FORCED MOVEMENT** (p14) — new heading
- M Q: Does pushing or pulling a unit provoke retaliation from enemies engaged with that unit?
  A: No.
- M Q: Can a unit with Flying pass over obstacles while being pushed or pulled?
  A: No.

### FAQ: Cards

**AMBLIS TRANSPOSITION** (p18) — new heading
- M Q: If a unit cannot fit in the position it would occupy after resolving Amblis Transposition, must its owner place it in the nearest possible position where its base can fit?
  A: Yes.

**ANDRAVON** (p19)
- M Q: If an ally you own with the Frailty 2 ability would suffer 3 damage (before applying Frailty), would using Andravon's Protection trigger Divine Retribution?
  A: Yes.
- M Follow-up Question: If the damage is fully prevented, does the unit still suffer the extra damage from Frailty?
  A: No.
- M Q: If I prevent the damage dealt by an ability (such as Overrun), can my unit attack the unit who used the ability?
  A: No.

**ARCANE MIRRORING** (p19) — new heading
- M Q: Can a unit use an action ability through Arcane Mirroring even if that unit does not possess that ability?
  A: Yes.

**CHOICE OF BRUTALITY** (p21) — new heading
- M Q: If I banish an X cost card through Choice of Brutality, is the damage determined by the banished card's cost equal to 0?
  A: Yes.

**CURSE OF LETHARGY** (p21) — new heading
- M Q: Can I play this spell after the activation of the chosen enemy has begun and all effects triggered by its activation have resolved?
  A: No.

**DECREE OF VALCARIS** (p22)
- – Follow-up Question: Can I play another copy of the unit card returned to my hand through Decree of Valcaris?
  (Split out of July's answer to the question above; see B13.)
  A: Yes.
- M Is a unit deployed through Decree of Valcaris refreshed even if the unit returned to my hand through that spell was exhausted?
  A: Yes.

**DREADHEART'S PRESENCE** (p23) — new heading
- M Q: Can I play this spell after the activation of the chosen enemy has begun and all effects triggered by its activation have resolved?
  A: No.

**ECHO OF SARSTAN** (p24)
- M Q: If I play a spell through Echo of Sarstan and the resulting spell defeats the attacker before it deals damage, is the damage from that attack still dealt?
  A: No.
- M Q: If I play a spell through Echo of Sarstan and the resulting spell moves the enemy out of range before it deals damage, is the damage from that attack still dealt?
  A: Yes.

**ENTRAP THE MIND** (p24)
- M Q: When resolving the effect of this spell, can the unit being controlled perform only a single action of up to 2AP or as many as it can while I control it?
  A: As many as it can.
- M Q: While I control an enemy, does that unit cease to be an ally of its owner?
  A: Yes.
- M Q: Can I play an additional Channel from my hand while resolving Entrap the Mind?
  A: No.

**FOR HATE'S SAKE** (p25) — new heading
- M Q: If an enemy declares a charge and For Hate's Sake makes that charge impossible to perform, does the enemy's charge end without being performed?
  A: Yes.
- M Q: Can I play and resolve For Hate's Sake before resolving the enemy Channel spell that triggered it?
  A: Yes.

**GUISE OF THE VIDERE** (p25) — new heading
- M Q: Do effects or abilities that deal extra damage apply to determine Stone's Dominance's effect (such as Wild Strike)?
  A: Yes.
- M Q: Do effects or abilities that deal flat damage to a target apply to determine Stone's Dominance's effect (such as Bombardment)?
  A: No.
- M Q: Does entering a terrain with Hazardous, thus dealing damage to the target, apply to determine Stone's Dominance's effect (such as pushing the target into a Noxious Fleshgardens)?
  A: No.
- M Q: Do effects or abilities that prevent damage apply to determine Stone's Dominance's effect (such as Ward of Valcaris)?
  A: Yes.

**HEARTLOCK** (p26) — new heading
- M Q: Does the extra action granted by Dreadful Command trigger even if the damage-dealing spell is cancelled?
  A: No.
- M Q: Does the extra action granted by Dreadful Command trigger even if the damage from the spell is prevented?
  A: Yes.

**HORRIFIC ARCHERY** (p26) — new heading
- M Q: If a spell allows me to choose a unit without specifying whether it must be an ally or an enemy, can I choose an enemy?
  A: Yes.

**IHRENIV** (p26)
- M Q: Can a unit perform a move or charge that provokes retaliation while resolving Last Wail?
  A: Yes.
- M Follow-up Question: Does damage suffered from retaliation while a unit is resolving Last Wail cause that unit to be defeated a second time?
  A: No.
- M Q: Is the damage dealt by Essence Burst determined by the spell's unmodified cost rather than the amount of echo spent to play it after applying cost modifiers?
  A: Yes.
- M Follow-up Question: Does that mean an X cost spell would have my Essence Burst deal 0 damage?
  A: Yes.

**KAR-MAMOK** (p27) — new heading
- M Q: In a team game, does Mystic Reverberation trigger when my teammate resolves a spell on my Kar-Mamok?
  A: No.

**LANDSHIFT** (p27) — new heading
- M Q: Can I play Landshift outside its specified timing window through effects that allow me to play additional spells, such as Chaotic Impulse, Rippling Potential, or Echo of Sarstan?
  A: No.

**LIENA, WHO DREAMS** (p27) — new heading
- M Q: Does Liastrum Transmuter trigger if an opponent defeats an ally they own through a spell or ability they control, such as Corpse Explosion or Price of Devotion?
  A: No.
- M Q: Can I play a Channel spell through Liastrum Transmuter if I have already played a Channel spell from my hand during the same activation?
  A: Yes.

**NEUTRALIZING WARD** (p27) — new heading
- M Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
  A: No.
- M Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the effects of that spell?
  A: No. (But Malediction tabletop etiquette advises that both players always give some time for their opponents to respond before moving to the next step of a spell or action.)

**NOXIOUS FLESHGARDENS** (p27)
- M Q: If a unit on terrain with Hazardous loses Flying without changing its position, does it immediately suffer damage from Hazardous as a result of losing Flying?
  A: No.

**PACT OF DEMISE** (p27) — new heading
- M Q: Do I need both targets to play the spell and resolve its effect?
  A: Yes.

**REBOUNDING THROW** (p28)
- M Q: Can a unit with [RNG] 0 equipped with an item make an attack against a target within 6" through this spell?
  A: Yes.
- M Follow-up Question: Can a unit with [RNG] - do the same?
  A: No.

**REVERSION** (p28) — new heading
- M Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
  A: No.
- M Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the effects of that spell?
  A: No. (But Malediction tabletop etiquette advises that both players always give some time for their opponents to respond before moving to the next step of a spell or action.)

**RUNEFOLD GAUNTLET** (p29)
- M Q: Can I play this spell after my opponent has declared the target for an effect of a spell?
  A: No.
- M Q: If my opponent started resolving a spell, can I cancel the spell and force them to roll back the effects of that spell?
  A: No. (But Malediction tabletop etiquette advises that both players always give some time for their opponents to respond before moving to the next step of a spell or action.)

**SHIFTING WINDS** (p30)
- M Q: After a ranged attack is redirected through Shifting Winds, can I play another Shifting Winds in response to the declaration of the attack's new target?
  A: Yes.

**SOMBER SURRENDER** (p30) — new heading
- M Q: Is the damage dealt through Somber Surrender determined by the chosen unit's health ([HP] minus total damage suffered) rather than its [HP]?
  A: Yes.

**STORM'S EYE** (p31)
- M Q: Can you activate Relentless Surge at any point of the activation of an ally you own?
  A: No, only as the unit is activated.

**TEMPEST SCEPTER** (p31)
- M Q: Do the extra attacks from this relic's effect trigger after checking if the target of the attack is valid or after resolving the attack against the initial target?
  A: After checking if the target is valid (within [RNG] and LoS).
- M Q: If an effect applies to the next attack made by the unit equipped with the Tempest Scepter (such as dealing extra damage), does it also apply to all extra attacks made through the Scepter's effect?
  A: No, only the first attack.
- M Q: Does resolving multiple ranged attacks through Tempest Scepter provoke retaliation more than once from each engaged enemy?
  A: No.

**TRAMPLE THROUGH** (p32) — new heading
- M Q: When determining which units are passed over during the shift granted by Trample Through, do I consider the entire base of the shifting unit rather than only the traced LoS?
  A: Yes.

**TRIAL OF STONE** (p32)
- M Q: Does damage dealt by other attacks (such as a retaliation) triggered during the resolution of Trial of Stone count toward determining which attack dealt the most damage?
  A: No.
- M Q: Does damage dealt by other spells played during the resolution of Trial of Stone count toward determining which attack dealt the most damage?
  A: No.

**VEILPIERCER** (p32)
- M Q: Can a unit equipped with Veilpiercer ignore other units when tracing LoS for a ranged attack solely because of Veilpiercer's effect?
  A: No.

**WILL OF THE FORGE** (p33)
- M Q: During the deploy phase, can I replace an item equipped to a unit by playing another item if doing so would exceed that unit's item limit?
  A: No.
- M Q: Can I intentionally destroy an equipped item during the deploy phase, without an effect allowing me to do so, to trigger Hammerhaft's Heritage and equip another item?
  A: No.

### FAQ: Abilities

**BERSERK** (p34) — new heading
- M Q: When determining whether a unit meets the health requirement of Berserk, do I use its [HP] after applying modifiers?
  A: Yes.
- M Q: Does a unit with 25 [HP] need to have 12 or 13 remaining health to meet the health requirement of Berserk?
  A: 12

**CATALYST** (p34) — new heading
- M Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
  A: No.
- M Q: Can multiple units use their Catalyst abilities to reduce the cost of the same spell?
  A: Yes.

**CLEAVE** (p34)
- M Q: If multiple effects are triggered by an enemy being defeated (including Cleave), can I choose to resolve Cleave as the last effect?
  A: Yes.
- M Follow-up Question: Can I wait to resolve Cleave at any moment other than upon triggering it, until the end of the activation (such as playing a Channel before resolving Cleave)?
  A: No.

**CLUMSY** (p35)
- M Follow-up Question: If a spell or another ability allows me to deploy a unit that has Clumsy in place of another unit equipped with a relic, and that same spell or ability allows me to equip the deployed unit with all attachments the previous unit had, does the relic become a husk since it can't be equipped?
  A: Yes.
- M Follow-up Question: In which order do I place the unit and the husk?
  A: The unit first, then the husk.

**CONVOKE** (p35) — new heading
- M Q: Does this ability trigger if the unit is banished from the battlefield without being defeated?
  A: No.

**DISRUPTOR** (p36) — new heading
- M Q: If a unit begins its activation within range of a unit with this ability but moves out of range before playing a spell, does the ability still increase the spell's cost?
  A: No.

**DISTRACT** (p36) — new heading
- M Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
  A: No.

**ECHOING** (p36) — new heading
- M Q: Do I gain echo from the unit with the Echoing ability when its unit card is banished from a zone other than the battlefield, such as my hand or discard pile?
  A: Yes.

**EMPOWER SPELL** (p36) — new heading
- M Q: Does this ability increase the damage dealt by spells that make a unit perform an attack (such as Valorous Command)?
  A: No.
- M Q: Does this ability increase the damage dealt by spells that increase the damage of an attack (such as Rites of Might)?
  A: No.

**FRAILTY** (p36) — new heading
- M Q: Does this ability increase the damage suffered from an attack that scores a critical graze?
  A: Yes.

**FLYING** (p36)
- M Q: Can a unit with Flying pass over obstacles while being pushed or pulled?
  A: No.

**MIND DRAIN** (p37) — new heading
- M Q: If a unit activates while engaged with multiple enemies with Mind Drain, does that unit's owner discard 2 cards from their deck for each instance of Mind Drain?
  A: Yes.

**MOCKERY** (p38) — new heading
- M Q: If a unit scores a graze within 6" of two enemies with this ability and triggers both of their respective abilities, does that unit's owner lose a total of 4 echo?
  A: Yes.

**NECROMANCY** (p38)
- M Q: Does Necromancy deploy the unit refreshed or exhausted?
  A: Refreshed.
- M Follow-up Question: Does that mean it can be activated later during the current round?
  A: Yes.

**OVERRUN** (p38) — new heading
- M Q: Does performing the move granted by Overrun provoke retaliation from enemies that were not engaged with the moving unit when the move was declared but were passed over during that move?
  A: No.

**OVERWATCH** (p39)
- M Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
  A: No.
- M Q: If an enemy resolves a move that triggers Overwatch from multiple units, can each of those units perform its Overwatch attack?
  A: Yes.
- M Q: Can a unit trigger Overwatch by moving through the [RNG] of an enemy with Overwatch if it ends that move outside that enemy's [RNG]?
  A: No.

**SPELL STRIKE** (p41)
- M Q: Does a unit benefit from Spell Strike when performing an attack granted by a spell during another unit's activation?
  A: Yes.
- M Q: Does a spell that was played but subsequently cancelled still trigger Spell Strike?
  A: Yes.

**UNLEASH** (p41) — new heading
- M Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such as Dire)?
  A: No.

**WITCHCRAFT** (p42) — new heading
- M Q: Does this ability increase the damage dealt by spells that make a unit perform an attack (such as Valorous Command)?
  A: No.
- M Q: Does this ability increase the damage dealt by spells that increase the damage of an attack (such as Rites of Might)?
  A: No.

### FAQ: Specific interactions

**SPIRIT MASTER + SWARM** (p43) — new heading
- M Q: If a Spirit performing an attack through Spirit Master gains Swarm from the unit using Spirit Master, does it gain the [POW] bonus from Swarm if the defender is not engaged with another ally?
  A: No.

**ENTRAP THE MIND + RING OF TIME** (p44) — new heading
- M Q: While controlling an enemy through Entrap the Mind, can I use Spell Recall from a Ring of Time equipped to that enemy?
  A: Yes.

**ENTRAP THE MIND + CORPSE EXPLOSION** (p44) — new heading
- M Q: Can I choose the enemy controlled through Entrap the Mind as the ally I own required by Corpse Explosion?
  A: No.

**PROTECTION + ECHO OF SARSTAN** (p46) — new heading
- M Q: If I deploy a unit with Protection through a spell played using Echo of Sarstan, can that unit use Protection to absorb the instance of damage that triggered Echo of Sarstan?
  A: Yes.

**CLEAVE + HIT AND RUN** (p47)
- M Follow-up Question: Does resolving one of those abilities prevent the other abilities triggered by that event from resolving because they were not resolved first?
  A: No.

**SPELL IMMUNITY + PRICE OF DEVOTION** (p49) — new heading
- M Q: Can a unit with Spell Immunity choose to ignore Price of Devotion when it would be defeated by that spell?
  A: Yes.
- M Follow-up Question: If a unit chosen to be defeated through Price of Devotion ignores the spell through Spell Immunity, is the damage to the original target still prevented?
  A: No.

**SPELL IMMUNITY + CHOICE OF MALADY** (p49) — new heading
- M Q: If a unit chosen for Choice of Malady ignores the spell through Spell Immunity, can I draw three cards because that unit was not exhausted by the spell?
  A: No.

**CONVOKE + EVERLASTING HEART** (p49) — new heading
- M Q: If a unit with Convoke is defeated while equipped with Everlasting Heart and its Convoke ability resolves, is that unit card still returned to its owner's hand by Everlasting Heart?
  A: Yes.

**CONVOKE + CLUMSY** (p49) — new heading
- M Q: If a unit equipped with a relic is replaced through Convoke by a unit with Clumsy, does the relic become a husk because it cannot be equipped to the new unit?
  A: Yes.
- M Follow-up Question: Is the husk placed on the battlefield before or after deploying the unit with Clumsy through Convoke?
  A: After.

**BACK FOR MORE + CLUMSY** (p49) — new heading
- M Q: If a unit equipped with a relic is replaced through Back for More by a unit with Clumsy, does the relic become a husk because it cannot be equipped to the new unit?
  A: Yes.
- M Follow-up Question: Is the husk placed on the battlefield before or after deploying the unit with Clumsy through Back for More?
  A: After.

**MYSTIC REVERBERATION + CRACKLING TRAP** (p49) — new heading
- M Q: If I play this spell while a unit with the Mystic Reverberation ability (such as Kar-Mamok) is exhausted, can I deal damage to another unit within 6"?
  A: No.

**MYSTIC REVERBERATION + SPELL IMMUNITY** (p50) — new heading
- M Q: Can a spell effect repeated through Mystic Reverberation affect a unit with Spell Immunity if that unit chooses to ignore the spell?
  A: No.

**LIENA, WHO DREAMS + TRIAL OF STONE** (p50) — new heading
- M Q: If defeating an enemy while resolving Trial of Stone triggers Liastrum Transmuter, can I use Liastrum Transmuter to play a spell before or after drawing a card from Trial of Stone's effect?
  A: Before.

**TEMPEST SCEPTER + RELOAD** (p50) — new heading
- M Q: If a unit with Reload equipped with the Tempest Scepter performs a ranged attack, can it resolve a ranged attack against every unit from which LoS was traced?
  A: Yes.

**TEMPEST SCEPTER + PINPOINT** (p50) — new heading
- M Q: Can a unit that already possesses Pinpoint ignore the additional ranged attacks granted by Tempest Scepter by choosing to use its own instance of Pinpoint instead?
  A: No.

**TEMPEST SCEPTER + RECOIL** (p50) — new heading
- M Q: Does each individual ranged attack performed through Tempest Scepter trigger Recoil?
  A: Yes.

**TEMPEST SCEPTER + REPELLED** (p50) — new heading
- M Q: Does each individual ranged attack performed through Tempest Scepter trigger Repelled?
  A: Yes.
- M Q: If Repelled moves the attacker before it has resolved the subsequent ranged attack granted by Tempest Scepter, must that subsequent target still meet the normal [RNG] and LoS requirements?
  A: No.

**HEARTLOCK + CORPSE EXPLOSION** (p50) — new heading
- M Q: Does playing Corpse Explosion trigger Dreadful Command?
  A: Yes.
- M Follow-up Question: Is the ally defeated through Corpse Explosion removed from the battlefield before performing the extra action granted by Dreadful Command?
  A: Yes.

**HEARTLOCK + CONVOKE** (p51) — new heading
- M Q: Can I choose a Fallen ally deployed through Convoke while resolving the spell that triggered Dreadful Command to perform the extra action granted by Dreadful Command?
  A: Yes.

**DEATH THROES + BACK FOR MORE** (p51) — new heading
- M Q: If Death Throes and Back for More are triggered by the same unit's defeat and are controlled by different players, does the player with initiative determine which player's effect resolves first?
  A: Yes.

**KNOCKBACK + SWARM** (p51) — new heading
- M Q: If a unit with Knockback and Swarm pushes the defender out of engagement with all other allies before dealing damage, does the attacker still gain the [POW] bonus from Swarm?
  A: No.

**IHRENIV + ECHO OF SARSTAN** (p51) — new heading
- M Q: If I play a spell through Echo of Sarstan and the resulting Essence Burst defeats the attacker before it deals damage, is the damage from that attack still dealt?
  A: No.

**IHRENIV + LIENA, WHO DREAMS** (p51) — new heading
- M Q: If a unit's defeat triggers both Last Wail and an opponent's Liastrum Transmuter, does the player with initiative determine which player's effect resolves first?
  A: Yes.

**IHRENIV + CLEAVE** (p51) — new heading
- M Q: If a unit with Cleave defeats an enemy while performing an attack granted by Last Wail, can it perform the free attack granted by Cleave?
  A: Yes.

**SOUL SACRIFICE + REGENERATION** (p51) — new heading
- M Q: When a unit with Soul Sacrifice and Regeneration is activated, can I use Soul Sacrifice to play a Swift spell before resolving Regeneration?
  A: Yes.

**DUAL SPELL + RIPPLING POTENTIAL** (p51) — new heading
- M Q: If I play an additional Channel spell through Rippling Potential during the activation of a unit with Dual Spell, can I still play a second Channel spell from my hand through Dual Spell?
  A: Yes.

**DEADLY BARGAIN + UMBERLAND LANTERN** (p52) — new heading
- M Q: Can I play and equip Umberland Lantern to a unit while playing it through Deadly Bargain to meet the spell's Spirit requirement?
  A: No.
- M Q: If the unit banished through Deadly Bargain was equipped with Umberland Lantern, can I play a non-Spirit unit that would only become a Spirit upon equipping that attachment?
  A: No.

**ARK OF LAMENTATION + RUSH OF SALVATION** (p52) — new heading
- M Q: Does Warding Insight trigger when I play Rush of Salvation to have another unit absorb damage from an attack?
  A: No.

**FEIGN OPENING + VENGEANCE AND RETRIBUTION** (p52) — new heading
- M Q: Can a unit equipped with Vengeance and Retribution retaliate in response to a retaliation provoked by its Feign Opening ability?
  A: No.

**PULL + COUNTERATTACK** (p52) — new heading
- M Q: If an enemy with Counterattack is pulled into engagement with the attacker by the attack that scored a hit against it, can that enemy retaliate through Counterattack?
  A: Yes.

**JONRU'S MASTERCRAFT + UNDERTAKER** (p52) — new heading
- M Q: When determining whether a unit can be searched for through Jonru's Mastercraft, do I apply its cost reduction from unit cards in my discard pile?
  A: No.

## (b) Entries changed between July and December

July text first, December text second, then the difference. Texts are joined onto one line; icons as in the transcriptions.

**B1. Rulebook / ATTACHMENTS** (Dec p12; Dec colour: black)
- July: Q: Can I swap the same attachment from one unit to another and then swap it again to another unit on the same deploy phase? A: No, each attachment can only be swapped once each deploy phase.
- December: Q: Can the same attachment be swapped more than once during a single deploy phase? A: No.
- Difference: Question reworded; the answer drops "each attachment can only be swapped once each deploy phase" and is now just "No.". Same ruling.

**B2. Rulebook / ATTACK** (Dec p12; Dec colour: black)
- July: Q: Do I apply [POW] modifiers to a unit on grazes? A: Yes.
- December: Q: Are [POW] applied to the damage dealt by a regular graze? A: Yes.
- Difference: Question reworded (December prints "Are [POW] applied", without "modifiers"). Same answer (Yes).

**B3. Rulebook / ATTACK** (Dec p12; Dec colour: black)
- July: Q: On a critical hit, do I apply [POW] modifiers to a unit's [POW] twice? (once for the hit and once for the graze) A: No.
- December: Q: Are [POW] modifiers applied twice when determining the damage dealt by a critical hit (meaning I add the power both to the hit and graze before adding them)? A: No.
- Difference: Question reworded and the parenthesis now spells out adding the power to both the hit and the graze. Same answer (No).

**B4. Rulebook / ATTACK** (Dec p12; Dec colour: black)
- July: Q: Is a unit required to maintain LoS and [RNG] to its target for the entirety of the ranged attack or only until the target of the ranged attack is declared? A: Only until the target of the ranged attack is declared.
- December: Q: After declaring a valid ranged attack target, must the attacker maintain [RNG] and LoS to that target until the attack is resolved? A: No.
- Difference: July asked whether LoS and [RNG] must be kept "for the entirety of the ranged attack or only until the target ... is declared" (answer: only until declared). December asks whether, after a valid target is declared, the attacker must keep [RNG] and LoS until the attack is resolved (answer: No). Same ruling, question turned round. July printed this block in magenta.

**B5. Rulebook / CARDS** (Dec p13; Dec colour: black)
- July: Q: During the setup phase, if I only have one card in my deck and would be required to draw two cards, do I lose the game? A: Yes.
- December: Q: During the refresh phase, do I lose the game if I am required to draw two cards but have only one card remaining in my deck? A: Yes.
- Difference: The phase named changes: July "During the setup phase", December "During the refresh phase". Same answer (Yes, you lose). The setup-phase wording is no longer printed.

**B6. Rulebook / CHARGE** (Dec p13; Dec colour: black)
- July: Q: When a unit charges, do the models need to end touching bases for the charge to be valid? A: No. The models need to be in reach of a melee attack (and LoE) for the charge to be valid.
- December: Q: Must the bases of the charging unit and its target be touching for the charge to be valid? A: No.
- Difference: Question reworded; the answer drops the sentence "The models need to be in reach of a melee attack (and LoE) for the charge to be valid." Same answer (No).

**B7. Rulebook / RELICS** (Dec p16; Dec colour: black)
- July: Q: Can a unit intentionally not claim a relic even though it is able to? A: No.
- December: Q: Can a unit choose not to claim a relic if all conditions for claiming it during the end phase are met? A: No.
- Difference: July: "intentionally not claim a relic even though it is able to". December names the end phase: "if all conditions for claiming it during the end phase are met". Same answer (No). July printed this block in magenta.

**B8. Rulebook / RETALIATION** (Dec p17; Dec colour: black)
- July: Q: When an engaged unit declares a move, does the unit move before or after the retaliation? A: After.
- December: Q: Does retaliation provoked by a move resolve before the unit changes its position? A: Yes.
- Difference: July: the unit moves after the retaliation. December: retaliation provoked by a move resolves before the unit changes its position (Yes). Same ruling, reworded.

**B9. Cards / ARK OF LAMENTATION** (Dec p19; Dec colour: black)
- July: Q: Do you reveal cards for Ark's Vision before or after you finish resolving the effect that triggered it? A: Before.
- December: Q: Does Ark's Vision resolve before the effect that triggered it has finished resolving?? A: Yes.
- Difference: July: reveal for Ark's Vision before finishing the triggering effect (Before). December: Ark's Vision resolves before the triggering effect has finished resolving (Yes). Same ruling. December prints "??".

**B10. Cards / ASTARIAN PATHWAYS** (Dec p19; Dec colour: black)
- July: Q: If my unit performs a charge starting on this terrain, do I add the terrain's [SPD] bonus before or after doubling the unit's [SPD]? A: Before.
- December: Q: When determining a unit's charge distance, is the [SPD] bonus from Boosting applied before doubling its [SPD]? A: Yes.
- Difference: Reworded around "charge distance" and "Boosting". Same ruling (bonus added before doubling).

**B11. Cards / BOOTS OF CELERITY** (Dec p20; Dec colour: black)
- July: Q: Does a unit equipped with this relic never provoke retaliation (even in non-move actions)? A: Yes.
- December: Q: Does a unit equipped with Boots of Celerity provoke retaliation from actions other than moves? A: No.
- Difference: July: a unit with this relic "never provoke[s] retaliation (even in non-move actions)" (Yes). December asks only about "actions other than moves" (No, they do not provoke). Same ruling for non-move actions; December no longer states "never" in the FAQ (moves are covered by the card itself, which this file does not quote).

**B12. Cards / CATACLISMIC BLAST** (Dec p21; Dec colour: black)
- July: Q: When multiple units suffer damage from this spell, who decides the order in which the damage is dealt to each unit? A: The player who played the spell.
- December: Q: Does the player who played Cataclysmic Blast determine the order in which its damage is dealt to affected units? A: Yes.
- Difference: Reworded; same ruling (the player who played the spell orders the damage).

**B13. Cards / DECREE OF VALCARIS** (Dec p22; Dec colour: black)
- July: Q: Can I deploy the exact same unit card I returned to my hand? A: No. (You may still play another copy of that unit, but not the exact same card.)
- December: Q: Can I play the same unit card that was returned to my hand through Decree of Valcaris? A: No.
- Difference: July had one question whose answer added "(You may still play another copy of that unit, but not the exact same card.)". December splits that into a question (No) and a follow-up ("Can I play another copy...?" Yes), and adds a new magenta question on whether the deployed unit is refreshed. Same ruling.

**B14. Cards / ENFORCE BALANCE** (Dec p24; Dec colour: black)
- July: Q: Does my opponent get to choose which cards they discard? A: Yes.
- December: Q: Does the opponent affected by Enforce Balance choose which cards they discard? A: Yes.
- Difference: Reworded ("the opponent affected by Enforce Balance"). Same answer.

**B15. Cards / ENTRAP THE MIND** (Dec p24; Dec colour: black)
- July: Q: Does the enemy become an ally I own while I control it? A: No, just an ally.
- December: Q: Does an enemy controlled through Entrap the Mind become an ally you own? A: No, just an ally.
- Difference: Reworded ("an enemy controlled through Entrap the Mind ... an ally you own"). Same answer. July printed this block in magenta.

**B16. Cards / NOXIOUS FLESHGARDENS (July: Cards / NOXIOUS FLESHGARDEN)** (Dec p27; Dec colour: black)
- July: Q: If a unit moves (or is pushed/pulled) into/through this terrain, do I apply the damage after the unit's move (or push/pull) is resolved or as soon as the unit touches the terrain? A: After the movement (or push/pull) is resolved.
- December: Q: Is damage from Hazardous dealt after the movement (forced or otherwise) that triggered it is resolved? A: Yes.
- Difference: July: damage applies after the move (or push/pull) is resolved, not as soon as the unit touches the terrain. December: damage from Hazardous is dealt after the movement (forced or otherwise) that triggered it is resolved (Yes). Same ruling; December names the Hazardous ability. Heading spelled FLESHGARDENS (July: FLESHGARDEN).

**B17. Cards / REBOUNDING THROW (July: Abilities / REBOUNDING THROW)** (Dec p28; Dec colour: black)
- July: Q: If a unit performing an attack as the result of this spell is defeated before resolving that attack (such as by suffering retaliation), can I still return the item to my hand? A: No.
- December: Q: If a unit performing an attack as the result of this spell is defeated before resolving that attack (such as by suffering retaliation), can I still return the item to my hand? A: No.
- Difference: Text identical. The heading moved from ABILITIES (July) to CARDS (December). July printed it in magenta.

**B18. Cards / RESONANT GUARD** (Dec p28; Dec colour: black)
- July: Q: When I play this spell, do I gain echo equal to the number of spell cards in my discard pile? Or do I gain echo equal to the exact damage prevented? A: You gain echo equal to the number of spell cards in your discard pile.
- December: Q: Is the echo gained through Resonant Guard equal to the number of spell cards in my discard pile, regardless of the amount of damage prevented? A: Yes.
- Difference: Reworded as a yes/no question; same ruling (echo equals the number of spell cards in your discard pile).

**B19. Cards / RETRIBUTION** (Dec p28; Dec colour: black)
- July: Q: If a unit suffers more damage than its health, does this spell deal to the attacker the full damage inflicted or only their remaining health? A: The full damage inflicted.
- December: Q: If an attack deals more damage than the defender's health ([HP] minus total damage suffered), does Retribution deal damage equal to the full amount of damage suffered? A: Yes.
- Difference: Reworded; December defines health as "[HP] minus total damage suffered". Same ruling (the full damage).

**B20. Cards / RUNEFOLD GAUNTLET** (Dec p29; Dec colour: black)
- July: Q: If a spell is played from the discard by using Runefold Acquisition but is then cancelled, is it banished, or does it stay on the discard pile? A: It stays on the discard pile.
- December: Q: If a spell played through Runefold Acquisition is cancelled by Neutralizing Ward, does it remain in its owner's discard pile? A: Yes.
- Difference: July: a spell played through Runefold Acquisition and then "cancelled" stays on the discard pile. December names the cancelling spell ("cancelled by Neutralizing Ward") and asks whether it remains in its owner's discard pile (Yes). Same ruling, narrower question.

**B21. Cards / SECOND WIND** (Dec p29; Dec colour: partly magenta)
- July: Q: Can I play this spell on the active unit to immediately refresh it? A: Yes.
- December: Q: Can I play this spell on the active unit to refresh it during its own activation? A: Yes.
- Difference: "to immediately refresh it" became "to refresh it during its own activation" (those words magenta). Same answer (Yes).

**B22. Cards / SECOND WIND** (Dec p29; Dec colour: black)
- July: Follow-up question: After that unit spends their 2AP, do they immediately activate again? A: No. After they spend their 2AP, it's your opponent's turn to activate.
- December: Follow-up question: After refreshing the active unit with Second Wind, can I activate that unit again before giving my opponent their next opportunity to activate a unit? A: No.
- Difference: July: after spending its 2AP the unit does not activate again; it is the opponent's turn. December: you cannot activate that unit again before the opponent's next opportunity to activate a unit (No). Same ruling, reworded; not marked magenta.

**B23. Cards / STORM'S EYE** (Dec p31; Dec colour: black)
- July: Q: If a unit charges, does it gain the Knockback ability only during that charge or does it keep it until the end of the activation? A: Only during that charge.
- December: Q: In subsequent actions, does a unit retain the Knockback ability granted by Storm's Eye after resolving the charge that granted it? A: No.
- Difference: July: Knockback only during that charge. December: the unit does not keep Knockback in subsequent actions after the charge (No). Same ruling. July printed this block in magenta.

**B24. Cards / TRIAL OF STONE** (Dec p32; Dec colour: black)
- July: Q: If both units dealt the same amount of damage on their respective attacks, which player draws a card? A: None of them.
- December: Q: If both units' highest-damage attacks dealt the same amount of damage, does either player draw a card? A: No.
- Difference: July: "which player draws a card? None of them." December: "does either player draw a card? No.", and speaks of "highest-damage attacks". Same ruling.

**B25. Cards / WILL OF THE FORGE** (Dec p32; Dec colour: black)
- July: Q: During the deploy phase, if I play multiple items, when do I draw the cards granted by the Hamerhaft's Heritage ability? A: After all cards have been played (meaning, after staging).
- December: Q: During the deploy phase, do I draw cards through Hammerhaft's Heritage only after playing all the cards I wish to deploy? A: Yes.
- Difference: Reworded ("only after playing all the cards I wish to deploy"); July's "(meaning, after staging)" dropped; "Hamerhaft's" corrected to "Hammerhaft's". Same ruling.

**B26. Abilities / FRENZIED** (Dec p37; Dec colour: black)
- July: Follow-up Question: If a unit with Frenzied is able to charge during its activation, can that unit perform a free action from an ability (such as Dash) before charging? A: No
- December: Follow-up Question: If a unit with Frenzied is able to charge during its activation, can that unit perform a free action from an ability (such as Dash) before charging? A: No.
- Difference: Punctuation only: July "A: No", December "A: No.".

**B27. Abilities / PROTECTION** (Dec p39; Dec colour: black)
- July: Q: When an ally suffers damage but is nearby to 2 other allies with Protection, can they both use Protection and split the damage among themselves? A: No, all damage must be absorbed by one single unit.
- December: Q: Can multiple units use Protection to absorb portions of the same instance of damage? A: No, all damage must be absorbed by one single unit.
- Difference: Reworded ("absorb portions of the same instance of damage"). Same answer.

**B28. Abilities / PROTECTION** (Dec p39; Dec colour: black)
- July: Follow-up Question: Can I use Protection with a unit to absorb damage from another unit that has itself used Protection for this activation? A: No. Absorbed damage cannot be absorbed a second time.
- December: Follow-up Question: Can damage already absorbed through Protection be absorbed a second time? A: No.
- Difference: July: a unit cannot absorb damage from another unit that itself used Protection; "Absorbed damage cannot be absorbed a second time." December: "Can damage already absorbed through Protection be absorbed a second time? No." Same ruling.

**B29. Abilities / REFORGE** (Dec p40; Dec colour: black)
- July: Q: Does this ability consider the rank of the unit using this ability or the one equipping the item to determine which item can be played from the discard? A: The unit using this ability.
- December: Q: Does Reforge use the rank of the unit performing the ability to determine which items can be played? A: Yes.
- Difference: Reworded as a yes/no question; same ruling (the rank of the unit using the ability).

**B30. Abilities / SPELL IMMUNITY** (Dec p40; Dec colour: black)
- July: Q: If a spell affects multiple targets but one of them has Spell Immunity, is the spell cancelled? A: No.
- December: Q: If one of several units affected by a spell chooses to ignore it through Spell Immunity, is the entire spell cancelled? A: No.
- Difference: July: "one of them has Spell Immunity". December: "one of several units ... chooses to ignore it through Spell Immunity" and "the entire spell". Same answer (No).

**B31. Abilities / SPELL STRIKE** (Dec p41; Dec colour: black)
- July: Q: If I play more than one spell during an activation, does that mean that a unit with the Spell Strike 1 ability gets more than 1[POW] increase? A: No.
- December: Q: Does playing multiple spells during the same activation increase the [POW] from a single instance of Spell Strike? A: No.
- Difference: Reworded ("increase the [POW] from a single instance of Spell Strike"). Same answer (No).

**B32. Specific Interactions / PRICE OF DEVOTION + DEATH THROES** (Dec p44; Dec colour: black)
- July: Follow-up Question: Does Death Throes trigger before or after the first unit recovers health? A: Before.
- December: Follow-up Question: Does Death Throes resolve before the unit affected by Price of Devotion recovers health? A: Yes.
- Difference: July: Death Throes triggers before the first unit recovers health (Before). December: Death Throes resolves before the unit affected by Price of Devotion recovers health (Yes). Same ruling.

**B33. Specific Interactions / PROTECTION + PERSIST** (Dec p45; Dec colour: black)
- July: Q: If a unit has both Protection and Persist, can that unit absorb more damage than its health because it has Persist? A: No. A unit can only absorb damage up to its health. The remaining damage is still dealt to the original target.
- December: Q: Can a unit with Protection and Persist absorb damage exceeding its current health? A: No.
- Difference: Question shortened; the answer drops "A unit can only absorb damage up to its health. The remaining damage is still dealt to the original target." Same answer (No).

**B34. Specific Interactions / RUNEFOLD GAUNTLET + REVERSION** (Dec p46; Dec colour: black)
- July: Q: If a spell is played from the discard by using Runefold Acquisition, but is then cancelled by the Reversion spell, does that spell go to its owner's hand, or is it banished? A: The spell goes to its owner's hand.
- December: Q: If a spell played through Runefold Acquisition is cancelled by Reversion, is that spell returned to its owner's hand? A: Yes.
- Difference: Reworded as a yes/no question; same ruling (the spell is returned to its owner's hand).

**B35. Specific Interactions / RELENTLESS SURGE (STORM'S EYE) + NOXIOUS FLESHGARDENS** (Dec p46; Dec colour: black)
- July: Q: When a unit activates on a Noxious Fleshgarden but discards a card to activate Relentless Surge and move out of the terrain, does that unit still suffer the damage from the terrain? A: Yes.
- December: Q: When a unit activates on a Noxious Fleshgardens but discards a card to activate Relentless Surge and move out of the terrain, does that unit still suffer the damage from the terrain? A: Yes.
- Difference: Spelling only: "Fleshgarden" became "Fleshgardens".

**B36. Specific Interactions / CLEAVE + KNOCKBACK + NOXIOUS FLESHGARDENS** (Dec p46; Dec colour: black)
- July: Q: If a unit with both Cleave and Knockback attacks an enemy, and that enemy is hit and pushed into a Noxious Fleshgarden. If that enemy is defeated by the damage from the Noxious Fleshgarden, does the attacker gain a free melee attack from its Cleave ability? A: No.
- December: Q: If a unit with both Cleave and Knockback attacks an enemy, and that enemy is hit and pushed into a Noxious Fleshgardens. If that enemy is defeated by the damage from the Noxious Fleshgardens, does the attacker gain a free melee attack from its Cleave ability? A: No.
- Difference: Spelling only: "Fleshgarden" became "Fleshgardens" (twice).

## (c) Entries removed (in July, not printed in December)

- Cards / STORM'S EYE: Q: Can the 3" move granted by the Relentless Surge ability be increased? (Such as by starting the move over the Astarian Pathways terrain). A: No.
  - Not printed in December. In its place the PDF prints the preceding Relentless Surge question and follow-up a second time, then a copy of the SOUL-STITCHER question on Soul Tethering (see the Note in the transcription, p31). It is not marked as removed anywhere; whether the omission is deliberate is not stated.

## (d) Magenta against content

**Printed in magenta but textually identical to July (1):**
- SPECIFIC INTERACTIONS / ONSLAUGHT + HIT AND RUN (p46): the words "or second" are magenta in both July and
  December; the text is unchanged.

**Changed against July but NOT printed in magenta (35 of the 36 changed units):** every entry B1–B36 above except B21
(SECOND WIND, first question, whose changed words are magenta). In addition:
- the removal in (c) is not marked anywhere;
- the heading renames NOXIOUS FLESHGARDEN → NOXIOUS FLESHGARDENS and SOUL STITCHER → SOUL-STITCHER, and the move of
  REBOUNDING THROW from ABILITIES to CARDS, are not marked;
- the DECREE OF VALCARIS follow-up "Can I play another copy of the unit card returned to my hand through Decree of
  Valcaris? A: Yes." is printed in black although it is new as a separate question (its content was in July's answer);
- the errata entries ITEMS and ENTRAP THE MIND, magenta in July, are black in December (same text).

**New in December and printed in magenta:** all other new units (137 of 138).

## (e) Counts

Q/A = one question or follow-up question with its answer. "changed" includes 4 units whose only change is
spelling, punctuation or section (FRENZIED, REBOUNDING THROW, and the two "Fleshgarden(s)" interactions).
REBOUNDING THROW is counted under July's ABILITIES and December's CARDS.

| FAQ section | July Q/A | Dec Q/A | identical | changed | new | printed twice | removed | Dec magenta (whole or part) |
|---|---|---|---|---|---|---|---|---|
| Rulebook | 57 | 75 | 49 | 8 | 18 | 0 | 0 | 18 |
| Cards | 112 | 169 | 95 | 17 | 54 | 3 | 1 | 54 |
| Abilities | 58 | 86 | 51 | 6 | 29 | 0 | 0 | 29 |
| Specific Interactions | 44 | 81 | 39 | 5 | 37 | 0 | 0 | 38 |
| **Total** | 271 | 411 | 234 | 36 | 138 | 3 | 1 | 139 |

Headings in the FAQ part: July 131 (Rulebook 25, Cards 47, Abilities 29, Specific interactions 30), December 196
(Rulebook 30, Cards 65, Abilities 41, Specific interactions 60). Errata: July 8 entries, December 11 (3 new).

---

## What changes for play

One line per ruling (or per heading, where several rulings under one heading go together), pointing to the
December entry. Plain-language summaries; the quoted text in the transcription is the authority.

### Errata
- ERRATA — Action Abilities are defined as abilities that cost AP. (Errata / Rulebook / ACTION ABILITIES, p4)
- ERRATA — Price of Devotion: the damage is prevented and the 5 health recovered only if the chosen ally is actually
  defeated. (Errata / PRICE OF DEVOTION, p8)
- ERRATA — Malwat Cauldron, Feverish Study: "2 or less units" (typo "of" corrected). (Errata / MALWAT CAULDRON, p7)

### Rulebook
- CLARIFICATION — Extra actions granted by spells or abilities cost no AP. (ACTIONS, p11)
- CLARIFICATION — Exhausting a unit through an ability or effect is not activating it; an extra action outside a
  unit's activation is not activating it; an exhausted unit can still perform a granted extra action. (ACTIVATION, p11)
- CLARIFICATION — Allegiance: no reinforcement nearby a teammate's ally; the team activating first picks which
  teammate starts, each action phase. (ALLEGIANCE, p11)
- CLARIFICATION — Extra damage added directly to an attack is part of that attack's damage. (ATTACK, p12)
- CLARIFICATION — If the attacker is defeated before dealing damage, that attack's damage is not dealt. (ATTACK, p12)
- CLARIFICATION — Losing for being unable to draw two cards is now stated for the refresh phase (July said the setup
  phase). (CARDS, p13; B5)
- CLARIFICATION — A unit cannot claim a relic from a husk within 1" if it cannot trace LoE to that husk.
  (CLAIMING RELICS, p13)
- CLARIFICATION — Units deployed by abilities or spells enter refreshed unless stated; during the action phase you
  cannot play and equip an item to a unit being deployed, nor swap attachments, unless an effect allows it.
  (DEPLOY, p14)
- CLARIFICATION — Dominion: defeating your own ally gives every opponent mastery for its rank. (DOMINION, p14)
- CLARIFICATION — A channel played through an "extra channel" effect does not use up your normal channel; playing a
  channel from another zone does not lift the channel restrictions; an "extra spell" effect does not lift the
  spell's own timing. (EXTRA CHANNELS, p14)
- CLARIFICATION — Pushing or pulling never provokes retaliation; Flying does not let a pushed or pulled unit pass over
  obstacles. (FORCED MOVEMENT, p14; also FLYING, p36)
- CLARIFICATION — The relic-claim obligation is tied to the end-phase claiming conditions. (RELICS, p16; B7)

### Cards
- CLARIFICATION — Amblis Transposition: a unit that cannot fit goes to the nearest position where its base fits.
  (AMBLIS TRANSPOSITION, p18)
- CLARIFICATION — Andravon: with Frailty 2 and 3 incoming damage, Andravon's Protection fully prevents it, Divine
  Retribution triggers and Frailty adds nothing; preventing an ability's damage (e.g. Overrun) does not let you attack
  its user. (ANDRAVON, p19)
- CLARIFICATION — Arcane Mirroring can use an action ability the unit does not have. (ARCANE MIRRORING, p19)
- CLARIFICATION — Choice of Brutality: an X-cost card counts as cost 0. (CHOICE OF BRUTALITY, p21)
- CLARIFICATION — Curse of Lethargy and Dreadheart's Presence cannot be played once the chosen enemy's activation has
  begun and its activation triggers have resolved. (CURSE OF LETHARGY, p21; DREADHEART'S PRESENCE, p23)
- CLARIFICATION — Decree of Valcaris deploys the unit refreshed even if the returned unit was exhausted.
  (DECREE OF VALCARIS, p22)
- CLARIFICATION — Echo of Sarstan: a spell that defeats the attacker before damage stops the damage; one that only
  moves the enemy out of range does not. (ECHO OF SARSTAN, p24)
- CLARIFICATION — Entrap the Mind: the controlled unit may take as many actions as it can within the 2AP; it stops
  being an ally of its owner while controlled; no extra Channel from hand during it. (ENTRAP THE MIND, pp24–25)
- CLARIFICATION — For Hate's Sake: a declared charge it makes impossible ends unperformed; it can resolve before the
  enemy Channel that triggered it. (FOR HATE'S SAKE, p25)
- CLARIFICATION — Stone's Dominance counts extra damage and prevented damage, but not flat damage (e.g. Bombardment)
  or Hazardous terrain damage. (GUISE OF THE VIDERE, pp25–26)
- CLARIFICATION — Dreadful Command: no extra action if the damage spell is cancelled; the extra action still happens if
  its damage is prevented. (HEARTLOCK, p26)
- CLARIFICATION — "Choose a unit" without ally/enemy allows an enemy. (HORRIFIC ARCHERY, p26)
- CLARIFICATION — Last Wail: the unit may move or charge and provoke retaliation; that retaliation cannot defeat it a
  second time. Essence Burst uses the spell's printed cost (X = 0). (IHRENIV, p26)
- CLARIFICATION — Kar-Mamok's Mystic Reverberation does not trigger on a teammate's spell. (KAR-MAMOK, p27)
- CLARIFICATION — Landshift cannot be played outside its window through Chaotic Impulse, Rippling Potential or Echo of
  Sarstan. (LANDSHIFT, p27)
- CLARIFICATION — Liastrum Transmuter does not trigger when an opponent defeats their own ally; it can play a Channel
  after a Channel from hand. (LIENA, WHO DREAMS, p27)
- CLARIFICATION — Neutralizing Ward, Reversion and Runefold Gauntlet cannot be played after the opponent declared the
  target of a spell's effect, and cannot roll back a spell already resolving. (NEUTRALIZING WARD, p27; REVERSION,
  p28; RUNEFOLD GAUNTLET, p29)
- CLARIFICATION — Losing Flying while standing on Hazardous terrain does not deal Hazardous damage.
  (NOXIOUS FLESHGARDENS, p27)
- CLARIFICATION — Pact of Demise needs both targets. (PACT OF DEMISE, p27)
- CLARIFICATION — Rebounding Throw: a [RNG] 0 unit can attack within 6"; a [RNG] - unit cannot. (REBOUNDING THROW, p28)
- CLARIFICATION — A second Shifting Winds can answer the declaration of the redirected attack's new target.
  (SHIFTING WINDS, p30)
- CLARIFICATION — Somber Surrender uses the unit's current health, not its [HP]. (SOMBER SURRENDER, p30)
- CLARIFICATION — Relentless Surge only as the unit is activated. July's "the 3" move cannot be increased" is no
  longer printed. (STORM'S EYE, p31; section (c))
- CLARIFICATION — Tempest Scepter: the extra attacks follow the target-validity check; "next attack" effects apply to
  the first attack only; one retaliation per engaged enemy in total. (TEMPEST SCEPTER, p31)
- CLARIFICATION — Trample Through: the whole base counts for units passed over. (TRAMPLE THROUGH, p32)
- CLARIFICATION — Trial of Stone: damage from other attacks (e.g. retaliation) or other spells during it does not
  count. (TRIAL OF STONE, p32)
- CLARIFICATION — Veilpiercer does not let LoS ignore other units. (VEILPIERCER, p32)
- CLARIFICATION — Will of the Forge: no replacing an item beyond the item limit in the deploy phase; no destroying an
  item at will in the deploy phase to trigger Hammerhaft's Heritage. (WILL OF THE FORGE, p33)

### Abilities
- CLARIFICATION — Berserk uses the modified [HP]; at 25 [HP] the threshold is 12. (BERSERK, p34)
- CLARIFICATION — Exhausting a unit through Catalyst, Distract, Overwatch or Unleash is not an activation (no Dire and
  the like); several Catalysts can reduce one spell. (CATALYST, p34; DISTRACT, p36; OVERWATCH, p39; UNLEASH, p41)
- CLARIFICATION — Cleave may be resolved last among effects triggered by the same defeat, but not postponed (e.g. no
  Channel first). (CLEAVE, p34)
- CLARIFICATION — Clumsy replacement: a relic the new unit cannot equip becomes a husk; place the unit first, then the
  husk. (CLUMSY, p35)
- CLARIFICATION — Convoke does not trigger on banishment without defeat. (CONVOKE, p35)
- CLARIFICATION — Disruptor stops raising the cost once the unit has moved out of range before casting. (DISRUPTOR, p36)
- CLARIFICATION — Echoing also pays when the card is banished from hand or discard pile. (ECHOING, p36)
- CLARIFICATION — Empower Spell and Witchcraft do not add to spell-granted attacks or to spells that boost an attack.
  (EMPOWER SPELL, p36; WITCHCRAFT, p42)
- CLARIFICATION — Frailty applies to critical grazes. (FRAILTY, p36)
- CLARIFICATION — Mind Drain stacks per instance; two Mockery sources cost 4 echo. (MIND DRAIN, p37; MOCKERY, p38)
- CLARIFICATION — Necromancy deploys refreshed; the unit can activate later that round. (NECROMANCY, p38)
- CLARIFICATION — Overrun's move does not provoke retaliation from enemies passed over that were not engaged when the
  move was declared. (OVERRUN, p38)
- CLARIFICATION — Overwatch: several units may each attack the same move; passing through [RNG] but ending outside it
  does not trigger. (OVERWATCH, p39)
- CLARIFICATION — Spell Strike applies to spell-granted attacks in another unit's activation, and counts cancelled
  spells. (SPELL STRIKE, p41)

### Specific interactions
- CLARIFICATION — Spirit Master + Swarm: no Swarm bonus unless the defender is engaged with another ally. (p43)
- CLARIFICATION — Entrap the Mind: you may use Spell Recall from the controlled enemy's Ring of Time; the controlled
  enemy is not "an ally I own" for Corpse Explosion. (p44)
- CLARIFICATION — Protection + Echo of Sarstan: a unit deployed through Echo can absorb the damage that triggered it.
  (p46)
- CLARIFICATION — Cleave + Hit and Run: resolving one does not stop the other. (p47)
- CLARIFICATION — Spell Immunity can ignore Price of Devotion (then the original damage is not prevented) and Choice of
  Malady (then no draw); a Mystic Reverberation repeat cannot affect a unit that ignores the spell. (pp49–50)
- CLARIFICATION — Convoke + Everlasting Heart: the card still returns to hand. Convoke / Back for More + Clumsy: the
  relic becomes a husk, placed after the new unit. (p49)
- CLARIFICATION — Mystic Reverberation + Crackling Trap: no extra damage to another unit within 6" while the
  Mystic Reverberation unit is exhausted. (p49)
- CLARIFICATION — Liena + Trial of Stone: the Liastrum Transmuter spell comes before Trial of Stone's draw. (p50)
- CLARIFICATION — Tempest Scepter with Reload attacks every unit LoS was traced through; Pinpoint cannot opt out of
  the extra attacks; each extra attack triggers Recoil and Repelled; after Repelled the later targets need not meet
  [RNG] and LoS again. (p50)
- CLARIFICATION — Heartlock: Corpse Explosion triggers Dreadful Command, and the defeated ally is removed first; a
  Fallen deployed by Convoke during the spell may take the extra action. (pp50–51)
- CLARIFICATION — Death Throes + Back for More, and Last Wail + an opponent's Liastrum Transmuter: the player with
  initiative orders the two players' effects. (p51)
- CLARIFICATION — Knockback + Swarm: pushing the defender out of engagement before damage loses the Swarm bonus. (p51)
- CLARIFICATION — Essence Burst through Echo of Sarstan that defeats the attacker stops the attack's damage; Cleave
  works on a Last Wail attack. (p51)
- CLARIFICATION — Soul Sacrifice can pay for a swift before Regeneration resolves; Rippling Potential does not use up
  Dual Spell. (p51)
- CLARIFICATION — Deadly Bargain: Umberland Lantern cannot be used to meet the Spirit requirement either way. (p52)
- CLARIFICATION — Warding Insight does not trigger from Rush of Salvation's absorb. (p52)
- CLARIFICATION — Vengeance and Retribution cannot retaliate against a Feign Opening retaliation. (p52)
- CLARIFICATION — An enemy pulled into engagement by the hit can still Counterattack. (p52)
- CLARIFICATION — Jonru's Mastercraft ignores Undertaker's cost reduction when checking what can be searched. (p52)

---

## Bearing on recent engine rulings

Answered from the December text only. Quotes are verbatim (line breaks joined); `M` = printed in magenta (new),
`–` = black (carried over or reworded). No judgement on the engine is made here.

### (i) An attacker defeated before its attack's damage is dealt

December now states the general case:
- M (FAQ / Rulebook / ATTACK, p12) "Q: If an attacker is defeated before dealing damage, is damage from that attack
  still dealt?" — "A: No."
- M (ATTACK, p12) "Q: Is extra damage added directly to an attack considered part of that attack's damage?" — "A: Yes."
- M (ECHO OF SARSTAN, p24) "Q: If I play a spell through Echo of Sarstan and the resulting spell defeats the attacker
  before it deals damage, is the damage from that attack still dealt?" — "A: No."
- M (ECHO OF SARSTAN, p24) "Q: If I play a spell through Echo of Sarstan and the resulting spell moves the enemy out of
  range before it deals damage, is the damage from that attack still dealt?" — "A: Yes."
- M (IHRENIV + ECHO OF SARSTAN, p51) "Q: If I play a spell through Echo of Sarstan and the resulting Essence Burst
  defeats the attacker before it deals damage, is the damage from that attack still dealt?" — "A: No."

Carried over from July unchanged:
- – (WILL OF THE FORGE, p33) "Q: If a unit is equipped with an item that grants an effect that increases [HP] has that
  item destroyed by the Caldera's Fist ability, decreasing its health to 0 or less, is the unit defeated?" — "A: Yes."
  "Follow-up Question: If this unit is attacking, since it was defeated, does it deal damage?" — "A: No."
- – (REBOUNDING THROW, p28; in July under ABILITIES) "Q: If a unit performing an attack as the result of this spell is
  defeated before resolving that attack (such as by suffering retaliation), can I still return the item to my hand?"
  — "A: No."
- – (WILL OF THE FORGE + REBOUNDING THROW, p46) "Q: If I play Rebounding Throw, can I destroy the item with the
  Caldera's Fist ability?" — "A: Yes." "Follow-up Question: If I do destroy the item, does it return to my hand?" —
  "A: No."
- – (FANG OF THE DAMNED, p25) "Q: If a unit is defeated by suffering damage from this relic, can it still perform the
  free attack?" — "A: No."

**Bombardment's splash.** December says nothing about the splash when the attacker is defeated. The only Bombardment
entries are:
- M (GUISE OF THE VIDERE, p26) "Q: Do effects or abilities that deal flat damage to a target apply to determine Stone's
  Dominance's effect (such as Bombardment)?" — "A: No."
- – (BOMBARDMENT + PULL, p43) "Q: If a unit with Pull performs the Bombardment action and scores a hit, does its owner
  choose in which order both abilities resolve?" — "A: Yes."

**Wards / prevention cast against damage that is then not dealt.** No entry addresses a prevention spell played
against an attack whose damage is then not dealt. The nearest December entries on prevention:
- – (ARK OF LAMENTATION, p19) "Q: If a spell I play prevents/cancels/redirects damage from an attack, do I look at the
  top card of my deck because of the Warding Insight ability?" — "A: Yes."
- M (ARK OF LAMENTATION + RUSH OF SALVATION, p52) "Q: Does Warding Insight trigger when I play Rush of Salvation to have
  another unit absorb damage from an attack?" — "A: No."
- M (HEARTLOCK, p26) "Q: Does the extra action granted by Dreadful Command trigger even if the damage-dealing spell is
  cancelled?" — "A: No." / "Q: Does the extra action granted by Dreadful Command trigger even if the damage from the
  spell is prevented?" — "A: Yes."
- M (GUISE OF THE VIDERE, p26) "Q: Do effects or abilities that prevent damage apply to determine Stone's Dominance's
  effect (such as Ward of Valcaris)?" — "A: Yes."
- M (ANDRAVON, p19) "Q: If I prevent the damage dealt by an ability (such as Overrun), can my unit attack the unit who
  used the ability?" — "A: No."
- M (ANDRAVON, p19) "Q: If an ally you own with the Frailty 2 ability would suffer 3 damage (before applying Frailty),
  would using Andravon's Protection trigger Divine Retribution?" — "A: Yes." "Follow-up Question: If the damage is
  fully prevented, does the unit still suffer the extra damage from Frailty?" — "A: No."

**Trial of Stone.** New:
- M (TRIAL OF STONE, p32) "Q: Does damage dealt by other attacks (such as a retaliation) triggered during the
  resolution of Trial of Stone count toward determining which attack dealt the most damage?" — "A: No."
- M (TRIAL OF STONE, p32) "Q: Does damage dealt by other spells played during the resolution of Trial of Stone count
  toward determining which attack dealt the most damage?" — "A: No."
- M (LIENA, WHO DREAMS + TRIAL OF STONE, p50) "Q: If defeating an enemy while resolving Trial of Stone triggers
  Liastrum Transmuter, can I use Liastrum Transmuter to play a spell before or after drawing a card from Trial of
  Stone's effect?" — "A: Before."
Carried over (reworded, B24): "Q: If both units' highest-damage attacks dealt the same amount of damage, does either
player draw a card?" — "A: No." Nothing on an attacker defeated during Trial of Stone.

**Last Wail.** New:
- M (IHRENIV, p26) "Q: Can a unit perform a move or charge that provokes retaliation while resolving Last Wail?" —
  "A: Yes." "Follow-up Question: Does damage suffered from retaliation while a unit is resolving Last Wail cause that
  unit to be defeated a second time?" — "A: No."
- M (IHRENIV + LIENA, WHO DREAMS, p51) "Q: If a unit's defeat triggers both Last Wail and an opponent's Liastrum
  Transmuter, does the player with initiative determine which player's effect resolves first?" — "A: Yes."
- M (IHRENIV + CLEAVE, p51) "Q: If a unit with Cleave defeats an enemy while performing an attack granted by Last Wail,
  can it perform the free attack granted by Cleave?" — "A: Yes."
Carried over: – (IHRENIV, p26) "Q: When a Spirit I own is defeated, can it perform an ability that costs AP through its
Last Wail action?" — "A: Yes."

**Removal without defeat.** New:
- M (CONVOKE, p35) "Q: Does this ability trigger if the unit is banished from the battlefield without being defeated?"
  — "A: No."
- M (ECHOING, p36) "Q: Do I gain echo from the unit with the Echoing ability when its unit card is banished from a zone
  other than the battlefield, such as my hand or discard pile?" — "A: Yes."
- M (HEARTLOCK + CORPSE EXPLOSION, p50) "Follow-up Question: Is the ally defeated through Corpse Explosion removed from
  the battlefield before performing the extra action granted by Dreadful Command?" — "A: Yes."
Carried over: MASTERY (p15) "Q: Does banishing units without defeating them or banishing attachments without
destroying them give mastery to the opponent?" — "A: No."; "Q: If a unit/attachment returns from the battlefield to a
player's hand, does it give mastery to the opponent?" — "A: No."; DEMANIFEST (p23) "Q: If a unit is returned to a
player's hand by this spell, is it defeated?" — "A: No."; PERSIST (p39) "Q: If a unit with this ability would be
defeated without suffering lethal damage (such as with the Corpse Explosion spell), can it exhaust to stay on the
battlefield?" — "A: No."

### (ii) Warding Insight when Ark's Vision draws the looked-at card

December has nothing on that combination. The ARK OF LAMENTATION entries are July's, one reworded (B9):
- – (p19) "Q: Does Ark's Vision resolve before the effect that triggered it has finished resolving??" — "A: Yes."
  "Follow-up question: Does that mean I can then place it at the bottom of the deck afterward?" — "A: Yes."
- – (p19) "Q: If a spell I play prevents/cancels/redirects damage from an attack, do I look at the top card of my deck
  because of the Warding Insight ability?" — "A: Yes."
- – (p19) "Q: Can I reveal a card from the top of my deck that had already been previously revealed?" — "A: Yes."
New: M (ARK OF LAMENTATION + RUSH OF SALVATION, p52) "Q: Does Warding Insight trigger when I play Rush of Salvation to
have another unit absorb damage from an attack?" — "A: No."

### (iii) Is a Spirit Seeker "a Spirit ally you own" for Last Wail?

December does not say. No entry mentions a Seeker in connection with Last Wail or Spirits. The only Last Wail
entries are those quoted under (i); the one on who may use it is "Q: When a Spirit I own is defeated, can it perform an
ability that costs AP through its Last Wail action?" — "A: Yes." (IHRENIV, p26, carried over). Related, on "ally you
own": M (ENTRAP THE MIND + CORPSE EXPLOSION, p44) "Q: Can I choose the enemy controlled through Entrap the Mind as the
ally I own required by Corpse Explosion?" — "A: No."; – (ENTRAP THE MIND, p24) "Q: Does an enemy controlled through
Entrap the Mind become an ally you own?" — "A: No, just an ally."

### (iv) Heal targeting itself

Unchanged from July: – (HEAL, p37) "Q: Can a unit with this ability target itself?" — "A: Yes." Nothing new.

### (v) Which attacks are "declared" / open reaction windows (free attacks, Overwatch, retaliation)

December has no general statement of which attacks are declared or which open reaction windows. Entries that touch
declaration, timing or reactions:
- – (ATTACK, p12, reworded B4) "Q: After declaring a valid ranged attack target, must the attacker maintain [RNG] and
  LoS to that target until the attack is resolved?" — "A: No."
- – (CHARGE, p13) "Q: Is a unit required to maintain LoS to its target for the entirety of the charge movement or only
  until the target of the charge is declared?" — "A: Only until the target of the charge is declared."
- M (SHIFTING WINDS, p30) "Q: After a ranged attack is redirected through Shifting Winds, can I play another Shifting
  Winds in response to the declaration of the attack's new target?" — "A: Yes."
- M (FOR HATE'S SAKE, p25) "Q: If an enemy declares a charge and For Hate's Sake makes that charge impossible to
  perform, does the enemy's charge end without being performed?" — "A: Yes." / "Q: Can I play and resolve For Hate's
  Sake before resolving the enemy Channel spell that triggered it?" — "A: Yes."
- M (NEUTRALIZING WARD p27, REVERSION p28, RUNEFOLD GAUNTLET p29, same text under each) "Q: Can I play this spell after
  my opponent has declared the target for an effect of a spell?" — "A: No." / "Q: If my opponent started resolving a
  spell, can I cancel the spell and force them to roll back the effects of that spell?" — "A: No. (But Malediction
  tabletop etiquette advises that both players always give some time for their opponents to respond before moving to
  the next step of a spell or action.)"
- – (ECHO OF SARSTAN, p23) "Q: If a unit would suffer damage from an ability or effect that triggers from an attack
  (such as Recoil), may I play Echo of Sarstan in response to that damage?" — "A: No."
- Overwatch, carried over: – (p39) "Q: If an enemy performs a charge against a unit with this ability, does this unit
  perform its Overwatch attack before the charging unit performs its charge attack?" — "A: Yes."; "Q: If a unit with
  this ability is engaged with an enemy and another enemy triggers Overwatch by resolving a move within [RNG] of this
  unit, but not engaging with it, would performing its Overwatch attack provoke retaliation from the engaged enemy?"
  — "A: Yes."
- Overwatch, new: M (p39) "Q: If I exhaust a unit with this ability, does it trigger effects for being activated (such
  as Dire)?" — "A: No."; "Q: If an enemy resolves a move that triggers Overwatch from multiple units, can each of
  those units perform its Overwatch attack?" — "A: Yes."; "Q: Can a unit trigger Overwatch by moving through the [RNG]
  of an enemy with Overwatch if it ends that move outside that enemy's [RNG]?" — "A: No."
- Retaliation, new: M (FORCED MOVEMENT, p14) "Q: Does pushing or pulling a unit provoke retaliation from enemies
  engaged with that unit?" — "A: No."; M (OVERRUN, p38) "Q: Does performing the move granted by Overrun provoke
  retaliation from enemies that were not engaged with the moving unit when the move was declared but were passed over
  during that move?" — "A: No."; M (TEMPEST SCEPTER, p31) "Q: Does resolving multiple ranged attacks through Tempest
  Scepter provoke retaliation more than once from each engaged enemy?" — "A: No."; M (FEIGN OPENING + VENGEANCE AND
  RETRIBUTION, p52) "Q: Can a unit equipped with Vengeance and Retribution retaliate in response to a retaliation
  provoked by its Feign Opening ability?" — "A: No."; M (PULL + COUNTERATTACK, p52) "Q: If an enemy with Counterattack
  is pulled into engagement with the attacker by the attack that scored a hit against it, can that enemy retaliate
  through Counterattack?" — "A: Yes."
- Retaliation, reworded (B8): – (RETALIATION, p17) "Q: Does retaliation provoked by a move resolve before the unit
  changes its position?" — "A: Yes."
- Free attacks, new: M (CLEAVE, p34) "Q: If multiple effects are triggered by an enemy being defeated (including
  Cleave), can I choose to resolve Cleave as the last effect?" — "A: Yes." "Follow-up Question: Can I wait to resolve
  Cleave at any moment other than upon triggering it, until the end of the activation (such as playing a Channel before
  resolving Cleave)?" — "A: No."; M (TEMPEST SCEPTER, p31) "Q: Do the extra attacks from this relic's effect trigger
  after checking if the target of the attack is valid or after resolving the attack against the initial target?" —
  "A: After checking if the target is valid (within [RNG] and LoS)."; "Q: If an effect applies to the next attack made
  by the unit equipped with the Tempest Scepter (such as dealing extra damage), does it also apply to all extra attacks
  made through the Scepter's effect?" — "A: No, only the first attack."; M (TEMPEST SCEPTER + RECOIL / + REPELLED,
  p50) "Q: Does each individual ranged attack performed through Tempest Scepter trigger Recoil?" — "A: Yes." / "...
  trigger Repelled?" — "A: Yes."
- The word "free hit" does not occur in December.

### (vi) Destroyed items and mastery

Nothing new on mastery for destroyed items; the existing entries are all carried over:
- – (Errata / Rulebook / ITEMS, p4) "In this version of the rules (July 2026), destroying items does not grant mastery.
  Since this rule changed by being removed from the rulebook, the Game Design team found it important to clarify the
  rule's removal in the FAQ." (December still says "July 2026" here.)
- – (ITEMS, p15) "Q: If an item equipped to one of my units is destroyed without that unit being defeated, does my
  opponent gain mastery?" — "A: No."
- – (SHATTER, p30) "Q: If my opponent destroys an item equipped to one of my units, does my opponent gain mastery?" —
  "A: No."
- – (WILL OF THE FORGE, p33) "Q: If I destroy my own item, does my opponent gain mastery?" — "A: No."
New on destroying items (not mastery): M (WILL OF THE FORGE, p33) "Q: During the deploy phase, can I replace an item
equipped to a unit by playing another item if doing so would exceed that unit's item limit?" — "A: No." / "Q: Can I
intentionally destroy an equipped item during the deploy phase, without an effect allowing me to do so, to trigger
Hammerhaft's Heritage and equip another item?" — "A: No."
In'Gor is named once, unchanged from July: – (EFFIGY OF CHAOS, p24) "Q: If a unit is defeated within 6" of a unit
with Death's Whisper (such as In'Gor), do I resolve this ability before or after resolving Chaotic Impulse?" —
"A: Before." December does not say which Seeker's legacy Will of the Forge is.

### (vii) Nar'Tak Bluebane, Mad Jonru, Kar-Mamok, Liena

- **Nar'Tak Bluebane:** not mentioned anywhere in December.
- **Mad Jonru:** M (Errata / MALWAT CAULDRON, p7) "Corrected typo from "of" to "or"." — card image: "Legacy • Mad Jonru,
  Starving Maw ... Feverish Study: During the refresh phase, draw an extra card. If you have 2 or less units in your
  discard pile, discard a card. Salvage the Flesh: During the action phase, whenever you banish one or more cards, an
  ally you own recovers 2 health." M (JONRU'S MASTERCRAFT + UNDERTAKER, p52) "Q: When determining whether a unit can be
  searched for through Jonru's Mastercraft, do I apply its cost reduction from unit cards in my discard pile?" —
  "A: No."
- **Kar-Mamok:** M (KAR-MAMOK, p27) "Q: In a team game, does Mystic Reverberation trigger when my teammate resolves a
  spell on my Kar-Mamok?" — "A: No." M (MYSTIC REVERBERATION + CRACKLING TRAP, p49) "Q: If I play this spell while a
  unit with the Mystic Reverberation ability (such as Kar-Mamok) is exhausted, can I deal damage to another unit
  within 6"?" — "A: No." M (MYSTIC REVERBERATION + SPELL IMMUNITY, p50) "Q: Can a spell effect repeated through Mystic
  Reverberation affect a unit with Spell Immunity if that unit chooses to ignore the spell?" — "A: No."
- **Liena:** M (LIENA, WHO DREAMS, p27) "Q: Does Liastrum Transmuter trigger if an opponent defeats an ally they own
  through a spell or ability they control, such as Corpse Explosion or Price of Devotion?" — "A: No." / "Q: Can I play
  a Channel spell through Liastrum Transmuter if I have already played a Channel spell from my hand during the same
  activation?" — "A: Yes." Plus LIENA, WHO DREAMS + TRIAL OF STONE (p50) and IHRENIV + LIENA, WHO DREAMS (p51), quoted
  under (i).
