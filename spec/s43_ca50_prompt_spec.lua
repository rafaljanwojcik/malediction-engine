-- S43 / CA-50: Hammerhaft's Heritage asks before it draws.
--
-- The printed text is "whenever you play an item, you MAY draw a card". The
-- engine drew unconditionally, from inside `EffectRegistry.equip_attachment`,
-- on every non-relic equip in the tree. This file drives the queue with
-- `State._decision_auto_resolver` OFF -- the real prompt, promoted and resolved
-- by hand -- because the whole claim is about a decision a seat gets to make.
--
-- The registry-side vocabulary (opts.reason, the defaults, the new emitter)
-- lives in `spec/s43_ca50_registry_spec.lua`.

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

describe("S43 CA-50: the Hammerhaft 'may draw' prompt", function()
    local ITEM = "S43P Blade"
    local UNIT = "S43P Unit"

    local said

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

    ---S130: Barter's targets { item, return, ally }. The card equips only "If
    ---you do" return "an item you own in play" (card text), so the ally first
    ---wears a spare (a `transfer`, which raises no Hammerhaft offer) and returns
    ---it; it then has room for the tutored item, as before.
    ---@param ally string
    ---@return table targets
    local function barter_for(ally)
        _G.CARD_DB["S43P Spare"] =
            { name = "S43P Spare", card_type = "attachment", rank = "basic", echo_cost = 1, skills = {} }
        assert.is_true(EffectRegistry.equip_attachment(ally, "S43P Spare", nil, { reason = "transfer" }))
        return { ITEM, ally .. "|S43P Spare", ally }
    end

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

        -- 🔴 THE POINT OF THIS FILE. With a resolver installed, enqueue_decision
        -- bypasses the queue entirely and answers inline -- which is the one
        -- thing that cannot measure a prompt.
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

        State.players.player1.echo = 30
        State.players.player1.deck = { "S43P Alpha", "S43P Bravo", "S43P Charlie" }
        State.players.player1.hand = {}
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =========================================================
    -- The prompt itself
    -- =========================================================

    it("a PLAY equip raises hammerhafts_heritage_draw for the owning seat", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")

        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        local d = State.pending_decision
        assert.is_not_nil(d, "the seat must be ASKED -- the card says 'may'")
        assert.are.equal("hammerhafts_heritage_draw", d.type)
        assert.are.equal("player1", d.player_key, "the prompt belongs to the seat that owns the legacy")
        assert.are.equal(ITEM, d.context and d.context.item_name, "and it names the item that was played")
        assert.are.equal(u, d.context and d.context.unit_id)
        assert.are.equal(0, #State.players.player1.hand, "nothing is drawn until the seat says so")
    end)

    it("answering {draw = true} draws exactly one card, hand +1 and deck -1", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local drew = 0
        local real_draw = Phases.draw_card
        Phases.draw_card = function(pk)
            drew = drew + 1
            return real_draw(pk)
        end
        local u = seed("s43p_a", "player1")
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        State.resolve_decision({ draw = true })

        assert.are.equal(1, drew, "exactly one Phases.draw_card call")
        assert.are.same({ "S43P Alpha" }, State.players.player1.hand)
        assert.are.equal(2, #State.players.player1.deck)
        assert.is_nil(State.pending_decision, "and the prompt is gone")
    end)

    it("answering {draw = false} draws nothing and leaves the queue empty", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        State.resolve_decision({ draw = false })

        assert.are.equal(0, #State.players.player1.hand, "declining is legal and costs nothing")
        assert.are.equal(3, #State.players.player1.deck)
        assert.is_nil(State.pending_decision)
        assert.are.equal(0, #State._decision_queue)
    end)

    it("a nil answer draws nothing either -- only an explicit draw draws", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        State.resolve_decision(nil)

        assert.are.equal(0, #State.players.player1.hand)
        assert.are.equal(3, #State.players.player1.deck)
    end)

    it("an EMPTY deck raises no prompt at all -- this effect must never end a game", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1.deck = {}
        local u = seed("s43p_a", "player1")

        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        assert.is_nil(State.pending_decision, "a prompt whose only answer is 'lose the game' is not a choice")
        assert.are.equal(0, #State._decision_queue)
        assert.is_nil(State.players.player1.deck_empty_loss, "and nothing tripped the deck-out")
        assert.is_nil(State.game_result)
        assert.are.equal(1, count_said("Hammerhaft"), "but the seat is told why nothing happened")
    end)

    it("the prompt does not reach the opponent's seat", function()
        Legacies.register("player2", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")

        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        assert.is_nil(State.pending_decision, "player2's legacy says nothing about player1's items")
    end)

    -- =========================================================
    -- Displacement: every play site raises its OWN next prompt
    -- =========================================================

    it("a plain set_pending_decision displaces the prompt, and the rescue brings it back", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION: it is live")

        -- Exactly what the deploy flow, Barter's terminal and the action prompt
        -- all do immediately after the equip returns.
        local flow_answered = false
        State.set_pending_decision({
            type = "s43p_owning_flow",
            player_key = "player1",
            callback = function()
                flow_answered = true
            end,
        })
        assert.are.equal("s43p_owning_flow", State.pending_decision.type, "the flow's own prompt took the slot")

        State.resolve_decision("go")

        assert.is_true(flow_answered)
        assert.is_not_nil(State.pending_decision, "the draw prompt must come back, not be silently dropped")
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)

        State.resolve_decision({ draw = true })
        assert.are.same({ "S43P Alpha" }, State.players.player1.hand)
    end)

    it("a rescued prompt whose deck emptied in the meantime is dropped, not shown", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })

        State.set_pending_decision({
            type = "s43p_owning_flow",
            player_key = "player1",
            callback = function() end,
        })
        State.players.player1.deck = {}

        State.resolve_decision("go")

        assert.is_nil(State.pending_decision, "revalidate refuses an entry whose only answer would end the game")
        assert.is_nil(State.players.player1.deck_empty_loss)
    end)

    -- =========================================================
    -- The REAL deploy-equip flow (phases.lua), driven end to end
    -- =========================================================

    describe("driven through the real deploy equip", function()
        before_each(function()
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            _G.Bridge = {
                hide_reinforcement_anchors = function() end,
                show_attack_target_buttons = function() end,
                clear_unit_buttons = function() end,
                return_bid_card_to_hand = function() end,
                move_card_to_attachment_slot = function() end,
                get_base_radius = function()
                    return 0
                end,
                within_rim = function()
                    return false
                end,
                get_deployable_cards = function()
                    return {}
                end,
            }
            _G.UI_Engine = { update = function() end }
        end)

        ---Seed the pair the deploy examples below share and drive the real
        ---picker to the instant after the equip commits.
        ---@param hand string[]
        ---@return string target_id
        local function equip_through_the_picker(hand)
            local target = State.units["s43p_t"] and "s43p_t" or seed("s43p_t", "player1")
            if not State.units["s43p_spare"] then
                seed("s43p_spare", "player1", { position = { 20, 1, 0 } })
            end
            State.players.player1.hand = hand
            State.players.player1.echo = 10

            -- The real picker, resolved by hand exactly as a click would.
            Phases._prompt_deploy_equip_target("player1", ITEM, nil)
            assert.are.equal("deploy_equip_target", State.pending_decision.type, "PRECONDITION: the picker is up")
            State.resolve_decision({ target_id = target, confirmed = true })
            return target
        end

        -- 🔴 S126 -- AMENDED BY THE JULY 2026 FAQ (p24, WILL OF THE FORGE):
        -- "During the deploy phase, if I play multiple items, when do I draw the
        -- cards granted by the Hamerhaft's Heritage ability? A: After all cards
        -- have been played (meaning, after staging)." The S43 order ruling (the
        -- draw prompt FIRST, the flow's panel behind it) is overridden for the
        -- deploy phase: no offer at the equip; the seat's offers come when it
        -- finishes (Phases._deploy_player_done), one at a time, and the seat
        -- hands over only after answering them. S43's other concern -- never
        -- hand the seat off while it owes an answer -- still holds.
        it("S126: no draw prompt at the equip; 'done' raises it for the SAME seat before the hand-off", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local target = equip_through_the_picker({ ITEM, ITEM })

            assert.are.same({ ITEM }, State.units[target].attachments, "PRECONDITION: the equip landed")
            assert.are.equal("deploy_equip_select", State.pending_decision.type, "the flow goes on, no offer yet")
            assert.are.equal(0, #State._decision_queue)

            State.resolve_decision("done")

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "after all cards are played")
            assert.are.equal("player1", State.pending_decision.player_key)
            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand, "the draw lands")
            assert.are.equal("deploy_select", State.pending_decision.type, "and only then the hand-off")
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal(0, #State._decision_queue, "no stray draw prompt follows the opponent around")
        end)

        it("S126: DECLINING the deferred offer draws nothing and hands off just the same", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            equip_through_the_picker({ ITEM, ITEM })
            State.resolve_decision("done")

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)
            local before = #State.players.player1.hand
            local deck_before = #State.players.player1.deck
            State.resolve_decision({ draw = false })

            assert.are.equal(before, #State.players.player1.hand, "'may' means the seat can say no")
            assert.are.equal(deck_before, #State.players.player1.deck)
            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- The S43 concern, kept: when the equip spends the LAST attachment in
        -- hand the tail's auto-skip finishes the seat -- and the seat still owes
        -- an answer, so the opponent's deploy_select must not come first.
        it("does not hand the seat off while the deferred draw offer is unanswered", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            equip_through_the_picker({ ITEM }) -- the ONLY copy: the hand ends empty
            if State.pending_decision and State.pending_decision.type == "deploy_equip_select" then
                State.resolve_decision("done")
            end

            assert.are.equal(0, #State.players.player1.hand, "PRECONDITION: the equip emptied the hand")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision.type,
                "the seat answers its own offer before the deploy hands over"
            )
            assert.are.equal("player1", State.pending_decision.player_key)

            State.resolve_decision({ draw = true })

            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("a Man-at-Arms' two equips: two offers after staging, one per item PLAYED, in order", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            seed("s43p_t", "player1", { skills = { { name = "Man-at-Arms", level = 1 } } })
            EffectRegistry.register_unit_skills("s43p_t")
            local target = equip_through_the_picker({ ITEM, ITEM })
            assert.are.equal("deploy_equip_select", State.pending_decision.type, "no offer at equip #1")

            Phases._prompt_deploy_equip_target("player1", ITEM, nil)
            assert.are.equal("deploy_equip_target", State.pending_decision.type)
            State.resolve_decision({ target_id = target, confirmed = true })
            assert.are.same({ ITEM, ITEM }, State.units[target].attachments, "PRECONDITION: both slots filled")
            if State.pending_decision and State.pending_decision.type == "deploy_equip_select" then
                State.resolve_decision("done")
            end

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "offer #1")
            State.resolve_decision({ draw = true })
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "offer #2")
            State.resolve_decision({ draw = true })

            assert.are.equal(2, #State.players.player1.hand, "two draws, two cards")
            assert.are.equal("deploy_select", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("a deploy equip that is REFUSED raises no draw prompt", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local target = seed("s43p_t", "player1", { attachments = { ITEM } })
            State.players.player1.hand = { ITEM }
            State.players.player1.echo = 10

            -- The bearer's single item slot is already full, so the equip is
            -- refused and _deploy_equip_execute refunds.
            Phases._deploy_equip_execute("player1", ITEM, target, nil)

            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.are_not.equal("hammerhafts_heritage_draw", d.type, "a refused equip is not a play")
            assert.are.equal(0, #State._decision_queue)
        end)

        -- S126: the two S43 F4/F9/F12 / B4 examples that stood here ("the queued
        -- panel re-reads the hand after the draw", "a recompute that THROWS still
        -- promotes the panel") are REMOVED: their premise -- a draw prompt ahead
        -- of a queued deploy_equip_select -- no longer exists in the deploy phase
        -- (July 2026 FAQ p24, WILL OF THE FORGE: "After all cards have been
        -- played (meaning, after staging)."). The offer now comes after the
        -- seat's last panel; see the examples above.
    end)

    -- =========================================================
    -- The REAL action-phase tails (F3/F11) — a play that equips an item
    -- =========================================================

    describe("driven through the real action tails", function()
        ---Every Bridge.show_activate_buttons call, as { pk = ... }.
        local activate_paints

        before_each(function()
            activate_paints = {}
            _G.Bridge = {
                clear_unit_buttons = function() end,
                show_attack_target_buttons = function() end,
                show_activate_buttons = function(pk)
                    table.insert(activate_paints, pk)
                end,
                show_movement_range = function() end,
                hide_movement_range = function() end,
                release_spell_drop = function() end,
                move_card_to_attachment_slot = function() end,
                get_base_radius = function()
                    return 0
                end,
                -- REAL rim arithmetic with zero-width bases, so the positions
                -- written below are the inches the range checks read. A blanket
                -- `false` here makes Reforge refuse with "target out of range"
                -- and the example measures the stub.
                within_rim = function(a, b, range)
                    local ua, ub = State.units[a], State.units[b]
                    if not ua or not ub then
                        return false
                    end
                    return Movement.to_inches(Movement.distance(ua.position, ub.position)) <= range + 0.001
                end,
            }
            _G.UI_Engine = { update = function() end }
        end)

        -- 🔴 THE SAME DEFECT AS THE DEPLOY ONE, one phase over. `_action_spell`'s
        -- `on_spell_done` and `_action_skill`'s `use_skill` callback both end in
        -- `_drain_granted_actions(function() Phases._prompt_action() end)`, and
        -- `_prompt_action` raised `action_choose_action` PLAINLY -- displacing
        -- the draw prompt the equip had just promoted inline. The rescue put it
        -- on the queue head, where it stayed: the drain only promotes when a
        -- resolve leaves the slot EMPTY, and `action_choose_action`'s callback
        -- always raises the next prompt. The offer arrived a round late, or was
        -- dropped by its own revalidate.
        it("Barter: the caster answers the draw before the action menu comes back", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            Phases._action_spell("player1", "Barter", barter_for(ally))

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the tutored item was equipped")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision.type,
                "the seat that played the item answers first"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue, "and the action menu waits behind it")
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "and the activation resumes -- one answer later, not one ROUND later"
            )
            assert.are.equal(caster, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("Reforge: the SKILL tail queues the action menu the same way", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo" }

            Phases._action_skill(caster, "Reforge", { ITEM, ally })

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: Reforge equipped the item")
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            State.resolve_decision({ draw = false })

            assert.are.equal(0, #State.players.player1.hand, "declined, so nothing drawn")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- 🔴 MEASURED LIVE, round 3, Auric Evenhand reforging a Horned Helmet:
        -- `pending = action_choose_action@player1`, `queue =
        -- [hammerhafts_heritage_draw@player1]` — the draw prompt promoted at the
        -- equip and was then DISPLACED. Reforge does NOT reach the tail this
        -- file's other Reforge example drives: its picker sub-flow calls
        -- `APSkills.use_skill` directly ("not _action_skill", says the comment
        -- at phases.lua) and re-prompts with a plain `Phases._prompt_action()`.
        -- Driving the two-picker chain is the only way to reach that line.
        it("Reforge through the REAL picker chain queues the action menu too", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo" }

            Phases._prompt_action()
            assert.are.equal("action_choose_action", State.pending_decision.type, "PRECONDITION: the menu is up")

            State.resolve_decision({ action = "skill", skill_name = "Reforge" })
            assert.are.equal(
                "action_select_skill_reforge_item",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the item picker opened"
            )

            State.resolve_decision({ choice = ITEM })
            assert.are.equal(
                "action_select_skill_reforge_target",
                State.pending_decision and State.pending_decision.type,
                "PRECONDITION: the target picker opened"
            )

            State.resolve_decision({ target_id = ally, confirmed = true })

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the item came out of the discard")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the picker sub-flow's own re-prompt must queue, exactly like the two tails"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(caster, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- 🔴 A PRE-EXISTING FREEZE, found by fix round 4's walk of "who hands off
        -- if Reforge's retaliation kills the caster". Nobody did. Reforge carries
        -- `provokes_retaliation`, and `APSkills.use_skill` fires that free hit
        -- BEFORE the resolver — so a caster killed by it reports
        -- `{ valid = true, cancelled = true }`, reaches the picker's SUCCESS
        -- branch with `current_activation` already nil, and both arms there were
        -- gated on it with no else. Nothing raised, neither seat could act.
        --
        -- The double injects exactly the shape `use_skill` produces on that path
        -- (activation gone, valid+cancelled, nothing equipped) rather than
        -- building an engaged pair and rolling a lethal free hit — the claim is
        -- about the callback's missing else, not about retaliation arithmetic.
        it("a Reforge whose caster dies to the free hit hands the seat over instead of freezing", function()
            local caster = seed("s43p_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }

            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                State.current_activation = nil -- the free hit killed the caster
                cb({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            assert.are.equal("action_select_skill_reforge_target", State.pending_decision.type, "PRECONDITION")

            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use

            assert.are.equal(
                "action_select_unit",
                State.pending_decision and State.pending_decision.type,
                "the hand-off funnel runs -- before this round the callback raised nothing at all"
            )
            -- WHICH seat activates next is `Actions.get_next_activating_player`'s
            -- business (the double never ran a real defeat, so `last_player` was
            -- never recorded); the claim here is that SOMEBODY was prompted.
            assert.is_string(State.pending_decision.player_key)
            assert.are.equal(0, #State._decision_queue, "and nothing is queued: no equip happened, so no draw prompt")
        end)

        -- 🔴 S44 (a). THE SAME ARM, WITH THE OPPONENT'S OFFER LIVE — and the
        -- reason S43's comment on that hand-off ("NO `{ queue = true }` here,
        -- deliberately: the free hit precedes the resolver, so on this path
        -- nothing was equipped and no draw prompt can be live to wait for") was
        -- WRONG. It only looked at the CASTER's seat. THE FREE HIT IS A KILL
        -- SITE: the kill belongs to the OPPONENT, so their Liastrum Transmuter /
        -- Chaotic Impulse fires on `on_unit_defeated` and free-casts Barter /
        -- Call to Arms onto one of THEIR units, equipping with `reason = "play"`
        -- and promoting THEIR Hammerhaft offer inline. The plain hand-off then
        -- displaced a prompt the opponent still owed an answer to.
        --
        -- J-3 applies and is asserted: the live prompt belongs to the INCOMING
        -- seat, so the badge flips IMMEDIATELY rather than being deferred —
        -- deferring would hold "P1 Turn" on a player who has already finished
        -- while player 2 answers their own prompt.
        it("a Reforge free hit that kills the caster waits for the KILLER's own draw prompt", function()
            Legacies.register("player2", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            local foe = seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            State.players.player2.deck = { "S43P Delta", "S43P Echo" }

            -- `provokes_retaliation` fires the free hit BEFORE the resolver, so
            -- the double kills first and the free cast rides the defeat — the
            -- real ordering, not a hand-nilled activation.
            local saved_use = APSkills.use_skill
            APSkills.use_skill = function(_uid, _skill, _targets, cb)
                Combat.process_defeat(caster, nil)
                EffectRegistry.equip_attachment(foe, ITEM, nil, { reason = "play" })
                cb({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
            end

            Phases._prompt_skill_reforge_target(caster, "Reforge", ITEM)
            assert.are.equal("action_select_skill_reforge_target", State.pending_decision.type, "PRECONDITION")

            State.resolve_decision({ target_id = ally, confirmed = true })
            APSkills.use_skill = saved_use

            assert.is_nil(State.current_activation, "PRECONDITION: the free hit ended the activation")
            assert.are.same({ ITEM }, State.units[foe].attachments, "PRECONDITION: the killer's free cast equipped")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the hand-off must not displace the offer the OPPONENT's own kill produced"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)
            assert.are.equal("player2", State._decision_queue[1].player_key)
            assert.are.equal(
                "player2",
                State.active_player,
                "J-3: the offer is the INCOMING seat's, so the badge flips now"
            )

            local before = #State.players.player2.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player2.hand)
            assert.are.equal("action_select_unit", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("with no legacy registered the action menu still promotes inline", function()
            -- The no-reaction path: `State.enqueue_decision` promotes
            -- SYNCHRONOUSLY when the slot is empty, so an ordinary activation is
            -- byte-for-byte what it was before the fix.
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            Phases._action_spell("player1", "Barter", barter_for(ally))

            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- 🔴 THE FOURTH DOOR (fix round 4). Liastrum Transmuter and Chaotic
        -- Impulse both listen on `on_unit_defeated` and offer the seat a FREE
        -- CAST of a channel/swift from hand — Barter and Call to Arms qualify.
        -- So an ATTACK that kills something can end with the draw prompt live,
        -- and control comes back through `_action_attack`'s tail, which raised
        -- plainly. The listener below is that shape, minus the legacy's prompt
        -- chain: what it pins is the TAIL, not the legacy.
        it("an attack whose kill triggers a free cast lets the seat answer first", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local attacker = seed("s43p_attacker", "player1", { position = { 0, 1, 0 } })
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            local victim = seed("s43p_victim", "player2", { position = { 0.5, 1, 0 } })
            State.units[victim].health = 1
            Engagement.update()
            Actions.begin_activation(attacker)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30
            -- Force the roll so the example cannot fail on a bad d20.
            Combat._die_override = 20
            Combat._die_override_persist = true

            Events.on("on_unit_defeated", function()
                Spells.play_spell("player1", "Barter", barter_for(ally))
            end, { source_id = "s43p_free_cast", priority = 4 })

            Phases._action_attack(attacker, victim, "melee")

            Combat._die_override = nil
            Combat._die_override_persist = false
            Events.off("s43p_free_cast")

            assert.is_nil(State.units[victim], "PRECONDITION: the attack killed something")
            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the free cast equipped an item")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the attack tail must queue behind the prompt its own kill produced"
            )
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- The attack tail's OTHER exit: the attacker did not survive the
        -- exchange. Same free cast, same live draw prompt, but control leaves
        -- through `_action_after_activation` instead of the re-prompt — so that
        -- call needs the flag too, or the opponent's picker displaces a panel
        -- the dead unit's seat still owes an answer to.
        it("an attack that kills BOTH sides still lets the attacker's seat answer first", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local attacker = seed("s43p_attacker", "player1", { position = { 0, 1, 0 } })
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            local victim = seed("s43p_victim", "player2", { position = { 0.5, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            State.units[victim].health = 1
            Engagement.update()
            Actions.begin_activation(attacker)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30
            Combat._die_override = 20
            Combat._die_override_persist = true

            Events.on("on_unit_defeated", function(data)
                if data.unit_id ~= victim then
                    return
                end
                Spells.play_spell("player1", "Barter", barter_for(ally))
                -- ...and the exchange takes the attacker too.
                Combat.process_defeat(attacker, nil)
            end, { source_id = "s43p_free_cast_both", priority = 4 })

            Phases._action_attack(attacker, victim, "melee")

            Combat._die_override = nil
            Combat._die_override_persist = false
            Events.off("s43p_free_cast_both")

            assert.is_nil(State.current_activation, "PRECONDITION: the attacker's activation ended too")
            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the free cast equipped an item")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the hand-off must wait behind the outgoing seat's own prompt"
            )
            assert.are.equal("player1", State.active_player, "and the badge has not flipped yet")
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)

            State.resolve_decision({ draw = false })

            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- 🔴 THE OTHER EXIT OF THE SAME TAIL. Both action tails check
        -- `_handoff_if_activation_ended` BEFORE the granted-actions drain: a
        -- resolver can end the activation under them (the shipped case is a
        -- self-move onto Hazardous terrain running the full defeat pipeline).
        -- That exit hands the seat over, and the OPPONENT's `action_select_unit`
        -- would displace a draw prompt the OUTGOING seat has not answered — in
        -- hot-seat, the device changes hands with a panel up that belongs to the
        -- player who just gave it away. The teardown still runs immediately;
        -- only the incoming seat's PROMPT waits.
        it("a play that ENDS the activation still lets the caster answer before the seat changes", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            -- The activation ends UNDER the tail, after the equip has already
            -- raised the draw prompt. Driven through the real defeat pipeline
            -- rather than by nilling the field, so `current_activation` is torn
            -- down the way combat.lua tears it down.
            Events.on("on_spell_resolved", function()
                Combat.process_defeat(caster, nil)
            end, { source_id = "s43p_kill_caster" })

            Phases._action_spell("player1", "Barter", barter_for(ally))

            assert.is_nil(State.current_activation, "PRECONDITION: the play ended the activation")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision.type,
                "the outgoing seat answers its own prompt before the device changes hands"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)
            assert.are.equal("player2", State._decision_queue[1].player_key)

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal("action_select_unit", State.pending_decision.type, "and THEN the opponent picks a unit")
            assert.are.equal("player2", State.pending_decision.player_key)
            Events.off("s43p_kill_caster")
        end)

        ---Seed the pair, kill the caster on resolution, and drive the spell —
        ---i.e. reach "draw prompt live, the opponent's picker queued behind it".
        ---@return string caster
        local function play_that_ends_the_activation()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30
            Events.on("on_spell_resolved", function()
                Combat.process_defeat(caster, nil)
            end, { source_id = "s43p_kill_caster" })
            Phases._action_spell("player1", "Barter", barter_for(ally))
            return caster
        end

        -- 🔴 B2. `lua/ui.lua` paints the "P1 Turn / P2 Turn" badge straight off
        -- State.active_player. Flipping it when the picker is merely SCHEDULED
        -- named the incoming seat for the whole length of the outgoing seat's
        -- draw prompt — the HUD said "P2 Turn" over a panel only P1 could
        -- answer. The flip now rides with the picker's promotion.
        it("the seat badge still names the OUTGOING seat while its draw prompt is up", function()
            play_that_ends_the_activation()

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)
            assert.are.equal(
                "player1",
                State.active_player,
                "the device has not changed hands yet, so neither may the badge"
            )

            State.resolve_decision({ draw = false })

            assert.are.equal("player2", State.active_player, "and it flips exactly when the picker appears")
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            Events.off("s43p_kill_caster")
        end)

        -- 🔴 B3. Same reasoning one layer down: the Activate buttons are the
        -- INCOMING seat's, painted on the board. Built at queue time they sat
        -- there, clickable, while the outgoing seat still owed an answer.
        it("does not paint the incoming seat's Activate buttons until its picker promotes", function()
            play_that_ends_the_activation()

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type)
            assert.are.same({}, activate_paints, "nothing may be painted for a seat whose turn has not started")

            State.resolve_decision({ draw = false })

            assert.are.same({ "player2" }, activate_paints, "painted once, with the prompt")
            Events.off("s43p_kill_caster")
        end)

        -- 🔴 B1, the action-menu entry. A queued `action_choose_action`
        -- describes an activation that can be OVER by promotion time. Promoting
        -- it paints a menu for a unit that is gone and lands the next click in
        -- `_action_execute`'s documented-defensive `act == nil` branch. The
        -- revalidate refuses — and, because a bare refusal would drop the only
        -- thing left to raise, it hands the seat over inline first.
        it("a queued action menu whose activation ended is dropped, and the seat hands over instead", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            Phases._action_spell("player1", "Barter", barter_for(ally))

            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION")
            assert.are.equal("action_choose_action", State._decision_queue[1].type, "PRECONDITION: the menu is queued")

            -- The activation ends while the entry waits: a reaction answered
            -- during the wait defeats the caster.
            Combat.process_defeat(caster, nil)
            assert.is_nil(State.current_activation, "PRECONDITION: the queued menu is now stale")

            State.resolve_decision({ draw = true })

            assert.are.equal(
                "action_select_unit",
                State.pending_decision and State.pending_decision.type,
                "the stale menu is refused and the seat is handed over -- NOT a frozen phase"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal(0, #State._decision_queue, "and nothing stale is left on the queue")
        end)

        -- =========================================================
        -- J-1 (fix round 5): the fourth door was closed in ONE of four
        -- structurally identical tails. A legacy free cast can follow ANY kill,
        -- so every terminal a kill can return through needs the flag.
        --
        -- Each example stubs `Actions.perform_attack` / `Combat.resolve_retaliation`
        -- to promote a REAL draw prompt (a real `reason = "play"` equip through
        -- the real Hammerhaft handler) and then complete. The claim is about the
        -- TAIL, not about the combat under it, and the combat is already the
        -- subject of two other examples in this file.
        -- =========================================================

        ---Replace `Actions.perform_attack` with one that raises the draw prompt
        ---the way a legacy free cast would, then reports success.
        ---@param equip_on string unit the free cast equips
        ---@param end_activation boolean|nil also tear the activation down
        ---@return function restore
        local function attack_that_triggers_a_free_cast(equip_on, end_activation)
            local saved = Actions.perform_attack
            Actions.perform_attack = function(_uid, _tid, _kind, cb)
                EffectRegistry.equip_attachment(equip_on, ITEM, nil, { reason = "play" })
                if end_activation then
                    State.current_activation = nil
                end
                cb({ valid = true })
            end
            return function()
                Actions.perform_attack = saved
            end
        end

        ---A charger 2" from its target, with a clear line and a spare ally off
        ---to the side for the free cast to equip.
        ---@return string charger, string target, string ally
        local function seed_charge()
            local charger = seed("s43p_charger", "player1", { position = { 0, 1, 0 } })
            local target = seed("s43p_target", "player2", { position = { 2, 1, 0 } })
            local ally = seed("s43p_ally", "player1", { position = { 0, 1, 6 } })
            Engagement.update()
            Actions.begin_activation(charger)
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo" }
            return charger, target, ally
        end

        it("the CHARGE tail queues the action menu behind the draw prompt", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local charger, target, ally = seed_charge()
            local restore = attack_that_triggers_a_free_cast(ally, false)

            Phases._action_charge_execute(charger, target, { 1.2, 1, 0 })
            restore()

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the free cast equipped")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "a charge IS a melee attack -- its tail is the attack tail's twin and needs the same flag"
            )
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_choose_action", State._decision_queue[1].type)
        end)

        it("the CHARGE tail's hand-off arm queues the opponent's picker too", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local charger, target, ally = seed_charge()
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            local restore = attack_that_triggers_a_free_cast(ally, true)

            Phases._action_charge_execute(charger, target, { 1.2, 1, 0 })
            restore()

            assert.is_nil(State.current_activation, "PRECONDITION: the exchange ended the activation")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the charger's seat answers before the device changes hands"
            )
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)
        end)

        it("the CLEAVE free attack's hand-off arm queues the picker", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local attacker = seed("s43p_attacker", "player1", { position = { 0, 1, 0 } })
            local victim = seed("s43p_victim", "player2", { position = { 0.5, 1, 0 } })
            local ally = seed("s43p_ally", "player1", { position = { 0, 1, 6 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(attacker)
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo" }
            State.current_activation.free_melee_attack = true
            local restore = attack_that_triggers_a_free_cast(ally, true)

            Phases._drain_cleave_attacks(attacker, function() end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type, "PRECONDITION")
            State.resolve_decision({ target_id = victim })
            restore()

            assert.is_nil(State.current_activation, "PRECONDITION: the free attack cost the attacker its activation")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "a Cleave free attack is a kill site like any other"
            )
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)
        end)

        -- 🔴 THE SEATS ARE REVERSED HERE, which is what makes this arm worth its
        -- own example: the killer is the OPPONENT's retaliator, so the free cast
        -- and its draw prompt belong to the seat that is about to become active.
        -- The picker still queues behind the prompt — but the badge must flip
        -- IMMEDIATELY (J-3), because the device is already theirs.
        it("a MOVE that dies to a free hit queues the KILLER's picker behind the KILLER's prompt", function()
            Legacies.register("player2", "Hammerhaft's Heritage")
            local mover = seed("s43p_mover", "player1", { position = { 0, 1, 0 } })
            local foe = seed("s43p_foe", "player2", { position = { 0.4, 1, 0 } })
            local foe_ally = seed("s43p_foe_ally", "player2", { position = { 0, 1, 6 } })
            Engagement.update()
            Actions.begin_activation(mover)
            State.players.player2.deck = { "S43P Alpha", "S43P Bravo" }
            assert.is_true(Engagement.is_engaged(mover), "PRECONDITION: leaving engagement provokes a free hit")

            local saved_ret = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(_rid, tid, cb)
                -- The free hit kills the mover, and the kill triggers the
                -- OPPONENT's legacy free cast onto their own ally.
                EffectRegistry.equip_attachment(foe_ally, ITEM, nil, { reason = "play" })
                Combat.process_defeat(tid, foe)
                cb(nil)
            end

            Phases._action_move(mover, { 3, 1, 0 })
            Combat.resolve_retaliation = saved_ret

            assert.is_nil(State.units[mover], "PRECONDITION: the free hit killed the mover")
            assert.are.same({ ITEM }, State.units[foe_ally].attachments, "PRECONDITION: the free cast equipped")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the killer's own offer must not be displaced by the hand-off it caused"
            )
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)
            assert.are.equal(
                "player2",
                State.active_player,
                "J-3: the live prompt belongs to the INCOMING seat, so the badge flips now rather than waiting"
            )
        end)

        -- 🔴 N1 (fix round 4). The picker's `revalidate` flips the seat and then
        -- repaints: `UI_Engine.update()` and `Bridge.show_activate_buttons`.
        -- Both run inside the DRAIN's pcall, where a throw is indistinguishable
        -- from `return false` -- so a faulting repaint would silently drop the
        -- picker and leave the action phase with no prompt, an empty queue and
        -- the badge already flipped. Same rule as B4: the repaints are pcall'd,
        -- the state decisions are not.
        it("a repaint that THROWS inside the picker's revalidate still promotes it", function()
            play_that_ends_the_activation()
            assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION")

            _G.Bridge.show_activate_buttons = function()
                error("simulated stale-userdata fault in the button paint")
            end

            State.resolve_decision({ draw = false })

            local d = State.pending_decision
            assert.is_table(d, "a failed repaint must never cost the seat its prompt")
            assert.are.equal("action_select_unit", d.type)
            assert.are.equal("player2", d.player_key)
            assert.are.equal("player2", State.active_player, "and the seat decision still stands")
            Events.off("s43p_kill_caster")
        end)

        -- 🔴 M35b (independent mutation verifier). The SKILL tail's
        -- `_handoff_if_activation_ended(actor_owner, { queue = true })` had no
        -- cover. It is reachable only through the SCRIPTED door: the
        -- `action_choose_action` callback forwards `choice.targets` VERBATIM
        -- into `_action_skill` (phases.lua ~1521), so an answer that already
        -- carries them skips the picker chain entirely. ⚠️ Corrected in fix
        -- round 5 -- this note used to cite `run_test all` as the second user of
        -- that door and that was measurably false: `lua/test_harness.lua` never
        -- calls `Phases._action_skill` at all (its only skill drive is
        -- `APSkills.use_skill`, for Bombardment). It is a BOT door -- Stage 3
        -- composes exactly that envelope -- and the seat's own Reforge goes
        -- through the picker instead. Kept and covered rather than removed,
        -- because a supported entry point is not a test artefact.
        it("a SKILL that equips and then ends the activation queues the hand-off too", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1", { skills = { { name = "Reforge", level = 1 } } })
            EffectRegistry.register_unit_skills(caster)
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.discard = { ITEM }
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo" }

            -- Priority 4 (cleanup) runs AFTER Hammerhaft's priority-3 handler,
            -- so the draw prompt is already live when the caster dies.
            Events.on("on_item_equipped", function()
                Combat.process_defeat(caster, nil)
            end, { source_id = "s43p_kill_on_equip", priority = 4 })

            Phases._action_skill(caster, "Reforge", { ITEM, ally })
            Events.off("s43p_kill_on_equip")

            assert.is_nil(State.current_activation, "PRECONDITION: the skill ended its own activation")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision and State.pending_decision.type,
                "the outgoing seat answers before the picker arrives"
            )
            assert.are.equal("player1", State.active_player, "and the badge has not flipped yet")
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_select_unit", State._decision_queue[1].type)

            State.resolve_decision({ draw = false })

            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.equal("player2", State.active_player)
        end)

        -- 🔴 N1's other half. `action_choose_action`'s revalidate does its work
        -- INLINE before declining — and `_action_after_activation` drains
        -- end-of-activation grants and touches Bridge, so it can throw. The
        -- entry is being dropped either way; what the pcall buys is that the
        -- failure is DIAGNOSABLE instead of mute, because a throw here and a
        -- plain refusal are indistinguishable to the drain.
        it("says so when the stale action menu's hand-off itself fails", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            seed("s43p_foe", "player2", { position = { 20, 1, 20 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            Phases._action_spell("player1", "Barter", barter_for(ally))
            assert.are.equal("action_choose_action", State._decision_queue[1].type, "PRECONDITION: the menu is queued")

            Combat.process_defeat(caster, nil) -- the queued menu is now stale
            _G.Bridge.hide_movement_range = function()
                error("simulated stale-userdata fault in the hand-off")
            end

            State.resolve_decision({ draw = true })

            assert.is_true(
                count_said("[Phases] the queued action menu was stale and the hand-off failed") > 0,
                "a hand-off that dies inside the drain must not die silently"
            )
        end)

        -- 🔴 B1, the picker entry. Its precondition is the PHASE. If the action
        -- phase ended while it waited, promoting it would put a unit picker over
        -- whatever the end phase has raised.
        it("a queued picker is dropped when the action phase has already ended", function()
            play_that_ends_the_activation()

            assert.are.equal("action_select_unit", State._decision_queue[1].type, "PRECONDITION: the picker is queued")

            -- Somebody else moved the flow on. (`Phases.advance()` is the real
            -- producer; the field is set directly here so the example measures
            -- the guard rather than the whole end-phase entry sequence.)
            State.current_phase = "end"

            State.resolve_decision({ draw = false })

            assert.is_nil(State.pending_decision, "the stale picker is refused rather than promoted")
            assert.are.equal(0, #State._decision_queue)
            assert.are.equal(
                "player1",
                State.active_player,
                "and the seat is NOT flipped by an entry that never appeared -- the end phase owns it now"
            )
            Events.off("s43p_kill_caster")
        end)

        -- The re-review's gap: Call to Arms reaches the equip through a
        -- different door from Barter (a reveal loop, then `play`), and busted
        -- had never driven it through `_action_spell`'s tail at all.
        it("Call to Arms: the same tail, the same order", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)
            State.players.player1.deck = { "S43P Alpha", "S43P Bravo", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Call to Arms" }
            State.players.player1.echo = 30

            Phases._action_spell("player1", "Call to Arms", { "play", ally })

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: Call to Arms equipped the item")
            assert.are.equal(
                "hammerhafts_heritage_draw",
                State.pending_decision.type,
                "the reveal-loop door raises the same prompt as the tutor door"
            )
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal(1, #State._decision_queue)
            assert.are.equal("action_choose_action", State._decision_queue[1].type)

            local before = #State.players.player1.hand
            State.resolve_decision({ draw = true })

            assert.are.equal(before + 1, #State.players.player1.hand)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(caster, State.pending_decision.context.unit_id)
            assert.are.equal(0, #State._decision_queue)
        end)
    end)

    -- =========================================================
    -- The REAL Barter cast
    -- =========================================================

    describe("driven through the real Barter cast", function()
        it("exactly ONE draw prompt arrives for the tutored item, and Barter's terminal completes", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            Engagement.update()
            Actions.begin_activation(caster)

            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30

            local res = Spells.play_spell("player1", "Barter", barter_for(ally))
            assert.is_true(res and res.valid ~= false, "PRECONDITION: the cast was accepted")
            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the swap equipped the item")

            local d = State.pending_decision
            assert.is_not_nil(d, "the tutored item is a PLAY -- the seat is asked")
            assert.are.equal("hammerhafts_heritage_draw", d.type)
            assert.are.equal(ITEM, d.context.item_name)
            assert.are.equal(0, #State._decision_queue, "and exactly one prompt, not one per registry call")

            -- Barter's terminal still ran: the cast copy left the hand in
            -- post_resolved, and nothing in the resolver was left suspended
            -- behind the legacy's prompt.
            local still_holding = false
            for _, c in ipairs(State.players.player1.hand) do
                if c == "Barter" then
                    still_holding = true
                end
            end
            assert.is_false(still_holding, "the cast completed -- the spell card left the hand")

            local before_deck = #State.players.player1.deck
            State.resolve_decision({ draw = true })
            assert.are.equal(before_deck - 1, #State.players.player1.deck)
            assert.is_nil(State.pending_decision)
        end)

        it("Barter's SWAP arm pays no echo for the item it put BACK in the deck", function()
            Legacies.register("player1", "Hammerhaft's Heritage")
            local caster = seed("s43p_caster", "player1")
            local ally = seed("s43p_ally", "player1", { position = { 3, 1, 0 } })
            _G.CARD_DB["S43P Old"] =
                { name = "S43P Old", card_type = "attachment", rank = "basic", echo_cost = 5, skills = {} }
            assert.is_true(
                EffectRegistry.equip_attachment(ally, "S43P Old", nil, { reason = "transfer" }),
                "PRECONDITION: the bearer wears an item already"
            )
            Engagement.update()
            Actions.begin_activation(caster)

            State.players.player1.deck = { "S43P Alpha", ITEM, "S43P Charlie" }
            State.players.player1.hand = { "Barter" }
            State.players.player1.echo = 30
            local echo_before = State.players.player1.echo

            Spells.play_spell("player1", "Barter", { ITEM, ally .. "|S43P Old", ally })

            assert.are.same({ ITEM }, State.units[ally].attachments, "PRECONDITION: the swap happened")
            local cost = (CARD_DB["Barter"] and CARD_DB["Barter"].echo_cost) or 0
            assert.are.equal(
                echo_before - cost,
                State.players.player1.echo,
                "the returned item went back to the DECK -- Hammerhaft pays for a destruction, not a return"
            )
        end)
    end)

    -- =========================================================
    -- The UI half: the prompt has to be renderable
    -- =========================================================

    it("UI_Decision.show dispatches the type to a handler that paints a prompt", function()
        local painted
        local saved = UI_Decision._show_hammerhafts_heritage_draw
        assert.is_function(saved, "the _show_ handler must exist")
        UI_Decision._show_hammerhafts_heritage_draw = function(d)
            painted = d
        end

        local rendered = UI_Decision.show({
            type = "hammerhafts_heritage_draw",
            player_key = "player1",
            context = { item_name = ITEM },
        })

        UI_Decision._show_hammerhafts_heritage_draw = saved
        assert.is_true(rendered, "an unrecognised type REFUSES the prompt and the raising flow unwinds")
        assert.is_not_nil(painted)
    end)

    it("btn1 is Draw and btn2 is Decline -- the DECISION_BTN_CHOICES row, through the real click handlers", function()
        Legacies.register("player1", "Hammerhaft's Heritage")
        local u = seed("s43p_a", "player1")
        local v = seed("s43p_b", "player1", { position = { 20, 1, 0 } })
        EffectRegistry.equip_attachment(u, ITEM, nil, { reason = "play" })
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION")

        onDecisionBtn1(nil)

        assert.are.same({ "S43P Alpha" }, State.players.player1.hand, "btn1 draws")

        State.players.player1.hand = {}
        EffectRegistry.equip_attachment(v, ITEM, nil, { reason = "play" })
        assert.are.equal("hammerhafts_heritage_draw", State.pending_decision.type, "PRECONDITION: a second prompt")

        onDecisionBtn2(nil)

        assert.are.equal(0, #State.players.player1.hand, "btn2 declines")
        assert.is_nil(State.pending_decision)
    end)

    it("the real handler names the item in the prompt text", function()
        local writes = {}
        local saved_ui = _G.UI
        _G.UI = setmetatable({
            setAttribute = function(id, key, value)
                table.insert(writes, { id = id, key = key, value = value })
            end,
            setAttributes = function(id, attrs)
                for k, v in pairs(attrs) do
                    table.insert(writes, { id = id, key = k, value = v })
                end
            end,
            getAttribute = function()
                return nil
            end,
            setValue = function(id, v)
                table.insert(writes, { id = id, key = "value", value = v })
            end,
        }, {
            -- Every other UI.* the prompt painter reaches for is a no-op here;
            -- what is under test is WHAT it says, not the panel plumbing.
            __index = function()
                return function() end
            end,
        })

        UI_Decision._show_hammerhafts_heritage_draw({
            type = "hammerhafts_heritage_draw",
            player_key = "player1",
            context = { item_name = ITEM },
        })

        _G.UI = saved_ui

        ---@param id string
        ---@param key string
        ---@return string|nil
        local function wrote(id, key)
            local found
            for _, w in ipairs(writes) do
                if w.id == id and w.key == key then
                    found = w.value
                end
            end
            return found
        end

        assert.is_true(#writes > 0, "the handler must reach the HUD prompt painter")
        local text = wrote("enginePromptText", "text")
        assert.is_string(text)
        assert.is_true(text:find(ITEM, 1, true) ~= nil, "the seat has to be told WHICH item: " .. tostring(text))
        assert.is_true(
            text:upper():find("HAMMERHAFT", 1, true) ~= nil,
            "and which effect is asking: " .. tostring(text)
        )
        assert.are.equal("Draw", wrote("enginePromptBtn1", "text"))
        assert.are.equal("Decline", wrote("enginePromptBtn2", "text"))
        assert.are.equal("true", wrote("enginePrompt", "active"), "and the panel is actually shown")
    end)
end)
