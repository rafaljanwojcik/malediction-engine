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
-- S28 Wave 1 fix round — two ways a physical card gets STRANDED, i.e. left
-- locked on the table with nothing in the engine pointing at it any more.
--
-- 1. `gift_of_flesh` — the last seat-reachable card-stranding resolver in
--    effects/spells.lua. Byte-for-byte the bug S28 B2 fixed in Shatter: the
--    logical half pushes each equipped item's NAME into the owner's discard
--    and the physical card is never moved. It is worse than Shatter's,
--    because Shatter's victim survives and keeps its unit card parked over
--    the orphan, whereas here the unit card FLIES to the discard
--    (`Spells._release_unit_model(unit, "discard")`) and the items stay
--    behind on an empty dock.
--
--    Why the defeat sweep does not cover it: the resolver fires
--    `Events.fire("on_unit_defeated", ...)` ITSELF instead of routing through
--    `Combat.process_defeat`, so combat.lua's attachment sweep — the only
--    place that normally collects orphaned item cards — never runs at all.
--
-- 2. `Bridge.move_card_to_attachment_slot` had no already-at-target guard, so
--    `EffectRegistry.reflow_attachment_cards` re-dispatched every bound index
--    unconditionally. Slot 1's target is byte-identical to
--    `Bridge.attach_relic_to_unit`'s (both are `anchor.z ± RELIC_ATTACH_Z_
--    OFFSET`, and slot 1 means `stack_index == 0`, so the `* 1.0` term is
--    zero) — and each dispatch does `setLock(false)` → `setPositionSmooth` →
--    re-lock only 60 frames later. Two coincident UNLOCKED Cards in one frame
--    is the state this codebase names in four places as what TTS auto-groups
--    into a Deck, which destroys BOTH GUID bindings.
--
-- ⚠️ WHAT THIS FILE CANNOT REACH, same limitation as
-- spec/s28_attachment_reflow_spec.lua: `spec/tts_mock.lua` runs `Wait.frames`
-- INLINE, so the 60-frame unlock window has zero width here and the
-- auto-group hazard itself is structurally unreachable from busted. What IS
-- pinned is the observable precursor — that no unlock is issued at all for a
-- card that is already docked where it belongs.
-- =========================================================

describe("S28 W1 physical card stranding", function()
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

        discards = {}

        -- Bridge is snapshot/restored by _tts_mock, so overwriting members
        -- here cannot leak into another test.
        Bridge.move_attachment_card_to_discard = function(player_key, card_name, anchor_pos, card_guid)
            table.insert(discards, {
                player_key = player_key,
                card_name = card_name,
                anchor_pos = anchor_pos,
                card_guid = card_guid,
                -- 🔴 THE PILE DEPTH AT DISPATCH TIME. The real Bridge reads
                -- `#State.players[player_key].discard` and stacks the card at
                -- `discard_pos.y + stack * 0.15`, so the LOGICAL insert must
                -- already have happened when the dispatch is made. Recording
                -- only the four arguments left that ordering free to regress
                -- silently: the S28 Wave 1 verifier swapped the insert to
                -- AFTER the dispatch and the whole suite stayed green, while
                -- every item card would land 0.15 too low, on top of the card
                -- already on the pile.
                pile_depth = #(State.players[player_key] and State.players[player_key].discard or {}),
            })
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

    ---Is `name` somewhere in that seat's discard list?
    ---@param player_key string
    ---@param name string
    ---@return boolean
    local function discard_has(player_key, name)
        for _, c in ipairs(State.players[player_key].discard) do
            if c == name then
                return true
            end
        end
        return false
    end

    -- =========================================================
    -- Gift of Flesh — "Choose an ally you own. It is defeated […]"
    -- echo_cost 1, target_filter "owned_allies", so phases.lua raises the
    -- picker and `targets[1]` arrives as a real unit id: ONE CLICK from the
    -- seat, for one echo.
    -- =========================================================

    describe("Gift of Flesh", function()
        ---Cast Gift of Flesh from a freshly-activated player1 caster onto an
        ---ally the same player owns.
        ---@param ally_id string
        local function cast_gift(ally_id)
            local caster = unit_from_card("gf_caster", "player1", "Astaris Battlemaster", { 0, 1, 0 })
            activate_unit(caster)
            give_spell("player1", "Gift of Flesh")
            Spells.play_spell("player1", "Gift of Flesh", { ally_id })
        end

        ---Point the ally's unit CARD somewhere nothing like the ally's own
        ---position, so an assertion on the anchor can tell the two apart.
        ---
        ---🔴 `is_not_nil` on the anchor CANNOT FAIL: spec/tts_mock.lua returns
        ---an object for every GUID and `unit_from_card` always sets
        ---`card_guid`, so every WRONG non-nil anchor survives it too (the
        ---lesson S28 Stage B recorded against the Shatter spec).
        ---@param unit_id string
        ---@param pos table {x=,y=,z=}
        ---@return function restore
        local function place_unit_card(unit_id, pos)
            local prev = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "card_" .. unit_id then
                    return _tts_mock.make_object({
                        guid = g,
                        getPosition = function()
                            return pos
                        end,
                    })
                end
                return prev(g)
            end
            return function()
                _G.getObjectFromGUID = prev
            end
        end

        it("dispatches one card move per equipped item, with owner, anchor and bound GUID", function()
            local ally = unit_from_card("gf_two", "player1", "Astaris Battlemaster", { 10, 1, 10 })
            assert.is_true(EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid"))
            assert.is_true(EffectRegistry.equip_attachment(ally, "Amulet of Vigor", "amulet_guid"))

            local restore = place_unit_card(ally, { x = -7.25, y = 0.96, z = 19.5 })
            cast_gift(ally)
            restore()

            -- Precondition: the spell really resolved and removed the ally.
            assert.is_nil(State.units[ally])

            -- 🔴 THE DEFECT. Before the fix this was 0 — both item cards stayed
            -- docked under a unit card that had just flown to the discard.
            assert.equals(2, #discards)

            assert.equals("player1", discards[1].player_key)
            assert.equals("Scout's Boots", discards[1].card_name)
            assert.equals("boots_guid", discards[1].card_guid)

            assert.equals("player1", discards[2].player_key)
            assert.equals("Amulet of Vigor", discards[2].card_name)
            assert.equals("amulet_guid", discards[2].card_guid)

            -- The anchor is the UNIT CARD's position, which is where every dock
            -- is measured from — not the unit's battlefield position, the
            -- obvious wrong answer that points the Bridge's name-and-position
            -- scan several feet from every dock.
            for i = 1, 2 do
                local anchor = discards[i].anchor_pos
                assert.is_not_nil(anchor)
                local ax = anchor.x or anchor[1]
                local az = anchor.z or anchor[3]
                assert.equals(-7.25, ax)
                assert.equals(19.5, az)
                assert.is_false(ax == 10 and az == 10)
            end

            -- The logical half is unchanged: both names are in the discard.
            assert.is_true(discard_has("player1", "Scout's Boots"))
            assert.is_true(discard_has("player1", "Amulet of Vigor"))

            -- 🔴 AND THE LOGICAL INSERT CAME FIRST, per item. The real Bridge
            -- derives the card's stack height from the pile depth it reads at
            -- dispatch time, so 1 then 2 is the whole invariant: swap the
            -- insert below the dispatch and these read 0 and 1, putting both
            -- cards 0.15 too low and coincident with what is already there.
            assert.equals(1, discards[1].pile_depth)
            assert.equals(2, discards[2].pile_depth)
        end)

        it("dispatches nothing, and does not error, for an ally with no attachments", function()
            local ally = unit_from_card("gf_bare", "player1", "Astaris Battlemaster", { 10, 1, 10 })
            assert.same({}, State.units[ally].attachments or {})

            local ok, err = pcall(cast_gift, ally)

            assert.is_true(ok, tostring(err))
            assert.is_nil(State.units[ally])
            assert.equals(0, #discards)
        end)

        it("skips a RELIC exactly as the defeat sweep does, and still indexes items by position", function()
            -- Astaris Battlemaster carries Man-at-Arms => two item slots, plus
            -- the one relic slot every unit has. The relic is equipped FIRST so
            -- it occupies index 1: a loop that indexed the GUID list by "cards
            -- moved so far" would hand Scout's Boots the RELIC's GUID and fling
            -- the relic card into the discard. combat.lua's defeat sweep
            -- carries that warning verbatim.
            local ally = unit_from_card("gf_relic", "player1", "Astaris Battlemaster", { 10, 1, 10 })
            assert.is_true(EffectRegistry.equip_attachment(ally, "Ring of Time", "ring_guid"))
            assert.is_true(EffectRegistry.equip_attachment(ally, "Scout's Boots", "boots_guid"))
            assert.equals("relic", CARD_DB["Ring of Time"].card_type)
            assert.same({ "Ring of Time", "Scout's Boots" }, State.units[ally].attachments)

            cast_gift(ally)

            -- Only the ITEM moves. Relics are not discarded by this resolver,
            -- by combat.lua's defeat sweep, or by Shatter — they belong to the
            -- relic deck, not to a seat's discard pile.
            assert.equals(1, #discards)
            assert.equals("Scout's Boots", discards[1].card_name)
            -- 🔴 INDEX BY POSITION, NOT BY CARDS MOVED.
            assert.equals("boots_guid", discards[1].card_guid)

            assert.is_true(discard_has("player1", "Scout's Boots"))
            assert.is_false(discard_has("player1", "Ring of Time"))
        end)
    end)

    -- =========================================================
    -- Bridge.move_card_to_attachment_slot — the already-at-target guard
    -- =========================================================

    describe("Bridge.move_card_to_attachment_slot already-at-target guard", function()
        ---Records every physical call the Bridge makes on the attachment card.
        local calls

        ---Build a one-item player1 unit whose CARD sits at {-8, 1.2, 7} facing
        ---180, and point `boots_guid` at a recording card object placed at
        ---`card_pos`.
        ---
        ---With one attachment the dock is slot 1 → `stack_index == 0` → slide
        ---== RELIC_ATTACH_Z_OFFSET, and player1 slides toward -z. So the target
        ---is {-8, 1.2 - RELIC_ATTACH_Y_OFFSET, 7 - RELIC_ATTACH_Z_OFFSET}.
        ---@param card_pos table {x=,y=,z=}
        ---@return string unit_id
        local function dock_fixture(card_pos)
            local uid = unit_from_card("dock_u", "player1", "Astaris Battlemaster", { 10, 1, -5 })
            assert.is_true(EffectRegistry.equip_attachment(uid, "Scout's Boots", "boots_guid"))

            calls = {}
            local unit_card = _tts_mock.make_object({
                guid = "card_" .. uid,
                getPosition = function()
                    return { x = -8, y = 1.2, z = 7 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local attach_card = _tts_mock.make_object({
                guid = "boots_guid",
                getPosition = function()
                    return card_pos
                end,
                setLock = function(v)
                    table.insert(calls, { name = "setLock", arg = v })
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, { name = "setPositionSmooth", arg = p })
                end,
                setRotation = function(r)
                    table.insert(calls, { name = "setRotation", arg = r })
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "card_" .. uid then
                    return unit_card
                elseif g == "boots_guid" then
                    return attach_card
                end
                return nil
            end
            return uid
        end

        ---@param name string
        ---@return number
        local function count_calls(name)
            local n = 0
            for _, c in ipairs(calls) do
                if c.name == name then
                    n = n + 1
                end
            end
            return n
        end

        -- The exact dock the fixture implies.
        local TARGET = { x = -8, y = 1.2 - 0.05, z = 7 - 2.5 }

        it("issues NO setLock and NO setPositionSmooth for a card already at its dock", function()
            local uid = dock_fixture({ x = TARGET.x, y = TARGET.y, z = TARGET.z })

            Bridge.move_card_to_attachment_slot(uid, "boots_guid", 1)

            -- 🔴 THE POINT. `reflow_attachment_cards` dispatches over every
            -- bound index unconditionally, so a survivor whose dock did not
            -- change was being unlocked for 60 frames for nothing — and at slot
            -- 1 that target is byte-identical to Bridge.attach_relic_to_unit's,
            -- i.e. two unlocked Cards on one point, which TTS auto-groups into
            -- a Deck and both GUID bindings are lost.
            assert.equals(0, count_calls("setLock"))
            assert.equals(0, count_calls("setPositionSmooth"))

            -- ...but it IS still straightened. Skipping the rotation too was a
            -- real behavioural narrowing (S28 Wave 1 verifier): a docked card a
            -- player had physically turned would never be squared again,
            -- because every later reflow takes this early return.
            --
            -- MEASURED IN THE LIVE VM 2026-08-15, not assumed: with
            -- `setLock(true)` set, `setRotation` still moved a real Card from
            -- y = 90.0 to y = 180.0. TTS applies setRotation to a LOCKED
            -- object, so this costs none of the unlock window the guard exists
            -- to remove.
            assert.equals(1, count_calls("setRotation"))
        end)

        it("treats a card within the ~0.05 tolerance as already docked", function()
            -- setPositionSmooth settles to within float noise of the request,
            -- so an exact-equality guard would never fire on a real table.
            local uid = dock_fixture({ x = TARGET.x - 0.02, y = TARGET.y + 0.03, z = TARGET.z + 0.04 })

            Bridge.move_card_to_attachment_slot(uid, "boots_guid", 1)

            assert.equals(0, count_calls("setLock"))
            assert.equals(0, count_calls("setPositionSmooth"))
            assert.equals(1, count_calls("setRotation")) -- straightened, not unlocked
        end)

        it("still moves a card that is NOT at its dock (the no-regression half)", function()
            local uid = dock_fixture({ x = 0, y = 0, z = 0 })

            Bridge.move_card_to_attachment_slot(uid, "boots_guid", 1)

            assert.is_true(count_calls("setPositionSmooth") >= 1)
            local moved_to
            for _, c in ipairs(calls) do
                if c.name == "setPositionSmooth" then
                    moved_to = c.arg
                end
            end
            assert.is_not_nil(moved_to)
            assert.equals(TARGET.x, moved_to.x)
            assert.equals(TARGET.z, moved_to.z)
            -- It unlocks to move, and Wait.frames is inline in the mock, so the
            -- re-lock lands in the same recording: false then true.
            assert.equals(2, count_calls("setLock"))
            assert.equals(false, calls[1].arg)
        end)

        it("still moves a card that is one dock out of place", function()
            -- A mid-list removal slides survivors by exactly 1.0 along the
            -- slide axis. That must NOT be swallowed by the tolerance.
            local uid = dock_fixture({ x = TARGET.x, y = TARGET.y, z = TARGET.z - 1.0 })

            Bridge.move_card_to_attachment_slot(uid, "boots_guid", 1)

            assert.is_true(count_calls("setPositionSmooth") >= 1)
        end)

        it("still moves a card just outside the tolerance", function()
            -- 0.2 on one axis only: the guard must be an AND over all three,
            -- not an OR, and must not be widened into "roughly the right area".
            local uid = dock_fixture({ x = TARGET.x, y = TARGET.y, z = TARGET.z + 0.2 })

            Bridge.move_card_to_attachment_slot(uid, "boots_guid", 1)

            assert.is_true(count_calls("setPositionSmooth") >= 1)
        end)
    end)
end)
