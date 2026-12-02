-- S110 -- an absorber whose health reaches 0 is DEFEATED.
--
-- Play-test report (play3 game 2 R7): "my Truestone Exemplar (1 hp) absorbed a
-- 5-damage hit with Protection, went to 0/16 hp and stayed on the board,
-- activatable, for the rest of the game, while Rogarth died anyway."
--
-- Protection: "Once per activation, this unit may absorb damage that would be
-- dealt to a nearby ally. Damage exceeding this unit's health is dealt to the
-- original target." Martyr's Vexillum prints the same absorb (allies within
-- 3"). Both handlers wrote the absorber's health straight down to 0 and fired
-- on_lethal_damage, and NOTHING processed the defeat: Combat.apply_damage does
-- not defeat (its callers do), and the caller only ever checks the ORIGINAL
-- target. Rogarth dying "anyway" was the overflow (5 - 1 = 4 onto a 2-hp
-- Rogarth) and is rules-correct.
--
-- The order follows Rush of Salvation's (S55 review #5): the absorber's defeat
-- is processed BEFORE the overflow lands on the original target.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()
local saved_spawn_husk

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = function() end
    Combat._die_override = 15
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
end

local husks
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    husks = {}
    saved_spawn_husk = Endgame.spawn_husk
    Endgame.spawn_husk = function(_pos, relic_name)
        table.insert(husks, relic_name)
        return "husk_" .. #husks
    end
end)

after_each(function()
    Endgame.spawn_husk = saved_spawn_husk
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    _tts_mock.restore()
end)

---A unit from its real CARD_DB row (stats through the deploy mapper, the
---printed skills), registered the way deploy does. Base radius 0.5".
local function card_unit(id, owner, card_name, pos, opts)
    opts = opts or {}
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
        health = opts.health or stats.hp,
        attachments = opts.attachments or {},
        base_radius = 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function defeat_spy()
    local defeats = {}
    Events.on("on_unit_defeated", function(ev)
        table.insert(defeats, ev.unit_id .. "<" .. tostring(ev.killer_id))
    end, { source_id = "s110_defeat_spy" })
    return defeats
end

-- Truestone (TS) nearby Rogarth (RG): centres 1.5" apart, rims 0.5" apart.
-- The enemy (EN) stands adjacent to Rogarth on the other side.
local function board(ts_health, rg_health, ts_opts)
    ts_opts = ts_opts or {}
    ts_opts.health = ts_health
    card_unit("TS", "player1", "Truestone Exemplar", { 0, 1, 0 }, ts_opts)
    card_unit("RG", "player1", "Rogarth, the Breaker", { 1.5, 1, 0 }, { health = rg_health })
    card_unit("EN", "player2", "Knight of Astaris", { 2.6, 1, 0 })
    assert.is_true(Movement.is_within("TS", "RG", 1), "PRECONDITION: Truestone is nearby Rogarth")
end

---Damage RG through the async pipeline as EN's attack would, answering the
---absorb prompt Yes. Returns the on_complete count.
local function hit_rogarth(amount)
    State._decision_auto_resolver = function(d)
        if d.type == "damage_absorb" then
            return { absorb = true }
        end
        return nil
    end
    local completed = 0
    Combat.apply_damage("RG", amount, { source = "attack", source_unit_id = "EN" }, function()
        completed = completed + 1
    end)
    return completed
end

describe("S110 an absorber reaching 0 health is defeated", function()
    describe("Protection (Truestone Exemplar, Protection 2)", function()
        it("the play-test: 1 hp Truestone absorbs 5 for a 2 hp Rogarth -- both defeated, absorber FIRST", function()
            board(1, 2)
            local res = Actions.begin_activation("EN")
            assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
            local defeats = defeat_spy()
            local result
            Combat._die_override = 20 -- a crit hit: POW 4 + crit, comfortably over 3
            Actions.perform_attack("EN", "RG", "melee", function(r)
                result = r
            end)
            assert.are.equal("damage_absorb", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ absorb = true })

            assert.is_table(result, "the attack completed")
            assert.is_true(result.damage >= 3, "PRECONDITION: the blow is lethal through the absorb")
            assert.is_nil(State.units.TS, "the 0-hp Truestone left the board")
            assert.is_nil(State.units.RG, "the overflow killed Rogarth")
            assert.are.same({ "TS<EN", "RG<EN" }, defeats, "absorber first, then the original target")
            assert.are.equal(7 + 9, State.players.player2.mastery, "both defeats paid the attacker's seat")
        end)

        it("overkill: 1 hp Truestone absorbs 1 of 5, Rogarth takes the 4 overflow and survives", function()
            board(1, 16)
            local defeats = defeat_spy()
            local completed = hit_rogarth(5)
            assert.are.equal(1, completed, "the damage completed exactly once")
            assert.is_nil(State.units.TS)
            assert.are.same({ "TS<EN" }, defeats, "credited to the damage source")
            assert.are.equal(7, State.players.player2.mastery)
            assert.are.equal(12, State.units.RG.health, "the 4 overflow reached the original target")
        end)

        it("exact-lethal: 3 hp Truestone absorbs exactly 3 -- defeated, Rogarth untouched", function()
            board(3, 16)
            local defeats = defeat_spy()
            assert.are.equal(1, hit_rogarth(3))
            assert.is_nil(State.units.TS)
            assert.are.same({ "TS<EN" }, defeats)
            assert.are.equal(16, State.units.RG.health)
        end)

        it("survivable: 10 hp Truestone absorbs 3 -- stays on the board at 7, no defeat", function()
            board(10, 16)
            local defeats = defeat_spy()
            assert.are.equal(1, hit_rogarth(3))
            assert.are.equal(7, State.units.TS.health)
            assert.are.same({}, defeats)
            assert.are.equal(0, State.players.player2.mastery)
            assert.are.equal(16, State.units.RG.health)
        end)

        it("the absorber's defeat is processed BEFORE the overflow lands", function()
            board(1, 16)
            local rg_health_at_defeat
            Events.on("on_unit_defeated", function(ev)
                if ev.unit_id == "TS" then
                    rg_health_at_defeat = State.units.RG.health
                end
            end, { source_id = "s110_order_spy" })
            hit_rogarth(5)
            assert.are.equal(16, rg_health_at_defeat, "Rogarth had not yet taken the overflow")
        end)

        it("a relic carrier drops its relic as a husk", function()
            board(1, 16, { attachments = { "Helm of Wrath" } })
            assert.are.equal("relic", CARD_DB["Helm of Wrath"].card_type, "PRECONDITION: a relic")
            hit_rogarth(5)
            assert.is_nil(State.units.TS)
            assert.are.same({ "Helm of Wrath" }, husks, "the relic dropped as a husk")
        end)

        it("a throwing on_lethal_damage handler still defeats the absorber and drains once", function()
            board(1, 16)
            Events.on("on_lethal_damage", function()
                error("an on_lethal_damage handler blew up")
            end, { source_id = "s110_throwing_lethal" })
            local completed = hit_rogarth(5)
            assert.are.equal(1, completed)
            assert.is_nil(State.units.TS)
            assert.are.equal(12, State.units.RG.health)
        end)

        -- AMENDED S123 (owner ruling 2026-11-15): Protection works while the
        -- protector is exhausted -- "Once/Twice/Thrice per activation, this
        -- unit may absorb damage that would be dealt to a nearby ally" has no
        -- refreshed condition. This example asserted the active (exhausted)
        -- Truestone was never offered the absorb; it now asserts it is.
        it("the ACTIVE (exhausted) Truestone IS offered the absorb (owner ruling 2026-11-15)", function()
            board(1, 16)
            State.active_player = "player1"
            State.initiative = "player1"
            State.activation_order.last_player = "player2"
            local res = Actions.begin_activation("TS")
            assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
            assert.is_true(State.units.TS.exhausted, "PRECONDITION: activation exhausts at its start")
            local offered = false
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    offered = true
                end
                return { absorb = true }
            end
            Combat.apply_damage("RG", 5, { source = "attack", source_unit_id = "EN" }, function() end)
            assert.is_true(offered)
            assert.is_nil(State.units.TS, "the 1 hp Truestone absorbed 1 and was defeated")
            assert.are.equal(12, State.units.RG.health, "the 4 overflow reached Rogarth")
        end)
    end)

    describe("Protection (Knight of Astaris, Protection 1)", function()
        it("a 2 hp Knight absorbs 2 of 4 for its ally: defeated (5 mastery), the ally takes 2", function()
            card_unit("KN", "player1", "Knight of Astaris", { 0, 1, 0 }, { health = 2 })
            card_unit("RG", "player1", "Rogarth, the Breaker", { 1.5, 1, 0 })
            card_unit("EN", "player2", "Truestone Exemplar", { 2.6, 1, 0 })
            local defeats = defeat_spy()
            assert.are.equal(1, hit_rogarth(4))
            assert.is_nil(State.units.KN)
            assert.are.same({ "KN<EN" }, defeats)
            assert.are.equal(5, State.players.player2.mastery)
            assert.are.equal(14, State.units.RG.health)
        end)
    end)

    describe("Martyr's Vexillum", function()
        local function vex_board(bearer_health)
            Legacies.register("player1", "Martyr's Vexillum")
            card_unit("VX", "player1", "Knight of Astaris", { -2, 1, 0 }, {
                health = bearer_health,
                attachments = { "Martyr's Vexillum" },
            })
            card_unit("RG", "player1", "Rogarth, the Breaker", { 1.5, 1, 0 })
            card_unit("EN", "player2", "Truestone Exemplar", { 2.6, 1, 0 })
            assert.is_true(Movement.is_within("VX", "RG", 3), "PRECONDITION: within 3 inches")
            assert.is_false(Movement.is_within("VX", "RG", 1), "PRECONDITION: no Protection overlap")
        end

        it("a 1 hp bearer absorbs 1 of 5: defeated, the Vexillum drops as a husk, overflow 4", function()
            vex_board(1)
            local defeats = defeat_spy()
            assert.are.equal(1, hit_rogarth(5))
            assert.is_nil(State.units.VX)
            assert.are.same({ "VX<EN" }, defeats)
            assert.are.same({ "Martyr's Vexillum" }, husks)
            assert.are.equal(12, State.units.RG.health)
        end)

        it("the ACTIVE bearer absorbs lethally: defeated and its activation is torn down", function()
            vex_board(2)
            State.active_player = "player1"
            State.initiative = "player1"
            State.activation_order.last_player = "player2"
            local res = Actions.begin_activation("VX")
            assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
            assert.are.equal("VX", State.current_activation and State.current_activation.unit_id)
            local defeats = defeat_spy()
            assert.are.equal(1, hit_rogarth(5))
            assert.is_nil(State.units.VX)
            assert.are.same({ "VX<EN" }, defeats)
            assert.is_nil(State.current_activation, "the s45 fence ended the dead unit's activation")
            assert.are.equal(13, State.units.RG.health)
        end)

        it("survivable: an 8 hp bearer absorbs 5 and stays at 3", function()
            vex_board(8)
            local defeats = defeat_spy()
            hit_rogarth(5)
            assert.are.equal(3, State.units.VX.health)
            assert.are.same({}, defeats)
            assert.are.equal(16, State.units.RG.health)
        end)
    end)
end)

-- Play-test console artefact: "a granted attack prints the die roll but no
-- result line". The basic attack (actions.lua), the retaliation and the skill
-- attack print a "d20=... -> result, damage=" line; the two granted-attack
-- doors (the free-attack core and the granted-AP attack arm) printed none.
describe("S110 a granted attack prints its result line", function()
    local function prints()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        return lines
    end
    local function count(lines, needle)
        local n = 0
        for _, l in ipairs(lines) do
            if string.find(l, needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end
    local function duel()
        card_unit("A", "player2", "Knight of Astaris", { 0, 1, 0 })
        card_unit("D", "player1", "Rogarth, the Breaker", { 1.1, 1, 0 })
        assert.is_true(Combat.validate_melee_attack("A", "D").valid, "PRECONDITION: the swing is legal")
    end

    it("the free-attack core (granted attack, Cleave, Arcane Mirroring)", function()
        duel()
        local lines = prints()
        local result
        Actions._resolve_free_attack("A", "D", "melee", nil, function(r)
            result = r
        end)
        assert.is_table(result)
        assert.are.equal(1, count(lines, "d20="), "saw: " .. table.concat(lines, " | "))
        assert.are.equal(1, count(lines, "Knight of Astaris vs Rogarth, the Breaker"))
    end)

    it("the granted-AP attack (Adrenaline Rush / Unstoppable Rush / Last Wail)", function()
        duel()
        card_unit("X", "player2", "Truestone Exemplar", { 10, 1, 10 })
        local res = Actions.begin_activation("X")
        assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
        table.insert(State.current_activation.granted_actions, { unit_id = "A", action = "ap_action", ap_budget = 1 })
        local lines = prints()
        local result
        Actions.execute_granted_ap_action("A", "attack", { target_id = "D", attack_type = "melee" }, function(r)
            result = r
        end)
        assert.is_table(result)
        assert.is_true(result.valid, tostring(result.reason))
        assert.are.equal(1, count(lines, "d20="), "saw: " .. table.concat(lines, " | "))
    end)
end)
