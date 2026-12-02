-- S82 (Stage 3 milestone 2): the bot casts spells on its OWN activation.
--
-- Delegated rulings, as built (owner brief S82; recorded here by id):
--   BOT2-b  Spells on the bot's own activation, through the seat's door:
--           the menu answer is the drag's `{ action = "spell", card_name }` and
--           every slot is answered at the engine's own prompt -- never a
--           composed `targets` array. Enumerated from the bot's OWN hand only
--           (BOT-m). Castable = Spells.can_play_spell valid AND a live first slot
--           (Phases._slot_has_candidates / _get_valid_spell_targets) on the side
--           the bot wants. EXCLUDED: a position slot (S92: except the planned
--           Bot.POSITION_CASTS); any `answered_by` slot; a
--           cast payable only by Soul Sacrifice / Catalyst (the bot requires
--           echo >= Spells.get_echo_cost); an ambiguous target side; and the
--           named cards of Bot.SPELL_EXCLUDED (self-cost, both-sides, grants the
--           bot does not drive, unjudgeable value, nested casts). Policy: at most
--           ONE spell per activation (State.current_activation.spell_played),
--           before attacks and moves, cheapest first, only while echo after
--           paying >= the cheapest UNIT card in the bot's hand (no unit card ->
--           no reserve). Never under the Frenzied compulsion. A spell the engine
--           refused or the walk cancelled is not offered again that activation
--           (Bot._tried; kept in the list flagged `tried` so the watchdog's
--           indices hold, skipped by Bot.tick / Bot.choose).
--   SIDE SIGNAL (BOT2-b) The unit-slot filter: "enemies" -> enemy; "allies" /
--           "owned_allies" -> ally; any_unit / a function -> ambiguous, EXCEPT
--           an any_unit one-slot def whose only effect is damage (numeric
--           `damage`, no `buff_stat` -- Unmake), aimed at enemies only. Heal
--           effects (heal, rites_of_healing, consume_carcass) need a damaged
--           own unit.
--   BOT2-c  Slot answers: action_select_spell_target from context.valid_targets
--           only (enemy: kill first by the def's damage, then lowest HP; ally:
--           most damaged, then nearest; `{ target_id }` on a single pick,
--           `{ targets }` distinct up to max_targets on a multi pick); mode /
--           item / card_name: the offered options in order as
--           `{ card_name = value }`; number: the largest offered as
--           `{ card_name = n }`; position: the engine's compelled default (the
--           centre) when mandatory, else the generic cancel. GENERIC's cancel /
--           decline stays behind them.
--   BOT2-d  The physical card: the menu answer's `before` arms
--           Bridge.capture_spell_drop(guid, pk, name) for the card object
--           Bot.find_card_object finds in the bot's own hand, exactly as
--           main._handle_action_card_drop does; the resolution flies it to the
--           discard and every refusal / cancel seam returns it
--           (Bridge.release_spell_drop). No object (busted) -> cast anyway.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- unit, elite, 6 echo, 12 HP, melee 4/2, SPD 6
local CHEAP_UNIT = "Cursehost Boar" -- unit, 2 echo
local DISCHARGE = "Liastrum Discharge" -- channel, 3 echo, enemies, 2 (4) damage
local HEALING = "Healing Light" -- channel, 2 echo, allies, recovers 5
local RITES = "Rites of Healing" -- channel, 4 echo, mode slot then an ally slot
local TWIN = "Twin Flames" -- channel, 2 echo, up to two enemies, 2 damage
local UNMAKE = "Unmake" -- channel, 5 echo, any_unit, 10 damage (the harmful any_unit)

local said
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

---S82 F-12: sync the bot's activation identity, so a plan set next survives
---the first slot answer (a changed activation drops every plan).
local function sync()
    Bot.decision_answers({ type = "action_select_spell_slot_mode", player_key = "player2", context = {} })
end

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Activate a player2 (bot) unit the way the engine does.
local function activate(uid)
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function menu(uid)
    return {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
end

local function has(list, name)
    for _, c in ipairs(list or {}) do
        if c == name then
            return true
        end
    end
    return false
end

---The spell names the menu answers offer (tried ones included, flagged).
local function offered_spells(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        if type(a.value) == "table" and a.value.action == "spell" then
            table.insert(out, a.value.card_name)
        end
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player2.echo = 20
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    -- Logical-only units: the painters have nothing to paint.
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S82 BOT2-b -- the bot casts through the real door and walks the slots", function()
    it("an enemy-damage spell: the menu names only the card; lowest HP picked; echo paid; card out of hand", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("big", "player1", { 10, 1, 10 }, RAIDER, 9)
        card_unit("low", "player1", { 12, 1, 10 }, RAIDER, 5)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d.type)
        local first = Bot.choose(d)
        -- The DOOR: the drag's envelope, nothing composed (driving_the_game §7).
        assert.are.same({ action = "spell", card_name = DISCHARGE }, first)
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_spell_target", picker.type)
        assert.are.equal("player2", picker.player_key)
        assert.are.same({ target_id = "low" }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(17, State.players.player2.echo, "3 echo paid")
        assert.is_false(has(State.players.player2.hand, DISCHARGE), "the card left the hand")
        assert.are.equal(3, State.units.low.health, "2 damage to the lowest-HP enemy")
        assert.are.equal(9, State.units.big.health)
        assert.is_true(State.current_activation.spell_played)
    end)

    it("kill first: an enemy the spell's damage defeats beats a lower-HP enemy it does not", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 10, 1, 10 }, RAIDER, 2)
        card_unit("b", "player1", { 12, 1, 10 }, RAIDER, 3)
        activate("me")
        sync()
        Bot._cast_plan = { pk = "player2", card_name = DISCHARGE }
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = DISCHARGE, valid_targets = { { unit_id = "b" }, { unit_id = "a" } } },
        }
        -- base_damage 2: "a" (2 HP) dies, "b" (3 HP) does not.
        assert.are.same({ target_id = "a" }, Bot.choose(d))
        State.units.a.health = 4
        State.units.b.health = 5
        assert.are.same({ target_id = "a" }, Bot.choose(d), "no kill: the lowest HP")
    end)

    it("an ally spell heals the most damaged ally, and is not offered when nobody is hurt", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("hurt", "player2", { -6, 1, -10 }, RAIDER, 4)
        card_unit("scratch", "player2", { -8, 1, -10 }, RAIDER, 11)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { HEALING }
        activate("me")
        Phases._prompt_action()
        assert.are.same({ action = "spell", card_name = HEALING }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ target_id = "hurt" }, Bot.choose(State.pending_decision))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(9, State.units.hurt.health)
        assert.are.equal(18, State.players.player2.echo)

        -- Nobody hurt: the heal is not worth its echo.
        State.units.hurt.health = 12
        State.units.scratch.health = 12
        State.current_activation.spell_played = false
        State.players.player2.hand = { HEALING }
        assert.are.same({}, offered_spells(menu("me")))
    end)

    it("a slot-walk heal (Rites of Healing) is not offered while none of the bot's units is hurt", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER, 3)
        State.players.player2.hand = { RITES }
        activate("me")
        assert.are.same({}, offered_spells(menu("me")))
        State.units.me.health = 11
        assert.are.same({ RITES }, offered_spells(menu("me")))
    end)

    it("a multi-slot walk: Rites of Healing answers its mode slot, then its ally slot", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 2)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { RITES }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        local mode = State.pending_decision
        assert.are.equal("action_select_spell_slot_mode", mode.type)
        assert.are.same({ card_name = "single" }, Bot.choose(mode), "the first offered option")
        assert.are.equal("acted", Bot.tick())
        local ally = State.pending_decision
        assert.are.equal("action_select_spell_target", ally.type)
        assert.are.same({ target_id = "me" }, Bot.choose(ally))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(12, State.units.me.health, "single: 10 recovered (capped at max)")
        assert.are.equal(16, State.players.player2.echo)
        assert.is_false(has(State.players.player2.hand, RITES))
    end)

    it("a multi-target picker gets two distinct enemies, lowest HP first", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("a", "player1", { 10, 1, 10 }, RAIDER, 9)
        card_unit("b", "player1", { 12, 1, 10 }, RAIDER, 6)
        card_unit("c", "player1", { 8, 1, 10 }, RAIDER, 7)
        State.players.player2.hand = { TWIN }
        activate("me")
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal(2, picker.context.max_targets)
        assert.are.same({ targets = { "b", "c" } }, Bot.choose(picker))
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(4, State.units.b.health)
        assert.are.equal(5, State.units.c.health)
        assert.are.equal(9, State.units.a.health)
    end)

    it("the harmful any_unit spell (Unmake) is aimed at enemies only, never at the bot's own units", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 1)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER, 12)
        State.players.player2.hand = { UNMAKE }
        activate("me")
        assert.is_nil(Bot.spell_exclusion(UNMAKE))
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        local picker = State.pending_decision
        assert.are.equal("action_select_spell_target", picker.type)
        -- The picker offers both sides; the bot's own 1-HP unit is the
        -- "lowest HP" -- and must never be picked.
        local ids = {}
        for _, t in ipairs(picker.context.valid_targets) do
            ids[t.unit_id] = true
        end
        assert.is_true(ids.me and ids.foe, "fixture: any_unit offers both sides")
        for _, a in ipairs(Bot.decision_answers(picker)) do
            if type(a.value) == "table" then
                assert.are_not.equal("me", a.value.target_id)
                for _, t in ipairs(a.value.targets or {}) do
                    assert.are_not.equal("me", t)
                end
            end
        end
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, State.units.me.health)
        assert.is_true((State.units.foe == nil) or State.units.foe.health <= 2)
    end)
end)

-- =========================================================================
describe("S82 BOT2-b -- what the bot never casts", function()
    it("excluded shapes and names are never offered, whatever the board", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER, 3)
        card_unit("ally", "player2", { -8, 1, -10 }, RAIDER, 3)
        card_unit("foe", "player1", { -7, 1, -10 }, RAIDER, 3)
        State.players.player2.echo = 40
        local excluded = {
            -- S92 (Stage 3a): Telekinesis is a planned position cast now
            -- (Bot.POSITION_CASTS; spec/s92_bot_position_spec.lua). Mind
            -- Harvest stays out -- ruled: its value is the opponent's hidden
            -- hand and its point the opponent's answer.
            ["Mind Harvest"] = "position slot",
            ["Dilemma of Fate"] = "a slot another seat answers",
            ["Brutal Outburst"] = "ambiguous target side",
            ["Forced March"] = "ambiguous target side",
            ["Amblis Transposition"] = "ambiguous target side",
            ["Demanifest"] = "ambiguous target side",
            ["Call to Arms"] = "ambiguous target side",
            ["Corpse Explosion"] = Bot.SPELL_EXCLUDED["Corpse Explosion"],
            -- S85 (BOT3-g): Valorous Command left Bot.SPELL_EXCLUDED (a nil
            -- value here silently dropped the row); another named exclusion
            -- stands in for it.
            ["Second Wind"] = Bot.SPELL_EXCLUDED["Second Wind"],
            ["Death's Call"] = Bot.SPELL_EXCLUDED["Death's Call"],
            ["Ward of Valcaris"] = "reaction-only swift",
        }
        local hand = {}
        for name, why in pairs(excluded) do
            assert.is_not_nil(CARD_DB[name], "fixture drift: " .. name)
            assert.are.equal(why, Bot.spell_exclusion(name), name)
            table.insert(hand, name)
        end
        table.sort(hand)
        State.players.player2.hand = hand
        activate("me")
        assert.are.same({}, Bot.castable_spells("player2", "me"))
        assert.are.same({}, offered_spells(menu("me")))
    end)

    it("the census of every definition: what is castable by shape, what is excluded", function()
        local castable, excluded = {}, {}
        for name in pairs(Spells.DEFINITIONS) do
            if Bot.spell_exclusion(name) == nil then
                table.insert(castable, name)
            else
                table.insert(excluded, name)
            end
        end
        table.sort(castable)
        -- S85 (BOT3-g): the five grant / control cards joined the castable
        -- shapes (Adrenaline Rush, Entrap the Mind, Liastrum Stride,
        -- Unstoppable Rush, Valorous Command).
        -- S92 (Stage 3a): the five planned position casts joined
        -- (Bot.POSITION_CASTS: Answer the Call, Cataclysmic Blast, Dimension
        -- Breach, Telekinesis, Trample Through).
        assert.are.same({
            "Adrenaline Rush",
            "Answer the Call",
            "Barter",
            "Cataclysmic Blast",
            "Chaotic Bargain",
            "Choice of Brutality",
            "Consume Carcass",
            "Convoke",
            "Dark Bindings",
            "Death Undone",
            "Dimension Breach",
            "Drown in Oblivion",
            "Duplicate",
            "Endless Rage",
            "Entrap the Mind",
            "Healing Light",
            "Hunter's Sense",
            "Liastrum Discharge",
            "Liastrum Stride",
            "Mend the Dead",
            "Rites of Healing",
            "Shatter",
            "Telekinesis",
            "Trample Through",
            "Twin Flames",
            "Unmake",
            "Unstoppable Rush",
            "Valorous Command",
            "Writhing Pain",
        }, castable)
    end)

    it("(FLIPPED S92) a cast only Soul Sacrifice could pay: Normal casts it when safe, Easy never", function()
        -- S92 (M5 stage 3b, payments): Normal / Hard now pay with a SAFE Soul
        -- Sacrifice (health - cost >= 2, no lethal engaged threat); Easy keeps
        -- the echo-only rule. The cover for the sacrifice rule itself is
        -- spec/s92_bot_prompts_spec.lua (B1-B8).
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        State.players.player2.echo = 2
        activate("me")
        -- The engine would accept it (a Soul Sacrifice bearer can pay):
        stub(Spells, "soul_sacrifice_unit", function()
            return "me"
        end)
        assert.is_true(Spells.can_play_spell("player2", DISCHARGE).valid, "fixture: affordable by sacrifice")
        -- catches: the route widening reverted (echo-only for Normal)
        assert.are.same({ DISCHARGE }, offered_spells(menu("me")))
        Bot.set_level("player2", "easy")
        -- catches: Easy widened too (M5-ctl-4)
        assert.are.same({}, offered_spells(menu("me")))
        Bot.set_level("player2", "normal")
        State.units.me.health = 4 -- 4 - 3 = 1 left: below the margin
        assert.are.same({}, offered_spells(menu("me")))
        State.players.player2.echo = 3
        assert.are.same({ DISCHARGE }, offered_spells(menu("me")))
    end)

    it("keeps the echo reserve: the cheapest unit card in its own hand stays deployable", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        assert.are.equal(2, CARD_DB[CHEAP_UNIT].echo_cost, "fixture: a 2-echo unit")
        State.players.player2.hand = { DISCHARGE, RAIDER, CHEAP_UNIT }
        activate("me")
        assert.are.equal(2, Bot.echo_reserve("player2"), "the CHEAPEST unit card")
        State.players.player2.echo = 4 -- 4 - 3 = 1 < 2
        assert.are.same({}, offered_spells(menu("me")))
        State.players.player2.echo = 5 -- 5 - 3 = 2 >= 2
        assert.are.same({ DISCHARGE }, offered_spells(menu("me")))
        -- No unit card in hand: no reserve.
        State.players.player2.hand = { DISCHARGE }
        State.players.player2.echo = 3
        assert.are.equal(0, Bot.echo_reserve("player2"))
        assert.are.same({ DISCHARGE }, offered_spells(menu("me")))
    end)

    it("at most one spell per activation, offered cheapest first and before the attack", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { DISCHARGE, TWIN }
        activate("me")
        local answers = Bot.decision_answers(menu("me"))
        assert.are.same({ action = "spell", card_name = TWIN }, answers[1].value, "2 echo before 3")
        assert.are.same({ action = "spell", card_name = DISCHARGE }, answers[2].value)
        assert.are.equal("attack", answers[3].value.action)
        State.current_activation.spell_played = true
        assert.are.same({}, offered_spells(menu("me")))
    end)

    it("never reads the opponent's hand (BOT-m)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { DISCHARGE, "Drown in Oblivion" }
        activate("me")
        State.players.player1.hand = setmetatable({}, {
            __index = function()
                error("the bot read player1's hand")
            end,
            -- S111 (amended): the hand's SIZE is public (rule 24: the open
            -- hand is read by how many cards it holds, PP.opp_answers); its
            -- CARDS stay hidden -- any index still fails the test.
            __len = function()
                return 2
            end,
        })
        -- decision_answers pcalls the policy: a read would surface as a
        -- "policy fault" line and NO spell answer, so both are asserted.
        -- S85 fix round 1 (value tier before cost): the damage spell (tier 0)
        -- now precedes the cheaper utility swift (tier 2).
        assert.are.same({ DISCHARGE, "Drown in Oblivion" }, offered_spells(menu("me")))
        assert.are.equal(0, #lines_with("policy fault"))
    end)

    it("the Frenzied compulsion: no spell is offered, the charge comes first", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 0, 1, 8 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        stub(Actions, "frenzied_charge_required", function()
            return true
        end)
        assert.are.same({}, offered_spells(menu("me")))
        assert.are.equal("charge", Bot.choose(menu("me")).action)
    end)
end)

-- =========================================================================
describe("S82 BOT2-b -- a refused or cancelled spell is not tried again (no spin)", function()
    it("an immediate engine refusal (same menu re-raised): the next answer is the attack, not the spell", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        local casts = 0
        stub(Phases, "_action_spell", function()
            casts = casts + 1
            Phases._prompt_action() -- refused: the same menu, nothing changed
        end)
        local attacked = {}
        stub(Phases, "_action_attack", function(_, tid)
            table.insert(attacked, tid)
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, casts)
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, casts, "never cast twice")
        assert.are.same({ "foe" }, attacked, "fell through to the M1 policy's attack")
    end)

    it("a walk the bot cancelled (a fresh menu): the spell is skipped, the next answer is taken", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { DISCHARGE, TWIN }
        activate("me")
        -- The bot has no answer for the picker: its generic cancel aborts the walk.
        stub(Bot.SPECIFIC, "action_select_spell_target", function()
            return {}
        end)
        local attacked = {}
        stub(Phases, "_action_attack", function(_, tid)
            table.insert(attacked, tid)
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick()) -- cast Twin Flames (cheapest)
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        assert.are.equal("acted", Bot.tick()) -- cancel
        assert.are.equal("action_choose_action", State.pending_decision.type)
        assert.are.equal("acted", Bot.tick()) -- Liastrum Discharge, never Twin Flames again
        assert.are.equal(DISCHARGE, State.pending_decision.context.card_name)
        assert.are.equal("acted", Bot.tick()) -- cancel
        assert.are.equal("acted", Bot.tick()) -- the attack
        assert.are.same({ "foe" }, attacked)
        assert.are.equal(20, State.players.player2.echo, "nothing was paid")
        assert.is_true(has(State.players.player2.hand, TWIN) and has(State.players.player2.hand, DISCHARGE))
    end)

    it("the tried set is per activation: the next activation may cast it again", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        local first = Bot.decision_answers(menu("me"))[1]
        first.before()
        assert.is_true(Bot.decision_answers(menu("me"))[1].tried)
        assert.are_not.equal("spell", Bot.choose(menu("me")).action)
        State.current_activation = nil
        State.units.me.exhausted = false
        activate("me")
        assert.is_nil(Bot.decision_answers(menu("me"))[1].tried)
        assert.are.same({ action = "spell", card_name = DISCHARGE }, Bot.choose(menu("me")))
    end)
end)

-- =========================================================================
describe("S82 BOT2-d -- the physical card goes where a drag sends it", function()
    local function fake_card(guid)
        return {
            getGUID = function()
                return guid
            end,
        }
    end

    it("armed from the bot's own hand in `before`; the resolution flies it to the discard", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        local looked = {}
        stub(Bot, "find_card_object", function(pk, name)
            table.insert(looked, pk .. ":" .. name)
            return fake_card("card-1")
        end)
        local discarded, homed = {}, {}
        stub(Bridge, "move_card_to_discard", function(pk, guid)
            table.insert(discarded, pk .. ":" .. guid)
        end)
        stub(Bridge, "move_card_to_hand", function(pk, guid)
            table.insert(homed, pk .. ":" .. guid)
            return true
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "player2:" .. DISCHARGE }, looked)
        assert.are.same({ guid = "card-1", player_key = "player2", card_name = DISCHARGE }, Bridge._pending_spell_drop)
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "player2:card-1" }, discarded)
        assert.are.same({}, homed)
        assert.is_nil(Bridge._pending_spell_drop)
    end)

    it("a cancelled walk sends the card home (the engine's own release)", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        stub(Bot, "find_card_object", function()
            return fake_card("card-2")
        end)
        stub(Bot.SPECIFIC, "action_select_spell_target", function()
            return {}
        end)
        local discarded, homed = {}, {}
        stub(Bridge, "move_card_to_discard", function(pk, guid)
            table.insert(discarded, pk .. ":" .. guid)
        end)
        stub(Bridge, "move_card_to_hand", function(pk, guid)
            table.insert(homed, pk .. ":" .. guid)
            return true
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick()) -- the generic cancel
        assert.are.same({ "player2:card-2" }, homed)
        assert.are.same({}, discarded)
        assert.is_nil(Bridge._pending_spell_drop)
    end)

    it("no card object (busted, a missing hand zone): it casts anyway", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER, 9)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        stub(Bot, "find_card_object", function()
            return nil
        end)
        Phases._prompt_action()
        assert.are.equal("acted", Bot.tick())
        assert.is_nil(Bridge._pending_spell_drop)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(7, State.units.foe.health)
    end)
end)

-- =========================================================================
describe("S82 BOT2-c -- slot answers in the engine's shapes", function()
    it("number: the largest offered, as { card_name = n }", function()
        -- S82 V-a (verifier): the amount prompt is behind the F-7 ownership
        -- gate too, so the bot's own cast (a plan naming the card) answers it.
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "X" }
        local d = {
            type = "action_select_spell_slot_number",
            player_key = "player2",
            context = { card_name = "X", options = { { value = 1 }, { value = 3 }, { value = 2 } } },
        }
        assert.are.same({ card_name = 3 }, Bot.choose(d))
    end)

    it("mode / item / card_name: the bot's OWN cast gets the first offered option, the decline behind", function()
        -- S82 F-7: only for the bot's own cast (a plan naming the card) or a
        -- compelled slot; the converse is in s82_bot_fixes_spec.
        sync()
        Bot._cast_plan = { pk = "player2", card_name = "Hunter's Sense" }
        for _, ty in ipairs({
            "action_select_spell_slot_mode",
            "action_select_spell_slot_item",
            "action_select_spell_slot_card_name",
        }) do
            local d = {
                type = ty,
                player_key = "player2",
                context = { card_name = "Hunter's Sense", options = { { value = "one" }, { value = "two" } } },
            }
            local answers = Bot.decision_answers(d)
            assert.are.same({ card_name = "one" }, answers[1].value, ty)
            assert.are.same({ card_name = "two" }, answers[2].value, ty)
            assert.are.equal("decline", answers[3].value, ty)
        end
    end)

    it("position: the compelled default (the centre) when mandatory, else the cancel", function()
        local d = { type = "action_select_spell_slot_position", player_key = "player2", context = {} }
        assert.are.equal("cancel", Bot.choose(d))
        d.context.mandatory = true
        assert.are.same({ destination = { 0, 1, 0 } }, Bot.choose(d))
    end)

    it("a target prompt offering both sides: never a blind first-target fallback onto the bot's own unit", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Telekinesis", valid_targets = { { unit_id = "me" }, { unit_id = "foe" } } },
        }
        local answers = Bot.decision_answers(d)
        assert.are.equal(1, #answers, "the cancel and nothing after it")
        assert.are.equal("cancel", answers[1].value)
    end)

    it("a target prompt offering both sides with no harmful plan of the bot's own: the cancel", function()
        card_unit("me", "player2", { -10, 1, -10 }, RAIDER)
        card_unit("foe", "player1", { 12, 1, 12 }, RAIDER)
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = { card_name = "Telekinesis", valid_targets = { { unit_id = "me" }, { unit_id = "foe" } } },
        }
        assert.are.equal("cancel", Bot.choose(d))
    end)
end)

-- =========================================================================
describe("S82 -- a full bot-driven activation casts, then attacks", function()
    it("spell first, then the M1 attack on the enemy in reach", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER, 12)
        card_unit("far", "player1", { 12, 1, 12 }, RAIDER, 5)
        State.players.player2.hand = { DISCHARGE }
        activate("me")
        local attacked = {}
        local real_attack = Phases._action_attack
        stub(Phases, "_action_attack", function(uid, tid, at)
            table.insert(attacked, tid)
            return real_attack(uid, tid, at)
        end)
        Phases._prompt_action()
        local labels = {}
        for _ = 1, 12 do
            local w = Bot.tick()
            if w == "acted" then
                table.insert(labels, Bot._last_action.label)
            end
            if #attacked > 0 then
                break
            end
        end
        assert.are.equal("cast " .. DISCHARGE, labels[1])
        assert.are.equal("target far", labels[2], "the lowest-HP enemy, anywhere on the board")
        assert.are.equal("attack foe", labels[3])
        assert.are.same({ "foe" }, attacked)
        assert.are.equal(3, State.units.far.health)
        assert.are.equal(17, State.players.player2.echo)
        assert.are.equal(0, #lines_with("Spell failed"))
    end)
end)
