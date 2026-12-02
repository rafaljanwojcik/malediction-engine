-- S32 Stage C: the reaction-prompt control.
--
-- TWO INDEPENDENT PIECES that share one scan.
--
-- C1 -- NEVER OFFER A REACTION THAT CANNOT DO ANYTHING. The availability scan
-- tested timing and echo and nothing else, so a swift whose picker would open
-- empty was still offered: the responder clicks it, the walk aborts with "No
-- cards to name for X", and the window closes having interrupted the game for
-- nothing. (It costs no echo -- the walk runs above the deduction -- but it is
-- still a dead offer, and a dead offer at an interrupt is worse than one on your
-- own turn.)
--
-- ⚠️ THE TRAP IS SCOPING, and it is the reason the liveness test is the SAME
-- function the answer callback uses. The four wards declare
-- `target_filter = "allies"` and then take their target from
-- `context.target_id`; a scan that evaluated the FILTER instead of
-- `_default_reaction_targets` would be asking a different question from the one
-- the callback answers. That is the Barter shape (answer_protocol §8 ruling 1)
-- one level down: a card offered and then unplayable.
--
-- C2 -- THE PER-SEAT TOGGLE. `State.players[pk].swift_prompts`, read as
-- `~= false` so a save written before the field existed defaults to ON. It rides
-- serialize/deserialize for free because `players` is deep-copied wholesale.
--
-- C3 -- THE PRIVATE NOTICE. A seat that turned prompts off and then missed a
-- genuine reaction window is told so, and only that seat: the opponent must not
-- learn what was in the hand. DELIBERATELY NARROWED: only the TOGGLE raises the
-- notice, never C1. "You held a card with no legal target" is not a lost
-- opportunity, and saying it every window would be noise.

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
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S32 the reaction-prompt control", function()
    local said
    ---Every broadcastToColor call: {msg, color}.
    local whispers
    ---Every UI.setAttribute call: {id, attr, val}.
    local ui_calls
    ---Each probe-resolver dispatch.
    local dispatched

    local FALLEN = "Dead-at-Arms"
    local NOT_FALLEN = "Knight of Astaris"

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_guid = opts.card_guid or ("card_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 3, 1, 4 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Register a synthetic reaction-only swift in the `spell_play` window.
    local function probe(name, def_extra)
        CARD_DB[name] = { name = name, card_type = "swift", rank = "elite", echo_cost = 2 }
        local def = { spell_type = "swift", echo_cost = 2, effect = "s32_probe", timing = { window = "spell_play" } }
        for k, v in pairs(def_extra or {}) do
            def[k] = v
        end
        Spells.DEFINITIONS[name] = def
        return name
    end

    ---Open the probe window and report what came back.
    local function open_window(ctx)
        local context = { player_key = "player1", card_name = "Twin Flames", card_type = "channel", targets = {} }
        for k, v in pairs(ctx or {}) do
            context[k] = v
        end
        local got = {}
        SpellsSwift.check_timing_window("spell_play", context, function(result)
            table.insert(got, result)
        end)
        return got
    end

    ---The swifts the window actually offered, or nil when it never prompted.
    local function offered()
        local d = State.pending_decision
        if not d or d.type ~= "swift_reaction" then
            return nil
        end
        return d.context.available_swifts
    end

    local function has(list, name)
        for _, v in ipairs(list or {}) do
            if v == name then
                return true
            end
        end
        return false
    end

    local function whispered_to(color, needle)
        for _, w in ipairs(whispers) do
            if w.color == color and type(w.msg) == "string" and w.msg:find(needle, 1, true) then
                return true
            end
        end
        return false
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
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        said = {}
        whispers = {}
        ui_calls = {}
        dispatched = {}

        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.broadcastToColor = function(msg, color, tint)
            table.insert(whispers, { msg = msg, color = color, tint = tint })
        end
        -- ⚠️ BOTH SEATS OCCUPIED, and it is load-bearing rather than decoration.
        -- `Bridge.whisper` (S32 fix round) only reaches a colour a human is
        -- actually sitting at -- TTS's broadcastToColor THROWS otherwise, which
        -- measured live as a stranded defeat. With no Player table these tests
        -- would exercise the hot-seat public fallback instead of the private
        -- channel they are named for.
        _G.Player = {
            Red = { color = "Red", seated = true },
            Blue = { color = "Blue", seated = true },
            Green = { color = "Green", seated = false },
        }
        State.set_hot_seat(false)
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        Bridge.show_spell_target_buttons = function(list)
            return #(list or {})
        end
        Bridge.clear_unit_buttons = function() end

        SpellsSwift._swift_resolvers["s32_probe"] = function(_def, targets, player_key)
            table.insert(dispatched, { targets = targets, player_key = player_key })
        end
    end)

    after_each(function()
        SpellsSwift._swift_resolvers["s32_probe"] = nil
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =====================================================================
    -- C1 -- liveness
    -- =====================================================================

    describe("C1 -- a reaction with nothing to do is not offered", function()
        it("offers a card_name slot whose pile HAS a legal entry", function()
            local name = probe("S32 Slotted", {
                target_slots = {
                    {
                        kind = "card_name",
                        source = "discard",
                        source_owner = "caster",
                        card_filter = function(card)
                            return type(card) == "table" and card.card_type == "unit"
                        end,
                    },
                },
            })
            State.players.player2.hand = { name }
            State.players.player2.discard = { NOT_FALLEN }

            open_window()
            assert.is_true(has(offered(), name), "one legal entry is enough")
        end)

        it("withholds the same card when the filter matches nothing", function()
            local name = probe("S32 Slotted", {
                target_slots = {
                    {
                        kind = "card_name",
                        source = "discard",
                        source_owner = "caster",
                        card_filter = function(card)
                            return type(card) == "table" and card.card_type == "unit"
                        end,
                    },
                },
            })
            State.players.player2.hand = { name }
            State.players.player2.discard = { "Twin Flames" } -- a channel, not a unit

            local got = open_window()
            assert.is_nil(offered(), "a picker that would open empty must not be offered at all")
            assert.are.equal(1, #got)
            assert.is_falsy(got[1].responded)
        end)

        it("withholds a target_filter card when the responder has no legal target", function()
            local name = probe("S32 Filtered", { target_filter = "enemies" })
            State.players.player2.hand = { name }
            -- No player1 units at all, so "enemies" (relative to player2) is empty.
            make_unit("ally", "player2")

            open_window()
            assert.is_nil(offered())
        end)

        it("offers the same card the moment a legal target exists", function()
            local name = probe("S32 Filtered", { target_filter = "enemies" })
            State.players.player2.hand = { name }
            make_unit("ally", "player2")
            make_unit("foe", "player1")

            open_window()
            assert.is_true(has(offered(), name))
        end)

        it("still offers a card whose LEADING slot is optional", function()
            -- An optional slot skips itself on an empty candidate list, so the
            -- cast is answerable no matter what the pile holds.
            local name = probe("S32 Optional", {
                target_slots = {
                    {
                        kind = "card_name",
                        source = "discard",
                        source_owner = "caster",
                        optional = true,
                        card_filter = function()
                            return false
                        end,
                    },
                },
            })
            State.players.player2.hand = { name }
            State.players.player2.discard = { NOT_FALLEN }

            open_window()
            assert.is_true(has(offered(), name), "an optional slot is always answerable")
        end)

        it("still offers a card with no target shape at all", function()
            local name = probe("S32 Shapeless", {})
            State.players.player2.hand = { name }
            open_window()
            assert.is_true(has(offered(), name))
        end)

        it("keeps offering the four wards, whose filter is NOT how they are targeted", function()
            -- 🔴 THE SCOPING TRAP, stated as a property rather than a scenario.
            -- Ward of Valcaris declares `target_filter = "allies"` and takes its
            -- target from `context.target_id`; the liveness test therefore has
            -- to consult `_default_reaction_targets`, not the filter. Asserted
            -- over every def that has an arm so a fifth card of this shape is
            -- covered the day it is added.
            local checked = 0
            for card_name, def in pairs(Spells.DEFINITIONS) do
                local window = def.timing and def.timing.window
                if window then
                    local _, arm = SpellsSwift._default_reaction_targets(window, {
                        target_id = "any",
                        card_name = "any",
                        player_key = "player1",
                    }, def)
                    if arm ~= nil then
                        checked = checked + 1
                        assert.is_true(
                            SpellsSwift.is_reaction_live(card_name, window, {
                                target_id = "any",
                                card_name = "any",
                                player_key = "player1",
                            }, "player2"),
                            card_name .. " has a window default, so it must always be offered"
                        )
                    end
                end
            end
            assert.is_true(checked >= 5, "expected at least the four wards plus a counter-spell, got " .. checked)
        end)

        it("Back for More is withheld with no Fallen card and offered with one", function()
            make_unit("v1", "player1", { card_name = "Shieldbearer" })
            make_unit("k1", "player2")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.echo = 10
            local ctx = {
                unit_id = "v1",
                card_name = "Shieldbearer",
                owner = "player1",
                position = { 1, 1, 1 },
                killer_id = "k1",
                attachments = {},
            }

            State.players.player2.discard = { NOT_FALLEN, "Twin Flames" }
            SpellsSwift.check_timing_window("enemy_defeated", ctx, function() end)
            assert.is_nil(offered(), "no Fallen card, so no offer")

            State.players.player2.discard = { NOT_FALLEN, FALLEN }
            SpellsSwift.check_timing_window("enemy_defeated", ctx, function() end)
            assert.is_true(has(offered(), "Back for More"), "one Fallen card is enough")
        end)
    end)

    -- =====================================================================
    -- C2 -- the toggle
    -- =====================================================================

    describe("C2 -- the per-seat toggle", function()
        it("defaults ON, including for a save written before the field existed", function()
            assert.is_true(State.swift_prompts_on("player1"))
            assert.is_true(State.swift_prompts_on("player2"))
            State.players.player2.swift_prompts = nil
            assert.is_true(State.swift_prompts_on("player2"), "absent means ON, not OFF")
        end)

        it("suppresses the prompt for the seat that turned it off, and costs nothing", function()
            local name = probe("S32 Shapeless", {})
            State.players.player2.hand = { name }
            State.players.player2.echo = 7
            State.players.player2.swift_prompts = false

            local got = open_window()
            assert.is_nil(State.pending_decision, "no prompt at all")
            assert.are.equal(1, #got)
            assert.is_falsy(got[1].responded)
            assert.are.equal(7, State.players.player2.echo, "nothing spent")
            assert.are.equal(1, #State.players.player2.hand, "card still in hand")
            assert.are.equal(0, #dispatched)
        end)

        it("is per seat -- the other player's windows still prompt", function()
            local name = probe("S32 Shapeless", {})
            State.players.player1.swift_prompts = false
            State.players.player2.hand = { name }

            open_window() -- responder is player2
            assert.is_true(has(offered(), name), "player1's setting must not silence player2")
        end)

        it("rides serialize / deserialize", function()
            State.players.player1.swift_prompts = false
            local snap = State.serialize()
            State.init()
            assert.is_true(State.swift_prompts_on("player1"), "a fresh state is ON")
            State.deserialize(snap)
            assert.is_false(State.swift_prompts_on("player1"), "the setting survived the round trip")
            assert.is_true(State.swift_prompts_on("player2"))
        end)

        it("toggles from the engine API and reports the new value", function()
            assert.is_false(UI_Engine.toggle_swift_prompts("player1"))
            assert.is_false(State.swift_prompts_on("player1"))
            assert.is_true(UI_Engine.toggle_swift_prompts("player1"))
            assert.is_true(State.swift_prompts_on("player1"))
            assert.is_true(State.swift_prompts_on("player2"), "the other seat is untouched")
        end)

        it("maps the clicking colour to a seat, exactly as onDecisionBtn1 does", function()
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            onSwiftPromptsToggle({ color = "Blue" })
            assert.is_true(State.swift_prompts_on("player1"), "the clicker's seat only")
            assert.is_false(State.swift_prompts_on("player2"))
        end)

        it("refuses a click it cannot attribute to a seat, and says so", function()
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            onSwiftPromptsToggle({ color = "Green" })
            assert.is_true(State.swift_prompts_on("player1"))
            assert.is_true(State.swift_prompts_on("player2"))
            assert.is_true(whispered_to("Green", "Reaction prompts"), "the clicker is told why nothing happened")
        end)

        it("paints both seats' setting on the HUD button, read from State", function()
            State.players.player2.swift_prompts = false
            UI_Engine.update()
            local label = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "engineReactionToggleBtn" and c.attr == "text" then
                    label = c.val
                end
            end
            assert.is_string(label, "the button must be repainted on every update")
            assert.truthy(label:find("P1", 1, true), label)
            assert.truthy(label:find("P2", 1, true), label)
            assert.truthy(label:find("ON", 1, true), label)
            assert.truthy(label:find("OFF", 1, true), label)
        end)
    end)

    -- =====================================================================
    -- The three the S32 review round found
    -- =====================================================================

    describe("the review round's findings", function()
        it("an UNDO must not revert either seat's prompt setting", function()
            -- 🔴 MAJOR, found by review. `swift_prompts` rides inside
            -- `State.players`, which `State.pop_undo` restores WHOLESALE. So: P2
            -- switches their prompts on while P1's attack is still undoable, P1
            -- presses Undo, and P2's setting is silently reverted BY THEIR
            -- OPPONENT'S ACTION with only the HUD label as a signal. The mirror is
            -- worse -- a seat that asked not to be interrupted is switched back on
            -- and interrupted again. Exactly the shape `hot_seat` was already
            -- excluded for: a preference is not game position.
            State.players.player1.swift_prompts = false
            State.players.player2.swift_prompts = false
            State.push_undo()
            UI_Engine.toggle_swift_prompts("player2")
            assert.is_true(State.swift_prompts_on("player2"))

            State.pop_undo()

            assert.is_true(State.swift_prompts_on("player2"), "P2's own setting must survive P1's undo")
            assert.is_false(State.swift_prompts_on("player1"), "and P1's must survive it unchanged too")
        end)

        it("a genuine deserialize DOES restore the setting, so it survives a reload", function()
            -- The exclusion is applied at the UNDO read only. A save/load goes
            -- through State.deserialize directly, and must keep the preference.
            State.players.player1.swift_prompts = false
            local snap = State.serialize()
            State.init()
            State.deserialize(snap)
            assert.is_false(State.swift_prompts_on("player1"))
        end)

        it("in HOT SEAT the button flips both seats, because one human owns both", function()
            -- 🔴 MAJOR, found by review. `Bridge.switch_seat_for_player` moves the
            -- single human to whichever seat is ACTING, and reaction windows are
            -- raised at the OTHER seat almost by definition -- so a per-clicker
            -- flip could essentially never switch off the prompts the player is
            -- actually getting. Worse, the suppression notice tells them to press
            -- this button, and it reached them while they were sitting at the
            -- other colour: following the instruction turned a SECOND seat off and
            -- reported the opposite of what it promised.
            State.set_hot_seat(true)
            State.players.player1.swift_prompts = true
            State.players.player2.swift_prompts = true

            onSwiftPromptsToggle({ color = "Red" })
            assert.is_false(State.swift_prompts_on("player1"))
            assert.is_false(State.swift_prompts_on("player2"), "the other seat came with it")
            assert.are.equal("Reactions  P1:OFF  P2:OFF", UI_Engine.reaction_toggle_label())

            onSwiftPromptsToggle({ color = "Blue" })
            assert.is_true(State.swift_prompts_on("player1"))
            assert.is_true(State.swift_prompts_on("player2"))
        end)

        it("in hot seat it CONVERGES a pair that is already disagreeing", function()
            -- Reachable from a save written before the hot-seat rule, or from the
            -- engine API. One press must not leave them disagreeing again.
            State.set_hot_seat(true)
            State.players.player1.swift_prompts = true
            State.players.player2.swift_prompts = false

            onSwiftPromptsToggle({ color = "Red" })
            assert.is_false(State.swift_prompts_on("player1"))
            assert.is_false(State.swift_prompts_on("player2"))
        end)

        it("ONLINE it still flips the clicker's seat only", function()
            -- The privacy rule is untouched where there is a second person.
            State.set_hot_seat(false)
            State.players.player1.swift_prompts = true
            State.players.player2.swift_prompts = true

            onSwiftPromptsToggle({ color = "Blue" })
            assert.is_true(State.swift_prompts_on("player1"), "a player may not silence their opponent")
            assert.is_false(State.swift_prompts_on("player2"))
        end)

        it("does not repeat an identical notice inside one activation", function()
            -- 🔴 MINOR, found by review. `Combat.apply_damage_seq` opens the damage
            -- window once per target, so an AoE over three of the responder's
            -- units printed three identical lines, each naming their hand -- in
            -- the PUBLIC chat under the hot-seat fallback. The opt-out swapped a
            -- prompt for a longer chat line, one for one.
            local name = probe("S32 Shapeless", {})
            State.players.player2.hand = { name, name, name }
            State.players.player2.swift_prompts = false
            State.current_activation = { unit_id = "u1", ap = 2 }

            open_window()
            open_window()
            open_window()
            assert.are.equal(1, #whispers, "three windows, one line")

            -- A new activation is a new miss.
            State.current_activation = { unit_id = "u2", ap = 2 }
            open_window()
            assert.are.equal(2, #whispers, "and the next activation is told again")
        end)

        it("tells BOTH seats when both are suppressed in one activation", function()
            -- 🔴 The de-dup key includes the RESPONDER. Without it one seat's
            -- notice swallowed the other's, so when both seats held the same card
            -- and both windows were suppressed inside one activation, only the
            -- first was told -- and the second player never learned they had
            -- missed anything.
            local name = probe("S32 Shapeless", {})
            State.players.player1.hand = { name }
            State.players.player2.hand = { name }
            State.players.player1.swift_prompts = false
            State.players.player2.swift_prompts = false
            State.current_activation = { unit_id = "u1", ap = 2 }

            open_window({ player_key = "player1" }) -- responder = player2
            open_window({ player_key = "player2" }) -- responder = player1

            assert.are.equal(2, #whispers, "two seats, two notices")
            assert.is_true(whispered_to("Blue", name))
            assert.is_true(whispered_to("Red", name))
        end)

        it("still reports a DIFFERENT miss inside the same activation", function()
            local a = probe("S32 Shapeless", {})
            local b = probe("S32 Other", {})
            State.players.player2.swift_prompts = false
            State.current_activation = { unit_id = "u1", ap = 2 }

            State.players.player2.hand = { a }
            open_window()
            State.players.player2.hand = { b }
            open_window()
            assert.are.equal(2, #whispers, "a different card set is a different missed opportunity")
        end)
    end)

    -- =====================================================================
    -- C3 -- the private notice
    -- =====================================================================

    describe("C3 -- the private notice", function()
        it("tells the suppressed seat what it missed, and only that seat", function()
            local name = probe("S32 Shapeless", {})
            State.players.player2.hand = { name }
            State.players.player2.swift_prompts = false
            State.players.player2.color = "Blue"
            State.players.player1.color = "Red"

            open_window()
            assert.is_true(whispered_to("Blue", name), "the responder is told which reaction they missed")
            for _, w in ipairs(whispers) do
                assert.are_not.equal("Red", w.color, "the opponent must never learn what was in that hand")
            end
            assert.are.equal(0, #said, "and it must not go to the public chat either")
        end)

        it("says nothing when there was no reaction to miss", function()
            State.players.player2.hand = {}
            State.players.player2.swift_prompts = false
            open_window()
            assert.are.equal(0, #whispers, "a window nobody could have answered is not a missed opportunity")
        end)

        it("says nothing when the card was withheld by C1 rather than by the toggle", function()
            -- Deliberate narrowing: "you held a card with no legal target" is not
            -- a lost opportunity, and saying it every window would be noise.
            local name = probe("S32 Slotted", {
                target_slots = {
                    {
                        kind = "card_name",
                        source = "discard",
                        source_owner = "caster",
                        card_filter = function()
                            return false
                        end,
                    },
                },
            })
            State.players.player2.hand = { name }
            State.players.player2.discard = { NOT_FALLEN }
            State.players.player2.swift_prompts = true

            open_window()
            assert.is_nil(offered())
            assert.are.equal(0, #whispers)
        end)
    end)
end)
