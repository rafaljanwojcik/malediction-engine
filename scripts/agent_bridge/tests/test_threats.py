"""The `threats` lookup (threats.py, docs/dev/agent_lookups.md): effect classes from printed card text, the enemy's
profile (`threats deck`), one own unit this round (`threats <own unit>`), and the pointer's condition.

    python -m unittest scripts.agent_bridge.tests.test_threats

THREATS_REVIEW=<file> writes the tag review (per class every tagged card with its phrase, then every untagged card
whose text has a related word) for a reader to check both directions.
"""

from __future__ import annotations

import copy
import json
import lzma
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import core as C  # noqa: E402
import decks  # noqa: E402
import record_fixtures as rf  # noqa: E402
import threats as T  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures"
REAL = json.loads(lzma.decompress((FIX / "strategy_real.json.xz").read_bytes()).decode())
GAMES = HERE.parents[0] / "cache" / "seeker_runs" / "griza" / "games"  # local recorded games (untracked)

# A real recorded state (Griza vs the Normal bot's (key `hard`) Auric, seed 1, decision of round 2): the decision, the view the bridge
# read (the fields threats.py reads, verbatim) and the game side's own `deck enemy` answer (its text left out).
AURIC_H3A_S1_151 = json.loads(
    '{"decision":{"type":"action_select_spell_slot_number","unit":"M5","own_activation":true,"status":"decision'
    '","round":2,"seat":"player1"},"view":{"round":2,"phase":"action","me":{"seat":"player1","seeker_key":"griz'
    'a"},"opp":{"legacy":{"card":"Will of the Forge","skills":[{"name":"Hammerhaft\'s Heritage","text":"Whenever'
    ' you play an item, you may draw a card. Whenever an item you own is destroyed, gain echo equal to its cost."'
    '},{"name":"Caldera\'s Fist","text":"While an ally you own is performing attacks or being attacked, you may d'
    "estroy an item equipped to it. If you do, choose one: This attack deals 2 extra damage, or This attack deals"
    ' 2 fewer damage."}]},"hand_size":3,"deck":24,"mastery":0,"seat":"player2"},"units":[{"id":"M4","card":"Brig'
    'hthold Custodian","hp":10,"max_hp":10,"mine":true,"rng":0,"spd":6,"skills":"Distract, Riposte","traits":["b'
    'asic","melee"],"defeat":"defeat: enemy +5","engaged":false,"exposure":{"text":"EXPOSURE M4: rest of this ro'
    "und: E4 melee x1 (charge) = 1 attack, mean 2.7 dmg on hp 10, together kill 0%; their next activations there"
    ": E3 melee x1 (charge), E4 melee x1 (charge) = 2 attacks, mean 7.1 dmg on hp 10, together kill 8% (kill %: "
    'if every listed enemy spends these attacks on it); its defeat: the enemy +5"},"exhausted":true,"x":4.6,"z":'
    '-11.1},{"id":"M1","card":"Disgraced Kinship","hp":10,"max_hp":10,"mine":true,"rng":0,"spd":6,"skills":"Onsl'
    'aught, Max Health","att":["Everlasting Heart"],"traits":["basic","melee"],"carrier":true,"defeat":"defeat: e'
    'nemy +3, you -10","engaged":false,"exposure":{"text":"EXPOSURE M1: this round and their next activations: E'
    "4 melee x1 (charge) = 1 attack, mean 2.7 dmg on hp 10, together kill 0% (kill %: if every listed enemy spen"
    'ds these attacks on it); its defeat: the enemy +3, you -10"},"exhausted":false,"relic_text":"Everlasting He'
    'art: When this unit is defeated, if it\'s not a Seeker, return it to its owner\'s hand.","x":9.5,"z":-10.8},'
    '{"id":"M2","card":"Disgraced Kinship","hp":10,"max_hp":10,"mine":true,"rng":0,"spd":6,"skills":"Onslaught, '
    'Berserk 2, Resistance 2","att":["Helm of Wrath"],"traits":["basic","melee"],"carrier":true,"defeat":"defeat'
    ': enemy +3, you -10","engaged":false,"exposure":{"text":"EXPOSURE M2: this round and their next activations'
    ": E4 melee x1 (charge) = 1 attack, mean 2.7 dmg on hp 10, together kill 0% (kill %: if every listed enemy s"
    'pends these attacks on it); its defeat: the enemy +3, you -10"},"exhausted":false,"relic_text":"Helm of Wra'
    'th: Resistance 2 skill is active only when unit\'s health is lower than or equal than half HP","x":13.7,"z"'
    ':-9.4},{"id":"M5","card":"Griza, Lingering Wound","hp":14,"max_hp":14,"mine":true,"rng":0,"spd":6,"skills":'
    '"Soul Sacrifice, Spirit Master","traits":["legendary","Spirit","melee"],"seeker":true,"defeat":"defeat: ene'
    'my +10 (back to your Seeker zone)","engaged":false,"exposure":{"text":"EXPOSURE M5: rest of this round: E4 '
    "melee x1 (charge) = 1 attack, mean 2.4 dmg on hp 14, together kill 0%; their next activations there: E3 mel"
    "ee x1 (charge), E4 melee x1 (charge) = 2 attacks, mean 6.4 dmg on hp 14, together kill 0% (kill %: if every"
    ' listed enemy spends these attacks on it); its defeat: the enemy +10"},"exhausted":false,"x":5.8,"z":-7.8},'
    '{"id":"M3","card":"Tragedy of Greed","hp":5,"max_hp":8,"mine":true,"rng":0,"spd":6,"skills":"Jinx","traits'
    '":["basic","melee"],"defeat":"defeat: enemy +3","engaged":false,"exposure":{"text":"EXPOSURE M3: rest of th'
    "is round: E4 melee x1 (after a move) = 1 attack, mean 2.7 dmg on hp 5, together kill 5%; their next activat"
    "ions there: E1 Onslaught x3, E3 melee x2, E4 melee x1 (after a move) = 6 attacks, mean 21.6 dmg on hp 5, to"
    'gether kill 100% (kill %: if every listed enemy spends these attacks on it); its defeat: the enemy +3"},"ex'
    'hausted":true,"x":-2.9,"z":-7.9},{"id":"E1","card":"Astaris Battlemaster","hp":12,"max_hp":12,"mine":false,'
    '"rng":0,"spd":5,"skills":"Man-at-Arms, Onslaught","traits":["elite","melee"],"defeat":"defeat: you +6","eng'
    'aged":false,"exhausted":false,"x":-8.3,"z":-2.7},{"id":"E3","card":"Auric Evenhand","hp":15,"max_hp":15,"mi'
    'ne":false,"rng":0,"spd":5,"skills":"Counterattack, Man-at-Arms, Reforge","traits":["legendary","melee"],"se'
    'eker":true,"defeat":"defeat: you +10 (back to its Seeker zone)","engaged":false,"exhausted":false,"x":-8.4,'
    '"z":5.7},{"id":"E2","card":"Twinblades Skirmisher","hp":8,"max_hp":8,"mine":false,"rng":0,"spd":8,"skills"'
    ':"Hit and Run, Onslaught","att":["Fang of the Damned"],"traits":["basic","melee"],"carrier":true,"defeat":"'
    'defeat: you +2, the enemy -10","engaged":false,"exhausted":false,"relic_text":"Fang of the Damned: Once dur'
    "ing this unit's activation, it may suffer 3 damage to perform a free attack. If this attack scores a hit, t"
    'his unit recovers 5 health.","x":-11.2,"z":-2.9},{"id":"E4","card":"Twinblades Skirmisher","hp":8,"max_hp":'
    '8,"mine":false,"rng":0,"spd":8,"skills":"Hit and Run, Onslaught","traits":["basic","melee"],"defeat":"defea'
    't: you +2","engaged":false,"exhausted":true,"x":0.6,"z":-14.1}],"husks":[{"blocked":[],"could":["E3"],"enem'
    'y_rim":11.2,"id":"husk_1","key":"husk_1:--c---","mine":[],"mine_rim":12.4,"theirs":[],"x":-1,"z":5},{"by":"'
    'enemy","by_seat":"player2","id":"husk_2","used":true},{"blocked":[],"could":["E3","E4","E1","E2"],"enemy_ri'
    'm":10.8,"id":"husk_3","key":"husk_3:--c---","mine":[],"mine_rim":20.5,"theirs":[],"x":-11,"z":0},{"by":"you'
    '","by_seat":"player1","id":"husk_4","used":true}]},"deck_enemy":{"banished":[{"card":"Twinblades Skirmisher"'
    ',"cost":4,"n":1,"type":"unit"}],"cards":[{"card":"Astaris Battlemaster","cost":6,"left":1,"n":2,"type":"uni'
    't"},{"card":"Barter","cost":1,"left":3,"n":3,"type":"channel"},{"card":"Cabra Mauler","cost":4,"left":3,"n"'
    ':3,"type":"unit"},{"card":"Call to Arms","cost":2,"left":2,"n":2,"type":"channel"},{"card":"Endless Rage","'
    'cost":5,"left":1,"n":1,"type":"swift"},{"card":"Feral Gauntlets","cost":2,"left":2,"n":2,"type":"attachment'
    '"},{"card":"Horned Helmet","cost":2,"left":2,"n":2,"type":"attachment"},{"card":"Primal Totem","cost":2,"le'
    'ft":3,"n":3,"type":"unit"},{"card":"Rebounding Throw","cost":2,"left":2,"n":2,"type":"channel"},{"card":"Ri'
    'ng of Vitality","cost":1,"left":1,"n":1,"type":"attachment"},{"card":"Rogarth, the Breaker","cost":9,"left"'
    ':1,"n":1,"type":"unit"},{"card":"Second Wind","cost":3,"left":1,"n":1,"type":"channel"},{"card":"Twinblades'
    ' Skirmisher","cost":4,"left":0,"n":3,"type":"unit"},{"card":"Valorous Command","cost":2,"left":3,"n":3,"type'
    '":"channel"}],"discard":[],"on_table":[{"card":"Astaris Battlemaster","cost":6,"n":1,"type":"unit"},{"card"'
    ':"Twinblades Skirmisher","cost":4,"n":2,"type":"unit"}],"over":[],"piles":true,"reuse":[{"cards":[],"does":"'
    'plays and equips an item of the user\'s rank or lower from its own discard without echo","effect":"Reforge",'
    '"from":["its Seeker Auric Evenhand (E3, on the table)"],"n":0,"pile":"its"}],"seeker":"Auric Evenhand","sta'
    'ndard":true}}'
)

# Three more real recorded states (Griza vs the Normal bot's (key `hard`) Polinore), each the decision, the view read after it and the
# `deck enemy` answer recorded beside it, verbatim (the fields threats.py reads):
#   h3p_s4_102  a damage_absorb while Liastrum Discharge resolves on M2 (S4: the copy on its way still counted as one to
#               come); E1 Spellbound Gargoyle carries Trapjaw Chain (B2); enemy echo 0
#   h3p_s5_118  M2 Tragedy of Greed, relic carrier at hp 1, with Spell Immunity (Spelleater Mask); enemy echo 1
#   h3p_s1_374  M1 Disgraced Kinship, relic carrier at hp 4 with Helm of Wrath (Resistance 2 at half health); its menu;
#               enemy echo 3
REAL_STATES = json.loads(
    '{"h3p_s1_374":{"decision":{"id":167,"own_activation":true,"round":6,"seat":"player1","status":"decision","'
    'type":"action_choose_action","unit":"M1"},"deck_enemy":{"banished":[{"card":"Hunter\'s Bow","cost":2,"n":1,'
    '"type":"attachment"},{"card":"Runefold Ward","cost":4,"n":1,"type":"swift"},{"card":"Twin Flames","cost":2'
    ',"n":1,"type":"channel"}],"cards":[{"card":"Akhenzan Shieldmage","cost":7,"left":0,"n":2,"type":"unit"},{"'
    'card":"Amblis Transposition","cost":4,"left":0,"n":1,"type":"channel"},{"card":"Conclave Scholar","cost":4'
    ',"left":1,"n":3,"type":"unit"},{"card":"Demanifest","cost":6,"left":1,"n":1,"type":"channel"},{"card":"Hun'
    'ter\'s Bow","cost":2,"left":1,"n":2,"type":"attachment"},{"card":"Liastrum Discharge","cost":3,"left":1,"n"'
    ':3,"type":"channel"},{"card":"Liastrum Stride","cost":1,"left":3,"n":3,"type":"channel"},{"card":"Momentum'
    ' Weaver","cost":6,"left":1,"n":2,"type":"unit"},{"card":"Neutralizing Ward","cost":3,"left":2,"n":2,"type"'
    ':"swift"},{"card":"Runefold Ward","cost":4,"left":0,"n":1,"type":"swift"},{"card":"Spellbound Bahig\'udjin"'
    ',"cost":2,"left":0,"n":3,"type":"unit"},{"card":"Spellbound Devourer","cost":8,"left":0,"n":1,"type":"unit'
    '"},{"card":"Spellbound Gargoyle","cost":3,"left":3,"n":3,"type":"unit"},{"card":"Twin Flames","cost":2,"le'
    'ft":2,"n":3,"type":"channel"}],"discard":[{"card":"Amblis Transposition","cost":4,"n":1,"type":"channel"},'
    '{"card":"Liastrum Discharge","cost":3,"n":2,"type":"channel"},{"card":"Spellbound Bahig\'udjin","cost":2,"n'
    '":3,"type":"unit"}],"on_table":[{"card":"Akhenzan Shieldmage","cost":7,"n":2,"type":"unit"},{"card":"Concl'
    'ave Scholar","cost":4,"n":2,"type":"unit"},{"card":"Momentum Weaver","cost":6,"n":1,"type":"unit"},{"card"'
    ':"Spellbound Devourer","cost":8,"n":1,"type":"unit"}],"over":[],"piles":true,"reuse":[{"cards":[{"card":"L'
    'iastrum Discharge","n":2}],"does":"plays a basic or elite spell from its own discard (1 extra echo; banish'
    'ed after)","effect":"Runefold Acquisition","from":["its Legacy Runefold Gauntlet"],"n":2,"pile":"its"}],"s'
    'eeker":"Polinore, Prime Archivist","standard":true},"view":{"husks":[{"by":"enemy","by_seat":"player2","id'
    '":"husk_1","used":true},{"by":"you","by_seat":"player1","id":"husk_2","used":true},{"by":"enemy","by_seat"'
    ':"player2","id":"husk_3","used":true},{"by":"you","by_seat":"player1","id":"husk_4","used":true},{"blocked'
    '":["M1 unit already has a relic"],"could":["E9","E10"],"deny_mine":["E9 (within 1\\" of it after 2 moves)",'
    '"E10 (within 1\\" of it after 2 moves)"],"deny_theirs":["M1 (within 1\\" of it after 1 move)","M3 (within 1\\'
    '" of it now)"],"enemy_rim":6.6,"id":"husk_5","key":"husk_5:C-cdD-","mine":["M3"],"mine_rim":0.6,"theirs":['
    '],"x":9.3,"z":-13.3}],"me":{"seat":"player1","seeker_key":"griza"},"opp":{"deck":13,"echo":3,"hand_size":2'
    ',"legacy":{"card":"Runefold Gauntlet","skills":[{"name":"Runefold Acquisition","text":"You may play basic '
    "or elite spells from your discard pile by spending 1 extra echo (whenever you could normally play that spe"
    'll). After resolving its effects, banish that spell."},{"name":"Molech\'s Augury","text":"After you resolve'
    " a spell played from your discard pile, reveal the top card of your deck. If it is a spell, draw that card"
    '. Otherwise, you may place it on top of the deck or discard it."}]},"mastery":38,"seat":"player2"},"phase"'
    ':"action","round":6,"units":[{"att":["Everlasting Heart"],"card":"Akhenzan Shieldmage","carrier":true,"def'
    'eat":"defeat: you +7, enemy -10 (back to its owner\'s hand)","engaged":false,"exhausted":false,"hp":16,"id"'
    ':"E6","max_hp":17,"mine":false,"relic_text":"Everlasting Heart: When this unit is defeated, if it\'s not a '
    'Seeker, return it to its owner\'s hand.","rng":8,"skills":"Protection 1, Resistance 1, Regeneration 3, Max '
    'Health 5","spd":6,"traits":["elite","on activation: Regeneration +3 (hp 16 -> 17)","melee+ranged"],"x":-4.'
    '1,"z":-7.1},{"card":"Akhenzan Shieldmage","defeat":"defeat: you +7","engaged":false,"exhausted":false,"hp"'
    ':12,"id":"E8","max_hp":12,"mine":false,"rng":8,"skills":"Protection 1, Resistance 1","spd":6,"traits":["el'
    'ite","melee+ranged"],"x":-5.1,"z":-5.6},{"card":"Conclave Scholar","defeat":"defeat: you +4","engaged":fal'
    'se,"exhausted":false,"hp":8,"id":"E9","max_hp":8,"mine":false,"rng":6,"skills":"Empower Spell, Essence Bin'
    'der 2","spd":6,"traits":["basic","melee+ranged"],"x":-2.8,"z":-9},{"card":"Conclave Scholar","defeat":"def'
    'eat: you +4","engaged":false,"exhausted":false,"hp":8,"id":"E10","max_hp":8,"mine":false,"rng":6,"skills":'
    '"Empower Spell, Essence Binder 2","spd":6,"traits":["basic","melee+ranged"],"x":-2.3,"z":-7.1},{"att":["He'
    'lm of Wrath"],"card":"Disgraced Kinship","carrier":true,"defeat":"defeat: enemy +3, you -10","engaged":fal'
    'se,"exhausted":false,"exposure":{"text":"EXPOSURE M1: their next activations there: E2 ranged x1 (after a '
    "move), E7 melee x1 (charge) = 2 attacks, mean 4.8 dmg on hp 4, together kill 87% (kill %: if every listed "
    'enemy spends these attacks on it); its defeat: the enemy +3, you -10"},"hp":4,"id":"M1","max_hp":10,"mine"'
    ':true,"relic_text":"Helm of Wrath: Resistance 2 skill is active only when unit\'s health is lower than or e'
    'qual than half HP","rng":0,"skills":"Onslaught, Berserk 2, Resistance 2","spd":6,"traits":["basic","Fallen'
    '","melee"],"x":12,"z":-11.4},{"att":["Tear of Gold"],"card":"Griza, Lingering Wound","defeat":"defeat: ene'
    'my +10 (back to your Seeker zone)","engaged":false,"exhausted":true,"exposure":{"text":"EXPOSURE M3: their'
    " next activations there: E2 ranged x2, E7 melee x1 (charge) = 3 attacks, mean 10.6 dmg on hp 3, together k"
    'ill 100% (kill %: if every listed enemy spends these attacks on it); its defeat: the enemy +10"},"hp":3,"i'
    'd":"M3","max_hp":14,"mine":true,"rng":0,"seeker":true,"skills":"Soul Sacrifice, Spirit Master, Empower Hea'
    'ling","spd":6,"traits":["legendary","Spirit","melee"],"x":11.3,"z":-13.6},{"att":["Tempest Scepter"],"card'
    '":"Momentum Weaver","carrier":true,"defeat":"defeat: you +6, enemy -10","engaged":false,"exhausted":true,"'
    'hp":10,"id":"E2","max_hp":10,"mine":false,"relic_text":"Tempest Scepter: Whenever this unit performs a ran'
    'ged attack, it resolves a free ranged attack against e...","rng":16,"skills":"Knockback 5, Pull 5, Pinpoin'
    't, Range 6","spd":6,"traits":["elite","melee+ranged"],"x":-1.7,"z":-2},{"card":"Polinore, Prime Archivist"'
    ',"defeat":"defeat: you +10 (back to its Seeker zone)","engaged":false,"exhausted":false,"hp":14,"id":"E1",'
    '"max_hp":14,"mine":false,"rng":12,"seeker":true,"skills":"Dual Spell, Empower Spell, Pinpoint","spd":6,"tr'
    'aits":["legendary","melee+ranged"],"x":-5.2,"z":-0.8},{"card":"Spellbound Devourer","defeat":"defeat: you '
    '+8","engaged":false,"exhausted":true,"hp":3,"id":"E7","max_hp":16,"mine":false,"rng":4,"skills":"Essence B'
    'inder 3, Melee Expert 2, Pull 4","spd":5,"traits":["unique","melee+ranged"],"x":1.7,"z":-10.7}]}},"h3p_s4_'
    '102":{"decision":{"id":49,"own_activation":false,"round":2,"seat":"player1","stakes":{"damage":3,"source":'
    '"Liastrum Discharge (spell, cast by E2)","unit":"M2"},"status":"decision","type":"damage_absorb","unit":"E'
    '2"},"deck_enemy":{"banished":[{"card":"Twin Flames","cost":2,"n":1,"type":"channel"}],"cards":[{"card":"Ak'
    'henzan Shieldmage","cost":7,"left":1,"n":2,"type":"unit"},{"card":"Amblis Transposition","cost":4,"left":1'
    ',"n":1,"type":"channel"},{"card":"Conclave Scholar","cost":4,"left":2,"n":3,"type":"unit"},{"card":"Demani'
    'fest","cost":6,"left":1,"n":1,"type":"channel"},{"card":"Hunter\'s Bow","cost":2,"left":2,"n":2,"type":"att'
    'achment"},{"card":"Liastrum Discharge","cost":3,"left":3,"n":3,"type":"channel"},{"card":"Liastrum Stride"'
    ',"cost":1,"left":3,"n":3,"type":"channel"},{"card":"Momentum Weaver","cost":6,"left":2,"n":2,"type":"unit"'
    '},{"card":"Neutralizing Ward","cost":3,"left":2,"n":2,"type":"swift"},{"card":"Runefold Ward","cost":4,"le'
    'ft":1,"n":1,"type":"swift"},{"card":"Spellbound Bahig\'udjin","cost":2,"left":3,"n":3,"type":"unit"},{"card'
    '":"Spellbound Devourer","cost":8,"left":1,"n":1,"type":"unit"},{"card":"Spellbound Gargoyle","cost":3,"lef'
    't":2,"n":3,"type":"unit"},{"card":"Twin Flames","cost":2,"left":0,"n":3,"type":"channel"}],"discard":[{"ca'
    'rd":"Twin Flames","cost":2,"n":2,"type":"channel"}],"on_table":[{"card":"Akhenzan Shieldmage","cost":7,"n"'
    ':1,"type":"unit"},{"card":"Conclave Scholar","cost":4,"n":1,"type":"unit"},{"card":"Spellbound Gargoyle","'
    'cost":3,"n":1,"type":"unit"}],"over":[],"piles":true,"reuse":[{"cards":[{"card":"Twin Flames","n":2}],"doe'
    's":"plays a basic or elite spell from its own discard (1 extra echo; banished after)","effect":"Runefold A'
    'cquisition","from":["its Legacy Runefold Gauntlet"],"n":2,"pile":"its"}],"seeker":"Polinore, Prime Archivi'
    'st","standard":true},"view":{"husks":[{"by":"enemy","by_seat":"player2","id":"husk_1","used":true},{"by":"'
    'you","by_seat":"player1","id":"husk_2","used":true},{"by":"enemy","by_seat":"player2","id":"husk_3","used"'
    ':true},{"by":"you","by_seat":"player1","id":"husk_4","used":true}],"me":{"seat":"player1","seeker_key":"gr'
    'iza"},"opp":{"deck":21,"echo":0,"hand_size":2,"legacy":{"card":"Runefold Gauntlet","skills":[{"name":"Rune'
    'fold Acquisition","text":"You may play basic or elite spells from your discard pile by spending 1 extra ec'
    'ho (whenever you could normally play that spell). After resolving its effects, banish that spell."},{"name'
    '":"Molech\'s Augury","text":"After you resolve a spell played from your discard pile, reveal the top card o'
    "f your deck. If it is a spell, draw that card. Otherwise, you may place it on top of the deck or discard i"
    't."}]},"mastery":20,"seat":"player2"},"phase":"action","round":2,"units":[{"att":["Fang of the Damned"],"c'
    'ard":"Akhenzan Shieldmage","carrier":true,"defeat":"defeat: you +7, enemy -10","engaged":false,"exhausted"'
    ':false,"hp":12,"id":"E4","max_hp":12,"mine":false,"relic_text":"Fang of the Damned: Once during this unit\''
    's activation, it may suffer 3 damage to perform a free attack. If...","rng":8,"skills":"Protection 1, Resi'
    'stance 1","spd":6,"traits":["elite","melee+ranged"],"x":4.5,"z":2.5},{"card":"Brighthold Custodian","defea'
    't":"defeat: enemy +5","engaged":false,"exhausted":false,"exposure":{"text":"EXPOSURE M4: rest of this roun'
    "d: E4 ranged x2 (after a move), E2 ranged x1 = 3 attacks, mean 9.1 dmg on hp 10, together kill 33%; their "
    "next activations there: E4 ranged x2 (after a move), E2 ranged x2 = 4 attacks, mean 12.8 dmg on hp 10, tog"
    'ether kill 97% (kill %: if every listed enemy spends these attacks on it); its defeat: the enemy +5"},"hp"'
    ':10,"id":"M4","max_hp":10,"mine":true,"rng":0,"skills":"Distract, Riposte","spd":8,"traits":["basic","spd '
    '+2: Boosting (on Astarian Pathways)","melee"],"x":-7.9,"z":-3.1},{"card":"Conclave Scholar","defeat":"defe'
    'at: you +4","engaged":false,"exhausted":false,"hp":8,"id":"E3","max_hp":8,"mine":false,"rng":6,"skills":"E'
    'mpower Spell, Essence Binder 2","spd":6,"traits":["basic","melee+ranged"],"x":6.5,"z":2.6},{"att":["Umberl'
    'and Lantern","Martyr\'s Vexillum"],"card":"Disgraced Kinship","carrier":true,"defeat":"defeat: enemy +3, yo'
    'u -10","engaged":false,"exhausted":false,"exposure":{"text":"EXPOSURE M1: their next activations there: E2'
    " ranged x1 (after a move) = 1 attack, mean 3.0 dmg on hp 5, together kill 5% (kill %: if every listed enem"
    'y spends these attacks on it); its defeat: the enemy +3, you -10"},"hp":5,"id":"M1","max_hp":10,"mine":tru'
    'e,"relic_text":"Martyr\'s Vexillum: This unit may absorb damage that would be dealt to an ally within 3 inc'
    'hes. Damage exce...","rng":0,"skills":"Onslaught, Flying, Phasing, Regeneration 2","spd":6,"traits":["basi'
    'c","Fallen","Spirit","Flying","Phasing","on activation: Regeneration +2 (hp 5 -> 7)","melee"],"x":-9.3,"z"'
    ':-13.5},{"card":"Griza, Lingering Wound","defeat":"defeat: enemy +10 (back to your Seeker zone)","engaged"'
    ':false,"exhausted":false,"exposure":{"text":"EXPOSURE M3: their next activations there: E2 ranged x1 (afte'
    "r a move) = 1 attack, mean 3.5 dmg on hp 14, together kill 0% (kill %: if every listed enemy spends these "
    'attacks on it); its defeat: the enemy +10"},"hp":14,"id":"M3","max_hp":14,"mine":true,"rng":0,"seeker":tru'
    'e,"skills":"Soul Sacrifice, Spirit Master","spd":6,"traits":["legendary","Spirit","melee"],"x":-9.8,"z":-7'
    '.8},{"card":"Polinore, Prime Archivist","defeat":"defeat: you +10 (back to its Seeker zone)","engaged":fal'
    'se,"exhausted":false,"hp":14,"id":"E2","max_hp":14,"mine":false,"rng":12,"seeker":true,"skills":"Dual Spel'
    'l, Empower Spell, Pinpoint","spd":6,"traits":["legendary","melee+ranged"],"x":1.5,"z":1.5},{"att":["Trapja'
    'w Chain"],"card":"Spellbound Gargoyle","carrier":true,"defeat":"defeat: you +3, enemy -10","engaged":false'
    ',"exhausted":false,"hp":8,"id":"E1","max_hp":8,"mine":false,"relic_text":"Trapjaw Chain: Whenever an enemy'
    ' becomes engaged with this unit by being pulled by it, that enemy suff...","rng":6,"skills":"Flying, Nimbl'
    'e, Pull 6, Range 6","spd":8,"traits":["basic","Flying","melee+ranged"],"x":8.9,"z":12.7},{"att":["Everkeep'
    ' Reliquary"],"card":"Tragedy of Greed","carrier":true,"defeat":"defeat: enemy +3, you -10","engaged":false'
    ',"exhausted":true,"hp":3,"id":"M2","max_hp":8,"mine":true,"relic_text":"Everkeep Reliquary: At any time du'
    'ring the action phase, this unit may claim and equip a relic from the rel...","rng":0,"skills":"Jinx, Accu'
    'racy 2, Defense 2","spd":6,"traits":["basic","Spirit","melee"],"x":-12.1,"z":-13}]}},"h3p_s5_118":{"decisi'
    'on":{"id":53,"own_activation":false,"round":2,"seat":"player1","status":"decision","type":"action_select_u'
    'nit"},"deck_enemy":{"banished":[{"card":"Liastrum Stride","cost":1,"n":1,"type":"channel"}],"cards":[{"car'
    'd":"Akhenzan Shieldmage","cost":7,"left":1,"n":2,"type":"unit"},{"card":"Amblis Transposition","cost":4,"l'
    'eft":1,"n":1,"type":"channel"},{"card":"Conclave Scholar","cost":4,"left":3,"n":3,"type":"unit"},{"card":"'
    'Demanifest","cost":6,"left":1,"n":1,"type":"channel"},{"card":"Hunter\'s Bow","cost":2,"left":2,"n":2,"type'
    '":"attachment"},{"card":"Liastrum Discharge","cost":3,"left":3,"n":3,"type":"channel"},{"card":"Liastrum S'
    'tride","cost":1,"left":1,"n":3,"type":"channel"},{"card":"Momentum Weaver","cost":6,"left":2,"n":2,"type":'
    '"unit"},{"card":"Neutralizing Ward","cost":3,"left":2,"n":2,"type":"swift"},{"card":"Runefold Ward","cost"'
    ':4,"left":1,"n":1,"type":"swift"},{"card":"Spellbound Bahig\'udjin","cost":2,"left":2,"n":3,"type":"unit"},'
    '{"card":"Spellbound Devourer","cost":8,"left":1,"n":1,"type":"unit"},{"card":"Spellbound Gargoyle","cost":'
    '3,"left":1,"n":3,"type":"unit"},{"card":"Twin Flames","cost":2,"left":2,"n":3,"type":"channel"}],"discard"'
    ':[{"card":"Liastrum Stride","cost":1,"n":1,"type":"channel"},{"card":"Twin Flames","cost":2,"n":1,"type":"'
    'channel"}],"on_table":[{"card":"Akhenzan Shieldmage","cost":7,"n":1,"type":"unit"},{"card":"Spellbound Bah'
    'ig\'udjin","cost":2,"n":1,"type":"unit"},{"card":"Spellbound Gargoyle","cost":3,"n":2,"type":"unit"}],"over'
    '":[],"piles":true,"reuse":[{"cards":[{"card":"Liastrum Stride","n":1},{"card":"Twin Flames","n":1}],"does"'
    ':"plays a basic or elite spell from its own discard (1 extra echo; banished after)","effect":"Runefold Acq'
    'uisition","from":["its Legacy Runefold Gauntlet"],"n":2,"pile":"its"}],"seeker":"Polinore, Prime Archivist'
    '","standard":true},"view":{"husks":[{"by":"you","by_seat":"player1","id":"husk_1","used":true},{"by":"enem'
    'y","by_seat":"player2","id":"husk_2","used":true},{"by":"you","by_seat":"player1","id":"husk_3","used":tru'
    'e},{"by":"enemy","by_seat":"player2","id":"husk_4","used":true}],"me":{"seat":"player1","seeker_key":"griz'
    'a"},"opp":{"deck":21,"echo":1,"hand_size":2,"legacy":{"card":"Runefold Gauntlet","skills":[{"name":"Runefo'
    'ld Acquisition","text":"You may play basic or elite spells from your discard pile by spending 1 extra echo'
    ' (whenever you could normally play that spell). After resolving its effects, banish that spell."},{"name":'
    '"Molech\'s Augury","text":"After you resolve a spell played from your discard pile, reveal the top card of '
    "your deck. If it is a spell, draw that card. Otherwise, you may place it on top of the deck or discard it."
    '"}]},"mastery":20,"seat":"player2"},"phase":"action","round":2,"units":[{"card":"Akhenzan Shieldmage","def'
    'eat":"defeat: you +7","engaged":false,"exhausted":false,"hp":12,"id":"E3","max_hp":12,"mine":false,"rng":8'
    ',"skills":"Protection 1, Resistance 1","spd":6,"traits":["elite","melee+ranged"],"x":-7.3,"z":-9.9},{"att"'
    ':["Umberland Lantern","Everkeep Reliquary"],"card":"Disgraced Kinship","carrier":true,"defeat":"defeat: en'
    'emy +3, you -10","engaged":false,"exhausted":false,"hp":7,"id":"M1","max_hp":10,"mine":true,"relic_text":"'
    "Everkeep Reliquary: At any time during the action phase, this unit may claim and equip a relic from the re"
    'l...","rng":0,"skills":"Onslaught, Flying, Phasing, Accuracy 2, Defense 2","spd":6,"traits":["basic","Fall'
    'en","Spirit","Flying","Phasing","melee"],"x":10.3,"z":13.4},{"att":["Tear of Gold"],"card":"Griza, Lingeri'
    'ng Wound","defeat":"defeat: enemy +10 (back to your Seeker zone)","engaged":false,"exhausted":false,"hp":1'
    '4,"id":"M3","max_hp":14,"mine":true,"rng":0,"seeker":true,"skills":"Soul Sacrifice, Spirit Master, Empower'
    ' Healing","spd":6,"traits":["legendary","Spirit","melee"],"x":9.5,"z":8},{"card":"Polinore, Prime Archivis'
    't","defeat":"defeat: you +10 (back to its Seeker zone)","engaged":false,"exhausted":true,"hp":14,"id":"E2"'
    ',"max_hp":14,"mine":false,"rng":12,"seeker":true,"skills":"Dual Spell, Empower Spell, Pinpoint","spd":8,"t'
    'raits":["legendary","spd +2: Boosting (on Astarian Pathways)","melee+ranged"],"x":-3.2,"z":-10.8},{"att":['
    '"Vengeance and Retribution"],"card":"Spellbound Bahig\'udjin","carrier":true,"defeat":"defeat: you +2, enem'
    'y -10","engaged":false,"exhausted":false,"hp":8,"id":"E4","max_hp":8,"mine":false,"rng":0,"skills":"Protec'
    'tion 2, Counterattack, Riposte","spd":5,"traits":["basic","melee"],"x":-4.7,"z":-10.1},{"att":["Guardian\'s'
    ' Aegis"],"card":"Spellbound Gargoyle","carrier":true,"defeat":"defeat: you +3, enemy -10","engaged":false,'
    '"exhausted":false,"hp":8,"id":"E1","max_hp":8,"mine":false,"relic_text":"Guardian\'s Aegis: Resistance 1 sk'
    'ill is active for this unit and all nearby allies.","rng":0,"skills":"Flying, Nimble, Resistance 1, Shield'
    ' Wall 2","spd":8,"traits":["basic","Flying","melee"],"x":-10.9,"z":-1.2},{"card":"Spellbound Gargoyle","de'
    'feat":"defeat: you +3","engaged":false,"exhausted":true,"hp":8,"id":"E5","max_hp":8,"mine":false,"rng":0,"'
    'skills":"Flying, Nimble","spd":8,"traits":["basic","Flying","melee"],"x":-1,"z":-1.5},{"att":["Spelleater '
    'Mask"],"card":"Tragedy of Greed","carrier":true,"defeat":"defeat: enemy +3, you -10","engaged":false,"exha'
    'usted":true,"exposure":{"text":"EXPOSURE M2: their next activations there: E2 ranged x2, E5 melee x1 (char'
    "ge) = 3 attacks, mean 9.7 dmg on hp 1, together kill 100% (kill %: if every listed enemy spends these atta"
    'cks on it); its defeat: the enemy +3, you -10"},"hp":1,"id":"M2","max_hp":8,"mine":true,"relic_text":"Spel'
    'leater Mask: Once during this unit\'s activation, you may discard a spell card. If you do, this unit ...","'
    'rng":0,"skills":"Jinx, Spell Immunity","spd":6,"traits":["basic","Spirit","the enemy\'s standard list holds'
    ' (not all seen played): Liastrum Discharge (2 damage, an enemy), Twin Flames (2 damage, an enemy)","melee"'
    '],"x":4.9,"z":-0.5}]}}}'
)

# Every class's tag count over the whole database (data/card_database.json, 246 cards). A changed pattern moves a
# count: read the review (THREATS_REVIEW) in both directions, then update this.
COUNTS = {
    "removal": 2,
    "no_roll": 29,
    "forced": 13,
    "exhaust": 3,
    "extra": 43,
    "cancel": 10,
    "reach": 48,
    "heal": 25,
    "recover": 11,
}

# Read against the printed text, both directions (the tag review). (card, class, tagged?)
KNOWN = [
    # damage without a roll: spells and effects with no attack roll; never a unit's own attack, its own recoil, damage
    # to an ally the caster owns, or a choice the damaged side makes
    ("Unmake", "no_roll", True),
    ("Twin Flames", "no_roll", True),
    ("Liastrum Discharge", "no_roll", True),
    ("Revalis Penitent", "no_roll", True),  # Noxious Fumes: "an enemy within 6 inches activates, deal 2 damage to it"
    ("Bloodfeast Raptor", "no_roll", True),  # Dire 3
    ("Fleshripper", "no_roll", True),  # Death Throes 4
    ("Retribution", "no_roll", True),
    ("Ihreniv", "no_roll", True),  # Essence Burst
    ("Dilemma of Fate", "no_roll", False),  # an opponent chooses the effect
    ("Trapjaw Chain", "no_roll", False),  # the damage follows a pull, which needs a ranged hit
    ("Somber Surrender", "no_roll", False),  # "to an ally you own"
    ("Siro, Hand of Law", "no_roll", False),  # Soul Tithe: "to another ally you own"; Fervor: its own attack
    ("Goredrinker Axe", "no_roll", False),  # Recoil: "deal 1 damage to it"
    ("Sek'Takar, Scarred Arsonist", "no_roll", False),  # Bombardment: "On a hit"
    ("Conclave Scholar", "no_roll", False),  # Empower Spell raises a spell's damage; deals none itself
    ("Sigrith Andravos", "no_roll", False),  # Smite: its own attack's extra damage
    # healing: health recovered, never "1 extra health" or a card returned from a discard
    ("Healing Light", "heal", True),
    ("Somber Surrender", "heal", True),
    ("Twisted Charity", "heal", True),
    ("Vorendal, the Dreadheart", "heal", True),  # Regeneration 2
    ("Deadly Bargain", "heal", False),  # run 3's false heal: it returns a unit from the discard
    ("Death Undone", "heal", False),
    ("Tear of Gold", "heal", False),  # Empower Healing: "1 extra health" on another heal
    ("Dilemma of Fate", "heal", False),
    # removal: an enemy defeated outright or returned to hand; never "whenever you defeat an enemy"
    ("Pact of Demise", "removal", True),
    ("Demanifest", "removal", True),
    ("Liena, Who Dreams", "removal", False),  # Liastrum Transmuter: "whenever you defeat an enemy"
    ("Soul-Stitcher", "removal", False),  # Call the Fallen: "Whenever you defeat an enemy"
    ("Gift of Flesh", "removal", False),  # its own ally
    # forced movement of the agent's units, or of a husk
    ("Heartstab Blast", "forced", True),  # "Push damaged units" (capital P)
    ("Momentum Weaver", "forced", True),
    ("Telekinesis", "forced", True),
    ("Amblis Transposition", "forced", True),
    ("Landshift", "forced", True),
    ("Storm's Eye", "forced", True),  # Brutal Charge: "gain Knockback"
    ("Athan, Prime Decimator", "forced", False),  # Repelled pushes itself
    ("Nariev, Master of the Grotesque", "forced", False),  # swaps itself with its own ally
    ("Helena, Bane of the Striga", "forced", False),  # Heavy ignores forced movement
    # extra attacks and refreshes; never a unit's own attack skill
    ("Endless Rage", "extra", True),
    ("Second Wind", "extra", True),
    ("Valorous Command", "extra", True),
    ("Arcane Sentinel", "extra", True),  # Overwatch
    ("Thundersteps", "extra", True),  # Cleave
    ("Vorendal, the Dreadheart", "extra", True),  # Onslaught
    ("Griza, Lingering Wound", "extra", True),  # Spirit Master
    ("Nar'Tak Bluebane", "extra", True),  # Rushdown's second attack
    ("Entrap the Mind", "extra", True),  # "choose a non-Seeker enemy to control"
    ("Arcane Mirroring", "extra", True),  # it copies your own 1-AP action
    ("Sigrith Andravos", "extra", False),  # Smite
    ("Knight of the Takras", "extra", False),  # Fervor
    ("Champion of Drav", "extra", False),  # Feign Opening: its own attack
    ("Cabra Mauler", "extra", False),  # Wild Strike
    # reach: beyond what the view's reach check shows (never a plain RNG stat, a defensive move, Brutal Charge)
    ("Boneclaw Raider", "reach", True),  # Dash
    ("Liastrum Stride", "reach", True),
    ("Umbral Cloak", "reach", True),  # Teleport
    ("Hunter's Bow", "reach", True),  # +3 RNG from a card
    ("Answer the Call", "reach", True),
    ("Discordant Voice", "reach", True),  # Unleash
    ("Arcane Mirroring", "reach", True),
    ("Polinore, Prime Archivist", "reach", False),  # its RNG 12 is a stat the view's reach check reads
    ("Farsight Ambusher", "reach", False),  # RNG 12: the same
    ("Rush of Salvation", "reach", False),  # a defensive move during your attack
    ("Disembody", "reach", False),  # the same
    ("Duskwood Prowler", "reach", False),  # Nimble: no extra reach
    ("Murder of Shriekers", "reach", False),  # Overrun is its own move
    ("Paxos Gorehorn", "reach", False),  # Frenzied: its usual charge
    ("Nar'Tak Bluebane", "reach", False),  # Rushdown: its own charge
    # cards coming back
    ("Runefold Gauntlet", "recover", True),
    ("Death Undone", "recover", True),
    ("Deadly Bargain", "recover", True),
    ("Countess Morrida Umberland", "recover", True),  # Necromancy
    ("Auric Evenhand", "recover", True),  # Reforge
    ("Everlasting Heart", "recover", True),  # a defeated unit returned to hand (the label says so)
    ("Barrow Defiler", "recover", False),  # Necrophage banishes from a discard
    ("Expropriate", "recover", False),
    ("Reversion", "recover", False),  # returns the cancelled spell, never from a discard
    # cancels
    ("Neutralizing Ward", "cancel", True),
    ("Striga Hunter", "cancel", True),  # Spellbreaker
    ("Ark of Lamentation", "cancel", False),
    # owner's rulings 2026-12-20, by printed effect text
    ("Armored Revenant", "extra", True),  # Cleave ("it may perform a free melee attack"), with Counterattack
    ("Warden's Lancer", "extra", True),  # Riposte only: "it may retaliate after the damage resolves"
    ("Brighthold Custodian", "extra", True),  # Riposte
    ("Speak no Evil", "cancel", True),  # "spells cannot be played"
    ("Spelleater Mask", "cancel", True),  # Spell Immunity: "it may ignore that spell"
    ("Gateway Guardian", "cancel", True),  # Spell Immunity
    ("Entrap the Mind", "forced", True),  # the caster controls your unit and moves it
    ("Entrap the Mind", "removal", False),  # control comes back to its owner: nothing leaves the table
    ("Dark Bindings", "exhaust", True),  # "Exhaust a basic enemy"
    ("Twisted Charity", "exhaust", True),  # "If it recovered 5 or more health this way, exhaust that unit"
    ("Reckless Researcher", "exhaust", True),  # Overwhelm: "exhaust the defender"
    ("Choice of Malady", "exhaust", False),  # "Its owner may exhaust that enemy": the side it hits chooses
    ("Mind Harvest", "exhaust", False),  # a unit from your hand deployed exhausted: none on the table loses a turn
    ("Brighthold Custodian", "exhaust", False),  # Distract exhausts itself
]


def standard_answer(enemy_key: str, view: dict) -> dict:
    """The game side's `deck enemy` shape (lua/agent_view.lua AB.enemy_deck_list) for a standard deck whose discard
    and banish piles the record does not hold: the printed list (data/card_effect_tags.json "decks", its Seeker and
    Legacy left out as the Lua list leaves them out) less the cards the view shows on the table (units and their
    attachments). The record's own answer, where there is one, is used instead (REAL, AURIC_H3A_S1_151, REAL_STATES)."""
    printed = decks.TAGS["decks"][enemy_key]
    db = T._db()
    seen: dict = {}
    for u in view.get("units") or []:
        if not u.get("mine"):
            for n in [u.get("card")] + list(u.get("att") or []):
                seen[n] = seen.get(n, 0) + 1
    cards = []
    for name, n in sorted(printed.items()):
        if (db.get(name) or {}).get("card_type") in ("seeker", "legacy"):
            continue
        cards.append({"card": name, "n": n, "left": max(0, n - seen.get(name, 0)), "cost": db[name].get("echo_cost")})
    seeker = next(n for n in printed if (db.get(n) or {}).get("card_type") == "seeker")
    return {"piles": True, "standard": True, "seeker": seeker, "cards": cards, "reuse": [], "discard": []}


def recorded_views() -> list:
    """(enemy Seeker key, decision, view, the enemy's hand then) for every recorded two-seat fixture
    (tests/fixtures/recorded_prompts): eight Seekers' decks across v41-v44."""
    out = []
    for fx in rf.load()["fixtures"]:
        leg = ((fx["view"].get("opp") or {}).get("legacy") or {}).get("card")
        key = C.seeker_key(leg)
        if key and isinstance(fx["view"].get("units"), list):
            out.append((key, fx["decision"], fx["view"], fx.get("secret")))
    return out


def own_text(name: str) -> str:
    return " ".join(t for _, t in T.card_segments(name))


def menu(uid: str) -> dict:
    return {"type": "action_choose_action", "own_activation": True, "unit": uid, "status": "decision"}


def state(key: str) -> tuple:
    x = copy.deepcopy(REAL_STATES[key])
    return x["decision"], x["view"], x["deck_enemy"]


class TestTagsEveryCard(unittest.TestCase):
    """Tag quality is the bar: every tag of every card is justified by a phrase of its printed text."""

    def test_every_tag_is_a_sentence_of_the_printed_text_with_a_matching_phrase(self):
        db = T._db()
        self.assertGreater(len(db), 200)
        for name in db:
            segs = dict(T.card_segments(name))
            for key, (where, ph) in T.card_classes(name).items():
                text = segs.get(where)
                self.assertIsNotNone(text, (name, key, where))
                flat = re.sub(r"\s+", " ", text)
                self.assertIn(ph, flat, (name, key))
                self.assertTrue(any(re.search(p, ph) for p in T.PATTERNS[key]), (name, key, ph))
                self.assertNotIn(key, T._dropped(text), (name, key))

    def test_the_known_cards_both_directions(self):
        for name, key, tagged in KNOWN:
            self.assertEqual(key in T.card_classes(name), tagged, f"{name}: {key} should be {tagged}")

    def test_the_counts(self):
        got = {k: sum(1 for n in T._db() if k in T.card_classes(n)) for k, _ in T.CLASSES}
        self.assertEqual(got, COUNTS)

    def test_each_segment_rule_takes_a_class_from_real_text(self):
        """The rules are phrases over printed text (no card names): each takes a class some pattern gives."""
        for rx, cl, _why in T._RULES:
            hit = False
            for name in T._db():
                for _w, text in T.card_segments(name):
                    if rx.search(text):
                        raw = {k for k, ps in T._RX.items() if any(r.search(text) for r in ps)}
                        hit = hit or bool(raw & ({k for k, _ in T.CLASSES} if cl == "*" else set(cl)))
            self.assertTrue(hit, rx.pattern)

    def test_no_card_or_seeker_name_keys_a_class(self):
        names = [n.lower() for n in T._db() if len(n) > 5]
        texts = [p for ps in T.PATTERNS.values() for p in ps] + [p for p, _c, _w in T.SEGMENT_RULES]
        texts += [rx.pattern for rx, _pre in T.NOTES]
        for p in texts:
            for n in names:
                self.assertNotIn(n, p.lower(), (n, p))
        self.assertFalse(hasattr(T, "EXCEPTIONS"), "a table keyed on card names")

    def test_the_rule_follows_the_text_onto_any_carrier(self):
        """Trapjaw Chain's "by being pulled by it" on the real carrier of h3p_s4 (E1 Spellbound Gargoyle): no damage
        without a roll there either (fix round B2)."""
        _d, v, deck = state("h3p_s4_102")
        e1 = next(u for u in v["units"] if u["id"] == "E1")
        self.assertIn("Trapjaw Chain", e1["att"])
        self.assertNotIn("no_roll", T.row_classes(e1))
        self.assertIn("forced", T.row_classes(e1))  # its Pull 6
        prof = T.profile_text(deck, v)
        self.assertNotIn("Spellbound Gargoyle", next(ln for ln in prof.splitlines() if "damage without a roll" in ln))

    def test_brutal_charge_is_not_reach(self):
        seg = [("Brutal Charge 1", T.skill_text("Brutal Charge", 1))]
        self.assertNotIn("reach", T.classify(seg))
        self.assertIn("forced", T.classify(seg))

    def test_a_rows_own_stat_skill_is_not_reach(self):
        row = {"card": "Akhenzan Shieldmage", "skills": "Protection 1, Resistance 1, Range 3, Speed 2", "rng": 11}
        self.assertNotIn("reach", T.row_classes(row))
        self.assertIn("reach", T.card_classes("Hunter's Bow"))  # still to come, it adds reach

    def test_arcane_mirroring_says_whose_action_it_copies(self):
        ph = T.card_classes("Arcane Mirroring")["extra"][1]
        self.assertTrue(T.short(ph).startswith("copies your own 1-AP action: After an enemy resolves"))

    def test_phrases_keep_their_deciding_words(self):
        self.assertIn(
            "same rank or lower that are engaged with each other", T.card_classes("Pact of Demise")["removal"][1]
        )
        self.assertIn("up to 2AP", T.card_classes("Unstoppable Rush")["extra"][1])
        self.assertIn("non-Seeker enemy to control", T.card_classes("Entrap the Mind")["extra"][1])
        self.assertIn("discard pile", T.card_classes("Epitaph Librarian")["recover"][1])
        self.assertIn("On a hit", T.card_classes("Striga Hunter")["cancel"][1])
        self.assertIn("of that husk", T.card_classes("Crackling Trap")["no_roll"][1])
        self.assertIn("engaged with this unit activates", T.card_classes("Bloodfeast Raptor")["no_roll"][1])
        self.assertIn("When this unit is defeated", T.card_classes("Fleshripper")["no_roll"][1])

    def test_damage_amounts(self):
        self.assertEqual(T.damage_amount("Unmake"), 10)
        self.assertEqual(T.damage_amount("Liastrum Discharge"), 4)  # "deal 4 damage instead"
        self.assertEqual(
            T.damage_base("Liastrum Discharge"), (2, (4, "a hit was scored against it during this activation"))
        )
        self.assertEqual(T.damage_amount("Ravenous Swarm"), 4)
        self.assertIsNone(T.damage_amount("Liastrum Decimation"))  # X
        self.assertIsNone(T.damage_amount("Choice of Brutality"))  # equal to a cost
        self.assertIsNone(T.damage_amount("Healing Light"))  # no such class
        # every segment that carries the class, whatever its order (Cursehost Boar: Death Throes 3, Dire 1)
        segs = T.card_segments("Cursehost Boar")
        self.assertEqual(T.damage_amount("Cursehost Boar", segs), 3)
        self.assertEqual(T.damage_amount("Cursehost Boar", list(reversed(segs))), 3)

    def test_the_raisers(self):
        self.assertEqual(
            T._amp_text(T.card_segments("Woe-Caster Shaman"))[0],
            "spell damage +1 during its activation (+2 at half health)",
        )
        self.assertEqual(
            T._amp_text(T.card_segments("Conclave Scholar"))[:2], ("spell damage +1 during its activation", 1)
        )

    def test_the_review_lists(self):
        """Both review lists (tagged with its phrase; untagged with a related word); written to THREATS_REVIEW."""
        lines = []
        for key, label in T.CLASSES:
            tagged, related = [], []
            for name in sorted(T._db()):
                cl = T.card_classes(name)
                if key in cl:
                    tagged.append(f"  {name} <{cl[key][0]}> {cl[key][1]!r}")
                elif re.search(T.RELATED[key], own_text(name), re.I):
                    related.append(f"  {name}: {own_text(name)}")
            self.assertEqual(len(tagged), COUNTS[key])
            lines += [f"## {key} ({label}): {len(tagged)} tagged", *tagged, f"### untagged, related ({len(related)})"]
            lines += related
        out = os.environ.get("THREATS_REVIEW")
        if out:
            Path(out).write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


class TestRowClasses(unittest.TestCase):
    def test_a_row_reads_its_current_skills_and_attachments(self):
        v = AURIC_H3A_S1_151["view"]
        e2 = next(u for u in v["units"] if u["id"] == "E2")
        cl = T.row_classes(e2)
        self.assertIn("reach", cl)  # Hit and Run
        self.assertIn("extra", cl)  # Onslaught
        self.assertIn("heal", cl)  # its relic Fang of the Damned: "this unit recovers 5 health"
        e3 = next(u for u in v["units"] if u["id"] == "E3")
        self.assertIn("recover", T.row_classes(e3))  # Reforge
        shield = next(u for u in REAL["low"]["view"]["units"] if u["card"] == "Akhenzan Shieldmage")
        self.assertNotIn("reach", T.row_classes(shield), "its RNG 8 is the view's reach check's")


class TestProfile(unittest.TestCase):
    def test_polinore_real(self):
        c = REAL["low"]
        t = T.profile_text(c["deck_enemy"], c["view"])
        self.assertTrue(t.startswith(T.PROFILE_HEAD + " enemy echo 9"))
        self.assertLessEqual(len(t), 1800, t)
        line = next(ln for ln in t.splitlines() if ln.startswith("- damage without a roll"))
        self.assertIn("(6 left)", line)
        self.assertIn("Twin Flames x3 [2 echo]: Choose up to two enemies. Deal 2 damage to each of them", line)
        self.assertIn("Liastrum Discharge (1 to come, 2 in its discard) [3 echo; 4 from the discard]", line)
        self.assertIn("spell damage +1 during its activation", t)  # Polinore's Empower Spell
        # the classes in the order of what decides games, never by copy count
        heads = [re.match(r"^- ([^(:]+?) \(", ln).group(1) for ln in t.splitlines() if re.match(r"^- [^(:]+? \(", ln)]
        order = [lab for _k, lab in T.CLASSES]
        self.assertEqual(heads, sorted(heads, key=order.index))
        self.assertNotIn("RNG 6", t, "a ranged unit's stat is no reach card")
        self.assertNotIn("Runefold Acquisition (its Legacy)", t, "the view's ENEMY DISCARD line says it")

    def test_auric_real(self):
        a = AURIC_H3A_S1_151
        t = T.profile_text(a["deck_enemy"], a["view"])
        # Valorous Command 3, Rebounding Throw 2, Astaris Battlemaster 1, Endless Rage 1, Second Wind 1, Rogarth 1
        self.assertIn("- extra attacks and refreshes (9 left): Valorous Command x3 [2 echo]", t)
        self.assertIn("in play: E1 Astaris Battlemaster", t)
        self.assertIn("- forced movement (5 left): Cabra Mauler x3 [4 echo]", t)
        self.assertNotIn("Twinblades Skirmisher x", t)  # 3 printed, 2 on the table, 1 banished
        self.assertIn("damage without a roll", t.splitlines()[-1])  # in the "none" line

    def test_a_class_in_play_only_says_it_once(self):
        """Nothing of its deck left in a class: the count says "in play only" and the units follow with no second
        "in play:" (M38)."""
        c = copy.deepcopy(REAL["low"])
        for x in c["deck_enemy"]["cards"]:
            x["left"] = 0
        c["deck_enemy"]["reuse"] = []
        t = T.profile_text(c["deck_enemy"], c["view"])
        line = next(ln for ln in t.splitlines() if ln.startswith("- extra attacks and refreshes"))
        self.assertTrue(
            line.startswith("- extra attacks and refreshes (in play only): E4 Spellbound Bahig'udjin"), line
        )
        self.assertNotIn("in play:", line)

    def test_every_recorded_enemy_deck(self):
        """Eight Seekers' decks (the recorded two-seat games) with their printed lists: the reply stays within the
        bound and names only cards of that list, units on the table or Legacy skills."""
        seen = set()
        for key, _d, v, _s in recorded_views():
            if key in seen:
                continue
            seen.add(key)
            t = T.profile_text(standard_answer(key, v), v)
            self.assertLessEqual(len(t), 1800, (key, t))
            allowed = set(decks.TAGS["decks"][key]) | {u.get("card") for u in v["units"]}
            allowed |= {s["name"] for s in (v["opp"].get("legacy") or {}).get("skills") or []}
            for nm in re.findall(r"(?:: |; )([A-Z][^;:()\[\]]*?)(?: x\d+)?(?: \[| \(|:|;)", t):
                nm = re.sub(r"^E\d+ ", "", nm.strip())
                if nm in T._db():
                    self.assertIn(nm, allowed, (key, nm))
        self.assertGreaterEqual(len(seen), 3, seen)

    def test_every_standard_deck_renders(self):
        for key in decks.TAGS["decks"]:
            t = T.profile_text(standard_answer(key, {"units": []}), {"units": []})
            self.assertLessEqual(len(t), 1800, key)
            self.assertNotIn("cannot be counted", t, key)

    def test_every_standard_deck_with_its_units_on_the_table(self):
        """The bound with the new class (owner, 2026-12-20): every deck of decks.py, its list still to come and every
        unit of its list on the table at once (each class names more sources in play than any real game)."""
        for key, printed in decks.TAGS["decks"].items():
            db = T._db()
            units = [
                {"id": f"E{i}", "card": n, "hp": 5, "max_hp": 8, "mine": False, "exhausted": False, "x": 0, "z": 0}
                for i, n in enumerate(sorted(printed), 1)
                if (db.get(n) or {}).get("card_type") in ("unit", "seeker")
            ]
            for u in units:
                u["skills"] = ", ".join(
                    f"{s['name']} {s['level']}" if s.get("level") else s["name"]
                    for s in db[u["card"]].get("skills") or []
                )
            v = {"units": units, "opp": {"echo": 9, "hand_size": 5}}
            t = T.profile_text(standard_answer(key, v), v)
            self.assertLessEqual(len(t), 1800, (key, len(t)))
            # the new class has its line, or is named among the classes with nothing
            self.assertIn(T.LABEL["exhaust"], t, key)

    @unittest.skipUnless(GAMES.is_dir(), "the recorded games are local data")
    def test_the_bound_on_every_recorded_answer(self):
        """Every real `deck enemy` answer of the local recorded games, with the view read before it: within 1800."""
        import audit_hints as A

        n = 0
        for g in sorted(p for p in GAMES.iterdir() if (p / "req").is_dir()):
            for s in A.steps_with_deck(g):
                if s["deck"]:
                    t = T.profile_text(s["deck"], s["v"])
                    self.assertLessEqual(len(t), 1800, (g.name, len(t)))
                    n += 1
        self.assertGreater(n, 100)

    def test_an_imported_deck_never_reads_as_counted(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        deck = dict(a["deck_enemy"], standard=False, cards=[])
        t = T.profile_text(deck, a["view"])
        self.assertIn(T.UNKNOWN_LIST, t)
        self.assertNotIn("none left", t)
        self.assertNotRegex(t, r"\(\d+ left\)", "an unknown list is never counted")
        self.assertIn("- none in play (its deck cannot be counted) for:", t)
        self.assertIn("extra attacks and refreshes (in play; its deck cannot be counted)", t)
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["standard"] = False
        t = T.profile_text(c["deck_enemy"], c["view"])
        self.assertIn("(at least 2 left)", t)  # Liastrum Discharge's 2 in its discard

    def test_a_reuse_effect_on_your_discard(self):
        """A reuse note on the agent's own discard (AB.discard_reuse `pile` "yours": Spell Plunder, Ring of Time,
        Reclaim Spell): those cards count as the enemy's, said as in your discard, at the effect's own cost."""
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["reuse"].append(
            {
                "effect": "Spell Plunder",
                "pile": "yours",
                "from": ["a card still to come"],
                "does": "plays a basic or elite spell from an opponent's discard",
                "cards": [{"card": "Unmake", "n": 1}],
                "n": 1,
            }
        )
        t = T.profile_text(c["deck_enemy"], c["view"])
        self.assertIn("Unmake (1 in your discard) [3 echo from the discard]: Deal 10 damage to a unit", t)
        self.assertIn("damage without a roll (7 left)", t)
        u = T.unit_text("M2", c["deck_enemy"], c["view"])  # Griza at 7, enemy echo 9
        self.assertIn(
            "could defeat it alone this round: Unmake (1 in your discard for Spell Plunder) [3 echo from the discard]",
            u,
        )

    def test_unreadable_piles(self):
        self.assertIn("cannot be read now", T.profile_text({"error": "busy"}, REAL["low"]["view"]))
        self.assertIn("cannot be read now", T.unit_text("M2", {}, REAL["low"]["view"]))

    def test_missing_card_data_says_unavailable_never_none(self):
        c = REAL["low"]
        with mock.patch.object(T, "_DB", {}), mock.patch.object(T, "_SKILLS", {}):
            self.assertEqual(T.profile_text(c["deck_enemy"], c["view"]), T.UNAVAILABLE)
            self.assertEqual(T.unit_text("M4", c["deck_enemy"], c["view"]), T.UNAVAILABLE)
            self.assertEqual(T.pointer_units(menu("M2"), c["view"], c["deck_enemy"]), [])

    def test_a_card_outside_the_data_is_named_and_no_none_line_claims_it(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "A Card Nobody Printed", "n": 2, "left": 2})
        t = T.profile_text(c["deck_enemy"], c["view"])
        self.assertIn("outside the card data, not read: A Card Nobody Printed", t)
        self.assertIn("- none among the cards read, for:", t)
        self.assertNotIn("none left", t)

    def test_a_malformed_answer_does_not_raise(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"][0]["left"] = "many"
        c["deck_enemy"]["reuse"][0]["cards"] = [{"card": "Twin Flames", "n": None}]
        self.assertTrue(T.profile_text(c["deck_enemy"], c["view"]).startswith(T.PROFILE_HEAD))


class TestUnit(unittest.TestCase):
    """`threats <own unit>`: this round, on public facts (decision B)."""

    def test_echo_decides_now_or_later(self):
        d, v, deck = state("h3p_s4_102")  # enemy echo 0
        t = T.unit_text("M1", deck, v)
        self.assertIn("this round, enemy echo 0", t)
        for m in re.finditer(r"now: (.*?)(?:; (?:not this round|depends|cannot)|$)", t, re.M):
            self.assertNotIn("echo]", m.group(1), "no card of its deck is payable now (units on the table are)")
        self.assertIn("forced movement: now: E1 Spellbound Gargoyle", t)  # its Pull 6, in play
        self.assertIn("not this round (enemy echo 0): Demanifest [6 echo]", t)
        v["opp"]["echo"] = 6
        t = T.unit_text("M1", deck, v)
        self.assertIn("removal without damage: now: Demanifest [6 echo]", t)

    def test_spell_immunity(self):
        _d, v, deck = state("h3p_s5_118")  # M2 hp 1, Spell Immunity, a relic carrier
        t = T.unit_text("M2", deck, v)
        self.assertIn("its own defences now: Spell Immunity (it may ignore spells)", t)
        self.assertNotIn("could defeat it", t)
        self.assertIn("(it may ignore spells (Spell Immunity))", t)
        v["opp"]["echo"] = 20
        self.assertEqual(T.pointer_units(menu("M2"), v, deck), [], "every source is a spell it may ignore")
        for u in v["units"]:
            if u["id"] == "M2":
                u["skills"] = "Jinx"
        self.assertEqual(T.pointer_units(menu("M2"), v, deck)[0][0], "M2")

    def test_resistance_at_half_health(self):
        d, v, deck = state("h3p_s1_374")  # M1 hp 4/10, Helm of Wrath: Resistance 2 at half health or less
        t = T.unit_text("M1", deck, v)
        self.assertIn("Resistance 2", t)
        self.assertNotIn("could defeat it alone", t)
        self.assertEqual(T.pointer_units(d, v, deck), [])
        f = T.unit_facts("M1", deck, v)
        twin = next(s for s in f["facts"]["no_roll"]["short"] if s["card"] == "Twin Flames")
        self.assertEqual(twin["effective"], 2 + T.amp_now(T.sources(deck, v)) - 2)
        # above half health the Helm's Resistance does not apply
        for u in v["units"]:
            if u["id"] == "M1":
                u["max_hp"] = 7
        self.assertEqual(T.defences(T.own_row("M1", v))["resistance"], 0)

    def test_a_conditional_amount_is_not_a_lethal_verdict(self):
        c = copy.deepcopy(REAL["low"])  # M4 Tragedy of Greed hp 4, enemy echo 9
        t = T.unit_text("M4", c["deck_enemy"], c["view"])
        self.assertNotIn("could defeat it alone this round: Liastrum Discharge", t)
        self.assertIn("(4 if a hit was scored against it during this activation)", t)

    def test_variable_amounts_carry_their_rule(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Liastrum Decimation", "n": 1, "left": 1, "cost": "X"})
        c["deck_enemy"]["cards"].append({"card": "Choice of Brutality", "n": 1, "left": 1, "cost": 3})
        t = T.unit_text("M2", c["deck_enemy"], c["view"])  # Griza at 7, enemy echo 9
        self.assertIn("Liastrum Decimation [X echo] (the amount varies: at most 11, X is the echo it pays)", t)
        self.assertIn(
            "Choice of Brutality [3 echo] (the amount varies: at most 8, the cost of a card from its deck)", t
        )
        lethal = re.search(r"could defeat it alone this round: ([^\n]*?)(?:; each less|$)", t, re.M).group(1)
        self.assertIn("Liastrum Decimation", lethal)  # its stated bound, 11, reaches 7
        self.assertIn("Choice of Brutality", lethal)  # 8, the dearest card on its list, reaches 7
        t = T.unit_text("M2", c["deck_enemy"], dict(c["view"], opp=dict(c["view"]["opp"], echo=5)))
        lethal = re.search(r"could defeat it alone this round: ([^\n]*?)(?:; each less|$)", t, re.M).group(1)
        self.assertNotIn("Liastrum Decimation", lethal)  # X is at most the echo it has, 5
        self.assertIn("Liastrum Decimation [X echo] (the amount varies: at most 5, X is the echo it pays)", t)

    def test_a_seeker_and_the_card_limits(self):
        c = copy.deepcopy(REAL["low"])  # M2 Griza, the Seeker, engaged with E1 and E4
        t = T.unit_text("M2", c["deck_enemy"], c["view"])
        self.assertIn("cannot affect it: Demanifest [6 echo] (a non-Seeker target only)", t)
        c["deck_enemy"]["cards"].append({"card": "Pact of Demise", "n": 1, "left": 1, "cost": 2})
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        self.assertEqual([s["card"] for s in f["facts"]["removal"]["now"]], [], "no Pact takes a Seeker")
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])  # basic, engaged with E2 (Polinore, a Seeker)
        pact = next(s for s in f["facts"]["removal"]["blocked"] if s["card"] == "Pact of Demise")
        self.assertIn("non-Seeker ally of theirs", pact["why"])

    def test_non_fallen(self):
        for key, _d, v, _s in recorded_views():
            fallen = [u for u in v["units"] if u.get("mine") and "Fallen" in (u.get("traits") or [])]
            if key == "vorendal" and fallen:
                deck = standard_answer(key, v)
                deck["cards"].append({"card": "Death's Call", "n": 1, "left": 1, "cost": 5})
                v = dict(v, opp=dict(v["opp"], echo=10))
                f = T.unit_facts(fallen[0]["id"], deck, v)
                self.assertIn("Death's Call", [s["card"] for s in f["facts"]["no_roll"]["blocked"]])
                return
        self.fail("no recorded view with an own Fallen unit against Vorendal")

    def test_persist(self):
        c = copy.deepcopy(REAL["low"])
        for u in c["view"]["units"]:
            if u["id"] == "M4":
                u.update(skills="Jinx, Persist", carrier=True, exhausted=False)
        c["deck_enemy"]["cards"].append({"card": "Unmake", "n": 1, "left": 1, "cost": 5})
        t = T.unit_text("M4", c["deck_enemy"], c["view"])
        self.assertIn("Persist (it may exhaust to survive lethal damage at 1)", t)
        self.assertIn("could deal its health this round: Unmake", t)
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["removal"])])

    def test_claim_range_and_forced_movement(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        a["view"]["husks"][0]["mine"] = ["M1"]
        a["view"]["opp"]["echo"] = 9
        t = T.unit_text("M1", a["deck_enemy"], a["view"])
        self.assertIn("- forced movement: it is in claim range of husk_1; now: Cabra Mauler x3 [4 echo]", t)
        # E4 (Twinblades Skirmisher) has activated this round: its free move and its three attacks are for later
        reach = next(ln for ln in t.splitlines() if ln.startswith("- reach after a move"))
        self.assertIn("now: E2 Twinblades Skirmisher", reach)
        self.assertIn("not this round (enemy echo 9): E4 Twinblades Skirmisher", reach)

    def test_not_a_unit_of_the_seat(self):
        a = AURIC_H3A_S1_151
        self.assertIn("not one of your units", T.unit_text("E1", a["deck_enemy"], a["view"]))
        self.assertIn("not one of your units", T.unit_text("M9", a["deck_enemy"], a["view"]))


def with_row(v: dict, uid: str, **kw) -> dict:
    for u in v["units"]:
        if u["id"] == uid:
            u.update(kw)
    return v


def sources_of(f: dict, key: str, group: str) -> list:
    return [s["card"] for s in f["facts"][key][group]]


class TestThisRoundRules(unittest.TestCase):
    """Fix round 2: each rule of `judge` decides alone in one test (the verifier's T03, T06, T09, T10, T14-T17, T47,
    T48, and the enemy's public hand size)."""

    def test_an_empty_hand_plays_nothing_from_hand(self):
        """The enemy's PUBLIC hand size 0: a card that must come from hand is "later, needs a draw"; a card its reuse
        effect can play from the discard, and what is in play, stay "now"; the pointer does not fire on it."""
        c = copy.deepcopy(REAL["low"])  # enemy echo 9, hand 3 in the real view
        with_row(c["view"], "M4", carrier=True, hp=8, engaged_with=[])
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertIn("Demanifest", sources_of(f, "removal", "now"))
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["removal"])])
        c["view"]["opp"]["hand_size"] = 0
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        later = f["facts"]["removal"]["later"]
        self.assertEqual([(s["card"], s["why"]) for s in later], [("Demanifest", "needs a draw: its hand is empty")])
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [])
        self.assertIn(
            "Demanifest [6 echo] (needs a draw: its hand is empty)", T.unit_text("M4", c["deck_enemy"], c["view"])
        )
        # Liastrum Discharge: 2 copies in its discard, Runefold Acquisition plays one from there (4 echo): still now
        self.assertIn(
            "Liastrum Discharge", [s["card"] for s in f["facts"]["no_roll"]["short"] + f["facts"]["no_roll"]["depends"]]
        )
        a = copy.deepcopy(AURIC_H3A_S1_151)
        a["view"]["opp"].update(hand_size=0, echo=9)
        f = T.unit_facts("M1", a["deck_enemy"], a["view"])
        self.assertIn("Astaris Battlemaster", sources_of(f, "extra", "now"))  # E1 on the table: no hand needed
        self.assertIn("Valorous Command", sources_of(f, "extra", "later"))

    @unittest.skipUnless((GAMES / "strat_pol_s10").is_dir(), "the recorded games are local data")
    def test_the_recorded_empty_hand(self):
        """strat_pol_s10, round 7 (req 451, M1's menu): the enemy's hand is 0, Demanifest in its deck; no pointer."""
        import audit_hints as A

        s = next(
            x
            for x in A.steps_with_deck(GAMES / "strat_pol_s10")
            if x["v"].get("round") == 7 and x["d"].get("type") == "action_choose_action" and x["d"].get("unit") == "M1"
        )
        self.assertEqual(s["v"]["opp"]["hand_size"], 0)
        deck = s["deck"] or A.standard_piles("polinore")
        self.assertNotIn("removal", dict(T.pointer_units(s["d"], s["v"], deck)).get("M1", []))

    def test_the_cheapest_way_it_can_use(self):
        """Liastrum Discharge: 3 from hand, 4 from its discard (Runefold: "spending 1 extra echo"). The enemy picks the
        way, so at echo 3 it is payable from hand; with an empty hand only the discard way is left: 4 > 3."""
        c = copy.deepcopy(REAL["low"])
        c["view"]["opp"]["echo"] = 3
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        nr = f["facts"]["no_roll"]
        self.assertIn("Liastrum Discharge", [s["card"] for s in nr["short"] + nr["depends"] + nr["lethal"]])
        for x in c["deck_enemy"]["cards"]:
            if x["card"] == "Liastrum Discharge":
                x["left"] = 0  # no copy to come: only its discard way is left, at 4
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        ld = next(s for s in f["facts"]["no_roll"]["later"] if s["card"] == "Liastrum Discharge")
        self.assertEqual(ld["why"], "costs 4, the enemy has 3 echo")
        c["view"]["opp"]["echo"] = 4
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertNotIn("Liastrum Discharge", sources_of(f, "no_roll", "later"))

    def test_heavy(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        a["view"]["opp"]["echo"] = 9
        f = T.unit_facts("M1", a["deck_enemy"], a["view"])
        self.assertIn("Cabra Mauler", sources_of(f, "forced", "now"))
        with_row(a["view"], "M1", skills="Onslaught, Max Health, Heavy")
        f = T.unit_facts("M1", a["deck_enemy"], a["view"])
        self.assertEqual(sources_of(f, "forced", "now"), [])
        self.assertIn(
            ("Cabra Mauler", "Heavy: it may ignore a forced movement"),
            [(s["card"], s["why"]) for s in f["facts"]["forced"]["blocked"]],
        )

    def test_shielded_only_while_refreshed(self):
        c = copy.deepcopy(REAL["low"])  # Twin Flames 2 +1 raised = 3
        with_row(c["view"], "M4", carrier=True, hp=3, skills="Jinx, Shielded 2", exhausted=False)
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertEqual(f["defences"]["shielded"], 2)
        # a spell may come after the unit has activated, when Shielded is down (fix round 2026-12-20, F2): still
        # lethal, with the words that say it survives only while refreshed
        twin = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Twin Flames")
        self.assertEqual(twin.get("shield_only"), 2)
        self.assertNotIn("Twin Flames", sources_of(f, "no_roll", "short"))
        with_row(c["view"], "M4", exhausted=True)
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertEqual(f["defences"]["shielded"], 0)
        twin = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Twin Flames")
        self.assertIsNone(twin.get("shield_only"))

    def test_persist_only_while_refreshed(self):
        c = copy.deepcopy(REAL["low"])
        with_row(c["view"], "M4", carrier=True, hp=3, skills="Jinx, Persist", exhausted=False, engaged_with=[])
        c["view"]["opp"]["echo"] = 5  # Demanifest (6) out of reach: only the damage reason is left
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [])
        with_row(c["view"], "M4", exhausted=True)
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["no_roll"])])

    def test_pacts_rank_rule_decides(self):
        """Pact of Demise: "Defeat a non-Seeker ally you own and an enemy of the same rank or lower that are engaged
        with each other". Its "non-Seeker" is the caster's own ally; the rank rule decides, for a Seeker too."""
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Pact of Demise", "n": 1, "left": 1, "cost": 2})
        e3 = next(u for u in c["view"]["units"] if u["id"] == "E3")  # Akhenzan Shieldmage, elite, not a Seeker
        self.assertIn("elite", e3["traits"])
        with_row(c["view"], "M4", traits=["elite", "melee"], engaged_with=["E3"])
        self.assertIn("Pact of Demise", sources_of(T.unit_facts("M4", c["deck_enemy"], c["view"]), "removal", "now"))
        e3["traits"] = ["basic", "melee+ranged"]  # its ally now of a LOWER rank than M4: the rank rule alone blocks
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        pact = next(s for s in f["facts"]["removal"]["blocked"] if s["card"] == "Pact of Demise")
        self.assertEqual(pact["why"], "it needs an engaged non-Seeker ally of theirs of its rank or higher")
        # the Seeker, engaged with E1 and E4: the rank rule, with its true reason
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        pact = next(s for s in f["facts"]["removal"]["blocked"] if s["card"] == "Pact of Demise")
        self.assertIn("(no non-Seeker unit is legendary)", pact["why"])
        self.assertNotIn("a non-Seeker target only", pact["why"])

    def test_dire_only_on_the_unit_engaged_with_it(self):
        key, _d, v, _s = next(
            x
            for x in recorded_views()
            if x[0] == "ingor" and any(u.get("card") == "Cursehost Boar" for u in x[2]["units"] if not u.get("mine"))
        )
        v = copy.deepcopy(v)
        boar = next(u for u in v["units"] if u.get("card") == "Cursehost Boar" and not u.get("mine"))
        own = next(u for u in v["units"] if u.get("mine"))
        deck = standard_answer(key, v)
        own["engaged_with"] = []
        f = T.unit_facts(own["id"], deck, v)
        self.assertIn(
            (boar["id"], "only to a unit engaged with it"),
            [(s.get("unit"), s["why"]) for s in f["facts"]["no_roll"]["blocked"]],
        )
        own["engaged_with"] = [boar["id"]]
        f = T.unit_facts(own["id"], deck, v)
        nr = f["facts"]["no_roll"]
        dire = [s for s in nr["short"] + nr["lethal"] if s.get("unit") == boar["id"]]
        self.assertEqual(len(dire), 1)
        # judged and shown by its own sentence, not the Death Throes sentence before it
        self.assertEqual(
            dire[0]["phrase"], "Whenever an enemy engaged with this unit activates, that enemy suffers 1 damage"
        )
        self.assertEqual(dire[0]["amount"], 1)

    def test_an_activated_unit_moves_nobody_this_round(self):
        c = copy.deepcopy(REAL["action_plain"])  # E3 and E4 Momentum Weaver (Knockback 5, Pull 5) on the table
        v, deck = c["view"], c["deck_enemy"]
        uid = next(u["id"] for u in v["units"] if u.get("mine"))
        f = T.unit_facts(uid, deck, v)
        self.assertIn("E3", [s.get("unit") for s in f["facts"]["forced"]["now"]])
        with_row(v, "E3", exhausted=True)
        f = T.unit_facts(uid, deck, v)
        self.assertNotIn("E3", [s.get("unit") for s in f["facts"]["forced"]["now"]])
        self.assertIn(
            ("E3", "it has activated this round"), [(s.get("unit"), s["why"]) for s in f["facts"]["forced"]["later"]]
        )

    def test_a_position_is_stated_never_judged(self):
        """Cursehost Boar's Death Throes ("units within 3 inches suffer 3 damage"): "depends", never a verdict."""
        key, _d, v, _s = next(x for x in recorded_views() if x[0] == "ingor")
        v = copy.deepcopy(v)
        own = next(u for u in v["units"] if u.get("mine"))
        own.update(hp=2, engaged_with=[])
        f = T.unit_facts(own["id"], standard_answer(key, v), v)
        dep = {s["card"]: s["why"] for s in f["facts"]["no_roll"]["depends"] if s["kind"] == "deck"}
        self.assertEqual(dep.get("Cursehost Boar"), "if: within 3 inches")
        self.assertNotIn("Cursehost Boar", sources_of(f, "no_roll", "lethal"))

    def test_essence_burst_and_retribution_depend(self):
        key, _d, v, _s = next(x for x in recorded_views() if x[0] == "griza")  # the enemy's Legacy is Ihreniv
        f = T.unit_facts(next(u["id"] for u in v["units"] if u.get("mine")), standard_answer(key, v), v)
        # S350 (step 13 M1): Essence Burst is judged by the units engaged with this one: no wounded unit of theirs
        # engaged with it (the recorded view), not now
        nr = f["facts"]["no_roll"]
        self.assertNotIn("Essence Burst", [s["card"] for s in nr["depends"] + nr["now"]])
        self.assertIn(
            ("Essence Burst", "no wounded unit of theirs is engaged with it (its heal must heal one)"),
            [(s["card"], s["why"]) for s in nr["blocked"]],
        )
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Retribution", "n": 1, "left": 1, "cost": 3})
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        dep = {s["card"]: s["why"] for s in f["facts"]["no_roll"]["depends"]}
        self.assertEqual(dep.get("Retribution"), "only if this unit attacks")
        self.assertNotIn("Retribution", sources_of(f, "no_roll", "now"))


def add_row(v: dict, **kw) -> dict:
    row = {"mine": True, "exhausted": False, "traits": ["basic", "melee"], "skills": "", "x": 0, "z": 0}
    row.update(kw)
    v["units"].append(row)
    return row


def no_roll_line(t: str) -> str:
    return next(ln for ln in t.splitlines() if ln.startswith("- damage without a roll"))


class TestSuffersDamage(unittest.TestCase):
    """Owner's ruling 2026-12-20: Resistance and Shielded reduce "suffers N damage" (Dire, Death Throes, Hazardous) as
    they reduce "deal N", unless the effect's own text says otherwise. As the engine does: every such damage goes
    through Combat.apply_damage, whose pipeline runs the reduction handlers (effects/templates.lua) whatever the
    source; Shielded only while the unit is refreshed, and a unit is exhausted when its activation starts, so damage on
    its own activation start (Dire, Noxious Fumes) or as it enters terrain meets no Shielded."""

    def dire_state(self, skills: str, hp: int, exhausted: bool = False) -> tuple:
        c = copy.deepcopy(REAL["low"])
        add_row(
            c["view"],
            id="E9",
            card="Bloodfeast Raptor",
            hp=8,
            max_hp=8,
            mine=False,
            skills="Dire 3",
            engaged_with=["M4"],
        )
        with_row(c["view"], "M4", skills=skills, hp=hp, engaged_with=["E2", "E9"], exhausted=exhausted)
        return c["deck_enemy"], c["view"]

    def test_resistance_reduces_dire(self):
        deck, v = self.dire_state("Jinx, Resistance 1", 3)
        f = T.unit_facts("M4", deck, v)
        dire = next(s for s in f["facts"]["no_roll"]["short"] if s.get("unit") == "E9")
        self.assertEqual(dire["effective"], 2)
        t = T.unit_text("M4", deck, v)
        self.assertNotIn("not settled by the text", t)
        self.assertIn("E9 Bloodfeast Raptor (3 -1 its own reduction = 2)", t)
        deck, v = self.dire_state("Jinx, Resistance 1", 2)
        self.assertIn("E9", [s.get("unit") for s in T.unit_facts("M4", deck, v)["facts"]["no_roll"]["lethal"]])

    def test_shielded_never_meets_damage_on_its_own_activation_start(self):
        deck, v = self.dire_state("Jinx, Shielded 2", 3, exhausted=False)
        f = T.unit_facts("M4", deck, v)
        self.assertEqual(f["defences"]["shielded"], 2)
        self.assertIn("E9", [s.get("unit") for s in f["facts"]["no_roll"]["lethal"]], "Dire 3 on hp 3: no Shielded")
        dire = next(s for s in f["facts"]["no_roll"]["lethal"] if s.get("unit") == "E9")
        self.assertIsNone(dire.get("shield_only"), "its own activation start: Shielded never holds")
        # a spell: Shielded takes 2 off only while the unit stays refreshed, and the enemy may cast it after the unit
        # has activated (fix round 2026-12-20, F2): Twin Flames 2 +1 raised = 3 is lethal, and says so
        twin = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Twin Flames")
        self.assertEqual(twin["effective"], 3)
        self.assertEqual(twin["shield_only"], 2)
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertTrue(line.startswith("- damage without a roll: could defeat it alone this round: "), line)
        self.assertIn("Twin Flames x3 [2 echo] (2 +1 raised = 3; survives only while refreshed (Shielded 2))", line)
        self.assertNotIn("each less than its health: Twin Flames", line)
        self.assertNotIn("its own reduction", line)

    def test_a_varying_amount_lethal_but_for_shielded_says_so(self):
        """Liastrum Decimation, X at most the echo 2, +1 raised = 3, on hp 3 with Shielded 2 refreshed: lethal, and it
        survives only while refreshed (F2, the bound's own branch)."""
        deck, v = self.dire_state("Jinx, Shielded 2", 3, exhausted=False)
        v["opp"]["echo"] = 2
        deck["cards"].append({"card": "Liastrum Decimation", "n": 1, "left": 1, "cost": "X"})
        f = T.unit_facts("M4", deck, v)
        dec = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Liastrum Decimation")
        self.assertEqual(dec["shield_only"], 2)
        self.assertIn(
            "Liastrum Decimation [X echo] (the amount varies: at most 2, X is the echo it pays; survives only while "
            "refreshed "
            "(Shielded 2))",
            T.unit_text("M4", deck, v),
        )

    def test_shielded_is_never_shown_on_damage_at_its_own_activation_start(self):
        """Dire 3 on a refreshed Shielded 2 unit at hp 4: less than its health, shown with no reduction (M37)."""
        deck, v = self.dire_state("Jinx, Shielded 2", 4, exhausted=False)
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertIn("E9 Bloodfeast Raptor (3)", line)
        self.assertNotIn("E9 Bloodfeast Raptor (3 -2 its own reduction", line)

    def test_entering_terrain_meets_no_shielded(self):
        """Hazardous on entering alone (its own move): Resistance only (M30; the printed Hazardous text also says
        "starting their activation", so "entering" needs its own test)."""
        d = {"resistance": 1, "shielded": 2}
        self.assertEqual(T.reduction({"text": "non-flying units entering this terrain suffer 3 damage"}, d), 1)

    def test_the_reduction_rule_by_text(self):
        d = {"resistance": 1, "shielded": 2}
        dire = T.skill_text("Dire", 3)
        throes = T.skill_text("Death Throes", 3)
        hazard = T.skill_text("Hazardous", 3)
        self.assertIn("activates", dire)
        self.assertEqual(T.reduction({"text": dire}, d), 1)  # its own activation start: exhausted
        self.assertEqual(T.reduction({"text": hazard}, d), 1)  # starting its activation, or entering
        self.assertEqual(T.reduction({"text": throes}, d), 3)  # another unit's defeat: Shielded if refreshed
        self.assertEqual(T.reduction({"text": "Deal 5 damage to a unit"}, d), 3)
        # the effect's own text says otherwise; a Relentless dealer (lua/combat.lua Combat.is_relentless)
        self.assertEqual(T.reduction({"text": "Deal 3 damage to a unit. That damage cannot be reduced"}, d), 0)
        self.assertEqual(T.reduction({"text": dire, "relentless": True}, d), 0)

    def test_a_relentless_unit_on_the_table(self):
        deck, v = self.dire_state("Jinx, Resistance 1", 3)
        with_row(v, "E9", skills="Dire 3, Relentless")
        f = T.unit_facts("M4", deck, v)
        self.assertIn("E9", [s.get("unit") for s in f["facts"]["no_roll"]["lethal"]])


class TestAlliedAbsorbs(unittest.TestCase):
    """Owner's ruling 2026-12-20: allied absorbs count in the no-roll verdicts wherever the engine applies them.
    Protection (templates.lua _create_protection_handler) and Martyr's Vexillum (legacies.lua) answer every damage
    applied with a continuation channel (Combat.apply_damage's 4-argument form: spells, skills, Dire, Death Throes on
    an async defeat, Hazardous on the unit's own move); the Guardian's Aegis area Resistance is a reduction handler and
    meets every damage. The view carries no base sizes, line of effect or Protection uses, so the range is stated as a
    condition and the verdict stays "could defeat it", with "unless" and the ally named."""

    def lethal_state(self, hp: int = 2) -> tuple:
        c = copy.deepcopy(REAL["low"])  # Twin Flames 2 +1 raised = 3 on M4
        with_row(c["view"], "M4", hp=hp)
        return c["deck_enemy"], c["view"]

    def test_protection_is_named_with_its_condition(self):
        deck, v = self.lethal_state()
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=6, max_hp=12, skills="Protection 1, Resistance 1")
        t = T.unit_text("M4", deck, v)
        line = no_roll_line(t)
        self.assertIn("could defeat it alone this round: ", line)
        self.assertIn("Twin Flames x3 [2 echo] (2 +1 raised = 3)", line)
        self.assertIn("unless absorbed: M9 Protection 1 (if within 1 inch of it, with an absorb left)", line)
        self.assertLessEqual(len(t), 1800)

    def test_an_absorber_too_weak_to_save_it_is_not_named(self):
        deck, v = self.lethal_state()
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=1, max_hp=12, skills="Protection 1")
        self.assertNotIn("unless absorbed", T.unit_text("M4", deck, v))  # 3: 1 absorbed, 2 still reach hp 2

    def test_martyrs_vexillum_by_its_printed_range(self):
        deck, v = self.lethal_state()
        add_row(v, id="M9", card="Disgraced Kinship", hp=5, max_hp=10, skills="Onslaught", att=["Martyr's Vexillum"])
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertIn("M9 Martyr's Vexillum (if within 3 inches of it)", line)

    def test_an_area_resistance_is_subtracted_with_its_condition(self):
        deck, v = self.lethal_state(hp=3)
        add_row(v, id="M9", card="Spellbound Gargoyle", hp=8, max_hp=8, skills="Resistance 1", att=["Guardian's Aegis"])
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertIn("Twin Flames x3 [2 echo] (2 +1 raised = 3)", line)
        self.assertTrue(line.endswith("; 1 less if within 1 inch of M9 (Guardian's Aegis: area Resistance 1)"), line)
        # Unmake's 10 less 1 still reaches 3: the area saves it from the others only
        deck["cards"].append({"card": "Unmake", "n": 1, "left": 1, "cost": 5})
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertIn("Unmake [5 echo] (10 +1 raised = 11)", line)
        # the shorter side is named, never the lethal list again (fix round 2026-12-20, F1)
        self.assertIn(
            "1 less if within 1 inch of M9 (Guardian's Aegis: area Resistance 1), not enough for: Unmake", line
        )

    def test_an_area_save_counts_the_units_own_reduction(self):
        """Resistance 1, hp 5, Ymirian Rage 5 +1 raised = 6: 5 reaches 5, so lethal; with the Aegis 6 -1 -1 = 4, so
        saved. Leaving out the unit's own Resistance (6 -1 = 5) would name no area (M42)."""
        deck, v = self.lethal_state(hp=5)
        with_row(v, "M4", skills="Jinx, Resistance 1")
        deck["cards"].append({"card": "Ymirian Rage", "n": 1, "left": 1, "cost": 3})  # "Deal 5 damage to a unit"
        add_row(v, id="M9", card="Spellbound Gargoyle", hp=8, max_hp=8, skills="Resistance 1", att=["Guardian's Aegis"])
        f = T.unit_facts("M4", deck, v)
        rage = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Ymirian Rage")
        self.assertEqual([a["unit"] for a in rage["area_saves"]], ["M9"])
        self.assertIn("1 less if within 1 inch of M9", no_roll_line(T.unit_text("M4", deck, v)))

    def test_no_area_save_for_damage_that_cannot_be_reduced(self):
        """A source whose own text says the damage cannot be reduced: no area Resistance named (M43)."""
        _deck, v = self.lethal_state(hp=5)
        add_row(v, id="M9", card="Spellbound Gargoyle", hp=8, max_hp=8, skills="Resistance 1", att=["Guardian's Aegis"])
        row = T.own_row("M4", v)
        s = {"card": "X", "kind": "deck", "raw": 5, "text": "Deal 5 damage to a unit. That damage cannot be reduced"}
        T._absorbed([s], row, v, T.defences(row), 5)
        self.assertEqual(s["area_saves"], [])
        self.assertEqual(T._absorb_words([s]), [])

    def test_the_spell_raise_counts_in_the_absorb(self):
        """Liastrum Decimation, X at most the echo 5, +1 raised: 6 on hp 2. An absorber at hp 4 leaves 2, which still
        reaches 2, so it is not named; without the raise it would be (M34)."""
        deck, v = self.lethal_state(hp=2)
        v["opp"]["echo"] = 5
        deck["cards"].append({"card": "Liastrum Decimation", "n": 1, "left": 1, "cost": "X"})
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=4, max_hp=12, skills="Protection 1")
        f = T.unit_facts("M4", deck, v)
        dec = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Liastrum Decimation")
        self.assertEqual(dec["raw"], 6)
        self.assertEqual(dec["saved_by"], [])
        with_row(v, "M9", hp=5)  # 6 -5 = 1 < 2: this one saves it
        dec = next(
            s for s in T.unit_facts("M4", deck, v)["facts"]["no_roll"]["lethal"] if s["card"] == "Liastrum Decimation"
        )
        self.assertEqual([a["unit"] for a in dec["saved_by"]], ["M9"])

    def test_a_defeated_ally_absorbs_nothing(self):
        """An ally at hp 0 in the view: never named (M35). A Protection at hp 0 could never save by the arithmetic alone
        (it absorbs up to its health), so the case that needs the check is an area Resistance: Twin Flames 3 on hp 3,
        which a live Aegis bearer would bring to 2."""
        deck, v = self.lethal_state(hp=3)
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=0, max_hp=12, skills="Protection 1")
        add_row(
            v, id="M10", card="Spellbound Gargoyle", hp=0, max_hp=8, skills="Resistance 1", att=["Guardian's Aegis"]
        )
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertNotIn("unless absorbed", line)
        self.assertNotIn("less if within", line)
        with_row(v, "M10", hp=8)  # alive: named
        self.assertIn("1 less if within 1 inch of M10", no_roll_line(T.unit_text("M4", deck, v)))

    def test_the_absorb_is_taken_before_the_units_own_reduction(self):
        """FAQ p34 and templates.lua (`unreduced = payload.amount + target_reduction`, the absorb taken from it): the
        absorb comes off the figure BEFORE the target's own reductions. Resistance 1, hp 4, Ymirian Rage 5 +1 raised = 6
        (5 after Resistance: lethal), an absorber at hp 1: 6 -1 -1 = 4 still reaches 4, so it is not named. Taking the
        absorb off the reduced 5 would give 3 and name an ally that does not save it (M44, the costly direction)."""
        deck, v = self.lethal_state(hp=4)
        with_row(v, "M4", skills="Jinx, Resistance 1")
        deck["cards"].append({"card": "Ymirian Rage", "n": 1, "left": 1, "cost": 3})
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=1, max_hp=12, skills="Protection 1")
        f = T.unit_facts("M4", deck, v)
        rage = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Ymirian Rage")
        self.assertEqual(rage["raw"], 6)
        self.assertEqual(rage["saved_by"], [])
        self.assertNotIn("unless absorbed", T.unit_text("M4", deck, v))
        with_row(v, "M9", hp=2)  # 6 -2 -1 = 3 < 4: this one saves it
        rage = next(s for s in T.unit_facts("M4", deck, v)["facts"]["no_roll"]["lethal"] if s["card"] == "Ymirian Rage")
        self.assertEqual([a["unit"] for a in rage["saved_by"]], ["M9"])

    def test_an_absorb_that_saves_only_with_shielded_is_not_named(self):
        """Twin Flames 3 on hp 2, Shielded 2 refreshed, an absorber at hp 1: 3 -1 = 2 still reaches 2 once Shielded is
        down, so it is not named (fix round 2026-12-20, F2: a save never rests on Shielded)."""
        deck, v = self.lethal_state(hp=2)
        with_row(v, "M4", skills="Jinx, Shielded 2", exhausted=False)
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=1, max_hp=12, skills="Protection 1")
        f = T.unit_facts("M4", deck, v)
        twin = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Twin Flames")
        self.assertEqual(twin["shield_only"], 2)
        self.assertEqual(twin["saved_by"], [])

    def test_a_long_lethal_list_keeps_its_verdict_and_counts_the_rest(self):
        """Five sources that could defeat a unit at hp 1: four named after the verdict, the fifth counted (F1)."""
        deck, v = self.lethal_state(hp=1)
        for card, cost in (("Unmake", 5), ("Ymirian Rage", 3), ("Liastrum Decimation", "X")):
            deck["cards"].append({"card": card, "n": 1, "left": 1, "cost": cost})
        f = T.unit_facts("M4", deck, v)
        names = [s["card"] for s in f["facts"]["no_roll"]["lethal"]]
        self.assertEqual(len(names), 5, names)
        line = no_roll_line(T._unit_render(f, deck, v, T.UNIT_STEPS[0]))
        self.assertTrue(line.startswith("- damage without a roll: could defeat it alone this round: "), line)
        self.assertIn("; +1 more (1 copy)", line)
        self.assertEqual(sum(1 for n in names if n in line), 4, line)

    def test_absorbers_are_capped_and_the_lethal_list_is_never_repeated(self):
        """Four allies that each save the unit from all but Unmake: the shorter side once, "the same" after it, three
        named and the rest counted (fix round 2026-12-20, F1)."""
        deck, v = self.lethal_state(hp=2)
        deck["cards"].append({"card": "Unmake", "n": 1, "left": 1, "cost": 5})
        for i in range(4):
            add_row(v, id=f"M{9 + i}", card="Akhenzan Shieldmage", hp=6, max_hp=12, skills="Protection 1")
        line = no_roll_line(T.unit_text("M4", deck, v))
        self.assertIn(
            "unless absorbed: M9 Protection 1 (if within 1 inch of it, with an absorb left, not enough for: Unmake), "
            "M10 Protection 1 (if within 1 inch of it, with an absorb left, the same), "
            "M11 Protection 1 (if within 1 inch of it, with an absorb left, the same), +1 more",
            line,
        )
        self.assertEqual(line.count("Twin Flames"), 1, line)

    def test_every_deck_in_the_worst_case_state_stays_within_the_bound(self):
        """Every deck of decks.py as the enemy's list, every copy left, echo 12, against a unit at hp 2 with Resistance
        1 and none, one or two Protection allies (the first with Martyr's Vexillum and Guardian's Aegis): within 1800,
        and the verdict first on the line whenever a source could defeat it (fix round 2026-12-20, F1)."""
        db = T._db()
        states = []
        for key, printed in decks.TAGS["decks"].items():
            for n_prot in (0, 1, 2):
                c = copy.deepcopy(REAL["low"])
                v = c["view"]
                deck = dict(c["deck_enemy"])
                deck["cards"] = [
                    {"card": n, "n": k, "left": k, "cost": db[n].get("echo_cost")}
                    for n, k in printed.items()
                    if n in db
                ]
                with_row(v, "M4", hp=2, skills="Jinx, Resistance 1")
                v["opp"]["echo"] = 12
                for i in range(n_prot):
                    add_row(
                        v,
                        id=f"M{9 + i}",
                        card="Gateway Guardian",
                        hp=3 + 3 * i,
                        max_hp=12,
                        traits=["elite"],
                        skills="Protection 2, Resistance 1",
                        att=["Martyr's Vexillum", "Guardian's Aegis"] if i == 0 else [],
                    )
                states.append((key, n_prot, deck, v))
        for key, n_prot, deck, v in states:
            t = T.unit_text("M4", deck, v)
            self.assertLessEqual(len(t), 1800, (key, n_prot, len(t)))
            if T.unit_facts("M4", deck, v)["facts"].get("no_roll", {}).get("lethal"):
                self.assertTrue(
                    no_roll_line(t).startswith("- damage without a roll: could defeat it alone this round: "),
                    (key, n_prot),
                )
        # the last step, the floor the reply falls back to, keeps a wide margin (measured: 1,326 at most)
        for key, n_prot, deck, v in states:
            f = T.unit_facts("M4", deck, v)
            self.assertLessEqual(len(T._unit_render(f, deck, v, T.UNIT_STEPS[-1])), 1500, (key, n_prot))

    def test_every_deck_with_its_units_on_the_table_stays_within_the_bound(self):
        """Every unit of a deck's list on the table at once beside its list still to come (more sources in each group
        than any real game): within 1800 at the last step at worst."""
        db = T._db()
        for key, printed in decks.TAGS["decks"].items():
            c = copy.deepcopy(REAL["low"])
            v = c["view"]
            for i, n in enumerate(sorted(printed), 20):
                if (db.get(n) or {}).get("card_type") in ("unit", "seeker"):
                    skills = ", ".join(
                        f"{s['name']} {s['level']}" if s.get("level") else s["name"] for s in db[n].get("skills") or []
                    )
                    add_row(v, id=f"E{i}", card=n, hp=5, max_hp=8, mine=False, skills=skills, engaged_with=["M4"])
            with_row(v, "M4", hp=2, engaged_with=[f"E{i}" for i in range(20, 20 + len(printed))])
            v["opp"]["echo"] = 12
            t = T.unit_text("M4", standard_answer(key, v), v)
            self.assertLessEqual(len(t), 1800, (key, len(t)))

    def test_no_absorb_for_a_relentless_dealer_and_none_from_the_unit_itself(self):
        deck, v = self.lethal_state()
        with_row(v, "M4", skills="Jinx, Protection 1")
        self.assertNotIn("unless absorbed", T.unit_text("M4", deck, v))
        add_row(v, id="E9", card="Bloodfeast Raptor", hp=8, max_hp=8, mine=False, skills="Dire 3, Relentless")
        with_row(v, "M4", engaged_with=["E2", "E9"], skills="Jinx")
        add_row(v, id="M9", card="Akhenzan Shieldmage", hp=6, max_hp=12, skills="Protection 1")
        f = T.unit_facts("M4", deck, v)
        dire = next(s for s in f["facts"]["no_roll"]["lethal"] if s.get("unit") == "E9")
        self.assertEqual(dire.get("saved_by"), [])
        twin = next(s for s in f["facts"]["no_roll"]["lethal"] if s["card"] == "Twin Flames")
        self.assertEqual([a["unit"] for a in twin["saved_by"]], ["M9"])


class TestExhaustClass(unittest.TestCase):
    """The new class (owner, 2026-12-20): a card or skill whose printed text exhausts an enemy unit; an exhausted unit
    loses its activation this round."""

    def test_the_class_is_listed_and_judged_for_a_unit(self):
        self.assertIn("exhaust", T.LABEL)
        self.assertIn("exhaust", T.UNIT_CLASSES)

    def test_the_agent_is_shown_every_class_by_its_label(self):
        """The handbook's lookups section and the MCP tool description (both shown only with the switch on) name every
        class, in the order and words the replies use (fix round 2026-12-20, F7)."""
        import mcp_server

        labels = [lab for _k, lab in T.CLASSES]
        for where, text in (("lookups_help", C.lookups_help()), ("mcp", mcp_server.LOOKUP_DESCRIPTIONS["threats"])):
            flat = re.sub(r"\s+", " ", text)
            self.assertIn("(" + ", ".join(labels) + ")", flat, where)

    def test_dark_bindings_takes_a_basic_unit_only(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Dark Bindings", "n": 1, "left": 1, "cost": 2})
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])  # basic, refreshed
        self.assertIn("Dark Bindings", sources_of(f, "exhaust", "now"))
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])  # Griza: legendary
        db = next(s for s in f["facts"]["exhaust"]["blocked"] if s["card"] == "Dark Bindings")
        self.assertEqual(db["why"], "a basic target only")
        with_row(c["view"], "M4", exhausted=True)
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        db = next(s for s in f["facts"]["exhaust"]["blocked"] if s["card"] == "Dark Bindings")
        self.assertEqual(db["why"], "it is already exhausted")
        self.assertIn("- exhausting a unit:", T.unit_text("M4", c["deck_enemy"], c["view"]))

    def test_twisted_charity_needs_five_missing_health(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Twisted Charity", "n": 1, "left": 1, "cost": 3})
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])  # hp 4 of 8: it would recover 4
        tc = next(s for s in f["facts"]["exhaust"]["blocked"] if s["card"] == "Twisted Charity")
        self.assertEqual(tc["why"], "it would recover less than 5 health")
        with_row(c["view"], "M4", hp=3)
        self.assertIn("Twisted Charity", sources_of(T.unit_facts("M4", c["deck_enemy"], c["view"]), "exhaust", "now"))
        # "a non-Seeker refreshed unit": the Seeker is out
        with_row(c["view"], "M2", hp=2)
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        tc = next(s for s in f["facts"]["exhaust"]["blocked"] if s["card"] == "Twisted Charity")
        self.assertEqual(tc["why"], "a non-Seeker target only")

    def test_overwhelm_depends_on_its_attack_and_the_rank(self):
        c = copy.deepcopy(REAL["low"])
        add_row(
            c["view"],
            id="E9",
            card="Reckless Researcher",
            hp=8,
            max_hp=8,
            mine=False,
            skills="Overwhelm",
            traits=["elite", "melee+ranged"],
        )
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])  # basic: of its rank or lower
        ow = next(s for s in f["facts"]["exhaust"]["depends"] if s.get("unit") == "E9")
        self.assertEqual(ow["why"], "if its ranged attack targets it")
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])  # legendary
        ow = next(s for s in f["facts"]["exhaust"]["blocked"] if s.get("unit") == "E9")
        self.assertEqual(ow["why"], "only a defender of its rank or lower")

    def test_entrap_the_mind_is_forced_movement_and_heavy_does_not_stop_it(self):
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Entrap the Mind", "n": 1, "left": 1, "cost": 6})
        with_row(c["view"], "M4", skills="Jinx, Heavy")
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertIn("Entrap the Mind", sources_of(f, "forced", "now"))
        self.assertIn("Momentum Weaver", sources_of(f, "forced", "blocked"))  # a push: Heavy may ignore it

    def test_a_retaliation_is_only_if_it_is_attacked(self):
        c = copy.deepcopy(REAL["low"])  # E4: Counterattack, Riposte, engaged with M2
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        dep = {(s.get("unit"), s["why"]) for s in f["facts"]["extra"]["depends"]}
        self.assertIn(("E4", "only if this unit attacks it and scores a hit"), dep)
        self.assertIn(("E4", "only if this unit attacks it and scores a graze"), dep)  # Riposte (M23)
        with_row(c["view"], "E4", exhausted=True)  # it retaliates whether refreshed or exhausted
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        self.assertIn("E4", [s.get("unit") for s in f["facts"]["extra"]["depends"]])

    def test_a_retaliation_from_a_unit_not_on_the_table(self):
        """Brighthold Custodian still in its deck: it applies once that unit is in play, never "attacks it" as if it
        stood there (fix round 2026-12-20, F5)."""
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Brighthold Custodian", "n": 1, "left": 1, "cost": 4})
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        bc = next(s for s in f["facts"]["extra"]["depends"] if s["card"] == "Brighthold Custodian")
        self.assertEqual(bc["why"], "once that unit is in play: if this unit attacks it and scores a graze")

    def test_dark_bindings_with_no_rank_shown_depends(self):
        """A row with no rank trait is never called safe from "Exhaust a basic enemy" (fix round 2026-12-20, F3)."""
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Dark Bindings", "n": 1, "left": 1, "cost": 2})
        with_row(c["view"], "M4", traits=["melee"])
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        db = next(s for s in f["facts"]["exhaust"]["depends"] if s["card"] == "Dark Bindings")
        self.assertEqual(db["why"], "only a basic unit, and its rank is not shown")
        self.assertNotIn("Dark Bindings", sources_of(f, "exhaust", "blocked"))

    def test_overwhelm_from_the_deck_reads_its_printed_rank(self):
        """Reckless Researcher still in its deck (printed elite): Griza, legendary, is out of reach; a basic unit
        depends on its attack (fix round 2026-12-20, F4)."""
        c = copy.deepcopy(REAL["low"])
        c["deck_enemy"]["cards"].append({"card": "Reckless Researcher", "n": 1, "left": 1, "cost": 6})
        self.assertEqual(T._db()["Reckless Researcher"]["rank"], "elite")
        f = T.unit_facts("M2", c["deck_enemy"], c["view"])
        rr = next(s for s in f["facts"]["exhaust"]["blocked"] if s["card"] == "Reckless Researcher")
        self.assertEqual(rr["why"], "only a defender of its rank or lower")
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        rr = next(s for s in f["facts"]["exhaust"]["depends"] if s["card"] == "Reckless Researcher")
        self.assertEqual(rr["why"], "if its ranged attack targets it")

    def test_an_activated_exhauster_waits_for_the_next_round(self):
        """Reckless Researcher on the table and already activated: "not this round", with its reason (M29)."""
        c = copy.deepcopy(REAL["low"])
        add_row(
            c["view"],
            id="E9",
            card="Reckless Researcher",
            hp=8,
            max_hp=8,
            mine=False,
            skills="Overwhelm",
            traits=["elite", "melee+ranged"],
            exhausted=True,
        )
        f = T.unit_facts("M4", c["deck_enemy"], c["view"])
        self.assertIn(
            ("E9", "it has activated this round"), [(s.get("unit"), s["why"]) for s in f["facts"]["exhaust"]["later"]]
        )


class TestPointerAudit(unittest.TestCase):
    """audit_hints.live_check, the `--pointer` audit's own re-check of a pointer line (decision B)."""

    def test_the_live_check(self):
        import audit_hints as A

        c = copy.deepcopy(REAL["low"])  # enemy echo 9: Demanifest (6) live for M4 (basic, not a Seeker)
        self.assertEqual(A.live_check("M4", ["removal"], menu("M4"), c["view"], c["deck_enemy"]), ["removal"])
        c["view"]["opp"]["echo"] = 5
        self.assertEqual(A.live_check("M4", ["removal"], menu("M4"), c["view"], c["deck_enemy"]), [])
        _d, v, deck = state("h3p_s5_118")  # every source a spell; M2 has Spell Immunity
        v["opp"]["echo"] = 20
        self.assertEqual(A.live_check("M2", ["no_roll", "removal"], menu("M2"), v, deck), [])
        # a Seeker: Demanifest names a non-Seeker unit
        c = copy.deepcopy(REAL["low"])
        self.assertEqual(A.live_check("M2", ["removal"], menu("M2"), c["view"], c["deck_enemy"]), [])
        # an empty hand (public): a card from hand is not live this round
        c["view"]["opp"]["hand_size"] = 0
        self.assertEqual(A.live_check("M4", ["removal"], menu("M4"), c["view"], c["deck_enemy"]), [])
        # Helm of Wrath read by its printed phrase: Resistance 2 only at half health or less
        d, v, deck = state("h3p_s1_374")  # M1 at half health: Twin Flames 2 +1 raised -2 = 1
        v["opp"]["echo"] = 9
        with_row(v, "M1", hp=3)
        self.assertEqual(A.live_check("M1", ["no_roll"], d, v, deck), [])
        with_row(v, "M1", hp=3, max_hp=5)  # above half: the item's Resistance is off, 2 +1 = 3 reaches 3
        self.assertEqual(A.live_check("M1", ["no_roll"], d, v, deck), ["no_roll"])
        self.assertNotIn("Helm of Wrath", Path(A.__file__).read_text(encoding="utf-8"))


class TestAuditStandIn(unittest.TestCase):
    """The audit's stand-in for a `deck enemy` answer the record lacks: the printed list less the cards the record's
    public lines show leaving (fix round 2: base_morrida_s1's Unmake, bid for the initiative, stayed counted)."""

    # lines verbatim from the recorded games (Blue = player2, the enemy of a player1 pilot)
    LINES = [
        "BID REVEAL \u2014 Blue bid Unmake (echo 5)   vs   Red bid Barrow Defiler (echo 8)",
        "[spell] Blue casts Liastrum Discharge (channel) on M3 (Disgraced Kinship) {walk=4 played}",
        "[swift] Blue casts Ward of Valcaris on E7 (Armored Revenant)",
        "player2 deploys Spellbound Gargoyle",
        "player2 equips Hunter's Bow on Polinore, Prime Archivist (echo: 2)",
        "Jinx: player2 discards Momentum Weaver.",
        "BID REVEAL \u2014 Red bid Brighthold Custodian (echo 5)   vs   Blue bid Curse of Lethargy (echo 3)",
    ]

    def test_the_lines_read(self):
        import audit_hints as A

        got = A.seen_in(json.dumps({"events": self.LINES}, ensure_ascii=False), "player2")
        self.assertEqual(
            dict(got),
            {
                "Unmake": 1,
                "Liastrum Discharge": 1,
                "Ward of Valcaris": 1,
                "Spellbound Gargoyle": 1,
                "Hunter's Bow": 1,
                "Momentum Weaver": 1,
                "Curse of Lethargy": 1,
            },
        )
        self.assertEqual(
            dict(A.seen_in(json.dumps({"events": self.LINES}), "player1")),
            {"Barrow Defiler": 1, "Brighthold Custodian": 1},
        )
        # a cast from its own discard by a reuse effect is not a second copy
        recast = [
            "[banished] Runefold Acquisition: Blue banishes Liastrum Stride from Blue's discard pile",
            "[spell] Blue casts Liastrum Stride (channel) on E2 (Polinore, Prime Archivist) {walk=1 played}",
        ]
        self.assertEqual(dict(A.seen_in(json.dumps({"events": recast}), "player2")), {})
        printed = A.standard_piles("morrida")
        left = {c["card"]: c["left"] for c in A.stand_in(printed, got)["cards"]}
        self.assertEqual(left["Unmake"], 0)

    @unittest.skipUnless((GAMES / "base_morrida_s1").is_dir(), "the recorded games are local data")
    def test_the_recorded_bid(self):
        import audit_hints as A

        steps = A.steps_with_deck(GAMES / "base_morrida_s1")
        # the round-4 activation menus come after the initiative bid that banished its one Unmake
        late = [s for s in steps if s["v"].get("round") == 4 and s["d"].get("type") == "action_choose_action"]
        self.assertTrue(late)
        self.assertEqual(late[0]["seen"].get("Unmake"), 1)
        left = {c["card"]: c["left"] for c in A.stand_in(A.standard_piles("morrida"), late[0]["seen"])["cards"]}
        self.assertEqual(left["Unmake"], 0)
        # the audit itself: no pointer line for Unmake's damage after the bid (the old stand-in showed one: M5, round 4)
        r = A.pointer_rate([GAMES / "base_morrida_s1"])
        self.assertEqual([f for f in r["games"][0]["fires"] if "no_roll" in f["why"]], [])


class TestResolvingSpell(unittest.TestCase):
    """S4 (h3p_s4: Liastrum Discharge resolving on M2 while the absorb prompt is open): the game side counts the copy on
    its way as one still to come; the prompt's stakes name it and the enemy's public counts show one copy fewer."""

    def test_the_copy_on_its_way_is_taken_out(self):
        d, v, deck = state("h3p_s4_102")
        ld = next(c for c in deck["cards"] if c["card"] == "Liastrum Discharge")
        self.assertEqual(ld["left"], 3)
        left = sum(c["left"] for c in deck["cards"])
        self.assertEqual(left, v["opp"]["deck"] + v["opp"]["hand_size"] + 1)
        got = T.adjust_resolving(deck, v, d)
        self.assertEqual(next(c for c in got["cards"] if c["card"] == "Liastrum Discharge")["left"], 2)
        self.assertEqual(ld["left"], 3, "the answer itself is not changed")
        self.assertIn("Liastrum Discharge x2", T.profile_text(got, v))
        # nothing named, or the counts agree: unchanged
        self.assertIs(T.adjust_resolving(deck, v, {"type": "action_choose_action"}), deck)
        v2 = copy.deepcopy(v)
        v2["opp"]["hand_size"] += 1
        self.assertIs(T.adjust_resolving(deck, v2, d), deck)


class TestPointerCondition(unittest.TestCase):
    def test_a_carrier_in_reach_of_lethal_damage(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        self.assertEqual(T.pointer_units(menu("M1"), a["view"], a["deck_enemy"]), [])  # no such damage
        c = copy.deepcopy(REAL["low"])  # enemy echo 9
        m4 = next(u for u in c["view"]["units"] if u["id"] == "M4")
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [], "not a carrier")
        m4["carrier"] = True
        m4["hp"] = 2  # Twin Flames' 2 (+1 Empower while Polinore is to activate) reaches it
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["no_roll", "removal"])])
        m4["hp"] = 3  # Twin Flames' 2 reaches 3 only with the +1 of Polinore and the Scholar, still to activate
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["no_roll", "removal"])])
        lethal = next(ln for ln in T.unit_text("M4", c["deck_enemy"], c["view"]).splitlines() if "without a roll" in ln)
        self.assertIn("could defeat it alone this round:", lethal)
        self.assertIn("Twin Flames x3 [2 echo] (2 +1 raised = 3)", lethal)
        for u in c["view"]["units"]:
            if not u.get("mine"):
                u["exhausted"] = True  # every raiser has activated: 2 stays 2
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["removal"])])
        c = copy.deepcopy(REAL["low"])
        m4 = next(u for u in c["view"]["units"] if u["id"] == "M4")
        m4["carrier"] = True
        m4["hp"] = 4  # only Liastrum Discharge's conditional 4 would: no damage reason
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["removal"])])

    def test_removal_needs_no_engagement_and_never_takes_a_seeker(self):
        c = copy.deepcopy(REAL["low"])
        for u in c["view"]["units"]:
            if u["id"] == "M4":
                u.update(carrier=True, hp=8, engaged_with=[], engaged=False)
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [("M4", ["removal"])])
        c["view"]["opp"]["echo"] = 5  # Demanifest costs 6
        self.assertEqual(T.pointer_units(menu("M4"), c["view"], c["deck_enemy"]), [])
        c = copy.deepcopy(REAL["low"])
        self.assertEqual(T.pointer_units(menu("M2"), c["view"], c["deck_enemy"]), [], "the Seeker: no removal")

    def test_a_carrier_on_a_husk_and_forced_movement(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        a["view"]["husks"][0]["mine"] = ["M1"]
        a["view"]["opp"]["echo"] = 0
        self.assertEqual(T.pointer_units(menu("M1"), a["view"], a["deck_enemy"]), [], "no echo for Cabra Mauler")
        a["view"]["opp"]["echo"] = 4
        self.assertEqual(T.pointer_units(menu("M1"), a["view"], a["deck_enemy"]), [("M1", ["forced"])])
        self.assertEqual(T.pointer_units(dict(menu("M1"), own_activation=False), a["view"], a["deck_enemy"]), [])
        self.assertEqual(T.pointer_units(dict(menu("M1"), type="swift_reaction"), a["view"], a["deck_enemy"]), [])

    def test_the_deck_is_asked_only_after_the_cheap_checks(self):
        a = copy.deepcopy(AURIC_H3A_S1_151)
        asked = []

        def deck_fn():
            asked.append(1)
            return a["deck_enemy"]

        T.pointer_units(menu("M4"), a["view"], deck_fn)  # M4: neither a carrier nor the Seeker
        T.pointer_units(dict(menu("M1"), type="swift_reaction"), a["view"], deck_fn)
        self.assertEqual(asked, [])
        T.pointer_units(menu("M1"), a["view"], deck_fn)
        self.assertEqual(asked, [1])


# fields the normal view and `deck enemy` answer never carry (a hand, a deck's order): planted, any read fails
WITHHELD = ("hand", "deck_order", "deck_cards", "hand_cards", "secret", "top", "draw")


class Poison(dict):
    """A planted field the normal view withholds: any read of it fails the test."""

    def __getitem__(self, k):
        raise AssertionError(f"read a withheld field: {k}")

    get = __getitem__

    def __iter__(self):
        raise AssertionError("read a withheld field")

    def __bool__(self):
        raise AssertionError("read a withheld field")


class Tracked(dict):
    """A dict that records every key read (its path), so a test can check the reads against the public fields."""

    def __init__(self, data, path, log):
        super().__init__({k: Tracked.wrap(v, f"{path}.{k}", log) for k, v in data.items()})
        self._path, self._log = path, log

    @staticmethod
    def wrap(v, path, log):
        if isinstance(v, dict) and not isinstance(v, Poison):
            return Tracked(v, path, log)
        if isinstance(v, list):
            return [Tracked.wrap(x, path + "[]", log) for x in v]
        return v

    def __getitem__(self, k):
        self._log.add(f"{self._path}.{k}")
        return super().__getitem__(k)

    def get(self, k, default=None):
        self._log.add(f"{self._path}.{k}")
        return super().get(k, default)


def public_paths(obj, path, out):
    """Every key path present in a real recorded object."""
    if isinstance(obj, dict):
        for k, v in obj.items():
            out.add(f"{path}.{k}")
            public_paths(v, f"{path}.{k}", out)
    elif isinstance(obj, list):
        for x in obj:
            public_paths(x, path + "[]", out)
    return out


class TestHiddenInformation(unittest.TestCase):
    """Public information only, proved two ways: the lookups read no field the normal view and `deck enemy` answer
    withhold (planted poison fails on any read, and every key read is one the recorded answers really carry); and a real
    game whose enemy hand and deck order are changed gives the connector the same inputs and the same answers."""

    def test_no_withheld_field_is_read(self):
        public: set = set()
        cases = [(REAL[k]["decision"], REAL[k]["view"], REAL[k]["deck_enemy"]) for k in ("low", "carrier_move", "lone")]
        cases += [tuple(REAL_STATES[k][x] for x in ("decision", "view", "deck_enemy")) for k in REAL_STATES]
        for d, v, deck in cases:
            public_paths(v, "view", public)
            public_paths(deck, "deck", public)
            public_paths(d, "decision", public)
        public.add("view.terrain")  # S281 (faults8 F3b): the terrain every FULL view carries (the board, public)
        for d, v, deck in cases:
            v, deck, d = copy.deepcopy(v), copy.deepcopy(deck), copy.deepcopy(d)
            for w in WITHHELD:
                v["opp"][w] = Poison()
                deck[w] = Poison()
                for u in v["units"]:
                    if not u.get("mine"):
                        u[w] = Poison()
            log: set = set()
            tv, tdeck, td = Tracked(v, "view", log), Tracked(deck, "deck", log), Tracked(d, "decision", log)
            T.profile_text(tdeck, tv)
            for u in v["units"]:
                if u.get("mine"):
                    T.unit_text(u["id"], tdeck, tv)
                    T.pointer_units(menu(u["id"]), tv, tdeck)
            T.adjust_resolving(tdeck, tv, td)
            self.assertEqual(log - public, set(), "a key the normal answers do not carry")
            self.assertTrue(log)

    def test_the_core_pointer_and_lookup_read_no_withheld_field(self):
        """The same proof through core.py: the pointer (Core._pointer_threats_lookup) and `threats deck` /
        `threats <own unit>` read only fields the normal view and `deck enemy` answer carry (fix round 2, C20)."""
        import core as C
        from test_core import Fake

        public: set = set()
        cases = [(REAL[k]["decision"], REAL[k]["view"], REAL[k]["deck_enemy"]) for k in ("low", "carrier_move", "lone")]
        for _d, v, deck in cases:
            public_paths(v, "view", public)
            public_paths(deck, "deck", public)
        public.add("view.opp.discard_reuse")  # the view's ENEMY DISCARD fact (AB.discard_reuse_fact), absent when none
        public.add("view.terrain")  # S281 (faults8 F3b): the terrain every FULL view carries (the board, public)
        for _d, v, deck in cases:
            v, deck = copy.deepcopy(v), copy.deepcopy(deck)
            v["phase"] = "action"
            for w in WITHHELD:
                v["opp"][w] = Poison()
                deck[w] = Poison()
            log: set = set()
            tv, tdeck = Tracked(v, "view", log), Tracked(deck, "deck", log)
            ad = Fake([])
            ad.query_reply = {"deck": tdeck, "threats": {"text": "OLD"}}
            c = C.Core(ad)
            c.lookups = True
            c.view_now = tv
            c.units_now = {u["id"]: u for u in v["units"]}
            for u in v["units"]:
                if u.get("mine"):
                    c._pointer_threats_lookup(dict(menu(u["id"]), id=1), tv)
                    c.helper("threats", u["id"])
            c.helper("threats", "deck")
            self.assertEqual(log - public, set(), "a key the normal answers do not carry")
            self.assertTrue(any(k.startswith("deck.") for k in log))

    @unittest.skipUnless(
        shutil.which("lua"),
        "SKIPPED: no `lua` on PATH, so the hidden-input game test did not run; only the field test proves the lookups "
        "read nothing hidden (docs/dev/agent_lookups.md)",
    )
    def test_the_enemy_hand_and_deck_order_change_nothing(self):
        """A headless game (Griza against the Normal bot's (key `hard`) Polinore, seed 7) at the agent's first activation menu: the
        enemy's hand and deck order are changed in the game's own state (a hand card swapped with a deck card of
        another name, the deck reversed); the view and `deck enemy` the connector receives, and every lookup answer,
        are the same before and after, while the hidden zones really changed."""
        from adapter import ConsoleAdapter

        with tempfile.TemporaryDirectory() as wd:
            ad = ConsoleAdapter(p1="griza:hard", p2="polinore:hard", me="player1", seed=7, workdir=wd)
            ad.start()
            try:
                d = None
                for _ in range(80):
                    d = ad.decision(20)
                    if d.get("status") == "decision" and d.get("type") == "action_choose_action":
                        break
                    opts = d.get("options") or []
                    if opts:
                        ad.answer(d["id"], code=opts[0]["code"])
                self.assertEqual(d.get("type"), "action_choose_action")

                def lua(src):
                    return ad._wait(ad._send(src), 30)

                def hidden():
                    return lua(
                        "local o=State.players.player2; local t={} for _,c in ipairs(o.hand or {}) do "
                        "t[#t+1]=tostring(c) end; local k={} for _,c in ipairs(o.deck or {}) do k[#k+1]=tostring(c) end; "
                        'p(table.concat(t,"|").."#"..table.concat(k,"|"))'
                    )

                def answers():
                    v = ad.view(None)
                    # the enemy list's summary is sent once, when it first changes (AB._std_said): not a fact of the hand
                    v["opp"].pop("standard_list", None)
                    deck = ad.query("deck", name="enemy")
                    own = [u["id"] for u in v["units"] if u.get("mine")]
                    return (
                        json.dumps(deck, sort_keys=True),
                        json.dumps(v, sort_keys=True),
                        T.profile_text(deck, v),
                        [T.unit_text(u, deck, v) for u in own],
                        [T.pointer_units(menu(u), v, deck) for u in own],
                    )

                before, h0 = answers(), hidden()
                lua(
                    "local o=State.players.player2; local h=o.hand[1]; for i=#o.deck,1,-1 do "
                    "if tostring(o.deck[i])~=tostring(h) then o.hand[1], o.deck[i] = o.deck[i], h; break end end; "
                    "local r={} for i=#o.deck,1,-1 do r[#r+1]=o.deck[i] end; o.deck=r; p('ok')"
                )
                after, h1 = answers(), hidden()
                self.assertNotEqual(h0.split("#")[0], h1.split("#")[0], "the enemy's hand really changed")
                self.assertNotEqual(h0.split("#")[1], h1.split("#")[1], "its deck order really changed")
                self.assertEqual(before, after)
            finally:
                ad.stop()


if __name__ == "__main__":
    unittest.main()
