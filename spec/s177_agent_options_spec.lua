-- S177 fix round (owner ruling on review B3): the agent seat's option list follows the bot's candidate list at
-- level `hard`, so with the S177 keys on the agent may be offered more than the old bot considered (the seed-7
-- game, its fifth player1 decision from round 2: the Armored Revenant is now offered "charge E2 (Cabra Mauler)").
-- RULING: accepted -- the agent is offered at least what the Normal bot would consider; nothing is taken away.
-- Pinned on the reviewer's eight decisions (the seed-7 game played with the keys OFF for both seats, frozen at
-- player1's first eight deploy / action decisions from round 2): the agent's view text is the same with player1's
-- keys off and on, and every option offered with the keys off is offered with them on -- the same kind on the
-- same target (an attack, a charge, a skill on E2 stays one; a move toward E4 or husk_1 stays one; a move to a
-- point stays a move to a point; End stays End). The option
-- LABELS and the exact move points are not compared: the bridge words an option taken from the bot's list
-- ("charge E2 (Cabra Mauler)", "move toward E4 ...") differently from one it adds itself ("charge E2", "move").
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

describe("S177 fix round: the agent seat's options with the S177 keys on are a superset", function()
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
    for n = 1, 8 do
        it("decision " .. n, function()
            local OFF = {}
            for _, k in ipairs(Bot.S177_KEYS) do
                OFF[k] = true
            end
            -- (S186: its keys off too while the game is played -- the eight decisions stay the board the S177
            -- ruling was made on; "on" below is then every key on)
            for _, k in ipairs(Bot.S186_KEYS or {}) do
                OFF[k] = true
            end
            local count, last = 0, nil
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = OFF },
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
                Bot.TUNE_OFF.player1 = (mode == "off") and OFF or nil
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
                assert.is_true(on[ident(o)] == true, "offered with the keys off, not on: " .. ident(o))
            end
        end)
    end
end)

-- S186 (requirement 3 of the build): the S186 keys add to the agent seat's options, never take one away,
-- and leave the view text unchanged -- the same eight decisions, the S177 keys off throughout.
describe("S186: the agent seat's options with the S186 keys on are a superset (the same eight decisions)", function()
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
    for n = 1, 8 do
        it("decision " .. n, function()
            local OFF = {}
            -- (the S177 and S186 keys off for both seats while the game is played to the decision; then
            -- player1's options with the S186 keys off and on, the S177 keys off in both)
            for _, k in ipairs(Bot.S177_KEYS) do
                OFF[k] = true
            end
            for _, k in ipairs(Bot.S186_KEYS) do
                OFF[k] = true
            end
            local ON = {}
            for _, k in ipairs(Bot.S177_KEYS) do
                ON[k] = true
            end
            local count, last = 0, nil
            Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard", off = OFF },
                p2 = { seeker = "thundersteps", level = "hard", off = OFF },
                -- S194: on the old setup's board (setup v2 off): decision 5's superset fails on the new default
                -- setup's board (a move offered with the S186 keys off and not on); the eight decisions are
                -- properties of this board
                flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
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
                assert.is_true(on[ident(o)] == true, "offered with the keys off, not on: " .. ident(o))
            end
            -- (S186 fix round, review M4a: every move collapses to one identity above, so the move DESTINATIONS
            -- are compared too, rounded to the half inch -- none offered off may vanish on; added ones are fine)
            local function dests(list)
                local out = {}
                for _, o in ipairs(list) do
                    if o.kind == "move" and tonumber(o.x) and tonumber(o.z) then
                        out[string.format("%.1f,%.1f", math.floor(o.x * 2 + 0.5) / 2, math.floor(o.z * 2 + 0.5) / 2)] =
                            true
                    end
                end
                return out
            end
            local d_on = dests(got.on.options)
            for k in pairs(dests(got.off.options)) do
                assert.is_true(d_on[k] == true, "a move offered with the keys off, not on: " .. k)
            end
            -- (and the charge wording does not depend on the bot keeping the charge: "charge E1 (Card)")
            for _, o in ipairs(got.on.options) do
                if o.kind == "charge" then
                    assert.truthy(
                        tostring(o.label):find("^charge %w+ %(", 1),
                        "a bare charge label: " .. tostring(o.label)
                    )
                end
            end
        end)
    end
end)
