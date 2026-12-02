-- S34 Stage H, builder B3 -- the three defs behind the anchored `position`
-- slot kind, and the two register edits that let the first of them out.
--
-- WHAT IS UNDER TEST. Data and its agreement with code that already shipped:
--   * SpellsSwift.BUILT_SLOT_KINDS gains `position` (the walk implements it --
--     B1's branch -- so the suppression mirror must say so, or every def that
--     uses it is silently unofferable);
--   * SpellsSwift.SUPPRESSED_REACTIONS loses its "Rush of Salvation" line --
--     a card leaves that table by being given the slots it needs, and these
--     specs are the proof it got them;
--   * the Rush of Salvation / Telekinesis / Trample Through defs gain
--     target_slots whose candidate_filter / position_filter MIRROR their own
--     resolvers' validation clauses.
--
-- THE AGREEMENT DOCTRINE, which most tests here enforce in both directions:
-- filter-accept implies resolver-effect, and filter-refuse implies the
-- resolver would have silently dropped the same answer. A filter looser than
-- its resolver re-creates the "charges and lies" shape (echo spent, card
-- discarded, nothing happens); a filter stricter than its resolver refuses
-- plays the card allows. So each bound is sampled from BOTH sides: a point
-- the filter accepts is fed to the resolver and must have an effect, and a
-- point the filter refuses is fed to the resolver and must be a no-op.
--
-- HOW THE WALK IS DRIVEN. Like spec/s34_position_slot_spec.lua: the real
-- `Phases._walk_target_slots` / `Phases._action_spell`, answers through
-- `State.resolve_decision` (the same seam main.lua's drop door resolves
-- through), no render layer. The defs are the SHIPPED ones -- nothing here
-- invents a slot shape.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S34 position-slot defs and registers", function()
    ---Every printToAll message, in order.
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

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units are logical-only (no TTS objects); the button painters would
        -- silently drop every entry. Under test is the def data and its
        -- agreement with the resolvers, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---Set up an activation for a unit (the spells_spec helper, verbatim).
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

    ---Give a player a card in hand and enough echo.
    ---@param player_key string
    ---@param card_name string
    ---@param echo? number
    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    ---The walk's three terminals, logged so every test can assert WHICH ran.
    local log, got_answers

    ---@param extra? table merged over the defaults (e.g. trigger_context)
    ---@return table
    local function walk_opts(extra)
        log = {}
        got_answers = nil
        local opts = {
            on_targets = function(t)
                got_answers = t
                table.insert(log, "targets")
            end,
            on_cancel = function()
                table.insert(log, "cancel")
            end,
            on_refused = function()
                table.insert(log, "refused")
            end,
        }
        for k, v in pairs(extra or {}) do
            opts[k] = v
        end
        return opts
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    -- ============================================================
    -- 1. The registers. BUILT_SLOT_KINDS is the walk's suppression
    --    mirror; SUPPRESSED_REACTIONS shrinks by exactly the one line
    --    this stage exists to delete.
    -- ============================================================

    describe("the registers", function()
        it("BUILT_SLOT_KINDS names position as a built kind", function()
            assert.is_true(
                SpellsSwift.BUILT_SLOT_KINDS.position,
                "the walk implements 'position' (B1), so the register must say so or every def using it is suppressed"
            )
        end)

        it("SUPPRESSED_REACTIONS no longer holds Rush of Salvation -- or anything else after Stage G", function()
            assert.is_nil(
                SpellsSwift.SUPPRESSED_REACTIONS["Rush of Salvation"],
                "the position picker landed; the card leaves the register by deleting its one line"
            )
            -- The exact remaining set, not a membership probe. This fence
            -- pinned { "Fortune's Favor" } while Stage H was the latest
            -- word; Stage G gave that card its roll+mode slots and the
            -- register is now EMPTY -- re-pinned (not deleted) so a future
            -- addition, or a deletion of the mechanism itself, is loud
            -- here. The Stage G twin of this fence lives in
            -- spec/s34_roll_number_defs_spec.lua.
            local remaining = {}
            for name in pairs(SpellsSwift.SUPPRESSED_REACTIONS) do
                table.insert(remaining, name)
            end
            table.sort(remaining)
            assert.are.same({}, remaining)
        end)
    end)

    -- ============================================================
    -- 2. Rush of Salvation: the def shape, and the availability scan
    --    now genuinely answering "could an ally absorb this attack?"
    -- ============================================================

    describe("Rush of Salvation def", function()
        it("carries the unit-then-position slots and keeps its swift identity", function()
            local def = Spells.DEFINITIONS["Rush of Salvation"]
            assert.is_table(def)
            assert.are.equal("swift", def.spell_type)
            assert.are.equal(3, def.echo_cost)
            assert.are.equal("rush_absorb", def.effect)
            assert.are.equal("attack_declared", def.timing and def.timing.window)
            assert.is_table(def.target_slots, "the def must be able to COLLECT what its resolver reads")
            assert.are.equal(2, #def.target_slots)
            assert.are.equal("unit", def.target_slots[1].kind)
            assert.are.equal("allies", def.target_slots[1].filter, "the resolver requires absorber.owner == player_key")
            assert.is_function(def.target_slots[1].candidate_filter)
            assert.are.equal("position", def.target_slots[2].kind)
            assert.is_function(def.target_slots[2].position_filter)
            -- S34 fix round [4]: the renderer appends the ONE drag
            -- instruction ("-- drag <standee> to the destination"), so the
            -- def prompt carries the bounds parenthetical and no drag clause
            -- of its own -- two drag instructions in one HUD line was the
            -- doubled shape.
            assert.is_nil(def.target_slots[2].prompt:lower():find("drag", 1, true), "the renderer owns the drag clause")
            assert.truthy(def.target_slots[2].prompt:find("(", 1, true), "the bounds parenthetical stays")
        end)

        describe("is_reaction_live at attack_declared", function()
            it("offers the card when the responder owns a reachable ally other than the defender", function()
                make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
                make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
                -- spd 4 (add_test_unit default): 2xSPD = 8" of centre travel,
                -- plus the nearby slack (1" engagement + both 0.75" base
                -- radii) -- a 5"-away ally is comfortably inside.
                make_unit({ unit_id = "a1", owner = "player2", position = { 5, 0, 0 } })
                local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }

                assert.is_true(SpellsSwift.is_reaction_live("Rush of Salvation", "attack_declared", ctx, "player2"))
            end)

            it("withholds the card when the responder's only ally IS the defender", function()
                local def = Spells.DEFINITIONS["Rush of Salvation"]
                assert.is_table(def.target_slots, "precondition: the migrated def")
                make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
                make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
                local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }

                assert.is_false(
                    SpellsSwift.is_reaction_live("Rush of Salvation", "attack_declared", ctx, "player2"),
                    '"ANOTHER ally may perform a move" -- the defender cannot absorb for itself'
                )
            end)

            it("withholds the card when no ally could reach the defender", function()
                local def = Spells.DEFINITIONS["Rush of Salvation"]
                assert.is_table(def.target_slots, "precondition: the migrated def")
                make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
                make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
                -- 15" away with spd 4: 8" of travel + 2.5" of slack = 10.5";
                -- no destination both inside the move and nearby the defender
                -- exists, so an offer would be the dead-offer-at-an-interrupt.
                make_unit({ unit_id = "a1", owner = "player2", position = { 15, 0, 0 } })
                local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }

                assert.is_false(SpellsSwift.is_reaction_live("Rush of Salvation", "attack_declared", ctx, "player2"))
            end)
        end)

        it("candidate_filter refuses -- without throwing -- when there is no trigger context", function()
            local def = Spells.DEFINITIONS["Rush of Salvation"]
            assert.is_table(def.target_slots, "precondition: the migrated def")
            make_unit({ unit_id = "a1", owner = "player2", position = { 5, 0, 0 } })
            -- S35 5a REWRITE of the S34 fall-open pin. A nil trigger is the
            -- proactive-listing probe, and a reaction-only swift has no attack
            -- to respond to there: falling open let door 9's proactive walk
            -- offer every ally and collect a cast, while every legitimate path
            -- threads the real ctx (is_reaction_live and the walk, S33 Stage
            -- F). So the filter must REFUSE -- but still never THROW, because
            -- author predicates run under the walk's pcall and a throw would
            -- cost the whole offer.
            local ok, result = pcall(def.target_slots[1].candidate_filter, "a1", {}, {}, "player2", nil)
            assert.is_true(ok, "the filter must not throw on a nil trigger context")
            assert.is_false(result and true or false, "and must refuse, not fall open")
        end)

        describe("slot 1 reach bound at the boundary (S34 fix round [3])", function()
            -- The bound: 2xSPD + nearby slack = 8 + (1 + 0.75 + 0.75 + 0.001)
            -- = 10.501" centre-to-centre from the defender (spd 4, both base
            -- radii 0.75"). The pre-fix samples sat at 5" and 15", a blind
            -- band a *1 (or *3) mutation of the reach bound slipped through.
            local cf
            before_each(function()
                make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
                make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
                cf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[1].candidate_filter
            end)

            it('offers an ally just INSIDE the reach bound (10.4")', function()
                make_unit({ unit_id = "a_in", owner = "player2", position = { 10.4, 0, 0 } })
                local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
                assert.is_true(cf("a_in", {}, {}, "player2", ctx) and true or false)
            end)

            it('refuses an ally just OUTSIDE it (10.6"), where every drop would be a resolver no-op', function()
                make_unit({ unit_id = "a_out", owner = "player2", position = { 10.6, 0, 0 } })
                local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
                assert.is_false(cf("a_out", {}, {}, "player2", ctx) and true or false)

                -- Filter-refuse implies resolver-no-op: even the closest
                -- nearby destination costs 8.099" of travel, past 2xSPD = 8".
                local forced_ctx = { target_id = "d1" }
                SpellsSwift._swift_resolvers["rush_absorb"](nil, { "a_out", { 1.9, 0, 0 } }, "player2", forced_ctx)
                assert.are.same({ 10.6, 0, 0 }, State.units.a_out.position, "the resolver left the ally unmoved")
                assert.is_nil(forced_ctx.damage_absorber_id, "and did not absorb")
                assert.is_nil(forced_ctx.new_target_id, "and never redirects (S55)")
            end)
        end)
    end)

    -- ============================================================
    -- 3. Rush of Salvation agreement: each resolver clause sampled from
    --    both sides of its bound, against the SHIPPED def.
    -- ============================================================

    describe("Rush of Salvation filter/resolver agreement", function()
        local def, ctx

        ---The proven geometry from spec/effects/spells_swift_spec.lua: rims
        ---0.4" apart at the legal drop -- adjacent-but-not-overlapping, a
        ---placement a player can actually make.
        local function attack_fixture()
            make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
            make_unit({ unit_id = "d1", owner = "player2", position = { 0.5, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 2, 0, 0 } })
            def = Spells.DEFINITIONS["Rush of Salvation"]
            ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        end

        ---Drive the shipped def's walk to the position prompt, as door 9 does.
        local function walk_to_position_prompt()
            Phases._walk_target_slots("player2", "Rush of Salvation", def, walk_opts({ trigger_context = ctx }))
            assert_pending("action_select_spell_target", "fixture: the unit slot must open first")
            State.resolve_decision({ target_id = "a1" })
            assert_pending("action_select_spell_slot_position", "fixture: the position slot must open second")
        end

        it("a legal destination passes the filter, and the resolver then MOVES the absorber", function()
            attack_fixture()
            walk_to_position_prompt()
            local dest = { 2.4, 0, 0 }

            State.resolve_decision({ destination = dest })

            assert.are.same({ "targets" }, log, "the filter must accept -- both resolver clauses hold at this point")
            assert.are.same({ "a1", dest }, got_answers)

            -- Filter-accept implies resolver-effect: the exact answers the
            -- walk composed, fed to the resolver door 9 dispatches to.
            SpellsSwift._swift_resolvers["rush_absorb"](def, got_answers, "player2", ctx)
            assert.are.equal(dest, State.units.a1.position, "the absorber actually moved")
            assert.are.equal("a1", ctx.damage_absorber_id, "the absorber takes the damage (S55 R-S55-1)")
            assert.are.equal("d1", ctx.absorb_for_id, "for the defender it ran to")
            assert.is_nil(ctx.new_target_id, "the attack itself is NOT redirected")
        end)

        it("refuses a destination beyond twice the ally's SPD -- the point the resolver would silently drop", function()
            attack_fixture()
            walk_to_position_prompt()
            local dest = { 100, 0, 0 }

            State.resolve_decision({ destination = dest })

            assert.is_true(
                said_anything_about("Rush of Salvation"),
                "the refusal must name the card; saw: " .. table.concat(said, " | ")
            )
            assert.is_true(said_anything_about("SPD"), "the reason must name WHICH bound failed (the move limit)")
            assert_pending("action_select_spell_slot_position", "a refused destination re-raises the same slot")

            -- Filter-refuse implies resolver-no-op: forced past the walk, the
            -- resolver drops the same point with nothing printed -- the
            -- charges-and-lies shape the filter exists to intercept.
            local forced_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", dest }, "player2", forced_ctx)
            assert.are.same({ 2, 0, 0 }, State.units.a1.position, "the resolver left the absorber unmoved")
            assert.is_nil(forced_ctx.damage_absorber_id, "and did not absorb")
            assert.is_nil(forced_ctx.new_target_id)

            State.resolve_decision("cancel")
        end)

        it("refuses a reachable destination that does not finish NEARBY the defender", function()
            attack_fixture()
            walk_to_position_prompt()
            -- 5" of travel (inside 2xSPD = 8) but 6.5" centre from the
            -- defender: rims 5" apart, far outside the 1" nearby band.
            local dest = { 7, 0, 0 }

            State.resolve_decision({ destination = dest })

            assert.is_true(
                said_anything_about("nearby"),
                "the reason must name WHICH bound failed (the nearby clause); saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position")

            local forced_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", dest }, "player2", forced_ctx)
            assert.are.same({ 2, 0, 0 }, State.units.a1.position)
            assert.is_nil(forced_ctx.new_target_id)

            State.resolve_decision("cancel")
        end)

        -- ------------------------------------------------------------
        -- S34 fix round [3]: both position_filter clauses sampled at the
        -- boundary, both sides, each just-outside point also fed to the
        -- resolver. The pre-fix samples (100", rims 5") left a band where
        -- a LOOSENED filter accepts a drop the resolver silently drops --
        -- the charges-and-lies shape this stage exists to remove.
        -- ------------------------------------------------------------

        ---Defender at the origin, absorber deep: the just-outside travel
        ---still ends INSIDE the nearby band, so only the 2xSPD clause can
        ---refuse -- the sample a loosened move bound would wrongly accept.
        local function deep_fixture()
            make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
            make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 10.2, 0, 0 } })
            def = Spells.DEFINITIONS["Rush of Salvation"]
            ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        end

        it('refuses a drop just OUTSIDE 2xSPD (8.2" of travel) even though it finishes nearby', function()
            deep_fixture()
            walk_to_position_prompt()
            local dest = { 2, 0, 0 } -- travel 8.2" > 8; rims to d1 0.5" -- nearby holds

            State.resolve_decision({ destination = dest })

            assert.is_true(
                said_anything_about("twice"),
                "the SPD clause must be the one refusing; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position")
            local forced_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", dest }, "player2", forced_ctx)
            assert.are.same({ 10.2, 0, 0 }, State.units.a1.position, "the resolver drops the same point")
            assert.is_nil(forced_ctx.new_target_id)
            State.resolve_decision("cancel")
        end)

        it('accepts a drop just INSIDE 2xSPD (7.9" of travel), and the resolver moves the absorber', function()
            deep_fixture()
            walk_to_position_prompt()
            local dest = { 2.3, 0, 0 } -- travel 7.9" <= 8; rims to d1 0.8" -- nearby holds

            State.resolve_decision({ destination = dest })

            assert.are.same({ "targets" }, log, "just inside the bound must cast, not refuse")
            local ok_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, got_answers, "player2", ok_ctx)
            assert.are.same(dest, State.units.a1.position, "filter-accept implies resolver-effect")
            assert.are.equal("a1", ok_ctx.damage_absorber_id)
            assert.is_nil(ok_ctx.new_target_id, "S55: the absorb is not a redirect")
        end)

        it('refuses a short drop whose rims sit just OUTSIDE the nearby band (1.2")', function()
            attack_fixture()
            walk_to_position_prompt()
            local dest = { 3.2, 0, 0 } -- travel 1.2"; centre 2.7" from d1, rims 1.2" > 1"

            State.resolve_decision({ destination = dest })

            assert.is_true(
                said_anything_about("nearby"),
                "the nearby clause must be the one refusing; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position")
            local forced_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", dest }, "player2", forced_ctx)
            assert.are.same({ 2, 0, 0 }, State.units.a1.position)
            assert.is_nil(forced_ctx.new_target_id)
            State.resolve_decision("cancel")
        end)

        it('accepts rims just INSIDE the nearby band (0.9"), and the resolver moves the absorber', function()
            attack_fixture()
            walk_to_position_prompt()
            local dest = { 2.9, 0, 0 } -- travel 0.9"; centre 2.4" from d1, rims 0.9" <= 1"

            State.resolve_decision({ destination = dest })

            assert.are.same({ "targets" }, log)
            local ok_ctx = { target_id = "d1" }
            SpellsSwift._swift_resolvers["rush_absorb"](def, got_answers, "player2", ok_ctx)
            assert.are.same(dest, State.units.a1.position)
            assert.are.equal("a1", ok_ctx.damage_absorber_id)
            assert.is_nil(ok_ctx.new_target_id, "S55: the absorb is not a redirect")
        end)
    end)

    -- ============================================================
    -- 3b. The rush_absorb resolver's own guards (S34 fix round [17]/[18]).
    --     Filter-refuse must imply resolver-refuse even for a scripted
    --     caller that never walked the slots, and the mover must leave the
    --     engagement cache telling the truth during the attack's resolution window.
    -- ============================================================

    describe("rush_absorb resolver guards", function()
        it('refuses absorber == defender -- "ANOTHER ally" restated resolver-side', function()
            -- The clause lived only in slot 1's candidate_filter; a scripted
            -- caller dispatching {defender_id, dest} had the defender absorb
            -- its own attack after a free 2xSPD move. Restated per the
            -- resolver-side convention (trial_of_stone's _side_ok).
            make_unit({ unit_id = "d1", owner = "player2", position = { 0.5, 0, 0 } })
            local forced_ctx = { target_id = "d1" }

            SpellsSwift._swift_resolvers["rush_absorb"](nil, { "d1", { 0.6, 0, 0 } }, "player2", forced_ctx)

            assert.are.same({ 0.5, 0, 0 }, State.units.d1.position, "no free move for the defender")
            assert.is_nil(forced_ctx.damage_absorber_id, "and no self-absorb")
            assert.is_nil(forced_ctx.new_target_id)
        end)

        it("updates the engagement cache after the move, like its sibling movers", function()
            make_unit({ unit_id = "d1", owner = "player2", position = { 0.5, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 2, 0, 0 } })
            local updates = 0
            Engagement.update = function()
                updates = updates + 1
            end
            local forced_ctx = { target_id = "d1" }

            SpellsSwift._swift_resolvers["rush_absorb"](nil, { "a1", { 2.4, 0, 0 } }, "player2", forced_ctx)

            assert.are.same({ 2.4, 0, 0 }, State.units.a1.position, "fixture: the move happened")
            assert.are.equal(1, updates, "the cache must reflect the post-move board during the attack")
        end)
    end)

    -- ============================================================
    -- 4. Telekinesis. The pre-stage failure was the def itself: no slots,
    --    no filter, so _action_spell(pk, name, nil) fell straight through
    --    to play_spell with EMPTY targets -- 3 echo charged, resolver's
    --    `not target_id` guard returned, nothing printed. "Charges and
    --    lies", pinned here so it cannot come back.
    -- ============================================================

    describe("Telekinesis", function()
        local function cast_fixture()
            local caster = make_unit({ unit_id = "caster", owner = "player1", position = { -5, 1, 0 } })
            activate_unit(caster)
            make_unit({ unit_id = "mover", owner = "player2", position = { 0, 1, 0 } })
            give_spell("player1", "Telekinesis", 10)
        end

        it("carries the unit-then-position slots", function()
            local def = Spells.DEFINITIONS["Telekinesis"]
            assert.is_table(def.target_slots, "the def must be able to COLLECT what its resolver reads")
            assert.are.equal(2, #def.target_slots)
            assert.are.equal("unit", def.target_slots[1].kind)
            -- "Place a unit" -- either side's; moving an enemy out of a charge
            -- lane is half of what the card is for.
            assert.are.equal("any_unit", def.target_slots[1].filter)
            assert.are.equal("position", def.target_slots[2].kind)
            assert.is_function(def.target_slots[2].position_filter)
            -- S34 fix round [4]: see the Rush shape test.
            assert.is_nil(def.target_slots[2].prompt:lower():find("drag", 1, true), "the renderer owns the drag clause")
            assert.truthy(def.target_slots[2].prompt:find("(", 1, true), "the bounds parenthetical stays")
        end)

        it("raises the slot-1 unit picker instead of casting with empty targets", function()
            cast_fixture()

            Phases._action_spell("player1", "Telekinesis", nil)

            assert_pending(
                "action_select_spell_target",
                "a targetless cast must PROMPT, not resolve -- the charges-and-lies regression"
            )
            assert.are.equal(10, State.players.player1.echo, "nothing is charged before the walk finishes")
            assert.are.same({ 0, 1, 0 }, State.units.mover.position, "the resolver must not have run")
            assert.are.equal("Telekinesis", State.players.player1.hand[1], "the card stays in hand while prompting")
        end)

        it('a 4.9" destination passes the filter AND the resolver moves the unit (full cast)', function()
            cast_fixture()

            Phases._action_spell("player1", "Telekinesis", nil)
            State.resolve_decision({ target_id = "mover" })
            assert_pending("action_select_spell_slot_position", "the position slot must open second")
            State.resolve_decision({ destination = { 4.9, 1, 0 } })

            assert.are.same({ 4.9, 1, 0 }, State.units.mover.position, "filter-accept implies resolver-effect")
            assert.are.equal(7, State.players.player1.echo, "the cast went through at full price exactly once")
            assert.are.equal("Telekinesis", State.players.player1.discard[1])
        end)

        it('a 5.2" destination is refused by the filter, and the resolver agrees it would have done nothing', function()
            cast_fixture()

            Phases._action_spell("player1", "Telekinesis", nil)
            State.resolve_decision({ target_id = "mover" })
            State.resolve_decision({ destination = { 5.2, 1, 0 } })

            assert.is_true(
                said_anything_about("Telekinesis"),
                "the refusal must name the card; saw: " .. table.concat(said, " | ")
            )
            assert_pending("action_select_spell_slot_position", "a refused destination re-raises the same slot")
            assert.are.same({ 0, 1, 0 }, State.units.mover.position)
            assert.are.equal(
                10,
                State.players.player1.echo,
                "the walk does no engine work until the last slot resolves"
            )

            -- The two layers agree: forced past the walk with the same pair,
            -- the resolver's own 5"+epsilon guard leaves the unit unmoved.
            Spells._resolvers["telekinesis"](Spells.DEFINITIONS["Telekinesis"], { "mover", { 5.2, 1, 0 } }, "player1")
            assert.are.same({ 0, 1, 0 }, State.units.mover.position)

            State.resolve_decision("cancel")
        end)

        it(
            'a 5.05" destination -- just past the bound -- is refused, unmoved, uncharged (S34 fix round [3])',
            function()
                -- The pre-fix samples (4.9"/5.2") left a +-0.15" blind band: a
                -- filter loosened to 5.15" accepted a drop the resolver then
                -- silently dropped at full echo.
                cast_fixture()

                Phases._action_spell("player1", "Telekinesis", nil)
                State.resolve_decision({ target_id = "mover" })
                State.resolve_decision({ destination = { 5.05, 1, 0 } })

                assert.is_true(
                    said_anything_about("Telekinesis"),
                    "the refusal must name the card; saw: " .. table.concat(said, " | ")
                )
                assert_pending("action_select_spell_slot_position", "just past the bound must re-raise, not cast")
                assert.are.same({ 0, 1, 0 }, State.units.mover.position)
                assert.are.equal(10, State.players.player1.echo)

                Spells._resolvers["telekinesis"](
                    Spells.DEFINITIONS["Telekinesis"],
                    { "mover", { 5.05, 1, 0 } },
                    "player1"
                )
                assert.are.same({ 0, 1, 0 }, State.units.mover.position, "the resolver agrees at the same point")

                State.resolve_decision("cancel")
            end
        )

        it("a Spell-Immune Ignore leaves physical == logical -- the standee snapped home at accept", function()
            -- S34 fix round [2]. The drag is an ANSWER: the walk snaps the
            -- standee home at accept, so when the owner clicks Ignore the
            -- board already tells the truth -- no resolver ran, no reconciler
            -- is owed, and the caster's drag cannot park an immune ENEMY's
            -- standee mid-board.
            local caster = make_unit({ unit_id = "caster", owner = "player1", position = { -5, 1, 0 } })
            activate_unit(caster)
            make_unit({
                unit_id = "mover",
                owner = "player2",
                position = { 0, 1, 0 },
                guid = "guid_mover",
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            give_spell("player1", "Telekinesis", 10)
            local snapped = {}
            local standee = {
                -- Both methods feed one list: the accept snap is INSTANT by
                -- contract (the method pin lives in s34_position_slot_spec);
                -- this test asserts the movement, not the method.
                setPositionSmooth = function(pos)
                    table.insert(snapped, pos)
                end,
                setPosition = function(pos)
                    table.insert(snapped, pos)
                end,
            }
            -- _tts_mock snapshots _G.getObjectFromGUID, so this cannot leak.
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_mover" then
                    return standee
                end
                return nil
            end

            Phases._action_spell("player1", "Telekinesis", nil)
            State.resolve_decision({ target_id = "mover" })
            State.resolve_decision({ destination = { 4, 1, 0 } })

            assert_pending("spell_immunity", "the anchored immunity gate must ask the owner")
            State.resolve_decision({ ignore = true })

            -- The spell tail re-prompts the caster's action menu -- the cast
            -- is over, which is all this assertion needs.
            assert_pending("action_choose_action", "the cast must be over, back at the action menu")
            assert.are.same({ 0, 1, 0 }, State.units.mover.position, "the resolver never ran")
            assert.are.equal(1, #snapped, "the walk snapped the standee home at accept")
            assert.are.equal(State.units.mover.position, snapped[1], "to the LOGICAL position")
            assert.are.equal(7, State.players.player1.echo, "the cast still happened -- echo spent, card gone")
            assert.are.equal("Telekinesis", State.players.player1.discard[1])
        end)
    end)

    -- ============================================================
    -- 5. Trample Through. Slot 1 refuses the ally that cannot shift at
    --    all (the resolver's own spd nil/"-" guard); slot 2 agrees with
    --    the resolver's SPD bound from both sides.
    -- ============================================================

    describe("Trample Through", function()
        it("keeps the def-level allies sugar AND carries the slots", function()
            local def = Spells.DEFINITIONS["Trample Through"]
            assert.are.equal("allies", def.target_filter, "has_target / Spell Recall listing read the sugar")
            assert.is_table(def.target_slots)
            assert.are.equal(2, #def.target_slots)
            assert.are.equal("unit", def.target_slots[1].kind)
            assert.are.equal("allies", def.target_slots[1].filter)
            assert.is_function(def.target_slots[1].candidate_filter)
            assert.are.equal("position", def.target_slots[2].kind)
            assert.is_function(def.target_slots[2].position_filter)
            -- S34 fix round [4]: see the Rush shape test.
            assert.is_nil(def.target_slots[2].prompt:lower():find("drag", 1, true), "the renderer owns the drag clause")
            assert.truthy(def.target_slots[2].prompt:find("(", 1, true), "the bounds parenthetical stays")
        end)

        it('slot 1 rejects an ally with spd "-" and accepts one that can shift', function()
            local def = Spells.DEFINITIONS["Trample Through"]
            assert.is_table(def.target_slots, "precondition: the migrated def")
            -- CARD_DB's stationary sentinel is the STRING "-", nested in
            -- stats -- the same shape the resolver's own guard reads.
            make_unit({
                unit_id = "stone",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = "-", def = 3, hp = 5 },
            })
            make_unit({ unit_id = "runner", owner = "player1" })

            local cf = def.target_slots[1].candidate_filter
            assert.is_false(
                cf("stone", {}, {}, "player1", nil) and true or false,
                "the resolver returns early on spd nil/'-'; offering the ally would charge 3 echo for nothing"
            )
            assert.is_true(cf("runner", {}, {}, "player1", nil) and true or false)
        end)

        it("slot 2 agrees with the resolver's SPD bound from both sides", function()
            local def = Spells.DEFINITIONS["Trample Through"]
            assert.is_table(def.target_slots, "precondition: the migrated def")
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            local pf = def.target_slots[2].position_filter

            -- Beyond SPD (4 + epsilon): filter refuses, resolver is a no-op.
            local far = { 4.5, 1, 0 }
            local ok, reason = pf(far, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false)
            assert.is_string(reason, "the refusal must say which bound failed")
            Spells._resolvers["trample_through"](def, { "tt", far }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "the resolver dropped the same point silently")

            -- Inside SPD: filter accepts, resolver shifts the ally.
            local near = { 3.9, 1, 0 }
            assert.is_true(pf(near, { "tt" }, { { "tt" } }, "player1", nil) and true or false)
            Spells._resolvers["trample_through"](def, { "tt", near }, "player1", function() end)
            assert.are.equal(near, State.units.tt.position, "filter-accept implies resolver-effect")
        end)

        it('slot 2 refuses just past SPD (4.05" with spd 4) and the resolver agrees (S34 fix round [3])', function()
            -- The pre-fix samples (3.9"/4.5") left a +-0.45" blind band a
            -- loosened epsilon (+0.45) slipped through.
            local def = Spells.DEFINITIONS["Trample Through"]
            assert.is_table(def.target_slots, "precondition: the migrated def")
            make_unit({ unit_id = "tt2", owner = "player1", position = { 0, 1, 0 } })
            local pf = def.target_slots[2].position_filter

            local just_out = { 4.05, 1, 0 }
            local ok, reason = pf(just_out, { "tt2" }, { { "tt2" } }, "player1", nil)
            assert.is_false(ok and true or false, "the bound is SPD + epsilon")
            assert.is_string(reason)
            Spells._resolvers["trample_through"](def, { "tt2", just_out }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt2.position, "the resolver dropped the same point silently")

            local just_in = { 3.95, 1, 0 }
            assert.is_true(pf(just_in, { "tt2" }, { { "tt2" } }, "player1", nil) and true or false)
        end)
    end)
end)
