-- S290: December 2026 FAQ p51 -- one defeat triggers an effect of each player; the player with initiative decides
-- which player's effect resolves first.
--
--   DEATH THROES + BACK FOR MORE: "Q: If Death Throes and Back for More are triggered by the same unit's defeat and
--   are controlled by different players, does the player with initiative determine which player's effect resolves
--   first? A: Yes."
--   IHRENIV + LIENA, WHO DREAMS: "Q: If a unit's defeat triggers both Last Wail and an opponent's Liastrum
--   Transmuter, does the player with initiative determine which player's effect resolves first? A: Yes."
--
-- The `defeat_effect_order` decision is raised at the initiative seat ONLY when both effects are really available
-- on that defeat. Back for More and Liastrum Transmuter are gated by a card in their holder's hand, so the prompt is
-- raised only when the initiative seat is that holder (asking the other seat would tell it the hand; S236's rule
-- for hidden-gated triggers, the open question in docs/decisions.md). A bot seat keeps today's order. Every fixture
-- unit and card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite: ACC 2, POW 4/2, HP 12
local BOAR = "Cursehost Boar" -- Death Throes 3, HP 6
local FALLEN = "Dead-at-Arms" -- Fallen, 3 echo, HP 10
local SPIRIT = "Tragedy of Greed" -- Spirit, Jinx 1, HP 8
local FILLER = "Healing Light"

local saved = {}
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
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local said

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { FILLER, FILLER, FILLER }
    end
    UI_Decision.hide()
    said = {}
    stub(Phases, "_prompt_action", function() end)
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
    Combat._die_override = 15
    Combat._die_override_persist = true
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation opens: " .. tostring(res and res.reason))
end

local function attack(a, t, kind)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end)
    return res
end

---Answers every decision from `answers` (type -> value or function(d)), recording the order as "type" entries;
---`log` also receives "dmg:<unit id>" for every damage dealt to the units in `watch`.
local function drive(answers, watch)
    local log = {}
    local seen = {}
    Events.on("on_damage_dealt", function(p)
        if watch and watch[p.target_id] then
            log[#log + 1] = "dmg:" .. tostring(p.target_id)
        end
    end, { source_id = "spec:s290_dmg", priority = 5 })
    State._decision_auto_resolver = function(d)
        log[#log + 1] = d.type
        seen[#seen + 1] = d
        local a = answers[d.type]
        if type(a) == "function" then
            return a(d)
        end
        return a
    end
    return log, seen
end

local function index_of(log, entry)
    for i, e in ipairs(log) do
        if e == entry then
            return i
        end
    end
    return nil
end

local function count_of(log, entry)
    local n = 0
    for _, e in ipairs(log) do
        if e == entry then
            n = n + 1
        end
    end
    return n
end

local function units_named(name)
    local out = {}
    for uid, u in pairs(State.units) do
        if u.card_name == name then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out
end

-- =====================================================================================================================
-- 1. DEATH THROES + BACK FOR MORE
-- =====================================================================================================================
describe("S290 DEATH THROES + BACK FOR MORE: the initiative seat orders the two players' effects", function()
    -- player1 (initiative) holds Back for More and a Fallen unit in the discard; player2's Cursehost Boar (Death
    -- Throes 3) is defeated by player1's Raider standing 1.6in away (inside the 3in).
    local function seed()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, BOAR, 0)
        State.players.player1.hand = { "Back for More" }
        State.players.player1.discard = { FALLEN }
        State.players.player1.echo = 20
    end

    local function defeat_boar()
        local done = 0
        Combat.process_defeat("b", "a", function()
            done = done + 1
        end)
        return done
    end

    local PLAY_BFM = {
        swift_reaction = { card_name = "Back for More" },
        action_select_spell_slot_card_name = { card_name = FALLEN },
    }

    it("O1. the order prompt is raised at the initiative seat, naming both effects", function()
        seed()
        local log, seen = drive({ defeat_effect_order = nil }, { a = true })
        defeat_boar()
        local i = index_of(log, "defeat_effect_order")
        assert.is_truthy(i, table.concat(log, ","))
        local d = seen[i]
        assert.are.equal("player1", d.player_key)
        assert.are.equal("Back for More", d.context.own_effect)
        assert.are.equal("Death Throes", d.context.other_effect)
        assert.are.equal("player2", d.context.other_player)
        assert.are.equal("player2", d.context.default_first, "today's order: Death Throes first")
        assert.are.equal(1, count_of(log, "defeat_effect_order"), "asked once")
    end)

    it("O2. the Death Throes side first (or no answer): today's order, Death Throes before the window", function()
        for _, answer in ipairs({ "player2", false }) do
            State.pending_decision = nil
            State._decision_queue = {}
            Events.restore(PRISTINE_EVENTS)
            State.units = {}
            seed()
            local log = drive({ defeat_effect_order = answer or nil, swift_reaction = nil }, { a = true })
            defeat_boar()
            local dt, win = index_of(log, "dmg:a"), index_of(log, "swift_reaction")
            assert.is_truthy(dt, table.concat(log, ","))
            assert.is_truthy(win, table.concat(log, ","))
            assert.is_true(dt < win, "Death Throes, then the Back for More window: " .. table.concat(log, ","))
            assert.are.equal(1, count_of(log, "swift_reaction"), "one window")
            assert.is_nil(State.units.b, "the defeat completed")
        end
    end)

    it("O3. Back for More first: the window opens before Death Throes, which then hits the deployed unit", function()
        seed()
        local answers = { defeat_effect_order = "player1" }
        for k, v in pairs(PLAY_BFM) do
            answers[k] = v
        end
        local log = drive(answers, { a = true })
        local done = defeat_boar()
        local win, dt = index_of(log, "swift_reaction"), index_of(log, "dmg:a")
        assert.is_truthy(win, table.concat(log, ","))
        assert.is_truthy(dt, table.concat(log, ","))
        assert.is_true(win < dt, "the Back for More window, then Death Throes: " .. table.concat(log, ","))
        assert.are.equal(1, count_of(log, "swift_reaction"), "the window is not opened a second time")
        local back = units_named(FALLEN)
        assert.are.equal(1, #back, "the Fallen unit was deployed. chat=" .. chat())
        assert.are.equal(CARD_DB[FALLEN].stats.health - 3, State.units[back[1]].health, "Death Throes 3 hit it")
        assert.is_nil(State.units.b, "the defeat completed")
        assert.are.equal(1, done)
        assert.are.equal(0, #State.players.player1.hand, "Back for More was played")
    end)

    it("O4. Back for More first, then declined in the window: Death Throes still resolves, window once", function()
        seed()
        local log = drive({ defeat_effect_order = "player1", swift_reaction = nil }, { a = true })
        local done = defeat_boar()
        assert.are.equal(1, count_of(log, "swift_reaction"), table.concat(log, ","))
        assert.is_truthy(index_of(log, "dmg:a"), table.concat(log, ","))
        assert.are.equal(1, done)
        assert.are.same({ "Back for More" }, State.players.player1.hand)
    end)

    it("O5. no prompt when the initiative seat owns the Death Throes unit (the hand would be told)", function()
        seed()
        State.initiative = "player2"
        local log = drive({ swift_reaction = nil }, { a = true })
        defeat_boar()
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_true(index_of(log, "dmg:a") < index_of(log, "swift_reaction"), table.concat(log, ","))
    end)

    it(
        "O5b. no prompt when the initiative seat owns the Death Throes unit, even holding a Back for More itself",
        function()
            seed()
            State.initiative = "player2"
            -- player2's own Back for More is not offered on its own unit's defeat (the window asks player1)
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            local log = drive({ swift_reaction = nil }, { a = true })
            defeat_boar()
            assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        end
    )

    it("O6. no prompt when Back for More is not really available (no Fallen unit to bring back, or no echo)", function()
        seed()
        State.players.player1.discard = { RAIDER }
        local log = drive({}, { a = true })
        defeat_boar()
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_truthy(index_of(log, "dmg:a"))

        State.units = {}
        Events.restore(PRISTINE_EVENTS)
        seed()
        State.players.player1.echo = 1
        log = drive({}, { a = true })
        defeat_boar()
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
    end)

    it("O7. no prompt when the defeated unit has no Death Throes", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player2", { 1.6, 1, 0 }, RAIDER, 0)
        State.players.player1.hand = { "Back for More" }
        State.players.player1.discard = { FALLEN }
        local log = drive({ swift_reaction = nil }, {})
        defeat_boar()
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.are.equal(1, count_of(log, "swift_reaction"))
    end)

    it("O8. a bot initiative seat is not asked: today's order", function()
        seed()
        State.bot_players = { player1 = true }
        local order = {}
        Events.on("on_damage_dealt", function(p)
            if p.target_id == "a" then
                order[#order + 1] = "dmg"
            end
        end, { source_id = "spec:s290_bot", priority = 5 })
        local real = SpellsSwift.check_timing_window
        stub(SpellsSwift, "check_timing_window", function(win, ctx, cb)
            if win == "enemy_defeated" then
                order[#order + 1] = "window"
            end
            return real(win, ctx, cb)
        end)
        local asked = false
        State._decision_auto_resolver = function(d)
            if d.type == "defeat_effect_order" then
                asked = true
            end
            return nil
        end
        defeat_boar()
        assert.is_false(asked)
        assert.are.same({ "dmg", "window" }, order)
    end)

    it("O9. a human seat with reaction prompts off is not asked (its window will not prompt)", function()
        seed()
        stub(State, "swift_prompts_on", function()
            return false
        end)
        local log = drive({}, { a = true })
        defeat_boar()
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
    end)
end)

-- =====================================================================================================================
-- 2. LAST WAIL + LIASTRUM TRANSMUTER
-- =====================================================================================================================
describe("S290 LAST WAIL + LIASTRUM TRANSMUTER: the initiative seat orders the two players' effects", function()
    -- player2 holds Last Wail; player1 (initiative) holds Liastrum Transmuter and a spell in hand; player1's Raider
    -- kills player2's Spirit during player1's activation.
    local function seed()
        State.players.player2.legacy_card = "Last Wail"
        EffectRegistry.register_legacy("player2", "Last Wail")
        Legacies.register("player1", "Liastrum Transmuter")
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("sp", "player2", { 1.6, 1, 0 }, SPIRIT, 1)
        activate("a")
        State.players.player1.hand = { FILLER }
        State.players.player1.echo = 20
    end

    local DECLINE = { last_wail = { last_wail = false }, liastrum_transmuter = "decline" }

    local function answers(extra)
        local out = {}
        for k, v in pairs(DECLINE) do
            out[k] = v
        end
        for k, v in pairs(extra or {}) do
            out[k] = v
        end
        return out
    end

    it("L1. the order prompt is raised at the initiative seat, naming both effects", function()
        seed()
        local log, seen = drive(answers(), {})
        attack("a", "sp")
        local i = index_of(log, "defeat_effect_order")
        assert.is_truthy(i, table.concat(log, ","))
        local d = seen[i]
        assert.are.equal("player1", d.player_key)
        assert.are.equal("Liastrum Transmuter", d.context.own_effect)
        assert.are.equal("Last Wail", d.context.other_effect)
        assert.are.equal("player2", d.context.default_first)
        assert.is_true(i < index_of(log, "last_wail"), table.concat(log, ","))
    end)

    it("L2. the Last Wail side first: today's order, Last Wail then Liastrum Transmuter", function()
        seed()
        local log = drive(answers({ defeat_effect_order = "player2" }), {})
        attack("a", "sp")
        local lw, lt = index_of(log, "last_wail"), index_of(log, "liastrum_transmuter")
        assert.is_truthy(lw and lt, table.concat(log, ","))
        assert.is_true(lw < lt, table.concat(log, ","))
        assert.are.equal(1, count_of(log, "liastrum_transmuter"))
        assert.is_nil(State.units.sp)
    end)

    it("L3. Liastrum Transmuter first: offered before Last Wail, and not offered again by the defeat", function()
        seed()
        local log = drive(answers({ defeat_effect_order = "player1" }), {})
        attack("a", "sp")
        local lw, lt = index_of(log, "last_wail"), index_of(log, "liastrum_transmuter")
        assert.is_truthy(lw and lt, table.concat(log, ","))
        assert.is_true(lt < lw, table.concat(log, ","))
        assert.are.equal(1, count_of(log, "liastrum_transmuter"), table.concat(log, ","))
        assert.is_nil(State.units.sp, "the defeat completed")
    end)

    it("L4. Liastrum Transmuter first and a spell played: the spell resolves before Last Wail is offered", function()
        seed()
        card_unit("al", "player1", { -4, 1, 0 }, RAIDER, 5)
        local log = drive(
            answers({
                defeat_effect_order = "player1",
                liastrum_transmuter = { card_name = FILLER },
                action_select_spell_target = { target_id = "al" },
            }),
            {}
        )
        local healed_at = nil
        Events.on("on_unit_healed", function()
            healed_at = healed_at or #log
        end, { source_id = "spec:s290_heal" })
        attack("a", "sp")
        assert.is_true(State.units.al.health > 5, "Healing Light healed the ally. log=" .. table.concat(log, ","))
        assert.are.equal(0, #State.players.player1.hand, "the spell was played")
        assert.is_true(index_of(log, "liastrum_transmuter") < index_of(log, "last_wail"), table.concat(log, ","))
    end)

    it("L5. the on_before_defeat door (a defeat no damage write offered) asks too", function()
        seed()
        State.units.sp.health = 0
        local log = drive(answers({ defeat_effect_order = "player1" }), {})
        local done = 0
        Combat.process_defeat("sp", "a", function()
            done = done + 1
        end)
        local lw, lt = index_of(log, "last_wail"), index_of(log, "liastrum_transmuter")
        assert.is_truthy(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_truthy(lw and lt, table.concat(log, ","))
        assert.is_true(lt < lw, table.concat(log, ","))
        assert.are.equal(1, count_of(log, "liastrum_transmuter"))
        assert.are.equal(1, done)
    end)

    it("L6. no prompt when the initiative seat owns the Spirit (the hand would be told)", function()
        seed()
        State.initiative = "player2"
        -- two spells: the Spirit's Jinx (player2's side resolves first now) takes one of them
        State.players.player1.hand = { FILLER, FILLER }
        local log = drive(answers(), {})
        attack("a", "sp")
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_truthy(index_of(log, "liastrum_transmuter"), table.concat(log, ","))
        assert.is_true(index_of(log, "last_wail") < index_of(log, "liastrum_transmuter"), table.concat(log, ","))
    end)

    it("L7. no prompt when Liastrum Transmuter has nothing to offer (no spell in hand)", function()
        seed()
        State.players.player1.hand = {}
        local log = drive(answers(), {})
        attack("a", "sp")
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_truthy(index_of(log, "last_wail"))
    end)

    it("L8. no prompt when Liastrum Transmuter was already used this activation", function()
        seed()
        State.current_activation._liastrum_used = true
        local log = drive(answers(), {})
        attack("a", "sp")
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
    end)

    it("L10. no prompt when the initiative seat did not defeat the Spirit (no Liastrum Transmuter trigger)", function()
        seed()
        State.units.sp.health = 0
        local log = drive(answers(), {})
        Combat.process_defeat("sp", nil, function() end)
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
        assert.is_truthy(index_of(log, "last_wail"), table.concat(log, ","))
        assert.is_nil(index_of(log, "liastrum_transmuter"), table.concat(log, ","))
    end)

    it("L9. a bot initiative seat is not asked: today's order", function()
        seed()
        State.bot_players = { player1 = true }
        local log = drive(answers(), {})
        attack("a", "sp")
        assert.is_nil(index_of(log, "defeat_effect_order"), table.concat(log, ","))
    end)
end)

-- =====================================================================================================================
-- 3. The prompt: HUD, bot answer, agent row, census
-- =====================================================================================================================
describe("S290 the defeat_effect_order prompt", function()
    local function decision()
        return {
            type = "defeat_effect_order",
            player_key = "player1",
            context = {
                unit_id = "b",
                card_name = BOAR,
                own_effect = "Back for More",
                other_effect = "Death Throes",
                other_player = "player2",
                default_first = "player2",
            },
        }
    end

    it("P1. the HUD names both effects, not the seat; btn1 = mine first, btn2 = theirs first", function()
        local shown = {}
        stub(UI, "setAttribute", function(id, attr, val)
            shown[#shown + 1] = tostring(id) .. "." .. tostring(attr) .. "=" .. tostring(val)
        end)
        local picked = {}
        local d = decision()
        d.callback = function(c)
            picked[#picked + 1] = c
        end
        State.pending_decision = d
        UI_Decision.show(d)
        local text = table.concat(shown, "\n")
        assert.is_truthy(text:find("Back for More", 1, true), text)
        assert.is_truthy(text:find("Death Throes", 1, true), text)
        assert.is_falsy(text:find("Player 1", 1, true), "the badge names the seat: " .. text)
        assert.is_falsy(chat():find("Back for More", 1, true), "no public chat line names the hidden card: " .. chat())
        onDecisionBtn1()
        State.pending_decision = d
        onDecisionBtn2()
        assert.are.same({ "player1", "player2" }, picked)
    end)

    it("P1b. the HUD text fits the panel (about 100 characters) for both pairs of effects", function()
        for _, pair in ipairs({ { "Back for More", "Death Throes" }, { "Liastrum Transmuter", "Last Wail" } }) do
            local shown = {}
            stub(UI, "setAttribute", function(_id, _attr, val)
                if type(val) == "string" and val:find("ORDER", 1, true) then
                    shown[#shown + 1] = val
                end
            end)
            local d = decision()
            d.context.own_effect, d.context.other_effect = pair[1], pair[2]
            d.callback = function() end
            State.pending_decision = d
            UI_Decision.show(d)
            local text = shown[#shown]
            assert.is_string(text)
            -- characters, not bytes (the dash is three bytes)
            local chars = #(text:gsub("[\128-\191]", ""))
            assert.is_true(chars <= 100, chars .. ": " .. text)
            assert.is_truthy(text:find(pair[1], 1, true), text)
            assert.is_truthy(text:find(pair[2], 1, true), text)
            assert.is_truthy(text:find("first", 1, true), text)
        end
    end)

    it("P2. listed as a generic reaction wait for the other seat, and as a hand-gated prompt for the agent", function()
        assert.is_true(UI_Decision.WAITING_GENERIC.defeat_effect_order == true)
        dofile("lua/agent_view.lua")
        assert.is_true(AgentView.HAND_GATED.defeat_effect_order == true)
        assert.are.equal("B", Flow.CLASS.defeat_effect_order)
    end)

    it("P3. the bot answer keeps today's order (nil: the default side first)", function()
        assert.is_truthy(Bot.GENERIC.defeat_effect_order)
        assert.are.equal(Bot.NIL, Bot.GENERIC.defeat_effect_order[1])
    end)

    it("P4. the agent's rows say what each order means and send the seat", function()
        dofile("lua/agent_view.lua")
        local opts = AgentView.options({ pk = "player1", kind = "decision", decision = decision() })
        local sends, text = {}, ""
        for _, o in ipairs(opts) do
            sends[#sends + 1] = o.send
            text = text .. "\n" .. tostring(o.label)
        end
        assert.are.same({ "player1", "player2" }, sends, text)
        assert.is_truthy(text:find("Back for More", 1, true), text)
        assert.is_truthy(text:find("Death Throes", 1, true), text)
    end)
end)

describe("S290 fix round: the agent's Andravon's Protection text under Frailty", function()
    -- The HUD prompt and the outcome line say "prevent 3 of 3 ... (fully prevented: Frailty adds no damage)" (the
    -- damage before Frailty and what is prevented of it: Legacies._andravon_figures); the agent's text says the same.
    local CARD = "Healing Light"
    local function rows(ctx)
        dofile("lua/agent_view.lua")
        local d = { type = "andravons_protection", player_key = "player1", context = ctx }
        local text = ""
        for _, o in ipairs(AgentView.options({ pk = "player1", kind = "decision", decision = d })) do
            text = text .. "\n" .. tostring(o.label)
        end
        return text
    end

    it("A1. a full prevention under Frailty 2: 'prevent 3 of 3 (fully prevented ...)', never 'prevent 5'", function()
        local ctx = { damage = 5, prevent = 5, base = 3, prevented = 3, frailty_extra = 2, hand = { CARD } }
        local text = rows(ctx)
        assert.is_truthy(text:find("to prevent 3 of 3 (fully prevented: Frailty adds no damage)", 1, true), text)
        assert.is_falsy(text:find("prevent 5", 1, true), text)
        local paid = AgentView.andravon_paid_text(ctx, { card_name = CARD })
        assert.is_truthy(paid:find("prevents 3 of 3 damage (fully prevented: Frailty adds no damage)", 1, true), paid)
    end)

    it("A2. a partial prevention under Frailty: 'prevent 3 of 4 (Frailty adds 2)'", function()
        local ctx = { damage = 6, prevent = 3, base = 4, prevented = 3, frailty_extra = 2, hand = { CARD } }
        assert.is_truthy(rows(ctx):find("to prevent 3 of 4 (Frailty adds 2)", 1, true))
        local paid = AgentView.andravon_paid_text(ctx, { card_name = CARD })
        assert.is_truthy(paid:find("prevents 3 of 4 damage (Frailty adds 2)", 1, true), paid)
    end)

    it("A3. control: no Frailty -- the text as before", function()
        local ctx = { damage = 4, prevent = 3, base = 4, prevented = 3, frailty_extra = 0, hand = { CARD } }
        local text = rows(ctx)
        assert.is_truthy(text:find("to prevent 3\n", 1, true) or text:find("to prevent 3$"), text)
        assert.is_truthy(
            AgentView.andravon_paid_text(ctx, { card_name = CARD }):find("prevents 3 of 4 damage  [", 1, true)
        )
    end)
end)
