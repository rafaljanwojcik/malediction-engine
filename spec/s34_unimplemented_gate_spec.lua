-- S34 — the v14.2.2 Reinforcement Pack spells are data-only, and the
-- unimplemented gate must refuse them PRE-CHARGE through every door.
--
-- S33's lesson is the reason this spec exists: an offerable card whose
-- resolver cannot do its job charges echo, reaches the discard, and does
-- nothing. The pack defs therefore carry effect = "unimplemented" and
-- nothing else that could make them offerable; the gate in
-- Spells.can_play_spell refuses before push_undo, before echo deduction,
-- before the discard move, and Spell Recall (which bypasses can_play_spell)
-- carries its own copy above its table.remove.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
-- S78: the twelve pack spells' defs live in these modules (the S34 stubs were
-- deleted at the S78 merge); this fence counts what the game sees.
require("effects.pack_spells_a")
require("effects.resolution")
require("effects.spells_swift")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.skills")
require("effects.soul_mimicry") -- S78: so the DEFINITIONS census sees its def
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S34 — unimplemented pack-spell gate", function()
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
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    -- S78 (D-3 batch 4): Salvage -- the card these examples used to name -- is
    -- implemented (lua/effects/pack_spells_b.lua), and by the end of S78 no
    -- printed spell is left unimplemented. The gate is still the backstop for
    -- the next one, so the door examples below name a SYNTHETIC unimplemented
    -- basic channel, installed per example and removed after it.
    local FIXTURE = "S78 Unimplemented Fixture"

    local function with_fixture()
        CARD_DB[FIXTURE] = { name = FIXTURE, card_type = "channel", echo_cost = 2, rank = "basic" }
        Spells.DEFINITIONS[FIXTURE] = { spell_type = "channel", echo_cost = 2, effect = "unimplemented" }
        finally(function()
            CARD_DB[FIXTURE] = nil
            Spells.DEFINITIONS[FIXTURE] = nil
        end)
    end

    local function contains(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---Drive the REAL (SpellsSwift-wrapped) play_spell door and assert the
    ---refusal left every charge-adjacent piece of state untouched.
    local function assert_precharge_refusal(card_name)
        local uid = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        activate(uid)
        give_spell("player1", card_name, 10)
        local p1 = State.players.player1
        local hand_before = #p1.hand
        local discard_before = #p1.discard
        local channel_before = State.current_activation.channel_played

        local result = Spells.play_spell("player1", card_name, {})

        assert.is_table(result)
        assert.is_false(result.valid)
        assert.matches("not implemented in the engine yet", result.reason)
        assert.are.equal(10, p1.echo, "echo must be untouched")
        assert.are.equal(hand_before, #p1.hand, "hand must be untouched")
        assert.is_true(contains(p1.hand, card_name), "the card must still be in hand")
        assert.are.equal(discard_before, #p1.discard, "discard must be untouched")
        assert.are.equal(channel_before, State.current_activation.channel_played, "channel flag must be untouched")
        assert.is_nil(State.pending_decision, "no prompt may be left behind")
    end

    it("refuses a pack channel through the real play_spell door, pre-charge", function()
        with_fixture()
        assert_precharge_refusal(FIXTURE)
    end)

    it("S78: the pack swift (Landshift) is implemented now -- reaction-only, so still refused proactively", function()
        -- S78 AMENDED: Landshift was this example's pack swift (no timing
        -- table, so only the gate stood between it and a proactive cast). It
        -- graduated in S78 (D-3 batch 4) to a `first_activator_declared`
        -- reaction; outside that window the reaction-only gate refuses it,
        -- still pre-charge.
        assert.are.equal("landshift", Spells.DEFINITIONS["Landshift"].effect)
        local uid = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        activate(uid)
        give_spell("player1", "Landshift", 10)
        local result = Spells.play_spell("player1", "Landshift", {})
        assert.is_false(result.valid)
        assert.matches("reaction%-only swift", result.reason)
        assert.are.equal(10, State.players.player1.echo, "echo must be untouched")
        assert.is_true(contains(State.players.player1.hand, "Landshift"))
    end)

    it("S78: the X-cost card is implemented -- a cast with no X is refused pre-charge by the X gate", function()
        -- Liastrum Decimation left the stubs in S78 (lua/effects/pack_spells_a.lua):
        -- its price is the chosen X (Spells.get_echo_cost), and a cast naming no
        -- legal X is refused before payment -- the same untouched state this
        -- helper asserts, under the X gate's reason instead of the stub gate's.
        local uid = make_unit({ unit_id = "caster", owner = "player1", position = { 0, 1, 0 } })
        activate(uid)
        give_spell("player1", "Liastrum Decimation", 10)
        local result = Spells.play_spell("player1", "Liastrum Decimation", {})
        assert.is_false(result.valid)
        assert.matches("X must be", result.reason)
        assert.are.equal(10, State.players.player1.echo, "echo must be untouched")
        assert.is_true(contains(State.players.player1.hand, "Liastrum Decimation"))
    end)

    it("every unimplemented def is bare: no timing, no target_slots, no target_filter", function()
        -- The DEFINITIONS-wide fence. A timing table would let the reaction
        -- scan OFFER the card; target_slots/target_filter would let a picker
        -- collect targets for a resolver that does not exist. Count pinned so
        -- a def that graduates to a real effect shrinks it consciously.
        local count = 0
        for name, def in pairs(Spells.DEFINITIONS) do
            if def.effect == "unimplemented" then
                count = count + 1
                assert.is_nil(def.timing, name .. " must not carry timing")
                assert.is_nil(def.target_slots, name .. " must not carry target_slots")
                assert.is_nil(def.target_filter, name .. " must not carry target_filter")
                local card = CARD_DB[name]
                assert.is_table(card, name .. " must exist in CARD_DB")
                assert.are.equal(card.card_type, def.spell_type, name .. " spell_type must match CARD_DB")
            end
        end
        -- S78 (D-3 batch 4): all twelve left the stubs -- pack_spells_a.lua
        -- (Liastrum Decimation, Twisted Charity, Horrific Archery, Raptor's
        -- Lift, Ymirian Rage, Crackling Trap), pack_spells_b.lua (Salvage,
        -- Demand Confession, Triumvirate Liturgy, Choice of Malady),
        -- soul_mimicry.lua and spells_swift.lua (Soul Mimicry, Landshift).
        assert.are.equal(0, count, "no printed spell is left unimplemented")
    end)

    it("Spell Recall refuses one, leaves the discard untouched and refunds the AP", function()
        with_fixture()
        State.players.player1.discard = { FIXTURE }
        local uid = make_unit({
            unit_id = "recaller",
            owner = "player1",
            position = { 0, 1, 0 },
            skills = { { name = "Spell Recall", level = 1 } },
        })
        activate(uid)
        local ap_before = State.current_activation.ap

        local played = {}
        Events.on("on_spell_played", function(d)
            table.insert(played, d)
        end, { source = "spec_s34_played" })

        local result
        APSkills.use_skill(uid, "Spell Recall", { FIXTURE, "player1" }, function(r)
            result = r
        end)

        assert.is_table(result)
        assert.is_false(result.valid)
        assert.matches("not implemented in the engine yet", result.reason)
        -- Above the table.remove: the card is still in the discard.
        assert.are.equal(1, #State.players.player1.discard)
        assert.are.equal(FIXTURE, State.players.player1.discard[1])
        assert.are.equal(0, #State.players.player1.banish)
        -- Above the on_spell_played fire.
        assert.are.equal(0, #played)
        -- AP refunded (APSkills.use_skill refunds on valid == false).
        assert.are.equal(ap_before, State.current_activation.ap)
    end)

    -- =====================================================================
    -- S35 F5 — the one door the S34 sweep missed.
    --
    -- `_resolvers["spell_plunder"]` gated on four things (found-in-opponent-
    -- discard, channel/swift, basic/elite, not-reaction-only) and never asked
    -- whether the def was implemented. MEASURED before the fix, driving
    -- `Spells.play_spell("player1", "Spell Plunder", { "Salvage", "player2" })`:
    -- valid = true, caster echo 20 -> 17, and the OPPONENT'S "Salvage" moved
    -- permanently from their discard to their BANISH with not one word in chat.
    -- That is the S33 charges-and-lies shape with someone else's card paying
    -- for it.
    --
    -- The refusal sits ABOVE the table.remove for the same reason the
    -- reaction-only guard does: past that point the card has left the
    -- opponent's discard and refusing there deletes it from the game.
    -- =====================================================================
    describe("Spell Plunder", function()
        local said

        before_each(function()
            said = {}
            -- _tts_mock snapshots _G.printToAll, so this cannot leak.
            _G.printToAll = function(msg)
                table.insert(said, msg)
            end
        end)

        local function chat_mentions(needle)
            for _, msg in ipairs(said) do
                if type(msg) == "string" and msg:find(needle, 1, true) then
                    return true
                end
            end
            return false
        end

        ---Drive the real play_spell door with a pack spell sitting in the
        ---opponent's discard and assert the card never moved.
        local function assert_plunder_refusal(targets)
            with_fixture()
            State.players.player2.discard = { FIXTURE }
            local uid = make_unit({ unit_id = "thief", owner = "player1", position = { 0, 1, 0 } })
            activate(uid)
            give_spell("player1", "Spell Plunder", 20)

            Spells.play_spell("player1", "Spell Plunder", targets)

            -- The opponent's card never moved.
            assert.are.equal(1, #State.players.player2.discard, "the card must stay in the opponent's discard")
            assert.are.equal(FIXTURE, State.players.player2.discard[1])
            assert.are.equal(0, #State.players.player2.banish, "nothing may be banished")
            -- Nor did it land anywhere in the caster's zone.
            assert.is_false(contains(State.players.player1.hand, FIXTURE), "the card must not reach the thief's hand")
            assert.is_false(
                contains(State.players.player1.discard, FIXTURE),
                "the card must not reach the thief's discard"
            )
            assert.is_false(contains(State.players.player1.banish, FIXTURE))
            -- And the seat is told why, the way every other door here does.
            assert.is_true(chat_mentions(FIXTURE), "the refusal must name the card in chat")
        end

        it("refuses an unimplemented pack spell in the opponent's discard (scripted nested targets)", function()
            assert_plunder_refusal({ FIXTURE, "player2" })
        end)

        it("refuses it through the seat's own shape too (card name only, picker path)", function()
            assert_plunder_refusal({ FIXTURE })
        end)

        it("still plunders an implemented basic channel — the gate is not a blanket refusal", function()
            State.players.player2.discard = { "Healing Light" }
            local uid = make_unit({ unit_id = "thief2", owner = "player1", position = { 0, 1, 0 } })
            activate(uid)
            make_unit({ unit_id = "hurt", owner = "player1", position = { 1, 1, 0 }, max_health = 10, health = 2 })
            give_spell("player1", "Spell Plunder", 20)

            Spells.play_spell("player1", "Spell Plunder", { "Healing Light", "hurt" })

            assert.are.equal(0, #State.players.player2.discard, "the implemented card IS taken")
            assert.are.equal(1, #State.players.player2.banish)
            assert.are.equal("Healing Light", State.players.player2.banish[1])
            assert.are.equal(7, State.units["hurt"].health, "and it actually resolved")
        end)
    end)
end)
