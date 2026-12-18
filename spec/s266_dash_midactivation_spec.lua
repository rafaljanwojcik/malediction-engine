-- S266 fix 5 (triage #18): Dash gained during the unit's own activation.
--
-- SKILL_DB["Dash"]: "During this unit's activation, it may perform a free move."
-- OWNER RULING 2026-12-18: a unit that gains Dash during its own activation
-- (a relic exchange that hands it Boots of Celerity) gets the free move in that
-- same activation, once per activation: a unit that already used its Dash, lost
-- the item and regained it, gets no second one.
-- Every unit and card is its REAL CARD_DB row.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.legacies")
require("terrain")
require("endgame")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local MASHR = "Mashr" -- basic, no Dash
local BOOTS = "Boots of Celerity" -- relic, grants Dash 1

describe("S266 -- Dash gained mid-activation", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function card_unit(id, owner, pos, card_name)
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
        })
        EffectRegistry.register_unit_skills(id)
        return id
    end

    local function activate(uid)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local res = Actions.begin_activation(uid)
        assert.is_true(res and res.valid or false)
    end

    local function boots_grant_dash()
        local found = false
        for _, s in ipairs(CARD_DB[BOOTS].skills or {}) do
            found = found or s.name == "Dash"
        end
        assert.is_true(found, "fixture drift: Boots of Celerity grants Dash")
    end

    it("H1. the active unit that gains Dash mid-activation gets the free move now", function()
        boots_grant_dash()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        activate("m")
        assert.is_false(Actions.has_free_move(), "no Dash at the start")
        local ok = EffectRegistry.equip_attachment("m", BOOTS, nil, { reason = "transfer" })
        assert.is_true(ok ~= false, "fixture: the relic equips")
        assert.is_true(Actions.has_free_move(), "Dash gained during the activation is usable in it")
        assert.is_true(Actions.use_free_move())
        assert.is_false(Actions.has_free_move(), "once")
    end)

    it("H2. used, lost and regained in the same activation: no second free move", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        activate("m")
        EffectRegistry.equip_attachment("m", BOOTS, nil, { reason = "transfer" })
        assert.is_true(Actions.use_free_move())
        EffectRegistry.unequip_attachment("m", BOOTS, nil, { reason = "transfer" })
        EffectRegistry.equip_attachment("m", BOOTS, nil, { reason = "transfer" })
        assert.is_false(Actions.has_free_move(), "Dash is once per activation")
    end)

    it("H3. Dash gained by a unit that is NOT activating gives the active unit nothing", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("o", "player1", { 5, 1, 0 }, MASHR)
        activate("m")
        EffectRegistry.equip_attachment("o", BOOTS, nil, { reason = "transfer" })
        assert.is_false(Actions.has_free_move())
    end)

    it("H4. Dash held from the start of the activation still works as before", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        EffectRegistry.equip_attachment("m", BOOTS, nil, { reason = "transfer" })
        activate("m")
        assert.is_true(Actions.has_free_move())
    end)
end)
