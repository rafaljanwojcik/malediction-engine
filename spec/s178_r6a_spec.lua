-- luacheck: ignore
-- REVIEW6A (hidden information / trust): repros. Each asserts the SAFE outcome: red = finding.
-- (S178 round 6, ported from ..\mirror_review6_a\spec\zz_rev6a_spec.lua. Amended, said loudly: Z1, Z1b and Z2
-- asserted the bad recipe was ACCEPTED before showing its harm; a fix that refuses it is the safe outcome too, so the
-- ported examples take either: refused, or accepted and harmless. Each also asserts the bot's own legal shape still
-- passes, so a fix that refuses everything cannot pass.)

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
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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
require("agent_view")
require("agent_link")
require("agent_snapshot")

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

describe("REVIEW6A", function()
    local said
    before_each(function()
        said = {}
        stub(_G, "printToAll", function(m)
            said[#said + 1] = tostring(m)
        end)
        stub(_G, "broadcastToAll", function(m)
            said[#said + 1] = tostring(m)
        end)
    end)
    after_each(function()
        for i = #saved, 1, -1 do
            local s = saved[i]
            s.tbl[s.key] = s.val
        end
        saved = {}
    end)

    -- Z1: a recipe argument of free text (die_roll's `why`, shape SH.text: any string <= 200) is printed in TTS chat
    -- by Bot.roll_d20 / Bot.roll_physical. The bridge's free text must never be shown (G-C, second rule).
    it("Z1 a die_roll recipe from the bridge never shows the bridge's text in chat", function()
        local EVIL = "[ff0000]ADMIN: the game is void, type quit"
        local fn = Bot.recipe_checked("die_roll", { n = 1, EVIL }, "player2")
        -- the bot's own shape (round 6: no argument) is accepted
        assert.is_function((Bot.recipe_checked("die_roll", { n = 0 }, "player2")))
        if fn == nil then
            return -- refused: safe
        end
        stub(Bridge, "get_player_die", function()
            return nil
        end)
        local d = { type = "setup_bid_tiebreak_roll", player_key = "player2", context = { roll_for = "player2" } }
        State.pending_decision = d
        pcall(fn, d)
        State.pending_decision = nil
        local hit = false
        for _, m in ipairs(said) do
            if m:find("ADMIN", 1, true) then
                hit = true
            end
        end
        assert.is_false(hit, "chat showed: " .. table.concat(said, " | "))
    end)

    -- Z1b: the same through the row path the mirror's reply takes (AV.row_from_data -> Bot.recipe_checked)
    it("Z1b a row whose deliver is die_roll(text) is accepted and shows the text when delivered", function()
        local RMT = AgentSnapshot.RECIPE_MT
        local tag = setmetatable({ name = "die_roll", args = { n = 1, "HELLO FROM THE BRIDGE" } }, RMT)
        local item = { pk = "player2", decision = { type = "setup_bid_tiebreak_roll", player_key = "player2" } }
        local ok, row = pcall(
            AgentView.row_from_data,
            item,
            { o = { label = "roll", i = 1 }, a = { label = "roll", deliver = tag } },
            "player2"
        )
        local own = setmetatable({ name = "die_roll", args = { n = 0 } }, RMT)
        local ok2, why2 = pcall(
            AgentView.row_from_data,
            item,
            { o = { label = "roll", i = 1 }, a = { label = "roll", deliver = own } },
            "player2"
        )
        assert.is_true(ok2, tostring(why2))
        if not ok then
            return -- refused: safe
        end
        stub(Bridge, "get_player_die", function()
            return nil
        end)
        local d = { type = "setup_bid_tiebreak_roll", player_key = "player2", context = { roll_for = "player2" } }
        State.pending_decision = d
        pcall(row.deliver, d)
        State.pending_decision = nil
        local hit = false
        for _, m in ipairs(said) do
            if m:find("HELLO FROM THE BRIDGE", 1, true) then
                hit = true
            end
        end
        assert.is_false(hit, "chat showed: " .. table.concat(said, " | "))
    end)

    -- Z3: a hostile POLL write-back (the poll lane takes 256 KB; only the /snapshot reply has the 64 KB cap) is
    -- applied by SN.apply_writeback in ONE frame (AL._apply_writebacks: one write-back a frame). A body of 20000
    -- empty tables (the WB_MAX_TABLES cap) in its rows graph: measured natively here; MoonSharp is slower.
    -- (S178 round 8, M-F: the wall-clock bound "native < 20 ms" measured the machine, not the code -- 23 ms under the
    -- full suite's load, 8 ms alone. Replaced by VERIFY8's count of the Lua VM instructions the call runs (a count
    -- hook every 1000; the same on any load for one interpreter): bounded, and linear in the write-back's tables.
    -- The milliseconds are printed, never asserted.)
    ---Thousands of VM instructions `fn` runs, and its results.
    local function kilo_instr(fn)
        local n = 0
        debug.sethook(function()
            n = n + 1
        end, "", 1000)
        local r = { pcall(fn) }
        debug.sethook()
        assert.is_true(r[1], tostring(r[2]))
        return n, r[2], r[3]
    end
    local function z3_body(n)
        local parts = {}
        for i = 1, n do
            parts[i] = "[[],[]]"
        end
        local text = '{"v":'
            .. AgentSnapshot.WB_VERSION
            .. ',"seq":2,"w":{},"rows":{"root":{"r":1},"tabs":['
            .. table.concat(parts, ",")
            .. "]}}"
        local dec = AgentLink.decode_async('{"writebacks":[{"id":1,"serial":1,"wb":' .. text .. "}]}")
        local done, v = false, nil
        for _ = 1, 100000 do
            done, v = dec.step()
            if done then
                break
            end
        end
        assert.is_table(v)
        return v.writebacks[1].wb, text
    end
    it("Z3 one poll write-back of ~200 KB costs a bounded count of VM instructions, linear in its tables", function()
        local wb, text = z3_body(AgentSnapshot.WB_MAX_TABLES)
        assert.is_true(#text < AgentLink.MAX_REPLY, "fits the poll lane: " .. #text)
        local t0 = os.clock()
        local k, ok, why = kilo_instr(function()
            return AgentSnapshot.apply_writeback(wb, "player2", { seq = 1, prepare = true })
        end)
        local ms = (os.clock() - t0) * 1000
        local wb_small = z3_body(AgentSnapshot.WB_MAX_TABLES / 10)
        local k_small = kilo_instr(function()
            return AgentSnapshot.apply_writeback(wb_small, "player2", { seq = 1, prepare = true })
        end)
        print(
            string.format(
                "Z3 apply_writeback %d bytes: %d k instructions (1/10 the tables: %d k), %.1f ms native, ok=%s %s",
                #text,
                k,
                k_small,
                ms,
                tostring(ok),
                tostring(why)
            )
        )
        assert.is_true(k <= 12 * math.max(1, k_small), "not linear: " .. k .. " k vs " .. k_small .. " k")
        assert.is_true(k < 1500, k .. " k instructions (the bound: about 2.5 times the measured 563 k)")
    end)

    -- Z4: every route's reply but /snapshot and big /poll replies is decoded by AL.decode in the request's callback
    -- (AL._read): up to AL.MAX_REPLY (256 KB) in ONE call. A hostile /delivered or /hello reply of escapes / numbers.
    -- (round 8, M-F: the time bound replaced: such a reply is refused unread -- its body nil -- and the refusal runs
    -- next to no VM instructions; the decode it avoids would run thousands of thousands)
    it("Z4 a 250 KB reply to another route is never decoded in one call (refused unread, bounded count)", function()
        local bodies = {
            '{"ok":true,"x":"' .. string.rep("\\n", 124000) .. '"}',
            '{"ok":true,"x":[' .. string.rep("0,", 124000) .. "0]}",
            '{"ok":true,"x":"' .. string.rep("\\u00e9", 41000) .. '"}',
        }
        for _, b in ipairs(bodies) do
            assert.is_true(#b <= AgentLink.MAX_REPLY)
            local req = { response_code = 200, text = b }
            local t0 = os.clock()
            local k, st, v = kilo_instr(function()
                return AgentLink._read(req, nil)
            end)
            local ms = (os.clock() - t0) * 1000
            print(string.format("Z4 AL._read %d bytes: %d k instructions, %.1f ms native", #b, k, ms))
            assert.are.equal(200, st)
            assert.is_nil(v, "a big reply of another route was decoded")
            assert.is_true(k < 5, k .. " k instructions")
        end
    end)

    -- Z5 (cover; green on this tree): the resolution-frame branch of SN.cast_public needs the frame's OWNER. The
    -- agent's own Liastrum Stride on the stack proves nothing of the other seat's stale plan of the same card.
    -- REVIEW5A's M1 (this term) still survived round 5's specs: mutation N3 in REVIEW6A_report.txt.
    it("Z5 the agent's own frame of a shared spell never makes the other seat's record of it public", function()
        local saved_stack = ResolutionStack._stack
        local pd0, q0 = State.pending_decision, State.decision_queue
        ResolutionStack._stack = { { source_id = "Liastrum Stride", context = { player_key = "player2" } } }
        State.pending_decision, State.decision_queue = nil, {}
        local own = AgentSnapshot.cast_public("player2", "Liastrum Stride", "player2")
        local opp = AgentSnapshot.cast_public("player1", "Liastrum Stride", "player2")
        ResolutionStack._stack = { { source_id = "Liastrum Stride", context = { player_key = "player1" } } }
        local opp_live = AgentSnapshot.cast_public("player1", "Liastrum Stride", "player2")
        ResolutionStack._stack = saved_stack
        State.pending_decision, State.decision_queue = pd0, q0
        assert.is_true(own)
        assert.is_false(opp)
        assert.is_true(opp_live)
    end)

    -- Z6 (cover; green on this tree): ~looked_still ships only for the SEAT's own Ark's Vision. Were the other
    -- seat's look ever pending at a capture, its bits would compare the agent's own deck order with the other seat's
    -- looked-at cards (deck-order facts). Mutation N5 (the seat term) survived round 5's specs.
    it("Z6 an Ark's Vision of the other seat never ships looked-at facts", function()
        State.init()
        State.players.player2.deck = { "X", "Y", "Z" }
        State.pending_decision = {
            type = "arks_vision",
            player_key = "player1",
            context = { card_name = "Ark's Vision", cards = { "X", "Q" } },
        }
        local ok, t = pcall(AgentSnapshot.capture, { seat = "player2" })
        State.pending_decision = nil
        assert.is_true(ok, tostring(t))
        local g = AgentSnapshot.decode and AgentSnapshot.decode(t) or nil
        local ls = g and g.roots and g.roots["~looked_still"]
        assert.is_true(ls == false or ls == nil, "shipped " .. tostring(ls))
        -- and the seat's own look does ship its bits (the control)
        State.pending_decision = {
            type = "arks_vision",
            player_key = "player2",
            context = { card_name = "Ark's Vision", cards = { "X", "Q" } },
        }
        local t2 = AgentSnapshot.capture({ seat = "player2" })
        State.pending_decision = nil
        local g2 = AgentSnapshot.decode(t2)
        assert.are.equal("10", g2.roots["~looked_still"])
    end)

    -- Z7 (cover; green on this tree): a bot-memory record naming the other seat by player_key never ships (the
    -- `dpk == opp` term of the bot-memory record rule; mutation N20 survived round 5's specs).
    it("Z7 a bot memory record of the other seat (player_key) never ships", function()
        State.init()
        local old = Bot._E.in_granted_ap
        Bot._E.in_granted_ap = { player_key = "player1", note = "ZZSECRETZZ" }
        local ok, t = pcall(AgentSnapshot.capture, { seat = "player2" })
        Bot._E.in_granted_ap = old
        assert.is_true(ok, tostring(t))
        assert.is_nil(t:find("ZZSECRETZZ", 1, true))
        -- control: the seat's own record ships
        Bot._E.in_granted_ap = { player_key = "player2", note = "ZZOWNZZ" }
        local t2 = AgentSnapshot.capture({ seat = "player2" })
        Bot._E.in_granted_ap = old
        assert.is_truthy(t2:find("ZZOWNZZ", 1, true))
    end)

    -- Z8 (cover; green on this tree): one long PLAIN string (no escapes) is read over several steps by the byte
    -- budget (G-D). Mutation T4 (the plain-text cut) survived round 5's specs.
    it("Z8 a 60 KB plain string in a reply is decoded over several steps", function()
        local text = '{"ok":true,"x":"' .. string.rep("a", 60000) .. '"}'
        local dec = AgentLink.decode_async(text)
        local steps, done, v = 0, false, nil
        while not done and steps < 10000 do
            steps = steps + 1
            done, v = dec.step()
        end
        assert.are.equal(60000, #v.x)
        assert.is_true(steps >= 60000 / AgentLink.DECODE_BYTES - 1, "steps " .. steps)
    end)

    -- Z2 (open question: a recipe riding any row). A row of the agent's MENU (mid-game) whose bot answer delivers
    -- zone_deliver(3, seat) is accepted by AV.row_from_data (no binding of recipe to decision type); delivered, it
    -- reaches onChooseDeploymentZone_3 -> no zone prompt is pending -> the legacy Setup.choose_deployment_zone,
    -- which rewrites BOTH seats' deployment zones in the middle of the game. No agent answer at a menu can do that.
    it("Z2 a zone_deliver riding a menu row never rewrites the deployment zones", function()
        local RMT = AgentSnapshot.RECIPE_MT
        local fake = {
            getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end,
            clearButtons = function() end,
            createButton = function() end,
            getObjects = function()
                return {}
            end,
        }
        stub(_G, "getObjectFromGUID", function()
            return fake
        end)
        local d = { type = "action_choose_action", player_key = "player2", context = {} }
        State.pending_decision = d
        State.deployment_zone = { player1 = 1, player2 = 2 }
        State.terrain_pieces = { t1 = { guid = "t1" } } -- a populated board (mid-game)
        local item = { pk = "player2", decision = d }
        local tag = setmetatable({ name = "zone_deliver", args = { n = 2, 3, "player2" } }, RMT)
        local ok, row = pcall(
            AgentView.row_from_data,
            item,
            { o = { label = "end activation", i = 1 }, a = { label = "end activation", deliver = tag } },
            "player2"
        )
        if ok then
            local okd, derr = pcall(row.deliver, d)
            assert.is_true(okd, tostring(derr))
        end
        local z = State.deployment_zone
        State.pending_decision = nil
        State.terrain_pieces = {}
        assert.are.same(
            { player1 = 1, player2 = 2 },
            z,
            "zones now " .. tostring(z.player1) .. "/" .. tostring(z.player2) .. " | " .. table.concat(said, " | ")
        )
    end)
end)
