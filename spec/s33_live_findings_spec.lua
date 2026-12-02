-- S33 — the two defects the LIVE drive found that no spec caught.
--
-- Both are reachable only BECAUSE Stages A-E converted the emitters. That is the
-- "unreachable made reachable is new code" rule: widening a filter so a dead
-- branch can finally run is a new feature, and it gets the same scrutiny.
--
-- L1  An `on_activation_start` handler that raises its own prompt and the two
--     activation-start reaction windows contend for the single decision slot,
--     and BOTH lose. Measured live (round 2, Thundersteps' Relentless Surge):
--
--       enemy_activation_start | pd_before=relentless_surge
--       action_phase_any       | pd_before=action_choose_action
--       State._decision_gave_up = action_choose_action / "clobbered"
--
--     The reaction window painted over the legacy prompt; the legacy prompt's
--     chain-back (`finish()` -> `Phases._prompt_action()`) then painted over the
--     reaction. The responder was holding Curse of Lethargy and never saw it.
--     🔴 Stage A1 is the only reason this was not a hard freeze: `refuse_on_clobber`
--     delivered `{responded=false}` and let `begin_activation` continue.
--
-- L2  A reaction-only swift whose resolver needs targets, but whose def carries
--     no `target_slots`, is OFFERED and CHARGED and then does nothing. Measured
--     live with Price of Devotion: 2 echo spent, card discarded, the ally it was
--     played to save DIED, the sacrifice untouched. Before S33 the window was
--     bare so the card was merely inert; converting the emitter turned an inert
--     card into a harmful one.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 live findings", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.initiative = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- =========================================================
    -- L1 — the activation-start slot contention
    -- =========================================================
    describe("L1 an on_activation_start prompt and the reaction windows", function()
        ---Register a handler shaped exactly like Relentless Surge: it enqueues a
        ---decision on on_activation_start, and its refusal chains back by
        ---re-prompting the action. That chain-back is what makes the collision
        ---mutual rather than merely unlucky.
        local function register_surge_like(seen)
            Events.on("on_activation_start", function(data)
                State.enqueue_decision({
                    type = "s33_surge_probe",
                    player_key = State.units[data.unit_id].owner,
                    context = { unit_id = data.unit_id },
                    on_refused = function()
                        table.insert(seen, "surge_refused")
                        -- The real handler's `finish()` reaches
                        -- Phases._prompt_action(), which raises over whatever is
                        -- in the slot. Modelled directly so the test does not
                        -- depend on the whole action-prompt stack.
                        State.set_pending_decision({ type = "action_choose_action", callback = function() end })
                    end,
                    callback = function()
                        table.insert(seen, "surge_answered")
                    end,
                })
            end, { source_id = "s33_surge_probe" })
        end

        it("does not lose the enemy_activation_start window to the handler's prompt", function()
            local seen = {}
            register_surge_like(seen)
            make_unit({ unit_id = "u1", owner = "player1" })
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 20

            local offered = {}
            State._on_pending_decision = function(d)
                if d.type == "swift_reaction" then
                    table.insert(offered, d.context.window_type)
                end
            end

            Actions.begin_activation("u1", function() end)

            assert.are.equal(
                "enemy_activation_start",
                offered[1],
                "the responder never got the window they were holding a card for; offered = "
                    .. table.concat(offered, ",")
            )
            -- 🔴 AND IT MUST STILL BE THERE. Recording the PAINT is not enough and
            -- that weakness is exactly what the live run exposed: the window was
            -- painted, the displaced legacy prompt's chain-back re-prompted the
            -- action, and the reaction was gone before the seat could click it.
            -- A test that stops at `offered[1]` goes green on the broken engine.
            assert.is_table(State.pending_decision, "nothing is pending: the window was painted and then lost")
            assert.are.equal(
                "swift_reaction",
                State.pending_decision.type,
                "the window was painted and then clobbered; the seat sees "
                    .. tostring(State.pending_decision.type)
                    .. " instead"
            )
        end)

        it("does not clobber the handler's own prompt either", function()
            local seen = {}
            register_surge_like(seen)
            make_unit({ unit_id = "u1", owner = "player1" })
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 20

            Actions.begin_activation("u1", function() end)

            assert.are.equal(
                0,
                #seen,
                "the on_activation_start prompt was dropped or refused instead of being answered: "
                    .. table.concat(seen, ",")
            )
        end)

        it("records no clobbered give-up during an ordinary activation", function()
            local seen = {}
            register_surge_like(seen)
            make_unit({ unit_id = "u1", owner = "player1" })
            table.insert(State.players.player2.hand, "Curse of Lethargy")
            State.players.player2.echo = 20
            State._decision_gave_up = nil
            State._decision_gave_up_reason = nil

            Actions.begin_activation("u1", function() end)

            assert.is_nil(
                State._decision_gave_up,
                "a decision was abandoned during a plain activation: "
                    .. tostring(State._decision_gave_up)
                    .. "/"
                    .. tostring(State._decision_gave_up_reason)
            )
        end)
    end)

    -- =========================================================
    -- L2 — offered, charged, and inert
    -- =========================================================
    describe("L2 no reaction is offered that cannot deliver", function()
        ---Every reaction-only swift, the window it answers, and whether its
        ---resolver reads `targets`. A resolver that reads targets needs the def
        ---to be able to COLLECT them — a `target_slots` list, the one-slot
        ---`target_filter` sugar, or a `_default_reaction_targets` arm. With none
        ---of the three, door 9 walks an empty slot list, hands the resolver `{}`,
        ---and the resolver returns early having spent the echo.
        local NEEDS_TARGETS = {
            ["Shifting Winds"] = "attack_declared",
            ["Rush of Salvation"] = "attack_declared",
            ["Brewing Fate"] = "after_attack_roll",
            ["Fortune's Favor"] = "after_attack_roll",
            ["Arcane Mirroring"] = "action_resolved",
            ["Endless Rage"] = "action_phase_any",
            ["Price of Devotion"] = "ally_lethal_damage",
        }

        for card, window in pairs(NEEDS_TARGETS) do
            it("does not offer " .. card .. " while it cannot collect its targets", function()
                local def = Spells.DEFINITIONS[card]
                assert.is_not_nil(def, card .. " is not a defined spell")

                local can_collect = (def.target_slots ~= nil) or (def.target_filter ~= nil)
                if can_collect then
                    -- The def has been migrated: nothing to assert here, the
                    -- slot walk owns it now.
                    return
                end

                -- Not migrated yet -> it must be SUPPRESSED, not offered.
                local ctx = { target_id = "victim", actor_id = "actor", unit_id = "actor", attacker_id = "actor" }
                local live = SpellsSwift.is_reaction_live(card, window, ctx, "player2")
                assert.is_false(
                    live,
                    card
                        .. " is offered at "
                        .. window
                        .. " but has no way to collect the targets its resolver reads — "
                        .. "the seat pays echo, the card is discarded, and nothing happens"
                )
            end)
        end

        it("still offers the cards that read only the trigger context", function()
            -- The four that genuinely need no answer. Suppressing these would be
            -- the opposite mistake, and it is the one that is silent.
            local ctx = { unit_id = "actor", target_id = "victim", result = { result_type = "hit" } }
            State.add_test_unit({ unit_id = "actor", owner = "player1" })
            State.add_test_unit({ unit_id = "victim", owner = "player2" })
            for card, window in pairs({
                ["Curse of Lethargy"] = "enemy_activation_start",
                ["Dreadheart's Presence"] = "enemy_activation_start",
                ["Seize the Initiative"] = "first_activator_declared",
                ["Disembody"] = "hit_scored",
            }) do
                assert.is_true(
                    SpellsSwift.is_reaction_live(card, window, ctx, "player2"),
                    card .. " was suppressed, but it needs no targets at all"
                )
            end
        end)
    end)
end)
