-- S44 / CA-52 -- a legacy's DESTROYED item reaches the owner's discard pile,
-- logically AND physically.
--
-- THE DEFECT, and it is two different defects wearing one audit row. CA-52 says
-- Caldera's Fist and Everlasting Heart "have the same shape". Measured, they do
-- not:
--
--   * Caldera's Fist (lua/effects/legacies.lua, the `calderas_fist` callback)
--     called `EffectRegistry.unequip_attachment(..., { reason = "destroy" })`
--     and stopped. BOTH halves were missing -- the item's name never reached
--     `State.players[owner].discard`, and its physical card was never moved, so
--     it stayed docked and LOCKED under a unit that is still standing. The
--     second return value (`removed_guid`) was thrown away; registry.lua's own
--     doc names this exact site as "the one call site that reads only the first
--     value".
--   * Everlasting Heart ALREADY did the logical half -- `table.insert(
--     State.players[owner].discard, att)` for every non-relic item. Only the
--     PHYSICAL dispatch was missing, and the carrier's unit card then flies to
--     the hand zone (`Bridge.move_card_to_hand`), so every item card was left
--     loose at a dock with nothing over it. Applying the audit row's "insert
--     then dispatch" verbatim here would have DOUBLED the discard entry.
--
-- So this file pins the two halves separately at each site, and pins the
-- no-double claim at the Heart explicitly.
--
-- THE PATTERN both sites now follow is Shatter's (lua/effects/spells.lua):
-- anchor BEFORE the unequip, logical insert FIRST (the Bridge stacks the card
-- at the height `#State.players[pk].discard` reports), then the physical
-- dispatch by the bound GUID with the anchor as the scan fallback. Caldera's
-- Fist adds the reflow Shatter needs and the Heart does not -- the Fist's
-- bearer is ALIVE and mid-attack, so the gap a mid-list removal leaves in its
-- dock row has to be closed; the Heart's carrier is leaving the table.
--
-- WHAT THIS FILE DOES NOT TEST. `on_item_destroyed` was already fired for both
-- sites, from `unequip_attachment`'s tail through the one emitter
-- (`EffectRegistry.fire_item_destroyed`). The fix adds NO new fire, and the
-- "exactly one destroy event" example below exists to prove that -- a second
-- fire would pay a Hammerhaft's Heritage seat twice for one item.
--
-- FIXTURE SHAPE is spec/s43_ca50_spells_spec.lua (logical units, real module
-- load order, `_tts_mock.snapshot/restore`, a recording Bridge double) crossed
-- with spec/effects/legacies_spec.lua's `State._decision_auto_resolver` idiom
-- for answering the `calderas_fist` card-pick panel.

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
require("phases")
require("terrain")
require("endgame")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S44 CA-52: a destroyed item reaches the discard, logically and physically", function()
    -- Synthetic rows, so every echo figure is arithmetic rather than a lookup a
    -- card-data edit could move underneath the assertions.
    local SWORD = "S44 Sword" -- attachment, 2 echo
    local SHIELD = "S44 Shield" -- attachment, 3 echo
    local HEART = "Everlasting Heart" -- the real relic row the legacy reads

    ---The genuine `Bridge.move_attachment_card_to_discard`, captured at file
    ---load time -- i.e. before this file's `before_each` swaps in the recording
    ---double. The end-to-end example below puts it back for one run, so that
    ---one claim is measured against the real primitive's scan rather than
    ---against a stub that agrees with us by construction.
    local real_move_to_discard = Bridge.move_attachment_card_to_discard

    ---Every `Bridge.move_attachment_card_to_discard` call, in order, with all
    ---four arguments AND the discard length AT THE MOMENT OF THE CALL -- which
    ---is the only way to pin "logical insert first" from outside.
    local discards
    ---Every `EffectRegistry.reflow_attachment_cards` unit_id, in order.
    local reflows
    ---Every `on_item_destroyed` payload, in order.
    local destroys
    ---Every printToAll message, in order.
    local said
    ---What the Bridge double answers. Flipped by the examples that need a
    ---refusing or a throwing mirror.
    local bridge_answer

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

    ---A logical unit. `skills` is given explicitly rather than pulled from a
    ---card row: the equip's item cap reads Man-at-Arms off the UNIT, and a
    ---two-item loadout is unreachable without it.
    ---
    ---🔴 `position` IS AN ARRAY, and that is not cosmetic (S44 review
    ---L3-fixtures-4). Every writer of `unit.position` in the engine stores the
    ---`{x, y, z}` ARRAY shape: `State.add_test_unit` (state.lua:1812, :1868),
    ---every `Movement` write through `_copy_xyz` (movement.lua:978, :1039,
    ---:1074), and `Bridge.place_unit` (bridge.lua:7263, :7405), whose argument
    ---`ui.lua:3361` has already normalised to an array before it gets there. A
    ---hash fixture here makes the anchor FALLBACK example below exercise the
    ---`anchor_pos.x` arm of `Bridge.move_attachment_card_to_discard`'s
    ---dual-shape read (bridge.lua:7859-7860) — an arm the engine never feeds it
    ---on this path — and leaves the `anchor_pos[1]` arm it DOES feed untested.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("standee_" .. uid),
            card_guid = opts.card_guid,
            card_name = opts.card_name or "S44 Bearer",
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Answer the `calderas_fist` panel by picking the option whose LABEL
    ---contains `needle`. The panel resolves `{ card_name = entry.name }` and
    ---`name` is an opaque per-option key, so the label is the only handle.
    ---@param needle string
    local function pick_option(needle)
        State._decision_auto_resolver = function(d)
            if d.type ~= "calderas_fist" then
                return nil
            end
            for _, opt in ipairs(d.context.options) do
                if opt.label:find(needle, 1, true) then
                    return { card_name = opt.name }
                end
            end
            return nil
        end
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
        State.players.player1.echo = 0
        State.players.player2.echo = 0

        _G.CARD_DB[SWORD] = { card_type = "attachment", name = SWORD, rank = "basic", echo_cost = 2, skills = {} }
        _G.CARD_DB[SHIELD] = { card_type = "attachment", name = SHIELD, rank = "basic", echo_cost = 3, skills = {} }

        discards, reflows, destroys, said = {}, {}, {}, {}
        bridge_answer = true

        -- Strict by default: the shared mock answers EVERY guid with a fresh
        -- throwaway object, which would resolve anchors and standees that are
        -- not on the table. Examples that need an object install their own.
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end

        Bridge.move_attachment_card_to_discard = function(pk, name, anchor, guid)
            table.insert(discards, {
                player_key = pk,
                name = name,
                anchor = anchor,
                guid = guid,
                -- THE ordering observable: how long the pile already was when
                -- the Bridge was asked to stack a card on top of it.
                discard_len = #((State.players[pk] or {}).discard or {}),
            })
            if bridge_answer == "throw" then
                error("S44 simulated live-TTS fault")
            end
            return bridge_answer
        end
        EffectRegistry.reflow_attachment_cards = function(uid)
            table.insert(reflows, uid)
            return 0
        end
        -- The Heart's three other physical moves are not what this file
        -- measures, and the real ones would scan a table that is not there.
        Bridge.return_standee_to_origin = function() end
        Bridge.return_relic_to_deck = function() end
        Bridge.move_card_to_hand = function() end

        Events.on("on_item_destroyed", function(payload)
            table.insert(destroys, payload)
        end, { source_id = "s44_ca52_destroy_probe", priority = 9 })
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        _G.CARD_DB[SWORD] = nil
        _G.CARD_DB[SHIELD] = nil
    end)

    -- =========================================================
    -- Caldera's Fist -- BOTH halves were missing.
    -- =========================================================
    describe("Caldera's Fist", function()
        ---Our attacker wears one BOUND item; an enemy is about to take 5.
        ---@param opts? table
        ---@return string attacker_id
        local function fist_scenario(opts)
            opts = opts or {}
            Legacies.register("player1", "Caldera's Fist")
            local attacker = make_unit("s44_attacker", "player1", { card_guid = opts.card_guid })
            make_unit("s44_target", "player2", { position = { 3, 1, 0 }, health = 10 })
            assert.is_true(
                EffectRegistry.equip_attachment(attacker, SWORD, "s44_sword_guid", { reason = "play" }),
                "PRECONDITION: the attacker wears its item, BOUND"
            )
            return attacker
        end

        it("puts the destroyed item in the owner's discard exactly once and moves its card", function()
            fist_scenario()
            pick_option("S44 Sword (+2 dmg)")

            local completed = 0
            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "PRECONDITION: the damage drain reached its terminal")
            assert.are.equal(3, State.units.s44_target.health, "10 - (5 + 2); the modifier must still land")
            assert.are.equal(0, #State.units.s44_attacker.attachments, "the item was spent")

            -- The logical half -- missing entirely before S44.
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, SWORD),
                "the destroyed item must reach its owner's discard exactly once"
            )

            -- The physical half -- also missing entirely before S44.
            assert.are.equal(1, #discards, "exactly one physical dispatch")
            assert.are.equal("player1", discards[1].player_key)
            assert.are.equal(SWORD, discards[1].name)
            assert.are.equal("s44_sword_guid", discards[1].guid, "the GUID the item was bound to, not nil")
        end)

        it("inserts into the discard BEFORE it asks the Bridge to stack the card", function()
            fist_scenario()
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            assert.are.equal(1, #discards)
            -- The Bridge reads `#State.players[pk].discard` to pick the height
            -- it stacks at. One means our own name was already in the pile;
            -- zero means the card is flung at the height of the card BELOW it.
            assert.are.equal(
                1,
                discards[1].discard_len,
                "the logical insert must precede the dispatch -- the Bridge stacks by #discard"
            )
        end)

        it("hands the Bridge the bearer's unit-card anchor, not the standee position", function()
            -- The unit CARD sits in the deployed row; the standee is out on the
            -- board. Handing the name-and-position scan `unit.position` points
            -- it several feet from every dock and it finds nothing.
            local card_obj = _tts_mock.make_object({
                guid = "s44_unit_card",
                getPosition = function()
                    return { x = 7, y = 1, z = -3 }
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "s44_unit_card" then
                    return card_obj
                end
                return nil
            end
            fist_scenario({ card_guid = "s44_unit_card" })
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            assert.are.equal(1, #discards)
            assert.is_table(discards[1].anchor, "the anchor must be supplied -- the scan is unusable without it")
            assert.are.equal(7, discards[1].anchor.x, "the anchor is the unit CARD's live position")
            assert.are.equal(-3, discards[1].anchor.z)
            -- The card arm returns `getPosition()` verbatim, so it is a HASH.
            -- The fallback arm below returns `unit.position` verbatim, so it is
            -- an ARRAY. The helper converts NEITHER, which is the whole contract
            -- it has with the Bridge's dual-shape read.
            assert.is_nil(discards[1].anchor[1], "the card arm passes TTS's hash through unconverted")
        end)

        -- 🔴 S44 review L3-fixtures-4. This example used to assert
        -- `anchor.x == 11` against a fixture that stored `position` as a HASH —
        -- a shape no unit in the engine ever carries. It passed, but it
        -- exercised the `anchor_pos.x` arm of the Bridge's dual-shape read
        -- (bridge.lua:7859-7860) instead of the `anchor_pos[1]` arm this path
        -- actually feeds, so the arm that matters had no cover here. With the
        -- fixture corrected to the engine's array shape the old assertion reads
        -- `(nil)` and goes red; see the fix-round section of stage-B-report.md.
        it("falls back to the unit's logical position, in the ARRAY shape the engine stores", function()
            Legacies.register("player1", "Caldera's Fist")
            local attacker = make_unit("s44_attacker", "player1", { position = { 11, 1, 4 } })
            make_unit("s44_target", "player2", { position = { 3, 1, 0 }, health = 10 })
            assert.is_true(EffectRegistry.equip_attachment(attacker, SWORD, "s44_sword_guid", { reason = "play" }))
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            assert.are.equal(1, #discards)
            -- Asserted as a table FIRST so a nil anchor reports as a readable
            -- failure rather than as an index error several lines down.
            assert.is_table(discards[1].anchor, "the anchor must be supplied")
            assert.are.equal(11, discards[1].anchor[1], "x, read the way the engine stores it")
            assert.are.equal(4, discards[1].anchor[3], "z, read the way the engine stores it")
            -- The shape itself is the claim: a `.x` here would mean the fixture
            -- had drifted back to a hash and the example had gone vacuous again.
            assert.is_nil(discards[1].anchor.x, "a real unit's position has no .x -- it is an array")
        end)

        -- =========================================================
        -- 🔴 END TO END, THROUGH THE REAL BRIDGE (S44 fix round 1).
        --
        -- Every other example in this file doubles
        -- `Bridge.move_attachment_card_to_discard`, so none of them can see
        -- what the primitive DOES with the anchor it is handed. The S44 review
        -- measured that its `anchor_pos[1]` arm (bridge.lua:7859) has no cover
        -- anywhere in the suite: dropping it left the whole suite green. These
        -- two close that for Caldera's Fist's own call site — the one place
        -- within this file's ownership that can — by driving the real primitive
        -- down its path-2 SCAN with an UNBOUND item, which is still the normal
        -- state for anything equipped by Barter or Call to Arms.
        --
        -- Both arms are live on this path and each gets one example, because
        -- `_attachment_dock_anchor` returns whichever the situation produces
        -- and converts neither: the unit CARD arm yields TTS's hash, the
        -- fallback yields the engine's array.
        -- =========================================================

        ---Run the Fist against the REAL primitive with an UNBOUND item whose
        ---card sits one dock (RELIC_ATTACH_Z_OFFSET = 2.5) from `anchor_xz`.
        ---@param anchor_xz table {x, z} the point the scan should measure from
        ---@param unit_card_pos table|nil a resolvable unit-card position (the
        ---       HASH arm) or nil to fall back to `unit.position` (the ARRAY arm)
        ---@return table|nil moved_to where setPositionSmooth actually sent it
        local function drive_real_bridge(anchor_xz, unit_card_pos)
            local moved_to = nil
            local item_card = _tts_mock.make_object({
                guid = "s44_loose_sword",
                tag = "Card",
                getName = function()
                    return SWORD
                end,
                getPosition = function()
                    return { x = anchor_xz[1], y = 1, z = anchor_xz[2] + 2.5 }
                end,
                setPositionSmooth = function(target)
                    moved_to = target
                end,
            })
            _G.getAllObjects = function()
                return { item_card }
            end
            local card_guid = nil
            if unit_card_pos then
                card_guid = "s44_unit_card"
                local card_obj = _tts_mock.make_object({
                    guid = card_guid,
                    getPosition = function()
                        return unit_card_pos
                    end,
                })
                _G.getObjectFromGUID = function(g)
                    if g == card_guid then
                        return card_obj
                    end
                    return nil
                end
            end
            Legacies.register("player1", "Caldera's Fist")
            local attacker = make_unit("s44_attacker", "player1", {
                position = { anchor_xz[1], 1, anchor_xz[2] },
                card_guid = card_guid,
            })
            make_unit("s44_target", "player2", { position = { 3, 1, 0 }, health = 10 })
            -- NO GUID on the equip: path 1 cannot fire, so the anchor is the
            -- only thing that can find this card.
            assert.is_true(EffectRegistry.equip_attachment(attacker, SWORD, nil, { reason = "play" }))
            assert.is_nil(
                EffectRegistry.attachment_guid(State.units.s44_attacker, 1),
                "PRECONDITION: the item is UNBOUND, so only the scan can find its card"
            )
            -- The REAL primitive, not this file's recording double.
            Bridge.move_attachment_card_to_discard = real_move_to_discard
            pick_option("S44 Sword (+2 dmg)")
            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)
            return moved_to
        end

        it("moves an UNBOUND item's real card via the ARRAY anchor, through the real Bridge", function()
            -- No unit card resolves, so the anchor is `unit.position` -- an
            -- array. Reddens when bridge.lua drops its `anchor_pos[1]` arm.
            local moved_to = drive_real_bridge({ 11, 4 }, nil)

            assert.are.equal(1, count_in(State.players.player1.discard, SWORD), "the logical half still lands")
            assert.is_table(moved_to, "the real Bridge must have found and moved the card via the ARRAY anchor")
            assert.are_not.equal(11, moved_to.x, "it went to the discard pile, not back to the dock")
            -- The real primitive returned TRUE, which is what the reflow gate
            -- consumes -- so this also pins that `moved` is threaded through
            -- from the real Bridge and not just from this file's double.
            assert.are.same({ "s44_attacker" }, reflows, "a real move must still drive the reflow")
        end)

        it("moves an UNBOUND item's real card via the HASH anchor, through the real Bridge", function()
            -- A unit card DOES resolve, so the anchor is `getPosition()` -- a
            -- hash. Reddens when bridge.lua drops its `anchor_pos.x` arm.
            local moved_to = drive_real_bridge({ -6, 2 }, { x = -6, y = 1, z = 2 })

            assert.are.equal(1, count_in(State.players.player1.discard, SWORD))
            assert.is_table(moved_to, "the real Bridge must have found and moved the card via the HASH anchor")
            assert.are.same({ "s44_attacker" }, reflows)
        end)

        it("reflows the surviving dock row -- the bearer is alive and mid-attack", function()
            Legacies.register("player1", "Caldera's Fist")
            local attacker = make_unit("s44_attacker", "player1", { skills = { "Man-at-Arms" } })
            make_unit("s44_target", "player2", { position = { 3, 1, 0 }, health = 10 })
            assert.is_true(EffectRegistry.equip_attachment(attacker, SWORD, "s44_sword_guid", { reason = "play" }))
            assert.is_true(EffectRegistry.equip_attachment(attacker, SHIELD, "s44_shield_guid", { reason = "play" }))
            -- Destroy the FIRST of two: a mid-list removal is exactly the case
            -- that leaves every survivor one dock too far out.
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            assert.are.same({ SHIELD }, State.units.s44_attacker.attachments)
            assert.are.same({ "s44_attacker" }, reflows, "the survivors must slide up under the living bearer")
        end)

        -- THE GUARD, FAULT-INJECTED. Reflowing while the destroyed card is
        -- still parked slides a survivor ON TOP of it, and two coincident
        -- unlocked Cards are what TTS auto-groups into a Deck.
        it("does NOT reflow when the Bridge could not find the card", function()
            fist_scenario()
            bridge_answer = false
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            -- S92 fix round: a miss is now RETRIED (1 + #Bridge.RETRY_DELAYS
            -- tries; Wait.time runs inline here), then announced.
            assert.are.equal(1 + #Bridge.RETRY_DELAYS, #discards, "the dispatch was still attempted, and retried")
            assert.are.equal(1, count_in(State.players.player1.discard, SWORD), "the logical half is unconditional")
            assert.are.equal(0, #reflows, "a card that could not be found must not be reflowed over")
            assert.is_true(said_anything_about("Move it by hand"), "the spent retries say so")
        end)

        -- THE GUARD, FAULT-INJECTED. This callback sits on a damage-drain
        -- continuation: it MUST reach finish(). A live-TTS fault in the mirror
        -- that escaped would stall the drain forever (G1).
        it("still completes the damage drain when the physical mirror throws", function()
            fist_scenario()
            bridge_answer = "throw"
            pick_option("S44 Sword (+2 dmg)")

            local completed = 0
            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "the continuation drain must still reach its terminal")
            assert.are.equal(3, State.units.s44_target.health, "10 - (5 + 2)")
            assert.are.equal(1, count_in(State.players.player1.discard, SWORD), "the logical half already landed")
            assert.are.equal(0, #reflows, "a failed mirror must not be reflowed over")
            assert.is_true(said_anything_about("Caldera's Fist"), "a live fault must never be silent")
        end)

        -- THE GUARD, FAULT-INJECTED. Headless busted, and any mod build older
        -- than the primitive, has no `move_attachment_card_to_discard`.
        --
        -- ⚠️ THE SILENCE IS THE WHOLE ASSERTION, and it was measured (S44 Stage
        -- B mutation M4). Deleting the presence guard leaves this example GREEN
        -- on every other line: `guarded_bridge_call` pcalls the call, so the
        -- attempt-to-call-nil is swallowed, `moved` stays false and the discard
        -- is untouched either way. What the guard actually buys is that an
        -- ABSENT primitive -- a known, benign configuration -- is not reported
        -- as a live-TTS FAULT. Without the beacon assertion below this guard has
        -- no regression cover at all.
        it("keeps the logical half, stays silent, and does not throw when the Bridge lacks the primitive", function()
            fist_scenario()
            Bridge.move_attachment_card_to_discard = nil
            pick_option("S44 Sword (+2 dmg)")

            local completed = 0
            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed)
            assert.are.equal(1, count_in(State.players.player1.discard, SWORD))
            assert.are.equal(0, #reflows)
            assert.is_false(
                said_anything_about("physical discard mirror failed"),
                "a mod build with no primitive is not a fault and must not beacon like one"
            )
        end)

        -- The refusal arm, unchanged by S44 and now pinned against the new
        -- code: the item is gone by the time the click lands, so NOTHING was
        -- spent -- no modifier, no discard entry, no card flung anywhere.
        it("adds nothing to the discard when the item was already gone at answer time", function()
            fist_scenario()
            -- No auto-resolver: the prompt goes up and waits, the way a real
            -- click arrives.
            local completed = 0
            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function()
                completed = completed + 1
            end)
            assert.is_not_nil(State.pending_decision, "PRECONDITION: the offer is on screen")
            local key = State.pending_decision.context.options[1].name

            -- A sibling reaction takes the item while the prompt is up.
            State.units.s44_attacker.attachments = {}
            State.units.s44_attacker.attachment_guids = {}
            State.resolve_decision({ card_name = key })

            assert.are.equal(1, completed)
            assert.are.equal(5, State.units.s44_target.health, "10 - 5; the modifier must NOT be applied")
            assert.are.equal(0, #State.players.player1.discard, "nothing was destroyed, so nothing is discarded")
            assert.are.equal(0, #discards, "no card may be flung for an item that never came off")
            assert.are.equal(0, #reflows)
            assert.is_true(said_anything_about("no longer equipped"))
        end)

        -- The destroy event is fired from ONE place, `unequip_attachment`'s
        -- tail. S44 adds no second fire -- a Hammerhaft's Heritage seat must be
        -- paid once for one item, not twice.
        it("fires exactly one on_item_destroyed, so Hammerhaft is paid once", function()
            fist_scenario()
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.echo = 0
            pick_option("S44 Sword (+2 dmg)")

            Combat.apply_damage("s44_target", 5, { source = "attack", source_unit_id = "s44_attacker" }, function() end)

            assert.are.equal(1, #destroys, "one destroyed item, one destroy event")
            assert.are.equal(SWORD, destroys[1].item_name)
            assert.are.equal("destroy", destroys[1].reason)
            assert.are.equal(2, State.players.player1.echo, "the item's echo_cost, paid exactly once")
        end)
    end)

    -- =========================================================
    -- Everlasting Heart -- the logical half was already there.
    --
    -- S220: the carrier's kit now goes through Combat.process_defeat's sweep (the
    -- Heart's own handler and its item loop are gone; the card still returns to
    -- hand). These examples used to fire on_lethal_damage at that handler; they
    -- now run the defeat and pin the same item-routing claims on the sweep.
    -- =========================================================
    describe("Everlasting Heart", function()
        ---A carrier wearing the Heart and two BOUND items, at 0 HP.
        ---@return string uid
        local function heart_scenario()
            local uid = make_unit("s44_carrier", "player1", {
                health = 0,
                skills = { "Man-at-Arms" },
                card_guid = "s44_carrier_card",
            })
            assert.is_true(EffectRegistry.equip_attachment(uid, HEART, "s44_heart_guid", { reason = "play" }))
            assert.is_true(EffectRegistry.equip_attachment(uid, SWORD, "s44_sword_guid", { reason = "play" }))
            assert.is_true(EffectRegistry.equip_attachment(uid, SHIELD, "s44_shield_guid", { reason = "play" }))
            State.units[uid].relic_card_guid = "s44_heart_guid"
            State.players.player1.hand = {}
            State.players.player1.discard = {}
            State.relic_deck = {}
            return uid
        end

        it("discards each non-relic item exactly once -- no doubles", function()
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.is_nil(State.units.s44_carrier, "PRECONDITION: the carrier left the table")
            assert.are.equal("S44 Bearer", State.players.player1.hand[1], "PRECONDITION: the unit card went to hand")
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, SWORD),
                "the logical half was ALREADY correct -- adding the dispatch must not double it"
            )
            assert.are.equal(1, count_in(State.players.player1.discard, SHIELD))
            assert.are.equal(2, #State.players.player1.discard, "exactly the two items, nothing else")
        end)

        it("dispatches both item cards with the GUIDs they were bound to", function()
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(2, #discards, "one dispatch per non-relic item")
            assert.are.equal(SWORD, discards[1].name)
            assert.are.equal("s44_sword_guid", discards[1].guid)
            assert.are.equal(SHIELD, discards[2].name)
            assert.are.equal("s44_shield_guid", discards[2].guid)
            for _, call in ipairs(discards) do
                assert.are.equal("player1", call.player_key)
            end
        end)

        it("inserts each name before dispatching its card", function()
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(2, #discards)
            assert.are.equal(1, discards[1].discard_len, "the first card stacks on a pile of one -- its own name")
            assert.are.equal(2, discards[2].discard_len, "the second stacks on a pile of two")
        end)

        it("never sends the relic to a seat's discard pile", function()
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(0, count_in(State.players.player1.discard, HEART), "a relic belongs to the relic deck")
            for _, call in ipairs(discards) do
                assert.are_not.equal(HEART, call.name, "the relic must not be flung at the discard pile")
                assert.are_not.equal("s44_heart_guid", call.guid)
            end
            -- The Heart's own route, unchanged: bottom of the relic deck.
            assert.are.equal(HEART, State.relic_deck[#State.relic_deck])
        end)

        it("supplies the carrier's unit-card anchor, read before the card leaves for the hand zone", function()
            local card_obj = _tts_mock.make_object({
                guid = "s44_carrier_card",
                getPosition = function()
                    return { x = -4, y = 1, z = 9 }
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "s44_carrier_card" then
                    return card_obj
                end
                return nil
            end
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(2, #discards)
            for _, call in ipairs(discards) do
                assert.is_table(call.anchor)
                assert.are.equal(-4, call.anchor.x)
                assert.are.equal(9, call.anchor.z)
            end
        end)

        -- THE GUARD, FAULT-INJECTED. As at Caldera's Fist above, the SILENCE is
        -- the assertion that can go red: `guarded_bridge_call` swallows the
        -- attempt-to-call-nil, so without it this example passes with the guard
        -- deleted (measured, S44 Stage B mutation M5).
        it("keeps the logical half, stays silent, and does not throw when the Bridge lacks the primitive", function()
            heart_scenario()
            Bridge.move_attachment_card_to_discard = nil

            local ok = pcall(function()
                Combat.process_defeat("s44_carrier", nil, function() end)
            end)

            assert.is_true(ok, "a mod build without the primitive must not throw out of the defeat")
            assert.are.equal(1, count_in(State.players.player1.discard, SWORD))
            assert.are.equal(1, count_in(State.players.player1.discard, SHIELD))
            assert.is_nil(State.units.s44_carrier, "the rest of the defeat must still have run")
            assert.are.equal("S44 Bearer", State.players.player1.hand[1])
            assert.is_false(
                said_anything_about("physical discard mirror failed"),
                "a mod build with no primitive is not a fault and must not beacon like one"
            )
        end)

        -- THE GUARD, FAULT-INJECTED. Three more physical moves and the husk
        -- spawn are queued behind this loop; a fault here must not strand them.
        it("still returns the unit card to hand when the physical mirror throws", function()
            heart_scenario()
            bridge_answer = "throw"

            local ok = pcall(function()
                Combat.process_defeat("s44_carrier", nil, function() end)
            end)

            assert.is_true(ok, "a live-TTS fault must not escape the defeat")
            -- S220: the defeat sweep's dispatch, which tries once per item (the
            -- Heart's own loop retried, S92; that loop is gone) and reports a miss.
            assert.are.equal(2, #discards, "both dispatches were attempted")
            assert.are.equal(2, #State.players.player1.discard, "the logical half already landed")
            assert.are.equal("S44 Bearer", State.players.player1.hand[1], "the card still reaches the hand")
            assert.are.equal(HEART, State.relic_deck[#State.relic_deck], "the Heart still reaches the relic deck")
            assert.is_true(said_anything_about("card was not found on the table"), "the miss is reported")
            assert.is_true(said_anything_about("[Everlasting Heart]"), "and the defeat finished")
        end)

        it("does not reflow -- the carrier is leaving the table", function()
            heart_scenario()

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(0, #reflows, "there is no dock row left to close a gap in")
        end)

        it("fires one on_item_destroyed per non-relic item and none for the relic", function()
            heart_scenario()
            Legacies.register("player1", "Hammerhaft's Heritage")
            State.players.player1.echo = 0

            Combat.process_defeat("s44_carrier", nil, function() end)

            assert.are.equal(2, #destroys, "the relic is gated out inside the one emitter")
            assert.are.equal(5, State.players.player1.echo, "2 + 3, each paid exactly once")
        end)
    end)
end)
