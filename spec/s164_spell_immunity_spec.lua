-- S164 (agent bridge round 15, review12b B2, SEVERE engine): Spell Immunity against the swifts that affect a unit
-- WITHOUT targeting it. Spell Immunity: "Whenever a spell would affect this unit, it may ignore that spell." July
-- 2026 FAQ, SPELL IMMUNITY: "Is the unit with Spell Immunity still affected? A: No, unless they choose to be
-- affected." The S133 walk (effects/spells_swift.lua _ATTACKER_IMMUNE_EFFECTS) asked the attacker for Shifting
-- Winds, Brewing Fate and Disembody only; S164 adds:
--   Retribution          "deal that same amount of damage back to the attacker" (the window's source_unit_id)
--   Curse of Lethargy    "Choose an enemy that is being activated. That enemy loses 1 AP."
--   Dreadheart's Presence "Choose an enemy that is being activated. During this activation that enemy cannot
--                        perform attacks."
-- The same `spell_immunity` prompt and default as every other immunity walk (ignore = the spell does nothing to it).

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
require("effects.soul_mimicry")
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
local LONDRIEL = "Londriel, Spellwarden" -- Riposte, Spell Immunity 1; ACC 4, RNG 8, POW 5/3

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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Answer every spell_immunity prompt with `ignore`, recording who was asked;
---every other prompt takes the next of `script` (then nil).
local function immunity(ignore, script)
    local asked = {}
    local i = 0
    State._decision_auto_resolver = function(d)
        if d.type == "spell_immunity" then
            table.insert(asked, d.unit_id)
            return { ignore = ignore }
        end
        i = i + 1
        return script and script[i] or nil
    end
    return asked
end

describe("S164 SI -- Spell Immunity against no-target swifts", function()
    local function board()
        card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL) -- the immune attacker, RNG 8, POW 5
        card_unit("D", "player2", { 7.4, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.has_skill("L", "Spell Immunity") and true, "fixture: L is immune")
        assert.is_true(Combat.validate_ranged_attack("L", "D").valid, "fixture: L can shoot D")
    end

    it("RT1. Retribution: an ignoring attacker suffers nothing; an allowing one suffers the hit's damage", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            activate("L")
            die(15) -- a hit: 5 damage to D (12 -> 7, it survives: the damage_suffered window opens)
            State.players.player2.hand = { "Retribution" }
            State.players.player2.echo = 20
            local hp0 = State.units.L.health
            local asked = immunity(ignore, { { card_name = "Retribution" } })
            Actions.perform_attack("L", "D", "ranged", function() end)
            assert.are.equal(12 - 5, State.units.D.health, "the attack landed: " .. chat())
            assert.are.equal(0, count(State.players.player2.hand, "Retribution"), "Retribution was cast: " .. chat())
            assert.are.same({ "L" }, asked, "the attacker was asked (ignore = " .. tostring(ignore) .. "): " .. chat())
            assert.are.equal(ignore and hp0 or (hp0 - 5), State.units.L.health, "ignore = " .. tostring(ignore))
        end
    end)

    it("RT2. Retribution against an attacker without Spell Immunity: nobody is asked, the damage comes back", function()
        card_unit("R", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("R")
        die(15)
        State.players.player2.hand = { "Retribution" }
        State.players.player2.echo = 20
        local asked = immunity(true, { { card_name = "Retribution" } })
        Actions.perform_attack("R", "D", "melee", function() end)
        assert.are.same({}, asked)
        assert.are.equal(12 - 4, State.units.R.health, "the 4 suffered comes back: " .. chat())
    end)

    it("CL1. Curse of Lethargy on an activating immune enemy: ignore keeps its AP; allow takes 1", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            State.players.player2.hand = { "Curse of Lethargy" }
            State.players.player2.echo = 20
            local asked = immunity(ignore, { { card_name = "Curse of Lethargy" } })
            activate("L")
            assert.are.equal(0, count(State.players.player2.hand, "Curse of Lethargy"), "cast: " .. chat())
            assert.are.same({ "L" }, asked, "the activating unit was asked: " .. chat())
            local act = State.current_activation
            assert.is_table(act, "the activation runs")
            assert.are.equal(ignore and 2 or 1, act.ap, "ignore = " .. tostring(ignore))
        end
    end)

    it("DP1. Dreadheart's Presence on an activating immune enemy: ignore leaves it free to attack", function()
        for _, ignore in ipairs({ true, false }) do
            reset_all()
            board()
            State.players.player2.hand = { "Dreadheart's Presence" }
            State.players.player2.echo = 20
            local asked = immunity(ignore, { { card_name = "Dreadheart's Presence" } })
            activate("L")
            assert.are.equal(0, count(State.players.player2.hand, "Dreadheart's Presence"), "cast: " .. chat())
            assert.are.same({ "L" }, asked, "the activating unit was asked: " .. chat())
            assert.are.equal(
                not ignore,
                State.current_activation.cannot_attack == true,
                "ignore = " .. tostring(ignore)
            )
        end
    end)
end)

-- Review fix round (REV76 item 5): the cast line is said at dispatch (Spells.announce_cast, playtest fix B) -- with
-- the targets as DISPATCHED, after the Spell Immunity gate: a unit that ignored the spell is not named.
describe("S164 CL -- the channel door's cast line names only what was dispatched", function()
    it(
        "CL-1. Twin Flames on an immune Londriel (ignores) and a Raider: the line names the Raider only, once",
        function()
            card_unit("L", "player1", { 0, 1, 0 }, LONDRIEL)
            card_unit("R", "player1", { 2, 1, 0 }, RAIDER)
            card_unit("C", "player2", { 0, 1, 6 }, RAIDER)
            activate("C")
            State.players.player2.hand = { "Twin Flames" }
            State.players.player2.echo = 20
            local asked = immunity(true)
            local got = nil
            Spells.play_spell("player2", "Twin Flames", { "L", "R" }, function(r)
                got = r
            end)
            assert.is_true(got ~= nil and got.valid == true, "cast refused: " .. tostring(got and got.reason) .. chat())
            assert.are.same({ "L" }, asked, "Londriel was asked: " .. chat())
            assert.are.equal(12 - 2, State.units.R.health, "the Raider took the spell: " .. chat())
            local lines = {}
            for _, s in ipairs(said) do
                if s:find("casts Twin Flames", 1, true) then
                    lines[#lines + 1] = s
                end
            end
            assert.are.equal(1, #lines, chat())
            assert.truthy(lines[1]:find("on " .. RAIDER, 1, true), lines[1])
            assert.is_nil(
                lines[1]:find(LONDRIEL, 1, true),
                "the unit that ignored the spell is not named: " .. lines[1]
            )
        end
    )
end)
