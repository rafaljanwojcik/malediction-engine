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
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution") -- Spells.play_spell pushes onto ResolutionStack
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("phases")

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
-- S28 B2 (#13) — mid-list attachment reflow, and the unfiled Shatter bug.
--
-- The dock a physical attachment card sits at is derived from its POSITION in
-- `unit.attachments`: Bridge.move_card_to_attachment_slot lands slot N at
-- `RELIC_ATTACH_Z_OFFSET - (N-1) * DOCK_PITCH` toward the owner's table edge (S99: inward).
-- `EffectRegistry.unequip_attachment` compacts `attachments` and the parallel
-- `attachment_guids` together, so after a MID-LIST removal every survivor's
-- index moved and no survivor's CARD did — the third item still sits at the
-- third dock while the engine believes it is the second.
--
-- Two things are pinned here:
--   1. EffectRegistry.reflow_attachment_cards(unit_id) re-docks what REMAINS
--      at the slot its current index implies, and is an EXPLICIT call — never
--      a hook inside unequip_attachment. Its callers strip several attachments
--      in a row and settle the physical layer once, at the end
--      (Phases._deploy_swap_execute, its rollback, and decree_of_valcaris /
--      deadly_bargain via Spells._reequip_snapshot); a hook would fire an extra
--      60-frame unlock window on the same cards for every removal, which is
--      the TTS auto-group-into-a-Deck hazard those sites were engineered
--      around (see the S27 C1 block comment at phases.lua ~6062).
--      ⚠️ S28 B3: this list first shipped naming EffectRegistry.transfer_
--      attachments as a fourth such site. It is not one — its success path
--      docks nothing at all, so there is no batched move there to protect. The
--      no-hook argument still holds for it for a different reason (a hook would
--      reflow the source unit once per removal as it is stripped to empty).
--   2. Shatter (`_resolvers["shatter"]`) unequipped an item and moved NO card
--      at all. Its target SURVIVES, so combat.lua's defeat sweep — the only
--      thing that normally collects orphaned attachment cards — never runs,
--      and the shattered item's card sat under the unit forever.
--
-- G9 (docs/architecture/engine_contracts.md): `attachment_guids` stays DENSE
-- and index-aligned with `attachments`, "" meaning unbound. Asserted on the
-- RAW field wherever a list is touched, because the accessor hides holes.
--
-- ⚠️ WHAT THIS FILE CANNOT REACH. `spec/tts_mock.lua` runs `Wait.frames`
-- INLINE, so the 60-frame unlock window between a card's setLock(false) and
-- its setLock(true) has zero width here. The auto-group hazard is therefore
-- structurally unreachable from busted and no test below pretends otherwise;
-- it needs an in-TTS scenario. Same reason `s27.attachment_guids_survive_json
-- _round_trip` exists as an in-TTS test rather than a busted one.
-- =========================================================

describe("S28 B2 attachment card reflow", function()
    ---Every Bridge.move_card_to_attachment_slot call, in order.
    local docks
    ---Every Bridge.move_attachment_card_to_discard call, in order.
    local discards
    ---Both of the above interleaved, so ORDER between the two can be asserted.
    local calls
    ---The un-stubbed Bridge dock primitive, for the tests that need the real
    ---guard rather than a recorder.
    local real_dock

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
        calls = {}

        real_dock = Bridge.move_card_to_attachment_slot

        -- Bridge is snapshot/restored by _tts_mock, so overwriting members
        -- here cannot leak into another test.
        Bridge.move_card_to_attachment_slot = function(unit_id, card_guid, slot_index)
            local rec = { unit_id = unit_id, guid = card_guid, slot_index = slot_index }
            table.insert(docks, rec)
            table.insert(calls, { kind = "dock", rec = rec })
        end
        Bridge.move_attachment_card_to_discard = function(player_key, card_name, anchor_pos, card_guid)
            local rec = {
                player_key = player_key,
                card_name = card_name,
                anchor_pos = anchor_pos,
                card_guid = card_guid,
            }
            table.insert(discards, rec)
            table.insert(calls, { kind = "discard", rec = rec })
            return true
        end
    end)

    ---Build a unit from a REAL CARD_DB entry.
    ---
    ---🔴 Deliberately NOT an invented fixture. CARD_DB nests its statline under
    ---`card.stats` and this repo has shipped bugs behind flat hand-written
    ---stubs; `Bridge._map_card_stats` is the one canonical mapper.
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

    ---G9: dense, same length as the name list, every entry a string.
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

    ---Set up an activation so Spells.play_spell validates.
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

    ---@param player_key string
    ---@param card_name string
    local function give_spell(player_key, card_name)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = 10
    end

    -- =========================================================
    -- EffectRegistry.reflow_attachment_cards
    -- =========================================================

    describe("reflow_attachment_cards", function()
        it("re-docks each survivor at the slot its NEW index implies after a mid-list removal", function()
            -- Astaris Battlemaster carries Man-at-Arms => two item slots, plus
            -- the one relic slot every unit has. Three attachments, three docks.
            local uid = unit_from_card("rf_mid", "player1", "Astaris Battlemaster")
            assert.is_true(EffectRegistry.equip_attachment(uid, "Scout's Boots", "boots_guid"))
            assert.is_true(EffectRegistry.equip_attachment(uid, "Amulet of Vigor", "amulet_guid"))
            assert.is_true(EffectRegistry.equip_attachment(uid, "Ring of Time", "ring_guid"))
            assert.same({ "Scout's Boots", "Amulet of Vigor", "Ring of Time" }, State.units[uid].attachments)

            -- MID-LIST: the second of three comes off, so the Ring slides from
            -- index 3 to index 2 and its card must follow.
            assert.is_true(EffectRegistry.unequip_attachment(uid, "Amulet of Vigor"))
            assert.equals(0, #docks) -- the removal itself docks nothing (see the hook regression below)

            local moved = EffectRegistry.reflow_attachment_cards(uid)

            assert.equals(2, moved)
            assert.equals(2, #docks)
            assert.same({ unit_id = uid, guid = "boots_guid", slot_index = 1 }, docks[1])
            -- 🔴 THE DEFECT. Without the reflow the Ring's card stays at the
            -- dock index 3 implies while the engine has it at index 2.
            assert.same({ unit_id = uid, guid = "ring_guid", slot_index = 2 }, docks[2])
        end)

        it("does not disturb the lists it reads (G9 dense and index-aligned)", function()
            local uid = unit_from_card("rf_dense", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(uid, "Amulet of Vigor", "amulet_guid")
            EffectRegistry.unequip_attachment(uid, "Scout's Boots")

            EffectRegistry.reflow_attachment_cards(uid)

            assert.same({ "Amulet of Vigor" }, State.units[uid].attachments)
            assert.same({ "amulet_guid" }, guid_list(uid))
            assert_dense(uid)
        end)

        it("skips the unbound sentinel and still docks bound entries at their own index", function()
            local uid = unit_from_card("rf_mixed", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots") -- two-arg: unbound
            EffectRegistry.equip_attachment(uid, "Amulet of Vigor", "amulet_guid")
            assert.same({ "", "amulet_guid" }, guid_list(uid))

            local moved = EffectRegistry.reflow_attachment_cards(uid)

            assert.equals(1, moved)
            assert.equals(1, #docks)
            -- Index 2, NOT "the first card we could move". The unbound entry
            -- still occupies slot 1 and the bound one is genuinely second.
            assert.same({ unit_id = uid, guid = "amulet_guid", slot_index = 2 }, docks[1])
        end)

        it("is a no-op for a unit with no attachments", function()
            local uid = unit_from_card("rf_empty", "player1", "Astaris Battlemaster")
            State.units[uid].attachments = nil

            assert.equals(0, EffectRegistry.reflow_attachment_cards(uid))
            assert.equals(0, #docks)

            State.units[uid].attachments = {}
            assert.equals(0, EffectRegistry.reflow_attachment_cards(uid))
            assert.equals(0, #docks)
        end)

        it("is a no-op for a legacy unit that has no attachment_guids at all", function()
            local uid = unit_from_card("rf_legacy", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots") -- two-arg only
            EffectRegistry.equip_attachment(uid, "Amulet of Vigor")
            assert.is_nil(State.units[uid].attachment_guids)

            assert.equals(0, EffectRegistry.reflow_attachment_cards(uid))
            assert.equals(0, #docks)
            assert.is_nil(State.units[uid].attachment_guids) -- must not materialise one
        end)

        it("is a no-op for an unknown unit id", function()
            assert.equals(0, EffectRegistry.reflow_attachment_cards("no_such_unit"))
            assert.equals(0, EffectRegistry.reflow_attachment_cards(nil))
            assert.equals(0, #docks)
        end)

        it("does not error when a bound GUID resolves to no object", function()
            local uid = unit_from_card("rf_ghost", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots", "ghost_guid")

            -- The REAL Bridge primitive, not the recorder: what is under test
            -- is that the registry hands a dead GUID over without faulting.
            -- The no-op itself belongs to the Bridge (it returns the moment
            -- getObjectFromGUID answers nil) and is pinned in spec/bridge_spec.
            Bridge.move_card_to_attachment_slot = real_dock
            local prev = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "ghost_guid" then
                    return nil
                end
                return prev(g)
            end

            local ok, err = pcall(EffectRegistry.reflow_attachment_cards, uid)
            assert.is_true(ok, tostring(err))
        end)

        it("is a no-op when the Bridge is unavailable", function()
            local uid = unit_from_card("rf_nobridge", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots", "boots_guid")
            Bridge.move_card_to_attachment_slot = nil

            assert.equals(0, EffectRegistry.reflow_attachment_cards(uid))
        end)
    end)

    -- =========================================================
    -- 🔴 The reflow must NOT become a hook.
    -- =========================================================

    describe("unequip_attachment", function()
        it("still moves no card of its own — the reflow is an explicit call, never a hook", function()
            -- If someone "helpfully" calls reflow_attachment_cards from inside
            -- unequip_attachment, the four batching call sites named at the top
            -- of this file each gain an extra 60-frame unlock window per
            -- removal, on cards they are about to move themselves. This test is
            -- the tripwire for that change.
            local uid = unit_from_card("hook_probe", "player1", "Astaris Battlemaster")
            EffectRegistry.equip_attachment(uid, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(uid, "Amulet of Vigor", "amulet_guid")

            assert.is_true(EffectRegistry.unequip_attachment(uid, "Scout's Boots"))

            assert.equals(0, #docks)
            assert.equals(0, #discards)
            assert.same({ "amulet_guid" }, guid_list(uid))
        end)

        it("moves no card when the deploy-swap shape removes from both sides", function()
            -- Phases._deploy_swap_execute unequips BOTH units before either
            -- equip lands. A reflow fired from inside the removal would run
            -- against a mid-transaction list and dock cards the swap's own
            -- move loop re-docks moments later.
            local a = unit_from_card("swap_a", "player1", "Astaris Battlemaster")
            local b = unit_from_card("swap_b", "player1", "Astaris Battlemaster", { 6, 1, 6 })
            EffectRegistry.equip_attachment(a, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(b, "Amulet of Vigor", "amulet_guid")

            EffectRegistry.unequip_attachment(a, "Scout's Boots")
            EffectRegistry.unequip_attachment(b, "Amulet of Vigor")

            assert.equals(0, #docks)
        end)
    end)

    -- =========================================================
    -- Shatter — the unfiled bug: the shattered card never moved.
    -- =========================================================

    describe("Shatter", function()
        ---Cast Shatter from a freshly-activated player1 caster.
        ---@param victim_id string
        ---@param item_name string
        local function cast_shatter(victim_id, item_name)
            local caster = unit_from_card("sh_caster", "player1", "Astaris Battlemaster", { 0, 1, 0 })
            activate_unit(caster)
            give_spell("player1", "Shatter")
            Spells.play_spell("player1", "Shatter", { victim_id, item_name })
        end

        it("sends the shattered card to the discard AND reflows the survivors, in that order", function()
            local victim = unit_from_card("sh_mid", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            assert.is_true(EffectRegistry.equip_attachment(victim, "Scout's Boots", "boots_guid"))
            assert.is_true(EffectRegistry.equip_attachment(victim, "Amulet of Vigor", "amulet_guid"))
            assert.is_true(EffectRegistry.equip_attachment(victim, "Ring of Time", "ring_guid"))

            cast_shatter(victim, "Scout's Boots")

            -- Precondition: 14 HP, so 2 spell damage cannot defeat it. If this
            -- ever fails the whole test is measuring the defeat path instead.
            assert.is_not_nil(State.units[victim])
            assert.same({ "Amulet of Vigor", "Ring of Time" }, State.units[victim].attachments)

            -- Half one: the shattered card leaves the dock.
            assert.equals(1, #discards)
            assert.equals("player2", discards[1].player_key)
            assert.equals("Scout's Boots", discards[1].card_name)
            assert.equals("boots_guid", discards[1].card_guid)

            -- Half two: the survivors slide up.
            assert.equals(2, #docks)
            assert.same({ unit_id = victim, guid = "amulet_guid", slot_index = 1 }, docks[1])
            assert.same({ unit_id = victim, guid = "ring_guid", slot_index = 2 }, docks[2])

            -- 🔴 ORDER. reflow_attachment_cards' stated precondition is that the
            -- removed card has already left the docks; reflowing first slides a
            -- survivor on top of a card that is still parked there.
            assert.equals("discard", calls[1].kind)
            assert.equals("dock", calls[2].kind)
            assert.equals("dock", calls[3].kind)

            assert_dense(victim)
            assert.same({ "amulet_guid", "ring_guid" }, guid_list(victim))
        end)

        it("moves the card and reflows nothing when the victim carried one attachment", function()
            local victim = unit_from_card("sh_one", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            EffectRegistry.equip_attachment(victim, "Scout's Boots", "boots_guid")

            cast_shatter(victim, "Scout's Boots")

            assert.equals(0, #State.units[victim].attachments)
            assert.equals(1, #discards)
            assert.equals("boots_guid", discards[1].card_guid)
            assert.equals(0, #docks) -- nothing survives, nothing to slide
            assert_dense(victim)
        end)

        it("still puts the item in the owner's discard list (logical half unchanged)", function()
            local victim = unit_from_card("sh_log", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            EffectRegistry.equip_attachment(victim, "Scout's Boots", "boots_guid")

            cast_shatter(victim, "Scout's Boots")

            local found = false
            for _, c in ipairs(State.players.player2.discard) do
                if c == "Scout's Boots" then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("hands the Bridge an anchor so an UNBOUND item can still be found by the scan", function()
            local victim = unit_from_card("sh_unbound", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            EffectRegistry.equip_attachment(victim, "Scout's Boots") -- two-arg: unbound

            -- 🔴 THE ANCHOR MUST BE THE UNIT CARD'S POSITION, NOT THE UNIT'S.
            -- An earlier cut of this test asserted only `is_not_nil`, which
            -- CANNOT FAIL for any live unit: spec/tts_mock.lua returns an
            -- object for every GUID and `unit_from_card` always sets
            -- `card_guid`, so every WRONG non-nil anchor survived it too
            -- (S28 Stage B review). Give the card a position that is nothing
            -- like the unit's and assert on the value.
            local prev_gofg = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "card_" .. victim then
                    return {
                        getPosition = function()
                            return { x = -7.25, y = 0.96, z = 19.5 }
                        end,
                    }
                end
                return prev_gofg(g)
            end

            cast_shatter(victim, "Scout's Boots")

            _G.getObjectFromGUID = prev_gofg

            -- No GUID to give, so the Bridge's name-and-position scan is the
            -- only route left — and it REQUIRES an anchor. Unlike
            -- transfer_attachments (S28 B1), an honest anchor exists here: the
            -- victim survives and its unit card is still exactly where every
            -- dock is measured from.
            assert.equals(1, #discards)
            assert.is_nil(discards[1].card_guid)
            local anchor = discards[1].anchor_pos
            assert.is_not_nil(anchor)
            local ax = anchor.x or anchor[1]
            local az = anchor.z or anchor[3]
            assert.equals(-7.25, ax)
            assert.equals(19.5, az)
            -- and specifically NOT the unit's own position, the obvious wrong
            -- answer that `is_not_nil` used to admit.
            assert.is_false(ax == 10 and az == 10)
        end)

        it("does NOT reflow when the Bridge could not find the shattered card", function()
            -- reflow_attachment_cards' precondition is that the removed card
            -- has already left the docks. A false from the Bridge means it is
            -- still parked, so sliding a survivor onto its slot would land two
            -- unlocked Cards on one point. Stale-but-distinct docks are the
            -- safer failure.
            Bridge.move_attachment_card_to_discard = function(player_key, card_name, anchor_pos, card_guid)
                table.insert(discards, {
                    player_key = player_key,
                    card_name = card_name,
                    anchor_pos = anchor_pos,
                    card_guid = card_guid,
                })
                return false
            end

            local victim = unit_from_card("sh_lost", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            EffectRegistry.equip_attachment(victim, "Scout's Boots", "boots_guid")
            EffectRegistry.equip_attachment(victim, "Amulet of Vigor", "amulet_guid")

            cast_shatter(victim, "Scout's Boots")

            assert.equals(1, #discards)
            assert.equals(0, #docks)
            -- The LOGICAL half is unaffected by a physical miss.
            assert.same({ "Amulet of Vigor" }, State.units[victim].attachments)
        end)

        it("moves and reflows nothing when the named item is not on the unit", function()
            -- Reachable: nothing between the target pick and the strip
            -- re-checks the item, and the damage above can open a Persist
            -- prompt that other effects resolve underneath. The scan would
            -- otherwise match a still-equipped copy by name near this very
            -- anchor and fling THAT card into the discard.
            local victim = unit_from_card("sh_absent", "player2", "Astaris Battlemaster", { 10, 1, 10 })
            EffectRegistry.equip_attachment(victim, "Amulet of Vigor", "amulet_guid")

            cast_shatter(victim, "Scout's Boots")

            assert.equals(0, #discards)
            assert.equals(0, #docks)
            assert.same({ "Amulet of Vigor" }, State.units[victim].attachments)
        end)

        it("moves nothing when the victim is defeated by the damage", function()
            -- The pre-existing contract: a defeated victim has no item strip,
            -- because Combat.process_defeat already swept its attachments.
            local victim = unit_from_card("sh_dead", "player2", "Disgraced Kinship", { 10, 1, 10 })
            State.units[victim].health = 1
            EffectRegistry.equip_attachment(victim, "Scout's Boots", "boots_guid")

            cast_shatter(victim, "Scout's Boots")

            assert.is_nil(State.units[victim])
            assert.equals(0, #docks)
        end)
    end)
end)
