-- S79 F1 (register R-28 fix round): the delegated rulings R28-f (a Pass holds
-- until the game state changes), SS-a (Spell Strike per seat), R28-g (the
-- quickened channels join the window), R28-h (Endless Rage is proactive), EB-a
-- (Enforce Balance: the opponent chooses), rules m1-m3, and the cover lens gaps.
-- Probes P1-P6 of the rules review are ported here (F1, F2, S1, S2, S3, Q1).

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.soul_mimicry")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local SHIELDMAGE = "Akhenzan Shieldmage"
local RAIDER = "Boneclaw Raider"
local ACCUMULATOR = "Liastrum Accumulator" -- Spell Focus 1, Catalyst 2

local function reset_all()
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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._pending_position_spell = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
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
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Red's Raider "sm" is the active unit (no damage-reducing skill, so a spell's
---damage lands whole); Blue's Shieldmage "rd" stands far off.
local function board()
    card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

local function activate(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function give(pk, card, echo)
    table.insert(State.players[pk].hand, card)
    if echo then
        State.players[pk].echo = echo
    end
end

local function contains(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local function pending()
    return State.pending_decision
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local saved_print = nil
local said
local saved_discard_by_name

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    saved_discard_by_name = Bridge.discard_hand_card_by_name
end)

after_each(function()
    _G.printToAll = saved_print
    Bridge.discard_hand_card_by_name = saved_discard_by_name
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

local ARTILLERIST = "Conclave Artillerist" -- Pinpoint 1, Spell Strike 1

local function said_any(pattern)
    for _, m in ipairs(said) do
        if m:find(pattern, 1, true) then
            return true
        end
    end
    return false
end

local function pass_window()
    assert.are.equal("proactive_swift_window", ptype())
    State.resolve_decision(nil)
    assert.are.equal("action_choose_action", ptype())
end

local function card_obj(guid)
    return {
        type = "Card",
        getGUID = function()
            return guid
        end,
        setPositionSmooth = function() end,
        getPosition = function()
            return { x = 0, y = 1, z = 0 }
        end,
    }
end

---Refuse the render of every decision of `dtype`, exactly as main.lua's hook does.
local function refuse_render_of(dtype)
    State._on_pending_decision = function(d)
        if d.type == dtype then
            if State.pending_decision == d then
                State.clear_pending_decision()
            end
            if d.on_refused and not d._resolved and not d._refused then
                d._refused = true
                d.on_refused(d)
            end
            State._drain_decision_queue()
        end
    end
end

-- =========================================================================
describe("S79 F1 -- R28-f: a Pass holds until the game state changes", function()
    it("F1. the active player cancels their own spell picker: not re-asked (P1)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player1", "Brutal Outburst", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "spell", card_name = "Brutal Outburst" })
        assert.are.equal("action_select_spell_target", ptype())
        assert.are.equal("player1", pending().player_key)
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F2. a refused move drag: not re-asked (P2)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "move", destination = { x = 60, y = 1, z = 60 } })
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F3. a junk menu answer: not re-asked", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision("bogus")
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F4. a refused Undo: not re-asked", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "undo" })
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F5. a refused End: not re-asked", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        Actions.frenzied_charge_required = function()
            return true
        end
        State.resolve_decision({ action = "end" })
        assert.is_not_nil(State.current_activation)
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F6. a reload of a passed menu lands on the menu, not the window", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        local rec = Flow.capture()
        State.pending_decision = nil
        State._decision_queue = {}
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F7. a resolved move re-asks", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "move", destination = { 1, 1, 0 } })
        assert.are.equal(1, State.units.sm.position[1])
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("F8. an Undo that actually moved something re-asks", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "move", destination = { 1, 1, 0 } })
        pass_window()
        -- The Pass itself must not have cost the active player the Undo.
        assert.is_true(State.undo_available == true, "the Pass dropped the move's Undo")
        State.resolve_decision({ action = "undo" })
        assert.are.equal(0, State.units.sm.position[1])
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("F9. the active player's resolved spell re-asks", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player1", "Brutal Outburst", 5)
        Phases._prompt_action()
        pass_window()
        State.resolve_decision({ action = "spell", card_name = "Brutal Outburst" })
        State.resolve_decision({ target_id = "rd" })
        assert.are.equal(3, State.players.player1.echo)
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("F11. a CANCELLED window cast counts as the Pass: a no-op re-raise does not re-ask", function()
        board()
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", ptype())
        State.resolve_decision("bogus")
        assert.are.equal("action_choose_action", ptype())
    end)

    it("F10. the fingerprint moves with each listed term", function()
        board()
        activate("sm")
        local fp = SpellsSwift.quiet_point_fingerprint
        local base = fp()
        State.current_activation.ap = 1
        assert.are_not.equal(base, fp())
        State.current_activation.ap = 2
        assert.are.equal(base, fp())
        State.current_activation.free_move = true
        assert.are_not.equal(base, fp())
        State.current_activation.free_move = false
        State.current_activation.free_melee_attack = true
        assert.are_not.equal(base, fp())
        State.current_activation.free_melee_attack = false
        State.players.player2.echo = State.players.player2.echo + 1
        assert.are_not.equal(base, fp())
        State.players.player2.echo = State.players.player2.echo - 1
        table.insert(State.players.player1.discard, "X")
        assert.are_not.equal(base, fp())
        table.remove(State.players.player1.discard)
        table.insert(State.players.player2.hand, "X")
        assert.are_not.equal(base, fp())
        table.remove(State.players.player2.hand)
        State.units.rd.health = State.units.rd.health - 1
        assert.are_not.equal(base, fp())
        State.units.rd.health = State.units.rd.health + 1
        State.units.rd.position = { 14, 1, 13 }
        assert.are_not.equal(base, fp())
        State.units.rd.position = { 14, 1, 14 }
        assert.are.equal(base, fp())
    end)
end)

-- =========================================================================
describe("S79 F1 -- SS-a: Spell Strike reads the BEARER's owner's casts", function()
    it("S1. a non-active bearer whose owner cast through the window gets +1 POW (P3)", function()
        board()
        card_unit("art", "player2", { 20, 1, 20 }, ARTILLERIST)
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        local before = Combat.effective_stat("art", "pow_mod")
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Drown in Oblivion" })
        assert.is_true(contains(State.players.player2.discard, "Drown in Oblivion"))
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
    end)

    it("S2. the ACTIVE player's cast does not buff the other seat's bearer (P4)", function()
        board()
        card_unit("art", "player2", { 20, 1, 20 }, ARTILLERIST)
        activate("sm")
        give("player1", "Drown in Oblivion", 5)
        local before = Combat.effective_stat("art", "pow_mod")
        local r = Spells.play_spell("player1", "Drown in Oblivion", {})
        assert.is_true(r.valid)
        assert.are.equal(before, Combat.effective_stat("art", "pow_mod"))
    end)

    it("S3. Blue's reactive Ward this activation buffs Blue's bearer (P6)", function()
        board()
        card_unit("art", "player2", { 20, 1, 20 }, ARTILLERIST)
        activate("sm")
        give("player2", "Ward of Valcaris", 5)
        local before = Combat.effective_stat("art", "pow_mod")
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                return { card_name = "Ward of Valcaris" }
            end
            return nil
        end
        Combat.apply_damage("rd", 1, { source = "spell" }, function() end)
        State._decision_auto_resolver = nil
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
    end)

    it("S5. Blue's Brutal Outburst (the CHANNEL door) through the window buffs Blue's bearer", function()
        board()
        card_unit("art", "player2", { 20, 1, 20 }, ARTILLERIST)
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        local before = Combat.effective_stat("art", "pow_mod")
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        State.resolve_decision({ target_id = "rd" })
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
    end)

    it("S4. the opponent's Ward does not buff the ACTIVE bearer; its own cast does", function()
        card_unit("art", "player1", { 0, 1, 0 }, ARTILLERIST)
        card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
        Engagement.update()
        activate("art")
        local before = Combat.effective_stat("art", "pow_mod")
        give("player2", "Ward of Valcaris", 5)
        State._decision_auto_resolver = function(d)
            if d.type == "swift_reaction" then
                return { card_name = "Ward of Valcaris" }
            end
            return nil
        end
        Combat.apply_damage("rd", 1, { source = "spell" }, function() end)
        State._decision_auto_resolver = nil
        assert.is_true(contains(State.players.player2.discard, "Ward of Valcaris"))
        assert.are.equal(before, Combat.effective_stat("art", "pow_mod"))
        give("player1", "Drown in Oblivion", 5)
        assert.is_true(Spells.play_spell("player1", "Drown in Oblivion", {}).valid)
        assert.are.equal(before + 1, Combat.effective_stat("art", "pow_mod"))
    end)
end)

-- =========================================================================
describe("S79 F1 -- R28-g: the quickened channels join the window", function()
    it("Q1. Ravenous Swarm, a Blue ally defeated: offered, walked at Blue's seat, no channel_played (P5)", function()
        board()
        card_unit("b2", "player2", { 10, 1, 10 }, RAIDER)
        activate("sm")
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player2" })
        give("player2", "Ravenous Swarm", 10)
        local hp = State.units.sm.health
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.same({ "Ravenous Swarm" }, pending().context.available_swifts)
        State.resolve_decision({ card_name = "Ravenous Swarm" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "sm" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "b2" })
        assert.are.equal(hp - 4, State.units.sm.health)
        assert.are.equal(7, State.players.player2.echo)
        assert.is_not_true(State.current_activation.channel_played)
    end)

    it("Q2. only a RED ally defeated: Blue's Swarm is not quickened, not offered", function()
        board()
        activate("sm")
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player1" })
        give("player2", "Ravenous Swarm", 10)
        assert.is_false(Spells.can_play_spell("player2", "Ravenous Swarm").valid)
        assert.is_false(Spells.quicken_holds("player2", Spells.DEFINITIONS["Ravenous Swarm"]))
        assert.is_true(Spells.quicken_holds("player1", Spells.DEFINITIONS["Ravenous Swarm"]))
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)

    it("Q3. Consume Carcass, a unit card entered a discard: offered", function()
        board()
        activate("sm")
        State.current_activation.unit_discarded_this_activation = true
        table.insert(State.players.player2.discard, RAIDER)
        give("player2", "Consume Carcass", 10)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.same({ "Consume Carcass" }, pending().context.available_swifts)
    end)

    it("Q4. the drop door accepts a quickened channel", function()
        board()
        card_unit("b2", "player2", { 10, 1, 10 }, RAIDER)
        activate("sm")
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player2" })
        give("player2", "Ravenous Swarm", 10)
        Phases._prompt_action()
        Bridge.detect_zone_card = function()
            return "Ravenous Swarm", "player2"
        end
        onObjectDrop("Blue", card_obj("g-swarm"))
        assert.are.equal("player2", Bridge._pending_spell_drop and Bridge._pending_spell_drop.player_key)
        assert.are.equal("action_select_spell_target", ptype())
        assert.are.equal("player2", pending().player_key)
    end)

    it("Q5. the active seat's channel does not block the other seat's quickened channel", function()
        board()
        card_unit("b2", "player2", { 10, 1, 10 }, RAIDER)
        activate("sm")
        State.current_activation.channel_played = true
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player2" })
        give("player2", "Ravenous Swarm", 10)
        assert.is_true(Spells.can_play_spell("player2", "Ravenous Swarm").valid)
        give("player1", "Ravenous Swarm", 10)
        assert.is_false(Spells.can_play_spell("player1", "Ravenous Swarm").valid)
    end)
end)

-- =========================================================================
describe("S79 F1 -- R28-h: Endless Rage is a proactive swift", function()
    it("E1. no timing; the active player casts it from their own activation", function()
        board()
        card_unit("r2", "player1", { -4, 1, 0 }, RAIDER)
        State.units.r2.exhausted = true
        activate("sm")
        assert.is_nil(Spells.DEFINITIONS["Endless Rage"].timing)
        assert.is_false(SpellsSwift.is_reaction_only("Endless Rage"))
        give("player1", "Endless Rage", 10)
        local r = Spells.play_spell("player1", "Endless Rage", { "r2" })
        assert.is_true(r.valid)
        assert.is_false(State.units.r2.exhausted)
    end)

    it("E2. offered in the other seat's window and refreshes its exhausted ally", function()
        board()
        State.units.rd.exhausted = true
        activate("sm")
        give("player2", "Endless Rage", 10)
        Phases._prompt_action()
        assert.are.same({ "Endless Rage" }, pending().context.available_swifts)
        State.resolve_decision({ card_name = "Endless Rage" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "rd" })
        assert.is_false(State.units.rd.exhausted)
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("E3. action_phase_any is named by no card any more", function()
        for name, def in pairs(Spells.DEFINITIONS) do
            assert.are_not.equal("action_phase_any", def.timing and def.timing.window, name)
        end
    end)
end)

-- =========================================================================
describe("S79 F1 -- EB-a: Enforce Balance -- the opponent chooses each discard", function()
    local function eb_board()
        board()
        activate("sm")
        give("player2", "Enforce Balance", 5)
        State.players.player1.hand = { "Shatter", "Cabra Mauler", "Second Wind" }
    end

    it("EB1. one prompt per card at the OPPONENT's seat, listing their hand sorted", function()
        eb_board()
        local moved = {}
        Bridge.discard_hand_card_by_name = function(pk, name)
            table.insert(moved, pk .. ":" .. name)
        end
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal("player1", pending().player_key)
        local names = {}
        for _, e in ipairs(pending().context.entries) do
            table.insert(names, e.name)
        end
        assert.are.same({ "Cabra Mauler", "Second Wind", "Shatter" }, names)
        State.resolve_decision({ card_name = "Shatter" })
        assert.are.equal("enforce_balance_discard", ptype())
        State.resolve_decision({ card_name = "Second Wind" })
        -- EB-b (S79): Blue counts 0 (the cast card is left out), so the last
        -- card goes too -- taken without a prompt, it is the only one left.
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(contains(State.players.player1.discard, "Shatter"))
        assert.is_true(contains(State.players.player1.discard, "Second Wind"))
        assert.is_true(contains(State.players.player1.discard, "Cabra Mauler"))
        assert.is_true(contains(moved, "player1:Shatter"))
        assert.is_true(contains(moved, "player1:Second Wind"))
        assert.is_true(contains(moved, "player1:Cabra Mauler"))
        assert.are.equal("action_choose_action", ptype())
    end)

    it("EB2. a bot opponent is not asked: the first sorted card, each time", function()
        eb_board()
        State.bot_players = { player1 = true }
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        -- EB-b (S79): down to Blue's 0 (was { "Shatter" } while the cast card counted).
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(contains(State.players.player1.discard, "Shatter"))
        assert.are.equal("action_choose_action", ptype())
    end)

    it("EB3. Auto, junk or a name no longer held takes the first sorted card", function()
        eb_board()
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        State.resolve_decision({ auto = true })
        State.resolve_decision({ card_name = "Not In Hand" })
        -- EB-b (S79): the last card is then taken unprompted (Blue counts 0).
        -- Auto took "Cabra Mauler", the junk name "Second Wind": Shatter went last.
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(contains(State.players.player1.discard, "Shatter"))
    end)

    it("EB4. a refused render takes the first sorted card (the cast is never stranded)", function()
        eb_board()
        refuse_render_of("enforce_balance_discard")
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        State._on_pending_decision = nil
        -- EB-b (S79): down to Blue's 0 (was { "Shatter" }).
        assert.are.same({}, State.players.player1.hand)
        assert.is_true(contains(State.players.player2.discard, "Enforce Balance"))
    end)

    it("EB5. class B in the census; a reload abandons the rest and recovers the activation", function()
        assert.are.equal("B", Flow.CLASS.enforce_balance_discard)
        eb_board()
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("enforce_balance_discard", ptype())
        local rec = Flow.capture()
        State.pending_decision = nil
        State._decision_queue = {}
        ResolutionStack.reset()
        Flow.load_record(rec)
        Flow.settle_logical()
        said = {}
        Flow.rehydrate_after_load()
        assert.is_true(said_any("Enforce Balance discard was abandoned"))
        assert.are.equal("action_choose_action", ptype())
    end)

    it("EB6. the renderer: the opponent's own hand on the pick panel, no seat in the sentence", function()
        local calls = {}
        local saved = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(calls, { id = id, attr = attr, val = val })
        end
        local ok = UI_Decision.show({
            type = "enforce_balance_discard",
            player_key = "player1",
            context = { remaining = 2, entries = { { name = "Shatter", label = "Shatter" } } },
        })
        _G.UI.setAttribute = saved
        assert.is_true(ok)
        local text
        for _, c in ipairs(calls) do
            if c.id == "enginePromptText" and c.attr == "text" then
                text = c.val
            end
        end
        assert.is_truthy(text and text:find("ENFORCE BALANCE", 1, true), tostring(text))
        assert.is_truthy(text:find("2 to go", 1, true), text)
        for _, seat in ipairs({ "Red", "Blue", "Player 1", "Player 2", "P1", "P2" }) do
            assert.is_falsy(text:find(seat, 1, true), text)
        end
        assert.are.equal("Shatter", UI_Decision._swift_reaction_slot(1))
    end)
end)

-- =========================================================================
describe("S79 F1 -- rules m1 / m2 / m3", function()
    it("W1. the active seat drags a standee while the window is up: snapped back, one line", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        local snapped = nil
        local obj = {
            type = "Generic",
            getGUID = function()
                return "guid_sm"
            end,
            setPositionSmooth = function(p)
                snapped = p
            end,
            getPosition = function()
                return { x = 5, y = 1, z = 5 }
            end,
        }
        onObjectDrop("Red", obj)
        assert.are.same(State.units.sm.position, snapped)
        -- S193 review R-H6: the line no longer names a swift.
        assert.is_true(said_any("Waiting for the other player."))
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("W2. the active seat drops its OWN card: 'Wait', homed to its own hand, unnamed", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player1", "Brutal Outburst", 5)
        Phases._prompt_action()
        Bridge._card_owners = { ["g-red"] = "player1" }
        local homed = {}
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(homed, pk .. ":" .. guid)
            return true
        end
        Bridge.detect_zone_card = function()
            return "Brutal Outburst", "player1"
        end
        onObjectDrop("Red", card_obj("g-red"))
        assert.are.same({ "player1:g-red" }, homed)
        -- S193 review R-H6: the line no longer names a swift.
        assert.is_true(said_any("Wait — the other player is still deciding."))
        assert.is_false(said_any("Not your card"))
        assert.is_false(said_any("Brutal Outburst"))
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("W3. a fault inside the offer never costs the active player the menu (queue and plain)", function()
        board()
        activate("sm")
        SpellsSwift.offer_proactive_window = function()
            error("boom")
        end
        Phases._prompt_action({ queue = true })
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(said_any("the swift window failed"))
        State.pending_decision = nil
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
    end)
end)

-- =========================================================================
describe("S79 F1 -- cover gaps", function()
    it("G1. BLUE is the active seat: Red is asked, about Blue's unit; Pass -> Blue's menu", function()
        card_unit("ra", "player1", { 14, 1, 14 }, RAIDER)
        card_unit("bact", "player2", { 0, 1, 0 }, RAIDER)
        Engagement.update()
        State.active_player = "player2"
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        assert.is_true(Actions.begin_activation("bact").valid)
        give("player1", "Drown in Oblivion", 5)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player1", pending().player_key)
        assert.are.equal("bact", pending().context.unit_id)
        State.resolve_decision(nil)
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal("player2", pending().player_key)
    end)

    it("G2. Somber Surrender through the window: all three slots walked at the CASTER's seat", function()
        board()
        card_unit("b1", "player2", { 20, 1, 0 }, RAIDER)
        card_unit("b2", "player2", { 20, 1, 6 }, RAIDER)
        State.units.b2.health = State.units.b2.health - 2
        activate("sm")
        give("player2", "Somber Surrender", 10)
        local h1, h2 = State.units.b1.health, State.units.b2.health
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Somber Surrender" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "b1" })
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ target_id = "b2" })
        assert.are.equal("action_select_spell_slot_number", ptype())
        assert.are.equal("player2", pending().player_key)
        State.resolve_decision({ card_name = 2 })
        assert.are.equal(h1 - 2, State.units.b1.health)
        assert.are.equal(h2 + 2, State.units.b2.health)
        assert.are.equal(7, State.players.player2.echo)
    end)

    it("G3. an unrenderable window is a Pass: the menu follows (no freeze, no loop)", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        refuse_render_of("proactive_swift_window")
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("G4. an unrenderable target picker: nothing spent, the menu follows", function()
        board()
        activate("sm")
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        refuse_render_of("action_select_spell_target")
        State.resolve_decision({ card_name = "Brutal Outburst" })
        assert.are.equal("action_choose_action", ptype())
        assert.are.equal(5, State.players.player2.echo)
        assert.is_true(contains(State.players.player2.hand, "Brutal Outburst"))
    end)

    it("G5. a cast refused by play_spell after the pick (Catalyst declined): a Pass, no desync", function()
        board()
        card_unit("acc", "player2", { 3, 1, 0 }, ACCUMULATOR)
        Engagement.update()
        activate("sm")
        give("player2", "Enforce Balance", 1)
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        for _ = 1, 8 do
            table.insert(State.players.player1.hand, "Twin Flames")
        end
        local by_name = 0
        Bridge.discard_hand_card_by_name = function()
            by_name = by_name + 1
        end
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Enforce Balance" })
        assert.are.equal("catalyst", ptype())
        State.resolve_decision({ exhaust = false })
        assert.are.equal("action_choose_action", ptype())
        assert.is_true(contains(State.players.player2.hand, "Enforce Balance"))
        assert.are.equal(1, State.players.player2.echo)
        assert.are.equal(0, by_name)
    end)

    it("G6. a QUEUED menu behind another prompt is not a quiet point yet: asked at promotion", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        State.set_pending_decision({
            type = "hammerhafts_heritage_draw",
            player_key = "player1",
            context = {},
            callback = function() end,
        })
        Phases._prompt_action({ queue = true })
        assert.are.equal("hammerhafts_heritage_draw", ptype())
        State.resolve_decision(nil)
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("G7. a not-offered card dropped by the window's seat goes to ITS hand, unnamed", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Ward of Valcaris")
        Phases._prompt_action()
        Bridge._card_owners = { ["g-ward"] = "player2" }
        local homed = {}
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(homed, pk .. ":" .. guid)
            return true
        end
        Bridge.detect_zone_card = function()
            return "Ward of Valcaris", "player2"
        end
        onObjectDrop("Blue", card_obj("g-ward"))
        assert.are.same({ "player2:g-ward" }, homed)
        assert.is_false(said_any("Ward of Valcaris"))
        assert.are.equal("proactive_swift_window", ptype())
    end)

    it("G8. dropping the SECOND offered card casts that card", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Enforce Balance")
        -- S126: July 2026 FAQ p5 errata ENFORCE BALANCE ("it may only be used on an
        -- opponent who has more cards in hand than you"): the fixture opponent
        -- holds more cards, so the card stays a legal cast.
        for _ = 1, 8 do
            table.insert(State.players.player1.hand, "Twin Flames")
        end
        Phases._prompt_action()
        assert.are.same({ "Drown in Oblivion", "Enforce Balance" }, pending().context.available_swifts)
        Bridge.detect_zone_card = function()
            return "Enforce Balance", "player2"
        end
        onObjectDrop("Blue", card_obj("g-eb"))
        assert.is_true(contains(State.players.player2.discard, "Enforce Balance"))
        assert.is_true(contains(State.players.player2.hand, "Drown in Oblivion"))
    end)

    it("G9. the window's not-offered note does not name the card in public chat", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Ward of Valcaris")
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Ward of Valcaris" })
        assert.is_true(said_any("was not offered"))
        assert.is_false(said_any("Ward of Valcaris"))
    end)

    it("G10. Brutal Outburst (the CHANNEL door) through the window leaves Red's Spell Focus standing", function()
        board()
        activate("sm")
        State.current_activation.spell_focus_active = true
        give("player2", "Brutal Outburst", 5)
        Phases._prompt_action()
        State.resolve_decision({ card_name = "Brutal Outburst" })
        State.resolve_decision({ target_id = "rd" })
        assert.are.equal(3, State.players.player2.echo)
        assert.is_true(State.current_activation.spell_focus_active)
    end)

    it("G11. two copies in hand are offered once", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        give("player2", "Drown in Oblivion")
        assert.are.same({ "Drown in Oblivion" }, SpellsSwift.proactive_window_swifts("player2"))
    end)

    it("G12. the window context carries no unused active_player field", function()
        board()
        activate("sm")
        give("player2", "Drown in Oblivion", 5)
        Phases._prompt_action()
        assert.is_nil(pending().context.active_player)
    end)
end)
