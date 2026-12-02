-- S43 / CA-50 Stage C — the defeat sweep fires the destroy event, and every
-- phases/endgame call site says WHY it moved an item.
--
-- The defect, measured live in S42: Hammerhaft's Heritage pays echo on
-- `on_item_destroyed` and draws on `on_item_equipped`, and the engine has ONE
-- emitter for each, fired by `EffectRegistry.unequip_attachment` /
-- `equip_attachment` on EVERY non-relic call. Of the 30 production call sites
-- only 4 are plays and only 3 are destroys — so a Hammerhaft seat is paid for a
-- Barter return-to-deck and draws on a refused swap's rollback re-equip. And the
-- two most canonical destroys — this file's defeat sweep and Gift of Flesh —
-- push items straight to the discard WITHOUT going through
-- `unequip_attachment`, so they fire nothing at all.
--
-- This file owns the Stage C half of the fix:
--
--   * `lua/combat.lua`'s defeat sweep calls the NEW `EffectRegistry.
--     fire_item_destroyed(unit_id, name, owner, "destroy")` per non-relic item,
--     over a SNAPSHOT of the attachment list taken before the loop.
--   * `lua/phases.lua`, `lua/endgame.lua` and `lua/test_harness.lua` pass an
--     explicit `opts.reason` at every equip/unequip.
--
-- 🔴 EXPECTED RED UNTIL STAGE A LANDS. `EffectRegistry.fire_item_destroyed`,
-- the `opts.reason` normaliser and Hammerhaft's two reason gates all live in
-- `lua/effects/registry.lua` / `lua/effects/legacies.lua`, which another agent
-- owns. Every assertion below that names an ECHO PAYMENT or a
-- `hammerhafts_heritage_draw` prompt is red until those land; the reason-census
-- block at the bottom pins THIS stage's own edits and is green on its own.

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
require("endgame")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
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

local UNIT = "S43 Fighter"
local ITEM2 = "S43 Hand Axe" -- echo_cost 2
local ITEM3 = "S43 Warhammer" -- echo_cost 3
local RELIC = "S43 Crown" -- echo_cost 5, card_type "relic"

describe("S43 / CA-50 Stage C", function()
    ---Every printToAll line this test produced.
    local lines
    ---Every card name handed to Bridge.move_attachment_card_to_discard, in order.
    local moved_cards

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()

        _G.CARD_DB = _G.CARD_DB or {}
        _G.CARD_DB[UNIT] = { name = UNIT, card_type = "unit", echo_cost = 4, rank = "basic" }
        _G.CARD_DB[ITEM2] = { name = ITEM2, card_type = "attachment", echo_cost = 2 }
        _G.CARD_DB[ITEM3] = { name = ITEM3, card_type = "attachment", echo_cost = 3 }
        _G.CARD_DB[RELIC] = { name = RELIC, card_type = "relic", echo_cost = 5 }

        lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end

        -- The physical half is not what this file is about, and the real
        -- primitives scan getAllObjects. Stubbed on the snapshotted module
        -- table, so _tts_mock.restore puts every one of them back.
        --
        -- The card names are RECORDED rather than dropped, so the ordering
        -- example below can ask, from inside the listener, whether the physical
        -- dispatch for THIS item has already happened.
        moved_cards = {}
        Bridge.move_attachment_card_to_discard = function(_owner, card_name)
            table.insert(moved_cards, card_name)
            return true
        end
        Bridge.move_card_to_discard = function() end
        Bridge.move_card_to_banish = function() end
        Bridge.move_card_to_seeker_zone = function() end
        Bridge.move_card_to_attachment_slot = function() end
        Bridge.return_standee_to_origin = function() end
        Bridge.return_relic_to_deck = function() end
        Bridge.attach_relic_to_unit = function() end
        Bridge.spawn_husk = function() end
        -- No Deck object in this file: take Phases.draw_card's documented
        -- "no Bridge at all" arm rather than its deck-box mirror.
        Bridge.draw_card = nil

        State._decision_auto_resolver = nil
    end)

    after_each(function()
        _G.CARD_DB[UNIT] = nil
        _G.CARD_DB[ITEM2] = nil
        _G.CARD_DB[ITEM3] = nil
        _G.CARD_DB[RELIC] = nil
    end)

    ---Seed one unit through the sanctioned test path.
    ---@param uid string
    ---@param owner string
    ---@param opts table|nil
    ---@return string
    local function seed(uid, owner, opts)
        opts = opts or {}
        State.add_test_unit({
            unit_id = uid,
            owner = owner,
            card_name = opts.card_name or UNIT,
            position = opts.position or { 0, 1, 0 },
            attachments = opts.attachments or {},
            skills = opts.skills or {},
            health = opts.health or 0,
            max_health = opts.max_health or 5,
        })
        if opts.skills then
            EffectRegistry.register_unit_skills(uid)
        end
        return uid
    end

    ---@param list string[]
    ---@param name string
    ---@return integer
    local function count_in(list, name)
        local n = 0
        for _, v in ipairs(list or {}) do
            if v == name then
                n = n + 1
            end
        end
        return n
    end

    ---@param pattern string
    ---@return boolean
    local function any_line_matches(pattern)
        for _, l in ipairs(lines) do
            if l:find(pattern, 1, true) then
                return true
            end
        end
        return false
    end

    -- =========================================================
    -- 1. The defeat sweep fires on_item_destroyed (lua/combat.lua)
    -- =========================================================

    describe("the defeat sweep", function()
        it("pays a Hammerhaft owner the cost of the item its dying unit carried", function()
            -- 🔴 THE HEADLINE. Today the sweep pushes the item straight into
            -- player.discard and fires nothing at all, so the most canonical
            -- "an item you own is destroyed" in the game pays zero.
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43_bearer", "player1", { attachments = { ITEM2 } })
            State.players.player1.echo = 0

            Combat.process_defeat("s43_bearer", nil)

            assert.are.equal(
                2,
                State.players.player1.echo,
                "the printed text is 'whenever an item you own is destroyed, gain echo equal to its cost' — "
                    .. "a unit dying with its item is the canonical destroy"
            )
        end)

        it("pays for BOTH items of a two-slot bearer, and both names reach the owner's discard", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43_maa", "player1", {
                attachments = { ITEM2, ITEM3 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.players.player1.echo = 0

            Combat.process_defeat("s43_maa", nil)

            assert.are.equal(5, State.players.player1.echo, "2 + 3 — one event per item, not one per defeat")
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM2))
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM3))
        end)

        it("pays the DYING unit's owner, never the opponent's Hammerhaft", function()
            -- BOTH seats carry the legacy, so "player2 got nothing" cannot pass
            -- by the event simply never firing — player1 is the positive
            -- control in the same run.
            Legacies.register("player1", "Hammerhaft's Heritage")
            Legacies.register("player2", "Hammerhaft's Heritage")
            seed("s43_p1_bearer", "player1", { attachments = { ITEM2 } })
            State.players.player1.echo = 0
            State.players.player2.echo = 0

            Combat.process_defeat("s43_p1_bearer", nil)

            assert.are.equal(2, State.players.player1.echo, "positive control: the owning seat is paid")
            assert.are.equal(
                0,
                State.players.player2.echo,
                "'an item YOU own' — the payload owner is the dying unit's seat, and the handler's own "
                    .. "data.owner ~= player_key early return is what enforces it"
            )
        end)

        it("pays nothing for a relic and everything for the item beside it", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43_carrier", "player1", {
                attachments = { RELIC, ITEM2 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            State.players.player1.echo = 0

            Combat.process_defeat("s43_carrier", nil)

            assert.are.equal(
                2,
                State.players.player1.echo,
                "a relic is not an item: it returns to the relic deck rather than being destroyed, and the "
                    .. "emitter is relic-gated inside. 7 here would mean the gate was skipped"
            )
            assert.are.equal(0, count_in(State.players.player1.discard, RELIC), "and the relic never hits the discard")
        end)

        it("still pays when the unit is BANISHED rather than discarded", function()
            -- Reaper's Edge banishes non-Seeker enemies its bearer defeats. The
            -- unit CARD goes to banish; its items still go to the discard, so
            -- they are still destroyed.
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43_reaper", "player2", { attachments = { "Reaper's Edge" }, health = 5 })
            seed("s43_banished", "player1", { attachments = { ITEM2 } })
            State.players.player1.echo = 0

            Combat.process_defeat("s43_banished", "s43_reaper")

            assert.are.equal(1, count_in(State.players.player1.banish, UNIT), "precondition: the unit was banished")
            assert.are.equal(2, State.players.player1.echo, "the banish branch destroys the items exactly as well")
        end)

        it("a listener that THROWS does not truncate the sweep, and says so once per item", function()
            -- 🔴 _finalize_defeat runs INSIDE the continuation drain's pcall
            -- (combat.lua ~1625-1642). A throw here is CAUGHT by the drain,
            -- which then re-advances — so an unguarded fire would silently cut
            -- the rest of the defeat short (no removal from State.units, no
            -- engagement cleanup), not merely lose the event. Hence a pcall PER
            -- ITEM.
            local seen = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(seen, data.item_name)
                error("simulated broken listener")
            end, { source_id = "s43_throwing_listener" })
            seed("s43_thrower", "player1", {
                attachments = { ITEM2, ITEM3 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            local completed = 0

            Combat.process_defeat("s43_thrower", nil, function()
                completed = completed + 1
            end)

            assert.are.same({ ITEM2, ITEM3 }, seen, "the second item must still be offered after the first threw")
            assert.is_nil(State.units["s43_thrower"], "and the defeat completes: the unit is gone")
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM2))
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM3))
            assert.are.equal(1, completed, "not zero (truncated) and not twice (the S19 double-side-effect shape)")
            assert.is_true(any_line_matches("[Combat]"), "a swallowed listener fault must be diagnosable")
            Events.off("s43_throwing_listener")
        end)

        -- 🔴 F7. THE FIRE SITS AFTER BOTH HALVES OF THE DISCARD, and the order
        -- is a contract rather than an accident: a listener asked "is this item
        -- destroyed yet?" must be able to read the answer off the game state.
        -- Hammerhaft only adds echo, but Runefold-style effects that inspect the
        -- discard, or anything that re-Reforges what just died, need the item to
        -- be THERE. Asserted from INSIDE the handler, because after the sweep
        -- returns every ordering looks identical.
        it("fires only after the item has reached BOTH discards — logical and physical", function()
            local observed = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(observed, {
                    item = data.item_name,
                    in_discard = count_in(State.players[data.owner].discard, data.item_name),
                    card_moved = count_in(moved_cards, data.item_name),
                })
            end, { source_id = "s43_ordering_listener" })
            seed("s43_ordered", "player1", {
                attachments = { ITEM2, ITEM3 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })

            Combat.process_defeat("s43_ordered", nil)

            assert.are.equal(2, #observed, "PRECONDITION: one event per item")
            for _, o in ipairs(observed) do
                assert.are.equal(1, o.in_discard, o.item .. " must already be in the owner's discard list")
                assert.are.equal(1, o.card_moved, o.item .. "'s physical card must already be on its way")
            end
            Events.off("s43_ordering_listener")
        end)

        it("a listener that mutates the attachment list mid-sweep cannot make the sweep skip an item", function()
            -- The reason the sweep walks a SNAPSHOT. `ipairs(unit.attachments)`
            -- over a list a listener shortens stops early: removing index 2
            -- while the loop sits on index 1 ends the walk, and the second item
            -- is never discarded. (`EffectRegistry.unequip_attachment` is the
            -- natural way for a listener to do this; the bare table.remove here
            -- is the same mutation without that primitive's own re-entrant
            -- on_item_destroyed.)
            local seen = {}
            Events.on("on_item_destroyed", function(data)
                table.insert(seen, data.item_name)
                local u = State.units[data.unit_id]
                if u and u.attachments and #u.attachments > 1 then
                    table.remove(u.attachments, 2)
                end
            end, { source_id = "s43_mutating_listener" })
            seed("s43_mutated", "player1", {
                attachments = { ITEM2, ITEM3 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })

            Combat.process_defeat("s43_mutated", nil)

            assert.are.same({ ITEM2, ITEM3 }, seen, "both items must be offered — this is what the snapshot buys")
            assert.are.equal(1, count_in(State.players.player1.discard, ITEM2))
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, ITEM3),
                "the second item is still destroyed even though the listener took it off the live list"
            )
            Events.off("s43_mutating_listener")
        end)

        it("pays exactly once on the async path when an on-defeat handler defers", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43_async", "player1", { attachments = { ITEM2 } })
            State.players.player1.echo = 0

            local release
            Events.on("on_unit_defeated", function(data)
                table.insert(data.continuations, function(done)
                    release = done
                end)
            end, { source_id = "s43_deferring_probe" })

            local completed = 0
            Combat.process_defeat("s43_async", nil, function()
                completed = completed + 1
            end)

            assert.is_function(release, "precondition: the handler got a real channel to defer on")
            assert.are.equal(0, State.players.player1.echo, "the sweep has not run yet — it lives past the drain")
            assert.are.equal(0, completed)

            release()

            assert.are.equal(2, State.players.player1.echo)
            assert.are.equal(1, completed)

            release()

            assert.are.equal(2, State.players.player1.echo, "a second done() must not re-run the sweep")
            assert.are.equal(1, completed)
            Events.off("s43_deferring_probe")
        end)
    end)

    -- =========================================================
    -- 2. The deploy flow (lua/phases.lua)
    -- =========================================================

    describe("the deploy sub-phase", function()
        local saved_bridge, saved_ui, saved_equip, saved_unequip, saved_unequip_at

        before_each(function()
            saved_bridge = _G.Bridge
            saved_ui = _G.UI_Engine
            _G.Bridge = {
                hide_reinforcement_anchors = function() end,
                show_attack_target_buttons = function() end,
                clear_unit_buttons = function() end,
                return_bid_card_to_hand = function() end,
                move_card_to_attachment_slot = function() end,
                get_base_radius = function()
                    return 0
                end,
                within_rim = function(a, b, range)
                    local ua, ub = State.units[a], State.units[b]
                    if not ua or not ub then
                        return false
                    end
                    return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= range + 0.001
                end,
                get_deployable_cards = function()
                    return {}
                end,
            }
            _G.UI_Engine = { update = function() end }
            saved_equip = EffectRegistry.equip_attachment
            saved_unequip = EffectRegistry.unequip_attachment
            saved_unequip_at = EffectRegistry.unequip_attachment_at

            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
        end)

        after_each(function()
            EffectRegistry.equip_attachment = saved_equip
            EffectRegistry.unequip_attachment = saved_unequip
            EffectRegistry.unequip_attachment_at = saved_unequip_at
            _G.Bridge = saved_bridge
            _G.UI_Engine = saved_ui
        end)

        ---The pending decision OR any queued one of this type. The draw prompt
        ---is raised with `rescue_on_clobber`, precisely because the deploy flow
        ---raises its own next prompt immediately after the equip — so it can
        ---legitimately be sitting on the queue rather than on screen.
        ---@param dtype string
        ---@return table|nil
        local function find_decision(dtype)
            if State.pending_decision and State.pending_decision.type == dtype then
                return State.pending_decision
            end
            for _, e in ipairs(State._decision_queue or {}) do
                if e.type == dtype then
                    return e
                end
            end
            return nil
        end

        ---@param uid string
        ---@param i integer
        ---@return string|nil
        local function bound(uid, i)
            return EffectRegistry.attachment_guid(State.units[uid], i)
        end

        it("PLAYING an item from hand raises the may-draw prompt instead of drawing outright", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local target = seed("s43_dep_t", "player1", { health = 5 })
            State.players.player1.hand = { ITEM2 }
            State.players.player1.deck = { "S43 Alpha", "S43 Bravo" }
            State.players.player1.echo = 9

            Phases._deploy_equip_execute("player1", ITEM2, target, nil)

            assert.are.same({ ITEM2 }, State.units[target].attachments, "precondition: the equip landed")
            -- S126: the July 2026 FAQ p24, WILL OF THE FORGE ("After all cards
            -- have been played (meaning, after staging).") moves the deploy
            -- phase's offer to the seat's finish. No offer at the equip; "done"
            -- raises it (S43's "a choice, not a draw" still holds). Here the
            -- equip spent the only item in hand, so the auto-skip finished the
            -- seat and the offer is already up.
            assert.are.equal(2, #State.players.player1.deck, "nothing drawn at the equip")
            if State.pending_decision and State.pending_decision.type == "deploy_equip_select" then
                State.resolve_decision("done")
            end
            local d = State.pending_decision
            assert.is_table(d, "'you MAY draw a card' is a choice — the engine drew unconditionally before S43")
            assert.are.equal("hammerhafts_heritage_draw", d.type)
            assert.are.equal("player1", d.player_key)
            assert.are.equal(ITEM2, d.context and d.context.item_name)
            assert.are.equal(2, #State.players.player1.deck, "and nothing is drawn until the seat says yes")

            State.resolve_decision({ draw = true })

            assert.are.equal(1, #State.players.player1.deck)
            assert.are.equal(1, count_in(State.players.player1.hand, "S43 Alpha"))
        end)

        -- 🔴 THE REASON `opts.queue` IS NARROW (S43 fix round 1). Three of the
        -- ~20 `_prompt_deploy_equip` callers run from the OBJECT-DROP path,
        -- where `deploy_equip_select` is still LIVE in the slot: main.lua
        -- dispatches `onObjectDrop` on `State.pending_decision` and never
        -- resolves it. Those re-prompts genuinely rely on the clobber. Switching
        -- the whole function to `State.enqueue_decision` would leave the STALE
        -- panel on screen with an identical duplicate queued behind it — and
        -- `State.pending_decision.type` would still read "deploy_equip_select",
        -- so only the queue depth can tell the two apart.
        it("a drop-path refusal REPLACES the live panel rather than queueing a duplicate", function()
            local target = seed("s43_drop_t", "player1", { health = 5 })
            State.players.player1.hand = { ITEM2 }
            State.players.player1.echo = 0 -- cannot afford ITEM2 (cost 2)

            Phases._prompt_deploy_equip("player1")
            assert.are.equal("deploy_equip_select", State.pending_decision.type, "precondition: the panel is up")

            Phases._deploy_equip_drop("player1", ITEM2, nil)

            assert.are.equal("deploy_equip_select", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue, "one panel, not two")

            -- The other drop-path arm: a drop the seat CAN afford, onto a board
            -- with no legal target (the only unit's single item slot is full).
            State.players.player1.echo = 9
            EffectRegistry.equip_attachment(target, ITEM3, nil, { reason = "play" })
            Phases._deploy_equip_drop("player1", ITEM2, nil)

            assert.are.equal("deploy_equip_select", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue, "still one panel")
        end)

        it("opts.queue is the ONLY thing that changes the auto-skip", function()
            -- The differential for the `queue and …` in `prompt_live`. A live
            -- prompt suppresses the hand-off ONLY in queue mode; a plain caller
            -- that finds the slot occupied (every drop-path re-prompt does)
            -- must still end a turn with nothing left in it, exactly as before
            -- S43. Without this, widening the guard to "any live prompt" is
            -- inert across the whole suite and reads as equivalent.
            seed("s43_gate_t", "player1", { health = 5 })
            State.players.player1.hand = { ITEM2 }
            Phases._prompt_deploy_equip("player1")
            assert.are.equal("deploy_equip_select", State.pending_decision.type, "precondition: a prompt is live")

            State.players.player1.hand = {} -- nothing to play, nothing to swap
            Phases._prompt_deploy_equip("player1")

            assert.are.equal(
                "deploy_select",
                State.pending_decision.type,
                "the auto-skip still hands the seat off for a NON-queue caller"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("a deploy SWAP between two bearers raises nothing and pays nothing", function()
            -- A swap is neither a play nor a destroy: both items stay in the
            -- game, on the same side of the table. Before S43 it fired two
            -- on_item_destroyed and two on_item_equipped — four events, so a
            -- Hammerhaft seat drew twice and was paid twice for moving its own
            -- kit between two of its own units.
            Legacies.register("player1", "Hammerhaft's Heritage")
            local a = seed("s43_sw_a", "player1", { position = { 0, 1, 0 }, attachments = { ITEM2 }, health = 5 })
            local b = seed("s43_sw_b", "player1", { position = { 0.5, 1, 0 }, attachments = { ITEM3 }, health = 5 })
            State.players.player1.hand = {}
            State.players.player1.deck = { "S43 Alpha", "S43 Bravo" }
            State.players.player1.echo = 0

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ ITEM3 }, State.units[a].attachments, "precondition: the swap happened")
            assert.are.same({ ITEM2 }, State.units[b].attachments)
            assert.is_nil(find_decision("hammerhafts_heritage_draw"), "nothing was PLAYED")
            assert.are.equal(2, #State.players.player1.deck, "so nothing is drawn")
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(0, State.players.player1.echo, "and nothing was DESTROYED, so no echo is paid")
        end)

        it("a REFUSED swap's rollback fires nothing and restores both loadouts AND both bindings", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local a = seed("s43_rb_a", "player1", { position = { 0, 1, 0 }, health = 5 })
            local b = seed("s43_rb_b", "player1", { position = { 0.5, 1, 0 }, health = 5 })
            assert.is_true(saved_equip(a, ITEM2, "cardA"), "precondition: A holds a bound item")
            assert.is_true(saved_equip(b, ITEM3, "cardB"), "precondition: B holds a bound item")
            State.players.player1.hand = {}
            State.players.player1.deck = { "S43 Alpha", "S43 Bravo" }
            State.players.player1.echo = 0

            -- Inject the refusal the rollback needs. 🔴 The double MUST forward
            -- `opts` — a 3-arg passthrough would make the rollback's re-equips
            -- default to reason "play" and this test would measure the stub.
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid, opts)
                calls = calls + 1
                if calls == 2 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid, opts)
            end

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.same({ ITEM2 }, State.units[a].attachments, "precondition: the names rolled back")
            assert.are.same({ ITEM3 }, State.units[b].attachments)
            assert.are.equal("cardA", bound(a, 1), "and so did the bindings")
            assert.are.equal("cardB", bound(b, 1))
            assert.is_nil(find_decision("hammerhafts_heritage_draw"), "a rollback re-equip is not a play")
            assert.are.equal(2, #State.players.player1.deck)
            assert.are.equal(0, State.players.player1.echo, "and a rollback unequip is not a destroy")
        end)

        it("the duplicate-name rollback unequips the RECORDED index, with reason 'rollback'", function()
            -- S27 C6's shape, re-pinned because S43 threads an opts table
            -- through the same two-call fallback. `unequip_attachment_at` and
            -- its by-name fallback must share ONE opts table: a rollback that
            -- falls back must not silently re-label itself a destroy.
            local a = seed("s43_dup_a", "player1", {
                position = { 0, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
                health = 5,
            })
            local b = seed("s43_dup_b", "player1", { position = { 0.5, 1, 0 }, health = 5 })
            assert.is_true(saved_equip(a, ITEM3, "cardKept"), "precondition: A holds an ITEM3 of its own")
            assert.is_true(saved_equip(a, ITEM2, "cardA"), "precondition: and the item it is about to trade")
            assert.is_true(saved_equip(b, ITEM3, "cardB"), "precondition: B's item shares A's kept item's NAME")
            State.deploy_state.swapped.player1["cardKept"] = true

            local at_calls = {}
            EffectRegistry.unequip_attachment_at = function(uid, index, name, opts)
                table.insert(at_calls, { uid = uid, index = index, name = name, reason = opts and opts.reason })
                return saved_unequip_at(uid, index, name, opts)
            end
            local calls = 0
            EffectRegistry.equip_attachment = function(uid, name, guid, opts)
                calls = calls + 1
                if calls == 2 then
                    return false, "slot full"
                end
                return saved_equip(uid, name, guid, opts)
            end

            Phases._deploy_swap_execute("player1", a, b)

            assert.are.equal(1, #at_calls, "exactly one entry was created before the refusal, so exactly one comes off")
            assert.are.equal(a, at_calls[1].uid)
            assert.are.equal(2, at_calls[1].index, "the position _place recorded, not the first name match (index 1)")
            assert.are.equal("rollback", at_calls[1].reason)
            assert.are.equal("cardKept", bound(a, 1), "so A's own copy survives")
            assert.are.equal("cardA", bound(a, 2), "and A's traded item comes home still bound to its own card")
        end)
    end)

    -- =========================================================
    -- 3. The reason census — this stage's own edits
    -- =========================================================
    --
    -- Stage D's source-scan fence will demand a reason on EVERY production call.
    -- These pin the reason each Stage C site actually chose, so a later edit
    -- cannot quietly re-label one. They are green on Stage C's edits alone:
    -- nothing here needs Stage A.

    describe("the reason census", function()
        local saved_equip, saved_unequip
        local equips, unequips

        before_each(function()
            equips, unequips = {}, {}
            saved_equip = EffectRegistry.equip_attachment
            saved_unequip = EffectRegistry.unequip_attachment
            EffectRegistry.equip_attachment = function(uid, name, guid, opts)
                table.insert(equips, { uid = uid, name = name, reason = opts and opts.reason })
                return saved_equip(uid, name, guid, opts)
            end
            EffectRegistry.unequip_attachment = function(uid, name, index, opts)
                table.insert(unequips, { uid = uid, name = name, reason = opts and opts.reason })
                return saved_unequip(uid, name, index, opts)
            end
        end)

        after_each(function()
            EffectRegistry.equip_attachment = saved_equip
            EffectRegistry.unequip_attachment = saved_unequip
        end)

        ---@param list table[]
        ---@param name string
        ---@return table|nil
        local function entry_for(list, name)
            for _, e in ipairs(list) do
                if e.name == name then
                    return e
                end
            end
            return nil
        end

        it("the deploy equip from hand is a PLAY", function()
            local target = seed("s43_rc_play", "player1", { health = 5 })
            State.players.player1.hand = { ITEM2 }
            State.players.player1.echo = 9
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }

            Phases._deploy_equip_execute("player1", ITEM2, target, nil)

            assert.are.equal("play", (entry_for(equips, ITEM2) or {}).reason)
        end)

        it("the Everkeep Reliquary exchange is a TRANSFER on both halves", function()
            -- Relic sites get a reason purely so the Stage D fence can demand
            -- one on EVERY call; the relic gate inside the emitters means it
            -- changes nothing at runtime.
            local uid = seed("s43_rc_ek", "player1", { attachments = { "Everkeep Reliquary" }, health = 5 })
            State.relic_display = { RELIC }
            State.relic_deck = {}

            Phases._prompt_relic_swap(uid, "Everkeep Reliquary")
            assert.are.equal("everkeep_reliquary", State.pending_decision and State.pending_decision.type)

            State.resolve_decision({ relic_name = RELIC })

            local off = entry_for(unequips, "Everkeep Reliquary")
            local on = entry_for(equips, RELIC)
            assert.is_table(off, "precondition: the Reliquary came off")
            assert.is_table(on, "precondition: the picked relic went on")
            assert.are.equal("transfer", off.reason)
            assert.are.equal("transfer", on.reason)
        end)

        it("the endgame relic claim is a TRANSFER", function()
            local uid = seed("s43_rc_claim", "player1", { health = 5, position = { 0, 1, 0 } })
            local husk = State.add_test_husk({ husk_id = "s43_rc_husk", position = { 0.5, 1, 0 } })
            State.relic_display = { RELIC }

            local ok = Endgame.claim_relic(uid, husk, { type = "display", relic_name = RELIC })

            assert.is_true(ok, "precondition: the claim was legal")
            assert.are.equal(
                "transfer",
                (entry_for(equips, RELIC) or {}).reason,
                "endgame.lua:345 claims a relic off a husk — the relic changes hands, it is not played from hand"
            )
        end)
    end)
end)
