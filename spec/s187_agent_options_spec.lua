-- S187 fix round (review m1): the agent seat's option list with the S187 keys on is a superset of the one with
-- them off -- the S177 ruling and S186's requirement 3 (spec/s177_agent_options_spec.lua) extended to S187. Its own
-- file: the seed-7 game's unit ids run on across the games one file plays, and the case the drift review measured
-- (decision 3 of the game played with the S187 keys ON: the Armored Revenant's move to 14.0,4.5 lost) is the one
-- this file's first three games reach. The helpers are s177_agent_options_spec.lua's.
-- The S192 shadow case is a constructed board (spec/fixtures/s187_boards.lua via spec/helpers/s187_board.lua,
-- s187_formup_spec.lua's), not a decision of the seeded game: that pin moved with every change to the game's course.
local L = dofile("spec/helpers/s187_board.lua")
local Game = L.Game

local function ser(v, seen, depth)
    depth = depth or 0
    local t = type(v)
    if t == "number" then
        return string.format("%.4g", v)
    elseif t == "string" then
        return string.format("%q", v)
    elseif t ~= "table" then
        return tostring(t == "function" and "fn" or v)
    end
    if depth > 8 then
        return "{...}"
    end
    seen = seen or {}
    if seen[v] then
        return "<cycle>"
    end
    seen[v] = true
    local keys = {}
    for k in pairs(v) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do
        if type(v[k]) ~= "function" then
            parts[#parts + 1] = tostring(k) .. "=" .. ser(v[k], seen, depth + 1)
        end
    end
    seen[v] = nil
    return "{" .. table.concat(parts, ",") .. "}"
end

---An option's identity for the comparison: its kind and its target code ("" when it names none); a MOVE by
---where it goes -- "toward <code>" (a unit or a husk the label names), else "point" (a plain "move" to a point
---or "move X,Z", any point) -- so a directed move the agent had cannot vanish behind another move.
local function ident(o)
    if o.kind == "move" then
        local toward = tostring(o.label or ""):match("^move toward ([%w_]+)")
        return "move|" .. (toward and ("toward " .. toward) or "point")
    end
    return tostring(o.kind) .. "|" .. tostring(o.target or "")
end

-- S192: the form-up moves the slot every slot reader reads (PP.joint_refusal's "closing step it likely dies at",
-- the idle unit's post, the reposition), so a move the old slot let through can vanish with it. The agent's list
-- adds the form-up-off moves behind End (Bot.s187_shadow_moves); reading them changes nothing the bot plays.
-- Board: s187_formup_spec.lua's R5 Berserker #10 (formed up where it stands -- its slot a "hold" at its own spot;
-- with the key off it walks back). The S177 and S186 keys are off, as the agent seat reads them.
describe("S192: the form-up-off moves are read without a trace (R5 Berserker #10, constructed)", function()
    after_each(function()
        L.teardown()
    end)
    local X = L.FX.ids
    local function keys_off()
        local off = {}
        for _, k in ipairs(Bot.S177_KEYS) do
            off[#off + 1] = k
        end
        for _, k in ipairs(Bot.S186_KEYS) do
            off[#off + 1] = k
        end
        return off
    end
    ---The R5 board with Berserker #10's action menu pending (its Relentless Surge prompt, if any, answered as the
    ---bot answers it).
    local function menu()
        L.board("R5_berserker10", { off = keys_off() })
        Phases._prompt_activate("player1")
        local d = State.pending_decision
        assert(d and d.type == "action_select_unit", "fixture: no unit picker")
        State.resolve_decision({ unit_id = X.BERS10 })
        for _ = 1, 10 do
            d = State.pending_decision
            if not d or d.type == "action_choose_action" then
                break
            end
            local a = Bot.decision_answers(d)[1]
            State.resolve_decision(a and a.value ~= Bot.NIL and a.value or nil)
        end
        d = State.pending_decision
        assert(d and d.type == "action_choose_action", "fixture: no action menu")
        assert.are.equal(X.BERS10, d.context and d.context.unit_id, "fixture: the Berserker's menu")
        return d
    end
    local function moves_of(list)
        local out = {}
        for _, a in ipairs(list) do
            local v = type(a) == "table" and a.value or nil
            if type(v) == "table" and v.action == "move" then
                out[string.format("%.2f,%.2f", v.destination[1], v.destination[3])] = v.destination
            end
        end
        return out
    end
    ---Every data field of PP and every private (`_`) data field of Bot -- the state the shadow promises to put back.
    local function memory()
        local m = { pp = {}, bot = {} }
        for k, v in pairs(Bot._PP) do
            if type(v) ~= "function" then
                m.pp[k] = v
            end
        end
        for k, v in pairs(Bot) do
            if type(v) ~= "function" and type(k) == "string" and k:sub(1, 1) == "_" and k ~= "_PP" then
                m.bot[k] = v
            end
        end
        return ser(m)
    end

    it("the shadow holds a walk-back move the form-up's hold takes away; the bot's state is untouched", function()
        local d = menu()
        local ON = Bot.TUNE_OFF.player1
        assert.is_nil(ON.formup, "fixture: the form-up is on")
        local kind = Bot._H.scope(function()
            return select(2, Bot._PP.s187_slot(X.BERS10))
        end)
        assert.are.equal("hold", kind, "fixture: the Berserker's slot is a form-up hold")
        local on_seat_before = ser(ON)
        Bot.eval_reset()
        local before = ser(Bot.decision_answers(d))
        local mem_before = memory()
        local shadow = Bot.s187_shadow_moves(d)
        assert.are.equal(ON, Bot.TUNE_OFF.player1, "the seat's TUNE_OFF table is put back, not replaced")
        assert.are.equal(on_seat_before, ser(ON), "the seat's TUNE_OFF table is never written")
        assert.are.equal(mem_before, memory(), "the bot's own memory is put back")
        Bot.eval_reset()
        assert.are.equal(before, ser(Bot.decision_answers(d)), "the bot's own answers are unchanged")
        -- the lost moves: in the shadow, not in the bot's own list -- and among them a walk back, away from
        -- the enemy (the key-off play this hold replaces: s187_formup_spec "R5 Berserker")
        local own = moves_of(Bot.decision_answers(d))
        local here = L.nearest_enemy(X.BERS10)
        local lost, back = {}, false
        for k, p in pairs(moves_of(shadow)) do
            if not own[k] then
                lost[#lost + 1] = k
                local u = State.units[X.BERS10]
                local was = u.position
                u.position = { p[1], was[2], p[3] }
                local there = L.nearest_enemy(X.BERS10)
                u.position = was
                back = back or there > here + 2
            end
        end
        table.sort(lost)
        assert.is_true(#lost > 0, "no move of the shadow is missing from the bot's own list")
        assert.is_true(back, "no lost move walks back: " .. table.concat(lost, " "))
        for _, a in ipairs(shadow) do
            assert.is_true(a.after_end)
            assert.are.equal("move", a.label)
        end
    end)

    -- (on this board the key-off read leaves PP's data as it found it, so the put-back of PP is measured with a
    -- list source that writes: AgentView passes its own source the same way)
    it("whatever the read writes into PP or Bot's private fields is put back; the read sees the form-up off", function()
        local d = menu()
        local PP = Bot._PP
        Bot.eval_reset()
        local mem_before = memory()
        local saw_formup = nil
        local joint = PP.joint_mem
        local shadow = Bot.s187_shadow_moves(d, function(x)
            saw_formup = Bot.tuned("player1", "formup")
            PP.joint_mem.s192_probe = true
            PP.s192_probe = { 1 }
            PP.joint_mem = { replaced = true }
            Bot._s192_probe = true
            Bot._walk_goals = { replaced = true }
            return Bot.decision_answers(x)
        end)
        assert.is_false(saw_formup, "the list is read with the form-up off")
        assert.are.equal(joint, PP.joint_mem, "a replaced PP table is put back")
        assert.is_nil(joint.s192_probe, "a key written into a PP table is taken out")
        assert.is_nil(PP.s192_probe, "a new PP field is taken out")
        assert.is_nil(Bot._s192_probe, "a new private Bot field is taken out")
        assert.are.equal(mem_before, memory(), "the bot's own memory is put back")
        assert.is_true(#shadow > 0)
    end)

    it("with the form-up off there is nothing to add", function()
        local d = menu()
        Bot.TUNE_OFF.player1.formup = true
        assert.are.same({}, Bot.s187_shadow_moves(d))
    end)
end)

-- S187 fix round (review m1, the S177 ruling and S186's requirement 3 extended): the S187 keys add to the agent
-- seat's options, never take one away (the agent's seat is paired at level `hard`, so every S187 key runs in its
-- option list), and leave the view text unchanged. Two games: the eight decisions above (played with the S177,
-- S186 and S187 keys off), and the first eight from round 2 of the same seed played with the S187 keys ON (the
-- drift review measured a move destination of the Armored Revenant lost there). The S177 and S186 keys are off in
-- both readings; the move destinations are compared as S186's fix round does.
describe("S187: the agent seat's options with the S187 keys on are a superset", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        Bot.TUNE_OFF.player1 = nil
        Bot.TUNE_OFF.player2 = nil
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)
    local function dests(list)
        local out = {}
        for _, o in ipairs(list) do
            if o.kind == "move" and tonumber(o.x) and tonumber(o.z) then
                out[string.format("%.1f,%.1f", math.floor(o.x * 2 + 0.5) / 2, math.floor(o.z * 2 + 0.5) / 2)] = true
            end
        end
        return out
    end
    for _, played_on in ipairs({ true, false }) do
        for n = 1, 8 do
            it((played_on and "played with S187 on, " or "") .. "decision " .. n, function()
                local OFF, ON = {}, {}
                for _, k in ipairs(Bot.S177_KEYS) do
                    OFF[k], ON[k] = true, true
                end
                for _, k in ipairs(Bot.S186_KEYS) do
                    OFF[k], ON[k] = true, true
                end
                for _, k in ipairs(Bot.S187_KEYS) do
                    OFF[k] = true
                end
                local count, last = 0, nil
                local PLAY = played_on and ON or OFF
                Game.play_one({
                    seed = 7,
                    p1 = { seeker = "sigrith", level = "hard", off = PLAY },
                    p2 = { seeker = "thundersteps", level = "hard", off = PLAY },
                    max_rounds = 5,
                    freeze = function()
                        local x = State.pending_decision
                        if
                            x ~= nil
                            and x.player_key == "player1"
                            and (x.type == "action_choose_action" or x.type == "deploy_place")
                            and (State.round or 1) >= 2
                        then
                            if x ~= last then
                                last = x
                                count = count + 1
                            end
                            return count == n
                        end
                        return false
                    end,
                })
                local d = State.pending_decision
                assert(d, "the game reached no decision " .. n)
                rawset(_G, "GAME_REF", Game)
                rawset(_G, "C", {
                    me = "player1",
                    log = {},
                    offered = function(_, list)
                        return list
                    end,
                })
                local got = {}
                for _, mode in ipairs({ "off", "on" }) do
                    Bot.TUNE_OFF.player1 = (mode == "off") and OFF or ON
                    Bot.eval_reset()
                    local AB = dofile("scripts/agent_bridge/bridge.lua")
                    local okv, v = pcall(AB.view, nil, false)
                    local oko, o = pcall(AB.options, { pk = "player1", decision = d })
                    assert(okv, tostring(v))
                    assert(oko, tostring(o))
                    got[mode] = { view = ser(v), options = o }
                end
                assert.are.equal(got.off.view, got.on.view, "the view text differs")
                local on = {}
                for _, o in ipairs(got.on.options) do
                    on[ident(o)] = true
                end
                for _, o in ipairs(got.off.options) do
                    assert.is_true(on[ident(o)] == true, "offered with the S187 keys off, not on: " .. ident(o))
                end
                local d_on = dests(got.on.options)
                for k in pairs(dests(got.off.options)) do
                    assert.is_true(d_on[k] == true, "a move offered with the S187 keys off, not on: " .. k)
                end
            end)
        end
    end
end)
