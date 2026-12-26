-- S35 Stage D2: the three FREE-POSITION card defs that ride the Stage D1
-- engine fork (`kind="position", free=true` -- spec/s35_free_position_spec.lua
-- owns the branch itself; THIS file owns the shipped defs and their resolver
-- agreement).
--
-- THE CARDS AND WHAT EACH SHIPS:
--   * Cataclysmic Blast -- ONE free position slot and nothing else. No
--     position_filter: "a single point on the battlefield" IS the engine's
--     default battlefield-bounds clause, so the def authors no rule of its
--     own. targets[1] = the blast centre {x, y, z}.
--   * Dimension Breach -- hand card_name (unit/seeker + echo affordability
--     AFTER the spell's own cost, the Answer the Call shape verbatim) + free
--     position. The resolver re-validates hand + type + echo, so the picker
--     must not offer what the resolver then refuses (S31 doctrine).
--   * Mind Harvest -- opponent-hand card_name with reveal_hidden (the A4
--     argued exemption: the browse is publicly announced) + decline_skips +
--     skip_value "" (looking IS casting: a decline keeps the full charge and
--     steals nothing) + an OPPONENT-ROUTED compelled free position slot that
--     fn-skips when slot 1 contributed "" -- the printed "your opponent must
--     deploy it" routed to the right seat. The resolver treats "" as the
--     clean no-steal path and type-guards the position before deploying.
--
-- HOW THE WALK IS DRIVEN: through Phases._action_spell -- the real cast door
-- -- answering each pending decision the way a seat click would
-- (State.resolve_decision), exactly as spec/s35_channel_defs_spec.lua
-- established for the Stage C migrations. Scripted-array resolver pins call
-- Spells.play_spell directly (the driver / Stage 3 bot seam). Option lists
-- are asserted EXACTLY -- missing entries AND extras.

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

describe("S35 free-position card defs (Stage D2)", function()
    ---Every printToAll message, in order.
    local said
    ---Every SPELL-SLOT decision type State.set_pending_decision actually
    ---raised, in order (the State._on_pending_decision hook). Filtered to
    ---"action_select_spell_slot_*" because the surrounding activation
    ---machinery legitimately raises action_choose_action before the cast
    ---(begin_activation) and again after it resolves (_prompt_action) --
    ---what these tests pin is which SLOTS asked a question.
    local raised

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

    ---How many printed lines contain `needle` -- the announce-exactly-once
    ---assertions ride this.
    ---@param needle string
    ---@return number
    local function count_said(needle)
        local n = 0
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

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

    ---Cast a spell the way a seat does: card in hand, through the real door.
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

    ---Answer the decision currently on screen, the way a seat click would.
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

    ---Assert the EXACT set of option VALUES offered -- missing AND extras.
    ---@param expected any[]
    ---@param msg? string
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local counts = {}
        local total = 0
        for _, opt in ipairs((State.pending_decision.context or {}).options or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        local want = {}
        for _, name in ipairs(expected) do
            want[name] = true
            assert.is_not_nil(counts[name], prefix .. "missing option: " .. tostring(name))
        end
        for got in pairs(counts) do
            assert.is_true(want[got] == true, prefix .. "unexpected option offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of option entries")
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

    ---@return number
    local function unit_count()
        local n = 0
        for _ in pairs(State.units) do
            n = n + 1
        end
        return n
    end

    ---The first deployed unit carrying `card_name`, or nil.
    ---@param card_name string
    ---@return string|nil uid
    ---@return table|nil unit
    local function find_unit(card_name)
        for uid, u in pairs(State.units) do
            if u.card_name == card_name then
                return uid, u
            end
        end
        return nil, nil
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

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        raised = {}
        -- _tts_mock snapshots _G.printToAll and State, so neither can leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        State._on_pending_decision = function(d)
            if type(d.type) == "string" and d.type:find("action_select_spell_slot", 1, true) == 1 then
                table.insert(raised, d.type)
            end
        end
        -- Units here are logical-only; the button painters would silently drop
        -- every entry. Under test is the def data + resolver agreement.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        -- Two fixture unit cards with known echo costs (CARD_DB is
        -- snapshot/restored by _tts_mock).
        CARD_DB["D2 Cheap Unit"] = { card_type = "unit", rank = "basic", echo_cost = 2, skills = {} }
        CARD_DB["D2 Steal Unit"] = { card_type = "unit", rank = "basic", echo_cost = 5, skills = {} }
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---Seed and activate a player1 caster (position overridable so blast
    ---tests can park it out of the AoE).
    ---@param pos? table
    ---@return string uid
    local function seed_caster(pos)
        local caster = make_unit({ unit_id = "caster", owner = "player1", position = pos or { 0, 1, 0 } })
        activate_unit(caster)
        return caster
    end

    -- ============================================================
    -- Cataclysmic Blast
    -- ============================================================

    describe("Cataclysmic Blast", function()
        it("def shape: exactly one FREE position slot, no position_filter, no sugar", function()
            local def = Spells.DEFINITIONS["Cataclysmic Blast"]
            assert.is_table(def.target_slots, "the def must carry target_slots")
            assert.are.equal(1, #def.target_slots, "one slot: the blast centre")
            local slot = def.target_slots[1]
            assert.are.equal("position", slot.kind)
            assert.is_true(slot.free == true, "the slot must be the FREE variant -- there is no anchor unit")
            assert.is_nil(
                slot.position_filter,
                "'a single point on the battlefield' IS the default bounds clause; the def authors no rule"
            )
            assert.is_string(slot.prompt, "the panel header is def-authored")
            assert.is_nil(def.target_filter, "no one-slot unit sugar on a positional card")
        end)

        it("liveness: always castable -- a free position slot needs no candidates", function()
            local def = Spells.DEFINITIONS["Cataclysmic Blast"]
            assert.is_true(
                Phases._slot_has_candidates("player1", def, def.target_slots[1], nil),
                "an empty board must not withhold the card"
            )
        end)

        it("casts through the real door: out-of-bounds refused amber and re-raised, in-bounds resolves", function()
            seed_caster({ -8, 1, 0 })
            local victim =
                make_unit({ unit_id = "cb_near", owner = "player2", max_health = 10, position = { 5, 1, 1 } })
            local safe = make_unit({ unit_id = "cb_far", owner = "player2", max_health = 10, position = { 5, 1, 10 } })
            -- S35 fix round (D2-R3): a caster-owned ally inside the blast pins
            -- friendly fire in THIS file's charter -- "all units within"
            -- includes your own (the suite-level pin lives in spells_spec).
            local ally_in =
                make_unit({ unit_id = "cb_ally", owner = "player1", max_health = 10, position = { 5, 1, 2 } })

            cast("player1", "Cataclysmic Blast")

            assert_pending("action_select_spell_slot_position", "the free position slot must raise directly")
            assert.are.equal("player1", State.pending_decision.player_key, "the caster answers")
            assert.is_true(State.pending_decision.context.free == true, "the renderer keys on context.free")

            answer({ destination = { 20, 1, 0 } })

            assert.is_true(said_anything_about("not on the battlefield"), "the bounds clause must refuse amber")
            assert_pending("action_select_spell_slot_position", "a refused destination re-raises the slot")

            answer({ destination = { 5, 1, 0 } })
            -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the order
            -- in which the damage is dealt to each unit? A: The player who played
            -- the spell." -- two units in the blast: the caster picks the first.
            assert_pending("action_select_spell_target", "the caster orders the damage")
            answer({ target_id = victim })

            assert_pending("action_choose_action", "the walk is over -- control returns to the activation menu")
            assert.are.equal(5, State.units[victim].health, "10 - 5 within 3 inches of the point")
            assert.are.equal(10, State.units[safe].health, "9 inches away: untouched")
            assert.are.equal(5, State.units[ally_in].health, "friendly fire: 'all units within' includes your own")
            assert.are.equal(26, State.players.player1.echo, "4 echo spent")
            assert.is_true(has(State.players.player1.discard, "Cataclysmic Blast"), "the cast card discards")
        end)
    end)

    -- ============================================================
    -- Dimension Breach
    -- ============================================================

    describe("Dimension Breach", function()
        it("def shape: hand card_name (unit/seeker + affordability) then a FREE position slot", function()
            local def = Spells.DEFINITIONS["Dimension Breach"]
            assert.is_table(def.target_slots)
            assert.are.equal(2, #def.target_slots, "[1] card name, [2] position -- the resolver's order")
            local s1, s2 = def.target_slots[1], def.target_slots[2]
            assert.are.equal("card_name", s1.kind)
            assert.are.equal("hand", s1.source)
            assert.are.equal("caster", s1.source_owner)
            assert.are.equal("function", type(s1.card_filter), "unit/seeker + echo affordability")
            assert.is_string(s1.prompt)
            assert.are.equal("position", s2.kind)
            assert.is_true(s2.free == true, "'anywhere on the battlefield' -- no anchor unit exists yet")
            -- S62 (register B-17): the walk's default clause tests the CENTRE
            -- +/- 0.5"; the deployed BASE must be fully on the battlefield, so
            -- the slot carries a filter now (spec/s62_ca17_forced_movement_spec D1).
            assert.is_function(s2.position_filter, "B-17: the base must be fully on the battlefield")
            assert.is_nil(def.target_filter)
        end)

        it("offers only affordable unit/seeker hand cards -- never the spell itself, never a channel", function()
            seed_caster()
            State.players.player1.echo = 8 -- 8 - 4 (spell) = 4: covers D2 Cheap Unit (2), not Armored Revenant (5)

            cast("player1", "Dimension Breach", { "Armored Revenant", "D2 Cheap Unit", "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "the hand picker never opened")
            -- "Twin Flames" is a channel; "Dimension Breach" is the cast card
            -- itself, still in the logical hand during the walk (B-R3 class).
            assert_options({ "D2 Cheap Unit" }, "unit/seeker + affordable AFTER the spell's own cost")
        end)

        it("end to end: the picked unit deploys at the chosen point, both costs paid", function()
            seed_caster()

            cast("player1", "Dimension Breach", { "Armored Revenant", "D2 Cheap Unit" })

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Armored Revenant", "D2 Cheap Unit" }, "at 30 echo both units clear affordability")
            answer({ card_name = "D2 Cheap Unit" })

            assert_pending("action_select_spell_slot_position", "the free position slot follows the pick")
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.is_true(State.pending_decision.context.free == true)
            answer({ destination = { 6, 1, 2 } })

            local _, u = find_unit("D2 Cheap Unit")
            assert.is_not_nil(u, "the unit must be deployed")
            assert.are.same({ 6, 1, 2 }, u.position, "at the chosen point, verbatim")
            assert.are.equal("player1", u.owner)
            assert.are.equal(24, State.players.player1.echo, "30 - 4 (spell) - 2 (unit echo)")
            assert.is_false(has(State.players.player1.hand, "D2 Cheap Unit"), "the unit card left the hand")
            assert.is_true(has(State.players.player1.discard, "Dimension Breach"))
        end)

        it("the RESOLVER refuses a scripted unaffordable unit: no deploy, unit echo untouched", function()
            -- The picker can be bypassed by any scripted array (or Stage 3's
            -- bot); the affordability rule must hold at the resolver too.
            seed_caster()
            State.players.player1.echo = 6 -- 6 - 4 (spell) = 2 < 5
            State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }

            -- S74 (amended): refused at the cast-cost seam before the spell is
            -- paid (the def's echo_reserve: no payment covers spell + unit).
            -- Was: the spell's 4 spent, then the resolver refused.
            local r = Spells.play_spell("player1", "Dimension Breach", { "Armored Revenant", { 5, 1, 5 } })

            local _, u = find_unit("Armored Revenant")
            assert.is_nil(u, "nothing may deploy on an unaffordable pick")
            assert.is_false(r and r.valid, "the cast is refused")
            assert.are.equal(6, State.players.player1.echo, "nothing is spent: refused before payment")
            assert.is_true(has(State.players.player1.hand, "Dimension Breach"), "the spell stays in hand")
            assert.is_true(has(State.players.player1.hand, "Armored Revenant"), "the unit card stays in hand")
        end)

        it("liveness mirror: withheld when no hand card clears the affordability filter", function()
            local def = Spells.DEFINITIONS["Dimension Breach"]
            State.players.player1.hand = { "Dimension Breach", "Armored Revenant" }

            State.players.player1.echo = 6 -- 6 - 4 = 2 < 5: nothing affordable
            assert.is_false(
                Phases._slot_has_candidates("player1", def, def.target_slots[1], nil),
                "the mirror must not promise an offer the walk would refuse"
            )

            State.players.player1.echo = 30
            assert.is_true(Phases._slot_has_candidates("player1", def, def.target_slots[1], nil))
        end)
    end)

    -- ============================================================
    -- Mind Harvest
    -- ============================================================

    describe("Mind Harvest", function()
        it("def shape: revealed opponent-hand pick (decline skips at ''), opponent-routed compelled deploy", function()
            local def = Spells.DEFINITIONS["Mind Harvest"]
            assert.is_table(def.target_slots)
            assert.are.equal(2, #def.target_slots, "[1] card name, [2] position -- the resolver's order")
            local s1, s2 = def.target_slots[1], def.target_slots[2]
            assert.are.equal("card_name", s1.kind)
            assert.are.equal("hand", s1.source)
            assert.are.equal("opponent", s1.source_owner)
            assert.is_true(s1.reveal_hidden == true, "the A4 argued exemption -- the browse is announced")
            assert.is_true(s1.decline_skips == true, "looking IS casting: a decline may not annul the cast")
            assert.are.equal("", s1.skip_value, "the placeholder the resolver reads as 'nothing stolen'")
            assert.are.equal("function", type(s1.card_filter), "unit/seeker only -- mirrors the resolver")
            assert.is_string(s1.prompt)
            assert.are.equal("position", s2.kind)
            assert.is_true(s2.free == true)
            assert.are.equal("opponent", s2.answered_by, "'your opponent must deploy it' -- their seat answers")
            assert.is_true(s2.mandatory == true, "must: the deploy may not be declined")
            assert.are.equal("function", type(s2.skip), "nothing stolen -> no deploy question")
            assert.is_true(s2.skip({ "" }) == true, "skips when slot 1 contributed the '' placeholder")
            assert.is_false(s2.skip({ "D2 Steal Unit" }) == true, "asks when a card was actually taken")
            assert.is_nil(def.target_filter)
        end)

        it("steal path end to end: revealed pick, opponent-routed deploy at their chosen point, echo gained", function()
            seed_caster()
            -- S321 (owner ruling 2026-12-26): the normal deploy rules -- the point is in player2's zone
            State.round = 1
            State.deployment_zone = { player1 = 4, player2 = 1 }
            State.players.player2.hand = { "D2 Steal Unit", "Twin Flames" }
            local units_before = unit_count()

            cast("player1", "Mind Harvest")

            assert_pending("action_select_spell_slot_card_name", "the revealed-hand picker never opened")
            assert.are.equal("player1", State.pending_decision.player_key, "the CASTER browses and picks")
            assert.is_true(State.pending_decision.context.decline_skips == true, "the F3-4 envelope key")
            assert_options({ "D2 Steal Unit" }, "unit/seeker cards of the opponent's hand only")
            assert.are.equal(1, count_said("is looking at"), "the browse is publicly announced, exactly once")

            answer({ card_name = "D2 Steal Unit" })

            assert_pending("action_select_spell_slot_position", "the deploy point follows the steal")
            assert.are.equal("player2", State.pending_decision.player_key, "the OPPONENT must deploy it")
            assert.is_true(State.pending_decision.context.mandatory == true, "no Cancel: the deploy is compelled")
            assert.is_true(State.pending_decision.context.free == true)

            answer({ destination = { 12, 1, 12 } })

            assert_pending("action_choose_action", "the walk is over -- control returns to the activation menu")
            assert.are.same(
                { "action_select_spell_slot_card_name", "action_select_spell_slot_position" },
                raised,
                "exactly the two slots asked, in def order"
            )
            local _, u = find_unit("D2 Steal Unit")
            assert.is_not_nil(u, "the stolen unit must be deployed")
            assert.are.equal("player2", u.owner, "under the OPPONENT's control")
            assert.is_true(u.exhausted == true, "deployed exhausted, as printed")
            assert.are.same({ 12, 1, 12 }, u.position, "at the point the opponent chose")
            assert.are.equal(units_before + 1, unit_count())
            assert.are.same({ "Twin Flames" }, State.players.player2.hand, "the card left the opponent's hand")
            assert.are.equal(33, State.players.player1.echo, "30 - 2 (spell) + 5 (the unit's cost)")
            assert.are.equal(30, State.players.player2.echo, "'without spending echo' -- the opponent pays nothing")
            assert.is_true(has(State.players.player1.discard, "Mind Harvest"))
        end)

        it("decline path: 'decline' skips, FULL charge, no steal, the deploy slot never raises", function()
            seed_caster()
            State.players.player2.hand = { "D2 Steal Unit" }
            local units_before = unit_count()

            cast("player1", "Mind Harvest")

            assert_pending("action_select_spell_slot_card_name")
            -- The card-pick panel's decline is the LITERAL string "decline"
            -- (F3-4: on a decline_skips slot only that exact envelope skips).
            answer("decline")

            assert_pending("action_choose_action", "the walk must complete, not abort")
            assert.are.same(
                { "action_select_spell_slot_card_name" },
                raised,
                "the position slot must fn-skip -- the opponent is never asked to deploy nothing"
            )
            assert.are.equal(units_before, unit_count(), "nothing deploys")
            assert.are.same({ "D2 Steal Unit" }, State.players.player2.hand, "nothing was stolen")
            assert.are.equal(28, State.players.player1.echo, "looking IS casting: the full 2 echo is charged")
            assert.is_true(has(State.players.player1.discard, "Mind Harvest"), "the cast resolved")
            assert.are.equal(1, count_said("is looking at"), "announced exactly once")
        end)

        it("EMPTY opponent hand: skips with the placeholder at full charge, announced exactly once", function()
            seed_caster()
            State.players.player2.hand = {}
            local units_before = unit_count()

            cast("player1", "Mind Harvest")

            assert_pending("action_choose_action", "no slot prompt: the empty window skips (F3-1)")
            assert.are.same({}, raised, "neither slot may raise a decision")
            assert.are.equal(units_before, unit_count())
            assert.are.equal(28, State.players.player1.echo, "the cast still resolves at full price")
            assert.is_true(has(State.players.player1.discard, "Mind Harvest"))
            assert.are.equal(1, count_said("is looking at"), "an empty browse is still a browse -- announced once")
        end)

        it("a unit-less opponent hand: same full-charge skip, their cards untouched", function()
            seed_caster()
            State.players.player2.hand = { "Twin Flames" }
            local units_before = unit_count()

            cast("player1", "Mind Harvest")

            assert_pending("action_choose_action")
            assert.are.same({}, raised)
            assert.are.equal(units_before, unit_count())
            assert.are.same({ "Twin Flames" }, State.players.player2.hand)
            assert.are.equal(28, State.players.player1.echo)
            assert.are.equal(1, count_said("is looking at"))
        end)

        it("liveness: OFFERED even against an empty opponent hand -- looking is casting", function()
            local def = Spells.DEFINITIONS["Mind Harvest"]
            State.players.player2.hand = {}
            assert.is_true(
                Phases._slot_has_candidates("player1", def, def.target_slots[1], nil),
                "decline_skips means no hand contents can make the cast unanswerable"
            )
            assert.is_true(
                Phases._slot_has_candidates("player1", def, def.target_slots[2], nil),
                "a free position slot is always answerable"
            )
        end)

        it("the RESOLVER type-guards a scripted garbage position: deploys at the default, no crash", function()
            seed_caster()
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "D2 Steal Unit" }

            Spells.play_spell("player1", "Mind Harvest", { "D2 Steal Unit", "bogus" })

            local _, u = find_unit("D2 Steal Unit")
            assert.is_not_nil(u, "the steal itself is valid; only the position was garbage")
            assert.are.same({ 0, 1, 0 }, u.position, "a non-table position falls back to the deploy default")
        end)

        it("the RESOLVER guards a bad-TABLE position too: non-numeric coords take the deploy default (MH-3)", function()
            -- The type guard alone let {x="oops"} through verbatim into the
            -- unit's logical position: the steal committed and every later
            -- Movement read faulted inside pcall'd drains.
            seed_caster()
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "D2 Steal Unit" }

            Spells.play_spell("player1", "Mind Harvest", { "D2 Steal Unit", { x = "oops" } })

            local _, u = find_unit("D2 Steal Unit")
            assert.is_not_nil(u, "the steal itself is valid; only the position was garbage")
            assert.are.same({ 0, 1, 0 }, u.position, "non-numeric coords fall back to the deploy default")
        end)

        it("the RESOLVER guards the envelope-shaped position typo the same way (MH-3)", function()
            seed_caster()
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "D2 Steal Unit" }

            Spells.play_spell("player1", "Mind Harvest", { "D2 Steal Unit", { destination = { 4, 1, 4 } } })

            local _, u = find_unit("D2 Steal Unit")
            assert.is_not_nil(u)
            assert.are.same({ 0, 1, 0 }, u.position, "{destination=...} carries no x/z of its own")
        end)
    end)
end)
