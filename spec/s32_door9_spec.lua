-- S32 Stage A: CAST DOOR 9 -- the reactive-swift window.
--
-- WHAT IS UNDER TEST. Eight of the nine cast doors walk a def's target shape.
-- The ninth is `SpellsSwift.check_timing_window`'s answer callback, which hands
-- `_play_reactive_swift` an array it synthesised from the trigger context in
-- exactly two hardcoded cases and `{}` in every other -- so a reaction-only
-- swift carrying `target_slots` or `target_filter` is cast at nothing.
--
-- 🔴 WHERE THE WALK GOES, AND WHY NOT ONE FUNCTION LOWER. The echo deduction
-- sits at the TOP of `_play_reactive_swift`, so walking inside it would charge
-- the responder before the picker opened and a cancelled pick would cost 2-4
-- echo for nothing. The walk therefore runs in the answer callback, BETWEEN
-- naming the swift and entering `_play_reactive_swift` -- which is what keeps
-- contract 1 ("collect every answer, commit once") true at this door.
--
-- 🔴 THE TWO HARDCODED ARMS BECOME ONE PURE HELPER,
-- `SpellsSwift._default_reaction_targets`, and it runs BEFORE the walk. Both
-- windows that reach a seat today (`damage_about_to_be_dealt` and `spell_play`)
-- go through it, so they keep working byte for byte -- and Stage C's liveness
-- scan calls the SAME function, so a card the scan offers is a card the
-- callback can fill. A scan that disagreed with the callback would offer a
-- reaction and then find nothing to do with it.
--
-- ⚠️ THE PROBE IS A SYNTHETIC SWIFT, deliberately. Every reaction-only swift
-- that carries a real target shape sits behind an emitter that is still bare
-- (Stage B converts exactly one of them), so a test written against a shipped
-- card would be measuring the emitter as much as the door. `CARD_DB`,
-- `Spells.DEFINITIONS` and `SpellsSwift._swift_resolvers` are all on
-- _tts_mock's snapshot surface, so an injected probe cannot leak into another
-- file.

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

describe("S32 cast door 9 -- the reactive-swift window", function()
    ---Every printToAll message, in order.
    local said
    ---One record per probe-resolver dispatch: {targets, player_key, trigger}.
    local dispatched
    ---Every {responded, cancelled} result check_timing_window delivered.
    local delivered
    ---How many times Bridge.release_spell_drop was called.
    local released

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

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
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

    ---Register a synthetic reaction-only swift and its resolver.
    ---@param name string
    ---@param def_extra table fields merged onto the definition
    local function probe(name, def_extra)
        CARD_DB[name] = { name = name, card_type = "swift", rank = "elite", echo_cost = 2 }
        local def = {
            spell_type = "swift",
            echo_cost = 2,
            effect = "s32_probe",
            timing = { window = "spell_play" },
        }
        for k, v in pairs(def_extra or {}) do
            def[k] = v
        end
        Spells.DEFINITIONS[name] = def
        return name
    end

    ---Open the probe window with a continuation, the way a converted emitter
    ---does. `spell_play` is the window every probe declares: its responder is
    ---the opponent of `context.player_key`, so no board state is needed to
    ---derive a seat.
    ---@param ctx? table overrides merged onto the default context
    local function open_window(ctx)
        local context = { player_key = "player1", card_name = "Bone Shard", card_type = "channel", targets = {} }
        for k, v in pairs(ctx or {}) do
            context[k] = v
        end
        SpellsSwift.check_timing_window("spell_play", context, function(result)
            table.insert(delivered, result)
        end)
    end

    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---The option VALUES on the pending decision, as an exact set.
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local d = State.pending_decision
        local counts, total = {}, 0
        for _, opt in ipairs((d.context and d.context.options) or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        local want = {}
        for _, name in ipairs(expected) do
            want[name] = true
            assert.is_not_nil(counts[name], prefix .. "missing option: " .. name)
        end
        for got in pairs(counts) do
            assert.is_true(want[got] == true, prefix .. "unexpected option offered: " .. tostring(got))
        end
        assert.are.equal(#expected, total, prefix .. "wrong number of option entries")
    end

    ---Fail the render of exactly one decision type, the way the CLR/NRE class
    ---does in TTS. Returns the log of every decision type the hook SAW, so a
    ---test can prove the fault actually fired rather than that the picker was
    ---never raised at all.
    ---@param dtype string
    ---@return string[] seen
    local function fault_render_of(dtype)
        local seen = {}
        State._on_pending_decision = function(d)
            table.insert(seen, d.type)
            if d.type == dtype then
                error("simulated render fault")
            end
        end
        return seen
    end

    ---@param list table|nil
    ---@param name string
    ---@return number
    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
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
        dispatched = {}
        delivered = {}
        released = 0

        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        local real_release = Bridge.release_spell_drop
        Bridge.release_spell_drop = function()
            released = released + 1
            return real_release()
        end
        -- Units in this file are logical-only, so the real painter would drop
        -- every entry. What is under test is which array the resolver receives.
        Bridge.show_spell_target_buttons = function(list)
            return #(list or {})
        end
        Bridge.clear_unit_buttons = function() end

        SpellsSwift._swift_resolvers["s32_probe"] = function(_def, targets, player_key, trigger_context)
            local copy = {}
            for i, v in ipairs(targets or {}) do
                copy[i] = v
            end
            table.insert(dispatched, { targets = copy, player_key = player_key, trigger = trigger_context })
        end
    end)

    after_each(function()
        SpellsSwift._swift_resolvers["s32_probe"] = nil
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- The walk itself
    -- ============================================================

    it("walks a reaction swift's target_slots instead of casting at nothing", function()
        local name = probe("S32 Slotted", {
            target_slots = {
                { kind = "card_name", source = "discard", source_owner = "caster", prompt = "Name a fallen card" },
            },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard", "Twin Flames" }

        open_window()
        assert_pending("swift_reaction", "the window itself must be raised first")
        answer({ card_name = name })

        assert_pending("action_select_spell_slot_card_name", "door 9 must walk the slot")
        assert.are.equal("player2", State.pending_decision.player_key)
        assert_options({ "Bone Shard", "Twin Flames" }, "the responder's own discard")
        answer({ card_name = "Twin Flames" })

        assert.are.equal(1, #dispatched, "the resolver must run exactly once")
        assert.are.same({ "Twin Flames" }, dispatched[1].targets)
        assert.are.equal("player2", dispatched[1].player_key)
        assert.are.equal(1, #delivered)
        assert.is_true(delivered[1].responded)
    end)

    it("prompts target_filter when the def carries no slots", function()
        local name = probe("S32 Filtered", { target_filter = "allies" })
        State.players.player2.hand = { name }
        make_unit("ally", "player2")
        make_unit("foe", "player1")

        open_window()
        answer({ card_name = name })

        assert_pending("action_select_spell_target", "door 9 must fall back to the one-slot sugar")
        assert.are.equal("player2", State.pending_decision.player_key)
        local painted = {}
        for _, entry in ipairs(State.pending_decision.context.valid_targets) do
            table.insert(painted, type(entry) == "table" and entry.unit_id or entry)
        end
        assert.are.same({ "ally" }, painted, "only the responder's own units are legal for allies")
        answer({ target_id = "ally" })

        assert.are.equal(1, #dispatched)
        assert.are.same({ "ally" }, dispatched[1].targets)
    end)

    it("casts at {} when the def declares no target shape at all", function()
        local name = probe("S32 Shapeless", {})
        State.players.player2.hand = { name }

        open_window()
        answer({ card_name = name })

        assert.is_nil(State.pending_decision, "nothing to pick, so nothing to raise")
        assert.are.equal(1, #dispatched)
        assert.are.same({}, dispatched[1].targets)
    end)

    it("passes a SCRIPTED slice straight through without raising a picker", function()
        -- A bot, a replay driver or a spec that already named its answer must
        -- not be asked to name it again. Only the EMPTY case reaches a picker.
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }

        open_window()
        answer({ card_name = name, targets = { "Bone Shard" } })

        assert.is_nil(State.pending_decision, "a scripted slice must not re-prompt")
        assert.are.equal(1, #dispatched)
        assert.are.same({ "Bone Shard" }, dispatched[1].targets)
    end)

    -- ============================================================
    -- Cancel and refusal -- OUR teardown, not the walk's default
    -- ============================================================

    it("Cancel on a reaction slot declines the whole window and costs nothing", function()
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }
        State.players.player2.echo = 7

        open_window()
        answer({ card_name = name })
        assert_pending("action_select_spell_slot_card_name")
        answer("cancel")

        assert.are.equal(1, #delivered)
        assert.is_falsy(delivered[1].responded, "a cancelled pick is not a response")
        assert.are.equal(0, #dispatched, "the resolver must not run")
        assert.are.equal(7, State.players.player2.echo, "no echo may be spent on a cancelled pick")
        assert.are.equal(1, count_in(State.players.player2.hand, name), "the card stays in hand")
        assert.are.equal(0, count_in(State.players.player2.discard, name))
        assert.are.equal(0, released, "the responder never dragged anything, so nothing may fly home")
        assert.is_nil(State.pending_decision, "the responder is not the active player: no action menu")
    end)

    it("a REFUSED slot render declines the window exactly once", function()
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }
        State.players.player2.echo = 7

        open_window()
        assert_pending("swift_reaction")
        local seen = fault_render_of("action_select_spell_slot_card_name")
        answer({ card_name = name })

        local saw_slot = false
        for _, t in ipairs(seen) do
            if t == "action_select_spell_slot_card_name" then
                saw_slot = true
            end
        end
        assert.is_true(saw_slot, "the fault must have fired on the slot picker itself")
        assert.are.equal(1, #delivered, "exactly one terminal")
        assert.is_falsy(delivered[1].responded)
        assert.are.equal(7, State.players.player2.echo)
        assert.are.equal(0, released)
    end)

    it("never OFFERS a reaction slot routed to another seat, and refuses one if asked", function()
        -- The "opponent" of a responder is the actor whose action is being
        -- interrupted. A reaction is the responder's own private choice, so
        -- routing one of its slots to another seat has no meaning here.
        --
        -- 🔴 TWO LAYERS, AND THE ORDER MATTERS. `is_reaction_live` refuses the
        -- card BEFORE it is offered -- because being shown a card at an interrupt
        -- and then told it cannot be answered is precisely the dead offer that
        -- predicate exists to prevent -- and door 9's own refusal loop is the
        -- backstop under it. The review found the scan checking only slot 1 while
        -- the loop walked every slot, which left a def with `answered_by` on a
        -- LATER slot offered and then refused; both now walk every slot.
        local name = probe("S32 Slotted", {
            target_slots = {
                { kind = "card_name", source = "discard", source_owner = "caster" },
                { kind = "mode", answered_by = "opponent", options = { "a", "b" } },
            },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }
        State.players.player2.echo = 7

        -- Layer 1: not offered at all, even though SLOT ONE is perfectly
        -- answerable -- which is the hole the review found.
        assert.is_false(
            SpellsSwift.is_reaction_live(name, "spell_play", { player_key = "player1" }, "player2"),
            "a slot routed to another seat makes the whole card unanswerable"
        )
        open_window()
        assert.is_nil(State.pending_decision, "so the responder is never interrupted for it")
        assert.are.equal(1, #delivered)
        assert.is_falsy(delivered[1].responded)

        -- Layer 2: the backstop, reached by calling the walk's own refusal path.
        -- Unreachable through the scan above by construction, which is why it is
        -- asserted here rather than driven.
        Spells.DEFINITIONS[name].target_slots[2].answered_by = nil
        delivered = {}
        open_window()
        assert_pending("swift_reaction", "with the field gone the card is offered again")
        Spells.DEFINITIONS[name].target_slots[2].answered_by = "opponent"
        answer({ card_name = name })

        assert.is_true(said_anything_about("answered by another seat"), "the refusal must name itself")
        assert.are.equal(1, #delivered)
        assert.is_falsy(delivered[1].responded)
        assert.are.equal(0, #dispatched)
        assert.are.equal(7, State.players.player2.echo)
        assert.are.equal(1, count_in(State.players.player2.hand, name))
    end)

    -- ============================================================
    -- _default_reaction_targets -- the ONE predicate
    -- ============================================================

    it("exposes the default-target synthesis as a pure helper", function()
        assert.is_function(SpellsSwift._default_reaction_targets, "Stage C's scan calls this too")
        local ward = Spells.DEFINITIONS["Ward of Valcaris"]
        local t, arm = SpellsSwift._default_reaction_targets("damage_about_to_be_dealt", { target_id = "u9" }, ward)
        assert.are.same({ "u9" }, t)
        assert.are.equal("damage_ward", arm)

        local counter = Spells.DEFINITIONS["Runefold Ward"]
        local t2, arm2 = SpellsSwift._default_reaction_targets(
            "spell_play",
            { card_name = "Bone Shard", player_key = "player1" },
            counter
        )
        assert.are.same({ "Bone Shard", "player1" }, t2)
        assert.are.equal("counter", arm2)

        local t3, arm3 = SpellsSwift._default_reaction_targets("enemy_defeated", { unit_id = "u1" }, counter)
        assert.are.same({}, t3)
        assert.is_nil(arm3)

        -- Retribution declares NO target_filter and reads trigger_context only:
        -- handing it the damaged ally would push that unit through the immunity
        -- gate, so a Spell-Immune ALLY could void a reflection that never
        -- touched it.
        local retribution = Spells.DEFINITIONS["Retribution"]
        local t4, arm4 =
            SpellsSwift._default_reaction_targets("damage_about_to_be_dealt", { target_id = "u9" }, retribution)
        assert.are.same({}, t4)
        assert.is_nil(arm4)
    end)

    it("keeps the damage-window ward default AND skips the picker for it", function()
        -- Ward of Valcaris declares target_filter = "allies" but gets its target
        -- from the trigger context. The default must fire BEFORE the walk, or
        -- the four wards start asking a question they already have the answer to.
        make_unit("ally", "player2")
        make_unit("foe", "player1")
        State.players.player2.hand = { "Ward of Valcaris" }
        State.players.player2.echo = 10
        local got = {}
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = "ally",
            amount = 5,
            source = "attack",
            source_unit_id = "foe",
        }, function(result)
            table.insert(got, result)
        end)
        assert_pending("swift_reaction")
        answer({ card_name = "Ward of Valcaris" })

        assert.is_nil(State.pending_decision, "the ward must not raise a target picker")
        assert.are.equal(1, #got)
        assert.is_true(got[1].responded)
        assert.are.equal(1, count_in(State.players.player2.discard, "Ward of Valcaris"))
    end)

    it("keeps the counter-spell synthesis, and it still overrides a scripted slice", function()
        State.players.player2.hand = { "Runefold Ward" }
        State.players.player2.echo = 10
        local got = {}
        SpellsSwift.check_timing_window("spell_play", {
            player_key = "player1",
            card_name = "Bone Shard",
            card_type = "channel",
            targets = {},
        }, function(result)
            table.insert(got, result)
        end)
        answer({ card_name = "Runefold Ward", targets = { "something else" } })

        assert.is_nil(State.pending_decision)
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled, "a counter-spell cancels the triggering cast")
    end)

    -- ============================================================
    -- The two guards the S32 review found had no cover at all
    -- ============================================================

    it("hands control back rather than throwing when the answer names a card that is not a spell", function()
        -- 🔴 THE `not chosen_def` GUARD, and the review measured that deleting it
        -- left all 4758 tests green. Without it the callback falls straight into
        -- `chosen_def.target_slots` and throws — and the throw is swallowed by
        -- State.resolve_decision's pcall, so `deliver` NEVER RUNS: zero
        -- deliveries, no pending decision, and the window's caller stranded
        -- forever. Under Stage B's converted emitter that is a defeat frozen
        -- mid-flight: the dead unit still in State.units, no mastery, no discard.
        --
        -- Reachable by a driver, a replay and Stage 3's bot, not by a click —
        -- and `DECISION_BTN_CHOICES.swift_reaction` is `{ nil, "pass" }`, so the
        -- bare string "pass" is a LEGAL answer shape that lands in exactly the
        -- same place.
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }
        State.players.player2.echo = 7

        open_window()
        assert_pending("swift_reaction")
        answer({ card_name = "Not A Real Card" })

        assert.are.equal(1, #delivered, "the caller is released exactly once")
        assert.is_falsy(delivered[1].responded, "nothing was played, so nothing was responded")
        assert.are.equal(0, #dispatched)
        assert.are.equal(7, State.players.player2.echo, "and the bogus answer cost nothing")
        assert.are.equal(1, count_in(State.players.player2.hand, name), "the real card stays in hand")
        assert.is_nil(State.pending_decision)
        assert.is_true(said_anything_about("was not offered in this window"), "and it says why")
    end)

    it("refuses an answer naming a card the window never offered, even a real one", function()
        -- 🔴 A WIDENING S32 ITSELF INTRODUCED, found by the review. Before door 9
        -- walked, an out-of-window name cost echo and reached the discard, but its
        -- resolver returned early on `not targets[1]` and nothing happened. Door 9
        -- takes the target shape off whatever def the name resolves to and casts
        -- it FOR REAL.
        --
        -- MEASURED on the pre-fix build: a window offering only the probe,
        -- answered `{ card_name = "Ward of Valcaris" }` for a card NOT in the
        -- responder's hand, raised a target picker titled "Ward of Valcaris",
        -- charged 3 echo, inserted the card into the discard FROM NOWHERE, and
        -- registered a damage-prevention handler from a window that card does not
        -- belong to. Unreachable by clicking (the panel maps slot indices onto
        -- `available_swifts`); reachable by a driver, a replay and Stage 3's bot.
        local name = probe("S32 Shapeless", {})
        State.players.player2.hand = { name }
        State.players.player2.echo = 10
        make_unit("ally", "player2")

        open_window()
        assert_pending("swift_reaction")
        assert.are.same({ name }, State.pending_decision.context.available_swifts)
        answer({ card_name = "Ward of Valcaris" })

        assert.are.equal(10, State.players.player2.echo, "no echo for a card that was never offered")
        assert.are.equal(0, count_in(State.players.player2.discard, "Ward of Valcaris"), "and none conjured")
        assert.is_nil(State.pending_decision, "and no picker for it either")
        assert.are.equal(1, #delivered)
        assert.is_falsy(delivered[1].responded)
    end)

    it("closes the window cleanly on the bare string answer a Pass button can produce", function()
        -- The same guard, reached by the other legal shape. Indexing a string in
        -- Lua yields nil rather than throwing, so `("pass").card_name` is nil and
        -- lands on the no-swift-named arm.
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }

        open_window()
        answer("pass")

        assert.are.equal(1, #delivered)
        assert.are.equal(0, #dispatched)
        assert.is_nil(State.pending_decision)
    end)

    it("the counter arm OVERRIDES a scripted slice -- it is not merely a default", function()
        -- 🔴 THE REVIEW'S POINT: the previous test asserted `cancelled`, and
        -- `cancelled` comes from `def.effect == "counter_spell"` rather than from
        -- the targets — so demoting the counter arm to a DEFAULT (the same
        -- `#targets == 0` gate the damage arm carries) left it green. The
        -- distinction the second return value exists for has to be measured on
        -- the TARGETS the resolver receives.
        local seen = nil
        local original = SpellsSwift.resolve_swift_effect
        SpellsSwift.resolve_swift_effect = function(def, card_name, targets, ...)
            if card_name == "Runefold Ward" then
                local copy = {}
                for i, v in ipairs(targets or {}) do
                    copy[i] = v
                end
                seen = copy
            end
            return original(def, card_name, targets, ...)
        end
        State.players.player2.hand = { "Runefold Ward" }
        State.players.player2.echo = 10
        SpellsSwift.check_timing_window("spell_play", {
            player_key = "player1",
            card_name = "Twin Flames",
            card_type = "channel",
            targets = {},
        }, function() end)
        answer({ card_name = "Runefold Ward", targets = { "a scripted answer" } })
        SpellsSwift.resolve_swift_effect = original

        assert.is_table(seen, "the counter never dispatched")
        assert.are.same(
            { "Twin Flames", "player1" },
            seen,
            "the cancelled card and its owner are FACTS OF THE TRIGGER, so the window's own answer wins"
        )
    end)

    it("releases the caller when the picker cannot even be RAISED", function()
        -- 🔴 The callback-wide pcall, which is a DIFFERENT frame from the dispatch
        -- one and needs its own cover. The dispatch pcall covers everything after
        -- the seat answers the picker; this covers the throws that happen while
        -- the picker is being raised -- and a throw there leaves the caller
        -- stranded AND `_open_reaction_window` set, which keeps the proactive cast
        -- door unlocked for that window for the rest of the game.
        --
        -- The walk is stubbed to throw, which is the CLR/NRE class this file's
        -- `fault_render_of` already simulates one layer down: `_walk_target_slots`
        -- and `_prompt_spell_target` both touch live TTS userdata while composing
        -- a prompt.
        local name = probe("S32 Slotted", {
            target_slots = { { kind = "card_name", source = "discard", source_owner = "caster" } },
        })
        State.players.player2.hand = { name }
        State.players.player2.discard = { "Bone Shard" }
        local original = Phases._walk_target_slots
        Phases._walk_target_slots = function()
            error("simulated fault while raising the picker")
        end

        open_window()
        answer({ card_name = name })
        Phases._walk_target_slots = original

        assert.are.equal(1, #delivered, "the interrupted action MUST continue")
        assert.is_nil(SpellsSwift.open_reaction_window(), "and the proactive door must not be left unlocked")
        assert.is_true(said_anything_about("failed mid-resolution"), "and the seat is told, not left guessing")
    end)

    it("delivers EXACTLY ONCE when the reaction completes and then throws", function()
        -- 🔴 The `deliver` one-shot latch. `check_timing_window`'s docstring has
        -- always promised "delivered via on_done EXACTLY ONCE"; until the S32 fix
        -- round that was an assertion rather than an enforcement, and the
        -- throw-recovery added in the same round is precisely a path that can
        -- reach `deliver` after the ordinary terminal already ran.
        --
        -- The shape: a resolver that COMPLETES (so the chain runs all the way to
        -- `deliver`) and then throws in its own tail. Without the latch the
        -- caller's continuation fires twice — and at the `enemy_defeated` window
        -- that is the whole rest of a defeat run twice.
        local name = probe("S32 Shapeless", {})
        State.players.player2.hand = { name }
        State.players.player2.echo = 10
        SpellsSwift._swift_resolvers["s32_probe"] = function(_def, _targets, _pk, _ctx, resolver_done)
            if resolver_done then
                resolver_done()
            end
            error("a resolver that completes and then throws in its tail")
        end

        open_window()
        answer({ card_name = name })

        assert.are.equal(1, #delivered, "the caller must be released exactly once, not twice")
    end)

    -- ============================================================
    -- The related carry-over: Runefold must not offer a reaction
    -- ============================================================

    it("Runefold Acquisition does not offer reaction-only swifts from the discard", function()
        make_unit("u1", "player1")
        Actions.begin_activation("u1")
        State.current_activation._runefold_available = true
        State.players.player1.echo = 30
        State.players.player1.discard = { "Ward of Valcaris", "Twin Flames" }

        local offered = Legacies.get_runefold_spells("player1")
        local names = {}
        for _, n in ipairs(offered) do
            names[n] = true
        end
        assert.is_nil(names["Ward of Valcaris"], "a reaction has nothing to react to on your own turn")
        assert.is_true(names["Twin Flames"] == true, "proactive spells are unaffected")
    end)
end)
