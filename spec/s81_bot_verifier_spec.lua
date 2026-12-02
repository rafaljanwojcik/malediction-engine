-- S81 independent verifier (Stage 3 milestone 1, "Clash vs Bot"): the gaps the
-- verifier's own wrong-value mutations found in the F1 fix round's cover, and
-- the regression spec for the one defect it found (V-D1). Same harness as
-- spec/s81_bot_fixes_spec.lua.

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

local said
local saved_print
local saved = {}

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function raise(ty, pk, got, opts)
    opts = opts or {}
    local d
    d = {
        type = ty,
        player_key = pk,
        unit_id = opts.unit_id,
        context = opts.context or {},
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
            if opts.after then
                opts.after(choice)
            end
        end,
    }
    State.set_pending_decision(d)
    return d
end

local function capture_save()
    local out = nil
    stub(_G.JSON, "encode", function(v)
        out = v
        return "ENC"
    end)
    onSave()
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.vs_bot = false
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    UI_Decision._bot_click_noted = nil
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = saved_print
    Bot.stop()
    Bot.vs_bot = false
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S81 verifier V-D1 -- a reload of a NON-vs-Bot game clears the mode", function()
    it("after a vs-Bot game in this VM, onLoad of a plain save leaves no vs_bot to re-save", function()
        _tts_mock.wait_time_defer(true)
        Bot.set_mode(true)
        assert.is_true(Bot.vs_bot)
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2 }
        end)
        onLoad("SAVED")
        -- State.init inside onLoad cleared the roster: Blue is a human seat.
        assert.is_false(State.is_bot("player2"))
        -- ...so the MODE must not survive either, or the next save of this
        -- two-human game reloads with Blue handed to the bot.
        assert.is_false(Bot.vs_bot)
        assert.is_nil(capture_save().vs_bot)
    end)

    it("a vs-Bot save from BEFORE Start the Game re-arms nothing, so the mode is off too", function()
        _tts_mock.wait_time_defer(true)
        Bot.set_mode(true)
        stub(_G.JSON, "decode", function()
            return { current_phase = "setup", setup_started = false, vs_bot = true }
        end)
        onLoad("SAVED")
        assert.is_false(State.is_bot("player2"))
        assert.is_false(Bot.vs_bot)
    end)

    it("the control: a vs-Bot save in progress still re-arms", function()
        _tts_mock.wait_time_defer(true)
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2, vs_bot = true }
        end)
        onLoad("SAVED")
        assert.is_true(Bot.vs_bot)
        assert.is_true(capture_save().vs_bot)
    end)
end)

-- =========================================================================
describe("S81 verifier -- gaps in the F1 fix round's cover", function()
    it("F-3: an engine give-up on a type a HUMAN seat answered last is not reported as the bot's", function()
        -- The bot's last action was on mulligan, but for a seat that is no
        -- longer a bot (the toggle flipped it back): no bot line.
        Bot._last_action = { label = "keep", type = "mulligan", seat = "player2" }
        State.bot_players = {}
        State.note_decision_gave_up("mulligan", "unrecognised_answer")
        Bot.tick()
        assert.are.equal(0, #lines_with("[Bot] the engine gave up"))
    end)

    it("F-3: the give-up line is printed ONCE, not on every later tick", function()
        State.bot_players = { player2 = true }
        Bot._last_action = { label = "keep", type = "mulligan", seat = "player2" }
        State.note_decision_gave_up("mulligan", "unrecognised_answer")
        Bot.tick()
        Bot.tick()
        Bot.tick()
        assert.are.equal(1, #lines_with("[Bot] the engine gave up"))
    end)

    it("F-4: a seat toggled back to Human announces its next prompt as a hand-off again", function()
        local casts = {}
        stub(_G, "broadcastToAll", function(msg)
            table.insert(casts, tostring(msg))
        end)
        local function show()
            local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
            State.pending_decision = d
            UI_Decision.show(d)
        end
        State.bot_players = { player2 = true }
        show()
        assert.are.equal(0, #casts, "the bot's prompt is not a hand-off")
        State.bot_players = {}
        show()
        assert.are.equal(1, #casts, "the human's prompt after the toggle IS one")
        assert.is_truthy(casts[1]:find("SEAT HAND-OFF", 1, true))
    end)

    it("F-4: the bot badge is SHOWN, not just written", function()
        local attrs = {}
        stub(_G.UI, "setAttribute", function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end)
        stub(_G, "broadcastToAll", function() end)
        State.bot_players = { player2 = true }
        local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
        State.pending_decision = d
        UI_Decision.show(d)
        assert.are.equal("P2 Blue (Bot)", attrs["enginePromptOwner.text"])
        assert.are.equal("true", attrs["enginePromptOwner.active"])
    end)

    it("F-10: a new placement STAGE gets its own line even at the same turn and count", function()
        State.bot_players = { player2 = true }
        State.pending_decision = nil
        State.placement = { stage = "terrain_1", turn = 2, _stage_placements = 0 }
        UI_Decision.note_bot_click("player2")
        State.placement = { stage = "terrain_2", turn = 2, _stage_placements = 0 }
        UI_Decision.note_bot_click("player2")
        UI_Decision.note_bot_click("player2")
        State.placement = nil
        assert.are.equal(2, #lines_with("which answers it for itself"))
    end)

    it("F-6: a scripted toggle (no Player) is allowed even with two humans seated", function()
        _tts_mock.wait_time_defer(true)
        State.hot_seat = false
        onBotSeatToggle(nil)
        assert.is_true(State.is_bot("player2"))
        assert.are.equal(0, #lines_with("Only Blue can switch"))
    end)

    it("F-6: the plain Clash button stops a loop that has no bot seat left", function()
        _tts_mock.wait_time_defer(true)
        Bot.set_mode(true)
        assert.is_true(Bot._running)
        stub(Setup, "start_standard", function() end)
        setupVeteran()
        assert.is_false(Bot._running)
        assert.is_false(State.is_bot("player2"))
    end)

    it("F-7: a hand-marked save after Start the Game in the SETUP phase still says the seats are off", function()
        stub(_G.JSON, "decode", function()
            return { current_phase = "setup", setup_started = true, bot_seats = true }
        end)
        onLoad("SAVED")
        assert.are.equal(1, #lines_with("bot seats are off after a reload"))
    end)

    it("F-7: a vs-Bot save after Start the Game, still in the SETUP phase, re-arms", function()
        _tts_mock.wait_time_defer(true)
        stub(_G.JSON, "decode", function()
            return { current_phase = "setup", setup_started = true, vs_bot = true }
        end)
        onLoad("SAVED")
        assert.is_true(State.is_bot("player2"))
    end)

    it("F-7: the 'seats are off' line is not printed when the loop is already running", function()
        _tts_mock.wait_time_defer(true)
        Bot.start()
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2, bot_seats = true }
        end)
        onLoad("SAVED")
        assert.are.equal(0, #lines_with("bot seats are off after a reload"))
    end)

    it("F-15: the virtual d20 disarms the BOT seat's physical-die waiter, not the human's", function()
        State.bot_players = { player2 = true }
        local human_waiter = function() end
        Combat._roll_waiters = { player1 = human_waiter, player2 = function() end }
        local got = {}
        raise("die_roll", "player2", got, { context = { reason = "attack" } })
        assert.are.equal("acted", Bot.tick())
        assert.is_nil(Combat._roll_waiters.player2)
        assert.are.equal(human_waiter, Combat._roll_waiters.player1)
        Combat._roll_waiters = {}
    end)

    it("F-2: each decline-shape term on its own (one example per accepted shape)", function()
        assert.is_true(Bot._is_decline({ auto = true }), "auto pick")
        assert.is_true(Bot._is_decline({ cancel = true }), "cancel flag")
        assert.is_true(Bot._is_decline({ choice = "cancel" }), "choice cancel")
        assert.is_true(Bot._is_decline({ pass = true }), "pass flag")
        assert.is_true(Bot._is_decline("end"), "end activation")
        assert.is_false(Bot._is_decline({ a = false, b = false }), "two keys is not the one-key no")
    end)

    it("F-11: a Frenzied unit with NO attack never runs the move sampler (only a charge is legal)", function()
        State.current_phase = "action"
        State.add_test_unit({ unit_id = "fz", owner = "player2", position = { 0, 1, 0 }, stats = { spd = 6 } })
        State.add_test_unit({ unit_id = "en", owner = "player1", position = { 8, 1, 0 } })
        State.current_activation = { unit_id = "fz", ap = 2 }
        stub(Actions, "frenzied_charge_required", function(uid)
            return uid == "fz"
        end)
        stub(Phases, "_get_valid_attack_targets", function()
            return {}
        end)
        stub(Engagement, "is_engaged", function()
            return false
        end)
        stub(Engagement, "update", function() end)
        stub(Movement, "validate_charge", function()
            return { valid = true }
        end)
        stub(Movement, "charge_landing_point", function()
            return { 7, 1, 0 }
        end)
        local n = 0
        stub(Bot, "sample_moves", function()
            n = n + 1
            return {}
        end)
        local answers = Bot.action_answers({
            type = "action_choose_action",
            player_key = "player2",
            context = { unit_id = "fz", ap = 2 },
        })
        assert.are.equal("charge", answers[1].value.action)
        assert.are.equal(0, n)
    end)

    it("F-17: Cleave targets are ordered kill-first, then lowest HP", function()
        State.add_test_unit({ unit_id = "atk", owner = "player2", position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "t_hi", owner = "player1", position = { 1, 1, 0 } })
        State.add_test_unit({ unit_id = "t_lo", owner = "player1", position = { -1, 1, 0 } })
        State.units.t_hi.health = 9
        State.units.t_lo.health = 3
        local d = {
            type = "cleave_attack",
            player_key = "player2",
            context = {
                unit_id = "atk",
                targets = {
                    { unit_id = "t_hi", card_name = "X", attack_type = "melee" },
                    { unit_id = "t_lo", card_name = "Y", attack_type = "melee" },
                },
            },
        }
        assert.are.same({ target_id = "t_lo", attack_type = "melee" }, Bot.choose(d))
    end)
end)

-- =========================================================================
describe("S81 verifier -- F-2's async clause (an answer that lands a frame later)", function()
    before_each(function()
        State.bot_players = { player2 = true }
    end)

    ---Tick once with the bot's resolve HELD (an async answer: a standee claim
    ---whose callback lands later). Returns the held value.
    local function tick_async()
        local held = {}
        local real = Bot._resolve
        Bot._resolve = function(v)
            table.insert(held, v)
        end
        local ok, r = pcall(Bot.tick)
        Bot._resolve = real
        assert.is_true(ok, tostring(r))
        assert.are.equal("acted", r)
        return held[1]
    end

    it("the late landing, then a HUMAN answer, then the same question: answered afresh", function()
        local got = {}
        raise("deaths_whisper", "player2", got, {
            after = function()
                State.set_pending_decision({
                    type = "mulligan",
                    player_key = "player1",
                    context = {},
                    callback = function()
                        raise("deaths_whisper", "player2", got)
                    end,
                })
            end,
        })
        local v = tick_async()
        State.resolve_decision(v) -- the claim callback lands
        assert.are.equal("idle", Bot.tick(), "the human's prompt")
        State.resolve_decision("keep") -- the human answers
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "top" } }, got)
    end)

    it("the bot's table was DROPPED unanswered, a human answer, the same question: answered afresh", function()
        local got = {}
        local first = raise("deaths_whisper", "player2", got)
        tick_async()
        -- The bot's table goes away without being resolved (cleared), and the
        -- human's one answer raises the same question for the bot.
        State.clear_pending_decision()
        assert.is_nil(first._resolved)
        State.set_pending_decision({
            type = "mulligan",
            player_key = "player1",
            context = {},
            callback = function()
                raise("deaths_whisper", "player2", got)
            end,
        })
        State.resolve_decision("keep")
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" } }, got)
    end)

    it("the control: the late landing re-raised straight off the bot's answer IS a refusal", function()
        local got = {}
        raise("deaths_whisper", "player2", got, {
            after = function()
                raise("deaths_whisper", "player2", got)
            end,
        })
        local v = tick_async()
        State.resolve_decision(v)
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "bottom" } }, got)
    end)
end)

-- =========================================================================
describe("S81 verifier -- F-13: a claim that lands after its table went stale", function()
    it("sends the claimed standee back and answers nothing", function()
        State.current_phase = "deploy"
        State.round = 1
        State.bot_players = { player2 = true }
        State.deployment_zone = { player1 = 4, player2 = 1 }
        State.deploy_state = {
            sub_phase = "placing",
            staged = { player1 = {}, player2 = { { card_name = "Boneclaw Raider" } } },
        }
        local placed, returned = {}, {}
        local standee = {
            getGUID = function()
                return "g_std"
            end,
            setPosition = function() end,
        }
        local late_cb = nil
        stub(Bridge, "claim_standee_for_card", function(_, _, _, cb)
            late_cb = cb
        end)
        stub(_G, "getObjectFromGUID", function(g)
            return g == "g_std" and standee or nil
        end)
        stub(Bridge, "return_standee_to_origin", function(g)
            table.insert(returned, g)
            return true
        end)
        stub(Bridge, "validate_placement", function()
            return true
        end)
        local d = {
            type = "deploy_place",
            player_key = "player2",
            context = {},
            callback = function(choice)
                table.insert(placed, choice)
            end,
        }
        State.pending_decision = d
        local ans = Bot.decision_answers(d)[1]
        assert.is_truthy(ans, "PRECONDITION: a legal deploy point")
        ans.deliver(d)
        assert.is_truthy(late_cb, "the claim is asynchronous here")
        -- Meanwhile the table went away (another prompt took the slot).
        State.pending_decision = { type = "mulligan", player_key = "player1", context = {}, callback = function() end }
        late_cb(true, "g_std")
        assert.are.same({}, placed)
        assert.are.same({ "g_std" }, returned)
    end)
end)

describe("S81 verifier -- F-13: the standee goes to the point that is SENT", function()
    it("a refused first point: the standee lands where the answer says it is", function()
        State.current_phase = "deploy"
        State.round = 1
        State.bot_players = { player2 = true }
        State.deployment_zone = { player1 = 4, player2 = 1 }
        State.deploy_state = {
            sub_phase = "placing",
            staged = { player1 = {}, player2 = { { card_name = "Boneclaw Raider" } } },
        }
        local placed, moves = {}, {}
        local standee = {
            getGUID = function()
                return "g_std"
            end,
            setPosition = function(p)
                table.insert(moves, p)
            end,
        }
        stub(Bridge, "claim_standee_for_card", function(_, _, _, cb)
            cb(true, "g_std")
        end)
        stub(_G, "getObjectFromGUID", function(g)
            return g == "g_std" and standee or nil
        end)
        stub(Bridge, "return_standee_to_origin", function()
            return true
        end)
        local first = Bot.deploy_points("player2", "Boneclaw Raider", 1)[1]
        assert.is_truthy(first, "PRECONDITION")
        local real_validate = Bridge.validate_placement
        stub(Bridge, "validate_placement", function(pk, p, obj, name)
            if obj and p[1] == first[1] and p[3] == first[3] then
                return false, "spec: overhang"
            end
            return real_validate(pk, p, obj, name)
        end)
        local d = {
            type = "deploy_place",
            player_key = "player2",
            context = {},
            callback = function(choice)
                table.insert(placed, choice)
            end,
        }
        State.pending_decision = d
        Bot.decision_answers(d)[1].deliver(d)
        assert.are.equal(1, #placed)
        assert.are.equal(1, #moves)
        assert.are.same(placed[1].position, moves[1])
    end)
end)
