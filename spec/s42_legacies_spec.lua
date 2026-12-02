-- S42 Task B (B1): Andravon's Protection's discard-a-card-to-prevent-damage
-- reaction only ever moved the LOGICAL card (Phases._discard_from_hand pops
-- the hand, pushes the discard, fires on_card_discarded with
-- source = "discard_from_hand"). Bridge's only on_card_discarded listener
-- (Bridge._on_card_discarded_reactive_swift, bridge.lua:7520) filters on
-- source == "reactive_swift", so that event moves nothing physical -- the
-- real card sat in the hand zone forever while the engine believed it was
-- discarded. Same shape as Relentless Surge (legacies.lua:~238) and Soul
-- Tethering (legacies.lua:~4739): a guarded_bridge_call mirror in the
-- callback, run only when the logical discard actually happened, BEFORE
-- finish() (G1 -- this callback runs under Combat.apply_damage's
-- continuations drain, and `finish` is the only chain-back to it).
--
-- These specs are a companion to the "Andravon's Protection" describe block
-- in spec/effects/legacies_spec.lua, not a replacement -- that file already
-- covers the prevention arithmetic and the continuation-drain plumbing
-- (displacement, waiting behind a live prompt, on_refused). This file adds
-- only the physical-mirror coverage those specs never touched.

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

describe("S42 Andravon's Protection physical discard mirror", function()
    local function make_unit(id, owner, card_name, opts)
        opts = opts or {}
        local card = CARD_DB and CARD_DB[card_name]
        local stats = opts.stats
            or (card and card.stats)
            or { hp = 10, acc = 5, def = 10, spd = 5, pow = "5/2", rng = 6 }
        State.units[id] = {
            card_name = card_name or "TestUnit",
            owner = owner,
            position = opts.position or { x = 0, y = 0, z = 0 },
            health = opts.health or (stats.hp or 10),
            max_health = opts.max_health or (stats.hp or 10),
            stats = stats,
            skills = opts.skills or {},
            attachments = opts.attachments or {},
            guid = opts.guid or id,
            exhausted = opts.exhausted or false,
        }
        return State.units[id]
    end

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Legacies.register("player1", "Andravon's Protection")
    end)

    after_each(function()
        _G.Bridge = nil
    end)

    it(
        "mirrors the discard via Bridge.discard_hand_card_by_name exactly once, and the "
            .. "damage reduction still lands",
        function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            local discard_calls = {}
            _G.Bridge = {
                discard_hand_card_by_name = function(pk, card_name)
                    table.insert(discard_calls, { pk = pk, card_name = card_name })
                end,
            }

            State._decision_auto_resolver = function(d)
                if d.type == "andravons_protection" then
                    return { card_name = "Card1" }
                end
                return nil
            end

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed)
            assert.are.equal(8, State.units.ally1.health, "10 - (5 - 3 prevented)")
            assert.are.equal(1, #discard_calls)
            assert.are.same({ pk = "player1", card_name = "Card1" }, discard_calls[1])
        end
    )

    it("declining leaves the physical hand untouched", function()
        State.players.player1.hand = { "Card1" }
        make_unit("ally1", "player1", "TestUnit", { health = 10 })

        local discard_calls = {}
        _G.Bridge = {
            discard_hand_card_by_name = function(pk, card_name)
                table.insert(discard_calls, { pk = pk, card_name = card_name })
            end,
        }

        State._decision_auto_resolver = function()
            return nil
        end

        local completed = 0
        Combat.apply_damage("ally1", 5, { source = "spell" }, function()
            completed = completed + 1
        end)

        assert.are.equal(1, completed)
        assert.are.equal(5, State.units.ally1.health, "declined -- full damage lands")
        assert.are.equal(0, #discard_calls, "decline must not touch the physical hand")
    end)

    it(
        "a stale card (no longer in hand) never reaches the physical mirror, and the drain " .. "still completes",
        function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            local discard_calls = {}
            _G.Bridge = {
                discard_hand_card_by_name = function(pk, card_name)
                    table.insert(discard_calls, { pk = pk, card_name = card_name })
                end,
            }

            -- Answer with a card that is no longer in hand at callback time
            -- (Phases._discard_from_hand returns nil -- "stale click").
            State._decision_auto_resolver = function(d)
                if d.type == "andravons_protection" then
                    return { card_name = "NotInHand" }
                end
                return nil
            end

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "the drain advances even though the discard was stale")
            assert.are.equal(5, State.units.ally1.health, "no logical discard -> no prevention")
            assert.are.equal(0, #discard_calls, "the mirror must not fire for a discard that never happened")
            assert.are.equal(1, #State.players.player1.hand, "the real card was never touched")
        end
    )

    it(
        "a throwing Bridge.discard_hand_card_by_name does not stall the damage drain -- the "
            .. "reduction still lands and on_complete still fires exactly once",
        function()
            State.players.player1.hand = { "Card1" }
            make_unit("ally1", "player1", "TestUnit", { health = 10 })

            _G.Bridge = {
                discard_hand_card_by_name = function()
                    error("mock NRE -- stale hand-zone wrapper")
                end,
            }

            State._decision_auto_resolver = function(d)
                if d.type == "andravons_protection" then
                    return { card_name = "Card1" }
                end
                return nil
            end

            local completed = 0
            Combat.apply_damage("ally1", 5, { source = "spell" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "the drain must still advance exactly once despite the mirror fault")
            assert.are.equal(
                8,
                State.units.ally1.health,
                "10 - (5 - 3 prevented) -- the logical reduction is unaffected"
            )
            assert.are.equal(
                0,
                #State.players.player1.hand,
                "the logical discard still happened before the mirror faulted"
            )
        end
    )
end)
