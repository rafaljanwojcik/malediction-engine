-- S46 Stage B: THE S45 SPELLS RESIDUE.
--
-- Four rulings, decided with the user, each pinned here:
--
--  * R-S46-3 -- Demanifest's PHYSICAL half. `Spells._return_unit_to_hand` put a
--    returned non-relic item into the owner's LOGICAL hand and left its card
--    docked under a unit card that had flown to the hand zone; a Demanifested
--    RELIC was unequipped with `destroy` and then went nowhere at all -- in no
--    unit, no pile, not `State.relic_deck`. Now a non-relic takes Decree of
--    Valcaris' refused-kit shape (logical insert, then
--    `Bridge.move_card_to_hand(owner, guid)`, one beacon for a refused move and
--    one for an unbound item), and a relic takes Decree's refused-RELIC
--    destination: `Combat.lose_relic_on_defeat` with `penalty = false`, the
--    snapshot entry named explicitly, and a husk offset beside the vacated spot.
--  * R-S46-5 -- Decree's tail names ONE seat, `ally_owner`, for the ally's own
--    card as well as its refused kit. Inert in honest play (the resolver refuses
--    `ally.owner ~= player_key`), so the example reaches it by flipping the
--    owner AFTER that guard, inside the snapshot call.
--  * R-S46-6 -- `_reequip_snapshot`'s THIRD outcome (the equip answered true but
--    the tail is not the name asked for) is NOT a refusal. Spec-only.
--  * R-S46-2 -- a Decree replacement enters play EXHAUSTED, and its standee's
--    ACTIVATED plate says so. Spec-only.
--
-- FIXTURE SHAPE is `spec/s45_ca55_spec.lua`'s: real unit rows where a gate reads
-- CARD_DB, synthetic item rows, a strict `getObjectFromGUID`, and Bridge doubles
-- that RECORD rather than move.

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
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S46 Stage B: the S45 spells residue", function()
    local ITEM = "S46 Buckler" -- basic attachment
    local SECOND = "S46 Charm" -- basic attachment
    local RELIC = "S46 Reliquary" -- relic
    local TAG = "S46 Tag" -- the side effect's appended name (R-S46-6)

    local ITEM_GUID = "s46_item_guid"
    local SECOND_GUID = "s46_second_guid"
    local RELIC_GUID = "s46_relic_guid"

    -- Real rows, the same three s45_ca55 uses, for the same reasons: Decree's
    -- rank gate reads both sides, and `equip_attachment`'s slot count reads the
    -- receiver's skills.
    local ALLY_CARD = "Arcane Sentinel" -- unit, basic
    local ONE_SLOT_CARD = "Disgraced Kinship" -- unit, basic, one item slot

    ---Every printToAll line, in order.
    local said
    ---Every Bridge physical move this file measures.
    local hand_moves, relic_returns, dock_moves
    ---What the `move_card_to_hand` double answers.
    local hand_move_result
    ---One ordered log across the calls whose ORDER is the claim.
    local order

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, line in ipairs(said) do
            if line:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---@param list string[]|nil
    ---@param name string
    ---@return integer
    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---@return integer
    local function husk_count()
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        return n
    end

    ---@param card_name string
    ---@return string|nil
    local function find_deployed(card_name)
        for uid, u in pairs(State.units) do
            if u.card_name == card_name then
                return uid
            end
        end
        return nil
    end

    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or ALLY_CARD,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            -- Not the card's own list: Arcane Sentinel's row carries Clumsy.
            skills = opts.skills or {},
        }
        return uid
    end

    ---@param uid string
    ---@param items table[] `{ name, guid }`
    local function equip_all(uid, items)
        for _, entry in ipairs(items) do
            assert.is_true(
                EffectRegistry.equip_attachment(uid, entry.name, entry.guid),
                "PRECONDITION: " .. entry.name .. " equipped"
            )
        end
    end

    ---Cast through the scripted door and assert the cast was ACCEPTED.
    ---@param name string
    ---@param targets any[]
    ---@param also_in_hand? string[]
    local function cast(name, targets, also_in_hand)
        State.players.player1.hand = { name }
        for _, c in ipairs(also_in_hand or {}) do
            table.insert(State.players.player1.hand, c)
        end
        local res = Spells.play_spell("player1", name, targets)
        assert.is_true(
            res ~= nil and res.valid == true,
            "PRECONDITION: the cast of "
                .. name
                .. " was ACCEPTED (refused with: "
                .. tostring(res and res.reason)
                .. ")"
        )
        return res
    end

    ---A caster for player1 whose activation pays for the cast.
    local function seat_caster()
        make_unit("s46_caster", "player1")
        Engagement.update()
        Actions.begin_activation("s46_caster")
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        APSkills.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30
        State.players.player1.mastery = 20
        State.players.player2.mastery = 20

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        hand_moves, relic_returns, dock_moves, order = {}, {}, {}, {}
        hand_move_result = true
        Bridge.move_card_to_hand = function(pk, guid)
            local snapshot = {}
            for _, c in ipairs((State.players[pk] or {}).hand or {}) do
                table.insert(snapshot, c)
            end
            table.insert(hand_moves, { pk = pk, guid = guid, hand_at_call = snapshot })
            return hand_move_result
        end
        Bridge.return_relic_to_deck = function(guid)
            table.insert(relic_returns, guid)
            return true
        end
        Bridge.move_card_to_attachment_slot = function(uid, guid, index)
            table.insert(dock_moves, { uid = uid, guid = guid, index = index })
            return true
        end
        Bridge.return_standee_to_origin = function(guid)
            table.insert(order, "park:" .. tostring(guid))
        end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[SECOND] = { card_type = "attachment", name = SECOND, rank = "basic", echo_cost = 2, skills = {} }
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, skills = {} }
        _G.CARD_DB[TAG] = { card_type = "attachment", name = TAG, rank = "basic", echo_cost = 1, skills = {} }

        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Bridge._in_flight_take_guids = {}
        _G.CARD_DB[ITEM] = nil
        _G.CARD_DB[SECOND] = nil
        _G.CARD_DB[RELIC] = nil
        _G.CARD_DB[TAG] = nil
    end)

    -- =========================================================
    -- R-S46-3: Demanifest's physical half.
    -- =========================================================
    describe("R-S46-3: Demanifest walks the returned kit's CARDS, and loses a relic to the relic deck", function()
        ---An ENEMY unit (player2 owns it, player1 casts) carrying `items`, so the
        ---owner is provably read off the unit rather than the caster.
        ---@param items table[]
        ---@param opts? table
        ---@return string target
        local function seed_target(items, opts)
            opts = opts or {}
            seat_caster()
            local target = make_unit("s46_target", "player2", {
                position = opts.position or { 10, 1, 0 },
                skills = opts.skills or { { name = "Man-at-Arms", level = 1 } },
            })
            equip_all(target, items)
            State.players.player2.hand = {}
            return target
        end

        it("🔴 walks each non-relic item's card to the OWNER's hand zone, once, by its snapshot GUID", function()
            local target = seed_target({
                { name = ITEM, guid = ITEM_GUID },
                { name = SECOND, guid = SECOND_GUID },
            })

            cast("Demanifest", { target })

            assert.is_nil(State.units[target], "PRECONDITION: the unit left the table")
            assert.are.same(
                { ITEM, SECOND, ALLY_CARD },
                State.players.player2.hand,
                "the logical half is unchanged: both items and the unit card, in the OWNER's hand"
            )
            -- Counted as CALLS: the unit's own card has no card_guid in this
            -- fixture, so `_release_unit_model` walks nothing and these two are
            -- the items' moves and nothing else.
            assert.are.equal(2, #hand_moves, "one physical move per returned item")
            assert.are.equal("player2", hand_moves[1].pk, "to the OWNER's hand zone, not the caster's")
            assert.are.equal(ITEM_GUID, hand_moves[1].guid)
            assert.are.equal("player2", hand_moves[2].pk)
            assert.are.equal(SECOND_GUID, hand_moves[2].guid)
            assert.are.equal(
                1,
                count_in(hand_moves[1].hand_at_call, ITEM),
                "LOGICAL INSERT FIRST, then the physical dispatch -- the house order at every pile site"
            )
            assert.are.equal(0, count_in(State.players.player1.hand, ITEM), "nothing reached the caster's hand")
        end)

        it("a refused physical move SAYS so", function()
            local target = seed_target({ { name = ITEM, guid = ITEM_GUID } })
            hand_move_result = false

            cast("Demanifest", { target })

            assert.are.equal(1, #hand_moves, "PRECONDITION: the move was attempted")
            assert.is_true(
                said_anything_about("[Demanifest] " .. ITEM) and said_anything_about("could not be moved"),
                "the refused move beacons: " .. table.concat(said, " | ")
            )
            assert.is_true(
                said_anything_about("was returned to player2's hand, but its card could not be moved"),
                "and names the OWNER's seat, not the caster's: " .. table.concat(said, " | ")
            )
            assert.are.equal(1, count_in(State.players.player2.hand, ITEM), "the logical return still stands")
        end)

        it("an UNBOUND item attempts no move and SAYS its card is untracked", function()
            local target = seed_target({ { name = ITEM } })
            assert.is_nil(
                EffectRegistry.attachment_guid(State.units[target], 1),
                "PRECONDITION: the item really is unbound"
            )

            cast("Demanifest", { target })

            assert.are.equal(0, #hand_moves, "nothing to move, so nothing is asked of the Bridge")
            assert.is_true(
                said_anything_about("[Demanifest] " .. ITEM) and said_anything_about("no card GUID"),
                "the unbound item beacons: " .. table.concat(said, " | ")
            )
            assert.is_true(
                said_anything_about("was returned to player2's hand, but no card GUID"),
                "and names the OWNER's seat, not the caster's: " .. table.concat(said, " | ")
            )
            assert.is_false(said_anything_about("could not be moved"), "and it is not the refused-move line")
            assert.are.equal(1, count_in(State.players.player2.hand, ITEM), "the logical return still stands")
        end)

        it(
            "🔴 a RELIC calls Combat.lose_relic_on_defeat -- S121: penalty, named, CENTRED, BEFORE the park",
            function()
                -- S121: July 2026 RB p17 "When a unit equipped with a relic is defeated (or removed from the
                -- battlefield for any other reason), remove its model from the battlefield and place a husk onto the
                -- battlefield, centered on the defeated unit's previous position. Return that relic card to the bottom
                -- of the relic deck, and the unit's owner loses 10 mastery." FAQ p19 DEMANIFEST: "... lose the 10
                -- mastery from that relic? A: Yes."
                local target = seed_target({
                    { name = ITEM, guid = ITEM_GUID },
                    { name = RELIC, guid = RELIC_GUID },
                })
                local unit_table = State.units[target]

                local near_calls, near_opts = {}, {}
                local SENTINEL = { 99, 1, 99 }
                Endgame.free_husk_position_near = function(pos, near_opt)
                    table.insert(near_calls, pos)
                    table.insert(near_opts, near_opt)
                    return SENTINEL
                end
                local lose_calls = {}
                Combat.lose_relic_on_defeat = function(unit_id, unit, death_pos, opts)
                    table.insert(order, "lose")
                    table.insert(lose_calls, {
                        unit_id = unit_id,
                        unit = unit,
                        death_pos = death_pos,
                        opts = opts,
                        still_listed = State.units[unit_id] ~= nil,
                        relic_still_attached = count_in(unit and unit.attachments, RELIC),
                    })
                    return true
                end

                cast("Demanifest", { target })

                assert.are.equal(1, #lose_calls, "the relic takes §11's destination exactly once")
                local call = lose_calls[1]
                assert.are.equal(target, call.unit_id)
                assert.are.equal(unit_table, call.unit, "handed the leaving unit itself (it reads owner off it)")
                assert.is_table(call.opts)
                assert.is_nil(call.opts.penalty, "S121: the -10 applies (no penalty = false)")
                assert.are.same({ name = RELIC, guid = RELIC_GUID }, call.opts.relic, "the snapshot entry, by name")
                assert.are.equal("return to hand", call.opts.event_label)
                assert.are.same({}, near_calls, "S121: no ring search -- the husk is centred")
                assert.are.same({}, near_opts)
                assert.are.same({ 10, 1, 0 }, call.death_pos, "centered on the unit's previous position")
                assert.are.equal(
                    0,
                    call.relic_still_attached,
                    "the relic was already unequipped -- lose_relic_on_defeat is not left to find it by scan"
                )
                assert.are.same(
                    { "lose", "park:guid_" .. target },
                    order,
                    "the relic is lost BEFORE `_release_unit_model` parks the standee"
                )
                assert.is_true(call.still_listed, "and while the unit is still in State.units")
                assert.are.same(
                    { ITEM_GUID },
                    (function()
                        local out = {}
                        for _, mv in ipairs(hand_moves) do
                            table.insert(out, mv.guid)
                        end
                        return out
                    end)(),
                    "only the non-relic's card is walked to the hand zone"
                )
                assert.are.equal(0, count_in(State.players.player2.hand, RELIC), "a relic never reaches a hand")
            end
        )

        it("end to end (S121): the relic reaches the deck bottom, a husk is CENTRED, the owner loses 10", function()
            -- S121: July 2026 RB p17 "When a unit equipped with a relic is defeated (or removed from the
            -- battlefield for any other reason), remove its model from the battlefield and place a husk onto the
            -- battlefield, centered on the defeated unit's previous position. Return that relic card to the bottom
            -- of the relic deck, and the unit's owner loses 10 mastery." FAQ p19 DEMANIFEST: "... lose the 10
            -- mastery from that relic? A: Yes."
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })

            cast("Demanifest", { target })

            assert.are.equal(RELIC, State.relic_deck[#State.relic_deck], "the relic NAME is at the deck bottom")
            assert.are.same({ RELIC_GUID }, relic_returns, "its CARD is walked to the deck by the snapshot binding")
            assert.are.equal(1, husk_count(), "a husk is the claim point that conserves the pool")
            local husk
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same({ 10, 1, 0 }, husk.position, "centered on the unit's previous position")
            assert.are.equal(10, State.players.player2.mastery, "20 - 10: the owner loses 10 mastery")
            assert.are.equal(0, count_in(State.players.player2.hand, RELIC), "and not in the hand")
            assert.is_true(
                said_anything_about("to deck on carrier return to hand"),
                "the relic line names the event: " .. table.concat(said, " | ")
            )
        end)

        it("a keyed position reaches the husk as an array", function()
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } }, { position = { 10, 1, 0 } })
            State.units[target].position = { x = 7, y = 1, z = -4 }

            cast("Demanifest", { target })

            assert.are.equal(1, husk_count(), "PRECONDITION: a husk was spawned")
            local husk
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same({ 7, 1, -4 }, husk.position, "the keyed shape reached Endgame as an array (S121: centred)")
        end)

        it("🔴 with no husk-nudge helper, Demanifest's OWN normalisation hands over the array", function()
            -- `Endgame.free_husk_position_near` normalises its own input, so with
            -- it present the resolver's `Movement.xyz` is invisible. This is the
            -- arm where that line is the only normaliser.
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })
            State.units[target].position = { x = 7, y = 1, z = -4 }
            Endgame.free_husk_position_near = nil
            local got
            Combat.lose_relic_on_defeat = function(_uid, _unit, death_pos)
                got = death_pos
                return true
            end

            cast("Demanifest", { target })

            assert.are.same({ 7, 1, -4 }, got, "the keyed shape was normalised to an array by the resolver itself")
        end)

        it("🔴 an UNREADABLE position passes nil, so the live standee's position is read instead", function()
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })
            local standee_guid = State.units[target].guid
            State.units[target].position = nil
            _G.getObjectFromGUID = function(guid)
                if guid == standee_guid then
                    return {
                        getPosition = function()
                            return { 3, 1, 3 }
                        end,
                    }
                end
                return nil
            end

            cast("Demanifest", { target })

            assert.are.equal(1, husk_count(), "PRECONDITION: a husk was spawned")
            local husk
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same(
                { 3, 1, 3 },
                husk.position,
                "the standee (still on the table at call time) supplied the position -- `{}` would have skipped it"
            )
        end)

        it("🔴 an UNREADABLE position with no standee SAYS so, instead of spawning silently", function()
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })
            State.units[target].position = nil

            cast("Demanifest", { target })

            assert.is_true(
                said_anything_about("has no readable death position"),
                "the lost-position beacon fires: " .. table.concat(said, " | ")
            )
        end)

        it("S121: no ring search at all -- the husk is centred even when every ring point is off the board", function()
            -- S121: July 2026 RB p17 "When a unit equipped with a relic is defeated (or removed from the battlefield
            -- for any other reason), remove its model from the battlefield and place a husk onto the battlefield,
            -- centered on the defeated unit's previous position. Return that relic card to the bottom of the relic
            -- deck, and the unit's owner loses 10 mastery." FAQ p19 DEMANIFEST: "... lose the 10 mastery from that
            -- relic? A: Yes."
            local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })
            Config.BATTLEFIELD_BOUNDS = { min_x = 9.9, max_x = 10.1, min_z = -0.1, max_z = 0.1 }

            cast("Demanifest", { target })

            assert.is_false(said_anything_about("No free ground for a husk"), "no ring search was made")
            local husk
            for _, h in pairs(State.husks) do
                husk = h
            end
            assert.are.same({ 10, 1, 0 }, husk.position)
        end)

        it(
            "🔴 the vacating unit is not its own blocker, even on a base big enough to reach its 2-inch ring",
            function()
                local target = seed_target({ { name = RELIC, guid = RELIC_GUID } })
                local big = State.units[target].guid
                Bridge.get_base_radius = function(guid)
                    if guid == big then
                        return 2.0
                    end
                    return 0.75
                end
                -- CONTROL: without the opt, the same unit blocks its own 2-inch ring.
                assert.are.same(
                    { 10, 1, 3 },
                    Endgame.free_husk_position_near({ 10, 1, 0 }),
                    "PRECONDITION: a 2-inch base, counted, pushes the husk out to the 3-inch ring"
                )

                cast("Demanifest", { target })

                local husk
                for _, h in pairs(State.husks) do
                    husk = h
                end
                assert.are.same({ 10, 1, 0 }, husk.position, "S121: centred -- the vacated square, whatever the base")
            end
        )
    end)

    -- =========================================================
    -- R-S46-5: Decree's tail names ONE seat.
    -- =========================================================
    describe("R-S46-5: Decree of Valcaris returns the ally AND its refused kit to ONE seat", function()
        it("🔴 with the ally's owner differing from the caster, both land in the OWNER's hand", function()
            -- Unreachable in honest play: the resolver returns on
            -- `ally.owner ~= player_key`. Reached by flipping the owner INSIDE
            -- `Spells._snapshot_attachments`, which runs after that guard and
            -- before `local ally_owner = ally.owner` is read.
            seat_caster()
            local ally = make_unit("s46_ally", "player1", {
                position = { 10, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.units[ally].card_guid = "s46_ally_card"
            equip_all(ally, {
                { name = ITEM, guid = ITEM_GUID },
                { name = SECOND, guid = SECOND_GUID },
            })
            State.players.player2.hand = {}
            local real_snapshot = Spells._snapshot_attachments
            local flipped = false
            Spells._snapshot_attachments = function(unit)
                local out = real_snapshot(unit)
                if unit == State.units[ally] then
                    unit.owner = "player2"
                    flipped = true
                end
                return out
            end

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })
            Spells._snapshot_attachments = real_snapshot

            assert.is_true(flipped, "PRECONDITION: the owner was flipped past the guard")
            assert.is_string(find_deployed(ONE_SLOT_CARD), "PRECONDITION: the replacement was deployed")
            assert.are.same(
                { ALLY_CARD, SECOND },
                State.players.player2.hand,
                "the ally's card AND its refused item are in ONE hand -- the owner's"
            )
            assert.are.equal(0, count_in(State.players.player1.hand, ALLY_CARD), "not split across two seats")
            assert.are.equal(2, #hand_moves, "the ally's card AND the refused item's card were walked")
            assert.are.same(
                { "player2", "s46_ally_card" },
                { hand_moves[1].pk, hand_moves[1].guid },
                "the ally's card to the owner's hand zone"
            )
            assert.are.same(
                { "player2", SECOND_GUID },
                { hand_moves[2].pk, hand_moves[2].guid },
                "and the refused item's card to the SAME seat"
            )
        end)
    end)

    -- =========================================================
    -- R-S46-6: `_reequip_snapshot`'s third outcome is not a refusal.
    -- =========================================================
    describe("R-S46-6: an equip that answers true with a foreign tail", function()
        it("leaves the item EQUIPPED, in neither list, and skips only the dock move", function()
            local receiver = make_unit("s46_receiver", "player1", {
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            -- An EQUIP_EXTRAS-style side effect: something the equip itself set
            -- off appends a second name, so the tail is no longer ours.
            Events.on("on_item_equipped", function(data)
                if data.item_name == ITEM and State.units[data.unit_id] then
                    table.insert(State.units[data.unit_id].attachments, TAG)
                end
            end, { source_id = "s46_tail_appender" })

            local refused, equipped = Spells._reequip_snapshot(receiver, { { name = ITEM, guid = ITEM_GUID } })

            assert.are.same({}, refused, "NOT a refusal: the registry appended, the item is on the unit")
            assert.are.same({}, equipped, "and not reported as cleanly equipped either -- the tail is foreign")
            assert.are.same({ ITEM, TAG }, State.units[receiver].attachments, "the item IS logically on the unit")
            assert.are.equal(
                ITEM_GUID,
                EffectRegistry.attachment_guid(State.units[receiver], 1),
                "with its binding, carried by the equip itself"
            )
            assert.are.same({}, dock_moves, "only the dock move is skipped")
        end)
    end)

    -- =========================================================
    -- R-S46-2: a Decree replacement enters play exhausted.
    -- =========================================================
    describe("R-S46-2 / S121: the Decree replacement enters play REFRESHED", function()
        it("exhausted == false, and its claimed standee's plate is CLEARED", function()
            -- S121: July 2026 RB p10 "Units enter play refreshed." (no summon text here says "exhausted")
            seat_caster()
            local ally = make_unit("s46_ally", "player1", { position = { 10, 1, 0 } })
            local STANDEE = "s46_repl_standee"
            local standee_obj = { guid = STANDEE }
            _G.getObjectFromGUID = function(guid)
                if guid == STANDEE then
                    return standee_obj
                end
                return nil
            end
            Bridge.claim_standee_for_card = function(_card, _owner, _pos, cb)
                cb(true, STANDEE)
            end
            local plate_calls = {}
            HudCompat.set_activated = function(obj, flag)
                table.insert(plate_calls, { obj = obj, flag = flag })
            end

            cast("Decree of Valcaris", { ally, ONE_SLOT_CARD }, { ONE_SLOT_CARD })

            local new_id = find_deployed(ONE_SLOT_CARD)
            assert.is_string(new_id, "PRECONDITION: the replacement was deployed")
            assert.are.equal(STANDEE, State.units[new_id].guid, "PRECONDITION: and bound to the claimed standee")
            assert.is_false(State.units[new_id].exhausted, "RB p10: units enter play refreshed")
            local last
            for _, c in ipairs(plate_calls) do
                if c.obj == standee_obj then
                    last = c
                end
            end
            assert.is_table(last, "HudCompat.set_activated was called for the replacement's standee")
            assert.is_false(last.flag, "and it says READY, matching the engine flag")
        end)
    end)
end)
