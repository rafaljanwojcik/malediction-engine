-- S108: the engine bug round from the headless play-console games (play2 E/F/G).
--
-- FIXED
--  1. A placement with no standee object (a raw `{position, staged_idx}` answer:
--     the play console, a bridge `exec`) was judged at the 0.75" fallback base
--     while the unit it created then read its card's real base -- so the deploy
--     door accepted a point the movement code treats as stacked, and both units
--     were frozen ("path blocked by <unit>"). The commit door (Bridge.place_unit)
--     now judges a model-less placement at the base the unit WILL read: its
--     card object's (unit.guid = card_guid), else the card's model on the table.
--  1b. The swept path test skips a model the mover already overlaps when the
--     segment never comes closer to it, so an overlap (however reached) is not
--     a permanent freeze -- moving apart is legal, moving into it is not.
--  2. Call the Fallen with no physical deck (headless) put the fetched card
--     back on the deck bottom ("repairing desync"); the shared tutor mirror
--     (Phases.mirror_deck_takes_to_hand) treats Bridge.NO_DECK_REASON as "no
--     physical layer" and keeps the logical move. Now so does Call the Fallen.
--  3. Duplicate with no copy of the ally left in the deck spent its echo and
--     said nothing. It now says so.
--
-- CHARACTERISED (not a bug, both sides of the boundary pinned)
--  6. Starting echo is the legacy card's printed value (Ihreniv 20, Andravon 25).
--  7. Thunderous Devastation's crit on Thundersteps at 9/20: 7+3+2 (Berserk) =
--     12 logged, then Devastate 3 as its own damage = 15 dealt.
--  9. Counterattack (melee defender) against a ranged shot: retaliates within
--     1" rim to rim, not at 1.9".
-- 10. Helm of Wrath's Resistance 2 only at <= half HP; Guardian's Aegis
--     Resistance 1 on the bearer and allies within 1".

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local said

-- The s68 reset: listeners registered by one test (a legacy, a unit's
-- skills) must not fire in the next.
local PRISTINE_EVENTS = Events.snapshot()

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    Legacies.reset()
    Legacies._last_wail_active = false
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

---A unit built from its REAL card (stats, skills), its base radius cached.
local function real_unit(id, owner, card, pos, r)
    local cd = CARD_DB[card]
    assert(cd, "spec: no card " .. card)
    local stats = Bridge._map_card_stats(cd)
    local skills = {}
    for _, s in ipairs(cd.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level or 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        guid = "g_" .. id,
    })
    Bridge._base_radius_cache["g_" .. id] = r or 0.75
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Actions.begin_activation(uid)
end

---Answer whatever is pending (bounded), recording the decision types seen.
local function drain(answer)
    local seen = {}
    for _ = 1, 10 do
        local d = State.pending_decision
        if not d then
            break
        end
        table.insert(seen, d.type)
        if type(answer) == "function" then
            State.resolve_decision(answer(d))
        else
            State.resolve_decision(answer)
        end
    end
    return seen
end

describe("S108 engine fixes", function()
    local saved_print

    before_each(function()
        _tts_mock.snapshot()
        reset_all()
        State.bot_players = {}
        Bridge._base_radius_cache = {}
        said = {}
        saved_print = _G.printToAll
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
    end)

    after_each(function()
        _G.printToAll = saved_print
        Combat._die_override = nil
        Combat._die_override_persist = false
        State.pending_decision = nil
        State.bot_players = {}
        Bridge._base_radius_cache = {}
        _tts_mock.restore()
    end)

    -- =====================================================================
    -- 1. The deploy door judges a model-less placement at the unit's real base
    -- =====================================================================
    describe("1. a placement with no standee is judged at the base the unit will have", function()
        local CARD = "Virtahn Battlecaster" -- 0.8865" box standee (Game.base_radius_of)
        local corner, sx, sz

        ---The harness world (models parked in the trays, the guid_<uid> stub)
        ---with player1's zone 1 and a round-1 deploy of CARD staged.
        local function world()
            -- Londriel's box ships the Battlecaster models (G game 1's pair).
            Game.play_one({ seed = 3, p1 = { seeker = "londriel" }, p2 = { seeker = "polinore" }, max_ticks = 0 })
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            State.deployment_zone = { player1 = 1, player2 = 2 }
            State.round = 1
            for uid in pairs(State.units) do
                State.units[uid] = nil
            end
            corner = Config.DEPLOYMENT_CORNERS[1]
            sx = corner[1] > 0 and -1 or 1
            sz = corner[3] > 0 and -1 or 1
            State.deploy_state = { staged = { player1 = { { card_name = CARD } } } }
        end

        ---A point `along` inches from the zone corner on its diagonal.
        local function diag(along)
            local f = along / math.sqrt(2)
            return { corner[1] + sx * f, 1.1, corner[3] + sz * f }
        end

        ---An already-deployed CARD unit at 2.5" along the diagonal (model-less:
        ---the world's guid_<uid> stub answers its real base).
        local function deployed_neighbour()
            State.units.u0 = { card_name = CARD, guid = "guid_u0", owner = "player1", position = diag(2.5) }
            local r = Bridge.get_base_radius("guid_u0")
            assert.is_near(Game.base_radius_of(CARD), r, 1e-9, "fixture: the neighbour reads the card's real base")
            return r
        end

        it("refuses a point 0.024 in. inside the real bases (the reported G-E1 placement)", function()
            world()
            local r0 = deployed_neighbour()
            local r = Game.base_radius_of(CARD)
            local res = Bridge.place_unit("player1", 1, diag(2.5 + r0 + r - 0.024), nil)
            assert.is_false(res.valid, "accepted an overlapping base")
            assert.is_truthy(tostring(res.reason):find("would overlap u0", 1, true), tostring(res.reason))
            assert.are.equal(1, #State.deploy_state.staged.player1, "the card stays staged")
        end)

        it("accepts the point just outside, and the unit then reads the radius the door judged", function()
            world()
            local r0 = deployed_neighbour()
            local r = Game.base_radius_of(CARD)
            local res = Bridge.place_unit("player1", 1, diag(2.5 + r0 + r + 0.01), nil)
            assert.is_true(res.valid, tostring(res.reason))
            local u = State.units[res.unit_id]
            assert.is_near(r, Movement.base_radius_of(u), 1e-9, "movement reads the base the door judged")
            assert.is_false(
                (Movement.position_blocked_by_model(u.position, Movement.base_radius_of(u), { [res.unit_id] = true })),
                "the movement code does not see the new unit as stacked"
            )
        end)

        it("a dropped standee (the human's door) is still judged at the standee's own base", function()
            world()
            local r0 = deployed_neighbour()
            local model = nil
            for _, o in ipairs(Game.World._current.models) do
                if o.getName() == CARD then
                    model = o
                    break
                end
            end
            assert.is_table(model, "fixture: a " .. CARD .. " model in the tray")
            local r = Bridge.get_base_radius(model.guid)
            assert.is_false(
                (Bridge.validate_placement("player1", diag(2.5 + r0 + r - 0.024), model, CARD)),
                "overlap refused"
            )
            assert.is_true((Bridge.validate_placement("player1", diag(2.5 + r0 + r + 0.01), model, CARD)), "clear")
        end)

        it("a staged entry with a physical card judges at the card object's base (what unit.guid reads)", function()
            world()
            local r0 = deployed_neighbour()
            State.deploy_state.staged.player1[1].card_guid = "card_g1"
            Bridge._base_radius_cache["card_g1"] = 1.2
            local bad = Bridge.place_unit("player1", 1, diag(2.5 + r0 + 1.2 - 0.05), nil)
            assert.is_false(bad.valid, "judged at the card's 1.2 in., not the 0.75 fallback nor the model's")
            local ok = Bridge.place_unit("player1", 1, diag(2.5 + r0 + 1.2 + 0.01), nil)
            assert.is_true(ok.valid, tostring(ok.reason))
            assert.are.equal("card_g1", State.units[ok.unit_id].guid)
        end)

        it("no model and no card object: the 0.75 fallback, as before", function()
            world()
            State.deploy_state.staged.player1[1].card_name = "Boneclaw Raider"
            for _, o in ipairs(Game.World._current.models) do
                o.destroyed = true
            end
            State.units.u0 = { card_name = CARD, guid = "guid_u0", owner = "player1", position = diag(2.5) }
            local r0 = Bridge.get_base_radius("guid_u0")
            assert.is_false(Bridge.place_unit("player1", 1, diag(2.5 + r0 + 0.75 - 0.02), nil).valid)
            assert.is_true(Bridge.place_unit("player1", 1, diag(2.5 + r0 + 0.75 + 0.02), nil).valid)
        end)
    end)

    -- =====================================================================
    -- 1b. An overlap already there is not a permanent freeze
    -- =====================================================================
    describe("1b. a unit that already overlaps another may move apart, never into it", function()
        local function pair()
            State.current_phase = "action"
            real_unit("A", "player1", "Dead-at-Arms", { 0, 1, 0 }, 0.8865)
            real_unit("B", "player1", "Dead-at-Arms", { 1.749, 1, 0 }, 0.8865) -- 0.024 in. overlap
        end

        it("straight away from the overlapped base: valid (it was 'path blocked by B')", function()
            pair()
            local r = Movement.validate_move("A", { -3, 1, 0 })
            assert.is_true(r.valid, tostring(r.reason))
            local side = Movement.validate_move("A", { 0, 1, 3 })
            assert.is_true(side.valid, "perpendicular: the gap only grows -- " .. tostring(side.reason))
        end)

        it("toward or past it: still blocked", function()
            pair()
            local r = Movement.validate_move("A", { 0.5, 1, 0 })
            assert.is_false(r.valid)
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 1, 1, 2 }, 0.8865, { A = true })
            assert.is_false(clear, "a diagonal that closes on B is blocked")
        end)

        it("a model the mover does NOT overlap still blocks a segment that passes it", function()
            pair()
            real_unit("C", "player2", "Dead-at-Arms", { -3, 1, 0 }, 0.8865)
            assert.is_false((Movement.has_clear_charge_path({ 0, 1, 0 }, { -6, 1, 0 }, 0.8865, { A = true })))
        end)

        it("the S101 hoisted search predicate answers the same as the stock sweep", function()
            pair()
            local seg_ok = Movement._search_predicates(0.8865, "g_A", { A = true })
            for _, dest in ipairs({ { -3, 1, 0 }, { 0, 1, 3 }, { 0.5, 1, 0 }, { 1, 1, 2 } }) do
                local stock = Movement.has_clear_charge_path({ 0, 1, 0 }, dest, 0.8865, { A = true })
                assert.are.equal(
                    stock and true or false,
                    seg_ok({ 0, 1, 0 }, dest),
                    "dest " .. dest[1] .. "," .. dest[3]
                )
            end
            assert.is_true(seg_ok({ 0, 1, 0 }, { -3, 1, 0 }), "moving apart is clear in the hoist too")
        end)
    end)

    -- =====================================================================
    -- 2. Call the Fallen headless keeps the fetched card in hand
    -- =====================================================================
    describe("2. Call the Fallen with no physical deck", function()
        local function kill_with_legacy()
            State.current_phase = "action"
            State.players.player1.legacy_card = "Call the Fallen"
            EffectRegistry.register_legacy("player1", "Call the Fallen")
            State.players.player1.deck = { "Stitched Corpse", "Dead-at-Arms" }
            real_unit("K", "player1", "Dead-at-Arms", { 0, 1, 0 })
            real_unit("V", "player2", "Boneclaw Raider", { 9, 1, 9 })
            activate("K")
            Combat.apply_damage("V", 99, { source = "test" })
            Combat.process_defeat("V", "K", function() end)
            assert.are.equal(
                "call_the_fallen",
                State.pending_decision and State.pending_decision.type,
                "fixture: the legacy prompt is open"
            )
        end

        it("the fetched card is in hand and out of the deck; no desync line", function()
            kill_with_legacy()
            State.resolve_decision({ card_name = "Stitched Corpse" })
            local hand = State.players.player1.hand
            local n_hand, n_deck = 0, 0
            for _, c in ipairs(hand) do
                n_hand = n_hand + ((c == "Stitched Corpse") and 1 or 0)
            end
            for _, c in ipairs(State.players.player1.deck) do
                n_deck = n_deck + ((c == "Stitched Corpse") and 1 or 0)
            end
            assert.are.equal(1, n_hand, "in hand")
            assert.are.equal(0, n_deck, "out of the deck")
            assert.are.equal(0, #lines_with("repairing desync"))
            assert.are.equal(1, #lines_with("[Call the Fallen] player1 reveals Stitched Corpse"))
        end)

        it("a deck that EXISTS but cannot yield the card is still repaired", function()
            kill_with_legacy()
            local saved_take = Bridge.take_deck_card_to_hand
            Bridge.take_deck_card_to_hand = function(_, _, cb)
                cb(false, "card not found in the physical deck")
            end
            State.resolve_decision({ card_name = "Stitched Corpse" })
            Bridge.take_deck_card_to_hand = saved_take
            for _, c in ipairs(State.players.player1.hand) do
                assert.are_not.equal("Stitched Corpse", c, "the repair pulls it back out of the hand")
            end
            assert.are.equal(1, #lines_with("repairing desync"))
        end)
    end)

    -- =====================================================================
    -- 3. Duplicate with no copy in the deck says so
    -- =====================================================================
    describe("3. Duplicate with no copy of the ally left", function()
        local function cast(deck)
            State.current_phase = "action"
            real_unit("caster", "player1", "Dead-at-Arms", { -10, 1, -10 })
            real_unit("ally", "player1", "Dead-at-Arms", { 0, 1, 0 })
            activate("caster")
            table.insert(State.players.player1.hand, "Duplicate")
            State.players.player1.echo = 10
            State.players.player1.deck = deck
            return Spells.play_spell("player1", "Duplicate", { "ally" })
        end

        local function copies()
            local n = 0
            for id in pairs(State.units) do
                n = n + (id:find("^deployed_") and 1 or 0)
            end
            return n
        end

        it("no copy: nothing deployed, and the chat names the empty search", function()
            cast({ "Stitched Corpse" })
            assert.are.equal(0, copies())
            local l = lines_with("[Duplicate]")
            assert.are.equal(1, #l, "one line")
            assert.is_truthy(l[1]:find("no copy of Dead-at-Arms", 1, true), l[1])
        end)

        it("a copy: deployed, and no such line", function()
            cast({ "Dead-at-Arms", "Stitched Corpse" })
            assert.are.equal(1, copies())
            assert.are.equal(0, #lines_with("no copy of"))
        end)
    end)

    -- =====================================================================
    -- 6, 7, 9, 10: characterised -- the engine is right
    -- =====================================================================
    it("6. the starting echo is the legacy's printed value (Ihreniv 20 for Griza, Andravon 25)", function()
        assert.are.equal(20, CARD_DB["Ihreniv"].echo_cost)
        assert.are.equal(20, CARD_DB["Liena, Who Dreams"].echo_cost)
        assert.are.equal(25, CARD_DB["Andravon"].echo_cost)
        local r = Game.play_one({ seed = 1, p1 = { seeker = "griza" }, p2 = { seeker = "vorendal" }, max_ticks = 0 })
        assert.are.equal("Ihreniv", State.players.player1.legacy_card, tostring(r.reason))
        assert.are.equal(20, State.players.player1.echo)
        assert.are.equal(CARD_DB[State.players.player2.legacy_card].echo_cost, State.players.player2.echo)
    end)

    it("7. Thunderous Devastation crit on Thundersteps at 9/20: 12 logged, + Devastate 3 = 15 dealt", function()
        State.current_phase = "action"
        real_unit("T", "player1", "Thundersteps", { 0, 1, 0 })
        real_unit("K", "player2", "Boneclaw Raider", { 2.0, 1, 0 })
        State.units.T.health = 9 -- Berserk 2 on: 9 <= 20 / 2
        State.units.K.health, State.units.K.max_health = 30, 30
        activate("T")
        State.players.player1.echo = 10
        table.insert(State.players.player1.hand, "Thunderous Devastation")
        assert.is_true(Spells.play_spell("player1", "Thunderous Devastation", { "T" }).valid)
        Combat._die_override = 15 -- a hit, upgraded to a crit
        Actions.perform_attack("T", "K", "melee", function() end)
        drain(function(d)
            return d.type == "knockback_decision" and 0 or "decline"
        end)
        assert.are.equal(1, #lines_with("hit upgraded to critical hit"))
        assert.are.equal(15, 30 - State.units.K.health)
    end)

    describe("9. Counterattack against a ranged shot (melee defender)", function()
        local function shoot(gap)
            State.current_phase = "action"
            real_unit("A", "player1", "Citadel Crossbowman", { 0, 1, 0 })
            real_unit("D", "player2", "Armored Revenant", { 1.5 + gap, 1, 0 }) -- rims 0.75 + 0.75
            activate("A")
            Combat._die_override = 15
            Actions.perform_attack("A", "D", "ranged", function() end)
            return drain("decline")
        end

        it('0.9" rim to rim: it retaliates (a die is rolled for it)', function()
            assert.are.same({ "die_roll" }, shoot(0.9))
        end)

        it('1.9" rim to rim: no retaliation', function()
            assert.are.same({}, shoot(1.9))
        end)
    end)

    describe("10. Resistance on the two relics", function()
        it("Helm of Wrath: Resistance 2 at <= half HP only (12 hp: 7 takes full, 6 takes 2 less)", function()
            real_unit("H", "player1", "Boneclaw Raider", { 0, 1, 0 })
            assert.is_true((EffectRegistry.equip_attachment("H", "Helm of Wrath")))
            State.units.H.health = 7
            Combat.apply_damage("H", 5, { source = "test" })
            assert.are.equal(2, State.units.H.health, "7 > 6: no Resistance")
            State.units.H.health = 6
            Combat.apply_damage("H", 5, { source = "test" })
            assert.are.equal(3, State.units.H.health, "6 <= 6: 5 - 2")
        end)

        it("Guardian's Aegis: Resistance 1 on the bearer and an ally within 1 in., not one at 1.5 in.", function()
            real_unit("G", "player1", "Boneclaw Raider", { 0, 1, 0 })
            real_unit("N", "player1", "Boneclaw Raider", { 2.4, 1, 0 }) -- rim 0.9
            real_unit("F", "player1", "Boneclaw Raider", { 3.0, 1, 0 }) -- rim 1.5
            assert.is_true((EffectRegistry.equip_attachment("G", "Guardian's Aegis")))
            Combat.apply_damage("G", 4, { source = "test" })
            Combat.apply_damage("N", 4, { source = "test" })
            Combat.apply_damage("F", 4, { source = "test" })
            assert.are.equal(9, State.units.G.health, "bearer: 4 - 1")
            assert.are.equal(9, State.units.N.health, "nearby ally: 4 - 1")
            assert.are.equal(8, State.units.F.health, "1.5 in. away: full")
        end)
    end)
end)
