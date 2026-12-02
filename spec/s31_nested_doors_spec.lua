-- S31 Stage B: cast doors 7 and 8 -- the two NESTED doors.
--
-- WHAT IS UNDER TEST. Nine doors exist through which a spell can be cast. Six
-- were routed through `Phases._walk_target_slots` in S30. Doors 7 and 8 are not
-- doors in `phases.lua` at all -- they are two RESOLVERS that each nest a call
-- to `Spells.play_spell(player_key, <inner card>, spell_targets, tail)`:
--
--   * `_resolvers["spell_plunder"]`      (lua/effects/spells.lua) -- targets[2..]
--   * `_resolvers["rippling_potential"]` (lua/effects/spells.lua) -- targets[4..]
--
-- Each builds the nested cast's target array from a SLICE of its own, and
-- consults neither `target_slots` nor `target_filter` of the inner card. They
-- are inert today only because their own defs declare no target shape at all,
-- so no seat can name the inner card: `Phases._action_spell` falls past both
-- branches, casts with an empty array, and each resolver's own `if not
-- targets[1] then return end` ends it.
--
-- 🔴 WHY THE DEF SHAPE AND THE ROUTING ARE ONE CHANGE. The moment either def
-- gains a slot WITHOUT the routing, a Shatter or a Rites of Healing played
-- THROUGH it silently drops every slot after the first -- the exact defect S30
-- closed at the other five doors, at a door nobody is looking at, with the whole
-- suite green. Every test in this file that walks an inner card's SECOND slot is
-- there to make that impossible.
--
-- HOW EVERY TEST DRIVES IT. Through `Phases._action_spell(pk, name, nil)` -- the
-- real door a seat comes through -- answering each pending decision the way a
-- click would. The exceptions are the two SCRIPTED-path tests, which go straight
-- to `Spells.play_spell` with a full flat array on purpose: that is what a bot,
-- a replay driver and every pre-existing spec for these two cards is.
--
-- THE PROBE IS "Shatter" as the INNER card throughout. It is a real def with a
-- real two-slot `target_slots` (a unit, then an ITEM), it is `rank = "basic"`
-- and `card_type = "channel"` so both wrappers' own gates accept it, and its
-- slot 2 is observable as an attachment LEAVING a unit rather than merely as a
-- second prompt appearing. A test that asserted only the damage would pass on
-- the broken version, because slot 1 works either way.
--
-- THE ROUTING IDIOM these tests are written against is Echo of Sarstan's
-- (`lua/effects/spells_swift.lua`, the `reveal_and_cast` local): a scripted
-- slice short-circuits; otherwise walk `target_slots`, else prompt
-- `target_filter`, else cast `{}` -- and supply the walk your OWN on_cancel and
-- on_refused, because a nested cast runs while an outer drag's
-- `Bridge.capture_spell_drop` is legitimately still armed.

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

describe("S31 nested cast doors", function()
    ---Every printToAll message, in order.
    local said
    ---Every Spells.play_spell dispatch, in order, once `spy_casts` is armed.
    local casts
    ---Every Bridge.move_card_to_hand dispatch. A non-empty list means a captured
    ---spell drop was flown home.
    local returned
    ---How many times Bridge.release_spell_drop was called.
    local released
    ---Every Bridge.move_card_to_discard dispatch. A non-empty list means a
    ---captured spell drop was CONSUMED by its own resolution -- the opposite
    ---destination from `returned`.
    local discarded
    ---How many times the resolver under test called its `on_complete`.
    local completes
    ---Resolvers this test wrapped: {key, orig} records, unwound in after_each.
    local resolver_backups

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

    ---Build a unit whose stats.hp agrees with max_health -- a fixture where the
    ---two disagree looks harmless until equipping an attachment triggers a stat
    ---recompute, and then a health assertion measures the recompute.
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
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
            stats = {
                acc = 3,
                pow = "3/1",
                rng = 0,
                spd = 4,
                def = 3,
                hp = opts.max_health or 20,
            },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Answer the decision currently on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: on the pre-Stage-B
    ---code neither wrapper raises anything at all -- the cast falls straight
    ---through to `action_choose_action` -- so a bare `.type` read would report a
    ---nil index in this harness instead of naming the slot that never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---The option VALUES on the pending decision, as a multiset.
    ---@return table<string, number> counts
    ---@return number total number of option entries rendered
    local function option_counts()
        local d = State.pending_decision
        local counts = {}
        local total = 0
        for _, opt in ipairs((d and d.context and d.context.options) or {}) do
            local v = type(opt) == "table" and opt.value or opt
            counts[v] = (counts[v] or 0) + 1
            total = total + 1
        end
        return counts, total
    end

    ---Assert the EXACT set of names offered -- missing entries AND extras.
    ---
    ---🔴 "A picker opened" is the vacuous shape this project's verifier has
    ---caught three times: a card_filter that silently does nothing still opens a
    ---picker, and a pile read from the wrong seat still opens a picker. The
    ---exact set, extras included, is the only assertion a wrong-but-non-empty
    ---list goes red on.
    ---@param expected string[]
    ---@param msg? string
    local function assert_options(expected, msg)
        local prefix = (msg or "option list") .. " -- "
        assert.is_not_nil(State.pending_decision, prefix .. "no decision is pending")
        local counts, total = option_counts()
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

    ---@param uid string
    ---@param item_name string
    ---@return boolean
    local function carries(uid, item_name)
        for _, n in ipairs((State.units[uid] and State.units[uid].attachments) or {}) do
            if n == item_name then
                return true
            end
        end
        return false
    end

    ---@param list table|nil
    ---@param name string
    ---@return boolean
    local function has_in(list, name)
        for _, c in ipairs(list or {}) do
            if c == name then
                return true
            end
        end
        return false
    end

    ---How many times a name appears in a pile. Used wherever a DUPLICATE name
    ---is the thing under test: `has_in` cannot tell "the caster's own copy
    ---survived" from "the plundered copy was left behind", because both answer
    ---the same question with the same string.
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

    ---Where the plundered/replayed card can legally be, as a census over every
    ---pile it could reach. A card that is in NONE of them has been destroyed --
    ---and "destroyed" is the one state that asserts as nothing, so it has to be
    ---counted rather than looked for.
    ---@param name string
    ---@return table<string, number> counts per location
    ---@return number total copies anywhere in the game
    local function census(name)
        local counts = {}
        local total = 0
        for _, pk in ipairs({ "player1", "player2" }) do
            for _, pile in ipairs({ "hand", "deck", "discard", "banish" }) do
                local n = count_in(State.players[pk][pile], name)
                counts[pk .. "." .. pile] = n
                total = total + n
            end
        end
        for uid, unit in pairs(State.units) do
            local n = count_in(unit.attachments, name)
            if n > 0 then
                counts["unit:" .. uid] = n
                total = total + n
            end
        end
        return counts, total
    end

    ---Fail the render of exactly one decision type, the way the CLR/NRE class
    ---does in TTS: State.set_pending_decision pcalls this hook, and a throw
    ---clears the slot and fires that decision's own `on_refused`. The idiom is
    ---spec/s31_card_name_slot_spec.lua's `fault_render_of`.
    ---
    ---Returns the log of every decision type the hook SAW, so a test can assert
    ---the fault actually fired. Without that, a picker that was never raised at
    ---all (no valid targets, a def that lost its slot) produces the same
    ---end-state as a picker that was raised and refused, and the test would
    ---quietly stop testing the refusal wire.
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

    ---Fire the completion callback of ONE nested cast a second time, the way a
    ---re-advanced decision drain does.
    ---
    ---🔴 THIS IS THE ONLY WAY THE ONE-SHOT LATCH CAN GO RED, and without it the
    ---`completes == 1` assertions below cannot fail for any single fault:
    ---`count_completes` counts calls that have ALREADY passed the latch, so
    ---deleting `if tail_ran then return end` leaves every one of them at 1
    ---because nothing in a spec calls the terminal twice. The hazard the latch
    ---defends (G7) is exactly this: a terminal reached inside a decision
    ---drain's pcall, where a downstream throw re-advances the drain and runs
    ---the continuation again.
    ---
    ---Scoped to ONE card name on purpose. Double-firing every play_spell would
    ---also double the OUTER cast's `on_spell_done`, which is phases.lua's tail
    ---and not what this instrument is about.
    ---@param card_name string the INNER card whose tail is re-fired
    local function refire_completion_of(card_name)
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, done)
            if name ~= card_name or not done then
                return real(pk, name, targets, done)
            end
            local seen = nil
            local fired = false
            local res = real(pk, name, targets, function(result)
                fired = true
                seen = result
                done(result)
            end)
            if fired then
                done(seen)
            end
            return res
        end
    end

    ---Cast a spell the way a seat does: the card is in hand, and the cast goes
    ---through Phases._action_spell with NO targets. Spells.can_play_spell
    ---requires the card in hand, so a spec that skips this measures a refusal.
    ---@param pk string
    ---@param card_name string
    ---@param also_in_hand? string[] extra cards the hand holds
    local function cast(pk, card_name, also_in_hand)
        local hand = { card_name }
        for _, name in ipairs(also_in_hand or {}) do
            table.insert(hand, name)
        end
        State.players[pk].hand = hand
        Phases._action_spell(pk, card_name, nil)
    end

    ---Record every Spells.play_spell dispatch, in order, and FORWARD it.
    ---
    ---🔴 Recording-and-swallowing (the shape spec/s31_card_name_slot_spec.lua
    ---uses) is not an option at a NESTED door: the OUTER cast is itself a
    ---Spells.play_spell call, so a stub that swallowed it would stop the
    ---resolver under test from ever running. Wrapping records the outer cast,
    ---the inner cast, and -- the point -- the exact FLATTENED positional array
    ---the walk handed the inner one. `Spells` is snapshot/restored by
    ---_tts_mock, so this cannot leak.
    local function spy_casts()
        local real = Spells.play_spell
        Spells.play_spell = function(pk, name, targets, done)
            local copy = {}
            for i, v in ipairs(targets or {}) do
                copy[i] = v
            end
            table.insert(casts, { pk = pk, card_name = name, targets = copy })
            return real(pk, name, targets, done)
        end
    end

    ---The recorded dispatch for a card name, or nil.
    ---@param name string
    ---@return table|nil
    local function cast_of(name)
        for _, c in ipairs(casts) do
            if c.card_name == name then
                return c
            end
        end
        return nil
    end

    ---Count the resolver's own `on_complete` calls.
    ---
    ---⚠️ COUNTED AT THE RESOLVER'S FOURTH PARAMETER, not at Spells.play_spell's
    ---callback, and the difference is the whole point. play_spell's
    ---`resolver_done` is one-shot guarded by its own `tail_fired`, so a resolver
    ---that called on_complete twice shows up as exactly ONE callback from
    ---outside -- the double call is invisible there. Wrapping the resolver is
    ---the only place the second call can be seen.
    ---
    ---`Spells._resolvers` is a table FIELD of `Spells`, and _tts_mock's snapshot
    ---copies one level into each such field, so a key written here is restored
    ---by it -- but the after_each below unwinds it explicitly rather than
    ---relying on that.
    ---@param effect string a Spells._resolvers key
    local function count_completes(effect)
        local real = Spells._resolvers[effect]
        assert.is_not_nil(real, "no such resolver: " .. tostring(effect))
        table.insert(resolver_backups, { key = effect, orig = real })
        Spells._resolvers[effect] = function(def, targets, pk, on_complete)
            return real(def, targets, pk, function()
                completes = completes + 1
                if on_complete then
                    on_complete()
                end
            end)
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
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        -- 🔴 REGISTERED, and the file was hollow without it. Events.reset()
        -- above drops every listener including Bridge's own, and
        -- `Bridge._on_spell_resolved_move_card` is the SOLE consumer of
        -- `_pending_spell_drop` -- so with it unregistered the only thing that
        -- could ever clear that field was `release_spell_drop`, and every
        -- "the capture must stay armed" assertion in this file was a restatement
        -- of the `released == 0` assertion on the line above it. Registered, the
        -- capture now has TWO ways to end (flown home, or consumed by its own
        -- resolution and moved to the discard) and the tests below assert WHICH.
        --
        -- ⚠️ AFTER the module resets above, never before: Events.reset() at the
        -- top of this block would drop it again.
        Bridge.register_event_handlers()

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        casts = {}
        returned = {}
        discarded = {}
        released = 0
        completes = 0
        resolver_backups = {}

        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Bridge is snapshot/restored by _tts_mock, so these cannot leak.
        Bridge.move_card_to_hand = function(pk, guid)
            table.insert(returned, { pk = pk, guid = guid })
            return true
        end
        Bridge.move_card_to_discard = function(pk, guid)
            table.insert(discarded, { pk = pk, guid = guid })
            return true
        end
        Bridge.move_card_from_discard_to_banish = function()
            return true
        end
        -- WRAPPED, not stubbed. A bare stub would hide the disarm, and the
        -- "capture must stay armed" assertions would then pass against an engine
        -- that released it. This counts AND performs.
        local real_release = Bridge.release_spell_drop
        Bridge.release_spell_drop = function()
            released = released + 1
            return real_release()
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. What is under test is which array the
        -- inner cast receives, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        for i = #(resolver_backups or {}), 1, -1 do
            local rec = resolver_backups[i]
            Spells._resolvers[rec.key] = rec.orig
        end
        resolver_backups = {}
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- DOOR 7 -- Spell Plunder.
    --
    -- "Play a basic or elite spell from an opponent's discard pile without
    -- spending echo. After resolving its effects, banish that spell."
    -- (CARD_DB ability_text.) One own slot -- the card name -- and everything
    -- after it belongs to the nested cast.
    -- ============================================================

    describe("door 7 -- Spell Plunder", function()
        ---An activated caster, one enemy carrying an item, and a plunderable
        ---Shatter in the OPPONENT's discard.
        ---@param opts? table {discard?: string[]}
        ---@return string caster uid
        local function seed_plunder(opts)
            opts = opts or {}
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player2.discard = opts.discard or { "Shatter" }
            State.players.player1.echo = 10
            return caster
        end

        it("walks the INNER card's slots, not just its first", function()
            -- 🔴 THE SINGLE MOST IMPORTANT TEST IN THIS FILE. Slot 1 of the
            -- inner card works either way -- a resolver that hands the nested
            -- cast a one-element array still deals Shatter's damage -- so a test
            -- that asserted only the damage passes on the broken version. The
            -- ITEM is the observation that separates them.
            seed_plunder()
            spy_casts()

            cast("player1", "Spell Plunder")

            assert_pending("action_select_spell_slot_card_name", "slot 1 names the card in the opponent's discard")
            answer({ card_name = "Shatter" })

            assert_pending("action_select_spell_target", "the nested cast must raise the INNER card's slot 1")
            assert.are.equal(
                "Shatter",
                State.pending_decision.context.card_name,
                "the prompt must name the spell being replayed, not the wrapper that replayed it"
            )
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "and the INNER card's slot 2 -- the half that is dropped")
            assert.are.equal("Shatter", State.pending_decision.context.card_name)
            assert_options({ "Scout's Boots" }, "the item list belongs to the unit the inner slot 1 named")
            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"), "slot 2's answer must actually reach the inner resolver")
            assert.are.equal(8, State.units["e1"].health, "and slot 1's 2 damage must still land")

            local inner = cast_of("Shatter")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same(
                { "e1", "Scout's Boots" },
                inner.targets,
                "the FLATTENED positional array the walk composed is what the inner resolver reads"
            )
        end)

        it("banishes the plundered card and leaves the free cast free", function()
            seed_plunder()

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.is_true(has_in(State.players.player2.banish, "Shatter"), "the plundered card goes to its OWNER")
            assert.is_false(
                has_in(State.players.player1.discard, "Shatter"),
                "the caster must not keep the opponent's spell -- it would be re-shuffleable and re-playable"
            )
            assert.is_false(has_in(State.players.player1.hand, "Shatter"))
            assert.are.equal(7, State.players.player1.echo, "3 for the wrapper, 0 for the plundered spell")
            assert_pending("action_choose_action", "and the seat gets its action prompt back")
        end)

        it("offers exactly the basic/elite SPELLS in the opponent's discard", function()
            -- No card in cards.lua is rank = "champion", so the excluded rank has
            -- to be injected. Both halves are written (CARD_DB row AND
            -- Spells.DEFINITIONS entry) so this passes whether the authored
            -- card_filter screens on the CARD_DB row alone or also demands a
            -- playable definition; both are restored by _tts_mock.
            --
            -- 🔴 THE SWIFT PAIR IS THE F2 BLOCKER'S PICKER HALF, and it is a
            -- PAIR on purpose. "A basic or elite spell" includes swifts, so a
            -- filter that simply dropped every swift would be wrong too --
            -- Brutal Outburst has no `timing` table at all and must stay
            -- offered. Curse of Lethargy is `timing.window =
            -- "enemy_activation_start"`, i.e. reaction-only: replayed
            -- proactively it has nothing to react to and its resolver
            -- decrements `State.current_activation.ap`, which on the caster's
            -- own turn is the CASTER's. MEASURED over CARD_DB: 16 of the 20
            -- basic/elite swifts are reaction-only, so a filter that checks only
            -- card_type paints mostly dead ends. This test names one of each,
            -- so neither "drop all swifts" nor "keep all swifts" is green.
            CARD_DB["Champion Channel NB"] = {
                ability_text = "A champion-rank channel Spell Plunder must never offer.",
                card_type = "channel",
                echo_cost = 5,
                name = "Champion Channel NB",
                rank = "champion",
            }
            Spells.DEFINITIONS["Champion Channel NB"] = {
                spell_type = "channel",
                echo_cost = 5,
                effect = "heal",
                amount = 1,
                target_filter = "allies",
            }
            seed_plunder({
                discard = {
                    "Shatter", -- basic channel   -> offered
                    "Brutal Outburst", -- elite SWIFT, PROACTIVE -> offered
                    "Curse of Lethargy", -- elite swift, REACTION-only -> hidden
                    "Scout's Boots", -- attachment      -> not a spell
                    "Champion Channel NB", -- champion rank   -> out of range
                    "Shatter", -- a second copy    -> one button, not two
                },
            })
            -- The caster's OWN discard holds a perfectly plunderable-looking
            -- card. A slot that read the wrong seat's pile still opens a
            -- plausible picker; only the exact set separates them.
            State.players.player1.discard = { "Twin Flames" }

            cast("player1", "Spell Plunder")

            assert_pending("action_select_spell_slot_card_name")
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "the CASTER names the card -- a discard is public, so this crosses seats legally"
            )
            assert_options(
                { "Shatter", "Brutal Outburst" },
                "the opponent's discard, basic/elite PROACTIVE spells only, de-duplicated"
            )
        end)

        it("refuses a reaction-only swift handed to the RESOLVER by a scripted caller", function()
            -- 🔴 THE OTHER HALF OF THE SAME BLOCKER, and the half Stage 3's bot
            -- meets. The picker filter above is not a rule; the scripted door
            -- (`Spells.play_spell` with a full array, Spell Recall's resolver,
            -- a replay driver) never walks a slot at all. This pairs with
            -- `_valid_discard_spells` + `_skill_resolvers["spell_recall"]`,
            -- which the project already ruled this exact way.
            --
            -- ⚠️ THE PILE ASSERTION IS THE LOAD-BEARING ONE. The refusal has to
            -- happen ABOVE the `table.remove` that lifts the card out of the
            -- opponent's discard -- refuse below it and the card is deleted
            -- from the game by the very check meant to protect it.
            seed_plunder({ discard = { "Curse of Lethargy" } })
            State.players.player1.hand = { "Spell Plunder" }
            local activation = State.current_activation
            local ap_before = activation.ap

            Spells.play_spell("player1", "Spell Plunder", { "Curse of Lethargy" })

            assert.are.equal(
                ap_before,
                activation.ap,
                "Curse of Lethargy reduces the ACTIVE unit's AP -- replayed on your own turn that is your own"
            )
            assert.are.equal(
                1,
                count_in(State.players.player2.discard, "Curse of Lethargy"),
                "the opponent keeps the card -- a refusal must not consume it"
            )
            assert.are.equal(0, count_in(State.players.player1.hand, "Curse of Lethargy"))
            assert.are.equal(0, count_in(State.players.player2.banish, "Curse of Lethargy"))
            assert.is_true(
                said_anything_about("it cannot be played out of a discard on your turn"),
                "and a silent refusal is indistinguishable from a broken engine: " .. table.concat(said, " | ")
            )
        end)

        it("aborts before charging when the opponent's discard holds nothing plunderable", function()
            -- ⚠️ THE ECHO AND HAND ASSERTIONS ARE THE LOAD-BEARING PAIR. Today
            -- the cast also ends at `action_choose_action` -- for the completely
            -- different reason that the def has no target shape, so play_spell
            -- runs, spends 3 and the resolver returns on a nil targets[1]. Only
            -- "nothing was charged" tells the two apart, because the walk does no
            -- engine work until the last slot resolves.
            seed_plunder({ discard = { "Scout's Boots" } })

            cast("player1", "Spell Plunder")

            assert.are.equal(10, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.is_true(has_in(State.players.player1.hand, "Spell Plunder"), "and must leave the card in hand")
            assert.is_true(said_anything_about("No cards to name for Spell Plunder"), table.concat(said, " | "))
            assert_pending("action_choose_action", "the seat must be handed back, not stranded")
        end)

        it("a SCRIPTED slice still casts, and is never prompted", function()
            -- The bot / replay / pre-existing-spec path, and the reason the
            -- routing needs a short-circuit at all. `targets[2..]` is already the
            -- inner cast's array; a driver that supplied one must not be asked to
            -- supply it again. spec/effects/spells_spec.lua's four Spell Plunder
            -- tests are exactly this caller.
            spy_casts()
            seed_plunder()
            State.players.player1.hand = { "Spell Plunder" }

            Spells.play_spell("player1", "Spell Plunder", { "Shatter", "e1", "Scout's Boots" })

            assert.is_nil(State.pending_decision, "a fully scripted cast must not raise a prompt")
            assert.is_false(carries("e1", "Scout's Boots"), "the scripted item slot must be honoured")
            assert.are.equal(8, State.units["e1"].health, "and the damage half must still land")
            local inner = cast_of("Shatter")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same({ "e1", "Scout's Boots" }, inner.targets, "the slice is forwarded verbatim")
            assert.is_true(has_in(State.players.player2.banish, "Shatter"))
        end)

        it("cancelling at the INNER picker does not fly the OUTER dragged card home", function()
            -- 🔴 Spell Plunder is DRAGGED, so its own Bridge.capture_spell_drop
            -- is armed while the nested walk runs. If the routing lets that walk
            -- take its DEFAULT abort branch, `Bridge.release_spell_drop()` flies
            -- the OUTER card back to hand mid-resolution while the outer cast
            -- still logically discards it: the stranded-card bug with the sign
            -- flipped. The door must supply its own on_cancel, exactly as Echo of
            -- Sarstan's `pick_opts` does.
            seed_plunder()
            Bridge.capture_spell_drop("card_plunder", "player1", "Spell Plunder")

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target", "fixture: the nested walk must be the thing cancelled")

            answer("cancel")

            assert.are.equal(0, released, "the OUTER capture belongs to a cast that is still in flight")
            assert.are.equal(0, #returned, "so nothing may be flown home")
            -- 🔴 A DESTINATION, NOT A LIVENESS CHECK. This line used to read
            -- `assert.is_not_nil(Bridge._pending_spell_drop)` -- which could not
            -- fail for any fault the line above does not already catch, because
            -- with Bridge's listeners unregistered `release_spell_drop` was the
            -- only thing in the world that could clear that field. With them
            -- registered the capture has exactly two ends, and they are mutually
            -- exclusive: flown HOME (the cast was abandoned) or moved to the
            -- DISCARD by the wrapper's own resolution (the cast happened). The
            -- inner cancel abandons only the NESTED cast; the wrapper still
            -- resolves, so the physical card belongs in the discard.
            assert.are.equal(1, #discarded, "the wrapper resolved, so its physical card goes to the DISCARD")
            assert.are.equal("card_plunder", discarded[1].guid, "and it is the WRAPPER's card, not some other")
            assert.is_nil(Bridge._pending_spell_drop, "consumed by that resolution, not left armed forever")
            assert.are.equal(10, State.units["e1"].health, "the cancelled inner cast must do nothing")
        end)

        it("cancelling at the OUTER picker DOES send the dragged card home -- the control", function()
            -- The control that keeps the test above honest: a routing that never
            -- released anything anywhere would satisfy it. Cancelling the
            -- wrapper's OWN slot is the one moment the drag is genuinely ours to
            -- send back, and it is the walk's default branch that does it.
            seed_plunder()
            Bridge.capture_spell_drop("card_plunder", "player1", "Spell Plunder")

            cast("player1", "Spell Plunder")
            assert_pending("action_select_spell_slot_card_name")

            answer("decline")

            assert.are.equal(1, released, "the wrapper's own walk has no outer cast to protect")
            assert.are.equal(1, #returned)
            assert.is_nil(Bridge._pending_spell_drop, "and the capture is disarmed")
            -- The other half of the destination pair, and what makes both
            -- assertions falsifiable: nothing was cast, so nothing may reach the
            -- discard. HOME here, DISCARD in the inner-cancel test above.
            assert.are.equal(0, #discarded, "an abandoned cast must not also discard the physical card")
            assert.are.equal(10, State.players.player1.echo, "a cancelled walk charges nothing")
            assert.is_true(has_in(State.players.player1.hand, "Spell Plunder"))
            assert.is_true(has_in(State.players.player2.discard, "Shatter"), "and the opponent keeps their card")
        end)

        it("a cancelled inner walk still banishes, restores the free flag, and completes once", function()
            -- The teardown a nested walk owes. Every one of these is a live side
            -- effect the resolver has ALREADY performed by the time the picker
            -- opens: the card has left the opponent's discard, and the free-cast
            -- flag is (or is about to be) set. A cancel that just returns leaves
            -- the opponent's spell parked in the caster's hand and the next spell
            -- of the activation free.
            --
            -- ⚠️ THE BANISH ON CANCEL IS A DECISION, NOT A DERIVATION -- see the
            -- handoff note. "After resolving its effects, banish that spell" is
            -- unconditional in this resolver's own design (`_banish_plundered`
            -- searches discard THEN hand precisely so a cast that never happened
            -- still cannot leave the card in a caster pile). The alternative --
            -- walk the inner slots BEFORE stealing the card, so a cancel returns
            -- it to the opponent's discard untouched -- is a legitimate different
            -- answer, and this line is where it would have to be argued.
            seed_plunder()
            count_completes("spell_plunder")
            local activation = State.current_activation

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target")
            answer("cancel")

            assert.is_false(
                has_in(State.players.player1.hand, "Shatter"),
                "the opponent's spell must never come to rest in the caster's hand"
            )
            assert.is_false(has_in(State.players.player1.discard, "Shatter"))
            assert.is_true(has_in(State.players.player2.banish, "Shatter"), "it goes to its OWNER's banish")
            assert.is_falsy(activation._free_next_spell, "a cancelled free cast must not leave the next spell free")
            assert.are.equal(1, completes, "on_complete exactly once -- a second is a double side effect in a drain")
            assert.are.equal(10, State.units["e1"].health)
        end)

        it("keeps the free cast SCOPED to the caster while the inner picker is open", function()
            -- 🔴 `activation._free_next_spell = player_key` -- a KEY, not `true`.
            -- Spells.get_echo_cost reads `free_flag == true or free_flag ==
            -- player_key`, so an unscoped `true` prices the OPPONENT's
            -- counter-swift at 0 echo for the whole window -- and the nested
            -- cast's counter-spell window is LIVE, which is exactly why both
            -- resolvers moved off the blanket boolean on 2026-08-06. The window
            -- is open at the moment this picker is showing.
            seed_plunder()

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target", "fixture: the nested cast's window is open here")

            assert.are_not.equal(
                true,
                State.current_activation._free_next_spell,
                "a blanket `true` makes the opponent's counter-swift free too"
            )
            assert.are.equal(
                2,
                Spells.get_echo_cost("player2", "Shatter"),
                "the opponent must still pay full price for their own spells"
            )
        end)

        it("completes exactly once on the SUCCESS path too", function()
            seed_plunder()
            count_completes("spell_plunder")

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(1, completes, "the tail is one-shot guarded; the routing must not add a second caller")
        end)

        it("completes ONCE even when the nested cast's tail is re-fired", function()
            -- The assertion above cannot fail for a missing latch -- nothing in
            -- a spec calls the terminal twice, so `completes` stays 1 whether
            -- the guard is there or not. This one supplies the second call, the
            -- way a re-advanced decision drain does (G7), so the latch is the
            -- only thing keeping the count at 1.
            --
            -- The second run would banish nothing extra (the card has already
            -- left every caster pile, so `_banish_plundered` answers false) --
            -- which is exactly why the observable side effect is NOT the
            -- instrument here and the completion count is.
            seed_plunder()
            count_completes("spell_plunder")
            refire_completion_of("Shatter")

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(1, completes, "a re-advanced drain must not run the banish-and-complete tail twice")
            assert.are.equal(1, count_in(State.players.player2.banish, "Shatter"), "and never banish twice")
        end)

        it("delivers the door's own on_refused when the inner picker cannot RENDER", function()
            -- 🔴 THE ARM THE FILE'S OWN HEADER CALLS MANDATORY, and deleting it
            -- left the whole suite green. A refused render is the documented
            -- CLR/NRE class: State.set_pending_decision pcalls the render and
            -- answers with the decision's `on_refused`.
            --
            -- ⚠️ WHAT DELETING IT ACTUALLY COSTS, MEASURED -- and it is NOT the
            -- stranded-card story. `abort()` prefers `opts.on_cancel` and only
            -- falls to its release-and-reprompt DEFAULT when the caller supplied
            -- neither key, so with `on_refused` gone and `on_cancel` still here
            -- a REFUSAL is routed into the CANCEL teardown: the tail still runs,
            -- the card is still banished, and the seat is told "Shatter was not
            -- cast -- it is banished unplayed" about a decision they never made.
            -- (Deleting BOTH keys is what reaches the default branch and flies
            -- the outer dragged card home; that is fenced by the two cancel
            -- tests above, which go red for it as well.)
            --
            -- 🔴 SO THE MESSAGE IS THE INSTRUMENT, and the tail assertions are
            -- the other half: an `on_refused` present but empty -- the plausible
            -- edit -- never banishes, never restores the flags and never
            -- completes. One test, both mutations: MEASURED, deletion reddens on
            -- the message line and the no-op reddens on the tail.
            seed_plunder()
            count_completes("spell_plunder")
            Bridge.capture_spell_drop("card_plunder", "player1", "Spell Plunder")
            local activation = State.current_activation
            local seen = fault_render_of("action_select_spell_target")

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })

            assert.is_true(
                has_in(seen, "action_select_spell_target"),
                "fixture: the inner picker must have been RAISED and refused, not skipped"
            )
            assert.are.equal(0, released, "a refusal must not release the OUTER cast's captured card")
            assert.are.equal(0, #returned, "so nothing is flown home")
            assert.are.equal(1, completes, "the terminal must run, exactly once")
            assert.are.equal(
                1,
                count_in(State.players.player2.banish, "Shatter"),
                "the plundered card is banished to its owner, not stranded in the caster's hand"
            )
            assert.are.equal(0, count_in(State.players.player1.hand, "Shatter"))
            assert.is_falsy(activation._free_next_spell, "and the free-cast flag is put back")
            assert.is_false(
                said_anything_about("was not cast -- it is banished unplayed"),
                "that line is on_CANCEL's teardown -- a refusal is not a cancellation: " .. table.concat(said, " | ")
            )
        end)

        it("walks a target_filter-only inner card, and names IT in the prompt", function()
            -- 🔴 THE ROUTE MOST SPELLS TAKE, and it had no coverage at either
            -- door: every other test here replays "Shatter", the one inner card
            -- with `target_slots`. Delete the `target_filter` arm and control
            -- falls to `cast({})` -- the replayed spell resolves against an
            -- empty array, nothing is damaged, the wrapper's echo is spent and
            -- the opponent's card is banished anyway. That is the pre-Stage-B
            -- defect this stage exists to close, for the majority of the
            -- plunderable pool.
            --
            -- Twin Flames is the probe because `max_targets = 2` also fences
            -- the arity: the slot walk never exercises a multi-select at this
            -- door, and a picker clamped to 1 makes the card half a card.
            seed_plunder({ discard = { "Twin Flames" } })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            spy_casts()

            cast("player1", "Spell Plunder")
            answer({ card_name = "Twin Flames" })

            assert_pending("action_select_spell_target", "the target_filter fallback must raise the inner picker")
            assert.are.equal(
                "Twin Flames",
                State.pending_decision.context.card_name,
                "the prompt must name the REPLAYED spell, not the wrapper that replayed it"
            )
            assert.are.equal(2, State.pending_decision.context.max_targets, "Twin Flames hits up to TWO enemies")
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(8, State.units["e1"].health, "the replayed spell must actually resolve")
            assert.are.equal(8, State.units["e2"].health, "on BOTH of its targets")
            local inner = cast_of("Twin Flames")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same({ "e1", "e2" }, inner.targets, "the picker's answer is the inner cast's whole array")
            assert.are.equal(7, State.players.player1.echo, "3 for the wrapper, 0 for the replayed spell")
            assert.are.equal(1, count_in(State.players.player2.banish, "Twin Flames"))
        end)

        it("banishes the PLUNDERED copy, not a same-named copy the caster already owned", function()
            -- 🔴 THE ABORT EXIT. Both seats may legally run the same basic, so
            -- `_banish_plundered` cannot tell the plundered card from the
            -- caster's own by NAME. Searching the caster's discard first found
            -- P1's own Shatter there, banished it, and left the plundered one in
            -- P1's hand for good -- a permanent copy of the opponent's spell,
            -- the exact theft that helper exists to prevent, plus a card
            -- destroyed out of the caster's discard, plus a chat line that was
            -- false about the card it named.
            --
            -- Every abort exit leaves the plundered card in the caster's HAND
            -- (that is where the resolver put it), so hand is the pile to search.
            seed_plunder()
            State.players.player1.discard = { "Shatter" }

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target", "fixture: the inner walk must be the thing cancelled")
            answer("cancel")

            assert.are.equal(
                0,
                count_in(State.players.player1.hand, "Shatter"),
                "the plundered card must not be left in the caster's hand"
            )
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, "Shatter"),
                "and the caster's OWN copy must still be in their own discard"
            )
            assert.are.equal(1, count_in(State.players.player2.banish, "Shatter"), "exactly one copy is banished")
            local counts, total = census("Shatter")
            assert.are.equal(2, total, "two copies existed and two must still exist: " .. tostring(counts))
        end)

        it("banishes the PLUNDERED copy on the COMPLETED exit, not a copy in the caster's hand", function()
            -- 🔴 THE MIRROR CASE, and the reason "search hand first" is not the
            -- fix. After a COMPLETED nested cast the plundered card has moved
            -- hand -> discard, so a blanket hand-first search would banish the
            -- caster's own held copy and leave the plundered one sitting in the
            -- caster's discard: the same defect, sign-flipped. The pile has to
            -- be TRACKED.
            seed_plunder()

            cast("player1", "Spell Plunder", { "Shatter" }) -- the caster's OWN copy, in hand
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(
                1,
                count_in(State.players.player1.hand, "Shatter"),
                "the caster's own held copy must survive their own cast"
            )
            assert.are.equal(
                0,
                count_in(State.players.player1.discard, "Shatter"),
                "and the plundered one must not be left in the caster's discard"
            )
            assert.are.equal(1, count_in(State.players.player2.banish, "Shatter"))
            local counts, total = census("Shatter")
            assert.are.equal(2, total, "two copies existed and two must still exist: " .. tostring(counts))
        end)

        it("says so when the named card is not in the opponent's discard", function()
            -- Reachable from a seat through the RECALL door, which walks this
            -- card's slot before Spell Recall's resolver removes the wrapper
            -- from the pile it is enumerating -- so a recalled Spell Plunder
            -- offers ITSELF, and by the time this resolver looks, the only copy
            -- is gone. Measured cost of that pick: 2 AP, no echo, no effect and
            -- not one word. The narrowing that would stop the wrapper appearing
            -- in its own picker lives in phases.lua and is a carry-over; the
            -- message is the floor.
            seed_plunder({ discard = { "Twin Flames" } })
            State.players.player1.hand = { "Spell Plunder" }

            Spells.play_spell("player1", "Spell Plunder", { "Shatter" })

            assert.is_true(
                said_anything_about("is not in your opponent's discard"),
                "a dead pick must say why nothing happened: " .. table.concat(said, " | ")
            )
        end)

        it("gives a Dual Spell bearer back the second channel it borrowed -- inner CHANNEL", function()
            -- `channels_played_from_hand` is the counter can_play_spell's Dual
            -- Spell branch reads (`played >= 2` refuses). The resolver zeroes it
            -- so the replayed spell is not itself refused, so it must put it
            -- back -- which the twin `finish_ripple` has always done. Restoring
            -- `channel_played` alone left the counter carrying the nested cast's
            -- increment, and one printed clause then handed a Dual Spell bearer
            -- a different number of channels depending on which card replayed it.
            local caster = make_unit("u1", "player1", { skills = { "Dual Spell" } })
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            State.players.player2.discard = { "Twin Flames" }
            State.players.player1.echo = 10
            make_unit("e2", "player2", { health = 10, max_health = 10 })

            cast("player1", "Spell Plunder", { "Healing Light" })
            answer({ card_name = "Twin Flames" })
            answer({ targets = { "e1" } })

            local activation = State.current_activation
            assert.are.equal(
                1,
                activation.channels_played_from_hand,
                "the wrapper is the ONE channel this activation has played from hand"
            )
            local check = Spells.can_play_spell("player1", "Healing Light")
            assert.is_true(
                check.valid,
                "Dual Spell's second channel must survive the plunder: " .. tostring(check.reason)
            )
        end)

        it("gives a Dual Spell bearer back the second channel it borrowed -- inner SWIFT", function()
            -- 🔴 BOTH INNER TYPES, AND NEITHER TEST ALONE IS ENOUGH. MEASURED:
            -- the counter fix is a PAIR of lines (zero it beside
            -- `channel_played`, restore it on the terminal) and with a CHANNEL
            -- inside, `0 + the nested increment` and `save + restore` produce
            -- the SAME 1 -- so deleting either line alone is invisible. Removing
            -- both (the pre-fix code) leaves 2, which the channel test above
            -- catches; removing only the restore leaves 0, which only a SWIFT
            -- inside catches, because a swift increments nothing.
            --
            -- And 0 is not harmless: can_play_spell's Dual Spell branch requires
            -- `channels_played_from_hand >= 1` ("the first was from hand"), so a
            -- zeroed counter refuses the second channel just as surely as a
            -- doubled one.
            local caster = make_unit("u1", "player1", { skills = { "Dual Spell" } })
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player2.discard = { "Brutal Outburst" }
            State.players.player1.echo = 10

            cast("player1", "Spell Plunder", { "Healing Light" })
            answer({ card_name = "Brutal Outburst" })
            answer({ target_id = "e1" })

            local activation = State.current_activation
            assert.are.equal(
                1,
                activation.channels_played_from_hand,
                "the wrapper is the ONE channel this activation has played from hand"
            )
            local check = Spells.can_play_spell("player1", "Healing Light")
            assert.is_true(
                check.valid,
                "a plundered SWIFT must not cost the bearer their second channel: " .. tostring(check.reason)
            )
        end)

        it("restores channel_played when the plundered card is a SWIFT", function()
            -- The restore that every other door-7 test is blind to: they all
            -- replay a CHANNEL, and a nested channel re-sets the flag itself, so
            -- the line under test can be deleted with the suite still green.
            -- Replay a swift and nothing sets it -- the caster silently keeps a
            -- second channel for the rest of the activation.
            --
            -- Brutal Outburst is the probe because it is an elite swift with no
            -- `timing` table at all, i.e. genuinely proactive, so the reaction
            -- gate does not refuse it.
            seed_plunder({ discard = { "Brutal Outburst" } })

            cast("player1", "Spell Plunder", { "Healing Light" })
            answer({ card_name = "Brutal Outburst" })
            assert_pending("action_select_spell_target", "fixture: Brutal Outburst picks a unit")
            answer({ target_id = "e1" })

            local activation = State.current_activation
            assert.is_true(activation.channel_played, "the WRAPPER was a channel and that must stand after the replay")
            local check = Spells.can_play_spell("player1", "Healing Light")
            assert.is_false(check.valid, "so no second channel this activation")
            assert.are.equal("already played a channel this activation", check.reason)
        end)

        it("zeroes the from-hand counter for the duration, so the free replay never spends Dual Spell", function()
            -- 🔴 FENCES `activation.channels_played_from_hand = 0`, the one line
            -- of this resolver the last verifier found with no test on it. Its
            -- twin -- the save/restore either side -- is fenced twice above, and
            -- MEASURED: with the restore in place, `0 + the nested increment`
            -- and `saved + the nested increment - restore` land on the SAME
            -- final number, so no end-state assertion anywhere can see this
            -- line. It is only observable WHILE the nested cast is in flight.
            --
            -- 🔴 AND THAT WINDOW IS A REAL ONE, not a spec artefact. The nested
            -- cast suspends on its own target's Spell Immunity prompt -- a live
            -- seat decision that sits on screen for as long as the defender
            -- takes. During it the caster has played exactly ONE channel from
            -- hand this activation (the Spell Plunder wrapper); the replayed
            -- Twin Flames is a free cast out of the opponent's discard and must
            -- not count. Delete the line and the counter reads 2 for the length
            -- of that pause, `can_play_spell`'s Dual Spell branch refuses on
            -- `played >= 2`, and the bearer's second channel silently vanishes
            -- and comes back.
            --
            -- ⚠️ THE ASSERTION IS TAKEN INSIDE A HOOK, not after the fact, for
            -- exactly that reason. `State._on_pending_decision` fires while the
            -- decision is being raised, which is the only moment the elevated
            -- counter exists. `probed` is what stops the whole test from passing
            -- vacuously if the prompt is never raised at all.
            local caster = make_unit("u1", "player1", { skills = { "Dual Spell" } })
            make_unit("e1", "player2", {
                health = 20,
                max_health = 20,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            Actions.begin_activation(caster)
            State.players.player2.discard = { "Twin Flames" }
            State.players.player1.echo = 20

            local probed = 0
            local mid_count, mid_check = nil, nil
            State._on_pending_decision = function(d)
                if d.type == "spell_immunity" then
                    probed = probed + 1
                    mid_count = State.current_activation.channels_played_from_hand
                    mid_check = Spells.can_play_spell("player1", "Healing Light")
                end
            end

            cast("player1", "Spell Plunder", { "Healing Light" })
            answer({ card_name = "Twin Flames" })
            assert_pending("action_select_spell_target", "fixture: Twin Flames picks its victims")
            answer({ targets = { "e1" } })
            State._on_pending_decision = nil

            assert.are.equal(1, probed, "fixture: the nested cast must actually suspend on the immunity prompt")
            assert.are.equal(
                1,
                mid_count,
                "mid-replay the caster has played ONE channel from hand -- the wrapper. The replay is free."
            )
            assert.is_true(
                mid_check.valid,
                "and Dual Spell's second channel must be available throughout: " .. tostring(mid_check.reason)
            )

            assert_pending("spell_immunity", "fixture: the prompt is still the thing on screen")
            State.resolve_decision({ ignore = true })
            assert.are.equal(
                1,
                State.current_activation.channels_played_from_hand,
                "and the restore still puts the wrapper's own count back afterwards"
            )
        end)

        -- ========================================================
        -- RULING 3 -- A COUNTERED PLUNDERED SPELL IS NOT BANISHED.
        --
        -- 🔴 THE SESSION OWNER, S31: "extend the Runefold ruling -- don't
        -- banish." Spell Plunder prints "after resolving its effects, banish
        -- that spell"; a countered cast resolves none of them, so the banish
        -- clause never triggers -- the identical reading
        -- `Legacies.play_runefold_spell` already applies to its own card, and
        -- detected the identical way, off `result.cancelled`.
        --
        -- ⚠️ WHERE IT DIFFERS FROM RUNEFOLD, WHICH IS WHY THIS NEEDS A MOVE AT
        -- ALL. Runefold's countered card is the caster's OWN, so it simply
        -- stays where `Spells.play_spell`'s tail put it -- the caster's discard
        -- -- and Runefold does nothing. This one is the OPPONENT'S, and that
        -- same tail is what parks it in the CASTER's discard: re-shuffleable
        -- and re-playable by the thief. So it is moved one pile further, to
        -- where it would have gone had its owner cast it.
        --
        -- 🔴 ALL FOUR PILES ARE ASSERTED, EVERY TIME. "Not banished" alone is
        -- equally true of a card that was destroyed, and this resolver's whole
        -- hazard class is a card coming to rest in the wrong pile -- so the
        -- census counts copies everywhere and requires the total to be 1.
        -- ========================================================

        it("sends a COUNTERED plundered spell to its OWNER'S DISCARD, not to banish", function()
            -- Driven with a real counter, not a stub: player2 holds a real
            -- Runefold Ward and pays its real 4 echo for it. Two counter-spell
            -- windows open (one for the wrapper, one for the nested cast) and
            -- only the SECOND is answered -- countering the wrapper instead
            -- would be a different card's rules question entirely.
            seed_plunder({ discard = { "Twin Flames" } })
            State.players.player2.hand = { "Runefold Ward" }
            State.units["e1"].health = 10

            local windows = 0
            cast("player1", "Spell Plunder")
            assert_pending("action_select_spell_slot_card_name", "fixture: the wrapper names the card first")
            answer({ card_name = "Twin Flames" })
            assert_pending("swift_reaction", "fixture: the WRAPPER's counter window")
            windows = windows + 1
            answer(nil)
            assert_pending("action_select_spell_target", "fixture: the replayed Twin Flames picks its victims")
            answer({ targets = { "e1" } })
            assert_pending("swift_reaction", "fixture: the NESTED cast's counter window")
            windows = windows + 1
            answer({ card_name = "Runefold Ward" })

            assert.are.equal(2, windows, "fixture: both windows must have opened")
            assert.are.equal(26, State.players.player2.echo, "fixture: the ward really was paid for and cast")
            assert.are.equal(10, State.units["e1"].health, "a countered spell resolves nothing")

            local counts, total = census("Twin Flames")
            assert.are.equal(1, total, "exactly one copy must still exist: " .. tostring(counts))
            assert.are.equal(1, counts["player2.discard"], "it rests in its OWNER's discard -- it never resolved")
            assert.are.equal(0, counts["player2.banish"], "'after RESOLVING its effects, banish' never triggered")
            assert.are.equal(0, counts["player1.discard"], "and the thief keeps nothing: that is a permanent steal")
            assert.are.equal(0, counts["player1.hand"], "nor in their hand, which is worse")
        end)

        it("still BANISHES it when the same cast is left uncountered -- one answer apart", function()
            -- 🔴 THE CONTROL, AND IT IS THE SAME FIXTURE WITH ONE ANSWER
            -- CHANGED. Without it, a `finish_plunder` that had simply stopped
            -- banishing anything at all -- or one that routed EVERY exit home --
            -- passes the test above. The only difference between the two tests
            -- is whether player2 spends the ward.
            seed_plunder({ discard = { "Twin Flames" } })
            State.players.player2.hand = { "Runefold Ward" }
            State.units["e1"].health = 10

            cast("player1", "Spell Plunder")
            answer({ card_name = "Twin Flames" })
            assert_pending("swift_reaction", "fixture: the WRAPPER's counter window")
            answer(nil)
            answer({ targets = { "e1" } })
            assert_pending("swift_reaction", "fixture: the NESTED cast's counter window")
            answer(nil)

            assert.are.equal(30, State.players.player2.echo, "fixture: the ward was NOT cast this time")
            local counts, total = census("Twin Flames")
            assert.are.equal(1, total, "exactly one copy must still exist: " .. tostring(counts))
            assert.are.equal(1, counts["player2.banish"], "a spell that RESOLVED is banished, exactly as before")
            assert.are.equal(0, counts["player2.discard"])
            assert.are.equal(0, counts["player1.discard"])
        end)

        it("still banishes a plundered spell whose own picker was CANCELLED", function()
            -- ⚠️ THE ASYMMETRY THE RULING DOES NOT COVER, PINNED AS-IS SO IT IS
            -- VISIBLE RATHER THAN ACCIDENTAL. By the ruling's own reasoning a
            -- cast whose picker was cancelled also resolved nothing -- yet it is
            -- still banished, permanently removing an opponent's card. The owner
            -- ruled on the COUNTERED case and only that one, so this is the
            -- shipped behaviour and this test records it as a question somebody
            -- owes an answer to, not as a settled rule.
            --
            -- The card must not be left in a caster pile either way: by the time
            -- any picker can open it has already left the opponent's discard and
            -- is sitting in the caster's HAND.
            seed_plunder({ discard = { "Twin Flames" } })

            cast("player1", "Spell Plunder")
            answer({ card_name = "Twin Flames" })
            assert_pending("action_select_spell_target", "fixture: the nested walk must be the thing cancelled")
            answer("cancel")

            local counts, total = census("Twin Flames")
            assert.are.equal(1, total, "exactly one copy must still exist: " .. tostring(counts))
            assert.are.equal(1, counts["player2.banish"], "a cancelled picker still banishes -- ruling 3 stopped short")
            assert.are.equal(0, counts["player2.discard"], "which is what the countered case now does instead")
            assert.are.equal(0, counts["player1.hand"], "and it is never left with the thief")
        end)

        it("RESTORES an outer free-cast grant instead of clearing it", function()
            -- The ruling is already in the tree (effects/legacies.lua, Chaotic
            -- Impulse): "`_free_next_spell` was cleared to `false`
            -- unconditionally rather than restored, so a nested free-cast lost
            -- an outer grant. It is saved/restored now". Both nested doors took
            -- the scoped-string half of that fix and not the restore half.
            --
            -- ⚠️ REACHABLE, not hypothetical. `Spells.get_echo_cost` READS the
            -- flag and never consumes it, and Spell Plunder is an elite CHANNEL
            -- -- so Echo of Sarstan can tutor it and cast it with the grant
            -- still up, which is the state seeded here.
            seed_plunder()
            local activation = State.current_activation
            activation._free_next_spell = "player1"

            cast("player1", "Spell Plunder")
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(
                "player1",
                activation._free_next_spell,
                "the grant belongs to the effect that made it -- clearing it consumes it on that effect's behalf"
            )
        end)
    end)

    -- ============================================================
    -- DOOR 8 -- Rippling Potential.
    --
    -- "Search your deck for up to two different basic or elite channels and
    -- reveal them. Add them to your hand. Shuffle your deck. Play one of the
    -- revealed spells without spending echo." (CARD_DB ability_text.)
    -- targets[1..3] are card names; targets[4..] belong to the nested cast.
    -- ============================================================

    describe("door 8 -- Rippling Potential", function()
        ---An activated caster, one enemy carrying an item, and a deck to search.
        ---@param opts? table {deck?: string[]}
        ---@return string caster uid
        local function seed_ripple(opts)
            opts = opts or {}
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player1.deck = opts.deck or { "Shatter", "Twin Flames", "Dark Bindings" }
            State.players.player1.echo = 20
            return caster
        end

        it("offers, at slot 3, exactly the two cards its first two slots named", function()
            -- 🔴 THE NEW DEFECT THE MIGRATION WOULD OTHERWISE INTRODUCE.
            -- `card_to_play` is unvalidated in the resolver (it is handed
            -- straight to Spells.play_spell), and the only backstop is
            -- can_play_spell's hand check -- which BOTH searched cards now pass,
            -- because the resolver just put them there. An unconstrained slot 3
            -- therefore ships a FREE CAST OF ANY CARD IN HAND on a 5-echo
            -- channel. "Mend the Dead" sits in hand for exactly that reason: it
            -- is playable, it is a basic channel, and it must not be offered.
            seed_ripple({
                deck = {
                    "Shatter", -- basic channel   -> offered
                    "Twin Flames", -- basic channel   -> offered
                    "Dark Bindings", -- elite channel   -> offered
                    "Unmake", -- channel, rank "unique" (S35 truthing) -> "basic or elite" excludes it
                    "Scout's Boots", -- attachment      -> not a channel
                    "Shatter", -- a second copy    -> one button, not two
                },
            })

            cast("player1", "Rippling Potential", { "Mend the Dead" })

            assert_pending("action_select_spell_slot_card_name", "slot 1 names the first revealed channel")
            assert_options(
                { "Shatter", "Twin Flames", "Dark Bindings" },
                "the caster's own deck, basic/elite CHANNELS only, de-duplicated"
            )
            answer({ card_name = "Shatter" })

            assert_pending("action_select_spell_slot_card_name", "slot 2 names the second")
            assert_options(
                { "Twin Flames", "Dark Bindings" },
                "'two DIFFERENT channels' -- the resolver drops the whole cast when card1 == card2, "
                    .. "so offering it again is a 5-echo dead end"
            )
            answer({ card_name = "Twin Flames" })

            assert_pending("action_select_spell_slot_card_name", "slot 3 names which of the two is cast free")
            assert_options({ "Shatter", "Twin Flames" }, "exactly the revealed pair -- never the rest of the hand")
        end)

        it("walks the INNER card's slots, not just its first", function()
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            spy_casts()

            cast("player1", "Rippling Potential")
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Dark Bindings" })
            assert_pending("action_select_spell_slot_card_name")
            answer({ card_name = "Shatter" })

            assert_pending("action_select_spell_target", "the nested cast must raise the INNER card's slot 1")
            assert.are.equal(
                "Shatter",
                State.pending_decision.context.card_name,
                "named for the spell being replayed, not for Rippling Potential"
            )
            answer({ target_id = "e1" })

            assert_pending("action_select_spell_slot_item", "and the INNER card's slot 2 -- the half that is dropped")
            answer({ card_name = "Scout's Boots" })

            assert.is_false(carries("e1", "Scout's Boots"), "slot 2's answer must reach the inner resolver")
            assert.are.equal(8, State.units["e1"].health, "and slot 1's 2 damage must still land")

            local inner = cast_of("Shatter")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same(
                { "e1", "Scout's Boots" },
                inner.targets,
                "targets[4..] is the inner cast's whole array, not its first entry"
            )
            assert.is_true(has_in(State.players.player1.hand, "Dark Bindings"), "the un-played channel reaches hand")
            assert.are.equal(15, State.players.player1.echo, "5 for the wrapper, 0 for the replayed spell")
        end)

        it("a SCRIPTED slice still casts, and is never prompted", function()
            spy_casts()
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            State.players.player1.hand = { "Rippling Potential" }

            Spells.play_spell(
                "player1",
                "Rippling Potential",
                { "Shatter", "Dark Bindings", "Shatter", "e1", "Scout's Boots" }
            )

            assert.is_nil(State.pending_decision, "a fully scripted cast must not raise a prompt")
            assert.is_false(carries("e1", "Scout's Boots"))
            assert.are.equal(8, State.units["e1"].health)
            local inner = cast_of("Shatter")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same({ "e1", "Scout's Boots" }, inner.targets, "the slice is forwarded verbatim")
        end)

        it("aborts rather than shifting slot 3's answer into slot 2's position", function()
            -- 🔴 THE `optional` TRAP, PINNED. "Search your deck for UP TO two"
            -- reads like an optional slot 2 -- and an empty optional slot inserts
            -- NOTHING, so every later answer shifts down one index: slot 3's
            -- answer arrives as targets[2], the resolver reads it as `card2`, and
            -- `card_to_play` is nil. A middle slot cannot be optional against
            -- this resolver.
            --
            -- ⚠️ SO THE ABORT IS THE CONSERVATIVE ANSWER, NOT THE PRINTED ONE.
            -- The resolver already refuses "up to two" -- `if not card1 or not
            -- card2 then return end` -- so today a one-channel deck spends 5 echo
            -- and does nothing at all. A mandatory slot 2 surfaces that same rule
            -- BEFORE the echo is spent, which is strictly better. Honouring the
            -- printed "up to two" means changing the resolver to accept one card,
            -- and THIS is the test to come back to when it does.
            seed_ripple({ deck = { "Shatter", "Unmake", "Scout's Boots" } })

            cast("player1", "Rippling Potential")

            assert_pending("action_select_spell_slot_card_name")
            assert_options({ "Shatter" }, "fixture: exactly one legal channel in the deck")
            answer({ card_name = "Shatter" })

            assert.are.equal(20, State.players.player1.echo, "an aborted walk must charge nothing")
            assert.is_true(has_in(State.players.player1.hand, "Rippling Potential"), "and leaves the card in hand")
            assert.is_true(has_in(State.players.player1.deck, "Shatter"), "and does not half-perform the search")
            assert_pending("action_choose_action", "the seat is handed back")
        end)

        it("a cancelled inner walk keeps the search, restores the flags, and completes once", function()
            -- The search half and the free cast are SEPARATE effects of one card
            -- -- the doctrine spec/effects/spells_spec.lua already pins for an
            -- immune nested target ("does not void Rippling Potential's deck
            -- search"). A cancelled free cast must not undo the search either.
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            count_completes("rippling_potential")
            Bridge.capture_spell_drop("card_ripple", "player1", "Rippling Potential")
            local activation = State.current_activation

            cast("player1", "Rippling Potential")
            answer({ card_name = "Shatter" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target", "fixture: the nested walk must be the thing cancelled")

            answer("cancel")

            assert.are.equal(0, released, "the OUTER capture belongs to a cast that is still in flight")
            assert.are.equal(0, #returned)
            -- Same destination pair as door 7's inner cancel; the argument is
            -- written out there.
            assert.are.equal(1, #discarded, "the wrapper resolved, so its physical card goes to the DISCARD")
            assert.are.equal("card_ripple", discarded[1].guid, "and it is the WRAPPER's card")
            assert.is_nil(Bridge._pending_spell_drop, "consumed by that resolution, not left armed forever")

            assert.is_true(has_in(State.players.player1.hand, "Shatter"), "the searched cards still reach hand")
            assert.is_true(has_in(State.players.player1.hand, "Dark Bindings"))
            assert.are.equal(10, State.units["e1"].health, "and the cancelled cast does nothing")

            assert.is_falsy(activation._free_next_spell, "a cancelled free cast must not leave the next spell free")
            assert.is_true(
                activation.channel_played,
                "nor hand the seat a second channel this activation -- the wrapper WAS a channel"
            )
            assert.are.equal(1, completes, "on_complete exactly once")
        end)

        it("keeps the free cast SCOPED to the caster while the inner picker is open", function()
            -- 🔴 DOOR 7 HAS THIS TEST AND DOOR 8 DID NOT, and the two doors got
            -- the identical widened window. `activation._free_next_spell =
            -- player_key` -- a KEY, not `true`: `Spells.get_echo_cost` reads
            -- `free_flag == true or free_flag == player_key`, so a blanket
            -- `true` prices the OPPONENT's counter-swift at 0 echo for as long
            -- as this picker is showing, and the nested cast's counter-spell
            -- window is LIVE. MEASURED by the review: writing `true` here left
            -- the whole suite green, while the same mutation on door 7's line
            -- reddened one test.
            --
            -- The cancel test above asserts only `is_falsy(_free_next_spell)`
            -- AFTERWARDS, which `true` satisfies exactly as well as the key.
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })

            cast("player1", "Rippling Potential")
            answer({ card_name = "Shatter" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Shatter" })
            assert_pending("action_select_spell_target", "fixture: the nested cast's window is open here")

            assert.are.equal(
                "player1",
                State.current_activation._free_next_spell,
                "the free cast is scoped to the CASTER -- a blanket `true` frees the opponent's counter-swift too"
            )
            assert.are.equal(
                2,
                Spells.get_echo_cost("player2", "Shatter"),
                "the opponent must still pay full price for their own spells"
            )
        end)

        it("completes ONCE even when the nested cast's tail is re-fired", function()
            -- The door-8 twin of door 7's latch test, and the same argument: the
            -- plain `completes == 1` assertions cannot fail for a deleted
            -- `if tail_ran then return end`, because nothing in a spec calls the
            -- terminal twice. This supplies the second call.
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            count_completes("rippling_potential")
            refire_completion_of("Shatter")

            cast("player1", "Rippling Potential")
            answer({ card_name = "Shatter" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(1, completes, "a re-advanced drain must not run the flag-restore-and-complete tail twice")
        end)

        it("delivers the door's own on_refused when the inner picker cannot RENDER", function()
            -- The door-8 twin of door 7's refusal test; the measurement of what
            -- deleting the arm really costs is written out there. Same two
            -- mutations, same two instruments: deleting the key routes the
            -- refusal into the CANCEL teardown and the seat is told "it stays in
            -- hand" about a decision it never made; an empty arm never runs
            -- `finish_ripple` at all, so the free-cast flag stays up for the
            -- rest of the activation and the outer cast's own tail never fires.
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            count_completes("rippling_potential")
            Bridge.capture_spell_drop("card_ripple", "player1", "Rippling Potential")
            local activation = State.current_activation
            local seen = fault_render_of("action_select_spell_target")

            cast("player1", "Rippling Potential")
            answer({ card_name = "Shatter" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Shatter" })

            assert.is_true(
                has_in(seen, "action_select_spell_target"),
                "fixture: the inner picker must have been RAISED and refused, not skipped"
            )
            assert.are.equal(0, released, "a refusal must not release the OUTER cast's captured card")
            assert.are.equal(0, #returned, "so nothing is flown home")
            assert.are.equal(1, completes, "the terminal must run, exactly once")
            assert.is_true(has_in(State.players.player1.hand, "Shatter"), "the search still happened")
            assert.is_true(has_in(State.players.player1.hand, "Dark Bindings"))
            assert.is_falsy(activation._free_next_spell, "and the free-cast flag is put back")
            assert.is_false(
                said_anything_about("was not cast -- it stays in hand"),
                "that line is on_CANCEL's teardown -- a refusal is not a cancellation: " .. table.concat(said, " | ")
            )
        end)

        it("walks a target_filter-only inner card, and names IT in the prompt", function()
            -- The door-8 twin of door 7's fallback test. Twin Flames is a basic
            -- channel with `target_filter = "enemies"` and no `target_slots` --
            -- the shape most of the searchable pool has. Without the fallback
            -- arm the replayed spell is cast at an empty array: 5 echo, two
            -- cards revealed, nothing damaged, and the seat handed straight back.
            seed_ripple({ deck = { "Twin Flames", "Dark Bindings" } })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            spy_casts()

            cast("player1", "Rippling Potential")
            answer({ card_name = "Twin Flames" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Twin Flames" })

            assert_pending("action_select_spell_target", "the target_filter fallback must raise the inner picker")
            assert.are.equal(
                "Twin Flames",
                State.pending_decision.context.card_name,
                "the prompt must name the REPLAYED spell, not the wrapper that replayed it"
            )
            assert.are.equal(2, State.pending_decision.context.max_targets, "Twin Flames hits up to TWO enemies")
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(8, State.units["e1"].health, "the replayed spell must actually resolve")
            assert.are.equal(8, State.units["e2"].health, "on BOTH of its targets")
            local inner = cast_of("Twin Flames")
            assert.is_not_nil(inner, "the nested cast must happen")
            assert.are.same({ "e1", "e2" }, inner.targets, "the picker's answer is the inner cast's whole array")
            assert.are.equal(15, State.players.player1.echo, "5 for the wrapper, 0 for the replayed spell")
        end)

        it("RESTORES an outer free-cast grant instead of clearing it", function()
            -- The door-8 twin. The ruling and the reachability argument are
            -- written out on door 7's copy of this test.
            seed_ripple({ deck = { "Shatter", "Dark Bindings" } })
            local activation = State.current_activation
            activation._free_next_spell = "player1"

            cast("player1", "Rippling Potential")
            answer({ card_name = "Shatter" })
            answer({ card_name = "Dark Bindings" })
            answer({ card_name = "Shatter" })
            answer({ target_id = "e1" })
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(
                "player1",
                activation._free_next_spell,
                "the grant belongs to the effect that made it -- clearing it consumes it on that effect's behalf"
            )
        end)
    end)
end)
