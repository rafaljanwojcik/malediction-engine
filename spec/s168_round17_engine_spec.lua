-- S168 (agent bridge round 17, review14c L2): the engine half. The damage_absorb prompt context carries the
-- target's own reductions already taken off its `damage` (`reduced_by`), so the view can say what the absorber really
-- takes (FAQ p34 PROTECTION + RESISTANCE: the absorb is the figure BEFORE the target's reductions). Read-only: no
-- rule changes. docs/progress/phase_4j.md "Round 17".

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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, Dash, Nimble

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
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local KNIGHT = "Knight of Astaris" -- Protection 1, Shield Wall 1, HP 12
local CORPSE = "Stitched Corpse" -- Resistance 1, POW 2/1, DEF 8, HP 8

describe("S168 engine: the damage_absorb context names the target's reductions", function()
    it(
        "L2. a Resistance target: damage 3 after its reduction, reduced_by 1; the absorber takes the unreduced 4",
        function()
            card_unit("t", "player2", { 0, 1, 0 }, CORPSE)
            card_unit("k", "player2", { 1.6, 1, 0 }, KNIGHT)
            card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
            local seen = nil
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    seen = { damage = d.context.damage, reduced_by = d.context.reduced_by }
                    return { absorb = true }
                end
                return nil
            end
            Combat.apply_damage("t", 4, { source = "attack", source_unit_id = "e" }, function() end)
            assert.are.same({ damage = 3, reduced_by = 1 }, seen, chat())
            assert.are.equal(12 - 4, State.units.k.health, "the engine absorbs the unreduced 4 (unchanged)")
            assert.are.equal(8, State.units.t.health)
        end
    )

    it("L2. no reduction on the target: reduced_by 0", function()
        card_unit("t", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 1.6, 1, 0 }, KNIGHT)
        card_unit("e", "player1", { 0, 1, 8 }, RAIDER)
        local seen = nil
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                seen = d.context.reduced_by
                return { absorb = false }
            end
            return nil
        end
        Combat.apply_damage("t", 4, { source = "attack", source_unit_id = "e" }, function() end)
        assert.are.equal(0, seen, chat())
    end)
end)
