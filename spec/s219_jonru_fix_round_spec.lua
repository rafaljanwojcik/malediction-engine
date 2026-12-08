-- S219: the fix round for Mad Jonru stages 6-8 (docs/decisions.md, "Mad Jonru deck stages 6-8") and the findings of
-- a live game on stages 0-5. Each describe names its review item.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local CAULDRON = "Malwat Cauldron"
local RAIDER = "Boneclaw Raider" -- elite 6; Dash, Nimble; HP 12
local LEECH = "Corpseleech" -- basic 2; Mind Drain
local HARVEST = "Body Harvest"

local said
local real_print

local function reset_all()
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
    Legacies.reset()
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Flow._door_skipped = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { LEECH, LEECH }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot._levels = {}
    Bot._cast_plan = nil
    Bot._skill_plan = nil
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function deck_of(n)
    local out = {}
    for i = 1, n do
        out[i] = LEECH
    end
    return out
end

-- =========================================================================
describe("S219 L4 -- a second item dropped while the first one's equip is open goes back to the hand", function()
    local returned
    local function card(guid, name)
        local moves = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Card",
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = 1, y = 1, z = 1 }
            end,
            setPositionSmooth = function(pos)
                moves[#moves + 1] = pos
            end,
        })
        return obj, moves
    end

    -- The seat's PHYSICAL hand: what Player[color].getHandObjects() lists.
    local function hand_objects(color, list, seated)
        rawset(Player, color, {
            color = color,
            seated = seated == true,
            getHandObjects = function()
                return list
            end,
        })
    end

    local a_obj
    before_each(function()
        State.current_phase = "deploy"
        State.placement = State.placement or {}
        State.placement.stage = "done"
        returned = {}
        Bridge.move_card_to_hand = function(pk, guid)
            returned[#returned + 1] = { pk = pk, guid = guid }
            return true
        end
        Bridge._card_owners = { a_card = "player1", b_card = "player1" }
        State.players.player1.hand = { "Great Shield", "Horned Helmet" }
        -- A (Great Shield) is out on the table, its equip open; B (Horned Helmet) has just been let go too.
        a_obj = card("a_card", "Great Shield")
        hand_objects("Red", {})
        hand_objects("Blue", {})
    end)

    after_each(function()
        rawset(Player, "Red", nil)
        rawset(Player, "Blue", nil)
        State.hot_seat = true
    end)

    for _, ty in ipairs({ "deploy_equip_target", "deploy_place", "deploy_swap_source" }) do
        it("L4. " .. ty .. ": item B from the hand comes back to its owner's hand, with a line", function()
            State.pending_decision = {
                type = ty,
                player_key = "player1",
                context = { item_name = "Great Shield", card_obj = a_obj },
                callback = function() end,
            }
            local obj = card("b_card", "Horned Helmet")
            onObjectDrop("Red", obj)
            assert.are.equal(1, #returned, chat())
            assert.are.equal("player1", returned[1].pk)
            assert.are.equal("b_card", returned[1].guid)
            assert.are.equal(ty, State.pending_decision.type, "the open prompt is untouched")
            assert.are.same({ "Great Shield", "Horned Helmet" }, State.players.player1.hand)
            assert.is_truthy(chat():find("returned to Red's hand", 1, true), chat())
        end)
    end

    it("L4b. a card the hand does not hold is left alone (not a card from the hand)", function()
        State.pending_decision = { type = "deploy_equip_target", player_key = "player1", callback = function() end }
        Bridge._card_owners = { x_card = "player1" }
        local obj, moves = card("x_card", "Ring of Vitality")
        onObjectDrop("Red", obj)
        assert.are.equal(0, #returned)
        assert.are.equal(0, #moves)
    end)

    it("L4c. a scripted drop (no colour: the bot's door) is left alone", function()
        State.pending_decision = { type = "deploy_equip_target", player_key = "player1", callback = function() end }
        local obj = card("b_card", "Horned Helmet")
        onObjectDrop(nil, obj)
        assert.are.equal(0, #returned)
    end)

    local function equip_open()
        State.pending_decision = {
            type = "deploy_equip_target",
            player_key = "player1",
            context = { item_name = "Great Shield", card_obj = a_obj },
            callback = function() end,
        }
    end

    it("V1a. re-dropping the prompt's OWN card A is left alone (no move, no line)", function()
        equip_open()
        -- The same card by GUID through a fresh wrapper, as TTS hands it over.
        local again = card("a_card", "Great Shield")
        onObjectDrop("Red", again)
        assert.are.equal(0, #returned, chat())
        assert.are.equal("", chat())
        assert.are.equal("deploy_equip_target", State.pending_decision.type)
    end)

    it("V1b. a table twin of a card the physical hand still holds is left alone", function()
        equip_open()
        State.players.player1.hand = { "Great Shield", "Horned Helmet" }
        hand_objects("Red", { (card("h_card", "Horned Helmet")) })
        Bridge._card_owners.twin = "player1" -- tags are never cleared
        local twin = card("twin", "Horned Helmet")
        onObjectDrop("Red", twin)
        assert.are.equal(0, #returned, chat())
        assert.are.equal("", chat())
    end)

    it("V1c. a name only in the OTHER seat's hand, untagged: nothing moves, so nothing is said", function()
        equip_open()
        State.players.player1.hand = { "Great Shield" }
        State.players.player2.hand = { "Horned Helmet" }
        local stray = card("stray", "Horned Helmet")
        onObjectDrop("Red", stray)
        assert.are.equal(0, #returned, chat())
        assert.are.equal("", chat())
    end)

    it("V1c2. online: Red letting go of Blue's tagged hand card does not send it anywhere", function()
        equip_open()
        State.hot_seat = false
        hand_objects("Red", {}, true)
        hand_objects("Blue", {}, true)
        State.players.player1.hand = { "Great Shield" }
        State.players.player2.hand = { "Horned Helmet" }
        Bridge._card_owners.blue_card = "player2"
        local theirs = card("blue_card", "Horned Helmet")
        onObjectDrop("Red", theirs)
        assert.are.equal(0, #returned, chat())
        assert.are.equal("", chat())
    end)
end)

-- =========================================================================
describe("S219 L3 -- the concurrent-trigger prompt says how many it offers", function()
    local function prompt_text(ctx)
        local texts = {}
        local real = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, v)
            if id == "enginePromptText" and attr == "text" then
                texts[#texts + 1] = v
            end
            return real(id, attr, v)
        end
        local ok, err = pcall(UI_Decision._show_concurrent_trigger_order, {
            type = "concurrent_trigger_order",
            player_key = "player1",
            context = ctx,
        })
        _G.UI.setAttribute = real
        assert.is_true(ok, tostring(err))
        return texts[1]
    end

    it("L3. two entries, one pick: it names the two, never '(1 of 1)'", function()
        local text = prompt_text({
            step = 1,
            steps = 1,
            options = {
                { value = "a", label = "Death's Whisper" },
                { value = "b", label = "Reclaim Spell" },
            },
        })
        assert.is_string(text)
        assert.is_falsy(text:find("1 of 1", 1, true), text)
        assert.is_truthy(text:find("which of these 2", 1, true), text)
    end)

    it("L3b. three entries: the first of two picks says so", function()
        local text = prompt_text({
            step = 1,
            steps = 2,
            options = { { value = "a", label = "A" }, { value = "b", label = "B" }, { value = "c", label = "C" } },
        })
        assert.is_truthy(text:find("which of these 3", 1, true), text)
        assert.is_truthy(text:find("choice 1 of 2", 1, true), text)
    end)
end)

-- =========================================================================
describe("S219 R3 -- the in-game card test counts the skills", function()
    it("R3. cards.skill_db_loaded passes headless (153 skills: + Graft, Feverish Study, Salvage the Flesh)", function()
        if not TestRunner then
            dofile("lua/test_harness.lua")
        end
        local res = TestRunner.run("cards.skill_db_loaded")
        local row = res.results[1]
        assert.is_nil(row.error, tostring(row.error))
        local bad = {}
        for _, a in ipairs(row.assertions or {}) do
            if not a.passed then
                bad[#bad + 1] = tostring(a.label)
                    .. " (expected "
                    .. tostring(a.expected)
                    .. ", got "
                    .. tostring(a.actual)
                    .. ")"
            end
        end
        assert.is_true(row.passed, table.concat(bad, "; "))
    end)
end)

-- =========================================================================
describe("S219 R4 -- the bot's Graft gain is measured against the printed stat", function()
    local function unit(id, owner, card_name)
        local card = CARD_DB[card_name]
        local stats = Bridge._map_card_stats(card)
        State.add_test_unit({
            unit_id = id,
            owner = owner,
            card_name = card_name,
            position = { 0, 1, 0 },
            stats = stats,
            skills = {},
            max_health = stats.hp,
            health = stats.hp,
        })
        return stats
    end

    it("R4. an ally with +1 ACC and +1 POW from a modifier: the gain is leased minus printed", function()
        local stats = unit("a", "player1", RAIDER)
        local pow = Combat.parse_pow(stats.pow)
        local acc = tonumber(stats.acc)
        assert.is_number(acc)
        local plain_acc = Bot.graft_gain("a", { kind = "stat", stat = "acc", value = acc + 2 })
        local plain_pow = Bot.graft_gain("a", { kind = "stat", stat = "pow", hit = pow.hit + 2, graze = pow.graze + 1 })
        assert.are.equal(4, plain_acc, "2 a point of ACC")
        assert.are.equal(5, plain_pow, "2 a point of the hit, 1 of the graze")
        Events.on("on_compute_stat", function(p)
            if
                p.unit_id == "a" and (p.stat_name == "acc" or p.stat_name == "pow_hit" or p.stat_name == "pow_graze")
            then
                p.value = p.value + 1
            end
        end, { source_id = "s219_r4_buff" })
        assert.are.equal(acc + 1, Combat.effective_stat("a", "acc"), "fixture: the modifier applies")
        -- the buff applies to the leased value as well, so the gain is unchanged (it was 2 and 3 when the leased value
        -- was compared with the BUFFED stat)
        assert.are.equal(4, Bot.graft_gain("a", { kind = "stat", stat = "acc", value = acc + 2 }))
        assert.are.equal(
            5,
            Bot.graft_gain("a", { kind = "stat", stat = "pow", hit = pow.hit + 2, graze = pow.graze + 1 })
        )
        assert.is_nil(Combat._lease_probe, "no probe left behind")
    end)
end)

-- =========================================================================
describe("S219 R2 -- the agent's deck clock reads Feverish Study", function()
    it("R2a. a Cauldron seat needs 3 per Refresh, the other 2; the short round follows", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        State.players.player2.legacy_card = CAULDRON
        EffectRegistry.register_legacy("player2", CAULDRON)
        State.players.player1.deck = deck_of(6)
        State.players.player2.deck = deck_of(6)
        local c = AB.clock("player2")
        assert.are.equal(3, c.me.need, "Feverish Study: one extra draw")
        assert.are.equal(2, c.opp.need)
        -- round 2: 6 cards, 3 a Refresh -> R3 and R4 complete, R5 is short; 2 a Refresh -> R6 short
        assert.are.equal(5, c.me.short_round)
        assert.are.equal(6, c.opp.short_round)
        assert.are.equal("me", c.first_short)
        -- the other seat's view of the same clock
        local o = AB.clock("player1")
        assert.are.equal(2, o.me.need)
        assert.are.equal(3, o.opp.need)
        assert.are.equal("opp", o.first_short)
    end)

    it("R2b/V2. Feverish Study counts ONCE (in need, not as an extra draw); Body Harvest as a deck taker", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        State.players.player2.legacy_card = CAULDRON
        EffectRegistry.register_legacy("player2", CAULDRON)
        local c = AB.clock("player1")
        assert.are.equal(3, c.opp.need, "the extra Refresh card is in need")
        for _, s in ipairs(c.opp.extra_draws or {}) do
            assert.is_nil(s:find("Feverish Study", 1, true), "listed twice: " .. s)
        end
        for _, s in ipairs(AB.draw_effects("player2")) do
            assert.is_nil(s:find("Feverish Study", 1, true), "listed twice: " .. s)
        end
        assert.is_table(AB.DECK_TAKE[HARVEST])
        assert.are.equal(1, AB.DECK_TAKE[HARVEST].n)
        assert.is_truthy(AB.DECK_TAKE[HARVEST].upto, "a may-search")
        State.players.player2.discard = { HARVEST } -- seen played (the view of the other seat)
        local takers = AB.draw_effects("player2", true)
        local listed = false
        for _, s in ipairs(takers) do
            listed = listed or (s:find(HARVEST, 1, true) ~= nil)
        end
        assert.is_true(listed, table.concat(takers, "; "))
    end)
end)

-- =========================================================================
describe("S219 V3 -- a physical BANISH that cannot find its card names the banish pile", function()
    local real_retry, real_by_name, real_note
    before_each(function()
        real_retry, real_by_name, real_note =
            Bridge.retry_physical, Bridge.discard_hand_card_by_name, State.note_attention
    end)
    after_each(function()
        Bridge.retry_physical, Bridge.discard_hand_card_by_name, State.note_attention =
            real_retry, real_by_name, real_note
    end)

    local function run(by_name)
        local noted = {}
        State.note_attention = function(e)
            noted[#noted + 1] = e
        end
        Bridge.discard_hand_card_by_name = by_name
        -- every try comes up empty, then the exhausted callback
        Bridge.retry_physical = function(attempt, on_fail)
            if attempt() ~= true then
                on_fail()
            end
        end
        Bridge.discard_hand_card_with_retry("player1", HARVEST, "Graft", { to_banish = true })
        return noted
    end

    it("V3. exhausted tries: the line and the attention entry say banish pile, never discard pile", function()
        local noted = run(function()
            return false, "not_found"
        end)
        local text = chat()
        assert.is_truthy(text:find("the engine has it in the banish pile; move it to the banish pile", 1, true), text)
        assert.is_nil(text:find("discard pile", 1, true), text)
        assert.are.equal(1, #noted)
        assert.are.equal("retry_failed", noted[1].class)
        assert.is_truthy(noted[1].believed:find("banish pile", 1, true), noted[1].believed)
    end)

    it("V3b. a faulting move: the line names the banish pile", function()
        local noted = run(function()
            error("boom")
        end)
        local text = chat()
        assert.is_truthy(text:find("hand and the banish pile", 1, true), text)
        assert.are.equal("desync", noted[1].class)
        assert.is_truthy(noted[1].believed:find("banish pile", 1, true), noted[1].believed)
    end)
end)
