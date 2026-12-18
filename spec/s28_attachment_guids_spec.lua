require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge") -- Spells._deploy_unit delegates to Bridge._map_card_stats
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("terrain")
require("phases") -- barter / call_to_arms go through Phases.shuffle_deck_if_synced,
-- and, since S39 / CA-41, Phases.mirror_deck_equip / mirror_deck_unequip too
-- (both take their headless arm here -- this file registers no deck object).

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- =========================================================
-- S28 B1 — the physical card must follow the attachment.
--
-- `unit.attachments` holds bare NAMES; `unit.attachment_guids` is the dense
-- parallel list that says WHICH CARD OBJECT each name is. Every path that
-- moves an attachment from one unit to another has to carry that binding, or
-- the card is stranded under a unit card that has since flown somewhere else
-- and no later code can find it again (the Bridge's name-and-position scan is
-- the only fallback, and it is ambiguous by construction).
--
-- Two defects are covered here:
--   #11 EffectRegistry.transfer_attachments' slot-full fallback pushed the
--       NAME into the discard list and dropped `moved_guid` on the floor, so
--       the card object never moved at all.
--   #12 decree_of_valcaris and deadly_bargain snapshot the ally's attachments
--       by NAME, unequip, and re-equip two-arg onto the replacement — which
--       destroys the binding AND leaves each card parked at the dead unit's
--       dock.
--
-- G9 (docs/architecture/engine_contracts.md): `attachment_guids` must stay
-- DENSE and index-aligned with `attachments`, "" meaning unbound. A HOLE
-- silently truncates on the JSON round trip and changes who wins the game
-- (endgame.lua counts relic dominance with ipairs(unit.attachments)). Every
-- test below that touches a list asserts both properties.
-- =========================================================

describe("S28 B1 attachment GUID hand-off", function()
    ---Every Bridge.move_card_to_attachment_slot call, in order.
    local docks
    ---Every Bridge.move_attachment_card_to_discard call, in order.
    local discards

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()

        docks = {}
        discards = {}

        -- Bridge is snapshot/restored by _tts_mock, so overwriting members
        -- here cannot leak into another test.
        Bridge.move_card_to_attachment_slot = function(unit_id, card_guid, slot_index)
            table.insert(docks, { unit_id = unit_id, guid = card_guid, slot_index = slot_index })
        end
        Bridge.move_attachment_card_to_discard = function(player_key, card_name, anchor_pos, card_guid)
            table.insert(discards, {
                player_key = player_key,
                card_name = card_name,
                anchor_pos = anchor_pos,
                card_guid = card_guid,
            })
            return true
        end
        -- The summon primitives. Both resolve SYNCHRONOUSLY here because both
        -- resolvers under test deploy with card_source = "hand", and the hand
        -- path is documented synchronous (Bridge.take_card_to_deployed_area).
        Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
            if cb then
                cb(true, "standee_summoned")
            end
        end
        Bridge.take_card_to_deployed_area = function(_player_key, _card_name, _source, cb)
            if cb then
                cb(true, "card_summoned")
            end
        end
        Bridge.return_standee_to_origin = function() end
        Bridge.move_card_to_hand = function() end
        Bridge.move_card_to_banish = function() end
        Bridge.move_card_to_discard = function() end
    end)

    ---Build a unit from a REAL CARD_DB entry.
    ---
    ---🔴 Deliberately NOT an invented fixture. CARD_DB nests its statline under
    ---`card.stats` and this repo has shipped bugs behind flat hand-written
    ---stubs; `Bridge._map_card_stats` is the one canonical mapper, so the unit
    ---this produces has the shape the engine actually sees in a game.
    ---@param unit_id string
    ---@param owner string
    ---@param card_name string must exist in CARD_DB
    ---@param position table|nil
    ---@return string unit_id
    local function unit_from_card(unit_id, owner, card_name, position)
        local card = CARD_DB[card_name]
        assert.is_table(card) -- fixture guard: a typo here must not read as "no skills"
        local skills = {}
        for _, s in ipairs(card.skills or {}) do
            table.insert(skills, { name = s.name, level = s.level or 1 })
        end
        local stats = Bridge._map_card_stats(card)
        State.add_test_unit({
            unit_id = unit_id,
            owner = owner,
            card_name = card_name,
            position = position or { 3, 1, 3 },
            max_health = stats.hp,
            stats = stats,
            skills = skills,
        })
        State.units[unit_id].card_guid = "card_" .. unit_id
        EffectRegistry.register_unit_skills(unit_id)
        return unit_id
    end

    ---The unit deployed by the resolver under test: the only unit carrying
    ---`card_name` that is not one of `exclude`.
    ---@param card_name string
    ---@param exclude table<string, boolean>|nil
    ---@return string|nil
    local function find_deployed(card_name, exclude)
        exclude = exclude or {}
        for uid, u in pairs(State.units) do
            if u.card_name == card_name and not exclude[uid] then
                return uid
            end
        end
        return nil
    end

    ---G9: the GUID list must be dense, same length as the name list, every
    ---entry a string ("" = unbound). Asserts on the RAW field, not through
    ---EffectRegistry.attachment_guid, because the accessor hides holes.
    ---@param unit_id string
    local function assert_dense(unit_id)
        local unit = State.units[unit_id]
        assert.is_table(unit)
        local names = unit.attachments or {}
        local guids = unit.attachment_guids
        if guids == nil then
            return -- a unit that never saw a bound equip legitimately has none
        end
        assert.equals(#names, #guids)
        local counted = 0
        for k, v in pairs(guids) do
            counted = counted + 1
            assert.equals("number", type(k))
            assert.equals("string", type(v))
        end
        assert.equals(#names, counted) -- no hole, no stray key
    end

    ---Raw GUID list as a plain array, for equality assertions.
    ---@param unit_id string
    ---@return string[]
    local function guid_list(unit_id)
        local out = {}
        for i, g in ipairs(State.units[unit_id].attachment_guids or {}) do
            out[i] = g
        end
        return out
    end

    -- =========================================================
    -- #11 — transfer_attachments' slot-full fallback
    -- =========================================================

    describe("transfer_attachments discard fallback", function()
        it("hands the bound card GUID to the Bridge when the receiving slot is full", function()
            -- Disgraced Kinship has no Man-at-Arms, so exactly one item slot.
            local src = unit_from_card("tx_src", "player1", "Disgraced Kinship")
            local dst = unit_from_card("tx_dst", "player1", "Disgraced Kinship", { 6, 1, 6 })
            assert.is_true(EffectRegistry.equip_attachment(src, "Scout's Boots", "boots_guid"))
            assert.is_true(EffectRegistry.equip_attachment(dst, "Amulet of Vigor", "amulet_guid"))

            local transferred = EffectRegistry.transfer_attachments(src, dst)

            assert.equals(0, #transferred) -- the equip was refused: slot full
            -- Logical half (unchanged behaviour)
            assert.equals(1, #State.players.player1.discard)
            assert.equals("Scout's Boots", State.players.player1.discard[1])
            -- Physical half — the defect
            assert.equals(1, #discards)
            assert.equals("player1", discards[1].player_key)
            assert.equals("Scout's Boots", discards[1].card_name)
            assert.equals("boots_guid", discards[1].card_guid)
        end)

        it("does not call the Bridge for an UNBOUND attachment, and still discards it logically", function()
            local src = unit_from_card("tu_src", "player1", "Disgraced Kinship")
            local dst = unit_from_card("tu_dst", "player1", "Disgraced Kinship", { 6, 1, 6 })
            EffectRegistry.equip_attachment(src, "Scout's Boots") -- two-arg: unbound
            EffectRegistry.equip_attachment(dst, "Amulet of Vigor", "amulet_guid")

            EffectRegistry.transfer_attachments(src, dst)

            assert.equals(1, #State.players.player1.discard)
            assert.equals("Scout's Boots", State.players.player1.discard[1])
            -- No GUID means no card to move; the Bridge would need an anchor
            -- and there is none here, so the call is skipped rather than made
            -- with two nils.
            assert.equals(0, #discards)
        end)

        it("keeps both units' GUID lists dense and index-aligned across a partial transfer", function()
            -- Astaris Battlemaster carries Man-at-Arms => two item slots.
            local src = unit_from_card("td_src", "player1", "Astaris Battlemaster")
            local dst = unit_from_card("td_dst", "player1", "Disgraced Kinship", { 6, 1, 6 })
            EffectRegistry.equip_attachment(src, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(src, "Amulet of Vigor", "amulet_guid")

            local transferred = EffectRegistry.transfer_attachments(src, dst)

            assert.equals(1, #transferred) -- first fits, second overflows
            assert.equals(0, #State.units[src].attachments)
            assert_dense(src)
            assert.equals(1, #State.units[dst].attachments)
            assert.same({ "boots_guid" }, guid_list(dst))
            assert_dense(dst)
            -- The overflowed card is the one that went to the Bridge.
            assert.equals(1, #discards)
            assert.equals("amulet_guid", discards[1].card_guid)
        end)

        it("carries a mixed bound/unbound pair across without opening a hole", function()
            local src = unit_from_card("tm_src", "player1", "Astaris Battlemaster")
            local dst = unit_from_card("tm_dst", "player1", "Astaris Battlemaster", { 6, 1, 6 })
            EffectRegistry.equip_attachment(src, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(src, "Amulet of Vigor") -- unbound

            local transferred = EffectRegistry.transfer_attachments(src, dst)

            assert.equals(2, #transferred)
            assert.same({ "Scout's Boots", "Amulet of Vigor" }, State.units[dst].attachments)
            assert.same({ "boots_guid", "" }, guid_list(dst))
            assert_dense(dst)
            assert.equals(0, #discards) -- nothing overflowed
        end)
    end)

    -- =========================================================
    -- #12 — Decree of Valcaris
    -- =========================================================

    describe("Decree of Valcaris", function()
        it("carries both bindings onto the replacement and re-docks each card at its own slot", function()
            local ally = unit_from_card("dv_ally", "player1", "Astaris Battlemaster", { 4, 1, 4 })
            EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(ally, "Amulet of Vigor", "amulet_guid")
            table.insert(State.players.player1.hand, "Astaris Battlemaster")

            Spells._resolvers["decree_of_valcaris"](nil, { ally, "Astaris Battlemaster" }, "player1")

            assert.is_nil(State.units[ally])
            local new_id = find_deployed("Astaris Battlemaster")
            assert.is_string(new_id)
            assert.same({ "Scout's Boots", "Amulet of Vigor" }, State.units[new_id].attachments)
            assert.same({ "boots_guid", "amulet_guid" }, guid_list(new_id))
            assert_dense(new_id)

            -- Both physical cards follow, each to ITS OWN dock index. Two
            -- cards sent to the same slot land coincident and unlocked, which
            -- is exactly what TTS auto-groups into a Deck (losing both GUIDs).
            assert.equals(2, #docks)
            assert.same({ unit_id = new_id, guid = "boots_guid", slot_index = 1 }, docks[1])
            assert.same({ unit_id = new_id, guid = "amulet_guid", slot_index = 2 }, docks[2])
        end)

        it("does not bind or dock an attachment the replacement REFUSED", function()
            -- Elite Man-at-Arms (2 slots) -> basic Disgraced Kinship (1 slot).
            local ally = unit_from_card("dvr_ally", "player1", "Astaris Battlemaster", { 4, 1, 4 })
            EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(ally, "Amulet of Vigor", "amulet_guid")
            table.insert(State.players.player1.hand, "Disgraced Kinship")

            Spells._resolvers["decree_of_valcaris"](nil, { ally, "Disgraced Kinship" }, "player1")

            local new_id = find_deployed("Disgraced Kinship")
            assert.is_string(new_id)
            assert.same({ "Scout's Boots" }, State.units[new_id].attachments)
            -- The refused card's GUID must NOT be stapled onto slot 1.
            assert.same({ "boots_guid" }, guid_list(new_id))
            assert_dense(new_id)
            assert.equals(1, #docks)
            assert.same({ unit_id = new_id, guid = "boots_guid", slot_index = 1 }, docks[1])
        end)

        it("keeps the list dense when one carried attachment is unbound", function()
            local ally = unit_from_card("dvu_ally", "player1", "Astaris Battlemaster", { 4, 1, 4 })
            EffectRegistry.equip_attachment(ally, "Scout's Boots") -- unbound
            EffectRegistry.equip_attachment(ally, "Amulet of Vigor", "amulet_guid")
            table.insert(State.players.player1.hand, "Astaris Battlemaster")

            Spells._resolvers["decree_of_valcaris"](nil, { ally, "Astaris Battlemaster" }, "player1")

            local new_id = find_deployed("Astaris Battlemaster")
            assert.is_string(new_id)
            assert.same({ "", "amulet_guid" }, guid_list(new_id))
            assert_dense(new_id)
            -- Only the bound one has a card to move.
            assert.equals(1, #docks)
            assert.same({ unit_id = new_id, guid = "amulet_guid", slot_index = 2 }, docks[1])
        end)
    end)

    -- =========================================================
    -- #12 — Deadly Bargain
    -- =========================================================

    describe("Deadly Bargain", function()
        it("carries the binding onto the Spirit and re-docks the card", function()
            local ally = unit_from_card("db_ally", "player1", "Astaris Battlemaster", { 4, 1, 4 })
            EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid")
            table.insert(State.players.player1.hand, "Tragedy of Greed")
            -- S266 (owner ruling 2026-12-18): the Spirit is played, so it costs its echo.
            State.players.player1.echo = CARD_DB["Tragedy of Greed"].echo_cost

            Spells._resolvers["deadly_bargain"](nil, { ally, nil, "Tragedy of Greed" }, "player1")

            assert.is_nil(State.units[ally])
            local spirit = find_deployed("Tragedy of Greed")
            assert.is_string(spirit)
            assert.same({ "Scout's Boots" }, State.units[spirit].attachments)
            assert.same({ "boots_guid" }, guid_list(spirit))
            assert_dense(spirit)
            assert.equals(1, #docks)
            assert.same({ unit_id = spirit, guid = "boots_guid", slot_index = 1 }, docks[1])
        end)

        it("does not dock anything when no Spirit is deployed", function()
            local ally = unit_from_card("db2_ally", "player1", "Astaris Battlemaster", { 4, 1, 4 })
            EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid")

            Spells._resolvers["deadly_bargain"](nil, { ally }, "player1")

            assert.is_nil(State.units[ally])
            assert.equals(0, #docks)
        end)
    end)

    -- =========================================================
    -- ⚠️ THIS BLOCK USED TO PIN A DEFERRAL, AND S39 CLOSED IT (CA-41).
    --
    -- It read "deck-sourced equips stay unbound (deferred)", on the premise
    -- that a card being pulled out of the DECK has no free object and therefore
    -- no GUID to carry, and that no primitive took one from a deck straight to
    -- a dock. `Bridge.take_deck_card_to_attachment_slot` is that primitive now,
    -- and both resolvers bind through `Phases.mirror_deck_equip`.
    --
    -- 🔴 THE TESTS DID NOT GO RED WHEN THAT LANDED, AND THAT IS THE POINT OF
    -- REWRITING THEM RATHER THAN DELETING THEM. This file has no physical deck
    -- fixture, so `Bridge._resolve_deck` answers nil and the mirror takes its
    -- HEADLESS arm — which binds nothing, exactly as the deferral used to.
    -- Identical assertions, completely different reason: the old ones were
    -- measuring a missing feature, these measure a live contract. Left in place
    -- and re-worded so the file cannot go on asserting a world that is gone.
    --
    -- The binding itself is asserted where a deck actually exists:
    -- spec/s37_deck_mirror_spec.lua's S39 blocks.
    -- =========================================================

    describe("deck-sourced equips bind NOTHING when there is no physical deck (the headless arm)", function()
        it("Barter equips the found item, and docks nothing, with no deck object", function()
            local ally = unit_from_card("bt_ally", "player1", "Disgraced Kinship")
            State.players.player1.deck = { "Scout's Boots", "Disgraced Kinship" }
            -- S130: Barter equips only "If you do" return an item (card text);
            -- the ally returns its own ELITE Feral Gauntlets.
            EffectRegistry.equip_attachment(ally, "Feral Gauntlets", nil, { reason = "transfer" })

            Spells._resolvers["barter"](nil, { "Scout's Boots", ally .. "|Feral Gauntlets", ally }, "player1")

            assert.same({ "Scout's Boots" }, State.units[ally].attachments)
            assert.is_nil(
                EffectRegistry.attachment_guid(ally, 1),
                "headless: there is no card to bind, and refusing the equip instead would turn "
                    .. "Barter into a no-op that still charges its echo"
            )
            assert.equals(0, #docks)
        end)

        it("Call to Arms equips the revealed item, and docks nothing, with no deck object", function()
            local ally = unit_from_card("cta_ally", "player1", "Disgraced Kinship")
            State.players.player1.deck = { "Disgraced Kinship", "Scout's Boots" }

            Spells._resolvers["call_to_arms"](nil, { "play", ally }, "player1")

            assert.same({ "Scout's Boots" }, State.units[ally].attachments)
            assert.is_nil(EffectRegistry.attachment_guid(ally, 1))
            assert.equals(0, #docks)
        end)
    end)
end)
