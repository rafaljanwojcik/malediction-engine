-- S165 (agent bridge round 15b, the Lua side): the seat's view (lua/agent_view.lua) after round 15's Python side.
-- docs/dev/agent_bridge.md "Round 15b".
--
--   1  the charge pick lists only the candidates the charge's own landing check accepts (an off-trajectory one,
--      "a charge cannot flank", was listed and refused every time); the granted charge pick the same
--   2  check_move `granted = true`: judged as the granted move the seat is being asked for, `granted` echoed
--   3  `only_own` on a damage spell's menu row whose every legal target is the seat's own unit
--   4  the end row's `stops` only with AP left and another real choice
--   5  Barter's deck pick is public ("Search your deck for an item and reveal it")
--   6  `ends_text` on a row flagged `ends_activation`

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"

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

local function row_of(opts, f)
    for _, o in ipairs(opts) do
        if f(o) then
            return o
        end
    end
    return nil
end

describe("S165 agent bridge round 15b (Lua view)", function()
    local saved = {}
    local function stub(tbl, key, fn)
        table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
        tbl[key] = fn
    end

    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        for i = #saved, 1, -1 do
            saved[i].tbl[saved[i].key] = saved[i].val
        end
        saved = {}
        if State then
            State.bot_players = {}
            State.pending_decision = nil
            State.current_activation = nil
            State._legacy_effects = {}
        end
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function av(me)
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = me or "player1"
        AV._rc = {}
        return AV
    end

    local function activate(uid)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = State.units[uid].owner
        State.initiative = State.units[uid].owner
        Engagement.update()
        local r = Actions.begin_activation(uid)
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    end

    ---The charger A at the origin, its target B straight ahead (3" rim), the drop just short of B on the line; C beside
    ---the drop (0.4" rim from the charger's base there), off the line from A through the drop.
    local function charge_board()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 0, 1, 0 }, MAULER)
        card_unit("C", "player2", { 0, 1, 0 }, MAULER)
        local ra = Movement.base_radius_of(State.units.A)
        local rb = Movement.base_radius_of(State.units.B)
        local rc = Movement.base_radius_of(State.units.C)
        local bx = Movement.to_tts(ra + rb + 3)
        State.units.B.position = { bx, 1, 0 }
        local dx = bx - Movement.to_tts(ra + rb + 0.05)
        State.units.C.position = { dx, 1, Movement.to_tts(ra + rc + 0.4) }
        return { dx, 1, 0 }
    end

    it(
        "1. the charge pick lists only what the landing check accepts (the off-trajectory candidate is left out)",
        function()
            local dest = charge_board()
            activate("A")
            local AV = av("player1")
            -- the engine's facts this example stands on: both candidates in reach of the drop, C refused as a flank
            local lb = Phases._charge_landing("A", "B", dest)
            assert(lb.valid, "fixture: the straight-in landing on B is legal: " .. tostring(lb.reason))
            local lc = Phases._charge_landing("A", "C", dest)
            assert(
                not lc.valid and tostring(lc.reason):find("cannot flank", 1, true),
                "fixture: " .. tostring(lc.reason)
            )
            -- S237 round 2 (F3): the drag door itself now keeps only the candidates
            -- whose landing it accepts, so this drop charges B with no pick at all.
            local v = Phases.charge_drop_verdict("A", dest)
            assert.are.same({ "B" }, v.candidates)
            assert.are.equal("landing", v.stage)
            -- The view's filter stays as defence in depth (and for the granted pick
            -- below, a different door): a pick listing the flank, built by hand.
            local d = {
                type = "action_charge_pick_target",
                player_key = "player1",
                context = { unit_id = "A", destination = dest, candidates = { "B", "C" } },
            }
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local codes = {}
            for _, o in ipairs(opts) do
                if o.kind == "charge" then
                    codes[#codes + 1] = o.send.target_id
                end
            end
            assert.are.same({ "B" }, codes)
            assert.truthy(row_of(opts, function(o)
                return o.kind == "cancel"
            end))
            -- the granted charge's pick: the same list, the same check
            local gd = {
                type = "action_granted_charge_pick",
                player_key = "player1",
                context = { unit_id = "A", destination = dest, candidates = { "B", "C" } },
            }
            local gopts = AV.options({ pk = "player1", kind = "decision", decision = gd })
            local gcodes = {}
            for _, o in ipairs(gopts) do
                if o.kind == "charge" then
                    gcodes[#gcodes + 1] = o.send.target_id
                end
            end
            assert.are.same({ "B" }, gcodes)
            -- the predicate itself: the one the landing check accepts, not the flank
            assert.is_true(AV.charge_pick_ok(gd, "B"))
            assert.is_false(AV.charge_pick_ok(gd, "C"))
        end
    )

    local function move_board()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { -20, 1, -20 }, MAULER)
    end

    it("2. check_move granted=true judges the granted move's cap and echoes granted", function()
        move_board()
        local AV = av("player1")
        local spd = AV.spd_of("A")
        assert(spd >= 4, "fixture: SPD " .. tostring(spd))
        local far = Movement.to_tts(spd - 0.5)
        State.pending_decision = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "A", max_inches = 2 },
        }
        local code = AV.code("A")
        -- the unit's own move reaches the point
        local plain = AV.query({ op = "check_move", unit = code, target = { far, 0 } })
        assert.is_true(plain.valid, AV.json(plain))
        assert.is_nil(plain.granted)
        assert.is_nil(plain.landing)
        -- the grant ("moves up to 2 inches"): the door clamps the drop to its cap (Phases._granted_destination), so
        -- the check says where the unit really ends
        local g = AV.query({ op = "check_move", unit = code, target = { far, 0 }, granted = true })
        assert.is_true(g.valid, AV.json(g))
        assert.is_true(g.granted)
        assert.truthy(tostring(g.nudged):find("clamped to the grant's 2\"", 1, true), AV.json(g))
        assert.truthy(g.landing and Movement.to_inches(g.landing.x) <= 2.05, AV.json(g))
        -- the engine's own door agrees: the clamped point passes its check with the grant's opts
        local cd = Phases.move_clamp_core("A", { far, 1, 0 }, 2)
        assert.is_true(Movement.validate_move("A", cd, Movement.grant_move_opts("A", 2)).valid)
        -- a refusal's way out by the grant's bound: its cap named, the nearest point within it
        local wo = AV.refusal_way_out("A", far, 0, "blocked", AV.grant_check("A"))
        assert.truthy(wo.text:find('the granted move is at most 2"', 1, true), wo.text)
        assert.truthy(wo.x and Movement.to_inches(wo.x) <= 2.05, wo.text)
        local wo_plain = AV.refusal_way_out("A", far, 0, "blocked")
        assert.truthy(wo_plain.text:find("its speed is", 1, true), wo_plain.text)
        assert.truthy(Movement.to_inches(wo_plain.x) > 2.5, wo_plain.text)
        -- a point within the cap is legal, echoed
        local ok = AV.query({ op = "check_move", unit = code, target = { Movement.to_tts(1.5), 0 }, granted = true })
        assert.is_true(ok.valid, AV.json(ok))
        assert.is_true(ok.granted)
        -- another unit than the grant's: refused as a fact
        card_unit("A2", "player1", { -5, 1, 5 }, RAIDER)
        local other = AV.query({ op = "check_move", unit = AV.code("A2"), target = { -5, 5.5 }, granted = true })
        assert.is_false(other.valid, AV.json(other))
        assert.is_true(other.granted)
        assert.truthy(tostring(other.reason):find(code, 1, true), other.reason)
        -- no granted prompt up: the normal move check, no echo
        State.pending_decision = nil
        local none = AV.query({ op = "check_move", unit = code, target = { far, 0 }, granted = true })
        assert.is_true(none.valid, AV.json(none))
        assert.is_nil(none.granted)
        -- a granted prompt of the OTHER seat is not this seat's grant
        State.pending_decision = {
            type = "action_granted_move",
            player_key = "player2",
            context = { unit_id = "A", max_inches = 2 },
        }
        local theirs = AV.query({ op = "check_move", unit = code, target = { far, 0 }, granted = true })
        assert.is_nil(theirs.granted)
    end)

    it("2b. a granted shift is checked when the grant offers one, refused as a fact when it does not", function()
        move_board()
        local AV = av("player1")
        local code = AV.code("A")
        State.pending_decision = {
            type = "action_granted_ap_choose",
            player_key = "player1",
            context = { unit_id = "A", ap_budget = 2, can_shift = true },
        }
        local s = AV.query({
            op = "check_move",
            unit = code,
            target = { Movement.to_tts(2), 0 },
            shift = true,
            granted = true,
        })
        assert.is_true(s.valid, AV.json(s))
        assert.is_true(s.granted)
        State.pending_decision.context.can_shift = false
        local n = AV.query({
            op = "check_move",
            unit = code,
            target = { Movement.to_tts(2), 0 },
            shift = true,
            granted = true,
        })
        assert.is_false(n.valid, AV.json(n))
        assert.is_true(n.granted)
        assert.truthy(tostring(n.reason):find("no shift", 1, true), n.reason)
    end)

    it(
        "3. only_own: a damage spell whose every legal target is the seat's own unit; not a heal, not with an enemy",
        function()
            State.init()
            State.round = 3
            State.current_phase = "action"
            State._legacy_effects = {}
            card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("A2", "player1", { 4, 1, 4 }, RAIDER)
            State.players.player1.hand = { "Unmake" }
            State.players.player1.echo = 20
            activate("A")
            local AV = av("player1")
            assert.is_true(AV.spell_only_own("player1", "Unmake"))
            State.pending_decision = nil
            Phases._prompt_action()
            local d = State.pending_decision
            assert(d and d.type == "action_choose_action", "fixture: the menu")
            local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
            local row = row_of(opts, function(o)
                return o.kind == "spell" and o.card == "Unmake"
            end)
            assert(row, "fixture: Unmake is offered: " .. AV.json(opts))
            assert.is_true(row.only_own)
            -- an enemy it can target: not only own
            card_unit("E", "player2", { -10, 1, -10 }, MAULER)
            assert.is_nil(AV.spell_only_own("player1", "Unmake"))
            -- an enemy the seat controls through Entrap the Mind is not one of its own (FAQ p20: "just an ally")
            State.units.E.owner = "player1"
            State.units.E._entrapped_true_owner = "player2"
            assert.is_nil(AV.spell_only_own("player1", "Unmake"))
            State.units.E = nil
            assert.is_true(AV.spell_only_own("player1", "Unmake"))
            -- a spell with no damage figure (a heal on allies): never flagged
            local heal = nil
            for name, def in pairs(Spells.DEFINITIONS) do
                if not heal and def.effect == "heal" and def.target_filter == "allies" and CARD_DB[name] then
                    heal = name
                end
            end
            assert(heal, "fixture: a heal spell")
            assert.is_nil(AV.spell_only_own("player1", heal))
        end
    )

    it("4. the end row's stop: only with AP left and another real choice", function()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local AV = av("player1")
        stub(AV, "end_stop", function()
            return "A stays in reach"
        end)
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "A" } }
        local function rows(ap, others)
            State.current_activation = { unit_id = "A", ap_remaining = ap, granted_actions = {} }
            local out = { { kind = "end", label = "end", send = "end" } }
            for _, o in ipairs(others) do
                out[#out + 1] = o
            end
            AV.r15_rows({ pk = "player1" }, d, d.context, out, {})
            return out[1]
        end
        local move = { kind = "move", label = "move toward E1", send = { action = "move", destination = { 1, 1, 1 } } }
        assert.are.same({ "A stays in reach" }, rows(2, { move }).stops)
        -- 0 AP: ending is no choice
        assert.is_nil(rows(0, { move }).stops)
        -- AP left but the end is the only option
        assert.is_nil(rows(2, {}).stops)
        -- the other rows do nothing now (useful = false): no real choice
        local idle = { kind = "skill", label = "skill Heal", useful = false, send = { action = "skill" } }
        assert.is_nil(rows(2, { idle }).stops)
        -- a cancel is no choice either
        assert.is_nil(rows(1, { { kind = "cancel", label = "cancel", send = "cancel" } }).stops)
        assert.are.same({ "A stays in reach" }, rows(1, { idle, move }).stops)
    end)

    it("5. Barter's deck pick is public: 'Search your deck for an item and reveal it'", function()
        State.init()
        State.round = 3
        State.current_phase = "action"
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local AV = av("player1")
        assert.truthy(
            tostring(CARD_DB.Barter.ability_text):find("Search your deck for an item and reveal it", 1, true),
            "card text drift"
        )
        assert(CARD_DB["Horned Helmet"], "fixture drift: Horned Helmet")
        local bs = Spells.DEFINITIONS.Barter.target_slots[1]
        local ctx = { card_name = "Barter", prompt = bs.prompt }
        assert.are.equal(
            "Horned Helmet",
            AV.slot_public_words("action_select_spell_slot_card_name", ctx, { card_name = "Horned Helmet" })
        )
        -- the other seat's line, after the cast was named on the menu
        AV.opp_answer_text(
            { type = "action_choose_action", player_key = "player2", context = {} },
            "me",
            { action = "spell", card_name = "Barter" },
            "me"
        )
        local d = { type = "action_select_spell_slot_card_name", player_key = "player2", context = ctx }
        for _, label in ipairs({ "me", "Horned Helmet" }) do
            local w =
                AV.opp_answer_text(d, label, { card_name = "Horned Helmet" }, label .. " {card_name=Horned Helmet}")
            AV.C.log = { "[OPP] " .. d.type .. " -> " .. w .. " (act=nil)" }
            AV.C.log_seat = { "player2" }
            local s = AV.seat_line(1)
            assert.truthy(s and s:find("Horned Helmet (for Barter)", 1, true), tostring(s))
            assert.truthy(s:find("[revealed]", 1, true), s)
            assert.is_nil(s:find("hidden", 1, true), s)
        end
        -- the journal (the mod's path) names it too
        AV.journal_reset()
        AV.on_decision(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { action = "spell", card_name = "Barter" }
        )
        AV.on_decision(d, { card_name = "Horned Helmet" })
        -- round 17 (review14d M1, ruling 40): a cast's slot lines are held until the cast is played (on_spell_played
        -- flushes them)
        AV.journal_flush_cast("player2")
        local j = AV.J.lines[#AV.J.lines]
        assert.truthy(j and j.text:find("Horned Helmet", 1, true), AV.json(AV.J.lines))
        -- a deck pick the text does not reveal stays hidden in the journal (Hunter's Sense)
        AV.on_decision(
            { type = "action_choose_action", player_key = "player2", context = {} },
            { action = "spell", card_name = "Hunter's Sense" }
        )
        local n0 = #AV.J.lines
        AV.on_decision({
            type = "action_select_spell_slot_card_name",
            player_key = "player2",
            context = { card_name = "Hunter's Sense" },
        }, { card_name = "Horned Helmet" })
        AV.journal_flush_cast("player2") -- round 17 (ruling 40): held until played
        for k = n0 + 1, #AV.J.lines do
            assert.is_nil(AV.J.lines[k].text:find("Horned Helmet", 1, true), AV.J.lines[k].text)
        end
        -- Hunter's Sense's kept card stays secret (the allow-list is unchanged for it)
        assert.are.equal(
            "hidden",
            AV.choice_class("action_select_spell_slot_card_name", { card_name = "Hunter's Sense" })
        )
    end)

    it("6. ends_text on a row flagged ends_activation", function()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("A2", "player1", { 2.5, 1, 0 }, RAIDER)
        card_unit("E", "player2", { -12, 1, 12 }, MAULER)
        local card = nil
        for name, def in pairs(Spells.DEFINITIONS) do
            if not card and def.effect == "corpse_explosion" and CARD_DB[name] then
                card = name
            end
        end
        assert(card, "fixture: Corpse Explosion")
        activate("A")
        local AV = av("player1")
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = { card_name = card, valid_targets = { "A", "A2" } },
        }
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        local own = row_of(opts, function(o)
            return o.target == AV.code("A")
        end)
        assert(own, "fixture: the active unit is a listed target: " .. AV.json(opts))
        assert.is_true(own.ends_activation)
        assert.truthy(own.ends_text and own.ends_text:find("ends this activation", 1, true), tostring(own.ends_text))
        assert.is_nil(own.ends_text:find("^ %("), own.ends_text)
        local other = row_of(opts, function(o)
            return o.target == AV.code("A2")
        end)
        assert.is_nil(other and other.ends_text)
    end)
end)
