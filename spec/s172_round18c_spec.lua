-- S172 (agent bridge round 18c, scripts/cache/bridge_games/review16d.md, review16c.md): docs/dev/agent_bridge.md
-- "Round 18c".
--
--   X1  a quiet point / swift step carries `quiet_guard`: the seat's Seeker, relic carriers, one-defeat units and sole
--       deniers the unit activating (or, in the seat's own activation, any enemy still to act) can attack
--   X2  a menu verb that leads to a cast picker (Spell Recall's discard pick, Runefold's pick) is a cast walk from its
--       first step: a cancel at the picker leaves no trace (console and journal); a skill that casts nothing is public
--   X3  the pickers list the engine's own entries (Spell Recall's valid_spells, Necromancy's valid_cards, Spelleater's
--       valid_spells, Liastrum Transmuter's playable), not the bot's cancel alone
--   W1  a Martyr's Vexillum absorb is printed as the engine does it (S236: as Protection, FAQ p34), with the defeat
--       and its price

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local GRIZA = "Griza, Lingering Wound"

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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

local function joined(t)
    return table.concat(t, "\n")
end

describe("S172 agent bridge round 18c (Lua)", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = { act = Bot._act, resolve = Bot._resolve }
    end)
    after_each(function()
        Bot._act = saved.act
        Bot._resolve = saved.resolve
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "AgentView", nil)
    end)

    local function base()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
        end
    end
    local function board(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV
    end
    local function window(unit_id)
        return {
            type = "proactive_swift_window",
            player_key = "player1",
            context = { unit_id = unit_id, available_swifts = { "Somber Surrender" } },
        }
    end

    -- X1 -----------------------------------------------------------------------------------------------------------
    it("X1 the enemy's activation: its reach on the seat's 2-hp Seeker is the window's stake (v44 n=161)", function()
        base()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA, 2)
        card_unit("K", "player1", { -6, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        State.players.player1.hand = { "Somber Surrender" }
        local AV = board("player1")
        local d = window("E")
        local res = AV._l.describe({ pk = "player1", kind = "decision", decision = d })
        local qg = res.quiet_guard
        assert.truthy(qg, "no quiet_guard")
        assert.are.same({ AV.code("G") }, qg.units)
        assert.are.equal(AV.code("E"), qg.act)
        assert.is_true(qg.carrier_seeker)
        assert.truthy(qg.text:find("Somber Surrender castable now", 1, true), qg.text)
        assert.truthy(
            qg.text:find(AV.code("G") .. " (Seeker, hp 2) can be attacked by " .. AV.code("E"), 1, true),
            qg.text
        )
        assert.truthy(qg.text:find("kill 100%", 1, true), qg.text)
        -- the plain unit K is no stake
        assert.is_nil(qg.text:find(AV.code("K") .. " (", 1, true), qg.text)
    end)

    it("X1 nothing at stake: no key unit, or none the activating enemy can reach", function()
        base()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER, 2)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = board("player1")
        -- S330 (step 11 F2b): a plain unit the activating enemy likely kills (kill 50% or more) is a stake now
        local qk = AV.quiet_guard(window("E"))
        assert.truthy(qk, "a likely kill of a plain unit")
        assert.is_nil(qk.carrier_seeker)
        assert.are.same({ "likely_kill" }, qk.unit_state[1].why)
        -- a Seeker far out of the activating enemy's reach
        base()
        card_unit("G", "player1", { -14, 1, -14 }, GRIZA, 2)
        card_unit("E", "player2", { 14, 1, 14 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        AV = board("player1")
        assert.is_nil(AV.quiet_guard(window("E")))
    end)

    -- (S281 faults8 F4 fix round: this case is the original again; the Seeker or a carrier that lost health this
    -- activation, or is at half health or less, is a stake under the bar too: spec/s281_view_faults8_spec.lua)
    it("X1 an attack under the stop threshold (kill < 10%) holds nothing: a full-health Seeker", function()
        base()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = board("player1")
        assert.is_nil(AV.quiet_guard(window("E")))
        State.units.G.health = 2
        AV = board("player1")
        assert.truthy(AV.quiet_guard(window("E")))
    end)

    it("X1 the activating enemy only: another enemy in reach of the Seeker is not this window's stake", function()
        base()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA, 2)
        card_unit("F", "player2", { 1.6, 1, 0 }, MAULER)
        card_unit("E", "player2", { 14, 1, 14 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = board("player1")
        assert.is_nil(AV.quiet_guard(window("E")))
    end)

    it("X1 the seat's own activation: any enemy still to act this round; an exhausted one is none", function()
        base()
        card_unit("G", "player1", { 0, 1, 0 }, GRIZA, 2)
        card_unit("F", "player2", { 1.6, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "G", ap_remaining = 2, ap = 2 }
        local AV = board("player1")
        local qg = AV.quiet_guard(window("G"))
        assert.truthy(qg)
        assert.is_nil(qg.act)
        assert.truthy(qg.text:find("this round", 1, true), qg.text)
        State.units.F.exhausted = true
        AV = board("player1")
        assert.is_nil(AV.quiet_guard(window("G")))
    end)

    it("X1 a unit whose defeat alone takes the enemy to 40 is a stake; at a lower total it is not", function()
        base()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER, 2)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local worth = Combat.defeat_mastery(MAULER)
        assert.truthy(worth > 0, "fixture: a unit worth mastery")
        State.players.player2.mastery = 40 - worth
        local AV = board("player1")
        local qg = AV.quiet_guard(window("E"))
        assert.truthy(qg)
        assert.truthy(qg.text:find("its defeat takes the enemy to 40", 1, true), qg.text)
        assert.is_nil(qg.carrier_seeker)
        State.players.player2.mastery = 40 - worth - 1
        AV = board("player1")
        -- S330 (step 11 F2b): at the lower total it is still a stake, as a likely kill only
        local q2 = AV.quiet_guard(window("E"))
        assert.is_nil(q2 and q2.text:find("its defeat takes the enemy to 40", 1, true))
        assert.are.same({ "likely_kill" }, q2 and q2.unit_state[1].why)
    end)

    it("X1 a relic carrier is a stake", function()
        base()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER, 2)
        State.units.K.attachments = { "Martyr's Vexillum" }
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = board("player1")
        local qg = AV.quiet_guard(window("E"))
        assert.truthy(qg and qg.text:find("RELIC carrier", 1, true), qg and qg.text)
        assert.is_true(qg.carrier_seeker)
    end)

    -- X2 -----------------------------------------------------------------------------------------------------------
    -- the console as the helpers see it (scripts/play_console/helpers.lua), both seats piloted
    local function console()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        Engagement.update()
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
                local by = C0.log_seat[i]
                if (priv == nil or priv == "player1") and by ~= "player1" then
                    out[#out + 1] = tostring(C0.log[i])
                end
            end
            return out
        end
        return C0, eng, AV
    end

    -- the doors whose first prompt after the menu is a cast picker, not a spell prompt (phases.lua)
    local PICKER_DOORS = {
        {
            id = "Spell Recall",
            menu = { action = "skill", skill_name = "Spell Recall" },
            label = "skill Spell Recall",
            picker = "action_select_skill_discard_spell",
            pick = { choice = "Twin Flames", from_player = "player2" },
            cancel = { choice = "cancel" },
            words = { "Spell Recall", "discard_spell", "Twin Flames" },
        },
        {
            id = "Runefold",
            menu = { action = "legacy", legacy_name = "Runefold Acquisition" },
            label = "runefold Twin Flames",
            picker = "runefold_pick",
            pick = { card_name = "Twin Flames" },
            cancel = "decline",
            words = { "runefold", "Twin Flames" },
        },
    }

    for _, door in ipairs(PICKER_DOORS) do
        it("X2 " .. door.id .. " cancelled at its picker: the other seat reads nothing of it (console)", function()
            local C0, eng = console()
            local menu = { type = "action_choose_action", player_key = "player2", context = {} }
            local picker = { type = door.picker, player_key = "player2", context = { unit_id = "A" } }
            eng.script = {
                function()
                    C0.log[#C0.log + 1] = "[engine] the picker opens"
                    State.pending_decision = picker
                end,
                function()
                    State.pending_decision = menu
                end,
            }
            eng.send(menu, { label = door.label, value = door.menu })
            assert.are.same({}, eng.visible())
            eng.send(picker, { label = "cancel", value = door.cancel })
            local v = joined(eng.visible())
            for _, w in ipairs(door.words) do
                assert.is_nil(v:find(w, 1, true), v)
            end
            assert.is_nil(v:find("picker opens", 1, true), v)
            assert.is_nil(C0.walks.player2)
        end)

        it("X2 " .. door.id .. " played: its steps follow the played line, marked (console)", function()
            local C0, eng = console()
            local menu = { type = "action_choose_action", player_key = "player2", context = {} }
            local picker = { type = door.picker, player_key = "player2", context = { unit_id = "A" } }
            local slot =
                { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } }
            eng.script = {
                function()
                    State.pending_decision = picker
                end,
                function()
                    State.pending_decision = slot
                end,
                function()
                    C0.log[#C0.log + 1] = "[spell] Blue casts Twin Flames" .. C0.walk_played("player2", "Twin Flames")
                    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
                end,
            }
            eng.send(menu, { label = door.label, value = door.menu })
            eng.send(picker, { label = "me", value = door.pick })
            assert.are.same({}, eng.visible())
            eng.send(slot, { label = "me", value = { target_id = "B" } })
            local vis = eng.visible()
            local v = joined(vis)
            assert.truthy(vis[1] and vis[1]:find("casts Twin Flames {walk=%d+ played}$"), v)
            assert.truthy(#vis >= 3 and vis[#vis]:find("{walk=%d+}$"), v)
        end)
    end

    it("X2 a skill that casts nothing (Teleport) stays public, unmarked (console)", function()
        local C0, eng = console()
        local menu = { type = "action_choose_action", player_key = "player2", context = {} }
        local pos = { type = "action_select_skill_position", player_key = "player2", context = { unit_id = "A" } }
        eng.script = {
            function()
                State.pending_decision = pos
            end,
            function()
                State.pending_decision = menu
            end,
        }
        eng.send(menu, { label = "skill Teleport", value = { action = "skill", skill_name = "Teleport" } })
        eng.send(pos, { label = "me", value = { position = { 1, 1, 1 } } })
        local v = joined(eng.visible())
        assert.truthy(v:find("Teleport", 1, true), v)
        assert.is_nil(v:find("{walk=", 1, true), v)
        assert.is_nil(C0.walks.player2)
    end)

    -- the mod side: the journal (lua/agent_view.lua AV.journal_walk_*), through the resolve wrapper's order
    local function journal()
        base()
        card_unit("A", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV.journal_reset()
        local function answer(d, choice, nxt)
            AV.journal_walk_before(d)
            AV.on_decision(d, choice)
            State.pending_decision = nxt
            AV.journal_walk_after(d, choice)
        end
        return AV, answer
    end

    for _, door in ipairs(PICKER_DOORS) do
        it("X2 journal: " .. door.id .. " cancelled at its picker leaves no line; played, its lines follow", function()
            local AV, answer = journal()
            local menu = { type = "action_choose_action", player_key = "player2", context = {} }
            local picker = { type = door.picker, player_key = "player2", context = { unit_id = "A" } }
            local slot =
                { type = "action_select_spell_target", player_key = "player2", context = { card_name = "Twin Flames" } }
            answer(menu, door.menu, picker)
            assert.are.same({}, AV.journal_events("player1"))
            answer(picker, door.cancel, menu)
            local ev = joined(AV.journal_events("player1"))
            for _, w in ipairs(door.words) do
                assert.is_nil(ev:lower():find(w:lower(), 1, true), ev)
            end
            answer(menu, door.menu, picker)
            answer(picker, door.pick, slot)
            answer(slot, { target_id = "B" }, nil)
            assert.are.same({}, AV.journal_events("player1"))
            local m = AV.journal_walk_played("player2", "Twin Flames")
            assert.truthy(m:find("^ {walk=%d+ played}$"), m)
            AV.journal_note("player2", "action", "player2 casts Twin Flames" .. m)
            AV.journal_walk_settle("player2")
            local ev2 = AV.journal_events("player1")
            assert.truthy(ev2[1]:find("casts Twin Flames {walk=%d+ played}$"), joined(ev2))
            assert.truthy(#ev2 >= 2 and ev2[#ev2]:find("{walk=%d+}$"), joined(ev2))
        end)
    end

    it("X2 journal: a skill that casts nothing (Teleport) is told when its walk ends", function()
        local AV, answer = journal()
        local menu = { type = "action_choose_action", player_key = "player2", context = {} }
        local pos = { type = "action_select_skill_position", player_key = "player2", context = { unit_id = "A" } }
        answer(menu, { action = "skill", skill_name = "Teleport" }, pos)
        answer(pos, { position = { 1, 1, 1 } }, menu)
        local ev = joined(AV.journal_events("player1"))
        assert.truthy(ev:find("Teleport", 1, true), ev)
        assert.is_nil(ev:find("{walk=", 1, true), ev)
    end)

    -- X3 -----------------------------------------------------------------------------------------------------------
    local function sends(AV, d)
        local out = {}
        for _, o in ipairs(AV.options({ pk = d.player_key, kind = "decision", decision = d })) do
            out[#out + 1] = { label = o.label, send = o.send }
        end
        return out
    end
    local function find(list, pred)
        for _, o in ipairs(list) do
            if pred(o) then
                return o
            end
        end
        return nil
    end

    it("X3 Spell Recall's picker lists the engine's valid spells (v44 n=131), not cancel alone", function()
        base()
        card_unit("I", "player2", { 0, 1, 0 }, MAULER)
        State.players.player1.discard = { "Dilemma of Fate" }
        State.current_activation = { unit_id = "I", ap_remaining = 2, ap = 2 }
        local AV = board("player2")
        AV.bot_answers = function()
            return { { label = "cancel", value = { choice = "cancel" } } }
        end
        local d = {
            type = "action_select_skill_discard_spell",
            player_key = "player2",
            context = {
                unit_id = "I",
                skill_name = "Spell Recall",
                valid_spells = { { name = "Dilemma of Fate", from_player = "player1", has_target = true } },
            },
        }
        local list = sends(AV, d)
        local o = find(list, function(x)
            return type(x.send) == "table" and x.send.choice == "Dilemma of Fate"
        end)
        assert.truthy(o, AV.json(list))
        assert.are.equal("player1", o.send.from_player)
        assert.truthy(o.label:find("recall Dilemma of Fate (from the enemy's discard; elite", 1, true), o.label)
        local res = AV._l.describe({ pk = "player2", kind = "decision", decision = d })
        assert.is_nil(tostring(res.info):find("ONLY", 1, true), tostring(res.info))
    end)

    it("X3 Necromancy, Spelleater and Liastrum Transmuter list the engine's entries in their answer shapes", function()
        base()
        card_unit("I", "player2", { 0, 1, 0 }, MAULER)
        card_unit("B", "player1", { 3, 1, 0 }, MAULER)
        State.current_activation = { unit_id = "I", ap_remaining = 2, ap = 2 }
        local AV = board("player2")
        -- the bot's list as it stands without a plan: its give-up answer alone
        AV.bot_answers = function()
            return { { label = "cancel", value = "cancel" } }
        end
        local nec = sends(AV, {
            type = "action_select_skill_necromancy",
            player_key = "player2",
            context = { unit_id = "I", skill_name = "Necromancy", valid_cards = { { name = MAULER } } },
        })
        assert.truthy(
            find(nec, function(x)
                return type(x.send) == "table" and x.send.choice == MAULER
            end),
            AV.json(nec)
        )
        State.players.player2.hand = { "Twin Flames" }
        local se = sends(AV, {
            type = "action_use_spelleater",
            player_key = "player2",
            context = { unit_id = "I", relic_name = "Spelleater Mask", valid_spells = { "Twin Flames" } },
        })
        assert.truthy(
            find(se, function(x)
                return type(x.send) == "table" and x.send.spell_name == "Twin Flames"
            end),
            AV.json(se)
        )
        State.players.player2.echo = 0
        local lt = sends(AV, {
            type = "liastrum_transmuter",
            player_key = "player2",
            context = { playable = { "Twin Flames" }, discount = 2 },
        })
        assert.truthy(
            find(lt, function(x)
                return type(x.send) == "table" and x.send.card_name == "Twin Flames"
            end),
            AV.json(lt)
        )
    end)

    -- V1 (review16b) -------------------------------------------------------------------------------------------------
    -- the other seat's lines after a trigger order, with and without a hand-gated trigger among those ordered
    local function order_lines(with_tethering)
        local C0, eng = console()
        local opts = { { value = "k1", label = "Regeneration — Cabra Mauler", source_id = "skill:Regeneration:A" } }
        if with_tethering then
            opts[#opts + 1] = { value = "k2", label = "Soul Tethering", source_id = "legacy:soul_tethering:player2" }
        end
        local menu = { type = "action_choose_action", player_key = "player2", context = {} }
        eng.script = {
            function()
                State.pending_decision = menu
            end,
        }
        if #opts > 1 then
            eng.send({
                type = "concurrent_trigger_order",
                player_key = "player2",
                context = { event = "on_activation_start", owner = "player2", step = 1, steps = 1, options = opts },
            }, { label = "me", value = "k1" })
        end
        local AV = rawget(_G, "AgentView")
        AV.C.log, AV.C.log_seat, AV.C.log_private = C0.log, C0.log_seat, C0.log_private
        local out = {}
        for i = 1, #C0.log do
            local s = AV.seat_line(i)
            if s then
                out[#out + 1] = s
            end
        end
        return out
    end

    it("V1 a trigger order with Soul Tethering (armed by the hand) gives the other seat no line", function()
        local a, b = order_lines(false), order_lines(true)
        assert.are.same(a, b)
        assert.are.equal(1, #rawget(_G, "C").log) -- (the line was written; the reader drops it)
        local AV = fresh_av()
        assert.is_true(AV.order_hidden({ options = { { source_id = "legacy:soul_tethering:player2" } } }))
        assert.is_true(AV.order_hidden({ options = { { source_id = "legacy:liastrum_transmuter:player1" } } }))
        assert.is_false(AV.order_hidden({ options = { { source_id = "skill:Regeneration:A" } } }))
    end)

    it("V1 journal: the same order makes no journal line; a public order still does", function()
        local AV = journal()
        local function ord(opts)
            return {
                type = "concurrent_trigger_order",
                player_key = "player2",
                context = { event = "x", owner = "player2", step = 1, steps = 1, options = opts },
            }
        end
        AV.on_decision(
            ord({
                { value = "k1", label = "Regeneration", source_id = "skill:Regeneration:A" },
                { value = "k2", label = "Soul Tethering", source_id = "legacy:soul_tethering:player2" },
            }),
            "k1"
        )
        assert.are.same({}, AV.journal_events("player1"))
        AV.on_decision(
            ord({
                { value = "k1", label = "Regeneration", source_id = "skill:Regeneration:A" },
                { value = "k2", label = "Cursed Resolve", source_id = "legacy:cursed_resolve:player2" },
            }),
            "k1"
        )
        assert.are.equal(1, #AV.journal_events("player1"))
    end)

    -- V2 (review16b) -------------------------------------------------------------------------------------------------
    it(
        "V2 a kill plan built inside the view (attack-plan memo set) sees a later step blocked by an earlier one",
        function()
            base()
            card_unit("T", "player2", { 0, 1, 0 }, MAULER, 20)
            card_unit("A1", "player1", { -5, 1, 0 }, MAULER)
            card_unit("A2", "player1", { 5, 1, 0 }, MAULER)
            local AV = board("player1")
            local home = { A1 = { -5, 1, 0 }, A2 = { 5, 1, 0 } }
            local real = AV._attack_plan
            -- each attacker's way is blocked once the other has moved (its landing): an engine-free stand-in for a path
            AV._attack_plan = function(a, t)
                local other = (a == "A1") and "A2" or (a == "A2") and "A1" or nil
                if other then
                    local p = State.units[other].position
                    if math.abs((p[1] or p.x) - home[other][1]) > 0.01 then
                        return nil, "blocked"
                    end
                end
                return real(a, t)
            end
            AV._ap_memo = nil
            local free = AV.kill_plan("T")
            local memo = {}
            AV._ap_memo = memo
            local in_view = AV.kill_plan("T")
            assert.are.equal(memo, AV._ap_memo) -- (the view's memo is put back)
            AV._ap_memo = nil
            assert.truthy(free.plan and #free.plan >= 1, AV.json(free))
            assert.are.equal(free.plan[#free.plan].kill, in_view.plan[#in_view.plan].kill)
            assert.are.equal(#free.plan, #in_view.plan)
        end
    )

    -- W1 -----------------------------------------------------------------------------------------------------------
    local function vex_board()
        base()
        -- the absorber has Resistance 1 (Akhenzan Shieldmage, as in v43). S236 (owner's ruling 2026-12-10): the
        -- Vexillum absorbs as Protection does (FAQ p34), so that Resistance now counts
        card_unit("T", "player1", { 0, 1, 0 }, MAULER, 7)
        card_unit("M", "player1", { 1.6, 1, 0 }, "Akhenzan Shieldmage", 1)
        State.units.M.attachments = { "Martyr's Vexillum" }
        card_unit("A", "player2", { 0, 1, 1.6 }, MAULER)
        return board("player1")
    end

    -- S236 (owner's ruling 2026-12-10, deliberately changed): this example pinned the old Vexillum path ("min(damage,
    -- hp), no Resistance"); the Vexillum now absorbs as Protection does (FAQ p34): the unreduced damage, capped at the
    -- bearer's health, less the bearer's own Resistance.
    it(
        "W1 a Vexillum absorb (v43 #247, S236): the absorber's Resistance counts; a bearer without it is DEFEATED",
        function()
            local AV = vex_board()
            local st = AV.prompt_stakes({
                type = "damage_absorb",
                player_key = "player1",
                context = { bearer_id = "M", target_id = "T", damage = 3, source_label = "Martyr's Vexillum" },
            })
            -- absorb min(3, 1) = 1, suffered 1 - 1 = 0 (Resistance); 3 - 1 = 2 goes on to T
            assert.are.equal(0, st.absorbed)
            assert.are.equal(1, st.absorber_hp_after)
            assert.are.equal(5, st.protected_hp_after)
            assert.truthy(st.protected_text:find("2 goes past " .. AV.code("M"), 1, true), st.protected_text)
            -- a bigger absorber: the whole hit, less its Resistance
            State.units.M.health = 12
            st = AV.prompt_stakes({
                type = "damage_absorb",
                player_key = "player1",
                context = { bearer_id = "M", target_id = "T", damage = 6, source_label = "Martyr's Vexillum" },
            })
            assert.are.equal(5, st.absorbed)
            assert.are.equal(7, st.absorber_hp_after)
            assert.are.equal(7, st.protected_hp_after)
            -- a bearer without Resistance at 1 health: DEFEATED and its price
            card_unit("N", "player1", { -1.6, 1, 0 }, MAULER, 1)
            State.units.N.attachments = { "Martyr's Vexillum" }
            st = AV.prompt_stakes({
                type = "damage_absorb",
                player_key = "player1",
                context = { bearer_id = "N", target_id = "T", damage = 3, source_label = "Martyr's Vexillum" },
            })
            assert.are.equal(1, st.absorbed)
            assert.are.equal(0, st.absorber_hp_after)
            local worth = Combat.defeat_mastery(MAULER)
            assert.truthy(
                st.attacks_note:find("hp 1 -> 0 (DEFEATED: the enemy +" .. worth .. ", you -10)", 1, true),
                st.attacks_note
            )
        end
    )

    it("W1 a Protection absorb keeps the engine's Protection path (the absorber's Resistance counts)", function()
        local AV = vex_board()
        State.units.M.health = 12
        local st = AV.prompt_stakes({
            type = "damage_absorb",
            player_key = "player1",
            context = {
                bearer_id = "M",
                target_id = "T",
                damage = 6,
                reduced_by = 0,
                source_label = "Protection Lv 1",
            },
        })
        assert.are.equal(5, st.absorbed)
        assert.are.equal(7, st.absorber_hp_after)
        -- the target's own reductions (reduced_by 1): absorb min(3 + 1, 1) = 1, suffered 0 (Resistance), the rest
        -- 3 + 1 - 1 - 1 = 2 to the target (templates.lua)
        State.units.M.health = 1
        st = AV.prompt_stakes({
            type = "damage_absorb",
            player_key = "player1",
            context = {
                bearer_id = "M",
                target_id = "T",
                damage = 3,
                reduced_by = 1,
                source_label = "Protection Lv 1",
            },
        })
        assert.are.equal(0, st.absorbed)
        assert.are.equal(5, st.protected_hp_after)
    end)

    it("W1 the public absorb line says what the absorber takes on its engine path", function()
        local AV = vex_board()
        local w = AV.opp_answer_text({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "M", target_id = "T", damage = 3, source_label = "Martyr's Vexillum" },
        }, "me", { absorb = true }, "me {..}")
        -- S236: the bearer's Resistance 1 counts (was "absorbs 1" / "absorbs 6" on the old Vexillum path)
        -- (S341 R39: the share taken off the target leads; what the bearer suffers after its reductions follows)
        assert.truthy(w:find("absorbs 1 of the damage for ", 1, true), w)
        assert.truthy(w:find("it suffers 0 after its reductions", 1, true), w)
        State.units.M.health = 12
        w = AV.opp_answer_text({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "M", target_id = "T", damage = 6, source_label = "Martyr's Vexillum" },
        }, "me", { absorb = true }, "me {..}")
        assert.truthy(w:find("absorbs 6 of the damage for ", 1, true), w)
        assert.truthy(w:find("it suffers 5 after its reductions", 1, true), w)
    end)
end)
