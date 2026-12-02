-- S43 / CA-50: the item-event REASON vocabulary.
--
-- Before this stage the engine had exactly one emitter for `on_item_equipped`
-- and one for `on_item_destroyed`, and both fired on EVERY non-relic call into
-- `equip_attachment` / `unequip_attachment`. Of the 30 production call sites
-- only 4 are plays and only 3 are destroys; the rest are returns-to-deck,
-- deploy swaps, snapshot transfers and rollback arms. A Hammerhaft's Heritage
-- seat therefore drew on a refused swap's rollback re-equip and was PAID
-- "destroyed" echo when Barter put its worn item back into the deck.
--
-- This file pins the vocabulary itself (the `opts.reason` argument, the
-- defaults, the unknown-reason beacon, the new `fire_item_destroyed` emitter
-- and the Umberland Lantern arms that used to `return` above both fires).
-- `spec/s43_ca50_prompt_spec.lua` pins the "may draw" prompt the equip side
-- now raises.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("phases")
require("endgame")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S43 CA-50: item-event reasons", function()
    ---Cards this file invents. Written into the REAL CARD_DB (restored by the
    ---mock's snapshot/restore pair) rather than into a fixture table, because
    ---`equip_attachment` reads `_G.CARD_DB` directly and a fixture of our own
    ---shape would be testing the spec against itself.
    local BLADE = "S43 Blade"
    local RELIC = "S43 Relic"

    ---Every draw prompt this file's equips raise, answered inline so the
    ---REGISTRY claims below are not hostage to the prompt's own wiring.
    ---`spec/s43_ca50_prompt_spec.lua` is where the queue itself is exercised.
    local function auto_answer_draw()
        State._decision_auto_resolver = function(d)
            if d and d.type == "hammerhafts_heritage_draw" then
                return { draw = true }
            end
            return nil
        end
    end

    ---@param id string
    ---@param owner string
    ---@param card_name string|nil
    ---@return string unit_id
    local function make_unit(id, owner, card_name)
        State.units[id] = {
            card_name = card_name or "S43 Dummy",
            owner = owner,
            position = { x = 0, y = 0, z = 0 },
            health = 10,
            max_health = 10,
            stats = { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 },
            skills = {},
            attachments = {},
            guid = id,
            exhausted = false,
        }
        return id
    end

    ---Capture every on_item_equipped / on_item_destroyed payload.
    ---@return fun(): table[] equipped
    ---@return fun(): table[] destroyed
    local function watch_events()
        local equipped, destroyed = {}, {}
        Events.on("on_item_equipped", function(data)
            table.insert(equipped, data)
        end, { source_id = "s43_watch_equip" })
        Events.on("on_item_destroyed", function(data)
            table.insert(destroyed, data)
        end, { source_id = "s43_watch_destroy" })
        return function()
            return equipped
        end, function()
            return destroyed
        end
    end

    ---@return fun(): string[]
    local function capture_prints()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        return function()
            return lines
        end
    end

    ---@param lines string[]
    ---@param needle string
    ---@return number
    local function count_matching(lines, needle)
        local n = 0
        for _, line in ipairs(lines) do
            if line:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        if ResolutionStack and ResolutionStack.reset then
            ResolutionStack.reset()
        end
        State.current_phase = "action"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        _G.CARD_DB[BLADE] = {
            name = BLADE,
            card_type = "attachment",
            rank = "basic",
            echo_cost = 2,
            skills = { { name = "Power", level = 1 } },
        }
        _G.CARD_DB[RELIC] = {
            name = RELIC,
            card_type = "relic",
            echo_cost = 4,
            skills = {},
        }

        State.players.player1.echo = 5
        State.players.player1.deck = { "S43 Alpha", "S43 Bravo", "S43 Charlie" }
        State.players.player1.hand = {}
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =========================================================
    -- The vocabulary and the defaults
    -- =========================================================

    -- S53 / CA-30 added `defeat` (the item died with a defeated bearer) and
    -- R-S53-3 added `banish` (Deadly Bargain's un-received kit).
    it("publishes the eight reasons, and 'returned' is spelt out (return is a Lua keyword)", function()
        assert.is_table(EffectRegistry.ITEM_EVENT_REASONS)
        local n = 0
        for _ in pairs(EffectRegistry.ITEM_EVENT_REASONS) do
            n = n + 1
        end
        assert.are.equal(8, n, "the reason vocabulary size")
        local reasons = { "play", "destroy", "returned", "transfer", "swap", "rollback", "defeat", "banish" }
        for _, reason in ipairs(reasons) do
            assert.is_true(
                EffectRegistry.ITEM_EVENT_REASONS[reason] == true,
                "'" .. reason .. "' must be a known item-event reason"
            )
        end
        assert.is_nil(EffectRegistry.ITEM_EVENT_REASONS["return"], "the keyword spelling must not be the key")
    end)

    it("a bare 3-arg equip still books 'play' and a bare unequip books 'destroy' -- the floor", function()
        auto_answer_draw()
        local equipped, destroyed = watch_events()
        make_unit("u1", "player1")

        assert.is_true(EffectRegistry.equip_attachment("u1", BLADE))
        assert.are.equal(1, #equipped())
        assert.are.equal("play", equipped()[1].reason, "the historic call shape keeps its historic meaning")

        assert.is_true(EffectRegistry.unequip_attachment("u1", BLADE))
        assert.are.equal(1, #destroyed())
        assert.are.equal("destroy", destroyed()[1].reason)
    end)

    it("the payloads still carry unit_id / item_name / owner alongside the new reason", function()
        auto_answer_draw()
        local equipped, destroyed = watch_events()
        make_unit("u1", "player1")

        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "swap" })
        EffectRegistry.unequip_attachment("u1", BLADE, nil, { reason = "swap" })

        for _, payload in ipairs({ equipped()[1], destroyed()[1] }) do
            assert.are.equal("u1", payload.unit_id)
            assert.are.equal(BLADE, payload.item_name)
            assert.are.equal("player1", payload.owner)
            assert.are.equal("swap", payload.reason)
        end
    end)

    it("an unknown reason falls back to the direction's default and beacons EXACTLY once", function()
        local lines = capture_prints()
        local equipped, destroyed = watch_events()
        make_unit("u1", "player1")

        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "banana" })
        assert.are.equal("play", equipped()[1].reason, "an equip with a nonsense reason still means 'play'")

        EffectRegistry.unequip_attachment("u1", BLADE, nil, { reason = 7 })
        assert.are.equal("destroy", destroyed()[1].reason, "and a non-string on the unequip still means 'destroy'")

        assert.are.equal(
            2,
            count_matching(lines(), "[EffectRegistry]"),
            "one beacon per bad reason -- silent coercion is how a mis-typed reason ships"
        )
    end)

    it("a nil opts and a nil opts.reason are both legal and both mean the default", function()
        auto_answer_draw()
        local equipped, destroyed = watch_events()
        make_unit("u1", "player1")

        EffectRegistry.equip_attachment("u1", BLADE, nil, {})
        assert.are.equal("play", equipped()[1].reason)
        EffectRegistry.unequip_attachment("u1", BLADE, nil, {})
        assert.are.equal("destroy", destroyed()[1].reason)
    end)

    it("unequip_attachment_at forwards its opts", function()
        local destroyed = select(2, watch_events())
        make_unit("u1", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })

        assert.is_true(EffectRegistry.unequip_attachment_at("u1", 1, BLADE, { reason = "rollback" }))
        assert.are.equal(1, #destroyed())
        assert.are.equal("rollback", destroyed()[1].reason)
    end)

    -- =========================================================
    -- The Hammerhaft gates
    -- =========================================================

    it("a 'transfer' equip on a Hammerhaft seat raises no prompt and draws nothing", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        make_unit("u1", "player1")

        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })

        assert.is_nil(State.pending_decision, "a snapshot transfer is not a PLAY")
        assert.are.equal(0, #State.players.player1.hand)
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("a 'rollback' equip on a Hammerhaft seat raises no prompt -- the refused swap does not pay", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        make_unit("u1", "player1")

        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "rollback" })

        assert.is_nil(State.pending_decision)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it("a 'returned' unequip leaves the seat's echo alone -- Barter's swap is not a destruction", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        make_unit("u1", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })
        State.players.player1.echo = 5

        EffectRegistry.unequip_attachment("u1", BLADE, nil, { reason = "returned" })

        assert.are.equal(5, State.players.player1.echo, "the item went back to the deck; nothing was destroyed")
    end)

    it("a 'destroy' unequip still pays the item's echo cost", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        make_unit("u1", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })
        State.players.player1.echo = 5

        EffectRegistry.unequip_attachment("u1", BLADE, nil, { reason = "destroy" })

        assert.are.equal(7, State.players.player1.echo)
    end)

    it("the destroy handler survives a payload naming a seat State.players does not have", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1 = nil

        assert.has_no.errors(function()
            Events.fire("on_item_destroyed", {
                unit_id = "u1",
                item_name = BLADE,
                owner = "player1",
                reason = "destroy",
            })
        end)
    end)

    -- =========================================================
    -- fire_item_destroyed: the ONE emitter
    -- =========================================================

    it("fire_item_destroyed fires the event and returns true", function()
        local destroyed = select(2, watch_events())

        assert.is_true(EffectRegistry.fire_item_destroyed("u1", BLADE, "player1", "destroy"))
        assert.are.equal(1, #destroyed())
        assert.are.equal(BLADE, destroyed()[1].item_name)
        assert.are.equal("player1", destroyed()[1].owner)
        assert.are.equal("destroy", destroyed()[1].reason)
    end)

    it("fire_item_destroyed on a RELIC fires nothing and returns false", function()
        local destroyed = select(2, watch_events())

        assert.is_false(EffectRegistry.fire_item_destroyed("u1", RELIC, "player1", "destroy"))
        assert.are.equal(0, #destroyed(), "a relic is never an 'item you own' for Hammerhaft's purposes")
    end)

    it("fire_item_destroyed normalises an unknown reason to 'destroy', with one beacon", function()
        local lines = capture_prints()
        local destroyed = select(2, watch_events())

        assert.is_true(EffectRegistry.fire_item_destroyed("u1", BLADE, "player1", "banana"))
        assert.are.equal("destroy", destroyed()[1].reason)
        assert.are.equal(1, count_matching(lines(), "[EffectRegistry]"))
    end)

    it('there is exactly ONE Events.fire("on_item_destroyed" in lua/', function()
        -- The whole point of the new emitter: a second textual site is a second
        -- place a reason can be forgotten.
        local n = 0
        local files = {
            "lua/effects/registry.lua",
            "lua/effects/legacies.lua",
            "lua/effects/spells.lua",
            "lua/effects/spells_swift.lua",
            "lua/effects/skills.lua",
            "lua/combat.lua",
            "lua/phases.lua",
            "lua/endgame.lua",
        }
        for _, path in ipairs(files) do
            local fh = io.open(path, "r")
            if fh then
                local src = fh:read("*a")
                fh:close()
                local idx = 1
                while true do
                    local s, e = src:find('Events.fire("on_item_destroyed"', idx, true)
                    if not s then
                        break
                    end
                    n = n + 1
                    idx = e + 1
                end
            end
        end
        assert.are.equal(1, n, "on_item_destroyed must have exactly one emitter, and it is fire_item_destroyed")
    end)

    -- =========================================================
    -- The Umberland Lantern, which used to fire NEITHER event
    -- =========================================================

    it("an ELITE Lantern bearer: the equip fires on_item_equipped and gets Flying but NOT Phasing", function()
        auto_answer_draw()
        local equipped = watch_events()
        _G.CARD_DB["S43 Elite"] = { name = "S43 Elite", card_type = "unit", rank = "elite", skills = {} }
        make_unit("u1", "player1", "S43 Elite")

        assert.is_true(EffectRegistry.equip_attachment("u1", "Umberland Lantern", nil, { reason = "play" }))

        assert.is_true(State.units.u1.spirit_type, "the bearer is a Spirit")
        assert.is_truthy(EffectRegistry.has_skill("u1", "Flying"), "elite or lower gains Flying")
        assert.is_falsy(
            EffectRegistry.has_skill("u1", "Phasing"),
            "ONLY a basic gains Phasing -- the generic merge loop must not grant the printed one"
        )
        assert.are.equal(1, #equipped(), "and the Lantern's equip finally fires the event at all")
        assert.are.equal("play", equipped()[1].reason)
    end)

    it("a BASIC Lantern bearer gets both Flying and Phasing, exactly once each", function()
        auto_answer_draw()
        _G.CARD_DB["S43 Basic"] = { name = "S43 Basic", card_type = "unit", rank = "basic", skills = {} }
        make_unit("u1", "player1", "S43 Basic")

        assert.is_true(EffectRegistry.equip_attachment("u1", "Umberland Lantern", nil, { reason = "play" }))

        assert.is_truthy(EffectRegistry.has_skill("u1", "Flying"))
        assert.is_truthy(EffectRegistry.has_skill("u1", "Phasing"))
        local flying = 0
        for _, s in ipairs(State.units.u1.skills) do
            if type(s) == "table" and s.name == "Flying" then
                flying = flying + 1
            end
        end
        assert.are.equal(1, flying, "the Lantern arm and the generic loop must not both grant it")
    end)

    it("a Lantern unequip pays 3 echo, and an unmarked Flying from ANOTHER source survives", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        _G.CARD_DB["S43 Elite"] = { name = "S43 Elite", card_type = "unit", rank = "elite", skills = {} }
        make_unit("u1", "player1", "S43 Elite")
        EffectRegistry.equip_attachment("u1", "Umberland Lantern", nil, { reason = "transfer" })
        -- An unmarked grant: written by a build that predates provenance
        -- markers, or by any other source that never stamped granted_by. The
        -- generic un-grant loop's `_remove_unmarked_grant` fallback would eat
        -- it; the Lantern's own provenance walk must not.
        table.insert(State.units.u1.skills, { name = "Flying", level = 1 })
        State.players.player1.echo = 5

        assert.is_true(EffectRegistry.unequip_attachment("u1", "Umberland Lantern", nil, { reason = "destroy" }))

        assert.are.equal(8, State.players.player1.echo, "the Lantern's echo_cost is 3 and it finally pays out")
        assert.is_truthy(
            EffectRegistry.has_skill("u1", "Flying"),
            "the OTHER source's Flying is not the Lantern's to strip"
        )
        assert.is_falsy(EffectRegistry.has_skill("u1", "Phasing"))
        assert.is_nil(State.units.u1.spirit_type)
    end)

    it("a Lantern unequip still hands the physical card back to its caller", function()
        _G.CARD_DB["S43 Elite"] = { name = "S43 Elite", card_type = "unit", rank = "elite", skills = {} }
        make_unit("u1", "player1", "S43 Elite")
        EffectRegistry.equip_attachment("u1", "Umberland Lantern", "lantern_card", { reason = "transfer" })

        local ok, guid = EffectRegistry.unequip_attachment("u1", "Umberland Lantern", nil, { reason = "destroy" })

        assert.is_true(ok)
        assert.are.equal("lantern_card", guid, "the Lantern is not the one item whose card never reaches the discard")
        assert.are.same({}, State.units.u1.attachments)
    end)

    -- =========================================================
    -- The floors this change must not move
    -- =========================================================

    it("unequipping an item the unit does NOT carry fires nothing, whatever the opts say", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local destroyed = select(2, watch_events())
        make_unit("u1", "player1")
        State.players.player1.echo = 5

        assert.is_false(EffectRegistry.unequip_attachment("u1", BLADE, nil, { reason = "destroy" }))

        assert.are.equal(0, #destroyed(), "nothing came off, so nothing was destroyed")
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("equipping a RELIC fires no on_item_equipped, reason or no reason", function()
        local equipped = watch_events()
        make_unit("u1", "player1")

        assert.is_true(EffectRegistry.equip_attachment("u1", RELIC, nil, { reason = "play" }))

        assert.are.equal(0, #equipped())
    end)

    it("rehydrate_after_load draws nothing and raises no prompt for a Hammerhaft seat with items", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        make_unit("u1", "player1")
        State.units.u1.attachments = { BLADE }
        State.players.player1.hand = {}

        EffectRegistry.rehydrate_after_load()

        assert.are.equal(0, #State.players.player1.hand, "a reload is not a play")
        assert.are.equal(3, #State.players.player1.deck)
        assert.is_nil(State.pending_decision)
        assert.are.equal(0, #State._decision_queue)
    end)

    -- =========================================================
    -- transfer_attachments
    -- =========================================================

    it("transfer_attachments moves an item with reason 'transfer' on BOTH halves", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local equipped, destroyed = watch_events()
        make_unit("u1", "player1")
        make_unit("u2", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })
        State.players.player1.echo = 5

        assert.are.same({ BLADE }, EffectRegistry.transfer_attachments("u1", "u2"))

        assert.are.equal(1, #destroyed())
        assert.are.equal("transfer", destroyed()[1].reason)
        assert.are.equal(2, #equipped(), "the seed equip and the transfer's own")
        assert.are.equal("transfer", equipped()[2].reason)
        assert.are.equal(5, State.players.player1.echo, "a transfer pays nothing")
        assert.is_nil(State.pending_decision, "and prompts nothing")
    end)

    it("the slot-full fallback IS a destruction: one on_item_destroyed with reason 'destroy'", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local destroyed = select(2, watch_events())
        make_unit("u1", "player1")
        make_unit("u2", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, nil, { reason = "transfer" })
        -- u2's only item slot is already taken, so the transfer cannot land and
        -- the item goes to the owner's discard instead.
        EffectRegistry.equip_attachment("u2", BLADE, nil, { reason = "transfer" })
        State.players.player1.echo = 5
        State.players.player1.discard = {}

        assert.are.same({}, EffectRegistry.transfer_attachments("u1", "u2"), "the slot was full")

        assert.are.same({ BLADE }, State.players.player1.discard, "PRECONDITION: the item was discarded")
        -- TWO events: the transfer's own unequip (reason `transfer`, which
        -- Hammerhaft ignores) and then the discard, which is a real
        -- destruction. The net for a Hammerhaft seat is ONE payout.
        assert.are.equal(2, #destroyed())
        assert.are.equal("transfer", destroyed()[1].reason, "the unequip that opened the move is not a destruction")
        assert.are.equal("destroy", destroyed()[2].reason, "but the push to the discard is")
        assert.are.equal(BLADE, destroyed()[2].item_name)
        assert.are.equal("u1", destroyed()[2].unit_id, "fired for the unit it came OFF")
        assert.are.equal(7, State.players.player1.echo, "so the seat is paid exactly once, at cost 2")
    end)

    it("the slot-full fire lands AFTER both halves of the discard, as a listener sees it", function()
        -- 🔴 THE ORDER IS THE CLAIM, and it was asserted only in a comment until
        -- this example existed. `on_item_destroyed` is a payout trigger
        -- (Hammerhaft's Heritage) and a real handler can read the pile: fired
        -- ABOVE the logical insert, `State.players[owner].discard` does not yet
        -- contain the item, so a handler that counts its own discard -- or one
        -- that keys a physical move off the pile's height, which is exactly what
        -- `Bridge.move_attachment_card_to_discard` does -- measures the wrong
        -- state. Asserted from INSIDE the listener; an assertion after the call
        -- returns cannot tell the two orders apart.
        local dispatched = {}
        _G.Bridge = {
            move_attachment_card_to_discard = function(owner, name, anchor, guid)
                table.insert(dispatched, { owner = owner, name = name, anchor = anchor, guid = guid })
            end,
        }

        local seen
        Events.on("on_item_destroyed", function(data)
            if data.reason ~= "destroy" then
                return
            end
            -- Snapshotted, not asserted here: an assertion that throws inside an
            -- Events.fire propagates out of transfer_attachments and the failure
            -- reads as a crash rather than as an ordering claim.
            local discard = State.players[data.owner] and State.players[data.owner].discard or {}
            local in_pile = 0
            for _, c in ipairs(discard) do
                if c == data.item_name then
                    in_pile = in_pile + 1
                end
            end
            seen = { in_pile = in_pile, dispatches = #dispatched }
        end, { source_id = "s43_order_watch" })

        make_unit("u1", "player1")
        make_unit("u2", "player1")
        EffectRegistry.equip_attachment("u1", BLADE, "blade_card", { reason = "transfer" })
        EffectRegistry.equip_attachment("u2", BLADE, "other_card", { reason = "transfer" })
        State.players.player1.discard = {}

        assert.are.same({}, EffectRegistry.transfer_attachments("u1", "u2"), "PRECONDITION: the slot was full")

        assert.is_not_nil(seen, "PRECONDITION: the destroy event fired at all")
        assert.are.equal(1, seen.in_pile, "the LOGICAL discard insert must already have happened when this fires")
        assert.are.equal(1, seen.dispatches, "and so must the PHYSICAL dispatch")
        assert.are.equal("blade_card", dispatched[1].guid, "with the GUID the unequip handed back")
    end)
end)
