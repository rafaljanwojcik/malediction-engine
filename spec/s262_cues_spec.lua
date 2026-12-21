-- S262: table cues (lua/cues.lua). Short visual signals for what just happened:
-- a glow round a standee, a rising number or word, the HUD's Echo / Mastery
-- figures counting to their new value. Purely cosmetic: no State write, no
-- decision, no throw into the engine; silent in a lesson, in the in-TTS test
-- runner, with the engine off, switched off, and with no TTS world at all.
--
-- The damage, heal, defeat, item and relic rows are driven through the REAL
-- engine (Actions.perform_attack with a forced die, Combat.recover_health,
-- Spells.play_spell's Healing Light, EffectRegistry.equip_attachment,
-- Endgame.claim_relic), so the payloads are the fire sites' own. The swift and
-- the no-unit channel rows fire on_spell_played with the field set of the
-- swift doors (effects/spells_swift.lua, the proactive and the reactive door).
--
-- busted's mock is "no TTS world" for Cues (Cues.headless); these specs set
-- Cues._live_in_mock to draw into fake objects, and drive the clock (Time.time)
-- and the loop's tick (Cues._tick) by hand.

require("config")
require("cards")
require("state")
require("events")
require("game_log")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("endgame")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("terrain")
require("bridge")
require("phases")
require("ui")
require("cues")
require("pointer")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 1e-6)
end

describe("S262 table cues", function()
    local world, texts_spawned, ui_writes

    ---A fake TTS object on top of the mock's, with what Cues touches.
    local function fake(guid, x, y, z, opts)
        opts = opts or {}
        local o = _tts_mock.make_object({ guid = guid })
        o.pos = { x = x or 0, y = y or 1, z = z or 0 }
        o.lines = opts.lines or {}
        o.set_lines = 0
        o.dead = false
        o.notes = ""
        o.text = nil
        o.size = nil
        o.locked = false
        o.getPosition = function()
            if o.dead then
                error("CLR NullReferenceException")
            end
            return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
        end
        o.setPosition = function(p)
            o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.setRotation = function(r)
            o.rot = r
        end
        o.getScale = function()
            return { x = 1.2, y = 0.75, z = 1.2 }
        end
        o.getBoundsNormalized = function()
            return { size = { x = 1.5, y = 3, z = 1.5 }, center = o.pos, offset = { x = 0, y = 0, z = 0 } }
        end
        o.getVectorLines = function()
            return o.lines
        end
        o.setVectorLines = function(l)
            if o.dead then
                error("CLR NullReferenceException")
            end
            o.lines = l
            o.set_lines = o.set_lines + 1
        end
        o.isDestroyed = function()
            return o.dead
        end
        o.destruct = function()
            o.dead = true
            world[guid] = nil
        end
        o.setGMNotes = function(n)
            o.notes = n
        end
        o.getGMNotes = function()
            return o.notes
        end
        o.setLock = function(v)
            o.locked = v
        end
        o.invisible_to = nil
        o.setInvisibleTo = function(list)
            o.invisible_to = list
        end
        o.TextTool = {
            setValue = function(s)
                o.text = s
            end,
            setFontSize = function(n)
                o.size = n
            end,
            setFontColor = function() end,
        }
        world[guid] = o
        return o
    end

    local function tick_at(t)
        _G.Time.time = t
        Cues._tick()
    end

    local function texts()
        return Cues._state().texts
    end

    local function glows_on(guid)
        local out = {}
        for _, g in ipairs(Cues._state().glows) do
            if g.guid == guid then
                out[#out + 1] = g
            end
        end
        return out
    end

    local function text_values()
        local out = {}
        for _, tx in ipairs(texts()) do
            out[#out + 1] = tx.value
        end
        return out
    end

    ---A deep copy of State's data (functions dropped), for the no-write checks.
    local function copy(v, seen)
        seen = seen or {}
        if type(v) ~= "table" then
            return v
        end
        if seen[v] then
            return seen[v]
        end
        local out = {}
        seen[v] = out
        for k, x in pairs(v) do
            if type(x) ~= "function" then
                out[k] = copy(x, seen)
            end
        end
        return out
    end
    local function state_copy()
        local out = {}
        for k, v in pairs(State) do
            if type(v) ~= "function" then
                out[k] = copy(v)
            end
        end
        return out
    end

    local saved_globals
    local saved_die

    before_each(function()
        _tts_mock.snapshot()
        -- the silence switches are globals the mock does not isolate
        saved_globals = {
            Lesson = rawget(_G, "Lesson"),
            Tutorial = rawget(_G, "Tutorial"),
            TestRunner = rawget(_G, "TestRunner"),
            EngineMode = rawget(_G, "EngineMode"),
        }
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        if Legacies.reset then
            Legacies.reset()
        end
        State._decision_auto_resolver = nil
        GameLog.register()
        Cues.register()
        Cues._reset()
        Cues._live_in_mock = true
        -- S264 added the d20 cue: an attack's forced die (Combat._die_override)
        -- raises its value from the seat's die too. It is spec'd in
        -- s264_cues_more_spec.lua; held off here so these rows (and their pool
        -- counts) keep judging the unit's own cues.
        saved_die = { Cues.die_value, Cues.die_read }
        Cues.die_value = function() end
        Cues.die_read = function() end
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        _G.printToAll = function() end
        world = {}
        texts_spawned = {}
        ui_writes = {}
        _G.Time.time = 0
        _G.getObjectFromGUID = function(g)
            return world[g]
        end
        _G.getAllObjects = function()
            local out = {}
            for _, o in pairs(world) do
                out[#out + 1] = o
            end
            return out
        end
        local n = 0
        _G.spawnObject = function(params)
            n = n + 1
            local p = params.position or { 0, 0, 0 }
            local o = fake("spawn" .. n, p[1] or p.x, p[2] or p.y, p[3] or p.z)
            o.params = params
            if params.type == "3DText" then
                texts_spawned[#texts_spawned + 1] = o
            end
            if params.callback_function then
                params.callback_function(o)
            end
            return o
        end
        _G.UI.setAttribute = function(id, attr, value)
            ui_writes[#ui_writes + 1] = { id = id, attr = attr, value = value }
        end
    end)

    after_each(function()
        for k, v in pairs(saved_globals) do
            rawset(_G, k, v)
        end
        for _, k in ipairs({ "Lesson", "Tutorial", "TestRunner", "EngineMode" }) do
            if saved_globals[k] == nil then
                rawset(_G, k, nil)
            end
        end
        Cues._live_in_mock = false
        Cues.die_value, Cues.die_read = saved_die[1], saved_die[2]
        Cues._reset()
        Combat._die_override = nil
        Combat._die_override_persist = nil
        State._decision_auto_resolver = nil
        _tts_mock.restore()
    end)

    -- two units in melee, each with a standee
    local function duel(def_health)
        fake("std_atk", 5, 1.1, 5)
        fake("std_def", 5.5, 1.1, 5)
        State.add_test_unit({
            unit_id = "atk",
            guid = "std_atk",
            owner = "player1",
            position = { 5, 1, 5 },
            stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
        })
        State.add_test_unit({
            unit_id = "def",
            guid = "std_def",
            owner = "player2",
            position = { 5.5, 1, 5 },
            health = def_health or 10,
            max_health = 10,
            card_name = "Abyssal Hybrid",
            stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
        })
        State.initiative = "player1"
        Actions.begin_activation("atk")
    end

    local function attack(die)
        Combat._die_override = die
        local res = nil
        Actions.perform_attack("atk", "def", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "PRECONDITION: the attack resolved")
        return res
    end

    -- =================================================================
    describe("plans (the cue table, row by row)", function()
        it("a critical hit: red glow, then CRIT, then the number 0.45 s later", function()
            duel()
            local res = attack(20)
            assert.are.equal("crit_hit", res.result_type)
            assert.are.equal(3, State.units.def.health, "the engine: 10 - 7")
            assert.are.same({ "CRIT", "-7" }, text_values())
            local word, num = texts()[1], texts()[2]
            assert.are.equal("ffc94a", word.hex)
            assert.are.equal(36, word.size)
            assert.is_nil(word.edge)
            assert.are.equal("ff1a1a", num.hex)
            assert.are.equal("3a0000", num.edge)
            assert.are.equal(37, num.size)
            assert.is_true(near(word.start, 0))
            assert.is_true(near(num.start, 0.45), "the prototype's 3.2 -> 3.65")
            local g = glows_on("std_def")
            assert.are.equal(1, #g)
            assert.are.same(Cues.RED, g[1].col)
            assert.are.equal(0.5, g[1].alpha)
            assert.are.equal(0, #glows_on("std_atk"), "nothing on the attacker")
        end)

        it("a critical graze: CRIT GRAZE, then the number", function()
            duel()
            local res = attack(1)
            assert.are.equal("crit_graze", res.result_type)
            assert.are.same({ "CRIT GRAZE", "-" .. tostring(res.damage) }, text_values())
        end)

        it("a plain hit: the number alone, no word", function()
            duel()
            local res = attack(15)
            assert.are.equal("hit", res.result_type)
            assert.are.same({ "-5" }, text_values())
            assert.are.equal(1, #glows_on("std_def"))
        end)

        it("nothing lost, nothing shown (a miss, a blow prevented to 0)", function()
            duel()
            assert.are.same({}, Cues.plan("health_lost", { unit_id = "def", amount = 0, context = {} }))
            assert.are.same({}, Cues.plan("health_lost", { unit_id = "nobody", amount = 3 }))
            Cues.health_lost("def", 0, { source = "attack", source_context = { attack_result = "crit_hit" } })
            assert.are.equal(0, #texts())
            assert.are.equal(0, #Cues._state().glows)
        end)

        it("an absorbed share takes no CRIT word (the absorber was not the target)", function()
            duel()
            local plan = Cues.plan("health_lost", {
                unit_id = "def",
                amount = 4,
                context = { source = "attack", source_context = { attack_result = "crit_hit", absorbed = true } },
            })
            assert.are.equal(2, #plan)
            assert.are.equal("-4", plan[2].text)
        end)

        it("a heal: green glow and +N (Combat.recover_health)", function()
            duel(4)
            Combat.recover_health("def", 3, { source = "skill", skill_name = "Regeneration" })
            assert.are.equal(7, State.units.def.health)
            assert.are.same({ "+3" }, text_values())
            assert.are.equal("3fe060", texts()[1].hex)
            assert.are.equal("0b3d16", texts()[1].edge)
            local g = glows_on("std_def")
            assert.are.same(Cues.GREEN, g[1].col)
            assert.are.equal(0.5, g[1].alpha)
        end)

        it("a channel on a unit: light blue at full opacity on the target (a real Healing Light)", function()
            fake("std_ally", 0, 1.1, 0)
            State.add_test_unit({
                unit_id = "ally1",
                guid = "std_ally",
                owner = "player1",
                card_name = "Sigrith Andravos",
                max_health = 18,
            })
            State.units.ally1.health = 10
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("ally1")
            State.players.player1.echo = 10
            table.insert(State.players.player1.hand, "Healing Light")
            Spells.play_spell("player1", "Healing Light", { "ally1" }, function() end)
            assert.are.equal(15, State.units.ally1.health, "PRECONDITION: the heal resolved")
            local g = glows_on("std_ally")
            assert.are.equal(2, #g, "the channel's blue and the heal's green, drawn together")
            assert.are.same(Cues.BLUE, g[1].col)
            assert.are.equal(1, g[1].alpha)
            assert.are.same(Cues.GREEN, g[2].col)
            assert.are.same({ "+5" }, text_values())
        end)

        it("a channel with no unit target: nothing", function()
            duel()
            Events.fire("on_spell_played", {
                player_key = "player1",
                card_name = "Mind Harvest",
                card_type = "channel",
                targets = { "Some Card", { x = 1, y = 1, z = 1 } },
            })
            assert.are.equal(0, #Cues._state().glows)
        end)

        it("S276: a held cast's targets declared after its payment glow as its cast would", function()
            duel()
            Events.fire("on_spell_targets_declared", {
                player_key = "player1",
                card_name = "Dilemma of Fate",
                card_type = "channel",
                targets = { "heal", "def" },
            })
            local g = glows_on("std_def")
            assert.are.equal(1, #g, "the cues subscribe to the event")
            assert.are.same(Cues.BLUE, g[1].col)
        end)

        it("a swift: orange at full opacity on the unit it affects; none on no unit", function()
            duel()
            Events.fire("on_spell_played", {
                player_key = "player2",
                card_name = "Retribution",
                card_type = "swift",
                targets = { "def" },
                reactive = true,
            })
            local g = glows_on("std_def")
            assert.are.equal(1, #g)
            assert.are.same({ 1, 0.55, 0.1 }, Cues.ORANGE)
            assert.are.same(Cues.ORANGE, g[1].col)
            assert.are.equal(1, g[1].alpha)
            Events.fire(
                "on_spell_played",
                { player_key = "player1", card_name = "X", card_type = "swift", targets = {} }
            )
            assert.are.equal(1, #Cues._state().glows)
        end)

        it(
            "a defeat: the number, DEFEATED, +cost MASTERY, -10 MASTERY for a relic, 0.9 s apart, where it stood",
            function()
                CARD_DB["Cues Test Relic"] = { card_type = "relic", name = "Cues Test Relic", skills = {} }
                duel(3)
                table.insert(State.units.def.attachments, "Cues Test Relic")
                State.players.player2.mastery = 15
                local m_before = State.players.player1.mastery
                attack(15)
                CARD_DB["Cues Test Relic"] = nil
                assert.is_nil(State.units.def, "PRECONDITION: defeated")
                assert.are.equal(5, State.players.player2.mastery, "the engine charged the carrier's owner 10")
                local gain = Combat.defeat_mastery("Abyssal Hybrid")
                assert.are.equal(4, gain)
                assert.are.equal(m_before + gain, State.players.player1.mastery, "the engine paid the opponent")
                assert.are.same({ "-5", "DEFEATED", "+4 MASTERY", "-10 MASTERY" }, text_values())
                for i, tx in ipairs(texts()) do
                    assert.is_true(near(tx.start, (i - 1) * Cues.STAGGER), "start of " .. tx.value)
                    assert.is_true(near(tx.pos.x, 5.5) and near(tx.pos.z, 5), "rises where the unit stood")
                end
                assert.are.equal("b8b8b8", texts()[2].hex)
                assert.are.equal(34, texts()[2].size)
                assert.is_nil(texts()[2].edge)
                assert.are.equal("ffd24a", texts()[3].hex)
                assert.are.equal("4a3200", texts()[3].edge)
                assert.are.equal(21, texts()[3].size)
            end
        )

        it("an item equipped: a white glow at half opacity; a rollback shows nothing", function()
            duel()
            EffectRegistry.equip_attachment("atk", "Horned Helmet", nil, { reason = "play" })
            local g = glows_on("std_atk")
            assert.are.equal(1, #g)
            assert.are.same(Cues.WHITE, g[1].col)
            assert.are.equal(0.5, g[1].alpha)
            assert.are.same(
                {},
                Cues.plan(
                    "on_item_equipped",
                    { unit_id = "atk", item_name = "X", owner = "player1", reason = "rollback" }
                )
            )
        end)

        it("a relic claimed: gold glow on the claimer and +10 MASTERY from it; nothing on the husk", function()
            fake("std_u1", 0, 1.1, 0)
            local husk = fake("std_husk", 0.5, 1.1, 0)
            State.add_test_unit({ unit_id = "u1", guid = "std_u1", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "h1", guid = "std_husk", position = { 0.5, 1, 0 } })
            State.relic_deck = { "Boots of Celerity" }
            local ok = Endgame.claim_relic("u1", "h1", { type = "deck" })
            assert.is_true(ok, "PRECONDITION: claimed")
            local g = glows_on("std_u1")
            assert.are.equal(1, #g)
            assert.are.same(Cues.GOLD, g[1].col)
            assert.are.equal(1, g[1].alpha)
            assert.are.equal(0, #glows_on("std_husk"))
            assert.are.same({ "+10 MASTERY" }, text_values())
            assert.are.equal("u1", texts()[1].key)
            assert.is_true(near(texts()[1].pos.x, 0), "from the unit, not the husk at 0.5")
            assert.is_nil(husk.text)
        end)

        it("moves, activations and unknown events plan nothing", function()
            duel()
            assert.are.same({}, Cues.plan("on_move_resolved", { unit_id = "atk" }))
            assert.are.same({}, Cues.plan("on_activation_start", { unit_id = "atk" }))
            assert.are.same({}, Cues.plan("on_health_recovered", nil))
        end)
    end)

    -- =================================================================
    describe("drawing", function()
        it("draws 3 outlines + 2 rings over the standee's own lines, then gives them back", function()
            duel()
            local std = world.std_def
            local own = { { points = { { 0, 0, 0 }, { 1, 0, 0 } }, color = { 1, 1, 1 }, thickness = 0.1 } }
            std.lines = own
            attack(15)
            tick_at(0.2)
            assert.are.equal(6, #std.lines, "its own line + 5")
            assert.are.equal(own[1], std.lines[1])
            assert.are.same({ 90, 0, 0 }, std.lines[2].rotation, "the outline stands upright")
            assert.is_nil(std.lines[5].rotation, "the rings lie on the ground")
            -- the prototype's numbers at q = 0.25, layer 0
            local q = 0.25
            assert.is_true(near(std.lines[2].thickness, 0.13 - 0.06 * q))
            assert.is_true(near(std.lines[2].color[4], 0.5 * (1 - q * q)))
            local grow = 0.04 + 0.55 * q
            assert.is_true(near(std.lines[2].points[1][1], -(1.5 * 0.74 / 2 + grow) / 1.2))
            tick_at(0.85)
            assert.are.equal(own, std.lines, "the old lines back, the same table")
        end)

        it("a glow ends early when its standee moves (a defeated model going home)", function()
            duel()
            attack(15)
            tick_at(0.1)
            world.std_def.pos = { x = 40, y = 1, z = 40 }
            tick_at(0.2)
            assert.are.same({}, world.std_def.lines)
            assert.are.equal(0, #Cues._state().glows)
        end)

        it("a standee destroyed mid-glow costs nothing", function()
            duel()
            attack(15)
            tick_at(0.1)
            world.std_def.destruct()
            assert.has_no.errors(function()
                tick_at(0.3)
            end)
            assert.are.equal(0, #Cues._state().glows)
        end)

        it("the number rises from 1.0 above the unit in 5 pieces (4 dark edges behind), coloured by BBCode", function()
            duel()
            attack(15)
            tick_at(0.6)
            assert.are.equal(5, #texts_spawned)
            local main = texts_spawned[5]
            assert.are.equal("[ff1a1a]-5[-]", main.text)
            assert.are.equal(37, main.size)
            local rise = 2.6 * (1 - (1 - 0.5) ^ 2)
            assert.is_true(near(main.pos.y, 1.1 + 1.0 + rise))
            assert.is_true(near(main.pos.z, 5 - 0.35))
            for i = 1, 4 do
                assert.are.equal("[3a0000]-5[-]", texts_spawned[i].text)
                assert.is_true(near(texts_spawned[i].pos.z, 5 - 0.35 + 0.1), "behind the text")
            end
            for _, o in ipairs(texts_spawned) do
                assert.are.equal(Cues.MARK, o.notes)
                assert.is_false(o.interactable)
                assert.is_true(o.locked)
            end
        end)

        it("a text is parked empty at the end of its life, the pool reused, then destroyed when idle", function()
            duel()
            attack(15)
            tick_at(0.1)
            tick_at(1.5)
            assert.are.equal(0, #texts())
            for _, o in ipairs(texts_spawned) do
                assert.are.equal(" ", o.text)
                assert.is_true(o.pos.y < 0, "parked under the table")
            end
            -- a second cue reuses the pool
            Cues.health_lost("def", 1, {})
            tick_at(1.6)
            assert.are.equal(5, #texts_spawned, "no new object")
            tick_at(3.1)
            tick_at(3.2)
            tick_at(3.2 + Cues.POOL_IDLE + 0.01)
            assert.are.equal(0, #Cues._state().pool)
            for _, o in ipairs(texts_spawned) do
                assert.is_true(o.dead, "destroyed when idle: a save holds none")
            end
        end)

        it("faces a Blue viewer: yaw 180, offsets mirrored", function()
            duel()
            local saved = Bridge.viewer_seat
            Bridge.viewer_seat = function()
                return "player2"
            end
            attack(15)
            Bridge.viewer_seat = saved
            tick_at(0.6)
            local main = texts_spawned[5]
            assert.are.same({ Cues.TEXT_TILT, 180, 0 }, main.rot)
            assert.is_true(near(main.pos.z, 5 + 0.35))
            assert.is_true(near(texts_spawned[1].pos.z, 5 + 0.35 - 0.1))
        end)
    end)

    -- =================================================================
    describe("on / off and silence", function()
        it("switched off: nothing planned plays; switching off mid-cue ends it and gives the lines back", function()
            duel()
            attack(15)
            tick_at(0.2)
            assert.are.equal(5, #world.std_def.lines)
            Cues.set_enabled(false)
            assert.are.same({}, world.std_def.lines)
            assert.are.equal(0, #texts())
            assert.are.equal("Cues: OFF", Cues.toggle_label())
            Cues.health_lost("def", 2, {})
            assert.are.equal(0, #texts())
        end)

        it("the HUD button flips the switch and repaints its own label", function()
            onCuesToggle({ color = "Red" })
            assert.is_false(Cues.enabled())
            assert.are.equal("Cues: OFF", ui_writes[#ui_writes].value)
            assert.are.equal("engineCuesToggleBtn", ui_writes[#ui_writes].id)
            onCuesToggle({ color = "Blue" })
            assert.is_true(Cues.enabled())
            UI_Engine.update()
            local found = false
            for _, w in ipairs(ui_writes) do
                if w.id == "engineCuesToggleBtn" and w.value == "Cues: ON" then
                    found = true
                end
            end
            assert.is_true(found, "UI_Engine.update paints the label")
        end)

        for _, case in ipairs({
            {
                "a Lesson runs",
                function()
                    _G.Lesson = { on = true }
                end,
            },
            {
                "the old Tutorial runs",
                function()
                    _G.Tutorial = { on = true }
                end,
            },
            {
                "the in-TTS test runner runs",
                function()
                    _G.TestRunner = { _running = true }
                end,
            },
            {
                "the rules engine is off",
                function()
                    _G.EngineMode = { enabled = false }
                end,
            },
            {
                "there is no TTS world (busted's mock, the agent mirror)",
                function()
                    Cues._live_in_mock = false
                end,
            },
        }) do
            it("silent while " .. case[1], function()
                duel()
                case[2]()
                attack(20)
                Combat.recover_health("def", 1, {})
                local w_before = #ui_writes
                assert.are.equal(0, #texts())
                assert.are.equal(0, #Cues._state().glows)
                assert.are.equal(0, #texts_spawned)
                assert.is_false(Cues.hud_paint("player1", "P1", 1, 99, ""))
                assert.is_false(Cues.hud_paint("player1", "P1", 1, 98, ""))
                assert.are.equal(w_before, #ui_writes, "hud_paint painted nothing itself")
            end)
        end
    end)

    -- =================================================================
    describe("faults and state", function()
        it("a throwing standee costs the engine nothing", function()
            duel()
            local std = world.std_def
            local function boom()
                error("CLR NullReferenceException")
            end
            std.getPosition, std.getVectorLines, std.setVectorLines = boom, boom, boom
            std.getBoundsNormalized, std.getScale = boom, boom
            local res = nil
            assert.has_no.errors(function()
                res = attack(15)
            end)
            assert.are.equal(5, State.units.def.health, "the damage landed")
            assert.has_no.errors(function()
                tick_at(0.5)
            end)
            assert.is_not_nil(res)
        end)

        it("a bad payload or a planner fault is swallowed", function()
            local saved = Cues._planners.on_unit_defeated
            Cues._planners.on_unit_defeated = function()
                error("boom")
            end
            assert.has_no.errors(function()
                Events.fire("on_unit_defeated", { unit_id = 7 })
                Events.fire("on_relic_claimed", "nonsense")
                Events.fire("on_spell_played", nil)
            end)
            assert.are.same({}, Cues.plan("on_unit_defeated", { unit_id = "x" }))
            Cues._planners.on_unit_defeated = saved
        end)

        it("cues never write State: a crit, a heal, the ticks and the HUD count leave it as it was", function()
            duel()
            attack(20)
            Events.off(GameLog.SOURCE) -- the game log writes State.game_log; this is about Cues
            local before = state_copy()
            Cues.health_lost("def", 2, { source = "attack", source_context = { attack_result = "crit_hit" } })
            Events.fire("on_health_recovered", { unit_id = "def", amount = 1, health = 4 })
            Events.fire("on_spell_played", { player_key = "player1", card_type = "channel", targets = { "def" } })
            Cues.hud_paint("player1", "P1", 1, 1, "")
            Cues.hud_paint("player1", "P1", 2, 5, "")
            for t = 0.1, 4, 0.1 do
                tick_at(t)
            end
            assert.are.same(before, state_copy())
        end)
    end)

    -- =================================================================
    describe("the HUD count", function()
        ---The base cell as the count draws it. While a figure pops the base hides
        ---it (alpha 00, same markup; "the HUD figure pulse" pins that); this
        ---block is about the count, so it reads the figure with the pop's hiding
        ---taken off.
        local function cell(pk)
            local id = pk == "player2" and "engineP2Info" or "engineP1Info"
            for i = #ui_writes, 1, -1 do
                if ui_writes[i].id == id then
                    return (ui_writes[i].value:gsub("(<color=#%x%x%x%x%x%x)00>", "%1>"))
                end
            end
            return nil
        end

        it(
            "the first paint is plain; a real change counts in gold, 0.2 s steps, fades from 1.6 s, plain at 2.0 s",
            function()
                State.players.player1.echo, State.players.player1.mastery = 7, 0
                UI_Engine.update()
                assert.are.equal("P1  Echo: 7  Mastery: 0", cell("player1"))
                State.players.player1.mastery = 3
                UI_Engine.update()
                assert.are.equal("P1  Echo: 7  Mastery: <color=#FFD24A><b>1</b></color>", cell("player1"))
                tick_at(0.2)
                assert.are.equal("P1  Echo: 7  Mastery: <color=#FFD24A><b>2</b></color>", cell("player1"))
                tick_at(0.4)
                assert.are.equal("P1  Echo: 7  Mastery: <color=#FFD24A><b>3</b></color>", cell("player1"))
                tick_at(1.5)
                assert.are.equal("P1  Echo: 7  Mastery: <color=#FFD24A><b>3</b></color>", cell("player1"))
                tick_at(1.6)
                assert.are.equal("P1  Echo: 7  Mastery: <color=#FFBD51><b>3</b></color>", cell("player1"), "the fade")
                tick_at(2.0)
                assert.are.equal("P1  Echo: 7  Mastery: 3", cell("player1"))
            end
        )

        it("Echo counts in light blue; a big change takes at most six steps", function()
            State.players.player2.echo = 25
            UI_Engine.update()
            State.players.player2.echo = 1
            UI_Engine.update()
            assert.are.equal("P2  Echo: <color=#00E5FF><b>21</b></color>  Mastery: 0", cell("player2"))
            for i = 1, 6 do
                tick_at(0.2 * i)
            end
            assert.are.equal("P2  Echo: <color=#00E5FF><b>1</b></color>  Mastery: 0", cell("player2"))
        end)

        it("owns the figure while counting: another update mid-count does not flash the final value", function()
            State.players.player1.mastery = 0
            UI_Engine.update()
            State.players.player1.mastery = 4
            UI_Engine.update()
            tick_at(0.2)
            UI_Engine.update()
            assert.are.equal("P1  Echo: 0  Mastery: <color=#FFD24A><b>2</b></color>", cell("player1"))
        end)

        it("a newer change retargets the count, and the end shows the true final value", function()
            State.players.player1.mastery = 0
            UI_Engine.update()
            State.players.player1.mastery = 10
            UI_Engine.update()
            tick_at(0.2)
            State.players.player1.mastery = 3
            _G.Time.time = 0.3
            UI_Engine.update()
            for t = 0.4, 1.25, 0.1 do
                tick_at(t)
            end
            assert.are.equal(
                "P1  Echo: 0  Mastery: <color=#FFD24A><b>3</b></color>",
                cell("player1"),
                "counted back down to the new target, still highlighted"
            )
            for t = 1.3, 3, 0.1 do
                tick_at(t)
            end
            assert.are.equal("P1  Echo: 0  Mastery: 3", cell("player1"))
        end)

        it("switching off mid-count shows the final value at once", function()
            State.players.player1.mastery = 0
            UI_Engine.update()
            State.players.player1.mastery = 6
            UI_Engine.update()
            Cues.set_enabled(false)
            assert.are.equal("P1  Echo: 0  Mastery: 6", cell("player1"))
        end)

        it("keeps the [INIT] marker", function()
            State.initiative_assigned = true
            State.initiative = "player1"
            UI_Engine.update()
            State.players.player1.mastery = 2
            UI_Engine.update()
            assert.are.equal("P1  Echo: 0  Mastery: <color=#FFD24A><b>1</b></color>  [INIT]", cell("player1"))
        end)

        for _, case in ipairs({
            {
                "in the setup phase",
                function()
                    State.current_phase = "setup"
                end,
            },
            {
                "after an Undo (State restored, then on_undo)",
                function()
                    State.players.player1.mastery = 9
                    Events.fire("on_undo", {})
                end,
            },
            {
                "after a load",
                function()
                    Cues.after_load(nil)
                end,
            },
            {
                "in a new game",
                function()
                    local echo = State.players.player1.echo
                    State.init()
                    State.current_phase = "action"
                    State.players.player1.echo = echo
                end,
            },
        }) do
            it("does not count " .. case[1], function()
                State.players.player1.mastery = 0
                UI_Engine.update()
                case[2]()
                State.players.player1.mastery = 9
                UI_Engine.update()
                assert.are.equal("P1  Echo: 0  Mastery: 9", cell("player1"))
            end)
        end
    end)

    -- =================================================================
    describe("save, load and the loop", function()
        it("the save keeps nothing by default, the switch when off, a standee's lines mid-glow", function()
            assert.is_nil(Cues.save_fields())
            duel()
            local own = { { points = { { 0, 0, 0 }, { 1, 0, 0 } }, color = { 1, 1, 1 }, thickness = 0.1 } }
            world.std_def.lines = own
            attack(15)
            tick_at(0.2)
            local rec = Cues.save_fields()
            assert.are.same({ std_def = own }, rec.hosts)
            Cues.set_enabled(false)
            assert.is_false(Cues.save_fields().enabled)
        end)

        it("a load restores the switch, destroys the texts a save kept, and gives a standee its old lines", function()
            duel()
            local left = fake("old_text", 0, 2, 0)
            left.notes = Cues.MARK
            local other = fake("other_text", 0, 2, 0)
            other.notes = "something else"
            world.std_def.lines = { "glow frozen in the save" }
            Cues.after_load({ enabled = false, hosts = { std_def = { "its own line" } } })
            assert.is_false(Cues.enabled())
            assert.is_true(left.dead)
            assert.is_false(other.dead)
            assert.are.same({ "its own line" }, world.std_def.lines)
            Cues.after_load(nil)
            assert.is_true(Cues.enabled(), "no record: ON")
        end)

        it("one timer loop: it runs while anything is alive and stops by itself", function()
            _tts_mock.wait_time_defer(true)
            duel()
            attack(15)
            assert.are.equal(1, _tts_mock.wait_time_pending(), "one tick parked")
            assert.are.equal(Cues.TICK, _tts_mock.wait_time_seconds(1))
            local t = 0
            local guard = 0
            while _tts_mock.wait_time_pending() > 0 and guard < 1000 do
                t = t + Cues.TICK
                _G.Time.time = t
                _tts_mock.wait_time_step()
                guard = guard + 1
            end
            assert.is_true(guard < 1000, "the loop stopped")
            assert.is_false(Cues._state().running)
            assert.are.equal(0, #Cues._state().pool, "the pool went with it")
            assert.are.same({}, world.std_def.lines)
        end)

        it("an inline Wait.time (a headless runner) cannot make the loop recurse", function()
            duel()
            local ticks = 0
            local real_tick = Cues._tick
            Cues._tick = function()
                ticks = ticks + 1
                return real_tick()
            end
            assert.has_no.errors(function()
                attack(15)
                Cues.health_lost("def", 1, {})
            end)
            Cues._tick = real_tick
            assert.are.equal(0, ticks, "the inline callback was refused, not run")
            assert.is_false(Cues._state().running)
        end)

        it("headless: a whole attack schedules nothing and spawns nothing", function()
            Cues._live_in_mock = false
            _tts_mock.wait_time_defer(true)
            duel()
            Combat._die_override = 15
            Actions.perform_attack("atk", "def", "melee", function() end)
            assert.are.equal(0, #texts_spawned)
            assert.are.equal(0, #texts())
            assert.is_false(Cues._state().running)
        end)
    end)

    -- =================================================================
    -- Fix round (review + the session owner's live test)
    -- =================================================================
    describe("fix round", function()
        ---The text entries keyed on `key`, in start order.
        local function texts_on(key)
            local out = {}
            for _, tx in ipairs(texts()) do
                if tx.key == key then
                    out[#out + 1] = tx
                end
            end
            return out
        end

        local function values_on(key)
            local out = {}
            for _, tx in ipairs(texts_on(key)) do
                out[#out + 1] = tx.value
            end
            return out
        end

        -- -------------------------------------------------------------
        -- 1. the HUD button stays clear of the prompt and waiting bars
        -- -------------------------------------------------------------
        describe("1. the Cues button's rectangle", function()
            local HUD_W = 520

            ---The attributes of <Panel id="id" ...> in the engine XML.
            local function panel(xml, id)
                local s = xml:find('<Panel id="' .. id .. '"', 1, true)
                assert.is_number(s, "no panel " .. id)
                local e = xml:find(">", s, true)
                local tag = xml:sub(s, e)
                local function attr(name)
                    return tag:match("%s" .. name .. '="([^"]*)"')
                end
                local ox, oy = (attr("offsetXY") or "0 0"):match("(%-?%d+)%s+(%-?%d+)")
                return {
                    w = tonumber(attr("width")),
                    h = tonumber(attr("height")),
                    align = attr("rectAlignment"),
                    ox = tonumber(ox),
                    oy = tonumber(oy),
                }
            end

            ---The panel's rectangle in the HUD's frame (x right from the HUD's
            ---left edge, y down from its top edge, negative).
            local function rect(p)
                local x0
                if p.align == "UpperLeft" then
                    x0 = p.ox
                elseif p.align == "UpperRight" then
                    x0 = HUD_W + p.ox - p.w
                elseif p.align == "UpperCenter" then
                    x0 = HUD_W / 2 + p.ox - p.w / 2
                end
                assert.is_number(x0, "an anchor this check knows: " .. tostring(p.align))
                return { x0 = x0, x1 = x0 + p.w, y0 = p.oy, y1 = p.oy - p.h }
            end

            local function overlaps(a, b)
                return a.x0 < b.x1 and b.x0 < a.x1 and a.y1 < b.y0 and b.y1 < a.y0
            end

            -- The HUD's left column, top to bottom: Reactions, Bot, Cues, Manual.
            -- The rows that show stack from y 0 with no empty slot: full size
            -- (36 high, 40 apart) for one to three rows, compact (27 high, 30
            -- apart) for four. Reactions and Cues always show (nothing hides
            -- them but the whole HUD); Bot follows UI_Engine.bot_toggle_visible,
            -- Manual UI_Engine.manual_play_available.
            local ROWS = { "engineReactionToggle", "engineBotToggle", "engineCuesToggle", "engineManualToggle" }
            local function row(y, h, pad, font)
                return { y = y, h = h, pad = pad, font = font }
            end
            local function full(y)
                return row(y, 36, 4, 13)
            end
            local function compact(y)
                return row(y, 27, 3, 12)
            end
            -- Every combination that can occur (both predicates are independent):
            local COMBOS = {
                {
                    -- hot seat in setup / game over; any game with a bot seat
                    -- (online too: a bot seat shows the toggle and hides Manual)
                    name = "Bot shown, Manual hidden",
                    bot = true,
                    manual = false,
                    rows = { full(0), full(-40), full(-80), nil },
                },
                {
                    -- hot seat, two humans, past setup; online, two humans,
                    -- past setup, Blue's seat absent (no bot yet)
                    name = "all four shown",
                    bot = true,
                    manual = true,
                    rows = { compact(0), compact(-30), compact(-60), compact(-90) },
                },
                {
                    -- online, two humans seated, past setup
                    name = "Bot hidden, Manual shown",
                    bot = false,
                    manual = true,
                    rows = { full(0), nil, full(-40), full(-80) },
                },
                {
                    -- online, two humans seated, in setup or after the game
                    name = "Bot hidden, Manual hidden",
                    bot = false,
                    manual = false,
                    rows = { full(0), nil, full(-40), nil },
                },
            }
            local OTHER_PANELS = {
                "enginePrompt",
                "engineWaiting",
                "engineSkills",
                "engineActiveRelics",
                "engineLegacies",
                "engineTopBar",
                "engineHint",
                "enginePlayerInfo",
                "engineActivation",
            }
            local LAYOUT_ATTRS = { offsetXY = true, height = true, padding = true, fontSize = true }

            local function row_rect(r)
                return rect({ w = 190, h = r.h, align = "UpperLeft", ox = -198, oy = r.y })
            end

            local function fmt(a)
                return string.format("x[%d..%d] y[%d..%d]", a.x0, a.x1, a.y0, a.y1)
            end

            ---The last value written to `id`.`attr` since write `from`, and its index.
            local function last(id, attr, from)
                local v, at = nil, nil
                for i = (from or 0) + 1, #ui_writes do
                    local w = ui_writes[i]
                    if w.id == id and w.attr == attr then
                        v, at = w.value, i
                    end
                end
                return v, at
            end

            ---Count the layout writes since `from` (to `id` and its button only,
            ---when given), and the first and last index of any.
            local function layout_writes(from, id)
                local n, first, final = 0, nil, nil
                for i = (from or 0) + 1, #ui_writes do
                    local w = ui_writes[i]
                    if LAYOUT_ATTRS[w.attr] and (id == nil or w.id == id or w.id == id .. "Btn") then
                        n = n + 1
                        first = first or i
                        final = i
                    end
                end
                return n, first, final
            end

            ---Assert the writes since `from` laid the column out for `c`: every
            ---shown row exactly, no hidden row touched, Bot / Manual `active`.
            local function assert_painted(c, from)
                for i, id in ipairs(ROWS) do
                    local r = c.rows[i]
                    if r then
                        local tag = c.name .. ": " .. id
                        assert.are.equal("-198 " .. r.y, (last(id, "offsetXY", from)), tag .. " offsetXY")
                        assert.are.equal(tostring(r.h), (last(id, "height", from)), tag .. " height")
                        assert.are.equal(tostring(r.pad), (last(id, "padding", from)), tag .. " padding")
                        assert.are.equal(tostring(r.font), (last(id .. "Btn", "fontSize", from)), tag .. "Btn fontSize")
                    else
                        assert.are.equal(0, (layout_writes(from, id)), c.name .. ": hidden " .. id .. " was laid out")
                    end
                end
                assert.are.equal(tostring(c.bot), (last("engineBotToggle", "active", from)), c.name .. ": Bot active")
                assert.are.equal(
                    tostring(c.manual),
                    (last("engineManualToggle", "active", from)),
                    c.name .. ": Manual active"
                )
            end

            local real_bot_visible
            local function set(c)
                UI_Engine.bot_toggle_visible = function()
                    return c.bot
                end
                _G.EngineMode = {
                    handover_refusal = function()
                        if c.manual then
                            return nil
                        end
                        return "not now"
                    end,
                }
            end

            before_each(function()
                real_bot_visible = UI_Engine.bot_toggle_visible
                UI_Engine.reset_side_rows()
            end)

            after_each(function()
                UI_Engine.bot_toggle_visible = real_bot_visible
                _G.UI.loading = nil
            end)

            it("the XML declares Bot shown, Manual hidden: three full rows, Manual hidden", function()
                local xml = UI_Engine.get_xml()
                local declared = { full(0), full(-40), full(-80), compact(-90) }
                for i, id in ipairs(ROWS) do
                    local r = declared[i]
                    local p = panel(xml, id)
                    assert.are.equal(190, p.w, id)
                    assert.are.equal("UpperLeft", p.align, id)
                    assert.are.equal(-198, p.ox, id)
                    assert.are.equal(r.y, p.oy, id .. " y")
                    assert.are.equal(r.h, p.h, id .. " height")
                    local s = xml:find('<Panel id="' .. id .. '"', 1, true)
                    local block = xml:sub(s, xml:find("</Panel>", s, true))
                    assert.are.equal(r.pad, tonumber(block:match('padding="(%d+)"')), id .. " padding")
                    assert.is_truthy(block:find('<Button id="' .. id .. 'Btn"', 1, true), id .. "Btn")
                    assert.are.equal(r.font, tonumber(block:match('fontSize="(%d+)"')), id .. "Btn fontSize")
                    local head = xml:sub(s, xml:find(">", s, true))
                    assert.are.equal(i == 4, head:find('active="false"', 1, true) ~= nil, id .. " declared active")
                end
            end)

            for _, c in ipairs(COMBOS) do
                it(c.name .. ": paints exactly its layout", function()
                    set(c)
                    UI_Engine.paint_side_column()
                    assert_painted(c, 0)
                end)

                it(c.name .. ": no row overlaps another or any other HUD panel; labels fit", function()
                    local xml = UI_Engine.get_xml()
                    assert.are.equal(HUD_W, panel(xml, "engineHud").w)
                    for i = 1, 4 do
                        local r = c.rows[i]
                        if r then
                            assert.is_true(r.font + 4 <= r.h - 2 * r.pad, ROWS[i] .. " font " .. r.font)
                            local a = row_rect(r)
                            for j = i + 1, 4 do
                                if c.rows[j] then
                                    local b = row_rect(c.rows[j])
                                    assert.is_false(
                                        overlaps(a, b),
                                        ROWS[i] .. " " .. fmt(a) .. " overlaps " .. ROWS[j] .. " " .. fmt(b)
                                    )
                                end
                            end
                            for _, id in ipairs(OTHER_PANELS) do
                                local other = rect(panel(xml, id))
                                assert.is_false(
                                    overlaps(a, other),
                                    ROWS[i] .. " " .. fmt(a) .. " overlaps " .. id .. " " .. fmt(other)
                                )
                            end
                        end
                    end
                end)

                it(c.name .. ": writes no layout while the set is unchanged (active is still painted)", function()
                    set(c)
                    UI_Engine.paint_side_column()
                    local n = #ui_writes
                    UI_Engine.paint_side_column()
                    UI_Engine.paint_bot_toggle()
                    UI_Engine.paint_manual_toggle()
                    assert.are.equal(0, (layout_writes(n)))
                    assert.are.equal(tostring(c.bot), (last("engineBotToggle", "active", n)))
                    assert.are.equal(tostring(c.manual), (last("engineManualToggle", "active", n)))
                end)
            end

            -- every transition between two combinations, in both directions
            for _, a in ipairs(COMBOS) do
                for _, b in ipairs(COMBOS) do
                    if a ~= b then
                        it("from " .. a.name .. " to " .. b.name .. ": hide, then move, then show", function()
                            set(a)
                            UI_Engine.paint_side_column()
                            local n = #ui_writes
                            set(b)
                            UI_Engine.paint_side_column()
                            assert_painted(b, n)
                            local _, first, final = layout_writes(n)
                            assert.is_number(first, "the layout was rewritten")
                            for i, which in pairs({ [2] = "bot", [4] = "manual" }) do
                                local _, at = last(ROWS[i], "active", n)
                                if b[which] and not a[which] then
                                    assert.is_true(at > final, ROWS[i] .. " shown before the rows moved")
                                elseif a[which] and not b[which] then
                                    assert.is_true(at < first, ROWS[i] .. " hidden after the rows moved")
                                end
                            end
                        end)
                    end
                end
            end

            -- every caller that can change a row's visibility repaints the layout
            for _, caller in ipairs({
                {
                    "UI_Engine.update",
                    function()
                        UI_Engine.update()
                    end,
                },
                {
                    "UI_Engine.paint_bot_toggle",
                    function()
                        UI_Engine.paint_bot_toggle()
                    end,
                },
                {
                    "UI_Engine.paint_manual_toggle",
                    function()
                        UI_Engine.paint_manual_toggle()
                    end,
                },
                {
                    "onPlayerDisconnect",
                    function()
                        onPlayerDisconnect(nil)
                    end,
                },
                {
                    "onPlayerConnect",
                    function()
                        onPlayerConnect(nil)
                    end,
                },
                {
                    "onPlayerChangeColor",
                    function()
                        onPlayerChangeColor("Blue")
                    end,
                },
            }) do
                it(caller[1] .. " lays the column out again when a row shows or hides", function()
                    local refresh = Bridge.refresh_hot_seat
                    Bridge.refresh_hot_seat = function() end
                    local ok, err = pcall(function()
                        set(COMBOS[1])
                        UI_Engine.paint_side_column()
                        for _, c in ipairs({ COMBOS[3], COMBOS[2], COMBOS[4], COMBOS[1] }) do
                            local n = #ui_writes
                            set(c)
                            caller[2]()
                            assert_painted(c, n)
                        end
                    end)
                    Bridge.refresh_hot_seat = refresh
                    assert(ok, err)
                end)
            end

            for _, reset in ipairs({
                {
                    "building the document (UI_Engine.get_xml)",
                    function()
                        UI_Engine.get_xml()
                    end,
                },
                {
                    "installing it (UI_Engine.init)",
                    function()
                        UI_Engine.init()
                    end,
                },
                { "UI_Engine.reset_side_rows", UI_Engine.reset_side_rows },
            }) do
                it("repaints the layout after " .. reset[1], function()
                    for _, c in ipairs(COMBOS) do
                        set(c)
                        UI_Engine.paint_side_column()
                        reset[2]()
                        local n = #ui_writes
                        UI_Engine.paint_side_column()
                        assert_painted(c, n)
                    end
                end)
            end

            it("a paint while the document is still loading is repeated by the next paint", function()
                set(COMBOS[2])
                _G.UI.loading = true
                UI_Engine.paint_side_column()
                assert_painted(COMBOS[2], 0)
                _G.UI.loading = nil
                local n = #ui_writes
                UI_Engine.paint_side_column()
                assert_painted(COMBOS[2], n)
                n = #ui_writes
                UI_Engine.paint_side_column()
                assert.are.equal(0, (layout_writes(n)))
            end)
        end)

        -- -------------------------------------------------------------
        -- 2. Everkeep Reliquary's trade: gold glow, no mastery text
        -- -------------------------------------------------------------
        it("2. an Everkeep Reliquary trade glows gold on the unit and says no mastery", function()
            fake("std_herald", 2, 1.1, 2)
            State.add_test_unit({
                unit_id = "herald",
                guid = "std_herald",
                owner = "player1",
                position = { 2, 1, 2 },
                attachments = { "Everkeep Reliquary" },
            })
            State.relic_display = { "Ring of Time", "Veilpiercer" }
            State.relic_deck = { "FillerA" }
            State.initiative = "player1"
            Actions.begin_activation("herald")
            local m1, m2 = State.players.player1.mastery, State.players.player2.mastery
            Phases._prompt_relic_swap("herald", "Everkeep Reliquary")
            assert.are.equal("everkeep_reliquary", State.pending_decision.type, "PRECONDITION: the swap prompt")
            State.resolve_decision({ relic_name = "Veilpiercer" })
            local has = false
            for _, a in ipairs(State.units.herald.attachments) do
                has = has or a == "Veilpiercer"
            end
            assert.is_true(has, "PRECONDITION: traded")
            local g = glows_on("std_herald")
            assert.are.equal(1, #g)
            assert.are.same(Cues.GOLD, g[1].col)
            assert.are.equal(1, g[1].alpha)
            assert.are.same({}, text_values(), "no mastery text: the trade pays none")
            assert.are.equal(m1, State.players.player1.mastery)
            assert.are.equal(m2, State.players.player2.mastery)
        end)

        it("2. Cues.relic_taken is safe on a unit that is gone", function()
            assert.has_no.errors(function()
                Cues.relic_taken("nobody")
                Cues.relic_taken(nil)
            end)
            assert.are.equal(0, #Cues._state().glows)
        end)

        -- -------------------------------------------------------------
        -- 3. the relic penalty: from where it is charged, the true amount
        -- -------------------------------------------------------------
        describe("3. the relic carrier's penalty", function()
            local function carrier(owner_mastery)
                CARD_DB["Cues Test Relic"] = { card_type = "relic", name = "Cues Test Relic", skills = {} }
                duel(3)
                table.insert(State.units.def.attachments, "Cues Test Relic")
                State.players.player2.mastery = owner_mastery
            end
            after_each(function()
                CARD_DB["Cues Test Relic"] = nil
                Events.off("s262_spec")
            end)

            it("shows what was really lost: clamped at 0 (3 of the 10)", function()
                carrier(3)
                -- the model stands a little off its logical spot (physics): the
                -- penalty rises in the same column as the defeat's texts
                world.std_def.pos.x = 5.7
                attack(15)
                assert.are.equal(0, State.players.player2.mastery, "PRECONDITION: clamped")
                assert.are.same({ "-5", "DEFEATED", "+4 MASTERY", "-3 MASTERY" }, values_on("def"))
                local last = texts_on("def")[4]
                assert.is_true(near(last.start, 3 * Cues.STAGGER), "staggered after +N MASTERY")
                assert.is_true(near(texts_on("def")[2].pos.x, 5.7), "PRECONDITION: DEFEATED rose from the model")
                assert.is_true(near(last.pos.x, 5.7) and near(last.pos.z, 5), "where the defeat cue rose")
            end)

            it("shows nothing when the owner had no mastery to lose", function()
                carrier(0)
                attack(15)
                assert.are.same({ "-5", "DEFEATED", "+4 MASTERY" }, values_on("def"))
            end)

            it("shows nothing when Back for More took the relic in a later defeat window", function()
                carrier(15)
                State.players.player1.discard = { "Dead-at-Arms" }
                State.players.player1.echo = 10
                -- the enemy_defeated window, after the cue's own on_unit_defeated
                -- handler (priority 5): the real resolver takes the relic
                Events.on("on_unit_defeated", function(p)
                    local u = State.units[p.unit_id]
                    SpellsSwift._swift_resolvers["back_for_more"](nil, { "Dead-at-Arms" }, "player1", {
                        unit_id = p.unit_id,
                        position = { 5.5, 1, 5 },
                        attachments = u and u.attachments,
                    })
                end, { source_id = "s262_spec", priority = 50 })
                attack(15)
                assert.are.equal(15, State.players.player2.mastery, "PRECONDITION: no penalty charged")
                for _, v in ipairs(text_values()) do
                    assert.is_nil(v:find("^%-%d+ MASTERY"), "no penalty text: " .. v)
                end
            end)

            it("Gift of Flesh: +half MASTERY (the real resolver), then the penalty, where the ally stood", function()
                CARD_DB["Cues Test Relic"] = { card_type = "relic", name = "Cues Test Relic", skills = {} }
                fake("std_ally", 3, 1.1, 4)
                State.add_test_unit({
                    unit_id = "ally",
                    guid = "std_ally",
                    owner = "player1",
                    position = { 3, 1, 4 },
                    card_name = "Abyssal Hybrid",
                    attachments = { "Cues Test Relic" },
                })
                State.players.player1.mastery = 12
                assert.is_true(Spells._resolvers.gift_of_flesh(nil, { "ally" }, "player1", nil))
                assert.is_nil(State.units.ally, "PRECONDITION: sacrificed")
                assert.are.equal(2, State.players.player2.mastery, "PRECONDITION: half of 4")
                assert.are.equal(2, State.players.player1.mastery, "PRECONDITION: the full penalty")
                assert.are.same({ "DEFEATED", "+2 MASTERY", "-10 MASTERY" }, values_on("ally"))
                for i, tx in ipairs(texts_on("ally")) do
                    assert.is_true(near(tx.start, (i - 1) * Cues.STAGGER), "start of " .. tx.value)
                    assert.is_true(near(tx.pos.x, 3) and near(tx.pos.z, 4), "where it stood: " .. tx.value)
                end
            end)
        end)

        -- -------------------------------------------------------------
        -- 4. online: one copy per reading seat
        -- -------------------------------------------------------------
        describe("4. who reads the text", function()
            local ALL = {
                "White",
                "Brown",
                "Red",
                "Orange",
                "Yellow",
                "Green",
                "Teal",
                "Blue",
                "Purple",
                "Pink",
                "Grey",
                "Black",
            }
            local function seated(colours)
                local p = {}
                for _, c in ipairs(colours) do
                    p[c] = { color = c, seated = true }
                end
                _G.Player = p
            end
            local function has(list, c)
                for _, x in ipairs(list or {}) do
                    if x == c then
                        return true
                    end
                end
                return false
            end

            it("two seated humans online: a Red copy and a Blue copy, each hidden from the other", function()
                State.hot_seat = false
                seated({ "Red", "Blue" })
                duel()
                attack(15)
                tick_at(0.6)
                assert.are.equal(10, #texts_spawned, "2 copies x (4 edges + the text)")
                local red, blue = {}, {}
                for _, o in ipairs(texts_spawned) do
                    local yaw = o.rot and o.rot[2]
                    if yaw == 180 then
                        blue[#blue + 1] = o
                    else
                        red[#red + 1] = o
                    end
                end
                assert.are.equal(5, #red)
                assert.are.equal(5, #blue)
                for _, o in ipairs(red) do
                    assert.are.same({ "Blue" }, o.invisible_to, "Red's copy: Blue does not see it")
                    assert.is_true(o.pos.z < 5, "faces Red")
                end
                for _, o in ipairs(blue) do
                    assert.is_false(has(o.invisible_to, "Blue"), "Blue sees its own copy")
                    for _, c in ipairs(ALL) do
                        if c ~= "Blue" then
                            assert.is_true(has(o.invisible_to, c), "Blue's copy hidden from " .. c)
                        end
                    end
                    assert.is_true(o.pos.z > 5, "faces Blue")
                end
                -- the edges follow their text: dark copies in both sets
                local dark = 0
                for _, o in ipairs(texts_spawned) do
                    if o.text == "[3a0000]-5[-]" then
                        dark = dark + 1
                    end
                end
                assert.are.equal(8, dark)
                -- cleaned the same: parked, then destroyed when idle
                tick_at(1.5)
                tick_at(1.6)
                tick_at(1.6 + Cues.POOL_IDLE + 0.01)
                for _, o in ipairs(texts_spawned) do
                    assert.is_true(o.dead)
                end
            end)

            it("a reused object is shown to everyone again in a hot-seat cue", function()
                State.hot_seat = false
                seated({ "Red", "Blue" })
                duel()
                attack(15)
                tick_at(0.6)
                tick_at(1.5)
                State.hot_seat = true
                Cues.health_lost("def", 1, {})
                tick_at(1.6)
                assert.are.equal(10, #texts_spawned, "reused, none spawned")
                local shown = 0
                for _, o in ipairs(texts_spawned) do
                    if o.pos.y > 0 then
                        shown = shown + 1
                        assert.are.same({}, o.invisible_to, "visible to all")
                    end
                end
                assert.are.equal(5, shown)
            end)

            it("online against a bot: one copy facing the human, visible to all", function()
                State.hot_seat = false
                State.bot_players = { player1 = true }
                -- a colour seated at the bot's seat does not make it a reader
                seated({ "Red", "Blue" })
                duel()
                attack(15)
                tick_at(0.6)
                assert.are.equal(5, #texts_spawned)
                for _, o in ipairs(texts_spawned) do
                    assert.are.equal(180, o.rot[2], "faces Blue, the one human")
                    assert.is_true(o.invisible_to == nil or #o.invisible_to == 0)
                end
            end)

            it("hot seat: one copy, visible to all", function()
                seated({ "Red", "Blue" })
                duel()
                attack(15)
                tick_at(0.6)
                assert.are.equal(5, #texts_spawned)
                for _, o in ipairs(texts_spawned) do
                    assert.is_true(o.invisible_to == nil or #o.invisible_to == 0)
                end
            end)

            it("the reading views, as Cues decides them", function()
                assert.are.equal(1, #Cues.views(), "hot seat")
                State.hot_seat = false
                seated({ "Red", "Blue" })
                local v = Cues.views()
                assert.are.equal(2, #v)
                assert.are.equal(0, v[1].yaw)
                assert.are.same({ "Blue" }, v[1].hide)
                assert.are.equal(180, v[2].yaw)
                seated({})
                assert.are.equal(1, #Cues.views(), "nobody seated: one copy")
                assert.are.equal(0, Cues.views()[1].yaw, "facing Red")
            end)
        end)

        -- -------------------------------------------------------------
        -- 5. the button's gate
        -- -------------------------------------------------------------
        describe("5. who may press the Cues button", function()
            it("a Lesson refuses it, as it refuses the other HUD toggles", function()
                local asked = nil
                _G.Lesson = {
                    on = true,
                    refuse = function(kind, detail)
                        asked = { kind = kind, id = detail and detail.id }
                        return true
                    end,
                }
                onCuesToggle({ color = "Red" })
                assert.is_true(Cues.enabled(), "unchanged")
                assert.are.same({ kind = "hud_toggle", id = "cues" }, asked)
            end)

            it("a spectator cannot switch it; a seated player and a scripted call can", function()
                local told = nil
                _G.broadcastToColor = function(msg, colour)
                    told = { msg = msg, colour = colour }
                end
                onCuesToggle({ color = "Grey" })
                assert.is_true(Cues.enabled(), "a spectator changes nothing")
                assert.are.equal("Grey", told and told.colour, "told why")
                onCuesToggle({ color = "Blue" })
                assert.is_false(Cues.enabled())
                onCuesToggle(nil)
                assert.is_true(Cues.enabled())
            end)
        end)

        -- -------------------------------------------------------------
        -- 6. the other health-loss writes, the save
        -- -------------------------------------------------------------
        describe("6. the other ways health is lost, and the save", function()
            local function card_unit(id, owner, pos, card_name, guid)
                local card = CARD_DB[card_name]
                assert(card, "fixture drift: no CARD_DB row for " .. card_name)
                local s = card.stats or {}
                local skills = {}
                for _, sk in ipairs(card.skills or {}) do
                    skills[#skills + 1] = { name = sk.name, level = sk.level }
                end
                fake(guid, pos[1], 1.1, pos[3])
                State.add_test_unit({
                    unit_id = id,
                    guid = guid,
                    owner = owner,
                    card_name = card_name,
                    position = pos,
                    skills = skills,
                    stats = {
                        acc = s.accuracy or 0,
                        pow = (s.power_hit or 0) .. "/" .. (s.power_graze or 0),
                        rng = s.range or 0,
                        spd = s.speed,
                        def = s.defense or 3,
                        hp = s.health or 5,
                    },
                    max_health = s.health or 5,
                    health = s.health or 5,
                })
                EffectRegistry.register_unit_skills(id)
            end

            local function absorb_yes()
                State._decision_auto_resolver = function(d)
                    if d.type == "damage_absorb" then
                        return { absorb = true }
                    end
                    return nil
                end
            end

            it("the Protection skill's absorb: -N and a red glow on the protector", function()
                card_unit("KN", "player1", { 0, 1, 0 }, "Knight of Astaris", "std_kn")
                card_unit("RG", "player1", { 1.5, 1, 0 }, "Rogarth, the Breaker", "std_rg")
                card_unit("EN", "player2", { 2.6, 1, 0 }, "Truestone Exemplar", "std_en")
                local before = State.units.KN.health
                absorb_yes()
                Combat.apply_damage("RG", 3, { source = "attack", source_unit_id = "EN" }, function() end)
                local lost = before - State.units.KN.health
                assert.is_true(lost > 0, "PRECONDITION: the Knight absorbed")
                assert.are.same({ "-" .. lost }, values_on("KN"))
                assert.are.equal(1, #glows_on("std_kn"))
                assert.are.same(Cues.RED, glows_on("std_kn")[1].col)
            end)

            it("Martyr's Vexillum's absorb: -N on the bearer", function()
                Legacies.register("player1", "Martyr's Vexillum")
                fake("std_bearer", 0, 1.1, 0)
                fake("std_ally2", 1, 1.1, 0)
                State.add_test_unit({
                    unit_id = "bearer",
                    guid = "std_bearer",
                    owner = "player1",
                    card_name = "Standard Bearer",
                    position = { 0, 1, 0 },
                    health = 20,
                    max_health = 20,
                    attachments = { "Martyr's Vexillum" },
                })
                State.add_test_unit({
                    unit_id = "ally2",
                    guid = "std_ally2",
                    owner = "player1",
                    card_name = "Ally",
                    position = { 1, 1, 0 },
                    health = 10,
                    max_health = 10,
                })
                absorb_yes()
                Combat.apply_damage("ally2", 5, nil, function() end)
                assert.are.equal(15, State.units.bearer.health, "PRECONDITION: the bearer absorbed")
                assert.are.same({ "-5" }, values_on("bearer"))
                assert.are.same({}, values_on("ally2"), "the ally lost nothing")
            end)

            it("Soul Sacrifice: -N on the unit that paid with health", function()
                fake("std_g", 0, 1.1, 0)
                State.add_test_unit({
                    unit_id = "G",
                    guid = "std_g",
                    owner = "player1",
                    card_name = "Griza, Lingering Wound",
                    position = { 0, 1, 0 },
                    skills = { { name = "Soul Sacrifice", level = 1 } },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 14 },
                    max_health = 14,
                })
                EffectRegistry.register_unit_skills("G")
                State.current_activation = { unit_id = "G", ap = 2 }
                State.players.player1.echo = 10
                State._decision_auto_resolver = function(d)
                    if d.type == "soul_sacrifice" then
                        return { sacrifice = true }
                    end
                    return nil
                end
                local ok = nil
                Spells.pay_cast_cost("player1", "Dimension Breach", 4, true, function(paid)
                    ok = paid
                end)
                assert.is_true(ok)
                assert.are.equal(10, State.units.G.health, "PRECONDITION: paid with health")
                assert.are.same({ "-4" }, values_on("G"))
            end)

            it("Somber Surrender: -N on the sacrificed ally, +N on the healed one", function()
                fake("std_a", 0, 1.1, 0)
                fake("std_b", 2, 1.1, 0)
                State.add_test_unit({ unit_id = "a", guid = "std_a", owner = "player1", health = 10, max_health = 10 })
                State.add_test_unit({ unit_id = "b", guid = "std_b", owner = "player1", health = 4, max_health = 10 })
                local def = Spells.DEFINITIONS["Somber Surrender"]
                SpellsSwift._swift_resolvers.sacrifice_heal(def, { "a", "b", 3 }, "player1", nil, nil)
                assert.are.equal(7, State.units.a.health, "PRECONDITION: sacrificed 3")
                assert.are.same({ "-3" }, values_on("a"))
                assert.are.same({ "+3" }, values_on("b"))
            end)

            it(
                "a real save and load (main.lua onSave / onLoad) keep the switch and a glowing standee's lines",
                function()
                    local captured = nil
                    _G.JSON.encode = function(val)
                        captured = val
                        return "ENCODED"
                    end
                    _G.JSON.decode = function(str)
                        if str == "ENCODED" then
                            return captured
                        end
                        return nil
                    end
                    duel()
                    local own = { { points = { { 0, 0, 0 }, { 1, 0, 0 } }, color = { 1, 1, 1 }, thickness = 0.1 } }
                    world.std_def.lines = own
                    attack(15)
                    tick_at(0.2)
                    assert.are.equal(6, #world.std_def.lines, "PRECONDITION: mid-glow")
                    local saved = onSave()
                    assert.is_table(captured.cues, "the save carries the cues beside State")
                    world.std_def.lines = { "the glow the save froze" }
                    Cues._reset()
                    onLoad(saved)
                    assert.are.same(own, world.std_def.lines, "its own lines back")
                    assert.is_true(Cues.enabled())

                    Cues.set_enabled(false)
                    saved = onSave()
                    Cues._reset()
                    assert.is_true(Cues.enabled())
                    onLoad(saved)
                    assert.is_false(Cues.enabled(), "the switch came back off")
                end
            )
        end)

        -- -------------------------------------------------------------
        -- 7. small ones
        -- -------------------------------------------------------------
        describe("7. timing in the plan, one BBCode, Undo", function()
            it("a plan's texts carry their real spacing (gap) and no dead delay field", function()
                duel()
                local plan = Cues.plan("health_lost", {
                    unit_id = "def",
                    amount = 7,
                    context = { source = "attack", source_context = { attack_result = "crit_hit" } },
                })
                assert.is_true(#plan >= 3)
                for _, c in ipairs(plan) do
                    assert.is_nil(c.delay, "no delay field: " .. tostring(c.kind))
                end
                assert.are.equal(Cues.STAGGER, plan[2].gap)
                assert.are.equal(Cues.CRIT_LEAD, plan[3].gap)
            end)

            it("the texts are coloured by Pointer.bbcode, the one BBCode writer", function()
                assert.are.equal("[ff1a1a]-5[-]", Pointer.bbcode("ff1a1a", "-5"))
                local calls = 0
                local real = Pointer.bbcode
                Pointer.bbcode = function(c, v)
                    calls = calls + 1
                    return real(c, v)
                end
                duel()
                attack(15)
                tick_at(0.6)
                Pointer.bbcode = real
                assert.are.equal(5, calls, "the text and its four edges")
                assert.are.equal("[ff1a1a]-5[-]", texts_spawned[5].text)
            end)

            it("an Undo with no repaint after it does not swallow the next real count", function()
                State.players.player1.mastery = 0
                UI_Engine.update()
                Events.fire("on_undo", {})
                State.players.player1.mastery = 3
                UI_Engine.update()
                local last = nil
                for i = #ui_writes, 1, -1 do
                    if ui_writes[i].id == "engineP1Info" then
                        last = ui_writes[i].value
                        break
                    end
                end
                -- counting (the figure pops, so the base hides it this tick)
                assert.are.equal("P1  Echo: 0  Mastery: <color=#FFD24A00><b>1</b></color>", last)
            end)

            it("an Undo paints the restored figures plainly at once, ending a count", function()
                State.players.player1.mastery = 0
                UI_Engine.update()
                State.players.player1.mastery = 6
                UI_Engine.update()
                State.players.player1.mastery = 0
                Events.fire("on_undo", {})
                local last = nil
                for i = #ui_writes, 1, -1 do
                    if ui_writes[i].id == "engineP1Info" then
                        last = ui_writes[i].value
                        break
                    end
                end
                assert.are.equal("P1  Echo: 0  Mastery: 0", last)
            end)
        end)
    end)

    -- =================================================================
    -- The HUD figure pulse: one overlay Text in each seat's cell carries the
    -- base line with everything transparent except the counting figure, drawn
    -- opaque and larger (a size tag), so the figure itself seems to grow and
    -- snap back. The base line is never touched.
    -- =================================================================
    describe("the HUD figure pulse", function()
        local T = "<color=#00000000>"

        local function overlay_id(pk)
            return pk == "player2" and "engineP2InfoGlow1" or "engineP1InfoGlow1"
        end

        ---The latest value written to `id`'s `attr` (nil: never written).
        local function last(id, attr)
            for i = #ui_writes, 1, -1 do
                local w = ui_writes[i]
                if w.id == id and w.attr == attr then
                    return w.value
                end
            end
            return nil
        end

        local function overlay(pk)
            return last(overlay_id(pk), "text")
        end

        local function offset(pk)
            return last(overlay_id(pk), "offsetXY")
        end

        local function writes(pk, from)
            local n = 0
            for i = (from or 0) + 1, #ui_writes do
                if ui_writes[i].id == overlay_id(pk) then
                    n = n + 1
                end
            end
            return n
        end

        local function cell(pk)
            return last(pk == "player2" and "engineP2Info" or "engineP1Info", "text")
        end

        local function grown(hex, size, n)
            return "<color=#" .. hex .. "FF><size=" .. size .. "><b>" .. tostring(n) .. "</b></size></color>"
        end

        it("an Echo count in the right-hand cell: the figure opaque, size 20, shifted right", function()
            State.players.player2.echo = 25
            UI_Engine.update()
            assert.is_nil(overlay("player2"), "nothing on the first paint")
            State.players.player2.echo = 1
            UI_Engine.update()
            assert.are.equal(
                "P2  Echo: <color=#00E5FF00><b>21</b></color>  Mastery: 0",
                cell("player2"),
                "the base figure is hidden (alpha 00, same markup) while the overlay shows it grown"
            )
            assert.are.equal(
                T .. "P2  Echo: </color>" .. grown("00E5FF", 20, 21) .. T .. "  Mastery: 0</color>",
                overlay("player2")
            )
            -- right-anchored: the growth pushes the figure left by its whole extra
            -- width (0.6 * 2 * 6 = 7.2), so its centre moved 3.6 left: shift +3.6
            assert.are.equal("3.6 0", offset("player2"))
        end)

        it("a Mastery count in the left-hand cell keeps [INIT]; shifted left", function()
            State.initiative_assigned = true
            State.initiative = "player1"
            UI_Engine.update()
            State.players.player1.mastery = 2
            UI_Engine.update()
            assert.are.equal(
                T .. "P1  Echo: 0  Mastery: </color>" .. grown("FFD24A", 20, 1) .. T .. "  [INIT]</color>",
                overlay("player1")
            )
            assert.are.equal("-1.8 0", offset("player1"), "-0.3 * 1 * (20 - 14)")
        end)

        it("a count 0 -> 3 pops on each of its three values: 20, 23, 18, then normal for a tick", function()
            UI_Engine.update()
            State.players.player1.mastery = 3
            UI_Engine.update() -- t = 0: the first value, 1
            local function want(size, n)
                return T .. "P1  Echo: 0  Mastery: </color>" .. grown("FFD24A", size, n)
            end
            assert.are.equal(want(20, 1), overlay("player1"))
            assert.are.equal("-1.8 0", offset("player1"))
            local OFF = { [20] = "-1.8 0", [23] = "-2.7 0", [18] = "-1.2 0" }
            for _, row in ipairs({
                { 0.05, 23, 1 },
                { 0.1, 18, 1 },
                { 0.15, nil, 1 }, -- normal size for one tick
                { 0.2, 20, 2 }, -- the count steps: a new pop
                { 0.25, 23, 2 },
                { 0.3, 18, 2 },
                { 0.35, nil, 2 },
                { 0.4, 20, 3 }, -- the last step, onto the final value: it pops too
                { 0.45, 23, 3 },
                { 0.5, 18, 3 },
                { 0.55, nil, 3 },
            }) do
                tick_at(row[1])
                if row[2] then
                    assert.are.equal(want(row[2], row[3]), overlay("player1"), "at " .. row[1])
                    assert.are.equal(OFF[row[2]], offset("player1"), "at " .. row[1])
                else
                    assert.are.equal("", overlay("player1"), "at " .. row[1])
                end
                -- the base hides the figure while it is grown, shows it otherwise
                local alpha = row[2] and "00" or ""
                assert.are.equal(
                    "P1  Echo: 0  Mastery: <color=#FFD24A" .. alpha .. "><b>" .. row[3] .. "</b></color>",
                    cell("player1"),
                    "the base at " .. row[1]
                )
            end
        end)

        it("the writes are ordered: overlay first, then hide the base; on the clear, show the base first", function()
            UI_Engine.update()
            local function index_of(from, id, pred)
                for i = from + 1, #ui_writes do
                    local w = ui_writes[i]
                    if w.id == id and w.attr == "text" and pred(w.value) then
                        return i
                    end
                end
                return nil
            end
            local n = #ui_writes
            State.players.player1.mastery = 3
            UI_Engine.update()
            local ov = index_of(n, "engineP1InfoGlow1", function(v)
                return v ~= ""
            end)
            local hide = index_of(n, "engineP1Info", function(v)
                return v:find("FFD24A00", 1, true) ~= nil
            end)
            assert.is_number(ov)
            assert.is_number(hide)
            assert.is_true(ov < hide, "the overlay is written before the base hides the figure")
            assert.is_nil(
                index_of(n, "engineP1Info", function(v)
                    return v:find("<color=#FFD24A><b>", 1, true) ~= nil
                end),
                "the new value is never shown small on the change tick"
            )
            tick_at(0.05)
            tick_at(0.1)
            n = #ui_writes
            tick_at(0.15)
            local show = index_of(n, "engineP1Info", function(v)
                return v:find("<color=#FFD24A><b>1</b>", 1, true) ~= nil
            end)
            local clear = index_of(n, "engineP1InfoGlow1", function(v)
                return v == ""
            end)
            assert.is_number(show)
            assert.is_number(clear)
            assert.is_true(show < clear, "the base shows the figure before the overlay empties")
        end)

        it("no pop during the hold: after the last pop the overlay stays empty and unwritten", function()
            UI_Engine.update()
            State.players.player1.mastery = 1
            UI_Engine.update()
            tick_at(0.05)
            tick_at(0.1)
            tick_at(0.15)
            assert.are.equal("", overlay("player1"))
            local n = #ui_writes
            for t = 0.2, 1.55, 0.05 do
                tick_at(t)
            end
            assert.are.equal(0, writes("player1", n), "the hold runs with no pop")
            assert.are.equal("P1  Echo: 0  Mastery: <color=#FFD24A><b>1</b></color>", cell("player1"))
            tick_at(1.6)
            tick_at(2.0)
            assert.are.equal("P1  Echo: 0  Mastery: 1", cell("player1"), "the count ends (after the fade)")
            assert.are.equal(0, writes("player1", n), "the fade does not touch the overlay")
        end)

        it("the enlarged number is always the base's number, over a long count that jumps", function()
            UI_Engine.update()
            State.players.player1.echo = 10 -- 0, 2, 4, 6, 8, 10: steps of 2 (HUD_MAX_STEPS)
            UI_Engine.update()
            local pops, last_value = 0, nil
            local t = 0
            for _ = 1, 40 do
                local ov = overlay("player1")
                -- visible: the count colour, a fade colour (any opaque 6-digit), or plain
                local shown = cell("player1"):match("<color=#%x%x%x%x%x%x><b>(%-?%d+)</b>")
                    or cell("player1"):match("^P1  Echo: (%-?%d+)  ")
                local hidden = cell("player1"):match("<color=#00E5FF00><b>(%-?%d+)</b>")
                local grown_n = ov and ov:match("<size=%d+><b>(%-?%d+)</b>")
                -- exactly one of: the base figure visible, the overlay's grown figure
                assert.is_true((shown ~= nil) ~= (grown_n ~= nil), "at " .. t .. ": " .. cell("player1"))
                if ov and ov ~= "" then
                    local big = grown_n
                    assert.are.equal(hidden, big, "at " .. t .. ": " .. ov)
                    if big ~= last_value and ov:find("<size=20>", 1, true) then
                        pops = pops + 1
                        last_value = big
                    end
                end
                t = t + 0.05
                tick_at(t)
            end
            assert.are.equal(5, pops, "one pop per value: 2, 4, 6, 8, 10")
        end)

        it("a two-digit figure shifts twice as far (left cell)", function()
            State.players.player1.echo = 25
            UI_Engine.update()
            State.players.player1.echo = 13
            UI_Engine.update()
            assert.is_truthy(overlay("player1"):find(grown("00E5FF", 20, 23), 1, true), overlay("player1"))
            assert.are.equal("-3.6 0", offset("player1"))
            tick_at(0.05)
            assert.are.equal("-5.4 0", offset("player1"))
            tick_at(0.1)
            assert.are.equal("-2.4 0", offset("player1"))
        end)

        it("a one-digit figure in the right cell shifts right by 0.3 per size step", function()
            UI_Engine.update()
            State.players.player2.mastery = 3
            UI_Engine.update()
            assert.are.equal(T .. "P2  Echo: 0  Mastery: </color>" .. grown("FFD24A", 20, 1), overlay("player2"))
            assert.are.equal("1.8 0", offset("player2"))
            tick_at(0.05)
            assert.are.equal("2.7 0", offset("player2"))
        end)

        it("a negative figure counts its minus sign as a character", function()
            UI_Engine.update()
            State.players.player1.echo = -2
            UI_Engine.update()
            assert.is_truthy(overlay("player1"):find(grown("00E5FF", 20, -1), 1, true), overlay("player1"))
            assert.are.equal("-3.6 0", offset("player1"))
        end)

        it("the size never passes the cap", function()
            for _, s in ipairs(Cues.HUD_PULSE_SIZES) do
                assert.is_true(s <= Cues.HUD_PULSE_MAX, "size " .. s)
            end
            local saved = Cues.HUD_PULSE_SIZES
            Cues.HUD_PULSE_SIZES = { 30 }
            UI_Engine.update()
            State.players.player1.mastery = 1
            UI_Engine.update()
            Cues.HUD_PULSE_SIZES = saved
            assert.is_truthy(overlay("player1"):find("<size=" .. Cues.HUD_PULSE_MAX .. ">", 1, true))
        end)

        it("offsets are short decimals, no float noise", function()
            State.players.player1.echo = 99
            UI_Engine.update()
            State.players.player1.echo = 1
            UI_Engine.update()
            for t = 0.05, 1.3, 0.05 do
                tick_at(t)
            end
            local seen = 0
            for _, w in ipairs(ui_writes) do
                if w.attr == "offsetXY" and w.id:find("InfoGlow", 1, true) then
                    seen = seen + 1
                    assert.is_truthy(w.value:match("^%-?%d+%.%d 0$"), "offset " .. w.value)
                end
            end
            assert.is_true(seen >= 4)
        end)

        it("at most 2 writes per tick per seat while a pop runs; none when nothing changed", function()
            UI_Engine.update()
            local n = #ui_writes
            State.players.player1.mastery = 3
            UI_Engine.update()
            assert.are.equal(2, writes("player1", n), "text + offset")
            n = #ui_writes
            UI_Engine.update()
            assert.are.equal(0, writes("player1", n), "a repaint with no change writes nothing")
            local per_step, base_step = 0, 0
            for _, t in ipairs({ 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.35 }) do
                n = #ui_writes
                tick_at(t)
                local w = writes("player1", n)
                assert.is_true(w <= 2, "at " .. t)
                if t >= 0.2 then
                    per_step = per_step + w
                    for i = n + 1, #ui_writes do
                        if ui_writes[i].id == "engineP1Info" then
                            base_step = base_step + 1
                        end
                    end
                end
            end
            assert.are.equal(7, per_step, "one count step: 2 + 2 + 2 + 1 (the clear)")
            assert.are.equal(2, base_step, "the base: new value hidden at the change, shown at the clear")
            n = #ui_writes
            tick_at(0.37) -- inside a size: nothing changed
            assert.are.equal(0, writes("player1", n))
        end)

        it("a retarget that does not change the shown number does not restart the pop", function()
            UI_Engine.update()
            State.players.player1.mastery = 10
            UI_Engine.update() -- shows 2
            tick_at(0.05)
            assert.is_truthy(overlay("player1"):find("<size=23><b>2</b>", 1, true))
            -- a new target the count already stands on: no change, no restart
            State.players.player1.mastery = 2
            _G.Time.time = 0.07
            UI_Engine.update()
            assert.is_truthy(overlay("player1"):find("<size=23><b>2</b>", 1, true), overlay("player1"))
            tick_at(0.1)
            assert.is_truthy(overlay("player1"):find("<size=18><b>2</b>", 1, true), overlay("player1"))
        end)

        it("a retarget that changes the shown number pops it", function()
            UI_Engine.update()
            State.players.player1.mastery = 10
            UI_Engine.update() -- shows 2
            tick_at(0.05)
            State.players.player1.mastery = 3
            _G.Time.time = 0.07
            UI_Engine.update() -- shows 3 at once
            assert.is_truthy(overlay("player1"):find("<size=20><b>3</b>", 1, true), overlay("player1"))
        end)

        it("both figures counting: the most recently changed one grows; Echo on a tie", function()
            UI_Engine.update()
            State.players.player1.echo = 2
            State.players.player1.mastery = 2
            UI_Engine.update()
            -- both changed on this tick: Echo, the first in the line
            assert.are.equal(
                T .. "P1  Echo: </color>" .. grown("00E5FF", 20, 1) .. T .. "  Mastery: <b>1</b></color>",
                overlay("player1")
            )
            tick_at(0.05)
            State.players.player1.mastery = 5
            _G.Time.time = 0.07
            UI_Engine.update() -- mastery changes now, after echo's change
            local a = Cues._state().hud.player1.anim
            assert.are.equal(
                T .. "P1  Echo: <b>" .. a.echo.cur .. "</b>  Mastery: </color>" .. grown("FFD24A", 20, a.mastery.cur),
                overlay("player1")
            )
            assert.are.equal("-1.8 0", offset("player1"), "the changed figure's own shift")
        end)

        local function pulsing()
            UI_Engine.update()
            State.players.player1.mastery = 4
            UI_Engine.update()
            tick_at(0.05)
            assert.is_truthy(overlay("player1") ~= "", "PRECONDITION: pulsing")
        end

        for _, case in ipairs({
            {
                "switching off",
                function()
                    Cues.set_enabled(false)
                end,
            },
            {
                "a Lesson starting (the next tick)",
                function()
                    _G.Lesson = { on = true }
                    tick_at(0.1)
                end,
            },
            {
                "a new game",
                function()
                    State.init()
                    State.current_phase = "action"
                    UI_Engine.update()
                end,
            },
            {
                "the setup phase",
                function()
                    State.current_phase = "setup"
                    State.players.player1.mastery = 5
                    UI_Engine.update()
                end,
            },
            {
                "a load",
                function()
                    Cues.after_load(nil)
                end,
            },
            {
                "an Undo",
                function()
                    State.players.player1.mastery = 0
                    Events.fire("on_undo", {})
                end,
            },
            {
                "stop_all",
                function()
                    Cues.stop_all()
                end,
            },
        }) do
            it("is cleared by " .. case[1], function()
                pulsing()
                case[2]()
                assert.are.equal("", overlay("player1"))
                assert.is_nil(cell("player1"):find("00><b>", 1, true), "the base figure visible: " .. cell("player1"))
            end)
        end

        for _, case in ipairs({
            {
                "cues are off",
                function()
                    Cues.set_enabled(false)
                end,
            },
            {
                "a Lesson runs",
                function()
                    _G.Lesson = { on = true }
                end,
            },
            {
                "headless",
                function()
                    Cues._live_in_mock = false
                end,
            },
            {
                "after a load",
                function()
                    Cues.after_load(nil)
                end,
            },
            {
                "after an Undo",
                function()
                    State.players.player1.mastery = 7
                    Events.fire("on_undo", {})
                end,
            },
        }) do
            it("does not pulse when " .. case[1], function()
                UI_Engine.update()
                case[2]()
                State.players.player1.mastery = 7
                UI_Engine.update()
                local v = overlay("player1")
                assert.is_true(v == nil or v == "", tostring(v))
            end)
        end

        it("the XML: one overlay after each base text in its cell, both overflows set; no Glow2..4", function()
            local xml = UI_Engine.get_xml()
            local s = xml:find('<Panel id="enginePlayerInfo"', 1, true)
            local e = xml:find("</HorizontalLayout>", s, true)
            local block = xml:sub(s, e)
            for _, pk in ipairs({ "P1", "P2" }) do
                local _, n = xml:gsub('id="engine' .. pk .. 'Info"', "")
                assert.are.equal(1, n, pk .. " base id once")
                local _, g = xml:gsub('id="engine' .. pk .. 'InfoGlow1"', "")
                assert.are.equal(1, g, pk .. " overlay once")
                for k = 2, 4 do
                    assert.is_nil(xml:find("engine" .. pk .. "InfoGlow" .. k, 1, true), pk .. " Glow" .. k .. " gone")
                end
                local base = block:find('id="engine' .. pk .. 'Info"', 1, true)
                local ov = block:find('id="engine' .. pk .. 'InfoGlow1"', 1, true)
                assert.is_true(ov > base, "the overlay is declared after its base: drawn on top")
                local cell_start = nil
                local i = 1
                while true do
                    local p = block:find("<Panel", i, true)
                    if not p or p > base then
                        break
                    end
                    cell_start = p
                    i = p + 1
                end
                assert.is_true(cell_start ~= nil and cell_start < ov, pk .. " overlay in the base's cell")
                local tag = block:sub(ov, block:find(">", ov, true))
                assert.is_truthy(tag:find('verticalOverflow="Overflow"', 1, true), pk .. " vertical overflow")
                assert.is_truthy(tag:find('horizontalOverflow="Overflow"', 1, true), pk .. " horizontal overflow")
            end
            assert.is_nil(xml:find("InfoGlow2", 1, true))
        end)

        -- ---------------------------------------------------------
        -- the fade from the count colour back to the line's colour
        -- ---------------------------------------------------------
        local FADE = {
            player1 = {
                mastery = { "FFBD51", "FFA957", "FF945E", "FF8064" },
                echo = { "33CDE1", "66B4C4", "999CA6", "CC8389" },
            },
            player2 = {
                mastery = { "E1C96E", "C4BF92", "A6B6B7", "89ACDB" },
                echo = { "15D8FF", "2BCBFF", "40BDFF", "56B0FF" },
            },
        }
        local COUNT_HEX = { echo = "00E5FF", mastery = "FFD24A" }

        local function base_id(pk)
            return pk == "player2" and "engineP2Info" or "engineP1Info"
        end

        local function line(pk, echo, mastery)
            return (pk == "player2" and "P2" or "P1") .. "  Echo: " .. echo .. "  Mastery: " .. mastery
        end

        local function fig(hex, n)
            return "<color=#" .. hex .. "><b>" .. n .. "</b></color>"
        end

        local function base_writes(pk, from)
            local n = 0
            for i = (from or 0) + 1, #ui_writes do
                if ui_writes[i].id == base_id(pk) then
                    n = n + 1
                end
            end
            return n
        end

        ---Change seat `pk`'s `field` 0 -> 1 at t = 0 and tick every 0.05 s to 1.55
        ---(the pop is long over; the hold still runs).
        local function hold_to_1_55(pk, field)
            UI_Engine.update()
            State.players[pk][field] = 1
            UI_Engine.update()
            for i = 1, 31 do
                tick_at(i * 0.05)
            end
        end

        for _, pk in ipairs({ "player1", "player2" }) do
            for _, field in ipairs({ "echo", "mastery" }) do
                it("fade: " .. pk .. " " .. field .. " fades to the line colour in 5 steps of 0.1 s", function()
                    hold_to_1_55(pk, field)
                    local function want(f)
                        if field == "echo" then
                            return line(pk, f, 0)
                        end
                        return line(pk, 0, f)
                    end
                    assert.are.equal(want(fig(COUNT_HEX[field], 1)), cell(pk), "the hold, unchanged, to 1.55")
                    local steps = FADE[pk][field]
                    for _, row in ipairs({
                        { 1.6, fig(steps[1], 1) },
                        { 1.65, fig(steps[1], 1) },
                        { 1.7, fig(steps[2], 1) },
                        { 1.75, fig(steps[2], 1) },
                        { 1.8, fig(steps[3], 1) },
                        { 1.9, fig(steps[4], 1) },
                        { 1.95, fig(steps[4], 1) },
                        { 2.0, "1" },
                        { 2.5, "1" },
                    }) do
                        tick_at(row[1])
                        assert.are.equal(want(row[2]), cell(pk), "at " .. row[1])
                    end
                end)
            end
        end

        it("fade: one base write per fade step, none between steps; nothing after the plain value", function()
            hold_to_1_55("player1", "mastery")
            local n = #ui_writes
            local per = {}
            local t = 1.55
            for _ = 1, 20 do
                t = t + 0.05
                local before = #ui_writes
                tick_at(t)
                per[#per + 1] = base_writes("player1", before)
            end
            assert.are.equal(5, base_writes("player1", n), "5 writes for the fading figure")
            assert.are.same({ 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }, per)
            assert.are.equal(0, writes("player1", n), "the overlay is not written by the fade")
        end)

        it("fade: a change mid-fade is a new count (full colour, a pop) and fades after its own hold", function()
            hold_to_1_55("player1", "mastery")
            tick_at(1.6)
            tick_at(1.7)
            assert.are.equal(line("player1", 0, fig("FFA957", 1)), cell("player1"), "PRECONDITION: mid-fade")
            _G.Time.time = 1.75
            State.players.player1.mastery = 2
            UI_Engine.update()
            assert.are.equal(line("player1", 0, "<color=#FFD24A00><b>2</b></color>"), cell("player1"), "it pops")
            assert.are.equal(T .. "P1  Echo: 0  Mastery: </color>" .. grown("FFD24A", 20, 2), overlay("player1"))
            tick_at(1.9)
            assert.are.equal(line("player1", 0, fig("FFD24A", 2)), cell("player1"), "full count colour again")
            tick_at(3.3)
            assert.are.equal(line("player1", 0, fig("FFD24A", 2)), cell("player1"), "a new hold, from the change")
            tick_at(3.36)
            assert.are.equal(line("player1", 0, fig("FFBD51", 2)), cell("player1"), "then the fade again")
            tick_at(3.76)
            assert.are.equal(line("player1", 0, "2"), cell("player1"))
        end)

        it("fade: both figures fading with different start times, each on its own clock", function()
            UI_Engine.update()
            State.players.player1.echo = 1
            UI_Engine.update() -- t = 0
            tick_at(0.05)
            tick_at(0.1)
            tick_at(0.15)
            tick_at(0.2)
            _G.Time.time = 0.25
            State.players.player1.mastery = 1
            UI_Engine.update() -- t = 0.25
            for i = 6, 31 do
                tick_at(i * 0.05)
            end
            local E, M = FADE.player1.echo, FADE.player1.mastery
            for _, row in ipairs({
                { 1.61, fig(E[1], 1), fig("FFD24A", 1) },
                { 1.71, fig(E[2], 1), fig("FFD24A", 1) },
                { 1.81, fig(E[3], 1), fig("FFD24A", 1) },
                { 1.86, fig(E[3], 1), fig(M[1], 1) },
                { 1.91, fig(E[4], 1), fig(M[1], 1) },
                { 1.96, fig(E[4], 1), fig(M[2], 1) },
                { 2.01, "1", fig(M[2], 1) },
                { 2.06, "1", fig(M[3], 1) },
                { 2.16, "1", fig(M[4], 1) },
                { 2.26, "1", "1" },
            }) do
                tick_at(row[1])
                assert.are.equal(line("player1", row[2], row[3]), cell("player1"), "at " .. row[1])
            end
        end)

        for _, case in ipairs({
            {
                "switching off",
                function()
                    Cues.set_enabled(false)
                end,
                1,
            },
            {
                "a Lesson starting (the next tick)",
                function()
                    _G.Lesson = { on = true }
                    tick_at(1.75)
                end,
                1,
            },
            {
                "a new game",
                function()
                    State.init()
                    State.current_phase = "action"
                    UI_Engine.update()
                end,
                0,
            },
            {
                "the setup phase",
                function()
                    State.current_phase = "setup"
                    State.players.player1.mastery = 5
                    UI_Engine.update()
                end,
                5,
            },
            {
                "a load",
                function()
                    Cues.after_load(nil)
                    UI_Engine.update()
                end,
                1,
            },
            {
                "an Undo",
                function()
                    State.players.player1.mastery = 0
                    Events.fire("on_undo", {})
                end,
                0,
            },
            {
                "stop_all",
                function()
                    Cues.stop_all()
                end,
                1,
            },
        }) do
            it("fade: ended at the plain value by " .. case[1], function()
                hold_to_1_55("player1", "mastery")
                tick_at(1.7)
                assert.are.equal(line("player1", 0, fig("FFA957", 1)), cell("player1"), "PRECONDITION: mid-fade")
                case[2]()
                assert.are.equal(line("player1", 0, case[3]), cell("player1"))
                local n = #ui_writes
                tick_at(1.8)
                tick_at(1.9)
                assert.is_nil(cell("player1"):find("<color", 1, true), "no colour after: " .. cell("player1"))
                assert.are.equal(0, base_writes("player1", n), "the fade does not resume")
            end)
        end

        it("fade: the line colours are the XML's base Text colours (one source, pinned)", function()
            local xml = UI_Engine.get_xml()
            for pk, id in pairs({ player1 = "engineP1Info", player2 = "engineP2Info" }) do
                local s = xml:find('id="' .. id .. '"', 1, true)
                local tag = xml:sub(s, xml:find(">", s, true))
                local col = tag:match('color="#(%x%x%x%x%x%x)"')
                assert.are.equal(col, Cues.HUD_LINE_HEX[pk], pk)
            end
            assert.are.equal(5, Cues.HUD_FADE_STEPS)
            assert.are.equal(0.1, Cues.HUD_FADE_STEP)
            assert.are.equal(1.6, Cues.HUD_HOLD)
        end)

        it("the old glow constants are gone", function()
            assert.is_nil(Cues.HUD_GLOW_R0)
            assert.is_nil(Cues.HUD_GLOW_ALPHA)
            assert.is_nil(Cues.HUD_GLOW_STEP)
            assert.is_number(Cues.HUD_PULSE_STEP)
        end)
    end)
end)
