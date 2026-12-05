-- S187 fix round (review m1): the agent seat's option list with the S187 keys on is a superset of the one with
-- them off -- the S177 ruling and S186's requirement 3 (spec/s177_agent_options_spec.lua) extended to S187. Its own
-- file: the seed-7 game's unit ids run on across the games one file plays, and the case the drift review measured
-- (decision 3 of the game played with the S187 keys ON: the Armored Revenant's move to 14.0,4.5 lost) is the one
-- this file's first three games reach. The helpers are s177_agent_options_spec.lua's.
local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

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
    -- S192: on the S192 setup's board (hard seats place by SetupEval) the form-up's slot took moves away -- decision 2
    -- (the Valcarist Priest's step to -5.0,-5.3: PP.joint_refusal's "closing step it likely dies at" at the pulled
    -- slot) and decisions 7 and 8 (Andravos's post walk: its slot a "hold", no idle goal). The agent's list adds the
    -- form-up-off moves behind End (Bot.s187_shadow_moves); reading them changes nothing the bot plays.
    -- S193: the sub-cell path fallback routes Thundersteps' round-1 move (10.37,7.64 -> 3.92,4.18) the lattice
    -- refused, so the game runs differently from round 1 and the Priest's case is gone; on this board the first
    -- decision whose form-up refuses a move is 26 (round 3, a Knight of Astaris: -3.07,-11.38 and -2.78,-12.66).
    it("S192: the form-up-off moves are read without a trace (decision 26)", function()
        local ON = {}
        for _, k in ipairs(Bot.S177_KEYS) do
            ON[k] = true
        end
        for _, k in ipairs(Bot.S186_KEYS) do
            ON[k] = true
        end
        local PLAY = {}
        for k in pairs(ON) do
            PLAY[k] = true
        end
        for _, k in ipairs(Bot.S187_KEYS) do
            PLAY[k] = true
        end
        local count, last = 0, nil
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
                    and x.type == "action_choose_action"
                    and (State.round or 1) >= 2
                then
                    if x ~= last then
                        last = x
                        count = count + 1
                    end
                    return count == 26
                end
                return false
            end,
        })
        local d = State.pending_decision
        assert(d and d.type == "action_choose_action", "the game reached no action decision")
        Bot.TUNE_OFF.player1 = ON
        local function moves_of(list)
            local out = {}
            for _, a in ipairs(list) do
                local v = type(a) == "table" and a.value or nil
                if type(v) == "table" and v.action == "move" then
                    out[#out + 1] = string.format("%.2f,%.2f", v.destination[1], v.destination[3])
                end
            end
            return table.concat(out, " ")
        end
        Bot.eval_reset()
        local before = ser(Bot.decision_answers(d))
        local pp_before = ser({
            close = Bot._PP.close_mem,
            block = Bot._PP.block_mem,
            joint = Bot._PP.joint_mem,
            s187 = Bot._PP.s187_mem,
            dir = Bot._PP.plan_dir,
            walk_goals = Bot._walk_goals,
            level_hits = Bot._level_hits,
        })
        local shadow = Bot.s187_shadow_moves(d)
        assert.are.equal(ON, Bot.TUNE_OFF.player1, "the seat's TUNE_OFF table is put back, not replaced")
        assert.is_nil(ON.formup, "the seat's TUNE_OFF table is never written")
        assert.are.equal(
            pp_before,
            ser({
                close = Bot._PP.close_mem,
                block = Bot._PP.block_mem,
                joint = Bot._PP.joint_mem,
                s187 = Bot._PP.s187_mem,
                dir = Bot._PP.plan_dir,
                walk_goals = Bot._walk_goals,
                level_hits = Bot._level_hits,
            }),
            "the bot's own memory is put back"
        )
        Bot.eval_reset()
        assert.are.equal(before, ser(Bot.decision_answers(d)), "the bot's own answers are unchanged")
        -- the form-up-off step the form-up refuses is in the shadow, not in the bot's own list
        assert.is_falsy(moves_of(Bot.decision_answers(d)):find("-3.07,-11.38", 1, true))
        assert.is_truthy(moves_of(shadow):find("-3.07,-11.38", 1, true), moves_of(shadow))
        for _, a in ipairs(shadow) do
            assert.is_true(a.after_end)
        end
        -- with the form-up off there is nothing to add
        local off = {}
        for k in pairs(ON) do
            off[k] = true
        end
        off.formup = true
        Bot.TUNE_OFF.player1 = off
        assert.are.same({}, Bot.s187_shadow_moves(d))
    end)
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
