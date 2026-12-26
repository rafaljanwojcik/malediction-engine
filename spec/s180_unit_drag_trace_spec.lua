-- S180: the bot / remote-agent / auto-resolver paths of Dimension Breach and
-- Mind Harvest are BYTE-IDENTICAL to the code before S180. Each case drives
-- the cast and records everything the change could touch -- the decision type,
-- seat and context (the agent's text and the bot's answer read it), the
-- holder, the mode, every spawn / destroy, every setPosition /
-- setPositionSmooth / GMNotes write on the tray models, every vector-line push
-- and every chat line -- and compares it with the trace the pre-S180 tree
-- recorded (GOLDEN below; recorded by running this file in an unchanged copy
-- with S180_TRACE_WRITE=<dir>, which writes the traces instead of comparing).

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
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.legacies")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

-- S321 (owner ruling 2026-12-26): Mind Harvest now deploys by the normal deploy rules (Spells.mind_harvest_point_ok,
-- covered in spec/s321_triage8_engine_spec.lua). This file is about the drag / claim / answer paths, whose points sit
-- in no deploy zone, so the pre-ruling check (on the battlefield, no obstacle) stands in for the rule here.
local real_mh_point_ok
before_each(function()
    _tts_mock.snapshot()
    real_mh_point_ok = Spells.mind_harvest_point_ok
    Spells.mind_harvest_point_ok = function(_pk, _card, dest)
        local r = Spells._unclaimed_base_radius()
        if not Movement.base_in_bounds(dest, r) then
            return false, "Mind Harvest: that point is not fully on the battlefield"
        end
        local obstacle = Movement.base_obstacle_reason(dest, r)
        if obstacle then
            return false, "Mind Harvest: that point " .. obstacle
        end
        return true
    end
end)

after_each(function()
    Spells.mind_harvest_point_ok = real_mh_point_ok
    _tts_mock.restore()
end)

local WRITE = os.getenv("S180_TRACE_WRITE")

local function dump(v, depth)
    depth = depth or 0
    if type(v) ~= "table" then
        if type(v) == "function" then
            return "<fn>"
        end
        if type(v) == "number" then
            return string.format("%.4f", v)
        end
        return tostring(v)
    end
    if depth > 3 then
        return "<deep>"
    end
    local keys = {}
    for k in pairs(v) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do
        local val = v[k]
        if type(val) == "table" and val._trace_name then
            parts[#parts + 1] = tostring(k) .. "=<" .. val._trace_name .. ">"
        else
            parts[#parts + 1] = tostring(k) .. "=" .. dump(val, depth + 1)
        end
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

describe("S180 trace: the bot / agent / scripted paths are unchanged", function()
    local said, world, by_guid, lines_log, events

    local function place(guid, name, pos, notes)
        local rec = { pos = { pos[1], pos[2], pos[3] }, notes = notes }
        local function xyz(p)
            return dump({ p.x or p[1], p.y or p[2], p.z or p[3] })
        end
        local o = _tts_mock.make_object({
            guid = guid,
            type = "Generic",
            getName = function()
                return name
            end,
            setName = function() end,
            setColorTint = function() end,
            getGMNotes = function()
                return rec.notes or ""
            end,
            setGMNotes = function(n)
                events[#events + 1] = guid .. " notes " .. tostring(n)
                rec.notes = n
            end,
            getPosition = function()
                return { x = rec.pos[1], y = rec.pos[2], z = rec.pos[3] }
            end,
            setPosition = function(p)
                events[#events + 1] = guid .. " set " .. xyz(p)
                rec.pos = { p.x or p[1], p.y or p[2], p.z or p[3] }
            end,
            setPositionSmooth = function(p)
                events[#events + 1] = guid .. " smooth " .. xyz(p)
                rec.pos = { p.x or p[1], p.y or p[2], p.z or p[3] }
            end,
            setRotation = function(r)
                events[#events + 1] = guid .. " rot " .. dump(r)
            end,
            setLock = function() end,
            isSmoothMoving = function()
                return false
            end,
        })
        o._trace_name = guid
        table.insert(world, o)
        by_guid[guid] = o
        return o
    end

    before_each(function()
        State.init()
        State.current_phase = "action"
        State.round = 1
        State.players.player1.echo = 30
        State.players.player2.echo = 30
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Terrain.reset()
        Placement.reset()
        State.placement.stage = "done"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said, world, by_guid, lines_log, events = {}, {}, {}, {}, {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getAllObjects = function()
            return world
        end
        _G.getObjectFromGUID = function(g)
            return by_guid[g]
        end
        local n_spawn = 0
        _G.spawnObject = function(params)
            n_spawn = n_spawn + 1
            events[#events + 1] = "spawn " .. dump(params)
            return place("marker_" .. n_spawn, "Marker", { 0, 1, 0 })
        end
        _G.destroyObject = function(o)
            events[#events + 1] = "destroy " .. tostring(o and o._trace_name)
        end
        _G.Global.setVectorLines = function(lines)
            table.insert(lines_log, dump(lines))
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge.take_card_to_deployed_area = function(_, _, _, cb)
            cb(false)
        end
        Bridge._base_radius_cache = {}
        Bridge._reinforcement_ring = nil
        Bridge.STANDEE_CLAIM_FLIGHT_S = 1.0
        State.add_test_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("caster")
        local function note(x, z)
            return string.format("origin:%.3f,%.3f,%.3f", x, 1.1, z)
        end
        place("rev_1", "Armored Revenant", { 16.5, 1.1, -17 }, note(16.5, -17))
        place("rev_2", "Armored Revenant 2", { 19, 1.1, -17 }, note(19, -17))
        place("rev_p2", "Armored Revenant", { -16.5, 1.1, 17 }, note(-16.5, 17))
        place("rev_p2b", "Armored Revenant 2", { -19, 1.1, 17 }, note(-19, 17))
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State.bot_players = {}
        State.remote_players = {}
    end)

    local function run(spell, mode)
        local seat = (spell == "Mind Harvest") and "player2" or "player1"
        local out = {}
        if mode == "bot" or mode == "remote" then
            State.bot_players = { [seat] = true }
        end
        if mode == "remote" then
            State.remote_players = { [seat] = true }
        end
        local seen = nil
        if mode == "auto" then
            State._decision_auto_resolver = function(d)
                if d.type == "action_select_spell_slot_position" then
                    seen = "pk=" .. tostring(d.player_key) .. " ctx=" .. dump(d.context)
                    return { destination = { 5, 1, 5 } }
                end
                if d.type == "action_select_spell_slot_card_name" then
                    return { card_name = "Armored Revenant" }
                end
                return nil
            end
        end
        if spell == "Dimension Breach" then
            State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }
        else
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "Armored Revenant", "Twin Flames" }
        end
        Phases._action_spell("player1", spell, nil)
        if State.pending_decision and State.pending_decision.type == "action_select_spell_slot_card_name" then
            State.resolve_decision({ card_name = "Armored Revenant" })
        end
        local d = State.pending_decision
        if d and d.type == "action_select_spell_slot_position" then
            out[#out + 1] = "type=" .. d.type .. " pk=" .. tostring(d.player_key)
            out[#out + 1] = "ctx=" .. dump(d.context)
            out[#out + 1] = "holder=" .. dump(Phases._pending_position_spell)
            out[#out + 1] = "mode=" .. tostring(Phases._action_mode)
            State.resolve_decision({ destination = { 5, 1, 5 } })
        else
            out[#out + 1] = "auto " .. tostring(seen)
        end
        for _, u in pairs(State.units) do
            if u.card_name == "Armored Revenant" then
                out[#out + 1] = "deployed guid="
                    .. tostring(u.guid)
                    .. " owner="
                    .. tostring(u.owner)
                    .. " pos="
                    .. dump(u.position)
                    .. " exhausted="
                    .. tostring(u.exhausted)
            end
        end
        out[#out + 1] = "echo p1=" .. State.players.player1.echo .. " p2=" .. State.players.player2.echo
        for _, e in ipairs(events) do
            out[#out + 1] = e
        end
        out[#out + 1] = "lines " .. #lines_log
        for _, l in ipairs(lines_log) do
            out[#out + 1] = l
        end
        out[#out + 1] = "said " .. table.concat(said, " || ")
        return table.concat(out, "\n")
    end

    local GOLDEN = dofile("spec/fixtures/s180_unit_drag_traces.lua")

    for _, spell in ipairs({ "Dimension Breach", "Mind Harvest" }) do
        for _, mode in ipairs({ "bot", "remote", "auto" }) do
            local key = spell .. " / " .. mode
            it(key, function()
                local trace = run(spell, mode)
                if WRITE then
                    local f = io.open(WRITE .. "/" .. spell:gsub(" ", "_") .. "_" .. mode .. ".txt", "w")
                    f:write(trace)
                    f:close()
                    return
                end
                assert.is_not_nil(GOLDEN[key], "no golden trace for " .. key)
                assert.are.equal(GOLDEN[key], trace)
            end)
        end
    end
end)
