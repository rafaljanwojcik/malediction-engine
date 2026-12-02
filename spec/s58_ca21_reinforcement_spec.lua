-- S58 / audit CA-21 (+ register D-13 for one card): the deploy door has ONE
-- rim-to-rim reinforcement predicate (Movement.validate_reinforcement), and
-- Answer the Call measures the same metric with the same epsilon through the
-- same primitive -- it cannot CALL the predicate, since its anchor is an
-- ENGAGED ally, which the predicate refuses.
--
-- WHAT WAS WRONG. `Movement.validate_reinforcement` measured CENTRE distance
-- and had zero production callers; the live deploy door ran a bridge
-- file-local (`_validate_reinforcement_rim`, rim-to-rim with real base radii)
-- that no spec and no bot could call. Register row S-16 then recorded the
-- bridge ring as "a visual approximation" of the centre rule -- backwards --
-- and Answer the Call's S35 position_filter + resolver were built on that
-- text: centre <= 1" with ~0.75" bases means every legal drop stacked the
-- summoned unit on its anchor, and `Spells._deploy_unit` has no overlap test
-- (D-13), so the stack shipped.
--
-- WHAT THIS PINS.
--   A. `Movement.validate_reinforcement(position, owner, placed_radius)` is
--      rim-to-rim: centre minus the placed base minus the anchor's base (read
--      through Bridge.get_base_radius, 0.75" without a standee), and it
--      reports the closest anchor so a door can tell the seat which way to
--      nudge. The anchor clauses (owned, previous round, unengaged-or-Rally)
--      are re-pinned THROUGH the rim form.
--   B. The bridge's deploy door DELEGATES to it (a spy, not a text match --
--      two copies of the same text would pass a text match).
--   C. Answer the Call's position_filter and resolver agree, clause for
--      clause: rim-to-rim <= 1" of the engaged ally (two-sided, the summoned
--      unit's base at the fallback radius), and the destination may not
--      overlap any unit's or husk's base -- refused BY NAME, before the unit's
--      echo is deducted, at both doors.
--
-- Driven the way spec/s35_channel_defs_spec.lua drives it: the real cast door
-- (Phases._action_spell) answered per slot, and Spells.play_spell with a
-- scripted array for the resolver-only pins.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("terrain")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("phases")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S58 CA-21: the reinforcement rim predicate and Answer the Call", function()
    local said

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---@param unit_id string
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[]
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---@param list string[]
    ---@param name string
    ---@return boolean
    local function has(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---The deployed Armored Revenant, or nil.
    ---@return table|nil
    local function deployed_revenant()
        for _, u in pairs(State.units) do
            if u.card_name == "Armored Revenant" then
                return u
            end
        end
        return nil
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- A. Movement.validate_reinforcement is rim-to-rim
    -- ============================================================

    describe("Movement.validate_reinforcement (rim-to-rim)", function()
        ---An owned, previous-round, unengaged anchor at {5,1,5}.
        ---@param opts? table
        ---@return string
        local function seed_anchor(opts)
            local o = { unit_id = "anchor", owner = "player1", position = { 5, 1, 5 }, deployed_this_round = false }
            for k, v in pairs(opts or {}) do
                o[k] = v
            end
            return make_unit(o)
        end

        it("accepts a placement 2.2 inches centre-to-centre (rim 0.7 with two 0.75 bases)", function()
            seed_anchor()
            local result = Movement.validate_reinforcement({ 7.2, 1, 5 }, "player1")
            assert.is_true(result.valid, "2.2 - 0.75 - 0.75 = 0.7 <= 1: this is the band the centre rule refused")
        end)

        it("rejects 2.6 inches and names the closest anchor with its rim distance", function()
            seed_anchor()
            local result = Movement.validate_reinforcement({ 7.6, 1, 5 }, "player1")
            assert.is_false(result.valid, "2.6 - 1.5 = 1.1 > 1")
            assert.are.equal("anchor", result.closest_uid, "the closest anchor is reported for the nudge hint")
            assert.is_near(1.1, result.closest_rim, 0.0001, "the rim distance the verdict was made on")
            assert.is_truthy(
                type(result.reason) == "string" and result.reason:find("rim-to-rim", 1, true),
                "the reason says rim-to-rim, not centre: " .. tostring(result.reason)
            )
        end)

        it("accepts the +0.001 boundary and refuses just past it", function()
            seed_anchor()
            assert.is_true(Movement.validate_reinforcement({ 7.5005, 1, 5 }, "player1").valid, "rim 1.0005 <= 1.001")
            assert.is_false(Movement.validate_reinforcement({ 7.502, 1, 5 }, "player1").valid, "rim 1.002 > 1.001")
        end)

        it("honours the placed base radius (the third argument)", function()
            seed_anchor()
            -- 2.8" centre: with a 1.0" placed base the rim is 1.05 (refused);
            -- with a 1.1" base it is 0.95 (accepted).
            assert.is_false(Movement.validate_reinforcement({ 7.8, 1, 5 }, "player1", 1.0).valid)
            assert.is_true(Movement.validate_reinforcement({ 7.8, 1, 5 }, "player1", 1.1).valid)
        end)

        it("reads the ANCHOR's base through Bridge.get_base_radius", function()
            seed_anchor({ guid = "anchor_guid" })
            -- 2.8" centre, placed 0.75: a 0.75 anchor leaves rim 1.3 (refused);
            -- a 1.15 anchor (the live standee measurement) leaves 0.9 (accepted).
            Bridge.get_base_radius = function(guid)
                if guid == "anchor_guid" then
                    return 1.15
                end
                return 0.75
            end
            assert.is_true(Movement.validate_reinforcement({ 7.8, 1, 5 }, "player1").valid)
            Bridge.get_base_radius = function()
                return 0.75
            end
            assert.is_false(Movement.validate_reinforcement({ 7.8, 1, 5 }, "player1").valid)
        end)

        it("says so when NO anchor is eligible at all", function()
            make_unit({ unit_id = "fresh", owner = "player1", position = { 5, 1, 5 }, deployed_this_round = true })
            local result = Movement.validate_reinforcement({ 7.2, 1, 5 }, "player1")
            assert.is_false(result.valid)
            assert.is_nil(result.closest_uid)
            assert.is_truthy(
                type(result.reason) == "string" and result.reason:find("no eligible reinforcement anchor", 1, true),
                tostring(result.reason)
            )
        end)

        it("re-pins the anchor clauses through the rim form: engaged, Rally, this round, enemy", function()
            -- Engaged anchor: refused.
            seed_anchor()
            make_unit({ unit_id = "foe", owner = "player2", position = { 5, 1, 7 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("anchor"), "precondition")
            assert.is_false(Movement.validate_reinforcement({ 7.2, 1, 5 }, "player1").valid, "engaged anchor")

            -- Rally: the same engaged anchor accepts.
            EffectRegistry.register({
                source_id = "anchor",
                unit_id = "anchor",
                skill_name = "Rally",
                level = 1,
                source_type = "unit_skill",
                owner = "player1",
            })
            assert.are.equal(1, EffectRegistry.has_skill("anchor", "Rally"), "precondition: Rally granted")
            assert.is_true(Movement.validate_reinforcement({ 7.2, 1, 5 }, "player1").valid, "Rally while engaged")

            -- Deployed this round: refused even unengaged.
            State.units.foe = nil
            Engagement.update()
            State.units.anchor.deployed_this_round = true
            assert.is_false(Movement.validate_reinforcement({ 7.2, 1, 5 }, "player1").valid, "this round")

            -- An enemy is never an anchor.
            State.units.anchor.deployed_this_round = false
            assert.is_false(Movement.validate_reinforcement({ 7.2, 1, 5 }, "player2").valid, "enemy anchor")
        end)
    end)

    -- ============================================================
    -- B. The deploy door delegates
    -- ============================================================

    describe("Bridge.validate_placement (round 2+) delegates to Movement.validate_reinforcement", function()
        it("returns the predicate's verdict and reason verbatim", function()
            State.round = 2
            make_unit({ unit_id = "anchor", owner = "player1", position = { 5, 1, 5 }, deployed_this_round = false })
            local calls = 0
            Movement.validate_reinforcement = function(position, owner, placed_radius)
                calls = calls + 1
                assert.are.equal("player1", owner)
                assert.is_near(7.6, position[1] or position.x, 0.0001)
                assert.are.equal(0.75, placed_radius, "no standee in hand: the fallback base")
                return { valid = false, reason = "SPY REASON" }
            end
            local ok, reason = Bridge.validate_placement("player1", { 7.6, 1, 5 }, nil, nil)
            assert.is_false(ok)
            assert.are.equal("SPY REASON", reason)
            assert.are.equal(1, calls, "the door asked the predicate exactly once")
        end)

        it("passes the DROPPED standee's measured base, not the fallback (verifier M7)", function()
            -- Every other door example passes no standee, so a literal 0.75
            -- in the adapter read identical to `placed_radius` and survived
            -- mutation. A standee in hand whose base measures 1.15 must reach
            -- the predicate as 1.15 -- and must change the verdict: at 2.8"
            -- centre a 1.15 placed base is rim 0.9 (accept), 0.75 is 1.3.
            State.round = 2
            make_unit({ unit_id = "anchor", owner = "player1", position = { 5, 1, 5 }, deployed_this_round = false })
            Bridge.get_base_radius = function(guid)
                if guid == "PLACED" then
                    return 1.15
                end
                return 0.75
            end
            local standee = {
                getGUID = function()
                    return "PLACED"
                end,
            }
            local seen = nil
            local real = Movement.validate_reinforcement
            Movement.validate_reinforcement = function(position, owner, placed_radius)
                seen = placed_radius
                return real(position, owner, placed_radius)
            end
            local ok, reason = Bridge.validate_placement("player1", { 7.8, 1, 5 }, standee, nil)
            assert.are.equal(1.15, seen, "the adapter must hand the predicate the standee's own base")
            assert.is_true(ok, tostring(reason))
            Movement.validate_reinforcement = real
            -- The same drop with NO standee in hand (0.75) is out of range.
            assert.is_false((Bridge.validate_placement("player1", { 7.8, 1, 5 }, nil, nil)))
        end)

        it("the door's verdict at 2.2 inches is the rim one (behaviour pin; the spy above pins delegation)", function()
            State.round = 2
            make_unit({ unit_id = "anchor", owner = "player1", position = { 5, 1, 5 }, deployed_this_round = false })
            -- 2.2" centre, no standee in hand (0.75): rim 0.7. The pre-S58
            -- bridge copy accepted this too -- this example guards the
            -- DOOR's behaviour across the refactor, nothing more.
            local ok, reason = Bridge.validate_placement("player1", { 7.2, 1, 5 }, nil, nil)
            assert.is_true(ok, tostring(reason))
        end)
    end)

    -- ============================================================
    -- C. Answer the Call
    -- ============================================================

    describe("Answer the Call", function()
        ---An engaged player1 ally at {10,1,0} (enemy at {10.5,1,0}); the
        ---caster at the origin, activated.
        ---@return string ally uid
        local function seed_board()
            local caster = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(caster)
            local ally = make_unit({ unit_id = "atc_ally", owner = "player1", position = { 10, 1, 0 } })
            make_unit({ unit_id = "atc_enemy", owner = "player2", position = { 10.5, 1, 0 } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(ally), "precondition: the ally must be engaged")
            return ally
        end

        ---Walk to the position slot.
        ---@param ally string
        local function walk_to_position(ally)
            cast("player1", "Answer the Call", { "Armored Revenant" })
            answer({ card_name = "Armored Revenant" })
            answer({ target_id = ally })
            assert_pending("action_select_spell_slot_position", "the anchored position slot")
        end

        it("the picker accepts a drop 2.2 inches from the ally -- the band the centre rule refused", function()
            local ally = seed_board()
            walk_to_position(ally)

            answer({ destination = { 7.8, 1, 0 } })

            local deployed = deployed_revenant()
            assert.is_not_nil(deployed, "rim 0.7 <= 1: the reinforcement must deploy")
            assert.is_near(7.8, deployed.position[1] or deployed.position.x, 0.0001, "at the chosen point")
            assert.are.equal(23, State.players.player1.echo, "30 - 2 (spell) - 5 (unit)")
        end)

        it("the picker refuses 2.502 inches by name (+0.001 boundary) and accepts 2.5005 on retry", function()
            local ally = seed_board()
            walk_to_position(ally)

            answer({ destination = { 7.498, 1, 0 } }) -- rim 1.002 > 1.001
            -- S179 fix round (P-B): this prompt is a human seat's, so the drag is
            -- armed and the range refusal reads in the HUD sentence's words (the
            -- rule and its own reason are unchanged: the resolver-side pins below)
            assert.is_true(said_anything_about("base must reach inside the green ring"), "refused BY NAME")
            assert_pending("action_select_spell_slot_position", "a refused destination re-raises the slot")
            assert.is_nil(deployed_revenant())

            answer({ destination = { 7.4995, 1, 0 } }) -- rim 1.0005 <= 1.001
            assert.is_not_nil(deployed_revenant(), "the boundary-inclusive drop must deploy")
        end)

        it("the picker refuses a drop ON the ally -- the D-13 stack -- naming the unit, pre-charge", function()
            local ally = seed_board()
            walk_to_position(ally)

            answer({ destination = { 9.7, 1, 0 } }) -- 0.3" from the ally's centre

            assert.is_true(said_anything_about("overlaps"), "the refusal names the clause")
            -- Review lens B (S58): the player reads the CARD NAME, as every
            -- other spell refusal prints it (_refuse_side) -- never a raw id.
            assert.is_true(said_anything_about("overlaps Test Unit"), "and the unit it would stack on, by card name")
            assert.is_false(said_anything_about("atc_ally"), "no raw engine id in a player-facing line")
            assert_pending("action_select_spell_slot_position", "re-raised")
            assert.is_nil(deployed_revenant())
            assert.are.equal(30, State.players.player1.echo, "the walk charges at commit: nothing spent on a refusal")
        end)

        it("estimates the SUMMONED unit's base from the ally's live standee, not a 0.75 constant", function()
            -- Review lens A (S58): live standees measure ~1.15" (driving_the_game
            -- §4), the summoned unit has no standee yet, and a fixed 0.75"
            -- let the accepted band start 0.4" INSIDE the ally's real base.
            -- The ally's own measured radius is the estimate: same standee
            -- family. Bands with 1.15 + 1.15: overlap below 2.299", range to
            -- 3.301".
            local ally = seed_board()
            Bridge.get_base_radius = function(guid)
                if guid == State.units[ally].guid then
                    return 1.15
                end
                return 0.75
            end
            local filter = Spells.DEFINITIONS["Answer the Call"].target_slots[3].position_filter
            local answers = { "Armored Revenant", ally }
            local ok, why = filter({ 7.8, 1, 0 }, answers, {}, "player1", nil)
            assert.is_false(ok and true or false, "2.2 inches: the two 1.15 bases overlap")
            assert.is_truthy(why and why:find("overlaps", 1, true), tostring(why))
            assert.is_true(filter({ 7.2, 1, 0 }, answers, {}, "player1", nil) and true or false, "2.8: rim 0.5")
            ok, why = filter({ 6.6, 1, 0 }, answers, {}, "player1", nil)
            assert.is_false(ok and true or false, "3.4: rim 1.1 is out of range")
            assert.is_truthy(why and why:find("not within", 1, true), tostring(why))
        end)

        it("a guid-less unit still blocks the point (Bridge.worst_overlap with no standee in hand)", function()
            -- Latent (S58 review): `unit.guid ~= placed_guid` with both nil
            -- is false, so a unit without a guid was skipped exactly when the
            -- caller had no standee to exclude.
            seed_board()
            State.units.atc_ally.guid = nil
            local obstacle, _, _, obstacle_id = Bridge.worst_overlap({ 9.7, 1, 0 }, 0.75, nil)
            assert.is_not_nil(obstacle, "the guid-less ally at 0.3 inches must be reported")
            assert.are.equal("atc_ally", obstacle_id)
        end)

        it("the picker refuses a drop overlapping a HUSK", function()
            local ally = seed_board()
            State.husks.husk_1 = { position = { 7.8, 1, 0.5 } } -- 0.5" from the drop; bases 0.75 + 0.4
            walk_to_position(ally)

            answer({ destination = { 7.8, 1, 0 } })

            assert.is_true(said_anything_about("overlaps a husk"), "husks block a deploy point too (section 9.1)")
            assert_pending("action_select_spell_slot_position", "re-raised")
            assert.is_nil(deployed_revenant())
        end)

        it("the RESOLVER deploys a scripted 2.2-inch position at that point", function()
            local ally = seed_board()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 7.8, 1, 0 } })

            local deployed = deployed_revenant()
            assert.is_not_nil(deployed, "the resolver's metric must match the picker's")
            assert.are.equal(23, State.players.player1.echo)
        end)

        it("the RESOLVER refuses a scripted stack ON the ally by name, before the unit echo", function()
            local ally = seed_board()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 9.7, 1, 0 } })

            assert.is_true(said_anything_about("overlaps Test Unit"), "refused BY NAME -- the card name")
            assert.is_false(said_anything_about("atc_ally"), "no raw engine id")
            assert.is_nil(deployed_revenant())
            assert.are.equal(28, State.players.player1.echo, "the spell's 2 is spent; the unit's 5 is NOT")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("the RESOLVER still refuses 2.6 inches as out of range", function()
            local ally = seed_board()
            table.insert(State.players.player1.hand, "Answer the Call")
            table.insert(State.players.player1.hand, "Armored Revenant")

            Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, { 7.4, 1, 0 } })

            assert.is_true(said_anything_about("not within reinforcement range"))
            assert.is_nil(deployed_revenant())
            assert.are.equal(28, State.players.player1.echo)
        end)

        it("picker and resolver agree on every shape: stacked, in band, boundary, beyond, on a husk", function()
            local ally = seed_board()
            State.husks.husk_1 = { position = { 12.6, 1, 0.5 } }
            local def = Spells.DEFINITIONS["Answer the Call"]
            local filter = def.target_slots[3].position_filter
            local shapes = {
                { dest = { 9.7, 1, 0 }, legal = false, why = "stacked on the ally" },
                { dest = { 7.8, 1, 0 }, legal = true, why = "in band (rim 0.7)" },
                { dest = { 7.4995, 1, 0 }, legal = true, why = "boundary (rim 1.0005)" },
                { dest = { 7.4, 1, 0 }, legal = false, why = "beyond (rim 1.1)" },
                -- In band of the ally (rim 0.7), 1.7 from the enemy (clear),
                -- 0.64 from the husk centre (needs 1.15): ONLY the husk clause
                -- refuses it, at both doors, by the husk's name.
                { dest = { 12.2, 1, 0 }, legal = false, why = "on a husk", says = "overlaps a husk" },
            }
            for _, s in ipairs(shapes) do
                local ok, why = filter(s.dest, { "Armored Revenant", ally }, {}, "player1", nil)
                assert.are.equal(s.legal, ok and true or false, "picker: " .. s.why)
                if s.says then
                    assert.is_truthy(why and why:find(s.says, 1, true), "picker reason: " .. tostring(why))
                end
                said = {}

                State.players.player1.hand = { "Answer the Call", "Armored Revenant" }
                State.players.player1.echo = 30
                -- One channel per activation: re-open the window, and assert
                -- the cast was ACCEPTED (a refused cast would pass "nothing
                -- deployed" vacuously).
                State.current_activation.channel_played = nil
                State.current_activation.channels_played_from_hand = 0
                local res = Spells.play_spell("player1", "Answer the Call", { "Armored Revenant", ally, s.dest })
                assert.is_true(res and res.valid or false, "the cast door refused: " .. tostring(res and res.reason))
                local d = deployed_revenant()
                assert.are.equal(s.legal, d ~= nil, "resolver: " .. s.why)
                if s.says then
                    assert.is_true(said_anything_about(s.says), "resolver reason: " .. s.why)
                end
                if d then
                    for uid, u in pairs(State.units) do
                        if u == d then
                            State.units[uid] = nil
                        end
                    end
                end
            end
        end)
    end)
end)
