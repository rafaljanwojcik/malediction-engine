-- S152 (stage 2 S-B): the REMOTE seat -- a bot seat whose choices a chat
-- agent makes (docs/progress/phase_4b.md; docs/dev/agent_bridge.md, the
-- stage-2 tasks 1 and 2 and the owner's decisions 1-4).
--
-- A remote seat stays on the bot roster (`State.is_bot`), so the PHYSICAL
-- gates (dice, carries, drops, the seat-click guard) are the bot's; every
-- CHOICE read asks `State.bot_picks` (a bot seat that is not remote) and
-- raises the human seat's prompt, which Bot.tick hands to a pluggable sink
-- (`Bot.remote_sink`) and resolves through the human door with the agent's
-- answer (`Bot.remote_answer`), checked first. Nothing answers for the
-- agent: a stalled agent leaves the game waiting until the take-over
-- (`Bot.remote_take_over`).
--
-- Sections: S the State API; T the tick and the sink; C one example per
-- CHOICE read of the audit (each names the read it fences; each mutation of
-- phase_4b.md's table turns its example red); V the value check; R save and
-- reload. The whole-game fence (no bot chooser fires for the remote seat in
-- a scripted headless game) is spec/s152_remote_harness_spec.lua.
--
-- Every fixture unit is a REAL CARD_DB row.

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

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- 12 HP
local WARD = "Ward of Valcaris" -- swift, 3 echo, prevent 5
local OUTBURST = "Brutal Outburst" -- proactive swift, 2 echo, 2 damage
local GRIZA = "Griza, Lingering Wound" -- seeker: Soul Sacrifice
local ACC = "Liastrum Accumulator" -- Catalyst 2
local HEAL = "Healing Light" -- channel 2
local MASHR = "Mashr" -- Convoke Fallen 1
local DAA = "Dead-at-Arms" -- basic Fallen
local DEFILER = "Barrow Defiler" -- Necrophage
local BOAR = "Cursehost Boar" -- unit, 2 echo
local BARTER = "Barter" -- channel 1
local DIEHARD = "Diehard" -- swift 3

local saved = {}
local said

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local function powner()
    return State.pending_decision and State.pending_decision.player_key or nil
end

---Blue (player2) is the remote seat; Red (player1) is a human seat.
---The fixture provider (D3: a provider is required; S-C installs the real
---one): the action menu's "end", else a decline.
local function default_provider(item)
    local d = item and item.decision
    if d and d.type == "action_choose_action" then
        return { { label = "end the activation", kind = "end", value = "end" } }
    end
    return { { label = "decline", kind = "decline", value = "decline" } }
end

local function remote_blue()
    local ok, why = Bot.set_remote("player2", true)
    assert(ok, "set_remote refused: " .. tostring(why))
    Bot.set_remote_options(default_provider)
    -- the specs drive Bot.tick by hand: park the loop set_seat started
    Bot.stop()
    State.set_bot_driving(true)
end

---Blue's REAL action menu, raised by the engine: Blue's Raider activated, Red's
---Raider far away (out of reach). Returns the decision table.
local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    activate("T")
    Phases._prompt_action()
    assert(ptype() == "action_choose_action" and powner() == "player2", "fixture: Blue's menu")
    return State.pending_decision
end

---The packets the sink received, in order.
local sent

local function attach_sink()
    sent = {}
    Bot.set_remote_sink(function(p)
        table.insert(sent, p)
    end)
end

---Bot.answers calls, by seat (the bot deciding: never for a remote item).
local answers_for

local function spy_answers()
    answers_for = {}
    local real = Bot.answers
    stub(Bot, "answers", function(item)
        local pk = item and item.pk or "?"
        answers_for[pk] = (answers_for[pk] or 0) + 1
        return real(item)
    end)
end

local function tick(n)
    local w
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

---A decision at `pk` (a real type with a plain answer), recording each answer.
local function raise(pk, got, opts)
    opts = opts or {}
    card_unit("u_" .. pk, pk, { pk == "player1" and -10 or 10, 1, 0 }, RAIDER)
    local d
    d = {
        type = "persist",
        player_key = pk,
        unit_id = "u_" .. pk,
        context = { unit_id = "u_" .. pk, card_name = RAIDER },
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
            if opts.reraise and opts.reraise > 0 then
                opts.reraise = opts.reraise - 1
                raise(pk, got, opts)
            end
        end,
    }
    State.set_pending_decision(d)
    return d
end

---The provider the agent's view module installs (S-C); here, a fixed list.
local function two_options(extra)
    Bot.set_remote_options(function()
        local list = {
            { label = "keep it", value = { persist = false } },
            { label = "persist", value = { persist = true } },
        }
        for _, a in ipairs(extra or {}) do
            table.insert(list, a)
        end
        return list
    end)
end

before_each(function()
    _tts_mock.snapshot()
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
    Phases._move_continuation = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.vs_bot = false
    Bot.remote_sink = nil
    Bot.remote_options = nil
    Bot._remote_reset()
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    sent = {}
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(_G, "broadcastToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    Bot.vs_bot = false
    Bot.remote_sink = nil
    Bot.remote_options = nil
    Bot._remote_reset()
    Bot.REMOTE_SEATS = { player2 = true }
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
-- S. The State API
-- =========================================================================

describe("S152 S -- the remote flag", function()
    it("S1. a remote seat is a bot seat for the physical gates, never for a pick or an automatic answer", function()
        remote_blue()
        assert.is_true(State.is_bot("player2"), "physical gates keep reading is_bot")
        assert.is_true(State.is_remote("player2"))
        assert.is_false(State.bot_picks("player2"))
        -- catches: bot_answers / bot_undriven still reading is_bot (a hook would choose, an undriven decline)
        assert.is_false(State.bot_answers("player2"))
        assert.is_false(State.bot_undriven("player2"))
        State.set_bot_driving(false)
        assert.is_false(State.bot_undriven("player2"), "the loop off: still no automatic decline")
        -- a plain bot seat is unchanged
        State.bot_players.player1 = true
        assert.is_true(State.bot_picks("player1"))
        assert.is_true(State.bot_undriven("player1"))
        State.set_bot_driving(true)
        assert.is_true(State.bot_answers("player1"))
        -- a human seat
        State.bot_players.player1 = nil
        assert.is_false(State.is_remote("player1"))
        assert.is_false(State.bot_picks("player1"))
        assert.is_false(State.is_remote(nil))
    end)

    it("S2. the Reactions toggle never silences a remote seat (the agent's orders decline)", function()
        remote_blue()
        State.players.player2.swift_prompts = false
        -- catches: swift_prompts_on without its remote term
        assert.is_true(State.swift_prompts_on("player2"))
        State.players.player1.swift_prompts = false
        assert.is_false(State.swift_prompts_on("player1"), "a human seat's toggle still works")
    end)

    it("S3. State.init clears the remote roster (a fresh VM); the new-game reset carries it", function()
        remote_blue()
        local reset_ok = pcall(Setup.reset_for_new_game)
        assert.is_true(reset_ok)
        -- catches: reset_for_new_game dropping the remote roster (game 2 would hand the agent's choices to the bot)
        assert.is_true(State.is_remote("player2"))
        State.init()
        assert.is_false(State.is_remote("player2"))
    end)

    it("S4. Blue only: Red is refused; set_remote makes Blue a Hard bot seat (the take-over level)", function()
        local ok, why = Bot.set_remote("player1", true)
        -- catches: a remote Red (owner decision 2)
        assert.is_false(ok)
        assert.is_string(why)
        assert.is_false(State.is_remote("player1"))
        assert.is_false(State.is_bot("player1"))
        remote_blue()
        assert.are.equal("hard", Bot.level("player2"))
        assert.is_true(Bot.vs_bot)
    end)
end)

-- =========================================================================
-- T. The tick and the sink
-- =========================================================================

describe("S152 T -- a remote seat's decision goes to the sink, once, and waits", function()
    it("T1. one hand-off per decision (the real action menu); 1000 ticks deliver nothing, never ask the bot", function()
        remote_blue()
        attach_sink()
        spy_answers()
        local d = blue_menu()
        local words = {}
        for _ = 1, 1000 do
            local w = tick()
            words[w] = (words[w] or 0) + 1
        end
        -- catches: the remote branch missing (the bot answers the agent's prompt)
        assert.are.equal(d, State.pending_decision, "the prompt still waits")
        assert.are.equal("T", State.current_activation.unit_id)
        assert.are.equal(1, #sent, "one hand-off")
        assert.is_nil(answers_for.player2, "the bot never decided for the remote seat")
        assert.are.equal(1000, words.remote)
        local p = sent[1]
        assert.are.equal("action_choose_action", p.type)
        assert.are.equal("player2", p.seat)
        assert.is_number(p.id)
        assert.is_number(p.gen)
        assert.is_nil(p.refused)
        -- the clock counts the ticks after the hand-off tick
        assert.are.equal(999 * Bot.TICK_SECONDS, Bot.remote_wait_s())
    end)

    it("T2. a die at the remote seat never reaches the sink: the bot rolls it (physical)", function()
        remote_blue()
        attach_sink()
        local got = {}
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player2",
            context = { reason = "test roll" },
            callback = function(v)
                table.insert(got, v)
            end,
        })
        for _ = 1, 20 do
            if #got > 0 then
                break
            end
            tick()
        end
        -- catches: the physical test dropped (the agent asked to roll a die)
        assert.are.equal(0, #sent)
        assert.are.equal(1, #got)
    end)

    it("T2b. the bid tie-break roll and the confirm of a carry are physical too", function()
        remote_blue()
        attach_sink()
        local got = {}
        State.set_pending_decision({
            type = "setup_bid_tiebreak_roll",
            player_key = "player2",
            context = { label = "tie-break" },
            callback = function(v)
                table.insert(got, v)
            end,
        })
        for _ = 1, 20 do
            if #got > 0 then
                break
            end
            tick()
        end
        -- catches: the tie-break term of remote_physical dropped
        assert.are.equal(0, #sent)
        assert.are.equal(1, #got)
        State.pending_decision = nil
        stub(Placement, "drops_open", function()
            return true
        end)
        State.placement = { stage = "terrain_1", turn = 2, pending_drop = { placing_player = "player2" } }
        local confirms = 0
        stub(UI_Decision, "resolve_placement_confirm", function()
            confirms = confirms + 1
            State.placement.pending_drop = nil
        end)
        tick()
        -- catches: the confirm_drop term dropped (the agent asked to confirm its own carry)
        assert.are.equal(1, confirms)
        assert.are.equal(0, #sent)
    end)

    it("T3. a code is delivered once through the human door; a second answer to it is refused", function()
        remote_blue()
        attach_sink()
        Bot.set_remote_options(function()
            return {
                { label = "end the activation", kind = "end", value = "end" },
                { label = "move", kind = "move", value = { action = "move" } },
            }
        end)
        local d = blue_menu()
        tick()
        local p = sent[1]
        assert.are.equal(2, #p.options)
        assert.are.equal("1", p.options[1].code)
        assert.are.equal("end the activation", p.options[1].label)
        local resolved_via = 0
        local real_resolve = UI_Decision.resolve
        stub(UI_Decision, "resolve", function(v)
            resolved_via = resolved_via + 1
            return real_resolve(v)
        end)
        assert.is_true(Bot.remote_answer(p.id, p.gen, { code = "1" }))
        assert.are_not.equal(d, State.pending_decision, "the menu was answered")
        assert.is_nil(State.current_activation, "the activation ended")
        assert.are.equal(1, resolved_via, "the door a human click uses")
        local ok2, why2 = Bot.remote_answer(p.id, p.gen, { code = "1" })
        -- catches: an answer delivered twice
        assert.is_false(ok2)
        assert.is_string(why2)
        assert.are.equal(1, resolved_via)
    end)

    it("T4. a value is shape-checked: an unknown field never reaches the engine; a word is delivered", function()
        remote_blue()
        attach_sink()
        local d = blue_menu()
        tick()
        local p = sent[1]
        local ok, why = Bot.remote_answer(p.id, p.gen, { value = { bogus = true } })
        -- catches: the value check skipped (any table reaches the engine)
        assert.is_false(ok)
        assert.is_string(why)
        assert.are.equal(d, State.pending_decision)
        assert.are.equal(2, #sent, "the refusal is reported to the sink")
        assert.is_true(sent[2].refused)
        assert.are.equal(p.id, sent[2].id, "the same decision, asked again")
        assert.are.equal(1, sent[2].refusals)
        assert.is_true(Bot.remote_answer(p.id, p.gen, { value = "end" }))
        assert.is_nil(State.current_activation)
    end)

    it("T5. a stale id or a wrong generation is refused; nothing is delivered", function()
        remote_blue()
        attach_sink()
        local d = blue_menu()
        tick()
        local p = sent[1]
        local ok1 = Bot.remote_answer(p.id + 1, p.gen, { code = "1" })
        -- catches: the generation check dropped
        local ok2 = Bot.remote_answer(p.id, p.gen - 1, { code = "1" })
        local ok3 = Bot.remote_answer(p.id, p.gen + 1, { code = "1" })
        assert.is_false(ok1)
        assert.is_false(ok2)
        assert.is_false(ok3)
        assert.are.equal(d, State.pending_decision)
        assert.is_true(Bot.remote_answer(p.id, p.gen, { code = "1" }))
        assert.is_nil(State.current_activation)
    end)

    it("T5b. stale answers re-send the current decision, bounded", function()
        remote_blue()
        attach_sink()
        blue_menu()
        tick()
        local p = sent[1]
        for i = 1, 3 * Bot.REMOTE_REFUSAL_CAP do
            Bot.remote_answer(p.id + i, p.gen, { code = "1" })
        end
        -- catches: an unbounded stale re-send (a flood of old answers floods the sink)
        assert.are.equal(1 + Bot.REMOTE_REFUSAL_CAP, #sent)
        assert.is_true(sent[2].stale_answer)
    end)

    it("T6. the engine refusing (the same menu again, straight off the answer) re-reaches the sink", function()
        remote_blue()
        attach_sink()
        spy_answers()
        local d = blue_menu()
        tick()
        -- R is 20" away: the attack is refused and the menu raised again
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { value = { action = "attack", target_id = "R" } }))
        assert.are.equal("action_choose_action", ptype(), "fixture: the engine re-raised the menu")
        assert.are_not.equal(d, State.pending_decision, "fixture: a new table")
        tick()
        assert.are.equal(2, #sent)
        -- catches: a refusal handed to the bot, or not reported
        assert.is_true(sent[2].refused)
        -- S178 round 6 (LIVE05 M1): amended from the bare word "reraised" (it reached the agent as the reason):
        -- the reason is a sentence, with the engine's own refusal line when it said one
        assert.are.equal("string", type(sent[2].reason))
        assert.is_truthy(sent[2].reason:find("^the engine refused it"), sent[2].reason)
        assert.is_nil(sent[2].reason:find("reraised", 1, true))
        assert.are.equal(1, sent[2].refusals)
        assert.is_nil(answers_for.player2)
        assert.is_true(Bot.remote_answer(sent[2].id, sent[2].gen, { value = "end" }))
        assert.is_nil(State.current_activation)
    end)

    it("T6b. (round 6, LIVE05 M1) a move the engine refuses: the reason is the engine's own line", function()
        remote_blue()
        attach_sink()
        local d = blue_menu()
        tick()
        local stubbed = _G.printToAll
        -- 25" away: beyond the Raider's speed
        assert.is_true(
            Bot.remote_answer(sent[1].id, sent[1].gen, { value = { action = "move", destination = { 25, 1, 0 } } })
        )
        assert.are.equal("action_choose_action", ptype(), "fixture: the engine re-raised the menu")
        assert.are_not.equal(d, State.pending_decision, "fixture: a new table")
        local line
        for _, l in ipairs(said) do
            if l:find("^Invalid move: ") then
                line = l
            end
        end
        assert.is_string(line, "fixture: the engine said why")
        tick()
        assert.are.equal(2, #sent)
        assert.is_true(sent[2].refused)
        -- catches: the bare "reraised", or the line lost (the wrapper not reading it, or reading another line)
        assert.are.equal("the engine refused it: " .. line, sent[2].reason)
        -- the chat line still reached the chat once, and printToAll is the spec's own again
        local n = 0
        for _, l in ipairs(said) do
            if l == line then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
        assert.are.equal(stubbed, _G.printToAll)
    end)

    it("T6c. (round 6) the refusal lines the reason reads, and none else", function()
        local RL = Bot._RM.refusal_line
        assert.are.equal("Invalid move: path blocked", RL("Invalid move: path blocked"))
        assert.are.equal(
            "Invalid charge: must land adjacent to an enemy",
            RL("Invalid charge: must land adjacent to an enemy")
        )
        assert.are.equal("Cannot cast Barter: no echo", RL("Cannot cast Barter: no echo"))
        assert.are.equal("Not enough echo to equip X.", RL("Not enough echo to equip X."))
        -- the bounded re-raise: its reason, never the answer echoed back
        assert.are.equal(
            "Barter: not a valid target",
            RL("[decision] action_select_spell_target: Barter: not a valid target ({ targets = M1 }) — re-prompting.")
        )
        assert.is_nil(RL('M1 (Knight) moved 3.0"'))
        assert.is_nil(RL(nil))
        assert.is_nil(RL({}))
        assert.are.equal(
            "the engine refused it and asked the same question again (no reason was given)",
            Bot._RM.reraised_reason({})
        )
        assert.are.equal(
            "the engine refused it: Invalid move: x",
            Bot._RM.reraised_reason({ engine_said = "Invalid move: x" })
        )
    end)

    it("T7. refusals are bounded per decision: past the cap nothing more is delivered or re-sent", function()
        assert.are.equal(16, Bot.REMOTE_REFUSAL_CAP, "the cap the coordinator ruled")
        remote_blue()
        attach_sink()
        local d = blue_menu()
        tick()
        local p = sent[1]
        for _ = 1, Bot.REMOTE_REFUSAL_CAP + 5 do
            Bot.remote_answer(p.id, p.gen, { value = "not a word the engine takes" })
        end
        -- catches: an unbounded refusal loop (or the bot answering at the cap)
        assert.are.equal(1 + Bot.REMOTE_REFUSAL_CAP, #sent)
        assert.is_true(sent[#sent].final)
        local ok, why = Bot.remote_answer(p.id, p.gen, { value = "end" })
        assert.is_false(ok, "the decision waits for the take-over")
        assert.is_string(why)
        tick(50)
        assert.are.equal(d, State.pending_decision)
        assert.are.equal(1 + Bot.REMOTE_REFUSAL_CAP, #sent)
    end)

    it("T7b. the cap is reached on the re-raised path too (each refusal a new table)", function()
        remote_blue()
        attach_sink()
        local got = {}
        raise("player2", got, { reraise = 100 })
        tick()
        for _ = 1, Bot.REMOTE_REFUSAL_CAP + 2 do
            local p = sent[#sent]
            if p.final then
                break
            end
            Bot.remote_answer(p.id, p.gen, { code = "1" })
            tick()
        end
        -- catches: `final` computed only on the same-table path
        assert.is_true(sent[#sent].final)
        assert.are.equal(Bot.REMOTE_REFUSAL_CAP, sent[#sent].refusals)
        local n = #got
        Bot.remote_answer(sent[#sent].id, sent[#sent].gen, { code = "1" })
        assert.are.equal(n, #got)
    end)

    it("T8. an answer that changed nothing (the same table still pending) is reported after the watch", function()
        remote_blue()
        attach_sink()
        Bot.set_remote_options(function()
            return { { label = "nothing", deliver = function() end } }
        end)
        blue_menu()
        tick()
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
        tick(Bot.WATCH_TICKS + 1)
        -- catches: a silent no-op answer leaving the agent never told
        assert.are.equal(2, #sent)
        -- S174 (LD3-1, amended): never a bare "unchanged"; the reason says what the watch saw
        assert.are.equal(
            "unchanged: the answer was carried out, but the same decision was still pending 3 s later",
            sent[2].reason
        )
    end)

    it("T8b. an answer whose effect lands a few ticks later is not refused (the watch is not early)", function()
        remote_blue()
        attach_sink()
        Bot.set_remote_options(function()
            return { { label = "later", deliver = function() end } }
        end)
        local d = blue_menu()
        tick()
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
        tick(Bot.WATCH_TICKS - 2)
        -- the asynchronous delivery lands (a pool standee, a card a frame later)
        assert.are.equal(d, State.pending_decision)
        State.resolve_decision("end")
        tick(10)
        -- catches: the unchanged watch firing before WATCH_TICKS
        assert.are.equal(1, #sent)
    end)

    it("T8c. a second answer while the first is being carried out is refused (never delivered twice)", function()
        remote_blue()
        attach_sink()
        local delivered = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "slow",
                    deliver = function()
                        delivered = delivered + 1
                    end,
                },
            }
        end)
        blue_menu()
        tick()
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
        tick(2)
        local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" })
        -- catches: the already-delivered guard dropped
        assert.is_false(ok)
        assert.is_string(why)
        assert.are.equal(1, delivered)
    end)

    it("T8d. an answer given from inside a delivery is refused (the re-entrancy guard)", function()
        remote_blue()
        attach_sink()
        local inner = nil
        local delivered = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "re-enter",
                    deliver = function()
                        delivered = delivered + 1
                        local p = sent[#sent]
                        inner = { Bot.remote_answer(p.id, p.gen, { code = "1" }) }
                    end,
                },
            }
        end)
        blue_menu()
        tick()
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
        -- catches: R.delivering written but never read
        assert.is_false(inner[1])
        assert.are.equal(1, delivered)
    end)

    it("T8e. a late Blue answer never resolves another seat's prompt (the pending guard)", function()
        remote_blue()
        attach_sink()
        blue_menu()
        tick()
        local p = sent[1]
        -- Red's prompt displaces Blue's menu
        State.pending_decision = nil
        local red = {}
        raise("player1", red)
        local ok = Bot.remote_answer(p.id, p.gen, { value = "end" })
        -- catches: the "decision no longer pending" guard dropped (Blue's answer resolves Red's prompt)
        assert.is_false(ok)
        assert.are.equal(0, #red)
        assert.are.equal("player1", powner())
    end)

    it("T9. no sink: nothing is sent and nothing answers; attaching one sends the waiting decision once", function()
        remote_blue()
        spy_answers()
        local d = blue_menu()
        tick(30)
        assert.are.equal(d, State.pending_decision)
        assert.is_nil(answers_for.player2)
        attach_sink()
        tick(5)
        -- catches: a decision raised before the sink attached never re-sent
        assert.are.equal(1, #sent)
    end)

    it("T9b. no option provider: nothing is sent (the provider is required); installing one sends", function()
        local ok = Bot.set_remote("player2", true)
        assert.is_true(ok)
        Bot.stop()
        attach_sink()
        blue_menu()
        tick(10)
        -- catches: a packet with no options (bid, mulligan, placement unanswerable)
        assert.are.equal(0, #sent)
        Bot.set_remote_options(default_provider)
        tick()
        assert.are.equal(1, #sent)
        assert.are.equal(1, #sent[1].options)
    end)

    it("T10. a sink that throws never breaks the tick, and the decision keeps waiting", function()
        remote_blue()
        Bot.set_remote_sink(function()
            error("transport down")
        end)
        local d = blue_menu()
        local ok = pcall(tick, 10)
        assert.is_true(ok)
        assert.are.equal(d, State.pending_decision)
    end)

    it("T11. remote_answer never throws, whatever it is sent", function()
        remote_blue()
        attach_sink()
        raise("player2", {})
        tick()
        for _, args in ipairs({
            {},
            { "x" },
            { sent[1].id, sent[1].gen },
            { sent[1].id, sent[1].gen, 5 },
            { sent[1].id, sent[1].gen, { code = {} } },
            { sent[1].id, sent[1].gen, { value = { target_id = "nobody" } } },
        }) do
            local ok, res = pcall(Bot.remote_answer, args[1], args[2], args[3])
            assert.is_true(ok, "threw on " .. tostring(#args) .. " args")
            assert.is_false(res)
        end
    end)

    it("T12. nothing the agent sends is printed (refused answers say nothing in chat)", function()
        remote_blue()
        attach_sink()
        raise("player2", {})
        tick()
        local before = #said
        Bot.remote_answer(sent[1].id, sent[1].gen, { value = { card_name = "SECRET-WORD-123" } })
        Bot.remote_answer(sent[1].id, sent[1].gen, { value = "SECRETWORD" })
        Bot.remote_answer(sent[1].id + 9, sent[1].gen, { code = "SECRETCODE" })
        for i = before + 1, #said do
            assert.is_nil(said[i]:find("SECRET", 1, true), said[i])
        end
    end)

    it("T14. the wait clock reads 0 once the agent's decision is gone (the other seat's turn)", function()
        remote_blue()
        attach_sink()
        raise("player2", {})
        tick(10)
        assert.is_true(Bot.remote_wait_s() > 0)
        State.pending_decision = nil
        raise("player1", {})
        tick(5)
        -- catches: a stale clock (the popup would count while Red decides)
        assert.are.equal(0, Bot.remote_wait_s())
        assert.is_nil(Bot.save_fields().bot_remote.pending)
    end)

    it("T13. a human seat and a plain bot seat are unchanged (the never-answers-a-human fence)", function()
        attach_sink()
        spy_answers()
        local got = {}
        raise("player2", got)
        assert.are.equal("idle", tick())
        assert.are.equal(0, #got)
        assert.are.equal(0, #sent)
        State.bot_players.player2 = true
        tick()
        -- a plain bot seat: the bot answers, the sink never hears of it
        assert.is_true((answers_for.player2 or 0) >= 1)
        assert.are.equal(1, #got)
        assert.are.equal(0, #sent)
    end)

    it("T15. the provider's rows reach the packet as copies, codes after the tried filter, stable per id", function()
        remote_blue()
        attach_sink()
        local live = { 1.5, 1.1, -2 }
        Bot.set_remote_options(function()
            return {
                { label = "old", kind = "end", value = "end", tried = true },
                {
                    label = "move there",
                    kind = "move",
                    target = "R",
                    card = "Healing Light",
                    skill = "Heal",
                    x = 1.5,
                    z = -2,
                    value = { action = "move", destination = live },
                },
                { label = "end the activation", kind = "end", value = "end" },
            }
        end)
        blue_menu()
        tick()
        local o = sent[1].options
        -- catches: the tried filter dropped (code 1 would be a spent answer)
        assert.are.equal(2, #o)
        assert.are.equal("1", o[1].code)
        assert.are.equal("move there", o[1].label)
        -- catches: rows cut to { code, label }
        assert.are.equal("move", o[1].kind)
        assert.are.equal("R", o[1].target)
        assert.are.equal("Healing Light", o[1].card)
        assert.are.equal("Heal", o[1].skill)
        assert.are.equal(1.5, o[1].x)
        assert.are.equal(-2, o[1].z)
        assert.are.same({ action = "move", destination = { 1.5, 1.1, -2 } }, o[1].value)
        assert.is_false(rawequal(o[1].value.destination, live), "a copy, not the engine's table")
        Bot.remote_answer(sent[1].id, sent[1].gen, { value = { bogus = 1 } })
        assert.are.same(sent[1].options, sent[2].options, "the codes stay the same for one id")
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "2" }))
        assert.is_nil(State.current_activation)
    end)

    it("T17. codes stay the same across re-sends of one id (the provider is asked once per id)", function()
        remote_blue()
        attach_sink()
        local calls = 0
        Bot.set_remote_options(function()
            calls = calls + 1
            if calls == 1 then
                return {
                    { label = "end the activation", kind = "end", value = "end" },
                    { label = "decline", value = "decline" },
                }
            end
            return { { label = "decline", value = "decline" }, { label = "end the activation", value = "end" } }
        end)
        blue_menu()
        tick()
        Bot.remote_answer(sent[1].id, sent[1].gen, { value = { bogus = 1 } })
        Bot.remote_answer(sent[1].id + 5, sent[1].gen, { code = "1" })
        -- catches: the options re-enumerated on a re-send (code 1 would change meaning)
        assert.are.equal(3, #sent)
        assert.are.equal(1, calls)
        assert.are.same(sent[1].options, sent[2].options)
        assert.are.same(sent[1].options, sent[3].options)
    end)

    it("T18. no function reaches a packet row (deliver and before stay in the engine)", function()
        remote_blue()
        attach_sink()
        Bot.set_remote_options(function()
            return {
                { label = "carry", deliver = function() end, before = function() end, value = "end" },
            }
        end)
        blue_menu()
        tick()
        local function walk(v, depth)
            assert.is_true(depth < 20)
            -- catches: a row's deliver / before copied into the packet
            assert.are_not.equal("function", type(v))
            if type(v) == "table" then
                for k, x in pairs(v) do
                    walk(k, depth + 1)
                    walk(x, depth + 1)
                end
            end
        end
        walk(sent[1], 0)
        assert.is_nil(sent[1].options[1].deliver)
        assert.is_nil(sent[1].options[1].before)
    end)

    it("T19. a stale answer after the decision is gone sends nothing as current", function()
        remote_blue()
        attach_sink()
        blue_menu()
        tick()
        local p = sent[1]
        State.pending_decision = nil
        raise("player1", {})
        Bot.remote_answer(p.id, p.gen + 7, { code = "1" })
        -- catches: RM.stale re-sending a decision that is no longer pending
        assert.are.equal(1, #sent)
    end)

    it("T20. a value matching one row runs as that row (its card capture, its tried mark); else refused", function()
        remote_blue()
        attach_sink()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("A", "player2", { 3, 1, 0 }, RAIDER, 4)
        card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
        State.players.player2.hand = { HEAL }
        State.players.player2.echo = 10
        activate("T")
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype())
        local captures = 0
        stub(Bot, "find_card_object", function()
            return {
                getGUID = function()
                    return "card-guid-1"
                end,
            }
        end)
        stub(Bridge, "capture_spell_drop", function()
            captures = captures + 1
        end)
        -- the real provider: the bot's own rows (the spell row's physical step is its `before`)
        Bot.set_remote_options(function(item)
            return Bot.answers(item)
        end)
        tick()
        local spell_row = nil
        for _, o in ipairs(sent[1].options) do
            if type(o.value) == "table" and o.value.action == "spell" and o.value.card_name == HEAL then
                spell_row = o
            end
        end
        assert.is_table(spell_row, "fixture: the bot lists the cast")
        local ok_move, why = Bot.remote_answer(sent[1].id, sent[1].gen, { value = { action = "move" } })
        -- catches: a menu with a physical `before` row taking a raw value
        assert.is_false(ok_move)
        assert.is_truthy(why:find("option code", 1, true))
        local p = sent[#sent]
        local ok = Bot.remote_answer(p.id, p.gen, { value = { action = "spell", card_name = HEAL } })
        -- catches: the value resolved logically (no capture: the card never leaves the hand)
        assert.is_true(ok)
        assert.are.equal(1, captures)
    end)

    it("T16. no packet field is an engine table (hidden information: no live context, no hand)", function()
        remote_blue()
        attach_sink()
        State.players.player2.hand = { HEAL, BOAR }
        local d = blue_menu()
        tick()
        local p = sent[1]
        -- catches: the raw context forwarded (a live table: the mulligan's is the hand)
        assert.is_nil(p.context)
        local engine =
            { d, d.context, State.players.player1, State.players.player2, State.units, State.players.player2.hand }
        for _, u in pairs(State.units) do
            table.insert(engine, u)
        end
        local function walk(v, depth)
            assert.is_true(depth < 20)
            assert.are_not.equal("function", type(v))
            if type(v) == "table" then
                for _, e in ipairs(engine) do
                    assert.is_false(rawequal(v, e), "a packet field is an engine table")
                end
                for k, x in pairs(v) do
                    walk(k, depth + 1)
                    walk(x, depth + 1)
                end
            end
        end
        walk(p, 0)
    end)
end)

describe("S152 W -- turn steps and physical deliveries take codes only", function()
    local function blue_placement()
        stub(Placement, "drops_open", function()
            return true
        end)
        State.placement = { stage = "terrain_1", turn = 2 }
    end

    it("W1. a value for a turn step (placement) is refused; a code is delivered", function()
        remote_blue()
        attach_sink()
        local skipped = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "skip terrain",
                    deliver = function()
                        skipped = skipped + 1
                    end,
                },
            }
        end)
        blue_placement()
        tick()
        assert.are.equal("placement", sent[1].type)
        local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { value = "skip" })
        -- catches: a value delivered to a turn step (Bot._resolve with nothing pending)
        assert.is_false(ok)
        assert.is_truthy(why:find("option code", 1, true))
        assert.are.equal(0, skipped)
        assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
        assert.are.equal(1, skipped)
    end)

    it("W1b. a value for a turn step is refused even when no row carries a delivery", function()
        remote_blue()
        attach_sink()
        Bot.set_remote_options(function()
            return { { label = "skip terrain", value = "skip" } }
        end)
        blue_placement()
        tick()
        local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { value = "skip" })
        -- catches: the turn-step rule dropped (only the row rule left)
        assert.is_false(ok)
        assert.is_truthy(why:find("option code", 1, true))
    end)

    it("W2. a turn step that is no longer Blue's refuses the old answer (no carry runs)", function()
        remote_blue()
        attach_sink()
        local skipped = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "skip terrain",
                    deliver = function()
                        skipped = skipped + 1
                    end,
                },
            }
        end)
        blue_placement()
        tick()
        -- Red's turn now, and Red a bot seat: another item is in front of the loop
        State.placement.turn = 1
        State.bot_players.player1 = true
        local ok = Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" })
        -- catches: an answer to a turn step not re-checked against Bot.next_item
        assert.is_false(ok)
        assert.are.equal(0, skipped)
    end)

    it("W3. an old game's answer never runs in a new game (the game epoch)", function()
        remote_blue()
        attach_sink()
        local skipped = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "skip terrain",
                    deliver = function()
                        skipped = skipped + 1
                    end,
                },
            }
        end)
        blue_placement()
        tick()
        local p = sent[1]
        -- a new game in the same session (the roster carried, the same placement step)
        local bots, remotes = State.bot_players, State.remote_players
        State.init()
        State.bot_players, State.remote_players = bots, remotes
        -- the same public state as before, so only the game epoch tells the games apart
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].hand = {}
            State.players[pk].echo = 20
        end
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        blue_placement()
        local it = Bot.next_item()
        assert.are.equal("placement", it and it.kind, "fixture: the same step")
        local ok = Bot.remote_answer(p.id, p.gen, { code = "1" })
        -- catches: an item of the old game still answerable
        assert.is_false(ok)
        assert.are.equal(0, skipped)
    end)

    local code_only = {}
    for ty in pairs(Bot.REMOTE_CODE_ONLY) do
        table.insert(code_only, ty)
    end
    table.sort(code_only)
    it("W4a. the code-only list is the one the fix round named", function()
        -- catches: a type dropped from the list (each one below must refuse a value)
        assert.are.same({
            "deploy_equip_select",
            "deploy_equip_target",
            "deploy_place",
            "deploy_swap_source",
            "deploy_swap_target",
            "deployment_zone_choice",
            "initiative_bid_challenger",
            "initiative_bid_holder",
            "knockback_decision",
            "pull_decision",
            "setup_bid",
        }, code_only)
    end)
    for _, ty in ipairs(code_only) do
        it("W4. " .. ty .. ": a value is refused (the bot's delivery carries a piece); a code is delivered", function()
            remote_blue()
            attach_sink()
            local got = {}
            card_unit("u2", "player2", { 10, 1, 0 }, RAIDER)
            State.set_pending_decision({
                type = ty,
                player_key = "player2",
                context = { unit_id = "u2" },
                callback = function(v)
                    table.insert(got, v)
                end,
            })
            Bot.set_remote_options(function()
                return { { label = "done", value = "done" } }
            end)
            tick()
            local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { value = { card_name = RAIDER } })
            -- catches: a value resolved logically, the physical card or standee left behind
            assert.is_false(ok)
            assert.is_truthy(why:find("option code", 1, true))
            assert.are.equal(0, #got)
            assert.is_true(Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" }))
            assert.are.same({ "done" }, got)
        end)
    end
end)

describe("S152 W5 -- a row with its own delivery makes the prompt code-only", function()
    it("W5. a value to a prompt whose provider row carries a delivery is refused", function()
        remote_blue()
        attach_sink()
        local got = {}
        raise("player2", got)
        local carried = 0
        Bot.set_remote_options(function()
            return {
                {
                    label = "carry it",
                    deliver = function()
                        carried = carried + 1
                    end,
                },
            }
        end)
        tick()
        local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { value = "decline" })
        -- catches: the dynamic `deliver` term of the code-only rule dropped
        assert.is_false(ok)
        assert.is_truthy(why:find("option code", 1, true))
        assert.are.equal(0, #got)
        assert.are.equal(0, carried)
    end)
end)

describe("S152 K -- the take-over (switch Blue to the built-in bot)", function()
    it("K1. mid-decision: the waiting prompt is answered once, as the bot; a late agent answer is dropped", function()
        remote_blue()
        attach_sink()
        two_options()
        spy_answers()
        local events = {}
        Events.on("on_remote_seat_taken_over", function(data)
            table.insert(events, data)
        end)
        local got = {}
        raise("player2", got)
        tick(3)
        local p = sent[1]
        assert.is_true(Bot.remote_take_over("player2"))
        assert.are.equal(p.gen + 1, Bot.remote_status().gen, "a late answer is dropped by generation")
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.is_bot("player2"), "still a bot seat")
        assert.are.equal("hard", Bot.level("player2"))
        Bot.stop()
        State.set_bot_driving(true)
        tick()
        assert.are.equal(1, #got, "the bot answered the waiting prompt")
        assert.is_true((answers_for.player2 or 0) >= 1)
        -- catches: the generation not bumped (a late agent answer still lands)
        local ok = Bot.remote_answer(p.id, p.gen, { code = "2" })
        assert.is_false(ok)
        assert.are.equal(1, #got)
        assert.are.equal(1, #events, "ONE event the UI can show")
        assert.are.equal("player2", events[1].player_key)
    end)

    it("K2. idempotent and final for this game: no second event; the seat cannot go remote again", function()
        remote_blue()
        local events = 0
        Events.on("on_remote_seat_taken_over", function()
            events = events + 1
        end)
        assert.is_true(Bot.remote_take_over("player2"))
        -- catches: a second event, or a second generation bump
        local gen = Bot.remote_status().gen
        assert.is_false(Bot.remote_take_over("player2"))
        assert.are.equal(1, events)
        assert.are.equal(gen, Bot.remote_status().gen)
        local ok = Bot.set_remote("player2", true)
        assert.is_false(ok, "no switching back to the agent without a new game")
        assert.is_false(State.is_remote("player2"))
    end)

    it("K2b. final is per game: a NEW game may arm the seat again", function()
        remote_blue()
        assert.is_true(Bot.remote_take_over("player2"))
        State.init()
        -- catches: `final` kept across games (the epoch test dropped)
        assert.is_true((Bot.set_remote("player2", true)))
        assert.is_true(State.is_remote("player2"))
    end)

    it("K3. mid-carry: the take-over leaves the bot's carry in flight", function()
        remote_blue()
        attach_sink()
        local carry = { guid = "g1", pk = "player2", ticks = 0 }
        Bot._carrying = carry
        assert.is_true(Bot.remote_take_over("player2"))
        -- catches: a take-over that drops the latch (the piece left in the air)
        assert.are.equal("carrying", tick())
        assert.are.equal(carry, Bot._carrying)
        Bot._carrying = nil
    end)

    it("K3b. during the other seat's turn: Red's prompt stays a human's", function()
        remote_blue()
        attach_sink()
        local got = {}
        raise("player1", got)
        assert.is_true(Bot.remote_take_over("player2"))
        Bot.stop()
        assert.are.equal("idle", tick())
        assert.are.equal(0, #got)
        assert.are.equal(0, #sent)
    end)

    it("K4. a take-over of a seat that is not remote is refused and fires nothing", function()
        local events = 0
        Events.on("on_remote_seat_taken_over", function()
            events = events + 1
        end)
        assert.is_false(Bot.remote_take_over("player2"))
        assert.is_false(Bot.remote_take_over("player1"))
        assert.are.equal(0, events)
        assert.is_false(State.is_bot("player2"))
    end)

    it("K5. the gave-up line for an agent seat never tells the player to click the toggle", function()
        remote_blue()
        attach_sink()
        Bot._last_action = { label = "value", type = "persist", seat = "player2" }
        State._decision_gave_up = "persist"
        State._decision_gave_up_reason = "test"
        State._decision_gave_up_count = (State._decision_gave_up_count or 0) + 1
        tick()
        -- catches: STUCK_HINT ("click the HUD toggle") on an agent seat
        for _, l in ipairs(said) do
            assert.is_nil(l:find("toggle", 1, true), l)
        end
    end)

    it("K6. an agent seat reads Agent in every seat label", function()
        remote_blue()
        -- catches: "Blue (Bot, Hard)" for the agent
        assert.are.equal("Blue (Agent)", Bot.seat_label("player2"))
        assert.are.equal("Agent", Bot.level_word("player2"))
        assert.are.equal("Blue: Agent", UI_Engine.bot_toggle_label())
        assert.are.equal("Blue (Agent) is thinking...", UI_Decision.bot_thinking_text("player2"))
        Bot.remote_take_over("player2")
        assert.are.equal("Blue (Bot)", Bot.seat_label("player2"))
    end)
end)

describe("S152 X -- the remote flag never outlives the agent seat", function()
    it("X0. is_remote requires the bot roster; disarming the seat or the mode clears the flag", function()
        remote_blue()
        State.bot_players.player2 = nil
        -- catches: the contradictory cell (is_bot false, is_remote true)
        assert.is_false(State.is_remote("player2"))
        remote_blue()
        Bot.set_seat("player2", false)
        assert.is_nil(State.remote_players.player2)
        remote_blue()
        Bot.set_mode(false)
        assert.is_nil(State.remote_players.player2)
    end)

    it("X1. an agent game, then the plain Clash button, then a save and a reload: Blue is human", function()
        remote_blue()
        Bot.on_standard_mode()
        -- catches: on_standard_mode leaving the remote roster
        assert.is_false(State.is_remote("player2"))
        assert.is_false(State.is_bot("player2"))
        assert.is_nil(State.remote_players.player2)
        assert.is_nil(Bot.save_fields().bot_remote)
        -- a stale save field without the vs-Bot mode never arms a seat
        State.current_phase = "action"
        Bot.after_load({ bot_remote = { seat = "player2", gen = 3, seq = 9 } }, true)
        assert.is_false(State.is_bot("player2"))
        assert.is_false(State.is_remote("player2"))
        -- catches: the load writing the flag anyway (a later toggle would make Blue an agent seat)
        assert.is_nil(State.remote_players.player2)
    end)

    it("X2. an agent game, then an Easy bot game: the Easy bot answers Blue", function()
        remote_blue()
        stub(Setup, "start_standard", function() end)
        Bot.setup_vs_bot(nil, "easy")
        Bot.stop()
        State.set_bot_driving(true)
        attach_sink()
        spy_answers()
        local got = {}
        raise("player2", got)
        tick()
        -- catches: setup_vs_bot leaving the remote flag (the agent's sink gets the Easy bot's game)
        assert.is_false(State.is_remote("player2"))
        assert.are.equal("easy", Bot.level("player2"))
        assert.are.equal(0, #sent)
        assert.are.equal(1, #got)
    end)

    it("X3. the HUD toggle on an agent seat is the take-over; nothing puts a human seat back on the roster", function()
        remote_blue()
        stub(UI, "setAttribute", function() end)
        local events = 0
        Events.on("on_remote_seat_taken_over", function()
            events = events + 1
        end)
        onBotSeatToggle(nil)
        -- catches: the toggle turning the agent seat into a human silently (or leaving is_remote)
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.is_bot("player2"))
        assert.are.equal(1, events)
        -- the toggle again: a plain bot seat becomes a human seat
        onBotSeatToggle(nil)
        assert.is_false(State.is_bot("player2"))
        -- a late take-over never re-arms the human's seat
        assert.is_false(Bot.remote_take_over("player2"))
        assert.is_false(State.is_bot("player2"))
    end)

    it("X4. after_load arms the remote seat only for a vs-Bot save of a remote game", function()
        State.current_phase = "action"
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "hard" }, bot_remote = { seat = "player2" } }, true)
        assert.is_true(State.is_remote("player2"))
        Bot.stop()
        State.init()
        Bot.after_load({ vs_bot = true, bot_levels = { player2 = "hard" } }, true)
        assert.is_false(State.is_remote("player2"))
    end)
end)

-- =========================================================================
-- C. One example per CHOICE read (docs/progress/phase_4b.md)
-- =========================================================================

---A spy on an engine hook field: records the seats it was asked for.
local function spy_hook(tbl, key, ret)
    local seen = {}
    stub(tbl, key, function(pk)
        table.insert(seen, pk)
        return ret
    end)
    return seen
end

describe("S152 C -- the choice reads raise the human prompt for a remote seat", function()
    it("C1. spells_swift.lua responder_is_bot: a reaction window is a swift_reaction prompt", function()
        remote_blue()
        local asked = spy_hook(SpellsSwift, "bot_reaction_chooser", nil)
        card_unit("actor", "player1", { 20, 1, 20 }, RAIDER)
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER, 4)
        activate("actor")
        State.players.player2.hand = { WARD }
        local done = { n = 0 }
        Combat.apply_damage("mine", 6, { source = "attack", source_unit_id = "actor" }, function()
            done.n = done.n + 1
        end)
        -- catches: responder_is_bot reading is_bot (the bot reacts silently for the agent)
        assert.are.equal("swift_reaction", ptype())
        assert.are.equal("player2", powner())
        assert.are.same({}, asked)
        assert.are.equal(0, done.n, "the hit waits for the answer")
    end)

    it(
        "C2. spells_swift.lua bot_seat (quiet point): the proactive window is raised, the chooser never asked",
        function()
            remote_blue()
            local asked = spy_hook(SpellsSwift, "bot_proactive_chooser", nil)
            card_unit("actor", "player1", { 20, 1, 20 }, RAIDER, 2)
            card_unit("mine", "player2", { -20, 1, -20 }, RAIDER)
            activate("actor")
            State.players.player2.hand = { OUTBURST }
            local raised = SpellsSwift.offer_proactive_window("player1", "actor", {
                on_pass = function() end,
                on_cast = function() end,
            })
            -- catches: the quiet-point read on is_bot (no prompt, the bot's chooser decides)
            assert.is_true(raised)
            assert.are.equal("proactive_swift_window", ptype())
            assert.are.equal("player2", powner())
            assert.are.same({}, asked)
        end
    )

    it("C3. spells_swift.lua offer_step_swifts: a remote seat is offered the step's swift", function()
        remote_blue()
        card_unit("actor", "player1", { 20, 1, 20 }, RAIDER, 2)
        card_unit("mine", "player2", { -20, 1, -20 }, RAIDER)
        activate("actor")
        State.players.player2.hand = { OUTBURST }
        local finished = 0
        SpellsSwift.offer_activation_start_swifts("player1", "actor", function()
            finished = finished + 1
        end)
        -- catches: the step offer skipping every bot seat, remote included
        assert.are.equal("proactive_swift_window", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal("activation_start", State.pending_decision.context.step)
        assert.are.equal(0, finished)
    end)

    it("C4. spells_swift.lua enforce_balance: the remote opponent picks its own discards", function()
        remote_blue()
        local asked = spy_hook(SpellsSwift, "bot_enforce_discard", nil)
        card_unit("sm", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player1", { 14, 1, 14 }, RAIDER)
        Engagement.update()
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        local r = Actions.begin_activation("sm")
        assert(r and r.valid, "activation refused")
        State.players.player1.hand = { "Enforce Balance", "Shatter", "Shatter" }
        State.players.player1.echo = 5
        State.players.player2.hand = { "Rites of Might", "Second Wind", "Momentum Weaver", BOAR, HEAL }
        stub(Phases, "_prompt_action", Phases._prompt_action)
        Phases._prompt_action()
        assert.are.equal("proactive_swift_window", ptype(), "fixture: Red's quiet-point window")
        assert.are.equal("player1", powner())
        State.resolve_decision({ card_name = "Enforce Balance" })
        -- catches: the opponent read on is_bot (the first sorted card discarded, no prompt)
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal(5, #State.players.player2.hand)
        assert.are.same({}, asked)
    end)

    it("C5. legacies.lua Essence Burst: two candidates ask the remote seat", function()
        remote_blue()
        local asked = spy_hook(Legacies, "bot_essence_target", nil)
        Legacies._register_essence_burst("player2")
        card_unit("a1", "player2", { 0, 1, 0 }, RAIDER, 5)
        card_unit("e1", "player1", { 1.6, 1, 0 }, RAIDER)
        card_unit("e2", "player1", { -1.6, 1, 0 }, RAIDER)
        Engagement.update()
        Events.fire("on_spell_resolved", {
            player_key = "player2",
            card_name = HEAL,
            spell_cost = 2,
            healed_ids = { "a1" },
        })
        -- catches: `#now == 1 or is_bot` (the remote seat's target picked silently)
        assert.are.equal("essence_burst", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal(12, State.units.e1.health)
        assert.are.same({}, asked)
    end)

    it("C6. spells.lua _pay_cast_cost_core: Soul Sacrifice is asked, never paid silently", function()
        remote_blue()
        card_unit("griza", "player2", { 0, 1, 0 }, GRIZA)
        card_unit("a1", "player2", { 10, 1, 10 }, RAIDER, 4)
        card_unit("p1u", "player1", { -20, 1, -20 }, RAIDER)
        State.players.player2.echo = 0
        activate("griza")
        table.insert(State.players.player2.hand, HEAL)
        local got = {}
        Spells.play_spell("player2", HEAL, { "a1" }, function(r)
            table.insert(got, r)
        end)
        -- catches: the payment read on is_bot (sacrificed without asking the agent)
        assert.are.equal("soul_sacrifice", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal(0, #got)
    end)

    it("C7. spells.lua offer_catalyst: the remote seat is offered its bearers", function()
        remote_blue()
        card_unit("act", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player2", { 7, 1, 0 }, ACC)
        card_unit("ally", "player2", { 0, 1, 3 }, RAIDER, 4)
        card_unit("p1u", "player1", { -20, 1, -20 }, RAIDER)
        State.players.player2.echo = 0
        activate("act")
        table.insert(State.players.player2.hand, HEAL)
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player2"))
        local got = {}
        Spells.play_spell("player2", HEAL, { "ally" }, function(r)
            table.insert(got, r)
        end)
        -- catches: the catalyst read on is_bot (bearers emptied: no offer)
        assert.are.equal("catalyst", ptype())
        assert.are.equal("player2", powner())
    end)

    it("C8. convoke.lua: a remote seat's trigger is queued without the bot's would-pick hook", function()
        remote_blue()
        local asked = spy_hook(ConvokeFallen, "bot_would_pick", false)
        card_unit("m", "player2", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player1", { 10, 1, 10 }, RAIDER)
        State.players.player2.deck = { DAA }
        local conts = {}
        ConvokeFallen._on_unit_defeated(
            "player2",
            { unit_id = "m", owner = "player2", continuations = conts, in_place = {} }
        )
        -- catches: the convoke read on is_bot (the bot's policy drops the agent's trigger)
        assert.are.equal(1, #conts)
        assert.are.same({}, asked)
    end)

    it("C9. necrophage.lua: a remote seat's trigger is queued without the bot's would-pick hook", function()
        remote_blue()
        local asked = spy_hook(Necrophage, "bot_would_pick", false)
        card_unit("bd", "player2", { 0, 1, 0 }, DEFILER)
        card_unit("e", "player1", { 1.6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "bd" }
        State.players.player1.discard = { BOAR }
        local conts = {}
        Necrophage._on_activation_start("player2", { unit_id = "bd", continuations = conts })
        State.current_activation = nil
        -- catches: the necrophage read on is_bot
        assert.are.equal(1, #conts)
        assert.are.same({}, asked)
    end)

    it("C10. pack_spells_b.lua Demand Confession: the remote caster picks the discard", function()
        remote_blue()
        card_unit("c", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player1", { 10, 1, 10 }, RAIDER)
        activate("c")
        State.players.player2.hand = { BARTER, "Demand Confession" }
        State.players.player1.hand = { DIEHARD, HEAL }
        Spells.play_spell("player2", "Demand Confession", {}, function() end)
        assert.are.equal("demand_confession_reveal", ptype(), "fixture: the remote caster reveals")
        State.resolve_decision({ card_name = BARTER })
        -- catches: `#names == 1 or _is_bot(pk)` (the first sorted card discarded for the agent)
        assert.are.equal("demand_confession_discard", ptype())
        assert.are.equal("player2", powner())
        assert.are.equal(2, #State.players.player1.hand)
    end)

    it("C11. pack_spells_b.lua Triumvirate Liturgy: the remote opponent picks the unit to refresh", function()
        remote_blue()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("e", "player2", { 10, 1, 10 }, RAIDER)
        card_unit("e2", "player2", { 12, 1, 12 }, RAIDER)
        activate("c")
        State.units.e.exhausted = true
        State.units.e2.exhausted = true
        State.players.player1.deck = { HEAL, HEAL }
        State.players.player1.hand = { "Triumvirate Liturgy" }
        Spells.play_spell("player1", "Triumvirate Liturgy", { "refresh" }, function() end)
        -- catches: `#ids == 1 or _is_bot(who)` (the first sorted unit refreshed for the agent)
        assert.are.equal("triumvirate_refresh", ptype())
        assert.are.equal("player2", powner())
        assert.is_true(State.units.e.exhausted and State.units.e2.exhausted)
    end)

    local function triggers(owners)
        local out = {}
        for i, owner in ipairs(owners) do
            table.insert(out, {
                key = "k" .. i,
                owner = owner,
                source_id = "s" .. i,
                label = "trigger " .. i,
                items = {
                    function(done)
                        if done then
                            done()
                        end
                    end,
                },
            })
        end
        return out
    end

    it("C12. events.lua side order: a remote side orders its own triggers (no hook)", function()
        remote_blue()
        local asked = spy_hook(Events, "bot_trigger_order", nil)
        local ordered = nil
        Events._choose_concurrent_order("on_activation_start", triggers({ "player2", "player2" }), function(items)
            ordered = items
        end)
        -- catches: `#list < 2 or is_bot(owner)` (the remote side's order decided silently)
        assert.are.equal("concurrent_trigger_order", ptype())
        assert.are.equal("player2", powner())
        assert.is_nil(ordered)
        assert.are.same({}, asked)
    end)

    it("C13. events.lua side question: a remote initiative seat is asked which side resolves first", function()
        remote_blue()
        State.initiative = "player2"
        local ordered = nil
        Events._choose_concurrent_order("on_activation_start", triggers({ "player1", "player2" }), function(items)
            ordered = items
        end)
        -- catches: `not is_bot(init)` (the side question skipped for the agent)
        assert.are.equal("concurrent_trigger_side", ptype())
        assert.are.equal("player2", powner())
        assert.is_nil(ordered)
    end)

    it("C14. the bot's own reaction and quiet-point choosers refuse a remote seat (defence)", function()
        remote_blue()
        Bot._running = true
        local computed = 0
        local real = Bot.reaction_answers
        stub(Bot, "reaction_answers", function(d)
            computed = computed + 1
            return real(d)
        end)
        -- the quiet-point policy's first step past its gate
        local real_easy = Bot.is_easy
        stub(Bot, "is_easy", function(pk)
            computed = computed + 1
            return real_easy(pk)
        end)
        -- catches: Bot.reaction_choice / proactive_swift_choice gated on is_bot
        assert.is_nil(Bot.reaction_choice("player2", { window_type = "spell_play", available_swifts = { WARD } }))
        assert.is_nil(Bot.proactive_swift_choice("player2", { available_swifts = { OUTBURST } }))
        assert.are.equal(0, computed)
        Bot._running = false
    end)

    it("C15. the bot hooks behind State.bot_answers never choose for a remote seat (definition)", function()
        remote_blue()
        local asked = spy_hook(Legacies, "bot_essence_target", "e1")
        -- catches: bot_answers without its remote exclusion
        assert.is_nil(Legacies._bot_essence_pick("player2", { "e1", "e2" }, 2))
        assert.are.same({}, asked)
        assert.is_false(Spells.bot_may_ask("player2", HEAL))
    end)

    it("C16. an undriven loop never auto-declines for a remote seat (bot_undriven definition)", function()
        remote_blue()
        State.set_bot_driving(false)
        card_unit("act", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("acc", "player2", { 7, 1, 0 }, ACC)
        activate("act")
        -- catches: bot_undriven reading is_bot (the remote seat's Catalyst silently withheld)
        assert.are.same({ "acc" }, Spells.catalyst_bearers("player2"))
    end)
end)

-- =========================================================================
-- V. The value check (the port of adapter.py check_value + bridge.lua clean_value)
-- =========================================================================

describe("S152 V -- the answer shapes", function()
    before_each(function()
        card_unit("u1", "player1", { 0, 1, 0 }, RAIDER)
    end)

    local function ok(v)
        local out = Bot.remote_check_value(v)
        return out
    end

    it("V1. words: only the short list", function()
        for _, w in ipairs({ "end", "decline", "pass", "done", "keep", "accept", "skip", "cancel", "yes", "no" }) do
            assert.are.equal(w, ok(w))
        end
        assert.is_nil(ok("forfeit"))
        assert.is_nil(ok("Decline"))
        assert.is_nil(ok(""))
        assert.is_nil(ok(5))
        assert.is_nil(ok(true))
    end)

    it("V2. tables: known fields only, at most six, never empty", function()
        assert.are.same({ action = "attack", target_id = "u1" }, ok({ action = "attack", target_id = "u1" }))
        assert.is_nil(ok({}))
        assert.is_nil(ok({ persist = true }))
        assert.is_nil(ok({ action = "dance" }))
        assert.is_nil(ok({ [1] = "attack" }))
        assert.is_nil(ok({
            action = "attack",
            target_id = "u1",
            unit_id = "u1",
            card_name = "x",
            skill_name = "y",
            confirmed = true,
            staged_idx = 1,
        }))
    end)

    it("V3. ids name a unit on the board; names are safe characters", function()
        assert.is_nil(ok({ target_id = "nobody" }))
        assert.is_nil(ok({ unit_id = "u1;os.exit()" }))
        assert.are.same({ card_name = "Ward of Valcaris" }, ok({ card_name = "Ward of Valcaris" }))
        assert.is_nil(ok({ card_name = "a\nb" }))
        assert.is_nil(ok({ card_name = string.rep("a", 81) }))
        assert.are.same({ targets = { "u1" } }, ok({ targets = { "u1" } }))
        assert.is_nil(ok({ targets = { "u1", "nobody" } }))
        assert.is_nil(ok({ targets = {} }))
        assert.is_nil(ok({ targets = { "u1", "u1", "u1", "u1", "u1" } }))
    end)

    it("V4. points of 2 or 3 finite numbers read as { x, 1.1, z }", function()
        assert.are.same({ destination = { 1.5, 1.1, -2 } }, ok({ destination = { 1.5, -2 } }))
        assert.are.same({ position = { 1, 1.1, 3 } }, ok({ position = { 1, 9, 3 } }))
        assert.is_nil(ok({ destination = { 1 } }))
        assert.is_nil(ok({ destination = { 0 / 0, 1 } }))
        assert.is_nil(ok({ destination = { math.huge, 1 } }))
        assert.is_nil(ok({ destination = { 1, "2" } }))
        assert.is_nil(ok({ destination = { 1, 2, 3, 4 } }))
    end)

    it("V5. booleans and small whole numbers where the field says so", function()
        assert.are.same({ confirmed = true }, ok({ confirmed = true }))
        assert.is_nil(ok({ confirmed = "true" }))
        assert.are.same({ staged_idx = 3 }, ok({ staged_idx = 3 }))
        assert.is_nil(ok({ staged_idx = 0 }))
        assert.is_nil(ok({ staged_idx = 21 }))
        assert.is_nil(ok({ staged_idx = 1.5 }))
        assert.is_nil(ok({ attack_type = "magic" }))
    end)
end)

-- =========================================================================
-- R. Save and reload
-- =========================================================================

describe("S152 R -- a remote seat across a save and a reload", function()
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        stub(JSON, "encode", function(v)
            n = n + 1
            local key = "S152JSON#" .. n
            store[key] = deep(v)
            return key
        end)
        stub(JSON, "decode", function(s)
            local v = store[s]
            return v ~= nil and deep(v) or nil
        end)
    end)

    ---The S68 S3 recipe (spec/s68_reload_recovery_spec.lua fresh_vm): what a
    ---fresh VM does not have, then onLoad(saved). The module-level sink goes
    ---too: a reload loses the transport (the token is never saved).
    local function round_trip()
        local saved_json = onSave()
        Actions._saved_activation = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        Bot.stop()
        -- a fresh VM: the module's session state is gone too (B2: only the
        -- save can carry the generation and the ids)
        Bot._remote_reset()
        State.bot_players = {}
        State.remote_players = {}
        Bot.vs_bot = false
        State.init()
        onLoad(saved_json)
        Bot.stop()
        State.set_bot_driving(true)
        return saved_json
    end

    local function action_menu_for_blue()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
        State.current_phase = "action"
        State.round = 2
        activate("T")
        Phases._prompt_action()
        assert.are.equal("action_choose_action", ptype(), "fixture")
        assert.are.equal("player2", powner(), "fixture")
    end

    it("R1. what is saved: the seat, the generation, a decision pending -- never the transport", function()
        remote_blue()
        local secret = "tok-SECRET-0123456789"
        Bot.set_remote_sink(function(p)
            return secret .. tostring(p)
        end)
        action_menu_for_blue()
        tick()
        local data = JSON.decode(onSave())
        assert.is_table(data.bot_remote)
        assert.are.equal("player2", data.bot_remote.seat)
        assert.are.equal(Bot.remote_status().gen, data.bot_remote.gen)
        assert.is_true(data.bot_remote.pending)
        -- catches: a sink (the token's holder) written into the save
        local function scan(v, depth)
            assert.is_true(depth < 40)
            if type(v) == "string" then
                assert.is_nil(v:find("SECRET", 1, true))
            elseif type(v) == "function" then
                error("a function in the save")
            elseif type(v) == "table" then
                for k, x in pairs(v) do
                    scan(k, depth + 1)
                    scan(x, depth + 1)
                end
            end
        end
        scan(data, 0)
        assert.is_nil(data.remote_players, "the roster rides beside State, not in it")
    end)

    it(
        "R2. a reload mid-wait re-arms the remote seat; with no sink it waits; attaching re-sends the same step",
        function()
            remote_blue()
            attach_sink()
            spy_answers()
            action_menu_for_blue()
            tick()
            assert.are.equal(1, #sent)
            local before = sent[1]
            round_trip()
            assert.is_true(State.is_remote("player2"), "re-armed")
            assert.is_true(State.is_bot("player2"), "the physical gates still the bot's")
            assert.are.equal("action_choose_action", ptype(), "Flow re-raised the same step")
            assert.is_nil(Bot.remote_sink, "the transport did not survive the reload")
            sent = {}
            tick(40)
            -- catches: the bot answering the agent's prompt while nothing is attached
            assert.are.equal(0, #sent)
            assert.is_nil(answers_for.player2)
            assert.are.equal("action_choose_action", ptype())
            attach_sink()
            tick()
            assert.are.equal(1, #sent)
            local after = sent[1]
            assert.are.equal("action_choose_action", after.type)
            -- catches: the saved generation / ids not read (a fresh VM starts at 0)
            assert.are.equal(before.gen + 1, after.gen, "the saved generation, plus one")
            assert.are.equal(before.id + 1, after.id, "ids carried on from the save, never repeated")
            -- the pre-reload answer is stale
            assert.is_false(Bot.remote_answer(before.id, before.gen, { value = "end" }))
            assert.are.equal("action_choose_action", ptype())
            assert.is_true(Bot.remote_answer(after.id, after.gen, { value = "end" }))
            assert.are_not.equal(State.pending_decision and State.pending_decision.player_key, "player2")
        end
    )

    it("R3. a save with no remote seat loads with none (a two-human or plain vs-Bot save)", function()
        Bot.set_mode(true)
        Bot.stop()
        action_menu_for_blue()
        local data = JSON.decode(onSave())
        assert.is_nil(data.bot_remote)
        round_trip()
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.is_bot("player2"))
    end)

    it("R4. after a take-over the save is a plain vs-Bot game at the take-over level", function()
        remote_blue()
        action_menu_for_blue()
        assert.is_true(Bot.remote_take_over("player2"))
        local data = JSON.decode(onSave())
        assert.is_nil(data.bot_remote)
        round_trip()
        assert.is_false(State.is_remote("player2"))
        assert.is_true(State.is_bot("player2"))
        assert.are.equal("hard", Bot.level("player2"))
        -- catches: the take-over's finality lost by the reload
        assert.are.equal("player2", data.bot_remote_final)
        assert.is_false((Bot.set_remote("player2", true)))
        assert.is_false(State.is_remote("player2"))
    end)
end)
