require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.skills")
require("effects.active_relics")
require("phases")

-- =========================================================
-- Helpers
-- =========================================================

local function make_unit(opts)
    local uid = State.add_test_unit(opts)
    return uid
end

local function allow_activation(player_key)
    State.activation_order = {
        last_player = (player_key == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
end

local function activate(unit_id)
    local unit = State.units[unit_id]
    allow_activation(unit.owner)
    Actions.begin_activation(unit_id)
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("ActiveRelics.get_available", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
    end)

    it("returns empty when no activation", function()
        make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            attachments = { "Fang of the Damned" },
        })
        local list = ActiveRelics.get_available("u1")
        assert.are.equal(0, #list)
    end)

    it("returns empty when unit is not the activated one", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            attachments = { "Fang of the Damned" },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
        })
        activate(uid)
        local list = ActiveRelics.get_available("e1")
        assert.are.equal(0, #list)
    end)

    it("returns Fang melee + ranged when reach exists for both", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 }, -- melee reach
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        local melee_found, ranged_found = false, false
        for _, entry in ipairs(list) do
            if entry.attack_type == "melee" then
                melee_found = true
            end
            if entry.attack_type == "ranged" then
                ranged_found = true
            end
            assert.are.equal("Fang of the Damned", entry.relic_name)
            assert.are.equal("attack", entry.kind)
        end
        assert.is_true(melee_found, "expected melee button")
        assert.is_true(ranged_found, "expected ranged button")
    end)

    it("suppresses Fang melee when no enemy in melee reach", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 5, 1, 0 }, -- out of melee reach
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("melee", entry.attack_type)
        end
    end)

    it("suppresses Fang ranged when unit has no ranged stat", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("ranged", entry.attack_type)
        end
    end)

    it("suppresses Fang entirely when bearer health <= 3 (would self-kill)", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
            health = 3,
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("Fang of the Damned", entry.relic_name)
        end
    end)

    it("surfaces Fang when bearer health is 4 (just above cost)", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
            health = 4,
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        local found = false
        for _, entry in ipairs(list) do
            if entry.relic_name == "Fang of the Damned" then
                found = true
            end
        end
        assert.is_true(found, "expected Fang button at health=4")
    end)

    it("suppresses Fang entirely when fang_used flag is set", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
            attachments = { "Fang of the Damned" },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        activate(uid)
        State.current_activation.fang_used = true
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("Fang of the Damned", entry.relic_name)
        end
    end)

    it("returns Spelleater when hand has a spell", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            attachments = { "Spelleater Mask" },
        })
        State.players.player1.hand = { "Twin Flames" }
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        local found = false
        for _, entry in ipairs(list) do
            if entry.relic_name == "Spelleater Mask" then
                assert.are.equal("spell_pick", entry.kind)
                found = true
            end
        end
        assert.is_true(found, "expected Spelleater button")
    end)

    it("suppresses Spelleater when hand has no spell", function()
        _G.CARD_DB["NonSpell"] = { card_type = "unit", rank = "basic" }
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            attachments = { "Spelleater Mask" },
        })
        State.players.player1.hand = { "NonSpell" }
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("Spelleater Mask", entry.relic_name)
        end
    end)

    it("suppresses Spelleater when spelleater_used flag is set", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            attachments = { "Spelleater Mask" },
        })
        State.players.player1.hand = { "Twin Flames" }
        activate(uid)
        State.current_activation.spelleater_used = true
        local list = ActiveRelics.get_available(uid)
        for _, entry in ipairs(list) do
            assert.are_not.equal("Spelleater Mask", entry.relic_name)
        end
    end)

    it("returns empty when no active relics equipped", function()
        local uid = make_unit({
            unit_id = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
        })
        make_unit({
            unit_id = "e1",
            owner = "player2",
            position = { 0.5, 1, 0 },
        })
        activate(uid)
        local list = ActiveRelics.get_available(uid)
        assert.are.equal(0, #list)
    end)
end)
