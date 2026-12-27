-- S343 step 12 join (TRIAGE12.md): what fell between the Lua fix (S341, spec/s341) and the core fix (S342).
--
--   R3   AB.best_shots / AB.gains pass the shot rows' free_hits / falls_first / kill_if_stands on (core.py prints them)
--   R40  the jinx_discard decision says whether Feverish Study raised it (`feverish`, core.py _jinx_help)
--   R9   helpers.lua: a PLAYED cast walk's engine lines reach the other seat (Expropriate's replay line), while a
--        refusal and a line naming a card still in hand stay the walking seat's, and a cancelled walk tells nothing

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

-- a row as AB.shot_rows builds it (the fields AB.best_shots / AB.gains read)
local function row(extra)
    local r = {
        unit = "M2",
        target = "E1",
        via = "now",
        kind = "ranged",
        n = 1,
        hit = 55,
        mean = 3.1,
        kill = 4,
        worth = 18,
        v = 0.7,
    }
    for k, x in pairs(extra or {}) do
        r[k] = x
    end
    return r
end

describe("S343 step 12 join", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = { act = Bot._act, resolve = Bot._resolve }
        State.init()
        State.round = 3
        State.current_phase = "action"
    end)
    after_each(function()
        Bot._act = saved.act
        Bot._resolve = saved.resolve
        State.pending_decision = nil
        State.current_activation = nil
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "AgentView", nil)
    end)

    describe("S343 R3 the shot rows' free-hit fields reach core", function()
        it("BEST SHOTS and GAINS carry free_hits, falls_first and kill_if_stands", function()
            local AV = fresh_av()
            local rows = { row({ free_hits = { "E1" }, falls_first = 85, kill_if_stands = 27 }) }
            local bs = AV.best_shots("player1", {}, rows)
            local sh = bs.shots[1]
            assert.are.same({ "E1" }, sh.free_hits)
            assert.are.equal(85, sh.falls_first)
            assert.are.equal(27, sh.kill_if_stands)
            local g = AV.gains("player1", {}, rows)[1]
            assert.are.same({ "E1" }, g.free_hits)
            assert.are.equal(85, g.falls_first)
            assert.are.equal(27, g.kill_if_stands)
        end)

        it("control: a row with none sends none", function()
            local AV = fresh_av()
            local sh = AV.best_shots("player1", {}, { row() }).shots[1]
            assert.is_nil(sh.free_hits)
            assert.is_nil(sh.falls_first)
            assert.is_nil(AV.gains("player1", {}, { row() })[1].kill_if_stands)
        end)
    end)

    describe("S343 R40 jinx_discard says who raised it", function()
        local function described(ctx, ty)
            local AV = fresh_av()
            AV.C.me = "player2"
            State.players.player2.hand = { "Twin Flames", "Body Harvest" }
            local d = { type = ty or "jinx_discard", player_key = "player2", context = ctx }
            State.pending_decision = d
            local item = { pk = "player2", kind = "decision", decision = d }
            AV.options(item)
            return AV._l.describe(item)
        end

        it("Feverish Study: true", function()
            assert.is_true(described({ feverish = true, units_in_discard = 1 }).feverish)
        end)

        it("Jinx: false", function()
            assert.is_false(described({}).feverish)
        end)

        it("control: another prompt carries no flag", function()
            assert.is_nil(described({ feverish = true }, "optional_discard").feverish)
        end)
    end)

    describe("S343 R9 a played cast walk's engine lines reach the other seat", function()
        -- the console as helpers.lua sees it (as spec/s170 drives it): player2 walks, player1 reads
        local function console()
            local AV = fresh_av()
            AV.C.me = "player1"
            rawset(_G, "AgentView", AV)
            local C0 = {
                out = function() end,
                auto = {},
                log = {},
                log_seen = 0,
                log_seat = {},
                log_private = {},
                me = "player1",
                piloted_seats = { player1 = true, player2 = true },
                ser = function(v)
                    return type(v) == "table" and "{..}" or tostring(v)
                end,
            }
            rawset(_G, "C", C0)
            local eng = { script = {} }
            Bot._act = function(item, ans)
                local f = table.remove(eng.script, 1)
                if f then
                    f(item, ans)
                end
            end
            Bot._resolve = function() end
            assert(loadfile("scripts/play_console/helpers.lua"))("scripts/play_console")
            function eng.send(d, ans)
                Bot._act({ pk = d.player_key, decision = d }, ans)
            end
            function eng.visible()
                local out = {}
                for i = 1, #C0.log do
                    local priv = C0.log_private[i]
                    if (priv == nil or priv == "player1") and C0.log_seat[i] ~= "player1" then
                        out[#out + 1] = tostring(C0.log[i])
                    end
                end
                return table.concat(out, "\n")
            end
            return C0, eng
        end

        local REPLAY = "[Expropriate] Blue plays Twin Flames without spending echo."
        local choice = {
            type = "ability_choice",
            player_key = "player2",
            context = { source = "Expropriate", options = { { key = "replay" }, { key = "decline", decline = true } } },
        }
        local slot =
            { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } }

        -- g008 (out/974, out/987): player2's "replay" prints the Expropriate line and raises the replay's target
        -- prompt (a cast walk); `extra` lines are printed with it; `played`: the target answer plays the cast
        local function drive(played, extra)
            local C0, eng = console()
            State.players.player2.hand = { "Chimer Improvement" }
            eng.script = {
                function()
                    C0.log[#C0.log + 1] = REPLAY
                    for _, l in ipairs(extra or {}) do
                        C0.log[#C0.log + 1] = l
                    end
                    State.pending_decision = slot
                end,
                function()
                    if played then
                        C0.log[#C0.log + 1] = "[spell] Blue casts Twin Flames"
                            .. C0.walk_played("player2", "Twin Flames")
                    else
                        C0.log[#C0.log + 1] = "[Spell] Twin Flames cancelled"
                    end
                    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
                end,
            }
            eng.send(choice, { label = "replay", value = "replay" })
            local mid = eng.visible()
            eng.send(slot, { label = "me", value = { target_id = "A" } })
            return mid, eng.visible(), C0
        end

        it("held while the walk is open, told once the cast is played", function()
            local mid, v = drive(true)
            assert.is_nil(mid:find(REPLAY, 1, true), mid)
            local at = v:find(REPLAY, 1, true)
            assert.truthy(at, v)
            local played = v:find("casts Twin Flames {walk=%d+ played}")
            assert.truthy(played and played < at, v)
            assert.truthy(v:find(REPLAY .. " {walk=", 1, true), v)
        end)

        it("the walking seat does not read it twice", function()
            local _, _, C0 = drive(true)
            local n = 0
            for i = 1, #C0.log do
                local priv = C0.log_private[i]
                if tostring(C0.log[i]):find(REPLAY, 1, true) and (priv == nil or priv == "player2") then
                    n = n + 1
                end
            end
            assert.are.equal(1, n)
        end)

        it("a refusal and a line naming a card in hand stay the walking seat's", function()
            local _, v = drive(true, {
                "Invalid target for Twin Flames: out of range",
                "Blue keeps Chimer Improvement for later",
                -- (each reaches one gate of walk_releasable alone: the re-prompt, a FAILED_PLAY word)
                "[decision] action_select_spell_target: re-prompting",
                "Target no longer valid for Twin Flames.",
            })
            assert.truthy(v:find(REPLAY, 1, true), v)
            assert.is_nil(v:find("out of range", 1, true), v)
            assert.is_nil(v:find("Chimer Improvement", 1, true), v)
            assert.is_nil(v:find("re-prompting", 1, true), v)
            assert.is_nil(v:find("no longer valid", 1, true), v)
        end)

        it("control: a cancelled cast tells nothing of the walk", function()
            local _, v = drive(false)
            assert.is_nil(v:find(REPLAY, 1, true), v)
        end)
    end)
end)
