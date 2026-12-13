-- S239: terrain placement ends early ONLY by agreement (rules §3.2, docs/reference/game_rules.md: "If both players
-- agree a piece won't fit, terrain placement ends early"). Player report: a Hard agent seat answered "skip terrain"
-- after its second piece, the human kept placing, and the agent sat out with 2 pieces against 4.
--
--   * a skip is a PROPOSAL: the other seat confirms (both skip -> husks) or places a piece, which cancels it, says
--     so in chat, and alternation goes on as if no skip had been asked (no seat is passed over);
--   * a proposal made after the other seat already placed in this sub-stage: the other seat's answering piece is
--     banked into the next sub-stage, so each seat still places one piece per sub-stage, 4 in all;
--   * a seat that has placed all its pieces cannot place again (only Skip rest is left to it);
--   * bot and agent seats offer "skip terrain" only when no legal point exists for their piece.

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_TERRAIN_PIECE = Bot.terrain_piece

local said

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    Placement.reset()
    State.current_phase = "setup"
    State.initiative = "player1" -- no D2 roll here: player1 leads every terrain sub-stage
    State.bot_players = {}
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    State.bot_players = {}
    _tts_mock.restore()
end)

local function key_of(turn)
    return (turn == 2) and "p2" or "p1"
end

local function said_with(needle)
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            return s
        end
    end
    return nil
end

---One confirmed terrain placement by the seat holding the turn (the engine's own counter, as confirm_pending
---reaches it), recorded per seat and per sub-stage.
local function new_log()
    return { p1 = 0, p2 = 0, stages = { p1 = {}, p2 = {} } }
end

local function place(log)
    local k = key_of(State.placement.turn)
    log[k] = log[k] + 1
    table.insert(log.stages[k], State.placement.stage)
    Placement._advance_turn()
end

---Place alternately (whoever holds the turn) until terrain placement is over.
local function place_to_husks(log)
    for _ = 1, 20 do
        if State.placement.stage == "husks" then
            return
        end
        place(log)
    end
end

describe("S239 terrain skip by agreement -- the engine", function()
    it("propose on your turn, the other seat places: the proposal is cancelled and you are prompted again", function()
        Placement.start()
        local first = State.placement.stage
        assert.are.equal(1, State.placement.turn)
        Placement.request_skip("player1")
        assert.is_true(State.placement.skip_request.p1)
        assert.are.equal(2, State.placement.turn, "player2 decides")
        local log = new_log()
        place(log) -- player2 places instead of confirming
        assert.is_false(State.placement.skip_request.p1, "the placement cancelled the proposal")
        assert.truthy(
            said_with("Player 2 (Blue) placed a piece: terrain placement continues."),
            table.concat(said, "|")
        )
        -- the proposer had not placed in this sub-stage: it is its turn again, for the SAME sub-stage
        assert.are.equal(1, State.placement.turn)
        assert.are.equal(first, State.placement.stage)
        assert.are.equal(1, State.placement._stage_placements)
        place_to_husks(log)
        assert.are.equal("husks", State.placement.stage)
        assert.are.equal(4, log.p1)
        assert.are.equal(4, log.p2)
        -- each seat placed once in each of the four sub-stages (large -> medium -> small -> small)
        assert.are.same(Placement.DEFAULT_STAGES[1], log.stages.p1[1])
        for i = 1, 4 do
            assert.are.equal(Placement.STAGES[i], log.stages.p1[i])
            assert.are.equal(Placement.STAGES[i], log.stages.p2[i])
        end
    end)

    it("a proposal after the other seat placed in this sub-stage: its answering piece is banked", function()
        Placement.start()
        local log = new_log()
        place(log) -- player1 places its large piece
        assert.are.equal(2, State.placement.turn)
        Placement.request_skip("player2") -- player2 proposes before placing its large piece
        assert.are.equal(1, State.placement.turn)
        place(log) -- player1 answers with a piece (its medium)
        assert.is_false(State.placement.skip_request.p2)
        assert.truthy(said_with("Player 1 (Red) placed a piece: terrain placement continues."))
        -- player2 still owes this sub-stage's piece; nobody is passed over
        assert.are.equal(Placement.STAGES[1], State.placement.stage)
        assert.are.equal(2, State.placement.turn)
        assert.are.equal(1, State.placement._stage_placements)
        assert.are.equal(2, Placement.seat_placed("player1"))
        assert.are.equal(0, Placement.seat_placed("player2"))
        place(log) -- player2 places its large piece: sub-stage 2, player1's banked piece already counts there
        assert.are.equal(Placement.STAGES[2], State.placement.stage)
        assert.are.equal(2, State.placement.turn)
        assert.are.equal(1, State.placement._stage_placements)
        place_to_husks(log)
        assert.are.equal(4, log.p1)
        assert.are.equal(4, log.p2)
        -- the player who placed SECOND in terrain (not the roll winner) still leads husks
        assert.are.equal(2, State.placement.turn)
        assert.are.equal(0, (State.placement.banked or {}).p1 or 0)
    end)

    it("repeated proposals never let one seat place more than its pieces; it is left only Skip rest", function()
        Placement.start()
        local log = new_log()
        place(log) -- p1: 1
        for _ = 1, 3 do
            Placement.request_skip("player2")
            assert.is_true(Placement.seat_may_place("player1"))
            place(log) -- p1 answers each proposal with a piece
        end
        assert.are.equal(4, Placement.seat_placed("player1"))
        assert.are.equal(0, Placement.seat_placed("player2"))
        Placement.request_skip("player2")
        assert.are.equal(1, State.placement.turn)
        assert.is_false(Placement.seat_may_place("player1"), "player1 has placed all four")
        assert.is_true(Placement.seat_may_place("player2"))
        Placement.request_skip("player1")
        assert.are.equal("husks", State.placement.stage)
    end)

    it("the engine refuses a drop by a seat that has placed all its pieces", function()
        Placement.start()
        local log = new_log()
        place(log)
        for _ = 1, 3 do
            Placement.request_skip("player2")
            place(log)
        end
        Placement.request_skip("player2")
        State.terrain_trays.player1 = { terrain_5 = { guid = "P1X", tray_pos = { -8, 1, -19 } } }
        local obj = {
            getGUID = function()
                return "P1X"
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            setPositionSmooth = function() end,
        }
        _G.getObjectFromGUID = function()
            return obj
        end
        assert.is_true(Placement._handle_drop(obj, nil))
        assert.is_nil(State.placement.pending_drop)
        assert.truthy(said_with("placed all your terrain pieces"), table.concat(said, "|"))
    end)

    it("both seats skipping still ends terrain placement (regression)", function()
        Placement.start()
        Placement.request_skip("player1")
        Placement.request_skip("player2")
        assert.are.equal("husks", State.placement.stage)
        assert.are.equal(2, State.placement.turn)
        assert.is_false(State.placement.skip_request.p1)
        assert.is_false(State.placement.skip_request.p2)
    end)

    it("a confirmed skip after a cancelled one still ends terrain placement", function()
        Placement.start()
        local log = new_log()
        Placement.request_skip("player1")
        place(log) -- p2 declines by placing
        Placement.request_skip("player1") -- asked again
        Placement.request_skip("player2") -- now agreed
        assert.are.equal("husks", State.placement.stage)
    end)

    it("the banner tells the answering seat to agree with Skip rest or place a piece", function()
        local attrs = {}
        stub(_G.UI, "setAttribute", function(id, k, v)
            attrs[id .. "." .. k] = v
        end)
        Placement.start()
        UI_Decision._show_placement_stage_banner()
        assert.truthy(tostring(attrs["enginePromptText.text"]):find("Place a terrain piece (1 of", 1, true))
        Placement.request_skip("player1")
        UI_Decision._show_placement_stage_banner()
        local text = tostring(attrs["enginePromptText.text"])
        assert.truthy(text:find("click Skip rest to agree, or place a piece", 1, true), text)
        place(new_log()) -- player2 places: proposal gone, player1's own banner again
        UI_Decision._show_placement_stage_banner()
        assert.truthy(tostring(attrs["enginePromptText.text"]):find("Place a terrain piece (1 of", 1, true))
    end)

    it("the banked count survives a save and load", function()
        Placement.start()
        local log = new_log()
        place(log)
        Placement.request_skip("player2")
        place(log)
        local data = State.serialize()
        State.placement = nil
        State.deserialize(data)
        assert.are.equal(2, Placement.seat_placed("player1"))
        place(log)
        assert.are.equal(Placement.STAGES[2], State.placement.stage)
        assert.are.equal(2, State.placement.turn)
    end)
end)

-- =========================================================================
describe("S239 terrain skip by agreement -- bot and agent seats", function()
    local POINTS = {
        { x = 0, z = 0, yaw = 0 },
        { x = 4, z = 2, yaw = 90 },
    }

    ---Blue (player2) is a bot on its terrain turn; its piece and its search's points are stubbed.
    local function bot_turn(points)
        State.bot_players = { player2 = true }
        Placement.start()
        State.placement.turn = 2
        Bot.planned_corner = function() end
        Bot.setup_v2 = function()
            return nil
        end
        Bot.terrain_piece = function()
            return "BLUE1"
        end
        Bot._terrain_search_result = function()
            return points
        end
        Bot._terrain_search_pending = function()
            return false
        end
        return { pk = "player2", kind = "placement", stage = State.placement.stage }
    end

    local function labels(list)
        local out = {}
        for _, a in ipairs(list) do
            out[#out + 1] = tostring(a.label)
        end
        return out
    end

    local function has_label(list, l)
        for _, a in ipairs(list) do
            if a.label == l then
                return true
            end
        end
        return false
    end

    it("a bot seat with legal points has skip terrain only LAST, behind every carry", function()
        local item = bot_turn(POINTS)
        local answers = Bot.answers(item)
        assert.are.same(
            { "terrain at 0,0 yaw 0", "terrain at 4,2 yaw 90", "skip terrain" },
            labels(answers),
            table.concat(labels(answers), "|")
        )
    end)

    it(
        "bot carries refused -> it proposes; the human places -> cancelled, the bot re-searches; human out -> husks",
        function()
            bot_turn(POINTS)
            State.placement.turn = 1
            local searches, carries = 0, 0
            Bot._terrain_search_result = function()
                searches = searches + 1
                return POINTS
            end
            -- every carry is refused at the drop: nothing reaches the engine
            Bot.carry = function()
                carries = carries + 1
            end
            local n_human = 0
            local function human_places()
                assert.are.equal(1, State.placement.turn, "the human's turn")
                n_human = n_human + 1
                -- as confirm_pending reaches it: the piece registered, then the turn advanced
                table.insert(State.terrain_pieces, { guid = "RED" .. n_human, owner = "player1" })
                Placement._advance_turn()
            end
            local function bot_until_proposal()
                Bot._cooldown = 0
                for _ = 1, 80 do
                    if State.placement.skip_request.p2 then
                        return true
                    end
                    Bot.tick()
                end
                return State.placement.skip_request.p2
            end
            human_places() -- Red's large piece; Blue's turn
            assert.are.equal(2, State.placement.turn)
            assert.is_true(bot_until_proposal())
            assert.are.equal(2, carries, "both legal points were tried before the proposal")
            assert.are.equal(1, State.placement.turn, "the human decides")
            for round = 2, 4 do
                local s0 = searches
                human_places() -- the human answers with a piece: the proposal is cancelled
                assert.is_false(State.placement.skip_request.p2, "cancelled")
                assert.are.equal(2, State.placement.turn, "the bot is prompted again")
                assert.is_true(bot_until_proposal())
                assert.is_true(searches > s0, "a fresh search on the changed board")
                assert.are.equal(2 * round, carries, "every new point tried again before the next proposal")
            end
            assert.are.equal(4, n_human)
            assert.is_false(Placement.seat_may_place("player1"), "the human has all four pieces down")
            Placement.request_skip("player1") -- the human's only move left: Skip rest
            assert.are.equal("husks", State.placement.stage)
        end
    )

    it("a bot seat with no legal point has skip terrain, and only that", function()
        local item = bot_turn({})
        local answers = Bot.answers(item)
        assert.are.same({ "skip terrain" }, labels(answers))
    end)

    it("a bot seat that has placed all its pieces is offered only skip terrain", function()
        local item = bot_turn(POINTS)
        Bot.terrain_piece = REAL_TERRAIN_PIECE
        State.terrain_trays.player2 = { terrain_1 = { guid = "BLUE1", tray_pos = { 8, 1, 19 } } }
        _G.getObjectFromGUID = function()
            return {
                isDestroyed = function()
                    return false
                end,
            }
        end
        -- control: with a piece left to place, the real reader names it
        assert.are.equal("BLUE1", (Bot.terrain_piece("player2")))
        -- the engine says the seat may place no more (all its pieces down while answering a proposal)
        Placement.seat_may_place = function(pk)
            return pk ~= "player2"
        end
        assert.is_nil(Bot.terrain_piece("player2"))
        assert.are.same({ "skip terrain" }, labels(Bot.answers(item)))
    end)

    it("the human proposes; the bot with a legal point places, which cancels the proposal", function()
        local item = bot_turn(POINTS)
        State.placement.turn = 1
        Placement.request_skip("player1")
        assert.are.equal(2, State.placement.turn)
        local answers = Bot.answers(item)
        assert.are.equal("BLUE1", answers[1].guid, "a carry first; skip only last")
        -- the carry, as far as the engine sees it: the bot's drop confirmed
        local carried = nil
        Bot.carry = function(pk, guid)
            carried = { pk, guid }
            Placement._advance_turn()
        end
        Bot._watch = nil
        Bot._cooldown = 0
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "player2", "BLUE1" }, carried)
        assert.is_false(State.placement.skip_request.p1, "the bot's piece cancelled the proposal")
        assert.is_false(State.placement.skip_request.p2, "the bot did not agree")
        assert.are.equal(1, State.placement.turn, "the human is prompted again")
        assert.truthy(said_with("Player 2 (Blue) placed a piece: terrain placement continues."))
    end)

    describe("the agent's option list", function()
        local AB

        local function options(bot_list, spread)
            dofile("lua/agent_view.lua")
            AB = AgentView
            AB.C.me = "player2"
            AB.bot_answers = function()
                return bot_list
            end
            AB.placement_spread = function()
                return spread
            end
            AB.placement_answer = function(_, x, z, yaw)
                return { label = "terrain at " .. x .. "," .. z .. " yaw " .. yaw, point = { x = x, z = z, yaw = yaw } }
            end
            local item = { pk = "player2", kind = "placement", stage = "terrain_1" }
            pcall(AB.options, item)
            return AB.cur.list
        end

        local SKIP = { label = "skip terrain" }

        it("no skip terrain when the bot's own points exist", function()
            local list = options({ { label = "terrain at 0,0 yaw 0", point = { x = 0, z = 0, yaw = 0 } }, SKIP }, {})
            assert.is_false(has_label(list, "skip terrain"), table.concat(labels(list), "|"))
            assert.is_true(#list >= 1)
        end)

        it("no skip terrain when only the spread points exist (they are legal points too)", function()
            local list = options({ SKIP }, { { x = 6, z = 6, yaw = 0 } })
            assert.is_false(has_label(list, "skip terrain"), table.concat(labels(list), "|"))
            assert.truthy(labels(list)[1]:find("(spread)", 1, true))
        end)

        it("skip terrain when no point exists at all", function()
            local list = options({ SKIP }, {})
            assert.are.same({ "skip terrain" }, labels(list))
        end)
    end)
end)
