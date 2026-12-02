-- S103: "Play a unit" includes the Seeker, played from the Seeker zone.
--
-- Owner report (live game): Answer the Call ("Play a unit and deploy it as a
-- reinforcement to an engaged ally.") never offered the seat its SEEKER, only
-- the units in its hand. The rules (game_rules.md §2.1): a Seeker sits in the
-- Seeker zone and "can be played from the Seeker zone like a unit from hand";
-- a defeated Seeker returns there and can be played again. §4.2: "Place card
-- from hand (or Seeker zone)".
--
-- ROOT CAUSE. Slot 1 of both "play a unit" channels (Answer the Call and
-- Dimension Breach -- same printed verb, same rule) is a `card_name` slot over
-- `State.players[pk].hand`. Its card_filter accepted card_type "seeker", but
-- the Seeker card never enters the hand: it is `State.players[pk].seeker_card`
-- (Bridge.get_deployable_cards appends it separately for the deploy phase,
-- through `_seeker_available`). Both resolvers then also searched the hand
-- only, and bound the physical card from the hand only.
--
-- WHAT THIS PINS, for both cards:
--   * slot 1 offers the Seeker when it is off the battlefield and the seat can
--     pay the spell AND the Seeker; not when it is on the battlefield; not
--     when unaffordable. The cast probe (_slot_has_candidates) agrees.
--   * choosing it deploys the Seeker at the chosen point, pays its echo,
--     leaves the hand alone, leaves `seeker_card` as a normal deploy does, and
--     binds the physical card from the SEEKER ZONE (Bridge's one door,
--     take_card_to_deployed_area, with the new "seeker_zone" source).
--   * after the Seeker is defeated it is back in the zone and offered again.
--   * the hand-unit path is unchanged.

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

local SEEKER = "Sigrith Andravos" -- echo 10, card_type "seeker"
local UNIT = "Armored Revenant" -- echo 5, card_type "unit"

describe("S103: the Seeker is played from the Seeker zone by 'Play a unit' channels", function()
    local said
    local takes
    local real_take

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

    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---@param name string
    ---@return string|nil uid
    ---@return table|nil unit
    local function deployed(name)
        for uid, u in pairs(State.units) do
            if u.card_name == name and u.owner == "player1" then
                return uid, u
            end
        end
        return nil, nil
    end

    ---The option values of the pending card_name slot.
    ---@return table<string, boolean>
    local function offered()
        assert.is_not_nil(State.pending_decision, "a slot prompt is pending")
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type)
        local out = {}
        for _, opt in ipairs(State.pending_decision.context.options or {}) do
            out[opt.value] = true
        end
        return out
    end

    ---@param list string[]
    ---@param name string
    ---@return integer
    local function count(list, name)
        local n = 0
        for _, c in ipairs(list) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---An engaged player1 ally at {10,1,0} (enemy at {10.5,1,0}); the caster
    ---at the origin, activated.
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

    ---@param spell string
    ---@param also_in_hand? string[]
    local function cast(spell, also_in_hand)
        local hand = { spell }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players.player1.hand = hand
        Phases._action_spell("player1", spell, nil)
    end

    ---Re-open the channel window between two casts in one activation.
    local function reopen_channel()
        State.current_activation.channel_played = nil
        State.current_activation.channels_played_from_hand = 0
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
        State.round = 2
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30
        State.players.player1.seeker_card = SEEKER

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        takes = {}
        real_take = Bridge.take_card_to_deployed_area
        Bridge.take_card_to_deployed_area = function(pk, name, source, cb)
            table.insert(takes, { pk = pk, name = name, source = source })
            if cb then
                cb(true, "card_" .. name:gsub("%s+", "_"), source)
            end
        end
    end)

    after_each(function()
        Bridge.take_card_to_deployed_area = real_take
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- Answer the Call
    -- ============================================================

    describe("Answer the Call", function()
        it("offers the undeployed, affordable Seeker in slot 1 beside the hand units", function()
            seed_board()
            cast("Answer the Call", { UNIT })
            local o = offered()
            assert.is_true(o[SEEKER] == true, "the Seeker from the Seeker zone must be offered")
            assert.is_true(o[UNIT] == true, "the hand unit is still offered")
        end)

        it("does not offer the Seeker while it is on the battlefield", function()
            seed_board()
            make_unit({ unit_id = "sigrith_on_board", owner = "player1", card_name = SEEKER, position = { -10, 1, 0 } })
            cast("Answer the Call", { UNIT })
            local o = offered()
            assert.is_nil(o[SEEKER], "a deployed Seeker is not in the Seeker zone")
            assert.is_true(o[UNIT] == true)
        end)

        it("does not offer the Seeker when the spell plus the Seeker is unaffordable", function()
            seed_board()
            State.players.player1.echo = 11 -- 2 (spell) + 10 (Seeker) = 12
            cast("Answer the Call", { UNIT })
            local o = offered()
            assert.is_nil(o[SEEKER], "11 echo cannot pay 2 + 10")
            assert.is_true(o[UNIT] == true, "2 + 5 is affordable")
        end)

        it("does not offer the opponent's Seeker, nor a Seeker the seat does not have", function()
            seed_board()
            State.players.player1.seeker_card = nil
            State.players.player2.seeker_card = SEEKER
            cast("Answer the Call", { UNIT })
            assert.is_nil(offered()[SEEKER])
        end)

        it("the cast probe counts the Seeker: a hand holding only the spell is castable", function()
            seed_board()
            State.players.player1.hand = { "Answer the Call" }
            local slot = Spells.DEFINITIONS["Answer the Call"].target_slots[1]
            local def = Spells.DEFINITIONS["Answer the Call"]
            assert.is_true(Phases._slot_has_candidates("player1", def, slot), "the Seeker zone is a candidate")
            make_unit({ unit_id = "sigrith_on_board", owner = "player1", card_name = SEEKER, position = { -10, 1, 0 } })
            assert.is_false(Phases._slot_has_candidates("player1", def, slot), "deployed: nothing to play")
        end)

        it("choosing the Seeker deploys it at the point, pays its echo, keeps the hand, binds the zone card", function()
            local ally = seed_board()
            cast("Answer the Call", { UNIT })
            answer({ card_name = SEEKER })
            answer({ target_id = ally })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            answer({ destination = { 7.8, 1, 0 } })

            local uid, u = deployed(SEEKER)
            assert.is_not_nil(uid, "the Seeker must deploy")
            assert.is_near(7.8, u.position[1] or u.position.x, 0.0001, "at the chosen point")
            assert.are.equal("player1", u.owner)
            assert.are.equal(18, State.players.player1.echo, "30 - 2 (spell) - 10 (Seeker)")
            assert.are.same({ UNIT }, State.players.player1.hand, "no hand card is spent for the Seeker")
            assert.are.equal(SEEKER, State.players.player1.seeker_card, "seeker_card is untouched, as a deploy")
            -- The physical card comes out of the SEEKER ZONE, never the hand.
            assert.are.equal(1, #takes)
            assert.are.equal("seeker_zone", takes[1].source)
            assert.are.equal(SEEKER, takes[1].name)
            assert.are.equal("card_Sigrith_Andravos", u.card_guid, "bound to the zone card")
        end)

        it("the hand-unit path is unchanged: the hand card is spent and bound from the hand", function()
            local ally = seed_board()
            cast("Answer the Call", { UNIT })
            answer({ card_name = UNIT })
            answer({ target_id = ally })
            answer({ destination = { 7.8, 1, 0 } })

            assert.is_not_nil(deployed(UNIT))
            assert.is_nil(deployed(SEEKER))
            assert.are.equal(23, State.players.player1.echo, "30 - 2 - 5")
            assert.are.equal(0, count(State.players.player1.hand, UNIT), "the unit card left the hand")
            assert.are.equal(1, #takes)
            assert.are.equal("hand", takes[1].source)
        end)

        it(
            "the RESOLVER refuses a scripted Seeker already on the battlefield (no unit echo, no second copy)",
            function()
                local ally = seed_board()
                make_unit({
                    unit_id = "sigrith_on_board",
                    owner = "player1",
                    card_name = SEEKER,
                    position = { -10, 1, 0 },
                })
                State.players.player1.hand = { "Answer the Call" }
                local res = Spells.play_spell("player1", "Answer the Call", { SEEKER, ally, { 7.8, 1, 0 } })
                assert.is_true(res and res.valid or false, "the cast door accepted: " .. tostring(res and res.reason))
                local n = 0
                for _, u in pairs(State.units) do
                    if u.card_name == SEEKER then
                        n = n + 1
                    end
                end
                assert.are.equal(1, n, "still exactly one Seeker")
                assert.are.equal(28, State.players.player1.echo, "the spell's 2 only")
                assert.are.equal(0, #takes)
            end
        )

        it("redeploys the Seeker after it was defeated (it returned to the Seeker zone)", function()
            local ally = seed_board()
            State.players.player1.hand = { "Answer the Call" }
            local res = Spells.play_spell("player1", "Answer the Call", { SEEKER, ally, { 7.8, 1, 0 } })
            assert.is_true(res and res.valid or false)
            local uid = deployed(SEEKER)
            assert.is_not_nil(uid, "first deploy")

            Combat.process_defeat(uid)
            assert.is_nil(State.units[uid], "precondition: the Seeker was defeated")

            reopen_channel()
            State.players.player1.echo = 30
            takes = {}
            cast("Answer the Call", {})
            assert.is_true(offered()[SEEKER] == true, "back in the zone: offered again")
            answer({ card_name = SEEKER })
            answer({ target_id = ally })
            answer({ destination = { 7.8, 1, 0 } })
            assert.is_not_nil(deployed(SEEKER), "the Seeker deploys again")
            assert.are.equal(18, State.players.player1.echo)
            assert.are.equal("seeker_zone", takes[1] and takes[1].source)
        end)
    end)

    -- ============================================================
    -- Dimension Breach ("Play a unit and deploy it anywhere")
    -- ============================================================

    describe("Dimension Breach", function()
        it("offers the Seeker and deploys it from the zone, paying 4 + 10", function()
            seed_board()
            cast("Dimension Breach", { UNIT })
            assert.is_true(offered()[SEEKER] == true, "the same printed verb, the same rule")
            answer({ card_name = SEEKER })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            answer({ destination = { 0, 1, 5 } })

            local uid = deployed(SEEKER)
            assert.is_not_nil(uid)
            assert.are.equal(16, State.players.player1.echo, "30 - 4 - 10")
            assert.are.same({ UNIT }, State.players.player1.hand)
            assert.are.equal("seeker_zone", takes[1] and takes[1].source)
        end)

        it("does not offer a deployed or unaffordable Seeker", function()
            seed_board()
            State.players.player1.echo = 13 -- 4 + 10 = 14
            cast("Dimension Breach", { UNIT })
            assert.is_nil(offered()[SEEKER], "unaffordable")
            State.pending_decision = nil
            State.players.player1.echo = 30
            make_unit({ unit_id = "sigrith_on_board", owner = "player1", card_name = SEEKER, position = { -10, 1, 0 } })
            cast("Dimension Breach", { UNIT })
            assert.is_nil(offered()[SEEKER], "deployed")
        end)
    end)

    describe("Phases._card_name_pile", function()
        it("appends the Seeker only to a HAND slot carrying include_seeker, and never writes the hand", function()
            State.players.player1.hand = { UNIT }
            State.players.player1.discard = { UNIT }
            local with = Phases._card_name_pile({ include_seeker = true }, "player1", "hand")
            assert.are.same({ UNIT, SEEKER }, with)
            assert.are.same({ UNIT }, State.players.player1.hand, "a copy, not the hand")
            assert.are.same({ UNIT }, Phases._card_name_pile({}, "player1", "hand"), "no flag: the hand alone")
            assert.are.same(
                { UNIT },
                Phases._card_name_pile({ include_seeker = true }, "player1", "discard"),
                "the Seeker zone is not the discard"
            )
        end)
    end)

    -- ============================================================
    -- The physical door: Bridge.take_card_to_deployed_area "seeker_zone"
    -- ============================================================

    describe("Bridge.take_card_to_deployed_area with source 'seeker_zone'", function()
        local original_getAllObjects

        before_each(function()
            Bridge.take_card_to_deployed_area = real_take
            Bridge._deployed_card_slots = {}
            original_getAllObjects = _G.getAllObjects
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return {
                        color = color,
                        getHandObjects = function()
                            return {}
                        end,
                    }
                end,
            })
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
        end)

        local function make_card(guid, name, x, z)
            local moves = {}
            local card = _tts_mock.make_object({
                guid = guid,
                tag = "Card",
                getName = function()
                    return name
                end,
                getData = function()
                    return {}
                end,
                getPosition = function()
                    return { x = x, y = 0.96, z = z }
                end,
                setPosition = function(p)
                    table.insert(moves, p)
                end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
                setRotation = function() end,
                setLock = function() end,
            })
            card._moves = moves
            return card
        end

        it("takes the Seeker card from the owner's Seeker zone slot and parks it in the deployed row", function()
            -- SEEKER_ZONE_POSITIONS.player1 = { 20, 0.96, -9 }; the legacy at x = 17.
            local seeker = make_card("seekercard01", SEEKER, 20, -9)
            local legacy = make_card("legacycard01", "Fortitude of the Throne", 17, -9)
            -- The OPPONENT's copy of the same Seeker, in its own zone.
            local theirs = make_card("seekercard02", SEEKER, -20, 9)
            -- Another card dropped on the slot (inside the 2" tolerance).
            local decoy = make_card("decoy01", UNIT, 20.5, -9)
            _G.getAllObjects = function()
                return { legacy, theirs, decoy, seeker }
            end
            local got = {}
            Bridge.take_card_to_deployed_area("player1", SEEKER, "seeker_zone", function(ok, guid, detail)
                got = { ok = ok, guid = guid, detail = detail }
            end)
            assert.is_true(got.ok)
            assert.are.equal("seekercard01", got.guid)
            assert.are.equal("seeker_zone", got.detail)
            assert.is_true(#seeker._moves > 0, "the Seeker card moved")
            assert.are.equal(0, #legacy._moves, "the legacy card is not touched")
            assert.are.equal(0, #theirs._moves, "the opponent's Seeker is not touched")
            assert.are.equal(0, #decoy._moves, "another card on the slot is not touched")
        end)

        it("a source-less take never reaches into the Seeker zone", function()
            local seeker = make_card("seekercard03", SEEKER, 20, -9)
            _G.getAllObjects = function()
                return { seeker }
            end
            local got = {}
            Bridge.take_card_to_deployed_area("player1", SEEKER, nil, function(ok)
                got = { ok = ok }
            end)
            assert.is_false(got.ok, "hand / discard / deck only")
            assert.are.equal(0, #seeker._moves)
        end)

        it("fails (does not fall back to the hand / discard / deck) when the zone is empty", function()
            _G.getAllObjects = function()
                return { make_card("elsewhere", SEEKER, 0, 0) }
            end
            local got = {}
            Bridge.take_card_to_deployed_area("player1", SEEKER, "seeker_zone", function(ok)
                got = { ok = ok }
            end)
            assert.is_false(got.ok)
        end)
    end)
end)
