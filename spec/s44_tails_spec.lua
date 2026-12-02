-- S44: the remaining PLAIN re-prompt tails in lua/phases.lua, the latent freeze
-- in `_action_activate`'s guard, and CA-54.
--
-- R-21 (docs/architecture/deferred_interactions.md): Hammerhaft's Heritage
-- raises `hammerhafts_heritage_draw` through `State.enqueue_decision` from
-- INSIDE `EffectRegistry.equip_attachment` (reason `play`), owing no chain-back
-- of its own. With an empty slot it promotes INLINE, so it is LIVE when the
-- owning flow's tail runs. A tail that re-prompts with a plain
-- `State.set_pending_decision` displaces it; the rescue re-queues it at the
-- head, but the drain only promotes on an EMPTY slot and every action prompt's
-- callback raises the next one -- so the offer surfaces a round late or is
-- dropped by its own revalidate.
--
-- S43 converted the spell tail, the skill tail, the attack tail, the charge
-- tail and the Reforge picker's living-caster arm. This file drives the SIX
-- that were left plain, and pins the two mechanisms S44 adds: the queue-aware
-- arm of `_action_activate`'s guard, and `Phases._flow_serial`.
--
-- Every example runs with `State._decision_auto_resolver = nil` -- the real
-- prompt, promoted and resolved by hand -- because the whole claim is about
-- WHICH decision a seat is looking at.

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
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S44: the remaining plain re-prompt tails", function()
    local ITEM = "S44T Blade"
    local UNIT = "S44T Unit"

    local said
    ---Every `Bridge.move_card_from_discard_to_attachment_slot` call, as
    ---`{ owner, item_name, target_id }`.
    local dock_calls
    ---What that stub hands back, so an example can make the dock fail.
    local dock_result

    ---@param id string
    ---@param owner string
    ---@param opts table|nil
    ---@return string unit_id
    local function seed(id, owner, opts)
        opts = opts or {}
        return State.add_test_unit({
            unit_id = id,
            owner = owner,
            card_name = opts.card_name or UNIT,
            position = opts.position or { 0, 1, 0 },
            attachments = opts.attachments or {},
            skills = opts.skills or {},
            deployed_this_round = opts.deployed_this_round or false,
        })
    end

    ---How many chat lines contain `needle` (plain substring, not a pattern).
    ---@param needle string
    ---@return number
    local function count_said(needle)
        local n = 0
        for _, line in ipairs(said) do
            if line:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    ---The canonical assertion of this whole file: the seat's OWN offer is still
    ---the live prompt, and exactly one entry of `queued_type` waits behind it.
    ---@param queued_type string
    ---@param who string|nil expected player_key of the offer
    local function assert_offer_first(queued_type, who)
        assert.are.equal(
            "hammerhafts_heritage_draw",
            State.pending_decision and State.pending_decision.type,
            "the seat that played the item must answer its own offer first"
        )
        if who then
            assert.are.equal(who, State.pending_decision.player_key)
        end
        assert.are.equal(1, #State._decision_queue, "and exactly one prompt waits behind it")
        assert.are.equal(queued_type, State._decision_queue[1].type)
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
        Legacies.reset()
        if ResolutionStack and ResolutionStack.reset then
            ResolutionStack.reset()
        end

        -- With a resolver installed, enqueue_decision bypasses the queue
        -- entirely and answers inline -- the one thing that cannot measure a
        -- prompt.
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"

        _G.CARD_DB[UNIT] = { name = UNIT, card_type = "unit", rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[ITEM] = {
            name = ITEM,
            card_type = "attachment",
            rank = "basic",
            echo_cost = 2,
            skills = {},
        }

        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end

        dock_calls = {}
        dock_result = { true, "s44t-docked-guid" }
        _G.Bridge = {
            clear_unit_buttons = function() end,
            show_attack_target_buttons = function() end,
            show_activate_buttons = function() end,
            show_movement_range = function() end,
            hide_movement_range = function() end,
            release_spell_drop = function() end,
            show_spell_target_buttons = function() end,
            move_card_to_attachment_slot = function() end,
            move_card_from_discard_to_attachment_slot = function(owner, item_name, target_id)
                table.insert(dock_calls, { owner = owner, item_name = item_name, target_id = target_id })
                return dock_result[1], dock_result[2]
            end,
            get_base_radius = function()
                return 0
            end,
            -- REAL rim arithmetic with zero-width bases, so the positions the
            -- examples write are the inches the range checks read.
            within_rim = function(a, b, range)
                local ua, ub = State.units[a], State.units[b]
                if not ua or not ub then
                    return false
                end
                return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= range + 0.001
            end,
        }
        _G.UI_Engine = { update = function() end }

        State.players.player1.echo = 30
        State.players.player2.echo = 30
        State.players.player1.deck = { "S44T Alpha", "S44T Bravo", "S44T Charlie" }
        State.players.player2.deck = { "S44T Delta", "S44T Echo", "S44T Foxtrot" }
        State.players.player1.hand = {}
        State.players.player2.hand = {}
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
        _G.CARD_DB[UNIT] = nil
        _G.CARD_DB[ITEM] = nil
    end)

    -- =====================================================================
    -- (f) `_action_activate`'s guard -- the latent freeze, and the serial
    -- =====================================================================

    describe("(f) the activation guard", function()
        -- 🔴 THE FREEZE, constructible since S43. `_action_activate` ->
        -- `Actions.begin_activation` -> an `on_activation_start` handler (or an
        -- `enemy_activation_start` swift) free-casts a channel that equips with
        -- `reason = "play"` -> Hammerhaft enqueues the offer -> the slot is
        -- EMPTY so it promotes INLINE -> control returns to the continuation ->
        -- `State.pending_decision` is non-nil -> `return`. `_prompt_action()`
        -- never runs; the offer's callback draws and nothing else; the queue is
        -- empty. `current_activation` set, unit exhausted, no prompt, nothing
        -- printed: NEITHER SEAT CAN ACT for the rest of the game.
        it("a queue-promoted on_activation_start offer gets the action menu QUEUED behind it", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local actor = seed("s44t_actor", "player1")
            local ally = seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                EffectRegistry.equip_attachment(ally, ITEM, nil, { reason = "play" })
            end, { source_id = "s44t_start_equip", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_start_equip")

            assert.is_not_nil(State.current_activation, "PRECONDITION: the activation began")
            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the free cast equipped")
            assert_offer_first("action_choose_action", "player1")

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "and the menu promotes for the unit that was activating -- one answer later, not never"
            )
            assert.are.equal(actor, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- The control, and the reason the arm is gated on `_queued` rather than
        -- opened for every raiser: a PLAIN raiser (Everkeep Reliquary's swap UI,
        -- `State.set_pending_decision`) owes its own chain-back to
        -- `Phases._prompt_action` and queueing a menu behind it would hand the
        -- seat TWO. Unchanged behaviour, pinned so the widening cannot creep.
        it("a PLAIN on_activation_start raiser still gets nothing queued behind it", function()
            local actor = seed("s44t_actor", "player1")
            seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                State.set_pending_decision({
                    type = "s44t_everkeep_like",
                    player_key = "player1",
                    context = {},
                    callback = function() end,
                })
            end, { source_id = "s44t_start_plain", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_start_plain")

            assert.are.equal("s44t_everkeep_like", State.pending_decision and State.pending_decision.type)
            assert.are.equal(
                0,
                #State._decision_queue,
                "a plain raiser owes its OWN chain-back; do not queue one for it"
            )
        end)

        -- 🔴 THE FLOW SERIAL, AND THE EVICTION (S44 fix round 1). A queued raiser
        -- MAY chain back: Relentless Surge and Soul Tethering both
        -- `State.enqueue_decision` on `on_activation_start` and both re-enter
        -- `Phases._prompt_action()` from their own callback. The guard's new arm
        -- queues a menu behind them too, so the seat would otherwise get the
        -- chained-back menu AND, at the next empty-slot drain, the queued one --
        -- a SECOND `action_choose_action`.
        --
        -- 🔴 DECLINING PROMOTION IS NOT ENOUGH, AND THE IN-TTS SUITE MEASURED IT.
        -- The first cut let the stale entry SIT in `State._decision_queue` until
        -- some later resolve left the slot empty. `run_test all` then failed six
        -- scenarios -- s23ui.relentless_surge_move / _decline,
        -- s24ui.soul_tethering_full_chain / _decline_card / _decline_ally /
        -- _decline_skill -- each on exactly one assertion, "no residue: decision
        -- queue" expected 0 actual 1. The zero-residue invariant (a resolved flow
        -- leaves the queue empty) is a project contract, not a test nit. So the
        -- bump EVICTS the stale entry on the spot.
        it("a queued raiser that re-prompts leaves the queue EMPTY immediately", function()
            local actor = seed("s44t_actor", "player1")
            seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()

            local handoffs = 0
            local real_handoff = Phases._action_after_activation
            Phases._action_after_activation = function(...)
                handoffs = handoffs + 1
                return real_handoff(...)
            end

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                State.enqueue_decision({
                    type = "s44t_surge_like",
                    player_key = "player1",
                    context = {},
                    callback = function()
                        -- Relentless Surge's `finish` / Soul Tethering's `resume`.
                        Phases._prompt_action()
                    end,
                })
            end, { source_id = "s44t_start_queued", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_start_queued")

            assert.are.equal("s44t_surge_like", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: the guard queued a menu behind it")
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            State.resolve_decision("ok")
            Phases._action_after_activation = real_handoff

            assert.are.equal(
                0,
                #State._decision_queue,
                "the stale menu is EVICTED at the bump -- no residue for the harness to find"
            )
            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "and the raiser's own chain-back is the ONE menu the seat sees"
            )
            assert.are.equal(actor, State.pending_decision.context.unit_id)
            assert.is_falsy(State._draining_decision_queue, "and the drain latch is not left held")
            assert.are.equal(0, handoffs, "evicting owes no hand-off -- the re-prompt already happened")

            -- And nothing resurfaces the next time the slot empties.
            State.clear_pending_decision()
            State._drain_decision_queue()
            assert.is_nil(State.pending_decision, "the entry is gone, not merely refused")
            assert.are.equal(0, #State._decision_queue)
        end)

        -- 🔴 THE OTHER BUMP SITE, and the one the re-prompt example above cannot
        -- reach: the queued raiser HANDS THE SEAT OVER rather than re-prompting,
        -- because the reaction it ran killed the activating unit.
        -- `Phases._action_after_activation` carries the bump and the eviction.
        -- Without them the stale menu's activation check finds
        -- `current_activation` nil, takes its own hand-off arm, and the seat is
        -- advanced A SECOND TIME -- the end-of-activation grants drained twice
        -- and `Actions.get_next_activating_player` asked again from a world that
        -- has already moved.
        it("a queued raiser that HANDS OFF leaves the queue empty and hands off ONCE", function()
            local actor = seed("s44t_actor", "player1")
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()

            local handoffs = 0
            local real_handoff = Phases._action_after_activation
            Phases._action_after_activation = function(...)
                handoffs = handoffs + 1
                return real_handoff(...)
            end

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                State.enqueue_decision({
                    type = "s44t_tether_like",
                    player_key = "player1",
                    context = {},
                    callback = function()
                        -- The reaction ended the activation, so this raiser
                        -- meets its obligation with a hand-off, not a re-prompt.
                        Combat.process_defeat(actor, nil)
                        Phases._action_after_activation("player1")
                    end,
                })
            end, { source_id = "s44t_start_handoff", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_start_handoff")

            assert.are.equal("s44t_tether_like", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: the guard queued a menu behind it")

            State.resolve_decision("ok")
            Phases._action_after_activation = real_handoff

            assert.are.equal(0, #State._decision_queue, "the stale menu is EVICTED, not left as residue")
            assert.are.equal(
                "action_select_unit",
                State.pending_decision and State.pending_decision.type,
                "the hand-off's own picker is the ONE prompt the seat sees"
            )
            assert.is_falsy(State._draining_decision_queue)
            assert.are.equal(1, handoffs, "exactly one hand-off, never a second from the stale menu")
        end)

        -- 🔴 THE REVALIDATE'S SERIAL CHECK, KEPT AS DEFENSE IN DEPTH AND
        -- MEASURED SO IT CANNOT GO INERT. After the eviction above, no
        -- production path leaves a stale queue-mode menu in the queue -- the two
        -- bump sites are the only places the serial moves and both evict. What
        -- CAN still put one there is the queue being written from outside
        -- `_prompt_action`: `lua/test_harness.lua`'s snapshot/restore of the
        -- decision state, and anything that seeds `State._decision_queue`
        -- directly. This example is that shape, deliberately white-box: a
        -- stale-serial entry placed in the queue by hand must be DROPPED at the
        -- drain, and dropped WITHOUT the hand-off its activation-check arm would
        -- otherwise fire.
        -- 🔴 FIX ROUND 2, AND THE IN-TTS SUITE FOUND IT: A MULTI-STEP QUEUED
        -- RAISER WAS BROKEN BY THE MENU QUEUED BEHIND IT. Soul Tethering raises
        -- step 1 with `State.enqueue_decision` (promoted inline) and step 2 from
        -- INSIDE step 1's callback with `State.enqueue_decision` too
        -- (`prompt_ally`, effects/legacies.lua). `State.resolve_decision` clears
        -- the slot BEFORE running the callback, and `enqueue_decision` appends to
        -- the TAIL while the drain pops the HEAD -- so when step 1 resolved the
        -- queue was [guard's action menu, step 2] and FIFO promoted the MENU.
        -- `run_test all` reported it as
        -- "step 2 of 3 is up | expected soul_tethering_ally | actual
        -- action_choose_action" in s24ui.soul_tethering_full_chain,
        -- _decline_ally and _decline_skill; _decline_card (which declines at step
        -- 1 and never enqueues a step 2) passed, which is exactly the signature
        -- of a FIFO-order bug rather than a Soul Tethering bug.
        --
        -- The fix is a queue-level yield: the guard's menu carries
        -- `yield_to_queue = true` and `State._drain_decision_queue` promotes the
        -- first entry WITHOUT that flag, falling back to the head only when every
        -- remaining entry carries it. A chain therefore keeps the floor for as
        -- many steps as it wants, and the menu is either evicted by the final
        -- chain-back's serial bump (this example) or promoted as the last entry
        -- standing (the Hammerhaft example above).
        it("a MULTI-STEP queued raiser keeps the floor: every next step beats the queued menu", function()
            local actor = seed("s44t_actor", "player1")
            seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                -- Step 1: enqueued, and with an empty slot promoted INLINE.
                State.enqueue_decision({
                    type = "s44t_tether_card",
                    player_key = "player1",
                    context = {},
                    callback = function()
                        -- Step 2, enqueued from inside step 1's callback -- the
                        -- exact shape of Soul Tethering's `prompt_ally`.
                        State.enqueue_decision({
                            type = "s44t_tether_ally",
                            player_key = "player1",
                            context = {},
                            callback = function()
                                State.enqueue_decision({
                                    type = "s44t_tether_skill",
                                    player_key = "player1",
                                    context = {},
                                    callback = function()
                                        -- `resume` / `finish`: the chain-back.
                                        Phases._prompt_action()
                                    end,
                                })
                            end,
                        })
                    end,
                })
            end, { source_id = "s44t_chain", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_chain")

            assert.are.equal(
                "s44t_tether_card",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: step 1 of 3 is up"
            )
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: the guard's menu is queued behind it")
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            State.resolve_decision("ok")
            assert.are.equal(
                "s44t_tether_ally",
                State.pending_decision and State.pending_decision.type,
                "step 2 of 3 is up -- FIFO promoted the MENU here and derailed the chain"
            )
            assert.are.equal(1, #State._decision_queue, "and the menu is still waiting, not promoted")

            State.resolve_decision("ok")
            assert.are.equal(
                "s44t_tether_skill",
                State.pending_decision and State.pending_decision.type,
                "step 3 of 3 is up"
            )
            assert.are.equal(1, #State._decision_queue)

            State.resolve_decision("ok")

            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "and only AFTER the whole chain does the seat get its action menu"
            )
            assert.are.equal(actor, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue, "no residue: the final chain-back evicted the yielded menu")
            assert.is_falsy(State._draining_decision_queue)
        end)

        it("a REAL queued menu whose serial went stale without an eviction is dropped, no hand-off", function()
            local actor = seed("s44t_actor", "player1")
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(actor)

            local handoffs = 0
            local real_handoff = Phases._action_after_activation
            Phases._action_after_activation = function(...)
                handoffs = handoffs + 1
                return real_handoff(...)
            end

            -- Occupy the slot so the queue-mode raise actually queues, then let
            -- `_prompt_action` build the entry -- revalidate closure and all.
            -- A hand-rolled entry cannot test this: `_drain_decision_queue`
            -- promotes any entry with NO revalidate unconditionally, so a
            -- hand-rolled one measures nothing.
            State.set_pending_decision({
                type = "s44t_blocker",
                player_key = "player1",
                context = {},
                callback = function() end,
            })
            Phases._prompt_action({ queue = true })
            assert.are.equal(1, #State._decision_queue, "PRECONDITION: the real entry is queued")
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            -- The flow moves on WITHOUT passing through either bump site's
            -- eviction -- the snapshot/restore shape. Only the revalidate can
            -- catch this one.
            Phases._flow_serial = Phases._flow_serial + 1

            State.clear_pending_decision()
            State._drain_decision_queue()
            Phases._action_after_activation = real_handoff

            assert.are.equal(0, #State._decision_queue)
            assert.is_nil(State.pending_decision, "a stale serial must never be promoted")
            assert.are.equal(0, handoffs, "and the drop owes no hand-off")
        end)
    end)

    -- =====================================================================
    -- (e) `_action_activate`'s defeated-on-start arm
    -- =====================================================================

    describe("(e) the activating unit dies inside on_activation_start", function()
        -- The killer is the OPPOSING seat's source (Dire / Noxious Fumes /
        -- Decaying) firing inside `Actions.begin_activation`'s
        -- `on_activation_start` chain -- so THEIR `on_unit_defeated` free cast
        -- can equip with `play` and leave THEIR offer live. The hand-off's
        -- picker must wait behind it.
        it("the hand-off's picker queues behind the killer's own offer", function()
            Legacies.register("player2", "Hammerhaft's Heritage")
            local actor = seed("s44t_actor", "player1")
            local foe = seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            seed("s44t_foe2", "player2", { position = { 22, 1, 20 } })
            Engagement.update()

            Events.on("on_activation_start", function(data)
                if data.unit_id ~= actor then
                    return
                end
                Combat.process_defeat(actor, nil)
            end, { source_id = "s44t_start_kill", priority = 4 })
            Events.on("on_unit_defeated", function(data)
                if data.unit_id ~= actor then
                    return
                end
                EffectRegistry.equip_attachment(foe, ITEM, nil, { reason = "play" })
            end, { source_id = "s44t_start_kill_cast", priority = 4 })

            Phases._action_activate("player1", actor)
            Events.off("s44t_start_kill")
            Events.off("s44t_start_kill_cast")

            assert.is_nil(State.current_activation, "PRECONDITION: the activation was torn down")
            assert.are.same({ ITEM }, State.units[foe].attachments, "PRECONDITION: the killer's free cast equipped")
            assert_offer_first("action_select_unit", "player2")

            State.resolve_decision({ draw = false })

            assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)
        end)
    end)

    -- =====================================================================
    -- (b) `_resume_after_move` -- both arms, and the continuation
    -- =====================================================================

    describe("(b) _resume_after_move", function()
        ---A mover mid-activation with a spare ally for the free cast to equip,
        ---and an opposing unit so the hand-off has somewhere to go.
        ---@return string mover, string ally
        local function seed_move()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local mover = seed("s44t_mover", "player1")
            local ally = seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(mover)
            return mover, ally
        end

        -- Kill routes onto this tail: a lethal Hazardous tick in the
        -- `on_move_resolved` drain (terrain.lua), or an Overwatch shot. The kill
        -- is a KILL SITE, so the opponent's -- or the mover's own seat's --
        -- legacy free cast can equip with `play`. `_yield_after_move` only
        -- yields for `resumes_flow` entries and the draw offer carries none, so
        -- the plain hand-off displaced it: that is the concrete clobber.
        it("the activation-ended arm queues the picker behind the offer", function()
            local mover, ally = seed_move()

            Combat.process_defeat(mover, nil)
            EffectRegistry.equip_attachment(ally, ITEM, nil, { reason = "play" })

            assert.is_nil(State.current_activation, "PRECONDITION: the tick killed the mover")
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION: offer live")

            Phases._resume_after_move("player1")

            assert_offer_first("action_select_unit", "player1")
            assert.are.equal("player1", State.active_player, "and the badge has not flipped under the outgoing seat")
        end)

        it("the still-activating arm queues the action menu behind the offer", function()
            local mover, ally = seed_move()

            EffectRegistry.equip_attachment(ally, ITEM, nil, { reason = "play" })

            assert.is_not_nil(State.current_activation, "PRECONDITION: the mover survived")

            Phases._resume_after_move("player1")

            assert_offer_first("action_choose_action", "player1")
            assert.are.equal(mover, State._decision_queue[1].context.unit_id)
        end)

        -- 🔴 DO NOT TOUCH THE CONTINUATION. A stashed
        -- `Phases._move_continuation` belongs to the emitter that yielded
        -- (Actions.execute_granted_move, the granted-AP move branch, the Trample
        -- Through resolver) and it owns its OWN terminal. Converting it would
        -- hand the flow a prompt its owner is about to raise as well.
        it("a stashed continuation runs and queues nothing", function()
            local _, ally = seed_move()
            EffectRegistry.equip_attachment(ally, ITEM, nil, { reason = "play" })

            local ran = 0
            Phases._move_continuation = function()
                ran = ran + 1
            end

            Phases._resume_after_move("player1")
            Phases._move_continuation = nil

            assert.are.equal(1, ran, "the continuation still runs")
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue, "and this tail raises nothing of its own")
        end)
    end)

    -- =====================================================================
    -- (c) Fang of the Damned's two arms
    -- =====================================================================

    describe("(c) Fang of the Damned", function()
        ---Replace `Actions.use_fang` with one that raises the draw offer the way
        ---a legacy free cast triggered by Fang's kill would, then reports success.
        ---@param equip_on string
        ---@param end_activation boolean|nil
        ---@return function restore
        ---⚠️ `end_activation` runs the REAL defeat pipeline on the bearer, not a
        ---hand-nilled `State.current_activation`. S44 review round 1
        ---(L2-queue-1) measured why that matters: `Combat.process_defeat` nils
        ---`State.current_activation` and THEN removes `State.units[unit_id]`
        ---(lua/combat.lua, in that order), both before `use_fang`'s on_complete
        ---fires. A fixture that nils only the activation leaves the bearer in
        ---`State.units` -- a combination no production route produces -- and a
        ---tail that reads the owner off `State.units[uid]` in that arm then
        ---looks correct while being unreachable in the game.
        local function fang_that_triggers_a_free_cast(equip_on, end_activation)
            local saved = Actions.use_fang
            Actions.use_fang = function(bearer_uid, _tid, _kind, cb)
                EffectRegistry.equip_attachment(equip_on, ITEM, nil, { reason = "play" })
                if end_activation then
                    -- The bearer died paying Fang's own 3 self-damage.
                    Combat.process_defeat(bearer_uid, nil)
                end
                cb({ valid = true })
            end
            return function()
                Actions.use_fang = saved
            end
        end

        ---A Fang bearer engaged with an enemy, plus a spare ally for the equip.
        ---@return string bearer, string victim, string ally
        local function seed_fang()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local bearer = seed("s44t_bearer", "player1", { position = { 0, 1, 0 } })
            local victim = seed("s44t_victim", "player2", { position = { 0.5, 1, 0 } })
            local ally = seed("s44t_ally", "player1", { position = { 0, 1, 6 } })
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(bearer)
            return bearer, victim, ally
        end

        it("the still-activating arm queues the action menu behind the offer", function()
            local bearer, victim, ally = seed_fang()
            local restore = fang_that_triggers_a_free_cast(ally, false)

            Phases._prompt_relic_attack_target(bearer, "Fang of the Damned", "melee")
            assert.are.equal(
                "action_use_fang",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the Fang target picker opened"
            )

            State.resolve_decision({ target_id = victim })
            restore()

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the free cast equipped")
            assert_offer_first("action_choose_action", "player1")
        end)

        -- 🔴 S44 fix round 3 (review L2-queue-1). THE BEARER IS GONE BY THE TIME
        -- THIS ARM RUNS -- `Combat.process_defeat` removes `State.units[uid]`
        -- before `use_fang`'s on_complete fires -- so reading the owner off
        -- `State.units[uid]` HERE can only ever produce `State.active_player`.
        -- Round 2 shipped `(u and u.owner) or State.active_player` inside the
        -- arm and a fixture that kept the bearer alive in `State.units`, which
        -- made that expression look load-bearing when it was unreachable. The
        -- owner is now captured BEFORE `Actions.use_fang` (the shape
        -- `_action_attack`'s tail should have used), and this example proves it
        -- with a fixture that kills the bearer FOR REAL.
        it("the dead-bearer arm queues the picker, and hands off as the BEARER's owner", function()
            local bearer, victim, ally = seed_fang()
            -- The two seats are made to diverge so a wrong identity is visible:
            -- production keeps them equal, and `_action_after_activation` reads
            -- the parameter only for diagnostics today -- so this pins the CALL,
            -- which is the only place the difference exists.
            State.active_player = "player2"
            local restore = fang_that_triggers_a_free_cast(ally, true)

            local seats = {}
            local real_handoff = Phases._action_after_activation
            Phases._action_after_activation = function(pk, opts)
                table.insert(seats, pk)
                return real_handoff(pk, opts)
            end

            Phases._prompt_relic_attack_target(bearer, "Fang of the Damned", "melee")
            assert.are.equal("action_use_fang", State.pending_decision and State.pending_decision.type, "PRECONDITION")

            State.resolve_decision({ target_id = victim })
            restore()
            Phases._action_after_activation = real_handoff

            assert.is_nil(State.current_activation, "PRECONDITION: the bearer died paying Fang's cost")
            assert.are.same({ "player1" }, seats, "the hand-off names the BEARER's owner, not State.active_player")
            assert_offer_first("action_select_unit", "player1")
        end)
    end)

    -- =====================================================================
    -- (d) Runefold Acquisition's cast tail
    -- =====================================================================

    describe("(d) Runefold Acquisition", function()
        ---Arm Runefold on an activating caster with Barter in the discard and
        ---the item in the deck for Barter to tutor.
        ---@return string caster, string ally
        local function seed_runefold()
            Legacies.register("player1", "Hammerhaft's Heritage")
            Legacies.register("player1", "Runefold Acquisition")
            local caster = seed("s44t_caster", "player1")
            local ally = seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { "Barter" }
            State.players.player1.deck = { "S44T Alpha", ITEM, "S44T Charlie" }
            State.players.player1.echo = 30
            -- S130: Barter equips only "If you do" return an item you own in play
            -- (card text); the caster carries one to return.
            EffectRegistry.equip_attachment(caster, "Goredrinker Axe", nil, { reason = "transfer" })
            return caster, ally
        end

        ---Answer the three Barter slots the Runefold walk raises.
        ---@param ally string
        local function answer_barter_slots(ally)
            assert.are.equal(
                "action_select_spell_slot_card_name",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: Barter's deck-search slot"
            )
            State.resolve_decision({ card_name = ITEM })
            assert.are.equal(
                "action_select_spell_slot_mode",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: Barter's return slot"
            )
            State.resolve_decision({ card_name = "s44t_caster|Goredrinker Axe" })
            assert.are.equal(
                "action_select_spell_target",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: Barter's ally slot"
            )
            State.resolve_decision({ target_id = ally })
        end

        -- 🔴 THE ONLY FIRST-ORDER DEFECT of the six: no kill is needed.
        -- `Legacies.can_play_runefold` admits basic/elite channels from the
        -- discard, and Barter (basic channel) equips with `reason = "play"`
        -- directly -- so this tail meets a live offer on an ordinary turn.
        it("a Runefolded Barter lets the caster answer the draw before the action menu", function()
            local caster, ally = seed_runefold()

            Phases._prompt_runefold_pick(caster)
            assert.are.equal("runefold_pick", State.pending_decision and State.pending_decision.type, "PRECONDITION")
            State.resolve_decision({ card_name = "Barter" })
            answer_barter_slots(ally)

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the Runefolded Barter equipped")
            assert_offer_first("action_choose_action", "player1")

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(caster, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("the activation-ended arm queues the picker behind the offer", function()
            local caster, ally = seed_runefold()

            Events.on("on_spell_resolved", function()
                Combat.process_defeat(caster, nil)
            end, { source_id = "s44t_rf_kill" })

            Phases._prompt_runefold_pick(caster)
            State.resolve_decision({ card_name = "Barter" })
            answer_barter_slots(ally)
            Events.off("s44t_rf_kill")

            assert.is_nil(State.current_activation, "PRECONDITION: the cast ended the activation")
            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the Runefolded Barter equipped")
            assert_offer_first("action_select_unit", "player1")
        end)

        -- =============================================================
        -- The SEVEN pre-cast aborts stay PLAIN
        -- =============================================================
        --
        -- Nothing was cast on any of them, so no offer of the seat's own can be
        -- live to wait for, and queueing would put the menu behind whatever
        -- unrelated entry happens to be waiting.
        --
        -- 🔴 S44 fix round 4. Only the DECLINE abort was pinned; the independent
        -- verifier's mutation 22 made the "no spell in your discard can be
        -- played" abort queue-mode and the whole suite stayed GREEN. Two shapes
        -- are needed because the aborts differ in what is in the slot when they
        -- run, and each shape is the only thing that distinguishes plain from
        -- queued in its own situation:
        --
        --   * TOP-OF-FUNCTION aborts (no unit; nothing playable) run with the
        --     CALLER's prompt still in the slot, so a plain raise DISPLACES it
        --     and a queued raise waits behind it. `assert_plain_over_incumbent`.
        --   * CALLBACK aborts (decline; the re-asked gate; the picker's cancel
        --     and refusal) run after `State.resolve_decision` has already
        --     cleared the slot, so nothing can be displaced. A dummy in the
        --     QUEUE is then the discriminator: a plain raise fills the slot and
        --     leaves the dummy queued; a queued raise lines up behind the dummy
        --     and lets the DUMMY promote first. `assert_plain_over_dummy`.

        ---Put a QUEUE-PROMOTED prompt in the slot, run `trigger`, and require
        ---that the abort's raise took the slot rather than waiting behind it.
        ---@param trigger function
        local function assert_plain_over_incumbent(trigger)
            State.enqueue_decision({
                type = "s44t_incumbent",
                player_key = "player1",
                context = {},
                callback = function() end,
            })
            assert.are.equal(
                "s44t_incumbent",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: a prompt is live"
            )
            assert.is_true(State.pending_decision._queued, "PRECONDITION: and it is a QUEUE-PROMOTED one")
            assert.are.equal(0, #State._decision_queue)

            trigger()

            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "a pre-cast abort raises PLAIN, so it takes the slot"
            )
            assert.are.equal(
                0,
                #State._decision_queue,
                "and queues nothing -- a queued raise would still be waiting behind the incumbent"
            )
        end

        ---Park a dummy in the queue, run `trigger` (which resolves a decision,
        ---so the slot is empty when the abort raises), and require the abort's
        ---menu to have taken the slot while the dummy stayed queued.
        ---@param trigger function
        local function assert_plain_over_dummy(trigger)
            table.insert(State._decision_queue, { type = "s44t_dummy", callback = function() end })

            trigger()

            assert.are.equal(
                "action_choose_action",
                State.pending_decision and State.pending_decision.type,
                "a pre-cast abort raises PLAIN, so it takes the slot"
            )
            assert.are.equal(
                1,
                #State._decision_queue,
                "the dummy is still queued -- the menu did not line up behind it"
            )
            assert.are.equal("s44t_dummy", State._decision_queue[1].type)
            State._decision_queue = {}
        end

        -- 🔴 THE GAP THE VERIFIER MEASURED (mutation 22: this abort made
        -- `{ queue = true }`, suite green). An all-ineligible discard: the seat
        -- HAS cards in the discard, none of them is a basic/elite channel or
        -- swift, so `Legacies.get_runefold_spells` returns nothing and the
        -- picker aborts before raising anything at all.
        it("the no-playable-spell abort stays plain", function()
            local caster = seed_runefold()
            -- An attachment is not a spell, so nothing in the discard qualifies.
            State.players.player1.discard = { ITEM }

            assert_plain_over_incumbent(function()
                Phases._prompt_runefold_pick(caster)
            end)

            assert.is_true(
                count_said("No spell in your discard can be played") > 0,
                "PRECONDITION: this is the no-playable-spell abort, not some other exit"
            )
        end)

        it("the no-unit abort stays plain", function()
            seed_runefold()

            assert_plain_over_incumbent(function()
                Phases._prompt_runefold_pick("s44t_no_such_unit")
            end)
        end)

        -- The gate is re-asked when the pick is answered, because the picker can
        -- sit on screen across a reaction that spends the echo or ends the
        -- activation. Here the echo goes to zero between raise and answer.
        it("the re-asked-gate abort stays plain", function()
            local caster = seed_runefold()

            Phases._prompt_runefold_pick(caster)
            assert.are.equal("runefold_pick", State.pending_decision and State.pending_decision.type, "PRECONDITION")

            assert_plain_over_dummy(function()
                State.players.player1.echo = 0
                State.resolve_decision({ card_name = "Barter" })
            end)

            assert.is_true(
                count_said("Cannot play Barter from discard") > 0,
                "PRECONDITION: this is the re-asked-gate abort"
            )
        end)

        -- The target walk's own cancel: Barter's slot 1 is the declinable one,
        -- and declining it routes through this door's `pick_opts.on_cancel`.
        it("the picker-cancel abort stays plain", function()
            local caster = seed_runefold()

            Phases._prompt_runefold_pick(caster)
            State.resolve_decision({ card_name = "Barter" })
            assert.are.equal(
                "action_select_spell_slot_card_name",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the walk raised Barter's deck-search slot"
            )

            assert_plain_over_dummy(function()
                State.resolve_decision("decline")
            end)

            assert.are.same({ "Barter" }, State.players.player1.discard, "a cancelled walk casts nothing")
        end)

        -- 🔴 REACHABLE, and it took a read of `Spells.can_play_spell` to be sure.
        -- That function looks up `Spells.DEFINITIONS[card_name]` but only refuses
        -- on `def.effect == "unimplemented"` -- a NIL def sails through. So a
        -- card with a CARD_DB row (channel, basic, affordable) and no engine
        -- definition passes `Legacies.can_play_runefold` in full and lands on
        -- this door's own "Unknown spell" guard. That is the data-gap shape: a
        -- pack card present in the database with nothing behind it.
        it("the unknown-spell abort stays plain", function()
            local GHOST = "S44T Phantom Chant"
            _G.CARD_DB[GHOST] = { name = GHOST, card_type = "channel", rank = "basic", echo_cost = 1 }
            local caster = seed_runefold()
            State.players.player1.discard = { GHOST }

            Phases._prompt_runefold_pick(caster)
            assert.are.equal(
                "runefold_pick",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the picker offered a card with no engine definition"
            )

            assert_plain_over_dummy(function()
                State.resolve_decision({ card_name = GHOST })
            end)

            _G.CARD_DB[GHOST] = nil
            assert.is_true(count_said("Unknown spell") > 0, "PRECONDITION: this is the unknown-spell abort")
        end)

        -- S30 A2b gave this door the `on_refused` it was the only one of the
        -- five missing. A render fault on the slot prompt reaches it.
        it("the picker-refused abort stays plain", function()
            local caster = seed_runefold()

            Phases._prompt_runefold_pick(caster)

            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_card_name" then
                    error("simulated render fault")
                end
            end

            assert_plain_over_dummy(function()
                State.resolve_decision({ card_name = "Barter" })
            end)

            State._on_pending_decision = nil
            assert.are.same({ "Barter" }, State.players.player1.discard, "a refused render casts nothing")
        end)

        it("the decline abort stays plain: the menu takes the slot, the queue is untouched", function()
            local caster = seed_runefold()

            Phases._prompt_runefold_pick(caster)
            assert.are.equal("runefold_pick", State.pending_decision and State.pending_decision.type, "PRECONDITION")
            table.insert(State._decision_queue, { type = "s44t_dummy", callback = function() end })

            State.resolve_decision("decline")

            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
            assert.are.equal(
                1,
                #State._decision_queue,
                "the dummy is still queued -- the menu did not line up behind it"
            )
            assert.are.equal("s44t_dummy", State._decision_queue[1].type)
            State._decision_queue = {}
        end)
    end)

    -- =====================================================================
    -- CA-54 -- the Reforge picker docks the chosen card ONLY when it landed
    -- =====================================================================

    describe("CA-54: the Reforge dock is gated on the equip actually landing", function()
        ---A Reforge caster with the item in the discard and an ally in range.
        ---@return string caster, string ally
        local function seed_reforge()
            local caster = seed("s44t_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s44t_ally", "player1", { position = { 3, 1, 0 } })
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            return caster, ally
        end

        -- 🔴 THE CASTER-KILLED PATH. Reforge carries `provokes_retaliation` and
        -- `APSkills.use_skill` fires that free hit BEFORE the resolver, so a
        -- caster killed by it reports `{ valid = true, cancelled = true }` with
        -- NOTHING equipped and the item still in the discard -- and the picker
        -- flew the card to the living TARGET's dock anyway, because the physical
        -- move ran before `landed` was computed and `landed` only gated the bind.
        it("a cancelled use_skill docks nothing", function()
            local caster, ally = seed_reforge()

            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                State.current_activation = nil -- the free hit killed the caster
                cb({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use

            assert.are.same({}, State.units[ally].attachments, "PRECONDITION: nothing was equipped")
            assert.are.equal(0, #dock_calls, "and no card may fly to a dock that has no attachment under it")
        end)

        -- The SAME hole with the activation intact: the Reforge resolver calls
        -- `equip_attachment` and reports `valid = true` without looking at the
        -- result, so a refusal (Clumsy target, full slot) reaches here as plain
        -- success. `not result.cancelled` alone does not cover this one.
        it("a valid-but-refused equip docks nothing", function()
            local caster, ally = seed_reforge()

            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                cb({ valid = true })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use

            assert.are.same({}, State.units[ally].attachments, "PRECONDITION: the equip was refused")
            assert.are.equal(0, #dock_calls, "the dock is gated on the equip LANDING, not on `valid`")
        end)

        -- 🔴 S44 fix round 3 (review L2-queue-2). THE NAME TAIL IS NOT PROOF OF
        -- AN APPEND. `landed = names[#names] == item_name` is true whenever the
        -- target ALREADY wears a copy of the item in its last slot -- so on the
        -- caster-killed arm, with nothing equipped and the item still sitting in
        -- the discard, the gate opened anyway: the SECOND copy flew out of the
        -- discard to the target's dock, and its GUID was written into
        -- `attachment_guids[#names]` -- the slot of the attachment that was
        -- already there. That is the exact S27 C3 stapling the block claims to
        -- prevent. Reachable with Man-at-Arms (a second item slot) plus a
        -- duplicate item in the discard.
        it("a target already wearing the item docks nothing when the skill equips nothing", function()
            local caster = seed("s44t_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            -- Man-at-Arms raises max_items to 2, so the picker still offers this
            -- target even though it already carries a copy.
            local ally = seed("s44t_ally", "player1", {
                position = { 3, 1, 0 },
                skills = { { name = "Man-at-Arms", level = 1 } },
            })
            EffectRegistry.register_unit_skills(ally)
            seed("s44t_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            assert.is_true(
                EffectRegistry.equip_attachment(ally, ITEM, nil, { reason = "deploy" }),
                "PRECONDITION: the target already wears a copy of the item, in its LAST slot"
            )
            dock_calls = {}

            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                State.current_activation = nil -- the free hit killed the caster
                cb({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            assert.are.equal(
                "action_select_skill_reforge_target",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the target picker offered the already-equipped ally"
            )
            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use

            assert.are.same(
                { ITEM },
                State.units[ally].attachments,
                "PRECONDITION: still exactly the one copy it started with -- nothing was appended"
            )
            assert.are.same(
                { ITEM },
                State.players.player1.discard,
                "PRECONDITION: the second copy is still in discard"
            )
            assert.are.equal(0, #dock_calls, "the name tail matched, but the attachment COUNT did not grow")
        end)

        -- 🔴 AND THE NAME TAIL IS STILL LOAD-BEARING, measured (S44 fix round 3):
        -- with the count term alone the whole suite stayed green, so this
        -- example exists rather than an inert `and` term. THE COUNT GROWING IS
        -- NOT PROOF IT GREW BY *THIS* ITEM. A reaction to the Reforge equip can
        -- append a different attachment to the same target, so the tail is
        -- somebody else's item while the count is up. Docking then flies
        -- `item_name`'s card onto a slot holding a different attachment and
        -- staples its GUID there -- the S27 C3 failure. Refusing leaves the item
        -- unbound, which that block already rules is the safe failure.
        it("docks nothing when the count grew by a DIFFERENT item", function()
            local OTHER = "S44T Buckler"
            _G.CARD_DB[OTHER] = { name = OTHER, card_type = "attachment", rank = "basic", echo_cost = 1, skills = {} }
            local caster, ally = seed_reforge()

            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                -- Something other than the Reforge item landed on the target.
                EffectRegistry.equip_attachment(ally, OTHER, nil, { reason = "play" })
                cb({ valid = true })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use
            _G.CARD_DB[OTHER] = nil

            assert.are.same(
                { OTHER },
                State.units[ally].attachments,
                "PRECONDITION: the count grew, but by an item that is not the one Reforge named"
            )
            assert.are.equal(0, #dock_calls, "a grown count is not proof it grew by THIS item")
        end)

        it("the normal path still docks once and binds the returned GUID", function()
            local caster, ally = seed_reforge()

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            State.resolve_decision({ target_id = ally, confirmed = true })

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: Reforge equipped the item")
            assert.are.equal(1, #dock_calls, "exactly one dock")
            assert.are.equal(ITEM, dock_calls[1].item_name)
            assert.are.equal(ally, dock_calls[1].target_id)
            assert.are.equal(
                "s44t-docked-guid",
                State.units[ally].attachment_guids and State.units[ally].attachment_guids[1],
                "and the returned GUID is bound to the attachment it just equipped"
            )
        end)
    end)

    -- =====================================================================
    -- `yield_to_queue` at the DRAIN level (S44 fix round 2)
    -- =====================================================================

    -- These pin the flag's semantics on `State._drain_decision_queue` itself,
    -- independent of anything in phases.lua -- so a future change to the guard
    -- cannot quietly take the drain's contract with it. Deliberately in THIS
    -- file rather than spec/state_spec.lua: `state.lua` is Stage C's for this
    -- round but `state_spec.lua` is not listed as mine, and a stage that does
    -- own it would collide.
    describe("yield_to_queue in State._drain_decision_queue", function()
        ---@param t string
        ---@param yield boolean|nil
        ---@return table
        local function entry(t, yield)
            return {
                type = t,
                player_key = "player1",
                context = {},
                callback = function() end,
                yield_to_queue = yield and true or nil,
            }
        end

        it("promotes the first entry WITHOUT the flag, leaving a yielding head queued", function()
            State._decision_queue = { entry("yielder", true), entry("chain_step", false) }

            State._drain_decision_queue()

            assert.are.equal("chain_step", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue, "the yielding entry keeps its place")
            assert.are.equal("yielder", State._decision_queue[1].type)
            State._decision_queue = {}
        end)

        it("promotes the HEAD when every remaining entry carries the flag", function()
            State._decision_queue = { entry("yielder_a", true), entry("yielder_b", true) }

            State._drain_decision_queue()

            assert.are.equal(
                "yielder_a",
                State.pending_decision and State.pending_decision.type,
                "yielding to nothing is not starvation -- the head goes up"
            )
            State._decision_queue = {}
        end)

        it("leaves plain FIFO untouched when nothing yields", function()
            State._decision_queue = { entry("first", false), entry("second", false) }

            State._drain_decision_queue()

            assert.are.equal("first", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("second", State._decision_queue[1].type)
            State._decision_queue = {}
        end)

        it("still picks a non-table head, so the drain's own error path is unchanged", function()
            -- spec/state_spec.lua pins that a non-table entry is caught, logged
            -- and dropped rather than escaping with the latch held. The pick must
            -- not skip past it on the grounds that it has no flag to read.
            State._decision_queue = { "not_a_table", entry("after", false) }

            State._drain_decision_queue()

            assert.are.equal("after", State.pending_decision and State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue, "the junk entry was consumed, not skipped")
            assert.is_falsy(State._draining_decision_queue)
            State._decision_queue = {}
        end)

        -- 🔴 THE PICK LOOP RUNS OUTSIDE THE PER-ENTRY pcall, so reading a field
        -- off junk there escapes a function whose doc block says NEVER THROWS.
        -- A STRING is safe by accident (Lua gives strings a metatable, so
        -- `("x").yield_to_queue` is nil) -- which is why state_spec's existing
        -- `"not_a_table"` case cannot measure this. A NUMBER or a boolean throws
        -- "attempt to index a number value". The `type(candidate) ~= "table"`
        -- term in the pick is what keeps that inside the pcall where the drain's
        -- own error handling can log and drop it.
        it("does not throw while picking when the queue holds a NUMBER", function()
            State._decision_queue = { 42, entry("after", false) }

            assert.has_no.errors(function()
                State._drain_decision_queue()
            end)

            assert.are.equal("after", State.pending_decision and State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
            assert.is_falsy(State._draining_decision_queue, "and the latch is not left held")
            State._decision_queue = {}
        end)
    end)
end)
