"""Agent bridge: write DECKS.md, a short guide per Seeker deck, from the card data (data/card_database.json:
card text, stats, skills) and the effect tags (data/card_effect_tags.json: the standard decks, tags).

    python scripts/agent_bridge/decks.py

It also writes STRATEGY.json, the per-Seeker strategy notes (STRATEGY below; read by core.py).

The card text is quoted, never paraphrased into new behaviour; a card without text is marked "(no text in the
data: read the card)". Round 13 (review10b N15): no tag-derived "when" hints any more (advice); a fact from a card's
text where one matters.
"""

from __future__ import annotations

import json
from collections import Counter
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
TAGS = json.loads((ROOT / "data" / "card_effect_tags.json").read_text(encoding="utf-8"))
DB = {c["name"]: c for c in json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]}
SKILLS = json.loads((ROOT / "data" / "skill_taxonomy.json").read_text(encoding="utf-8"))
# round 16: the notes that only restated the skill text are gone (Wild Strike, Sweep, Battle Cry, Heal, Teleport,
# Reforge, Overrun). When an AP skill pays, in one line (a coaching note; the skill text and `odds` / `combos`
# decide each case)
AP_WHEN = {
    "Smite": "instead of a plain melee attack when its +2 ACC / +5 damage turns a likely graze into a kill "
    "(compare: odds <unit> <target> with Smite)",
    # S292 ring fix (G17): melee reach is 1" with line of effect, not base contact; 2 AP, so no paid move first
    "Onslaught": 'against a wounded enemy or a carrier already in melee reach (1"): 2 AP, so no paid move first '
    "(odds ... with Onslaught)",
    "Focused Blast": "for a long shot (+6 RNG) at a carrier or a wounded unit out of normal range",
    "Fervor": "when spare echo turns the hit into a kill",
    "Pray": 'when two or more allies stand within 6" and the echo will be spent this round or next',
    "Necromancy": "to replay a basic Fallen unit for free next to a husk or a fight",
    "Overwhelm": "to exhaust an enemy of its rank before it activates",
    "Curse": 'with three or more enemies within 6" before they cast',
    "Spell Focus": "the activation you cast an expensive channel",
    "Soul Tithe": "when echo now is worth the health of an ally out of danger",
    "Relocate": 'to jump 12" onto a husk or out of a trap',
    "Spirit Master": "to give a Spirit this unit's attack profile",
    "Feign Opening": "against an enemy whose retaliation is weak: its damage becomes your bonus",
    "Spell Recall": "to replay the best basic / elite spell in any discard pile for free",
    "Swap Spellbound": "to move a Spellbound ally onto a husk or out of reach",
}

GOOD_AT = {
    "damage_direct": "direct damage from spells",
    "damage_area": "area damage",
    "attack_buff": "boosting attacks",
    "defence_buff": "protecting allies",
    "heal": "healing",
    "free_action": "extra actions for allies",
    "free_move": "extra movement",
    "reposition_own": "moving its own units around",
    "reposition_enemy": "pushing / pulling enemies",
    "control_enemy": "controlling enemy units",
    "hex_debuff": "weakening enemies",
    "card_advantage": "drawing cards",
    "echo_advantage": "gaining echo",
    "summon": "putting extra units on the board",
    "objective": "husks and relics",
    "counter": "punishing enemy plays",
    "ranged_trait": "ranged units",
    "mobility_trait": "fast or flying units",
    "retaliation_trait": "units that hit back",
}
# round 12c (review9b N15): the "play it early, while the echo is spare" hints of card_advantage / echo_advantage are
# gone (advice, and wrong for Hunter's Sense, which shortens the deck clock); a card fact from its text where one
# matters
CARD_FACT = {
    "Barter": "it gives nothing unless you return an item in play of the same rank or higher",
    "Spell Plunder": "it does nothing while no opponent's discard pile holds a basic or elite spell",
    # round 15 (review12b B20(7)): one card off moves the short Refresh only past the clock's "after N extra draws"
    "Hunter's Sense": "it takes one card off your deck, as a draw does; the menu's DECK line says whether that moves "
    "your short Refresh",
}
# an AP skill's fact in place of a "When:" hint
AP_FACT = {
    "Call Spellbound": "it takes one card off your deck (the deck clock)",
}


# A card whose text hides a requirement: the fact, from its card text and the engine's target slots
# (lua/effects/spells.lua)
SPELL_FACT = {
    "Rebounding Throw": "the spell IS the attack: an ally with a non-relic item throws it at an enemy within 6 inches "
    "in line of sight, whatever its RNG (0 included: owner ruling 2026-12-06), unless its RNG is printed '-'; the item "
    "then returns to your hand",
}

# Combos per deck, written from the card text (data/card_database.json, SKILL_DB in lua/cards.lua) and the rules
# (docs/reference/game_rules.md). "(unverified)" marks what the text does not settle. S292 ring fix: each section of
# DECKS.md stays under 3,500 characters (the handbook reply's cap); facts added there are sourced in the comments.
# S344 (the owner, 2026-12-27: no squeezing text to a size limit): the section cap is 4,000 (test_s292_text,
# test_s292_fixround) for Jonru's deck clock line; the handbook reply's cap is unchanged.
COMBOS = {
    "auric": [
        "Feral Gauntlets (2) on a Twinblades Skirmisher or Battlemaster, then Onslaught (2 AP): three melee attacks, "
        "the second hit on one enemy adds Rend 3.",
        # Caldera's Fist text ("choose one: 2 extra damage, or 2 fewer", either while attacking or attacked); FAQ WILL
        # OF THE FORGE: one item per instance, after hit / graze is known; an HP item destroyed can defeat the unit
        "Item loop: Caldera's Fist destroys one item of your ally that attacks or is attacked: +2 or -2 to that "
        "attack (the item's bonus goes too; an HP item can defeat it); Hammerhaft's Heritage refunds the item's cost in "
        'echo; Reforge (2 AP, provokes retaliation) plays it again free on an ally within 6", and Hammerhaft '
        "draws a card for playing it.",
        "Call to Arms (2) plays the first item revealed free. Valorous Command (2): an ally attacks, an exhausted one "
        "too.",
        # FAQ WILL OF THE FORGE + REBOUNDING THROW: a destroyed item does not return
        "Rebounding Throw (2): the item comes back to hand (not if Caldera's Fist destroyed it), and Hammerhaft draws "
        "again when you play it.",
        # rules 7.1; Man-at-Arms "This unit can equip an extra item" (Auric, Astaris Battlemaster)
        "Barter, Call to Arms, Valorous Command and Rebounding Throw are all channels: one per activation. Man-at-Arms "
        "(Auric, Astaris Battlemaster): two items and a relic.",
        # S279 (faults7 gap 32): Hammerhaft's Heritage "Whenever you play an item, you may draw a card"; Call to Arms
        # reveals until an item and shuffles the rest back (one card off the deck when an item is found)
        "Deck clock: each Hammerhaft draw and the item Call to Arms finds take a card off your deck: Auric can run "
        "short first, and the side short first loses.",
    ],
    "griza": [
        # Soul Sacrifice text; spells need no roll or range (rules 7.3)
        "Soul Sacrifice: in Griza's activation pay any spell's cost, a swift's too, with her health instead of echo, "
        "even at 0 echo, while her health stays above the cost; the health spent leaves her in reach of no-roll damage.",
        'Spirit Master (Griza, 1 AP): another Spirit ally within 6" (Tragedy of Greed, Tragedy of the Wronged, Epher, '
        "or any Umberland Lantern bearer) attacks in melee with Griza's ACC 4, POW 5/3 and abilities: the target "
        "already in its melee reach by Griza's abilities (not its own Reach); an extra action: the Spirit still "
        "activates.",
        "Essence Burst (Ihreniv): allies healed by a spell you play deal that spell's cost to an enemy engaged with "
        "one of them: Somber Surrender (3, swift: hurt one ally, heal another); Dilemma of Fate (3) heals only if "
        "the opponent chooses its heal (an opponent chooses its effect).",
        "Pact of Demise (2): your non-Seeker ally and an enemy of its rank or lower engaged with it are both "
        "defeated, each defeat scored as usual (you gain the enemy's cost, the enemy your ally's; a relic carrier's "
        "owner loses 10 and its husk stays where it stood): a cheap unit traded for a dearer one of its rank.",
        "Last Wail: a Spirit ally about to be removed first takes ONE action of up to 2 AP: an attack, a move, a charge "
        "or a shift (a skill of up to 2 AP too); it ends after that action.",
    ],
    "ingor": [
        # F27: the active unit's defeat ends the activation at once (decisions.md:1200, Combat.process_defeat hands
        # off), so no quiet point follows it and the quickened Ravenous Swarm is never offered
        'Gift of Flesh (1) on a Cursehost Boar standing among enemies: Death Throes 3 hits every unit within 3" (yours '
        "too), the enemy gains 1, you gain 1 echo. If the Boar was NOT the active unit, Ravenous Swarm then gains "
        "Quicken (3: 4 to an enemy, 2 to an ally; offered at the quiet point right after the defeat, which wakes you; "
        "not your one channel); on the active unit the activation ends at once and no quiet point follows. The Boar "
        "entering your discard triggers Chaotic Impulse (reveal; a spell may be played, echo paid; a revealed "
        "non-spell is discarded from your deck, one card off your deck clock).",
        # FAQ SPELL IMMUNITY + RAVENOUS SWARM
        "Ravenous Swarm's 2 may go to an ally with Spell Immunity: if it ignores the spell, the 4 still hits.",
        'Heartstab Blast (2): choose an ally inside the enemy group: 3 to every unit within 1" of it (not the ally, '
        'your units included), pushed 2".',
        'Cataclysmic Blast (4): 5 to all units within 3" of a point, yours included.',
        "Adrenaline Rush (3): any ally, also one already activated, takes a 1 AP action (an attack, Wild Strike).",
        "Essence Binder 3 (In'Gor, Soulwhisperer): +3 echo per enemy defeated in their activation.",
        # round 16 (review13c G12: this deck's ways to break a husk denial and its activation-damage unit were missing)
        'Husk deniers: Heartstab Blast pushes them 2"; Entrap the Mind (6) takes a non-Seeker enemy (an exhausted one '
        "too) for up to 2 AP of its own actions: walk it off the husk or into Hazardous terrain.",
        "Bloodfeast Raptor (8): Dire 3 (each enemy engaged with it suffers 3 as it activates) and Hit and Run (a free "
        "move after it defeats an enemy, a Dire defeat too). Chaotic Bargain (2): odd, discard and draw (Cursed "
        "Resolve +2 echo); even, draw two.",
    ],
    # Mad Jonru stage 13 (2026-12-09): the rulings of docs/decisions.md, "Mad Jonru deck stages 0-2" to "11-12".
    # S292 ring fix: cut to fit the 3,500-character section (Collector, Whispers and Lobotomy's details went: the
    # cards' texts and the prompts say them)
    "jonru": [
        # S292 fix round: Graft's own text is in the AP skills list above; only what it does not say stays here
        "Banish engine: Necrophage (as Jonru activates: banish a unit card from any discard, gain its abilities) and "
        "Graft (an exhausted ally too). ACC, POW or RNG make an attack, SPD a move, replacing the printed value "
        "(modifiers still apply); never DEF or HP. A Seeker card is not a unit card.",
        # Feverish Study text: "During the refresh phase, draw an extra card. If you have 2 or less units in your
        # discard pile, discard a card."
        "Malwat Cauldron (legacy): Feverish Study draws 3 each Refresh; with 2 or fewer units in your discard after "
        "the draws, discard one. Salvage the Flesh: an action-phase banish heals an ally 2.",
        # Mind Drain 2 / Unnerve 2 texts (the handbook says an enemy mill moves the deck clock)
        "Mill: as an enemy engaged with a Corpseleech activates, its owner discards its top 2 (2 echo lost if a spell "
        "is among them); a graze (not a hit, not a critical graze) scored against a Tormented Head bearer discards "
        "the attacker's owner's top 2.",
        # S292 fix round (R_text: the trimming lost these extra channels and casts): Transmuter (Experiment 2,
        # Alekia), Reclaim Spell (Epitaph Librarian) texts; Chimer Fleshgrafter's Essence Binder 2 left out (size)
        "Kills: Experiment 2's kill (attack or ability, not a spell) draws a card once per activation and allows "
        "an extra channel; Epitaph Librarian's kill in its activation casts a basic / elite spell from the victim's "
        "owner's discard (echo paid, outside the channel limit, then banished).",
        # S292 fix round (T4): Expropriate's text: "banish a card of its rank from your discard pile. If you do,
        # cancel that spell"
        "Expropriate (5, swift) answers an opponent's spell (it cannot answer your own spell): banish a card of that "
        "spell's rank from your discard (none: no cancel) to cancel it; you may replay it free, a channel "
        "as an extra channel. A reaction-only swift is cancelled but not replayed.",
        # S292 fix round: Preserved Atrocity's Drained (a printed skill on its unit line) went for the lines above
        "Jonru's Mastercraft (3): your chosen ally (a Seeker may be chosen, first or other) and other allies within "
        '3" are defeated (the enemy scores each); a unit from your deck costing up to their total cost deploys '
        "free in its place. Hidden: a prompt before a cast is committed never names the card. "
        "Preserved Atrocity (6) deploys exhausted (Drained).",
        "Whispers from the Epitaph (3): keep one of your top X (X: your discard), or the enemy discards one of X "
        "it shows.",
        # S342 / S344 (step 12 R27, r000p2 / r001p2: the guides never said Feverish Study makes Jonru the side that
        # must score; the owner, 2026-12-27: the line goes in whole, the section cap is raised instead of cutting it).
        # Feverish Study "During the refresh phase, draw an extra card"; the recorded clock (planeval12 game 009):
        # Jonru short at the R9 Refresh, a 2-a-Refresh opponent at R13; HANDBOOK.md: a player who alone cannot draw
        # at a Refresh loses
        "Deck clock: Feverish Study draws 3 each Refresh, against 2 for most Seekers, so a 30-card Jonru deck comes "
        "up short at the R9 Refresh where a 2-a-Refresh opponent lasts to R13 (no other draws counted). A player who "
        "alone cannot draw at a Refresh loses, whatever the mastery: Jonru is the side that must score (40 and ahead) "
        "before then, and an opponent can win by staying out of reach.",
    ],
    "liena": [
        "Fevered Surge (legacy): your non-Seeker units have Spell Strike 1, so cast a channel before they attack "
        "(+1 POW this activation).",
        "Liastrum Transmuter: once per activation, after you defeat an enemy, play a spell for 2 less echo.",
        "Spell damage: Woe-Caster Shaman's Witchcraft (+1, +2 at half health) or Seal of the Nexi's Empower Spell "
        "(+1) adds to each unit your spell damages in that unit's activation; Seal's Spell Focus (1 AP) cuts the next "
        "spell by 1 echo. Trample Through (3) cast then deals 3 (+1) to each unit its shifting ally passes over.",
        # spec/s73_mystic_reverberation_spec.lua C2a-C2d: both are class "rewalk" and repeat
        "Mystic Reverberation: while Kar-Mamok is exhausted, a basic / elite spell affecting it may be repeated on "
        'another unit within 6" (Trial of Stone and Trample Through on Kar-Mamok repeat too, in the engine).',
        # Shielded 2: "While this unit is refreshed"; Single Minded text + FAQ SINGLE MINDED (no charge, no shift)
        "Kar-Mamok's Shielded 2 works only while he is refreshed. Uncaged Experiment has Single Minded: in its "
        "activation only moves or only attacks (never both), plus one free action of that kind; no charge, no shift "
        "(FAQ).",
        # S292 fix round (owner, 2026-12-24: "if it doesn't say for free then you pay"): the deploy pays its echo
        "Nariev: Call Spellbound (2 AP) fetches a Spellbound unit (Uncaged Experiment, Arcane Sentinel) and deploys "
        'it within 6" for its printed echo (offered only when you can pay; otherwise it goes to your hand); Swap '
        'Spellbound swaps places with one within 10".',
    ],
    "londriel": [
        # Ark's Vision: "If it is a spell, draw that card"
        "Look-and-draw engine: Rewrite Destiny (2) looks at the top two cards, so Ark's Vision reveals one: a spell is "
        "drawn (one card off your deck), anything else stays on top and gives 2 echo. Warding Insight: each spell of "
        "yours that prevents or cancels (Neutralizing Ward (3, swift), Reversion (3, swift), Resonant Guard) looks at the top card, which "
        "triggers Ark's Vision again.",
        "Spell Strike (Warden's Lancer, Conclave Artillerist, Virtahn Battlecaster): +1 POW after you played a spell "
        "this activation; Liastrum Stride (1) moves the unit without retaliation and turns it on.",
        "Resonant Guard (3, swift): prevents and pays echo equal to the spells in your discard; it grows late.",
        "Death Undone (2, swift): a unit defeated this activation returns to hand (the enemy keeps the mastery, "
        "gained at the defeat: rules 11). The engine offers it only at the quiet point right after your unit's defeat, "
        "in the same activation (proactive_swift_window): that window always wakes you.",
        # S279: "Valcarist Priest: Pray (1 AP) up to 3 echo, Heal 2." dropped: the guide's AP skill lines say both
    ],
    "morrida": [
        "Necromancy (Morrida, 2 AP, provokes retaliation): play a basic Fallen unit (Umberland Shade, Stitched Corpse, "
        "Deadeye Archer, Dead-at-Arms) from your discard nearby for free; cheap losses come back.",
        "Call the Fallen: each enemy you defeat may fetch a basic / elite Fallen unit from your deck to hand (one card "
        "off your deck clock). Soul Tethering: once per "
        "activation discard a basic Fallen unit from hand to give a basic Fallen ally one of its skills (Shade's "
        "Flying or Phasing, Archer's Persist).",
        "Swarm: Stitched Corpse +2 POW, Dead-at-Arms +1 against an enemy engaged with another of your units: engage "
        "with one, hit with the next.",
        "Writhing Pain (2): Frailty 2 for this activation, +2 on every damage instance; follow with several attacks.",
        'Telekinesis (3): place a unit within 5" ignoring obstacles: an enemy off a husk or yours beside it; an '
        "enemy that has not activated this round then acts from where you put it.",
        'Curse 4 (1 AP, provokes retaliation): the enemy loses 1 echo per enemy within 6" of Morrida, up to 4.',
    ],
    # S292 ring fix: cut to fit the 3,500-character section (Demand Spell has its AP skill line; Warana and Speak no
    # Evil are key cards with their texts)
    "nartak": [
        "Spell tax: Disruptor (Nar'Tak 4, Intemerate Charm 3; two different bearers add up, the Charm on Nar'Tak "
        "himself is still 4) raises every spell an opponent plays in the bearer's activation or that of an enemy "
        "within 3 inches of it. Then Striga Hunter's Spellbreaker (a hit cancels the spell) and Bloodboil (once per "
        "enemy activation, never in yours: discard a card, an ally attacks the active enemy in melee).",
        "Stone's Dominance: once per activation an attack dealing 5+ gains 1 echo, 8+ may draw a card. Big hits: Anga "
        "Ravager's Rend 4 (Relentless: its damage cannot be prevented, absorbed or reduced, but Persist and Diehard "
        "still apply), Warana (+2), Break the Striga (+X, X = spells in the defender's owner's discard pile when it "
        "resolves).",
        "Triumph Over Weakness (3): defeat an ally (your Seeker too; the opponent scores it) and deploy from hand a "
        "unit costing up to its cost + 3 in its place, free and refreshed; it takes the attachments it had that it is "
        "able to equip.",
        "For Hate's Sake (3): an ally attacks; after an opponent's channel this activation it is Quicken and may "
        "attack or charge the active enemy. Hunter's Scenthound (Spotter): allies charge and shoot through units at "
        'enemies within 6" of it; the Scenthound needs line of effect to that enemy, and husks and walls still block.',
    ],
    "polinore": [
        # rules 7.3: spells need line of sight or range only when they say so
        "Polinore's turn: a ranged attack (1 AP, RNG 12, Pinpoint through units); on a hit Liastrum Discharge (3) "
        "deals 4, +1 Empower Spell = 5; Dual Spell then plays a second channel from hand, Twin Flames (2) for 3 + 3. "
        "Five echo, up to 11 spell damage; neither spell needs range or line of sight.",
        "Conclave Scholar has Empower Spell too: cast damage spells in its activation; Essence Binder 2 echo per kill.",
        "Runefold Acquisition: replay a basic / elite spell from the discard (Liastrum Discharge, Twin Flames, "
        "Liastrum Stride) for +1 echo, then it is banished; Molech's Augury then reveals the top card and draws it if "
        "it is a spell (a non-spell kept on top is revealed again by the next Augury). `runefold <card>` names any "
        "card the pick offers.",
        "Momentum Weaver: Knockback 5 on any hit, Pull 5 on a ranged hit: push an enemy off a husk or pull a carrier "
        "into your guns.",
        "Demanifest (6): an enemy carrier returns to hand: no mastery for you, but it loses 10 and leaves a husk.",
    ],
    "sigrith": [
        # Smite 2 AP (skill_taxonomy) + 2 AP per activation (rules 6.1); FAQ ANDRAVON: Divine Retribution, no Smite
        "Smite (Sigrith, 2 AP): melee attack, +2 ACC, +5 damage, the +5 also on a graze (rules 6.3); 2 AP, so only "
        "when she starts her activation in melee reach or after a free move. Cast Rites of Might (2) first: +X more, "
        "X = your engaged units when it resolves (Sigrith counts).",
        # legacy texts; FAQ ANDRAVON (one card per instance; no Retribution after an absorb or a Resistance reduction)
        "Andravon's Protection: discard a card to prevent up to 3 of one instance. Divine Retribution lets that ally "
        # S292 fix round (T8): FAQ ANDRAVON "an ability that costs AP to perform an attack (such as Smite)? No";
        # FAQ ANDRAVON + PHASING: a graze on a Phasing unit counts
        "attack the attacker only when an enemy attack's damage is FULLY prevented: a hit of 3 or less by a discard, "
        "a bigger one by Ward of Valcaris, up to 5, or Shield of Andravos, up to 10, a graze on a Phasing ally; never "
        "after an absorb or a Resistance reduction. The Retribution attack is a plain attack, never Smite (FAQ).",
        "Answer the Call (2 + the unit's cost): a unit deploys next to an engaged ally mid-round and enters refreshed, "
        "so it activates this round.",
        "Great Shield (1) on a Knight of Astaris: Shield Wall 2 (+2 DEF to nearby allies) and Defense +1; Aura of "
        'Fortitude (+1 DEF within 6") stacks with it (different names, rules 5).',
        # Battle Cry text + RANK_ORDER (lua/config.lua:194); Herald of Salvation card skills
        'Warfront Commander, elite: Battle Cry (1 AP): a basic or elite ally within 6" attacks or moves, an exhausted '
        'one too; never Herald or Sigrith. Herald of Salvation: Protection 3, Flying; its defeat heals allies within 3" '
        "by 5 (Martyr's Blessing).",
    ],
    "thundersteps": [
        # S303 (triage item 6): the two cases as the card's bullets give them; the push sits in the second bullet
        # (ruling R3.1); a critical graze is a graze for the first (FAQ July 2026 p24); Devastate: "extra damage on
        # critical hits"
        "Charge with Thundersteps: cast Thunderous Devastation (4) before the charge (no channel between its move and "
        "attack). A hit becomes a critical hit: POW 7 + 3, +2 Brutal Charge, +3 Devastate = 15 by rules 6.3 (the "
        "engine adds Devastate to the converted crit), and a push up to the damage dealt. A graze (a critical graze "
        "too) only becomes a hit: 7 + 2 = 9, no Devastate (critical hits only), no push.",
        "Unstoppable Rush (4): an ally takes ONE action of up to 2 AP, often a charge (also a move, a shift, an attack or "
        "a skill of up to 2 AP; a charge or a shift costs the whole 2 AP and the grant ends after the action); "
        "Adrenaline Rush (3) a 1 AP one: a second hit for Muq'Tovor's Rend 5 or a Cabra Mauler Wild Strike.",
        # rules 7.1: one channel per activation (all three are channels)
        "Thunderous Devastation, Unstoppable Rush and Adrenaline Rush are channels: one per activation.",
        "Storm's Eye (legacy) has two skills. Relentless Surge: when you activate a unit, discard a card to move it up "
        'to 3" (into a charge line; it still takes Hazardous damage for starting there, FAQ p34). Brutal Charge: '
        '"While performing a charge, allies you own get +2 POW and gain Knockback Level 5 skill" (every charge).',
        "Consume Carcass (2): after a unit card hit a discard this activation it is Quicken, offered at the quiet "
        "point right after (that window wakes you); banish a unit card from any discard to heal 3.",
        # S279: its "Pray (1 AP) up to 3 echo" dropped: the guide's AP skill line says it
        "Primal Totem: Rally: calls reinforcements while engaged. It has no SPD: it never moves, so a way it closes "
        "stays closed.",
    ],
    "vorendal": [
        # Dreadful Command text; one pick per spell (effects/legacies.lua dreadful_command); Fallen = card subtypes
        "Dreadful Command (Heartlock): in your own activations each damage-dealing spell you play lets ONE "
        "non-Seeker Fallen ally (the active one too) attack or move after it, each ally once per activation. Fallen: "
        "Stitched Corpse, Deadeye Archer, Dead-at-Arms, Duskwood Prowler; not Disciples or Sestinar. Forced March (2: "
        "2 damage, +3 SPD to the unit hit) on an enemy, then a Fallen ally attacks it.",
        # Corpse Explosion text; FAQ PERSIST (no Persist against a defeat without damage)
        "Corpse Explosion (2): your ally is defeated (the enemy gains its cost; Persist cannot save it) and every other "
        'unit within 3" takes 3; best on a Stitched Corpse (2) inside the enemy group.',
        # Undying Will "Fallen allies you own gain Persist" (Vorendal is Fallen); Persist exhausts; decisions.md:583
        "Undying Will: your Fallen units have Persist, Vorendal too. It exhausts the unit, so only a refreshed one can "
        "use it and it loses its activation this round. Decline it and Price of Devotion can be offered: another ally "
        'within 6" of the target is defeated (the enemy gains its cost).',
        "Death's Call (5): 3 to every non-Fallen unit, a card per kill (your Disciples and Sestinar are hit; Spell "
        "Immunity may ignore it).",
        "Ambush (Shadow Shroud, Duskwood Prowler, Sestinar): +POW against refreshed enemies; strike before they "
        "activate; an Ambush unit may deploy anywhere wholly inside Concealing terrain (Deathshroud Mire), engaged "
        "too (FAQ p18). Dark Bindings (2) exhausts a basic enemy before it acts.",
    ],
}


# The strategy layer per Seeker (owner-approved, 2026-12-19): information to weigh, never orders. `card` is the round
# card (shown once at the start of every round, after that reply's facts; its last sentence names the command that
# gives the full notes), `guide` the full notes `handbook <seeker>` adds after the deck guide (one entry per line, ""
# a blank line), `when` the per-Seeker hints core.py adds for this Seeker (core.HINTS, group "seeker"; docs/dev/agent_hints.md). Written
# to STRATEGY.json (main), never into DECKS.md. A Seeker with no entry gets no strategy text at all.
STRATEGY = {
    "griza": {
        # wins first (the lines that decide her games), then what beats her (owner, 2026-12-19)
        "card": "GRIZA, notes to weigh, not orders. Relics decide her games. Her lines: "
        'Spirit Master through a Spirit already in melee within 6" (1 AP, so twice; the Spirit takes the retaliation); '
        "a heal on a wounded engaged ally makes Essence Burst deal the spell's cost; Pact of Demise trades a unit for "
        "an engaged enemy carrier, and a dying Spirit acts once (Last Wail). What beats her: no-roll damage on a "
        "wounded carrier or Griza. Full notes: `handbook griza`.",
        "guide": [
            "How this deck wins and loses (from 336 community games and our own test games; information to weigh, "
            "not orders: play the position in front of you)",
            "",
            "How her wins usually go (her strongest lines first):",
            # Movement.is_within (APSkills.spirit_proxy_ok) is distance AND line of effect (rulebook p11)
            "- Spirit Master is the deck's main damage: Griza's ACC 4 and POW 5/3 through a Spirit that is already in "
            'melee with the target, within 6" of her with line of effect. It costs 1 AP, so twice in one activation, '
            "and Griza herself stays out of the fight. The Spirits are the Tragedies, Epher, and any unit carrying "
            "Umberland Lantern. A Spirit sent in first, with Griza activating after it, is what makes it available; so "
            "does a cheap Spirit deployed engaged with the target (a unit may be deployed engaged with an enemy).",
            # rules 6.7 Extra Actions: "Do not interfere with normal activation. Can be performed even if the unit is
            # exhausted."; the Spirit Master resolver never exhausts the proxy (effects/skills.lua 1982-2200)
            "- The Spirit's attack for Spirit Master is an extra action: the Spirit may be already exhausted (after its "
            "own activation, or a charge), and one not yet activated is not used up: it can still activate this "
            "round.",
            # EffectRegistry's Spirit Master swap (effects/registry.lua 298-330) and APSkills.spirit_master_pair_check
            # (effects/skills.lua 470-475): the attack uses the master's abilities (Reach included), not the Spirit's
            "- A Spirit Master attack uses Griza's abilities, not the Spirit's: a Spirit's own Reach or other skills "
            "do not count for it. The Spirit makes the attack, so a Counterattack or Riposte answers the Spirit, not "
            "Griza (FAQ, Spirit Master).",
            # effects/legacies.lua 7767 / 7820: no offer while another Last Wail action is live (Legacies._last_wail_active)
            "- Last Wail gives a defeated Spirit one more action of up to 2 AP (a charge counts), whatever defeated "
            "it, except a Spirit defeated during another Spirit's Last Wail action: that one gets none. A Spirit beside a wounded enemy carrier is a threat even when it is about to die.",
            # Soul Sacrifice: "During this unit's activation, whenever you play a spell" (a swift is a spell;
            # effects/spells_swift.lua 3007 pays swifts with it)
            "- In Griza's own activation a spell, a swift included, can be paid with her health (Soul Sacrifice), "
            "which leaves the echo for swifts in the enemy's turn. Outside her activation it cannot.",
            # Combat.recover_health (combat.lua 2367-2406): an ally that recovers nothing (full health) is not listed in
            # the cast's healed_ids, which Essence Burst reads (effects/legacies.lua 404-416)
            "- Essence Burst only does damage when the healed ally is engaged with an enemy at that moment. With "
            "Dilemma of Fate the opponent picks the effect. Its heal triggers Essence Burst only when the engaged "
            "ally actually recovers health: an ally at full health recovers nothing and triggers nothing.",
            # Somber Surrender: a swift with no timing, offered in your own unit's action menu and at the quiet points
            # of the enemy's activations (effects/spells_swift.lua 5014-5019, R28-e; seen in the menus of the test
            # games); slots: an ally you own takes 1 to its health, ANOTHER ally recovers that much (effects/spells.lua
            # 653-686); Essence Burst reads the allies that recovered (combat.lua 2367-2406) and engaged enemies
            # (effects/legacies.lua 404-438), damage = the printed cost 3 (effects/spells.lua 12915, ruling E1)
            "- Somber Surrender (3, swift) is offered in your own unit's action menu and at the quiet points of the "
            "enemy's activations. It needs two allies you own: one takes damage (1 up to its health), another recovers "
            "that much. When that other ally is wounded and engaged with an enemy, Essence Burst deals 3 to an enemy "
            "engaged with it.",
            # Pact of Demise: "Defeat a non-Seeker ally you own and an enemy of the same rank or lower that are engaged
            # with each other" (card text); both through Combat.process_defeat (effects/spells.lua 7067-7069), seen in
            # b3a_s8 / b3p_s8: each defeat scores as usual; a carrier's owner -10 and a husk (rules 11, Losing Relics)
            "- Pact of Demise (2) defeats your non-Seeker unit and an engaged enemy of its rank or lower, each defeat "
            "scored as usual: you gain the enemy's cost and the enemy gains your ally's. A relic carrier on either "
            "side costs its owner 10 (its mastery stops at 0) and leaves a husk, which either side may claim. On a "
            "Spirit, Last Wail gives it its one action first.",
            # spec 2.5: the setup bid's mechanism only (rules 3: the winner chooses the corner or round-1 initiative)
            "- Two claims in round 1 come from units placed near the husks; the setup-bid winner picks the corner or "
            "round-1 initiative and hands the other to the opponent.",
            "- Several cheap units out in round 1 rather than one or two dear ones: a side with five units out takes "
            "the husks the other cannot reach.",
            "",
            "What the results say:",
            "- Players win 44% with Griza. A win averages 2.5 relics, a loss 1.3: relics decide her games more than "
            "kills do.",
            "- She does best against slow melee decks (54-62%) and worst against decks that damage from range or with "
            "spells and take objectives fast (31-33%).",
            "",
            "How her losses usually go:",
            "- A relic carrier dies: minus 10, and a husk appears there that either side can claim. It has happened in the last "
            "round of games she was leading.",
            "- All echo spent on units, none left for Rush of Salvation or Somber Surrender when the enemy acts.",
            "- Units fed into a fight one at a time against a group.",
            "- Somber Surrender's damage to your own unit leaves that unit in reach of a small damage effect.",
            "",
            "What beats this deck (by effect; `deck enemy` and the ENEMY DISCARD line show whether the enemy has it "
            "and how many are still to come):",
            "- Damage that needs no attack roll (damage spells, damage skills, area damage): her DEF 16 and a carrier "
            "standing at the back do not stop it. Against it, health matters more than distance, and a wounded "
            "carrier is in reach wherever it stands.",
            "- Casting again from a discard pile: a damage spell already used is not gone if the enemy can replay it. "
            "The DISCARD REUSE line names such effects and what they reach now.",
            "- Prevention and absorbing: a cancelled or absorbed Spirit Master attack still cost the AP. `deck enemy` "
            "lists the enemy's cancels still to come.",
            "- Healing on the enemy's side undoes chip damage: several small hits on different units achieve less "
            "than a kill.",
            '- Outranging: a deck that shoots at 8" or more hits Spirits on their way in. Terrain that blocks line '
            "of effect and arriving together shorten that.",
            "- Wide cheap deployment: more bodies than you take more husks. Claims are counted at the end of the "
            "round, so a late contest matters as much as an early claim.",
            "- Pulls, pushes and swaps: a carrier moved out of its group, or onto hazardous ground, is alone when the "
            "next attacker activates.",
            "",
            "Reading the piles:",
            '- A card in the enemy\'s discard is out of its hand and deck, so "still to come" drops; a banished card '
            "is gone for good.",
            "- If a DISCARD REUSE effect is live, the discard is a second hand for that effect: read which cards it "
            "reaches, and whether banishing follows the reuse.",
            "- Your own discard feeds Deadly Bargain (a unit returns to hand) and is public to the enemy too.",
            # FAQ July 2026 (Mastery): banishing a unit without defeating it gives the opponent no mastery
            "- Deadly Bargain banishes the ally: a banished unit is not defeated, so its cost goes to nobody. On an "
            "ally that would die anyway, that is mastery the enemy does not get.",
            "",
            "Card facts that cost games:",
            "- An attachment can only go on a unit that is being deployed or is unengaged. Umberland Lantern and Tear "
            "of Gold drawn late have no legal bearer in a melee.",
            # templates.lua 4729 (an exhausted holder cannot) and 4738-4744 (Movement.is_within 1": distance and LoE)
            "- Distract exhausts the unit that uses it: one that has not activated yet this round loses its "
            'activation. Only a unit not yet exhausted can use it, for itself or an ally nearby (within 1" with '
            "line of effect).",
            "- Echo of Sarstan plays the spell it finds at once and free, a channel included, even in the enemy's "
            "turn. A spell with no legal target at that moment stays in hand.",
            "- Deadly Bargain's Spirit costs its echo. A relic on the banished ally passes to the Spirit deployed in "
            "its place; with no Spirit deployed, the relic is lost with 10 mastery and a husk.",
            # Combat.offer_before_defeat (combat.lua 28-35) runs Last Wail before anything of the defeat; the husk is
            # placed at unit.position when the relic is lost (Combat.lose_relic_on_defeat, combat.lua 2799-2810)
            "- A relic carrier's husk appears where the carrier is when it is removed, so after a Last Wail move or "
            "charge it lies where that action ended.",
            # skill texts (data/skill_taxonomy.json): Draining Presence 1, Noxious Fumes 2, Decaying 2
            "- Tragedy of the Wronged (Draining Presence): an enemy engaged with it, when it activates, cannot spend "
            "more than 1 AP in that activation.",
            '- Revalis Penitent: Noxious Fumes deals 2 to each enemy within 6" when that enemy activates; Decaying '
            "deals 2 to the Penitent itself whenever it activates, so at 2 health or less its own activation defeats "
            "it.",
            # Pact of Demise defeats both through Combat.process_defeat (effects/spells.lua 7067-7069); the husk where
            # the carrier stood (combat.lua 3370-3388, 2799-2810) is claimed as normal (rules 11, Losing Relics)
            "- Pact of Demise on an enemy relic carrier leaves that relic's husk where the carrier stood, for either "
            "side to claim.",
        ],
        # the per-Seeker hints (core.HINTS, group "seeker"): `plays` her strong lines when available, `when` her risks
        "plays": ["proxy_attack", "heal_burst", "pact_line"],
        "when": ["husk_lands", "self_damage_reach"],
    },
}


def strategy_json() -> str:
    """STRATEGY.json as written: the STRATEGY dict, sorted keys, one trailing newline."""
    return json.dumps(STRATEGY, indent=1, sort_keys=True, ensure_ascii=False) + "\n"


def _skills(c: dict) -> str:
    return ", ".join(
        f"{s['name']}{'' if s.get('level') in (None, 1) else ' ' + str(s['level'])}" for s in c.get("skills") or []
    )


def text_of(name: str) -> str:
    # The skills and the printed text are separate fields: Great Shield's text is the SECOND half of its card
    # ("If this unit already had Shield Wall ..."), its first half being the skills Shield Wall 1 and Defense 1.
    # Show both, and in full: a cut card text reads as a different card.
    c = DB.get(name) or {}
    sk, t = _skills(c), (c.get("ability_text") or "").strip()
    parts = ([f"skills: {sk}"] if sk else []) + ([f"text: {t}" if sk else t] if t else [])
    return " ".join("; ".join(parts).split()) or "(no text in the data: read the card)"


def guide(seeker: str, deck: dict) -> str:
    tc: Counter = Counter()
    types: Counter = Counter()
    for name, n in deck.items():
        info = TAGS["cards"].get(name) or {}
        types[info.get("type") or (DB.get(name) or {}).get("card_type") or "?"] += n
        for t in info.get("tags") or []:
            tc[t] += n
    seeker_card = next((n for n in deck if (DB.get(n) or {}).get("card_type") == "seeker"), None)
    good = [GOOD_AT.get(t, t) for t, _ in tc.most_common(4)]
    lines = [f"## {seeker}", ""]
    if seeker_card:
        st = (DB.get(seeker_card) or {}).get("stats") or {}
        # a melee Seeker prints RNG "-"; the data has 0 for most and no range for Nar'Tak Bluebane: print 0 for both
        rng = st.get("range") or 0
        lines.append(
            f"Seeker: **{seeker_card}** (hp {st.get('health')}, spd {st.get('speed')}, rng {rng}, def "
            f"{st.get('defense')}): {text_of(seeker_card)}"
        )
    # S292 ring fix (G31/H7): the Legacy by name, and its number read as what it is: the starting echo, not a price
    # (rules 2.2: "Abilities are ALWAYS active ... Specifies the player's starting echo. Not deployed or played")
    legacy = next((n for n in deck if (DB.get(n) or {}).get("card_type") == "legacy"), None)
    if legacy:
        lines.append(
            f"Legacy: **{legacy}** (always active; starting echo {(DB.get(legacy) or {}).get('echo_cost')}): "
            f"{text_of(legacy)}"
        )
    lines.append(
        "Deck: "
        + ", ".join(f"{n} {t}" for t, n in types.most_common())
        + ". By its tags it is good at "
        + ", ".join(good)
        + "."
    )
    lines.append("")
    lines.append("Key cards (card text):")
    spells = [n for n in deck if (DB.get(n) or {}).get("card_type") in ("channel", "swift")]
    units = [n for n in deck if (DB.get(n) or {}).get("card_type") == "unit"]
    others = [
        n for n in deck if (DB.get(n) or {}).get("card_type") not in ("channel", "swift", "unit", "seeker", "legacy")
    ]
    pick = sorted(spells, key=lambda n: -deck[n])[:3] + sorted(units, key=lambda n: -deck[n])[:2] + others[:1]
    for n in pick:
        c = DB.get(n) or {}
        fact = CARD_FACT.get(n) or SPELL_FACT.get(n)
        lines.append(
            f"- {n} (x{deck[n]}, {c.get('card_type')}, cost {c.get('echo_cost')}): {text_of(n)}"
            + (f" (Fact: {fact}.)" if fact else "")
        )
    ap = {}
    for name in deck:
        for sk in (DB.get(name) or {}).get("skills") or []:
            info = SKILLS.get(sk.get("name")) or {}
            if (info.get("ap_cost") or 0) > 0:
                # each unit's own level: Heal 2 on a Priest is not Heal 3
                lv = str(sk.get("level") or 1)
                key = sk["name"] + ("" if lv == "1" else " " + lv)
                ap.setdefault(key, (info, [], lv))[1].append(name)
    if ap:
        lines.append("")
        lines.append("AP skills (each is an action; compare with `odds`):")
        for n, (info, who, lvl) in sorted(ap.items()):
            levels = info.get("levels") or {}
            lv = levels.get(lvl) or next(iter(levels.values()), "")
            # S279 (faults7 #3): the skill's name as the menu and `skill <name>` read it, its level apart ("Pray
            # (level 3; 1 AP; ...)", never "Pray 3", which the `skill` step took for the name)
            base = n.rsplit(" ", 1)[0] if n[-1].isdigit() else n
            lvl_txt = f"level {lvl}; " if base != n else ""
            lines.append(
                f"- {base} ({lvl_txt}{info['ap_cost']} AP; {', '.join(sorted(set(who)))}): {lv.rstrip('.')}."
                + (f" When: {AP_WHEN[base]}." if base in AP_WHEN else "")
                + (f" Fact: {AP_FACT[n]}." if n in AP_FACT else "")
            )
    if COMBOS.get(seeker):
        lines.append("")
        lines.append("Combos (AP / echo costs in brackets):")
        lines.extend(f"- {c}" for c in COMBOS[seeker])
    return "\n".join(lines)


HEADER = (
    "The standard deck of each Seeker, from data/card_effect_tags.json. Card texts are quoted from the data (the card "
    "itself is the authority); the AP skills' 'When:' notes are coaching from earlier games, not rules, and where any "
    "line here and a fact the bridge shows disagree (the deck clock, a NOT OFFERED line), the fact holds."
)


def main() -> int:
    out = ["# Seeker deck guides", "", HEADER, ""]
    for seeker, deck in sorted(TAGS["decks"].items()):
        out.append(guide(seeker, deck))
        out.append("")
    (HERE / "DECKS.md").write_text("\n".join(out), encoding="utf-8", newline="\n")
    (HERE / "STRATEGY.json").write_text(strategy_json(), encoding="utf-8", newline="\n")
    words = [len(g.split()) for g in "\n".join(out).split("\n## ")[1:]]
    combo = [len(" ".join(c).split()) for c in COMBOS.values()]
    print(
        f"wrote {HERE / 'DECKS.md'}: {len(words)} guides, words per guide {min(words)} to {max(words)}, "
        f"combo blocks {min(combo)} to {max(combo)} words"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
