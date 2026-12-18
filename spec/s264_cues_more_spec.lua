-- S264: four more table cues (lua/cues.lua), the owner's requests of 2026-12-18:
--   1. a skill used: its name rising from the user (purple), and a purple glow
--      on it while Cues.SKILL_GLOW (default on);
--   2. a d20 the engine reads: the value rising from that seat's die;
--   3. a Seeker's legacy used: a teal-green outline round the legacy card and
--      the ability's name rising from it;
--   4. the bid reveal: each bid card's value rising from it.
-- Driven through the real emitters where the spec can reach them
-- (APSkills.use_skill / use_skill_from_grant, the Rushdown charge door,
-- Combat.roll_die and State.resolve_decision, Bidding.roll_off,
-- Bidding._reveal_and_pause, a real Cursed Resolve log line); the three
-- legacies that write no log line are pinned at their call sites.

require("config")
require("cards")
require("card_id_map")
require("card_id_map_overrides")
require("state")
require("events")
require("game_log")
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
require("test_harness")
require("flow")
require("cues")
require("pointer")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function read(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

describe("S264 more table cues", function()
    local world, said

    local function fake(guid, x, y, z, opts)
        opts = opts or {}
        local o = _tts_mock.make_object({ guid = guid })
        o.pos = { x = x or 0, y = y or 1, z = z or 0 }
        o.lines = {}
        o.dead = false
        o.notes = ""
        o.name = opts.name
        o.type = opts.type
        o.tint = opts.tint
        o.getPosition = function()
            return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
        end
        o.setPosition = function(p)
            o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.setRotation = function() end
        o.getScale = function()
            return { x = 1, y = 1, z = 1 }
        end
        o.getBoundsNormalized = function()
            return opts.bounds or { size = { x = 1.5, y = 3, z = 1.5 } }
        end
        o.getVectorLines = function()
            return o.lines
        end
        o.setVectorLines = function(l)
            o.lines = l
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
        o.setLock = function() end
        o.setInvisibleTo = function() end
        o.getColorTint = function()
            return o.tint or { r = 1, g = 1, b = 1 }
        end
        o.getName = function()
            return opts.card or ""
        end
        o.getData = function()
            return {}
        end
        o.TextTool = { setValue = function() end, setFontSize = function() end }
        world[guid] = o
        return o
    end

    local RED_TINT = { r = 0.86, g = 0.1, b = 0.09 }
    local BLUE_TINT = { r = 0.12, g = 0.34, b = 0.86 }

    local function texts()
        return Cues._state().texts
    end

    local function values()
        local out = {}
        for _, tx in ipairs(texts()) do
            out[#out + 1] = tx.value
        end
        return out
    end

    local function glows()
        return Cues._state().glows
    end

    local function at(tx, o)
        return tx.pos.x == o.pos.x and tx.pos.y == o.pos.y and tx.pos.z == o.pos.z
    end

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

    local saved

    before_each(function()
        _tts_mock.snapshot()
        saved = {
            Lesson = rawget(_G, "Lesson"),
            EngineMode = rawget(_G, "EngineMode"),
            Player = rawget(_G, "Player"),
            bids = Bridge._bid_card_objects,
            glow = Cues.SKILL_GLOW,
        }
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
        Phases._charge_skill_armed = nil
        State.current_phase = "action"
        State.round = 2
        State.initiative = "player1"
        State.active_player = "player1"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.bot_players = {}
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        Combat._die_override = nil
        Combat._die_override_persist = false
        Bidding._die_roll_fn = nil
        Bridge._bid_card_objects = {}
        GameLog.register()
        Cues.register()
        Cues._reset()
        Cues._live_in_mock = true
        world = {}
        said = {}
        _G.printToAll = function(m)
            said[#said + 1] = tostring(m)
        end
        _G.Time.time = 0
        _G.getObjectFromGUID = function(g)
            return world[g]
        end
        _G.getAllObjects = function()
            local out = {}
            for _, o in pairs(world) do
                out[#out + 1] = o
            end
            table.sort(out, function(a, b)
                return a.getGUID() < b.getGUID()
            end)
            return out
        end
        local n = 0
        _G.spawnObject = function(params)
            n = n + 1
            local p = params.position or { 0, 0, 0 }
            local o = fake("spawn" .. n, p[1], p[2], p[3])
            if params.callback_function then
                params.callback_function(o)
            end
            return o
        end
    end)

    after_each(function()
        for _, k in ipairs({ "Lesson", "EngineMode", "Player" }) do
            rawset(_G, k, saved[k])
        end
        Bridge._bid_card_objects = saved.bids
        Cues.SKILL_GLOW = saved.glow
        Cues._live_in_mock = false
        Cues._reset()
        Combat._die_override = nil
        Combat._die_override_persist = false
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.pending_decision = nil
        State._decision_queue = {}
        Phases._action_mode = nil
        Phases._charge_skill_armed = nil
        Events.restore(PRISTINE_EVENTS)
        _tts_mock.restore()
    end)

    -- =================================================================
    describe("1. a skill used", function()
        local function card_unit(id, owner, pos, card_name, extra)
            local card = CARD_DB[card_name]
            assert(card, "fixture drift: " .. card_name)
            local stats = Bridge._map_card_stats(card)
            local skills = {}
            for _, s in ipairs(card.skills or {}) do
                skills[#skills + 1] = { name = s.name, level = s.level }
            end
            for _, s in ipairs(extra or {}) do
                skills[#skills + 1] = s
            end
            fake("std_" .. id, pos[1], pos[2], pos[3])
            State.add_test_unit({
                unit_id = id,
                owner = owner,
                card_name = card_name,
                guid = "std_" .. id,
                position = pos,
                stats = stats,
                skills = skills,
                max_health = stats.hp,
                health = stats.hp,
            })
            EffectRegistry.register_unit_skills(id)
        end

        local function healer_and_ally()
            fake("std_h", 0, 1, 0)
            fake("std_w", 0, 1, 2)
            State.add_test_unit({
                unit_id = "h",
                owner = "player1",
                guid = "std_h",
                position = { 0, 1, 0 },
                skills = { { name = "Heal", level = 2 } },
                stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "w",
                owner = "player1",
                guid = "std_w",
                position = { 0, 1, 2 },
                health = 1,
                max_health = 10,
                stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            EffectRegistry.register_unit_skills("h")
        end

        it("APSkills.use_skill: the name rises from the user, purple glow on it, before the heal's number", function()
            healer_and_ally()
            Actions.begin_activation("h")
            local res = nil
            APSkills.use_skill("h", "Heal", { "w" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid ~= false, "PRECONDITION: the skill resolved")
            assert.is_true(State.units.w.health > 1, "PRECONDITION: the heal landed")
            local tx = texts()[1]
            assert.are.equal("HEAL", tx.value, table.concat(values(), ","))
            assert.are.equal("h", tx.key)
            assert.are.same({ "c39bff", "2a1640", 30 }, { tx.hex, tx.edge, tx.size })
            assert.is_true(at(tx, world.std_h))
            assert.is_truthy(values()[2] and values()[2]:match("^%+%d"), "the heal's number after the name")
            local g = glows()[1]
            assert.are.equal("std_h", g.guid)
            assert.are.same({ 0.60, 0.42, 0.80 }, g.col)
            assert.are.equal(1, g.alpha)
            assert.is_nil(g.shape, "a standee glow")
        end)

        it("C.SKILL_GLOW = false: the name only, no glow on the user", function()
            Cues.SKILL_GLOW = false
            healer_and_ally()
            Actions.begin_activation("h")
            APSkills.use_skill("h", "Heal", { "w" }, function() end)
            assert.are.equal("HEAL", values()[1])
            for _, g in ipairs(glows()) do
                assert.are_not.equal("std_h", g.guid, "no glow on the user")
            end
        end)

        it("APSkills.use_skill_from_grant (a granted skill) cues the same", function()
            healer_and_ally()
            fake("std_c", 0, 1, 6)
            State.add_test_unit({
                unit_id = "c",
                owner = "player1",
                guid = "std_c",
                position = { 0, 1, 6 },
                stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            Actions.begin_activation("c")
            local entry = { unit_id = "h", action = "ap_action", ap_budget = 0, consumed = true }
            APSkills.use_skill_from_grant("h", "Heal", { "w" }, entry, function() end)
            assert.are.equal("HEAL", values()[1])
            assert.are.equal("h", texts()[1].key)
        end)

        it("a charge skill (Rushdown through the seat's charge door) cues its name on the charger", function()
            card_unit("N", "player1", { 0, 1, 0 }, "Nar'Tak Bluebane")
            card_unit("E", "player2", { 9, 1, 0 }, "Boneclaw Raider")
            local R = function(uid)
                return Movement.base_radius_of(State.units[uid])
            end
            local dest = { 9 - R("N") - R("E") - 0.3, 1, 0 }
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Engagement.update()
            Phases._action_activate("player1", "N")
            Combat._die_override = 10
            Combat._die_override_persist = true
            State.resolve_decision({ action = "skill", skill_name = "Rushdown" })
            State.resolve_decision({ action = "charge", destination = dest })
            if State.pending_decision and State.pending_decision.type == "action_charge_pick_target" then
                State.resolve_decision({ target_id = "E" })
            end
            local found = nil
            for _, tx in ipairs(texts()) do
                if tx.value == "RUSHDOWN" then
                    found = tx
                end
            end
            assert.is_table(found, table.concat(said, "\n") .. "\n" .. table.concat(values(), ","))
            assert.are.equal("N", found.key)
        end)

        it("plans for the emitters' payload: name upper case; nothing for a gone unit or no name", function()
            fake("std_u", 1, 1, 1)
            State.add_test_unit({ unit_id = "u", owner = "player1", guid = "std_u", position = { 1, 1, 1 } })
            local plan = Cues.plan("on_skill_used", { unit_id = "u", skill_name = "Leap", level = 1, targets = {} })
            assert.are.equal(2, #plan)
            assert.are.equal("text", plan[1].kind)
            assert.are.equal("LEAP", plan[1].text)
            assert.are.equal("glow", plan[2].kind)
            assert.are.same({}, Cues.plan("on_skill_used", { unit_id = "gone", skill_name = "Leap" }))
            assert.are.same({}, Cues.plan("on_skill_used", { unit_id = "u" }))
        end)

        it("silent: switched off, a Lesson, no TTS world", function()
            fake("std_u", 1, 1, 1)
            State.add_test_unit({ unit_id = "u", owner = "player1", guid = "std_u", position = { 1, 1, 1 } })
            local p = { unit_id = "u", skill_name = "Leap", level = 1, targets = {} }
            Cues.set_enabled(false)
            Events.fire("on_skill_used", p)
            assert.are.equal(0, #texts())
            Cues.set_enabled(true)
            _G.Lesson = { on = true }
            Events.fire("on_skill_used", p)
            assert.are.equal(0, #texts())
            _G.Lesson = nil
            Cues._live_in_mock = false
            Events.fire("on_skill_used", p)
            assert.are.equal(0, #texts())
            Cues._live_in_mock = true
            Events.fire("on_skill_used", p)
            assert.are.equal(1, #texts(), "control")
        end)
    end)

    -- =================================================================
    describe("2. a d20 read", function()
        local red, blue

        before_each(function()
            red = fake("die_red", 6, 1.37, -16.5, { name = "Die_20", tint = RED_TINT })
            blue = fake("die_blue", -6, 1.37, 16.5, { name = "Die_20", tint = BLUE_TINT })
            -- a storage source of Red's tint, off the table: never the die
            fake("die_red_src", -151, 1, 0, { name = "Die_20", tint = RED_TINT })
        end)

        it("a die_roll prompt (Combat.roll_die) answered with 14: '14' rises from Red's die", function()
            local got = nil
            Combat.roll_die("player1", function(v)
                got = v
            end, { reason = "attack" })
            assert.are.equal("die_roll", State.pending_decision.type, "PRECONDITION: the prompt")
            State.resolve_decision(14)
            assert.are.equal(14, got)
            assert.are.equal(1, #texts())
            local tx = texts()[1]
            assert.are.equal("14", tx.value)
            assert.are.equal("die:player1", tx.key)
            assert.are.same({ "ffffff", "202020", 37 }, { tx.hex, tx.edge, tx.size })
            assert.is_true(at(tx, red))
            assert.are.equal(0, #glows(), "no glow")
        end)

        it("a forced value (Combat._die_override) rises from the seat's die too", function()
            Combat._die_override = 17
            Combat.roll_die("player2", function() end)
            assert.are.same({ "17" }, values())
            assert.is_true(at(texts()[1], blue))
        end)

        it("the terrain-order roll-off, in setup: each seat's value from its own die", function()
            State.current_phase = "setup"
            local winner = nil
            Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function(w)
                winner = w
            end)
            assert.are.equal("setup_bid_tiebreak_roll", State.pending_decision.type)
            State.resolve_decision(12)
            State.resolve_decision(7)
            assert.are.equal("player1", winner)
            assert.are.same({ "12", "7" }, values())
            assert.is_true(at(texts()[1], red))
            assert.is_true(at(texts()[2], blue))
        end)

        it("a natural 20 and a 1 are plain numbers", function()
            Combat._die_override = 20
            Combat.roll_die("player1", function() end)
            Combat._die_override = 1
            Combat.roll_die("player1", function() end)
            assert.are.same({ "20", "1" }, values())
            assert.are.same({ "ffffff", "ffffff" }, { texts()[1].hex, texts()[2].hex })
            assert.are.equal(0, #glows())
        end)

        it("no die of the seat on the table: the seat's die spot", function()
            red.destruct()
            Combat._die_override = 5
            Combat.roll_die("player1", function() end)
            local p = texts()[1].pos
            assert.are.same({ 5, 1.05, -16.5 }, { p.x, p.y, p.z })
        end)

        it("other decisions are not dice", function()
            State.set_pending_decision({ type = "mulligan", player_key = "player1", callback = function() end })
            State.resolve_decision(3)
            assert.are.equal(0, #texts())
            Cues.die_read({ type = "die_roll", player_key = "player1" }, "skip")
            assert.are.equal(0, #texts(), "a non-number answer")
        end)

        it("silent when switched off; nothing found or spawned with no TTS world", function()
            Cues.set_enabled(false)
            Combat._die_override = 9
            Combat.roll_die("player1", function() end)
            assert.are.equal(0, #texts())
            Cues.set_enabled(true)
            Cues._live_in_mock = false
            local scanned = 0
            _G.getAllObjects = function()
                scanned = scanned + 1
                return {}
            end
            Combat._die_override = 9
            Combat.roll_die("player1", function() end)
            assert.are.equal(0, #texts())
            assert.are.equal(0, scanned, "headless: the table is not even read")
        end)

        it("online with two seated humans: one copy per seat", function()
            State.hot_seat = false
            _G.Player = { Red = { seated = true }, Blue = { seated = true } }
            Combat._die_override = 8
            Combat.roll_die("player2", function() end)
            assert.are.equal(2, #texts()[1].views)
        end)
    end)

    -- =================================================================
    describe("3. a legacy used", function()
        local function effigy(pk)
            State.players[pk].legacy_card = "Effigy of Chaos"
            EffectRegistry.register_legacy(pk, "Effigy of Chaos")
        end

        it("Cursed Resolve's real log line: teal outline round the legacy card, the name from it", function()
            local card = fake(
                "leg_red",
                17,
                0.96,
                -9,
                { type = "Card", card = "Effigy of Chaos", bounds = { size = { x = 2.2, y = 0.02, z = 3.1 } } }
            )
            fake("other", 17, 0.96, -6, { type = "Card", card = "Healing Light" })
            effigy("player1")
            Events.fire("on_card_discarded", { player_key = "player1", card_name = "Healing Light", source = "x" })
            assert.are.equal(2, State.players.player1.echo, "PRECONDITION: Cursed Resolve resolved (0 + 2)")
            assert.are.same({ "CURSED RESOLVE" }, values())
            local tx = texts()[1]
            assert.are.same({ "8ff0c0", "12382a", 30 }, { tx.hex, tx.edge, tx.size })
            assert.are.equal("legacy:player1", tx.key)
            assert.is_true(at(tx, card))
            assert.are.equal(1, #glows())
            local g = glows()[1]
            assert.are.equal("leg_red", g.guid)
            assert.are.equal("card", g.shape)
            assert.are.same({ 0.42, 0.80, 0.60 }, g.col)
            assert.are.equal(1, g.alpha)
            -- drawn as a flat outline on the card, then the card's lines back
            _G.Time.time = 0.3
            Cues._tick()
            assert.is_true(#card.lines == 3, "three outlines on the card")
            for _, l in ipairs(card.lines) do
                assert.is_nil(l.rotation, "flat on the card: no line rotation")
                for _, pt in ipairs(l.points) do
                    assert.is_true(pt[2] > 0, "just above its face")
                end
            end
            _G.Time.time = 1
            Cues._tick()
            assert.are.equal(0, #card.lines, "the card's own lines back")
        end)

        it("the card nearest the seat's legacy slot; the other seat's copy is left alone", function()
            fake("leg_blue", -17, 0.96, 9, { type = "Card", card = "Effigy of Chaos" })
            fake("leg_red", 16.5, 0.96, -9.2, { type = "Card", card = "Effigy of Chaos" })
            -- another card lying right on the slot is not the legacy card
            fake("decoy", 17, 0.96, -9, { type = "Card", card = "Healing Light" })
            effigy("player1")
            Cues.legacy_used("player1", "Cursed Resolve")
            assert.are.equal("leg_red", glows()[1].guid)
        end)

        it("both seats hold the legacy: the seat the line names", function()
            fake("leg_blue", -17, 0.96, 9, { type = "Card", card = "Effigy of Chaos" })
            fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            effigy("player1")
            effigy("player2")
            Cues.legacy_line("Cursed Resolve: " .. GameLog.seat("player2") .. " gains 2 Echo")
            assert.are.equal(1, #glows())
            assert.are.equal("leg_blue", glows()[1].guid)
            assert.are.equal("legacy:player2", texts()[1].key)
        end)

        it("one use writing several lines is one cue; a later use cues again", function()
            fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            effigy("player1")
            Cues.legacy_line("Chaotic Impulse: Red reveals Endless Rage")
            _G.Time.time = 0.5
            Cues.legacy_line("Chaotic Impulse: Endless Rage is discarded")
            assert.are.equal(1, #glows())
            _G.Time.time = 2.5
            Cues.legacy_line("Chaotic Impulse: Red reveals Endless Rage")
            assert.are.equal(2, #glows())
        end)

        it("nothing for a line naming no legacy ability, or with the card not on the table", function()
            fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            effigy("player1")
            Cues.legacy_line("Relentless: Raider lost it with 3 damage")
            Cues.legacy_line("no prefix here")
            assert.are.equal(0, #glows())
            world.leg_red.destruct()
            Cues.legacy_line("Cursed Resolve: Red gains 2 Echo")
            assert.are.equal(0, #glows())
            assert.are.equal(0, #texts())
        end)

        it("silent when switched off or in a Lesson", function()
            fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            effigy("player1")
            Cues.set_enabled(false)
            Cues.legacy_used("player1", "Cursed Resolve")
            Cues.set_enabled(true)
            _G.Lesson = { on = true }
            Cues.legacy_used("player1", "Cursed Resolve")
            _G.Lesson = nil
            assert.are.equal(0, #glows())
            Cues.legacy_used("player1", "Cursed Resolve")
            assert.are.equal(1, #glows(), "control")
        end)

        it("stop_all mid-glow gives the card its own lines back", function()
            local card = fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            card.lines = { { points = { { 0, 0, 0 }, { 1, 0, 0 } } } }
            effigy("player1")
            Cues.legacy_used("player1", "Cursed Resolve")
            _G.Time.time = 0.2
            Cues._tick()
            assert.is_true(#card.lines > 1)
            Cues.stop_all()
            assert.are.equal(1, #card.lines)
        end)

        it("the unlogged legacies call the cue at their use (Essence Burst, Andravon's, Divine Retribution)", function()
            local src = read("lua/effects/legacies.lua")
            for _, name in ipairs({ "Essence Burst", "Andravon's Protection", "Divine Retribution" }) do
                assert.is_truthy(
                    src:find('pcall(Cues.legacy_used, player_key, "' .. name .. '")', 1, true),
                    name .. " calls Cues.legacy_used"
                )
            end
            local glog_body = src:match("local function glog%(text%)(.-)\nend")
            assert.is_truthy(glog_body and glog_body:find("pcall(Cues.legacy_line, text)", 1, true), "the log seam")
        end)
    end)

    -- =================================================================
    describe("4. the bid reveal", function()
        local function bid_card(pk, x, z)
            local o = fake("bid_" .. pk, x, 1, z, { type = "Card" })
            Bridge._bid_card_objects[pk] = o
            return o
        end

        it("a contest: each card's printed echo cost rises from it (setup bid, in setup)", function()
            State.current_phase = "setup"
            local c1, c2 = bid_card("player1", 3, -4), bid_card("player2", -3, 4)
            Bidding._reveal_and_pause({
                { player_key = "player1", card_name = "Endless Rage" },
                { player_key = "player2", card_name = "Healing Light" },
            }, nil, function() end)
            local want1 = tostring(Config.printed_echo_cost("Endless Rage"))
            local want2 = tostring(Config.printed_echo_cost("Healing Light"))
            assert.are.same({ want1, want2 }, values())
            assert.are.same({ "ffd24a", "4a3200", 37 }, { texts()[1].hex, texts()[1].edge, texts()[1].size })
            assert.is_true(at(texts()[1], c1))
            assert.is_true(at(texts()[2], c2))
            assert.are.same({ "bid:player1", "bid:player2" }, { texts()[1].key, texts()[2].key })
        end)

        it("a forfeit: only the one card that was bid", function()
            bid_card("player2", -3, 4)
            Bidding._reveal_and_pause({ { player_key = "player2", card_name = "Endless Rage" } }, nil, function() end)
            assert.are.equal(1, #texts())
            assert.are.equal("bid:player2", texts()[1].key)
        end)

        it("a printed X bids as 0", function()
            bid_card("player1", 3, -4)
            Bidding._reveal_and_pause(
                { { player_key = "player1", card_name = "Liastrum Decimation" } },
                nil,
                function() end
            )
            assert.are.same({ "0" }, values())
        end)

        it("a seat whose card is not on the table shows nothing; switched off shows nothing", function()
            bid_card("player1", 3, -4)
            Bidding._reveal_and_pause({
                { player_key = "player1", card_name = "Endless Rage" },
                { player_key = "player2", card_name = "Healing Light" },
            }, nil, function() end)
            assert.are.same({ "bid:player1" }, { texts()[1].key })
            assert.are.equal(1, #texts())
            Cues._reset()
            Cues._live_in_mock = true
            Cues.set_enabled(false)
            Bidding._reveal_and_pause({ { player_key = "player1", card_name = "Endless Rage" } }, nil, function() end)
            assert.are.equal(0, #texts())
        end)
    end)

    -- =================================================================
    describe("all four", function()
        it("never write State", function()
            fake("leg_red", 17, 0.96, -9, { type = "Card", card = "Effigy of Chaos" })
            fake("die_red", 6, 1.37, -16.5, { name = "Die_20", tint = RED_TINT })
            fake("std_u", 1, 1, 1)
            State.add_test_unit({ unit_id = "u", owner = "player1", guid = "std_u", position = { 1, 1, 1 } })
            State.players.player1.legacy_card = "Effigy of Chaos"
            State._legacy_effects = { player1 = { "Effigy of Chaos" } }
            Bridge._bid_card_objects = { player1 = fake("bid", 3, 1, -4, { type = "Card" }) }
            Events.off(GameLog.SOURCE) -- the game log's own line is State's (game_log); only the cues are judged here
            local before = state_copy()
            Events.fire("on_skill_used", { unit_id = "u", skill_name = "Leap", level = 1, targets = {} })
            Cues.die_read({ type = "die_roll", player_key = "player1" }, 11)
            Cues.die_value("player1", 4)
            Cues.legacy_line("Cursed Resolve: Red gains 2 Echo")
            Cues.bids_revealed({ { player_key = "player1", card_name = "Endless Rage" } })
            assert.are.equal(5, #texts(), table.concat(values(), ","))
            local after = state_copy()
            for k, v in pairs(before) do
                assert.are.same(v, after[k], "State." .. tostring(k))
            end
            for k in pairs(after) do
                assert.is_true(before[k] ~= nil, "new State." .. tostring(k))
            end
        end)

        it("never throw: bad payloads and a throwing table", function()
            _G.getAllObjects = function()
                error("boom")
            end
            assert.has_no.errors(function()
                Cues.die_read(nil, nil)
                Cues.die_read({ type = "die_roll", player_key = "player1" }, 3)
                Cues.die_value(nil, nil)
                Cues.legacy_line(nil)
                Cues.legacy_used("player1", "Cursed Resolve")
                Cues.bids_revealed({ "junk", { player_key = 3 } })
                Cues.bids_revealed(nil)
            end)
        end)

        it("the glow colours are the panels' outlines in ui.lua (engineSkills, engineLegacies)", function()
            local xml = UI_Engine.get_xml()
            local function outline(id)
                local s = xml:find('id="' .. id .. '"', 1, true)
                local tag = xml:sub(s, xml:find(">", s, true))
                return tag:match('outline="#(%x%x%x%x%x%x)"')
            end
            local function hex(col)
                return string.format(
                    "%02x%02x%02x",
                    math.floor(col[1] * 255 + 0.5),
                    math.floor(col[2] * 255 + 0.5),
                    math.floor(col[3] * 255 + 0.5)
                )
            end
            -- the constants are 2-decimal: within one step of each channel
            for id, col in pairs({ engineSkills = Cues.SKILL, engineLegacies = Cues.LEGACY }) do
                local want = outline(id)
                assert.is_string(want, id)
                local got = hex(col)
                for i = 1, 5, 2 do
                    local a, b = tonumber(want:sub(i, i + 1), 16), tonumber(got:sub(i, i + 1), 16)
                    assert.is_true(math.abs(a - b) <= 1, id .. ": " .. want .. " vs " .. got)
                end
            end
            assert.is_true(Cues.SKILL_GLOW, "the default draws the skill glow")
        end)

        it(
            "C.silent has no phase clause: setup is not silent (the terrain-order roll and the setup bid cue)",
            function()
                State.current_phase = "setup"
                assert.is_false(Cues.silent())
            end
        )
    end)
end)
