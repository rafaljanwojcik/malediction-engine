-- S144 Q3 (round 7 U-11) -- units put into play outside the deploy phase enter
-- REFRESHED.
--
-- July 2026 rulebook p10 (rules_july2026_diff.md row 16): "Units can be in one
-- of two states ... REFRESHED (upright) or EXHAUSTED (sideways). Units enter
-- play refreshed. Refreshed units can be activated, but exhausted units cannot."
-- Built S121 at the three unit builders: Bridge's two deploy builders
-- (exhausted = false), effects/skills.lua _build_summoned_unit (Necromancy,
-- Call Spellbound) and Spells._deploy_unit (default refreshed; `exhausted =
-- true` only where the card says so). s121_july_rules_spec row 10 pins
-- _deploy_unit's default alone; this file drives each CARD through its real
-- door and reads the unit it put into play.
--
-- Card text that names a state (cards.lua):
--   Mind Harvest: "your opponent must deploy it exhausted without spending echo"
--   Convoke Fallen: "play it exhausted without spending echo"
-- Every other door is silent on the state, so the rulebook default applies.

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.convoke")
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

local RAIDER = "Boneclaw Raider" -- elite unit
local DEAD = "Dead-at-Arms" -- basic Fallen unit
local SHADE = "Umberland Shade" -- basic Fallen Spirit
local SPELLBOUND = "Spellbound Bahig'udjin" -- basic Spellbound unit
local MORRIDA = "Countess Morrida Umberland" -- seeker, Necromancy
local NARIEV = "Nariev, Master of the Grotesque" -- unique, Call Spellbound
local MASHR = "Mashr" -- basic, Convoke Fallen
local XBOW = "Citadel Crossbowman" -- basic caster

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

local real_print
local chat_lines = {}
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    chat_lines = {}
    _G.printToAll = function(m)
        table.insert(chat_lines, tostring(m))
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
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(chat_lines, " | ")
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
    State.units[id].guid = "g_" .. id
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

---Every unit of `card_name` in play that was not there in `before`.
local function new_units(before, card_name)
    local out = {}
    for id, u in pairs(State.units) do
        if not before[id] and u.card_name == card_name then
            table.insert(out, id)
        end
    end
    return out
end

local function ids()
    local out = {}
    for id in pairs(State.units) do
        out[id] = true
    end
    return out
end

---Answer every prompt with `answer(entry)` or {}.
local function drive(answer)
    State._decision_auto_resolver = function(entry)
        if answer then
            local a = answer(entry)
            if a ~= nil then
                return a
            end
        end
        if entry.type == "die_roll" then
            return 10
        end
        return {}
    end
end

local function caster(pk, pos)
    card_unit("caster", pk or "player1", pos or { -12, 1, -12 }, XBOW)
    activate("caster")
    State.players[pk or "player1"].echo = 20
end

local function one_new(before, card_name)
    local n = new_units(before, card_name)
    assert.are.equal(1, #n, "exactly one " .. card_name .. " put into play: " .. chat())
    return State.units[n[1]]
end

describe("S144 Q3 -- units put into play outside the deploy phase (U-11, RB p10)", function()
    it("R1. Duplicate ('Play and deploy this copy nearby') -- refreshed", function()
        card_unit("ally", "player1", { 0, 1, 0 }, RAIDER)
        caster()
        table.insert(State.players.player1.hand, "Duplicate")
        State.players.player1.deck = { RAIDER, DEAD }
        drive()
        local before = ids()
        local res = Spells.play_spell("player1", "Duplicate", { "ally" })
        assert.is_true(res and res.valid, res and res.reason)
        assert.is_false(one_new(before, RAIDER).exhausted)
    end)

    it("R2. Dimension Breach ('Play a unit and deploy it anywhere') -- refreshed", function()
        caster()
        State.players.player1.hand = { "Dimension Breach", RAIDER }
        drive()
        local before = ids()
        local res = Spells.play_spell("player1", "Dimension Breach", { RAIDER, { 8, 1, 8 } })
        assert.is_true(res and res.valid, res and res.reason)
        assert.is_false(one_new(before, RAIDER).exhausted)
    end)

    it("R3. Answer the Call ('deploy it as a reinforcement to an engaged ally') -- refreshed", function()
        card_unit("ally", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        caster()
        Engagement.update()
        State.players.player1.hand = { "Answer the Call", DEAD }
        drive()
        local point = Spells._nearby_deploy_point and Spells._nearby_deploy_point("ally")
        assert.is_truthy(point, "fixture: a legal reinforcement point")
        local before = ids()
        local res = Spells.play_spell("player1", "Answer the Call", { DEAD, "ally", point })
        assert.is_true(res and res.valid, res and res.reason)
        assert.is_false(one_new(before, DEAD).exhausted)
    end)

    it("R4. Decree of Valcaris ('deploy another unit ... in its place') -- refreshed", function()
        card_unit("ally", "player1", { 0, 1, 0 }, RAIDER)
        caster()
        State.players.player1.hand = { "Decree of Valcaris", DEAD }
        drive()
        local before = ids()
        local res = Spells.play_spell("player1", "Decree of Valcaris", { "ally", DEAD })
        assert.is_true(res and res.valid, res and res.reason)
        assert.is_false(one_new(before, DEAD).exhausted)
    end)

    it("R5. Deadly Bargain ('You may play one Spirit unit, deploying it in place') -- refreshed", function()
        card_unit("ally", "player1", { 0, 1, 0 }, DEAD)
        caster()
        State.players.player1.hand = { "Deadly Bargain", SHADE }
        drive()
        local before = ids()
        local res = Spells.play_spell("player1", "Deadly Bargain", { "ally", nil, SHADE })
        assert.is_true(res and res.valid, res and res.reason)
        assert.is_false(one_new(before, SHADE).exhausted)
    end)

    it("R6. Mind Harvest ('your opponent must deploy it exhausted') -- EXHAUSTED, as printed", function()
        caster()
        State.players.player1.hand = { "Mind Harvest" }
        State.players.player2.hand = { RAIDER }
        drive()
        local before = ids()
        -- S321 (owner ruling 2026-12-26): the normal deploy rules -- a point in player2's zone
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        local res = Spells.play_spell("player1", "Mind Harvest", { RAIDER, { 12, 1, 12 } })
        assert.is_true(res and res.valid, res and res.reason)
        local u = one_new(before, RAIDER)
        assert.are.equal("player2", u.owner)
        assert.is_true(u.exhausted)
    end)

    it("R7. Necromancy ('Play and deploy it nearby') -- refreshed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MORRIDA)
        activate("m")
        State.players.player1.discard = { DEAD }
        drive()
        local before = ids()
        local res = nil
        APSkills.use_skill("m", "Necromancy", { DEAD }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, (res and res.reason or "no result") .. " " .. chat())
        assert.is_false(one_new(before, DEAD).exhausted)
    end)

    it("R8. Call Spellbound ('You may play it and deploy it within 6 inches') -- refreshed", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        activate("n")
        State.players.player1.deck = { SPELLBOUND, DEAD }
        State.players.player1.echo = 20 -- S292 (ring F28): playing the card costs its echo
        drive()
        local before = ids()
        local res = nil
        APSkills.use_skill("n", "Call Spellbound", { SPELLBOUND, "deploy" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, (res and res.reason or "no result") .. " " .. chat())
        assert.is_false(one_new(before, SPELLBOUND).exhausted)
    end)

    it(
        "R9. Convoke Fallen ('play it exhausted ... deploy it in this unit's place') -- EXHAUSTED, as printed",
        function()
            card_unit("mashr", "player1", { 0, 1, 0 }, MASHR)
            card_unit("foe", "player2", { 6, 1, 0 }, RAIDER)
            State.players.player1.deck = { DEAD, RAIDER }
            assert.is_truthy(ConvokeFallen, "fixture: effects/convoke.lua loaded")
            local offered = 0
            drive(function(entry)
                if entry.type == "convoke_fallen" then
                    offered = offered + 1
                    return { card_name = DEAD }
                end
                return nil
            end)
            local before = ids()
            State.units.mashr.health = 0
            Combat.process_defeat("mashr", "foe", function() end)
            local n = new_units(before, DEAD)
            assert.are.equal(1, offered, "the Convoke Fallen offer: " .. chat())
            assert.are.equal(1, #n, "Convoke Fallen put the Fallen unit into play: " .. chat())
            assert.is_true(State.units[n[1]].exhausted)
        end
    )
end)
