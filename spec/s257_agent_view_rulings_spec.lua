-- S257 (view): the agent's view (lua/agent_view.lua) after the owner's rulings of 2026-12-16 (docs/decisions.md
-- "Owner rulings of 2026-12-16"; the engine's specs are spec/s257_rulings_*.lua).
--
--   1  the after_attack_roll window names the die that stands (Fortune's Favor's `new_die_value`) and the ACC change
--      a Brewing Fate already made in the first pass (`acc_modifier`)
--   2  the attacker's-seat pass (`_aar_pass == "any_seat"`) says whose roll it is, by the units' owners
--   3  the declared window's "not its activation" label covers Overwatch and the cards' free attacks
--   4  Reaper's Edge against Everlasting Heart: the stake on the question, and the defeat words when a Reaper's Edge
--      carrier may make the kill
--   5  the defeat journal line names the seat the engine pays (an Entrap the Mind controlled unit: the caster)
--
-- Card texts:
--   Brewing Fate: "After a player makes an attack roll, choose one: - That attack has +3 ACC - That attack has -3 ACC"
--   Fortune's Favor: "After a player makes an attack roll, roll an extra die. Use either of the die results to resolve
--     the attack."
--   Reaper's Edge: "Non-Seeker enemies defeated by this unit are banished."
--   Everlasting Heart: "When this unit is defeated, if it's not a Seeker, return it to its owner's hand."
-- Boneclaw Raider: ACC 2, DEF 12, HP 12. Jonru's Collector: cost 3.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_CHOOSER = SpellsSwift.bot_reaction_chooser

local RAIDER = "Boneclaw Raider"
local COLLECTOR = "Jonru's Collector"
local HEART = "Everlasting Heart"
local EDGE = "Reaper's Edge"
local BREW = "Brewing Fate"
local FAVOR = "Fortune's Favor"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    SpellsSwift.bot_reaction_chooser = PRISTINE_CHOOSER
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function text_of(x)
    if type(x) == "table" then
        return table.concat(x, "\n")
    end
    return tostring(x)
end

---Answers each after_attack_roll reaction from `by_seat[pk]` (a list, in turn; nil = pass) and, at `seat`'s turn,
---calls `look(d)` first (the view read while the prompt is up).
local function reacting(by_seat, seat, look)
    local n = {}
    State._decision_auto_resolver = function(d)
        if d.type ~= "swift_reaction" or (d.context or {}).window_type ~= "after_attack_roll" then
            return nil
        end
        local pk = d.player_key
        if pk == seat and look then
            look(d)
        end
        n[pk] = (n[pk] or 0) + 1
        return (by_seat[pk] or {})[n[pk]]
    end
end

---Red's Raider `a` (active) against Blue's Raider `d`, in melee.
local function melee_board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER)
    activate("a")
    assert.is_true(Combat.validate_melee_attack("a", "d").valid, "fixture: a can melee d")
end

-- =========================================================================
describe("S257 view 1: the after-roll window names the die and the ACC that stand", function()
    before_each(fresh)
    after_each(teardown)

    it("1a. after the defender's Fortune's Favor the attacker's pass reads the new die", function()
        melee_board()
        local AV = view("player1")
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { FAVOR }
        local note = nil
        reacting({ player2 = { { card_name = FAVOR, targets = { 15, "new" } } } }, "player1", function(d)
            note = AV.prompt_stakes(d).attacks_note
        end)
        die(4)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_string(note, "the attacker's seat was asked")
        assert.truthy(note:find("rolled 15", 1, true), note)
        assert.falsy(note:find("rolled 4", 1, true), note)
        assert.truthy(note:find("the roll was 4", 1, true), note)
        -- 15 + ACC 2 = 17 vs DEF 12
        assert.truthy(note:find("as it stands: a hit (total 17 vs DEF 12", 1, true), note)
    end)

    it("1b. the defender's Brewing Fate -3 is shown as applied, with what stands", function()
        melee_board()
        local AV = view("player1")
        State.players.player1.hand = { BREW }
        State.players.player2.hand = { BREW }
        local note = nil
        reacting({ player2 = { { card_name = BREW, targets = { "minus" } } } }, "player1", function(d)
            note = AV.prompt_stakes(d).attacks_note
        end)
        die(10)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_string(note, "the attacker's seat was asked")
        assert.truthy(note:find("rolled 10", 1, true), note)
        assert.truthy(note:find("ACC -3 (Brewing Fate, already applied)", 1, true), note)
        -- 10 + 2 - 3 = 9 vs 12: a graze; a hit needs 13 (12 - (2 - 3))
        assert.truthy(note:find("as it stands: a graze (total 9 vs DEF 12; a hit needs 13+)", 1, true), note)
    end)

    it("1c. control: a plain roll keeps its words", function()
        melee_board()
        local AV = view("player1")
        local st = AV.prompt_stakes({
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "after_attack_roll",
                trigger_context = { attacker_id = "a", target_id = "d", attack_type = "melee", die_value = 17 },
            },
        })
        assert.truthy(st.attacks_note:find("rolled 17 (not scored yet)", 1, true), st.attacks_note)
        assert.falsy(st.attacks_note:find("Brewing Fate", 1, true), st.attacks_note)
    end)
end)

-- =========================================================================
describe("S257 view 2: the attacker's-seat pass says whose roll it is", function()
    before_each(fresh)
    after_each(teardown)

    it("2a. the seat's own unit's roll: said so, with the die and what stands", function()
        melee_board()
        local AV = view("player1")
        State.players.player1.hand = { BREW }
        local info, win = nil, nil
        reacting({}, "player1", function(d)
            info = text_of(AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {}))
            win = AV.swift_window({ pk = "player1" }, d.context)
        end)
        die(9)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_string(info, "the attacker's seat was asked")
        assert.truthy(info:find("your own unit's attack roll", 1, true), info)
        assert.truthy(info:find(AV.code("a") .. " on " .. AV.code("d"), 1, true), info)
        assert.truthy(info:find("die 9", 1, true), info)
        assert.truthy(info:find("as it stands: a graze (total 11 vs DEF 12; a hit needs 10+)", 1, true), info)
        assert.is_falsy(win.mine)
    end)

    it("2b. a same-owner attack asks the other seat: the enemy's roll on the enemy's own unit", function()
        melee_board()
        card_unit("b", "player1", { -1.6, 1, 0 }, RAIDER)
        local AV = view("player2")
        State.players.player2.hand = { BREW }
        local info = nil
        reacting({}, "player2", function(d)
            assert.are.equal("any_seat", d.context.trigger_context._aar_pass, "PRECONDITION: the second pass")
            info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {}))
        end)
        Actions.after_attack_roll_then("a", "b", "melee", 9, function() end)
        assert.is_string(info, "Blue's seat was asked")
        assert.truthy(info:find("the enemy's attack roll", 1, true), info)
        assert.truthy(info:find("the enemy's own unit", 1, true), info)
        assert.falsy(info:find("your own unit", 1, true), info)
    end)

    it("2c. the printed pass (the defender's seat) gets no attacker's-seat line", function()
        melee_board()
        local AV = view("player2")
        State.players.player2.hand = { BREW }
        local info = nil
        reacting({}, "player2", function(d)
            info = text_of(AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {}))
        end)
        die(9)
        Actions.perform_attack("a", "d", "melee", function() end)
        assert.is_string(info)
        assert.falsy(info:find("attack roll:", 1, true), info)
    end)
end)

-- =========================================================================
describe("S257 view 3: the declared window's out-of-activation label", function()
    before_each(fresh)
    after_each(teardown)

    it("3a. an attack by a unit not activating names Overwatch and the free attacks too", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("h", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("a")
        local AV = view("player1")
        local st = AV.prompt_stakes({
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "attack_declared",
                trigger_context = { attacker_id = "h", target_id = "a", attack_type = "melee" },
            },
        })
        local note = st.attacks_note
        assert.truthy(note:find("(not its activation: ", 1, true), note)
        assert.truthy(note:find("Overwatch", 1, true), note)
        assert.truthy(note:find("free attack", 1, true), note)
    end)
end)

-- =========================================================================
describe("S257 view 4: Reaper's Edge against Everlasting Heart", function()
    before_each(fresh)
    after_each(teardown)

    ---player1's Heart carrier, player2's Reaper's Edge killer.
    local function setup(initiative)
        card_unit("carrier", "player1", { 0, 1, 0 }, COLLECTOR)
        assert.is_true(EffectRegistry.equip_attachment("carrier", HEART, "heart_card", { reason = "play" }))
        State.units.carrier.relic_card_guid = "heart_card"
        card_unit("killer", "player2", { 2, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("killer", EDGE, "edge_card", { reason = "play" }))
        State.initiative = initiative
        State.active_player = "player2"
    end

    local function kill()
        Combat.apply_damage_seq(
            { "carrier" },
            50,
            { source = "attack", source_unit_id = "killer" },
            "killer",
            function() end
        )
        local d = State.pending_decision
        assert.are.equal("ability_choice", d and d.type)
        return d
    end

    it("4a. the carrier's owner holds the initiative: its own card, the banish out of the game", function()
        setup("player1")
        local AV = view("player1")
        local d = kill()
        local info = AV.CHOICE_INFO.ability_choice(nil, d, d.context)
        assert.truthy(info:find(AV.code("carrier"), 1, true), info)
        assert.truthy(info:find("YOUR card", 1, true), info)
        assert.truthy(info:find("out of the game", 1, true), info)
        assert.truthy(info:find("initiative", 1, true), info)
        local rows = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        local by = {}
        for _, r in ipairs(rows) do
            by[r.send] = r.label
        end
        assert.truthy(tostring(by.heart):find("back to your hand", 1, true), AV.json(rows))
        assert.truthy(tostring(by.banish):find("out of the game", 1, true), AV.json(rows))
    end)

    it("4b. the killer's owner holds the initiative: the enemy's card", function()
        setup("player2")
        local AV = view("player2")
        local d = kill()
        assert.are.equal("player2", d.player_key)
        local info = AV.CHOICE_INFO.ability_choice(nil, d, d.context)
        assert.truthy(info:find("the ENEMY's card", 1, true), info)
        assert.falsy(info:find("YOUR card", 1, true), info)
        local rows = AV.full_options({ pk = "player2", kind = "decision", decision = d })
        local by = {}
        for _, r in ipairs(rows) do
            by[r.send] = r.label
        end
        assert.truthy(tostring(by.heart):find("back to the enemy's hand", 1, true), AV.json(rows))
    end)

    it("4c. the defeat words of a Heart carrier with a Reaper's Edge enemy on the board", function()
        setup("player2")
        local AV = view("player1")
        local w = AV.defeat_words("carrier", "player1")
        assert.truthy(w:find("back to your hand", 1, true), w)
        assert.truthy(w:find(EDGE, 1, true), w)
        assert.truthy(w:find("the initiative player (the enemy) chooses", 1, true), w)
        -- the numbers are unchanged
        local dw = AV.defeat_worth("carrier")
        assert.are.equal(3, dw.worth)
        assert.are.equal(10, dw.loss)
        assert.is_true(dw.heart)
    end)

    it("4d. control: no Reaper's Edge on the board, the card back to hand as before", function()
        setup("player1")
        EffectRegistry.unequip_attachment("killer", EDGE, nil, { reason = "transfer" })
        local AV = view("player1")
        local w = AV.defeat_words("carrier", "player1")
        assert.truthy(w:find("back to your hand", 1, true), w)
        assert.falsy(w:find(EDGE, 1, true), w)
    end)
end)

-- =========================================================================
describe("S257 view 5: the defeat journal names the seat the engine pays", function()
    before_each(fresh)
    after_each(teardown)

    ---Red's c1 is active and controls Blue's t (Entrap the Mind); Blue's e2 stands by.
    local function control()
        card_unit("c1", "player1", { 20, 1, 20 }, RAIDER, 30)
        card_unit("t", "player2", { 0, 1, 0 }, COLLECTOR)
        card_unit("e2", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        activate("c1")
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "t"))
        assert.are.equal("player1", State.units.t.owner, "PRECONDITION: controlled")
        assert.are.equal("player2", State.units.t._entrapped_true_owner)
    end

    local function defeat_line(AV, seat)
        for _, s in ipairs(AV.journal_events(seat)) do
            if s:find("is defeated", 1, true) then
                return s
            end
        end
        return nil
    end

    for _, case in ipairs({ { killer = "e2", who = "its real owner's" }, { killer = "c1", who = "the caster's" } }) do
        it("5a. a controlled unit killed by " .. case.who .. " unit: the caster is paid", function()
            control()
            local AV = view("player1")
            AV.install("player1")
            State.units.t.health = 0
            local done = 0
            Combat.process_defeat("t", case.killer, function()
                done = done + 1
            end)
            assert.are.equal(1, done)
            assert.are.equal(3, State.players.player1.mastery, "the engine pays the caster")
            assert.are.equal(0, State.players.player2.mastery)
            local line = defeat_line(AV, "player2")
            assert.is_string(line)
            assert.truthy(line:find("(player1 +3 mastery)", 1, true), line)
            assert.falsy(line:find("player2 +", 1, true), line)
        end)
    end

    it("5b. control: an enemy's kill of an uncontrolled unit names that enemy, as the engine pays", function()
        card_unit("k", "player1", { 0, 1, 0 }, RAIDER, 30)
        card_unit("v", "player2", { 1.6, 1, 0 }, COLLECTOR)
        local AV = view("player1")
        AV.install("player1")
        State.units.v.health = 0
        Combat.process_defeat("v", "k", function() end)
        assert.are.equal(3, State.players.player1.mastery)
        local line = defeat_line(AV, "player1")
        assert.truthy(line:find("(player1 +3 mastery)", 1, true), line)
    end)

    it("5c. the defeat words of a controlled unit: the caster gains, the real owner loses the relic's 10", function()
        control()
        assert.is_true(EffectRegistry.equip_attachment("t", "Guardian's Aegis", "aegis_card", { reason = "play" }))
        State.players.player1.mastery = 20
        State.players.player2.mastery = 20
        local AV = view("player1")
        local w = AV.defeat_words("t", "player1")
        assert.truthy(w:find("defeat: you +3", 1, true), w)
        assert.truthy(w:find("enemy -10", 1, true), w)
    end)
end)
