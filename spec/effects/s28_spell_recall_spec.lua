-- S28 Stage A, task A2 — Spell Recall vs swift spells.
--
-- Spell Recall (Ring of Time, 2 AP, `_skill_resolvers["spell_recall"]`)
-- dispatched a recalled spell off `Spells._resolvers` ONLY. A swift's effect
-- does not live in that table — it lives in SpellsSwift's own
-- `_swift_resolvers`, which the two tables are DELIBERATELY disjoint over — so
-- recalling any swift spent 2 AP, banished the card and did nothing at all.
--
-- These specs pin the three halves of the fix:
--   * `SpellsSwift.is_reaction_only` — a swift whose timing.window is a
--     reaction trigger cannot be played out of a discard on your own turn;
--     `any_time` and a missing timing table are NOT reaction windows;
--   * the picker in phases.lua drops reaction-only swifts from the list;
--   * the RESOLVER refuses them too (Stage 3's bot calls the engine API
--     directly and never sees a picker), above the `table.remove` — the card
--     must still be in the discard afterwards — and the AP comes back;
--   * a NON-reaction swift now actually resolves, through A1's shared
--     `SpellsSwift.resolve_swift_effect` entry point.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28 A2 — Spell Recall and swift spells", function()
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
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
        State._decision_auto_resolver = nil
    end)

    after_each(function()
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---A Spell Recall bearer, activated, with 2 AP in hand.
    local function make_recaller(owner)
        local uid = make_unit({
            unit_id = "recaller_" .. (owner or "player1"),
            owner = owner or "player1",
            position = { 0, 1, 0 },
            skills = { { name = "Spell Recall", level = 1 } },
        })
        activate(uid)
        return uid
    end

    local function contains(list, name)
        for _, c in ipairs(list) do
            if c == name then
                return true
            end
        end
        return false
    end

    -- =====================================================
    -- 1. The predicate
    -- =====================================================

    describe("SpellsSwift.is_reaction_only", function()
        it("is true for a swift whose timing window is a reaction trigger", function()
            -- Ward of Valcaris: elite swift, timing.window =
            -- "damage_about_to_be_dealt". There is no damage being dealt on
            -- your own turn when you use Spell Recall.
            assert.is_true(SpellsSwift.is_reaction_only("Ward of Valcaris"))
            -- Shifting Winds: attack_declared. Curse of Lethargy:
            -- enemy_activation_start (and it MUTATES State.current_activation,
            -- so recalling it on your own turn would cost YOU the AP).
            assert.is_true(SpellsSwift.is_reaction_only("Shifting Winds"))
            assert.is_true(SpellsSwift.is_reaction_only("Curse of Lethargy"))
        end)

        it("is FALSE for any_time — that is not a reaction window", function()
            -- Drown in Oblivion and Death Undone are both elite swifts with
            -- timing = { window = "any_time" }. They are proactively playable
            -- and must stay recallable.
            assert.is_false(SpellsSwift.is_reaction_only("Drown in Oblivion"))
            assert.is_false(SpellsSwift.is_reaction_only("Death Undone"))
        end)

        it("is false for a swift with no timing table at all", function()
            -- Brutal Outburst / Somber Surrender: elite swifts, no `timing`.
            assert.is_false(SpellsSwift.is_reaction_only("Brutal Outburst"))
            assert.is_false(SpellsSwift.is_reaction_only("Somber Surrender"))
        end)

        it("is false for a channel spell and for an unknown card", function()
            assert.is_false(SpellsSwift.is_reaction_only("Twin Flames"))
            assert.is_false(SpellsSwift.is_reaction_only("No Such Card"))
            assert.is_false(SpellsSwift.is_reaction_only(nil))
        end)
    end)

    -- =====================================================
    -- 2. The picker
    -- =====================================================

    describe("the Spell Recall discard picker", function()
        it("omits a reaction-only swift and keeps a proactive one", function()
            State.players.player1.discard = { "Ward of Valcaris", "Drown in Oblivion", "Twin Flames" }
            local uid = make_recaller("player1")

            Phases._prompt_skill_discard_spell(uid, "Spell Recall")

            local pending = State.pending_decision
            assert.is_table(pending)
            assert.are.equal("action_select_skill_discard_spell", pending.type)

            local names = {}
            for _, e in ipairs(pending.context.valid_spells) do
                names[e.name] = true
            end
            assert.is_nil(names["Ward of Valcaris"])
            assert.is_true(names["Drown in Oblivion"])
            assert.is_true(names["Twin Flames"])
        end)

        it("omits reaction-only swifts sitting in the OPPONENT's discard too", function()
            -- Spell Recall reads "from ANY discard", so the picker enumerates
            -- both piles; the filter has to hold on both.
            State.players.player2.discard = { "Diehard", "Somber Surrender" }
            local uid = make_recaller("player1")

            Phases._prompt_skill_discard_spell(uid, "Spell Recall")

            local names = {}
            for _, e in ipairs(State.pending_decision.context.valid_spells) do
                names[e.name] = true
            end
            assert.is_nil(names["Diehard"])
            assert.is_true(names["Somber Surrender"])
        end)

        it("reports 'no recallable spells' when the pile holds only reaction-only swifts", function()
            State.players.player1.discard = { "Ward of Valcaris", "Diehard" }
            local uid = make_recaller("player1")

            Phases._prompt_skill_discard_spell(uid, "Spell Recall")

            -- No picker was raised: the only decision (if any) is whatever
            -- _prompt_action put up, never the discard picker.
            local pending = State.pending_decision
            if pending then
                assert.are_not.equal("action_select_skill_discard_spell", pending.type)
            end
        end)
    end)

    -- =====================================================
    -- 3. The resolver refuses (the bot path)
    -- =====================================================

    describe("the resolver itself (Stage 3's bot bypasses every picker)", function()
        it("refuses a reaction-only swift, refunds the AP and LEAVES THE CARD IN THE DISCARD", function()
            State.players.player1.discard = { "Ward of Valcaris" }
            local uid = make_recaller("player1")
            local ap_before = State.current_activation.ap

            local played = {}
            Events.on("on_spell_played", function(d)
                table.insert(played, d)
            end, { source = "spec_a2_played" })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Ward of Valcaris", "player1" }, function(r)
                result = r
            end)

            assert.is_table(result)
            assert.is_false(result.valid)
            assert.matches("reaction", result.reason)

            -- THE regression that matters: the refusal sits ABOVE the
            -- table.remove, so the card is still there to recall later.
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal("Ward of Valcaris", State.players.player1.discard[1])
            assert.are.equal(0, #State.players.player1.banish)

            -- ...and above the on_spell_played fire.
            assert.are.equal(0, #played)

            -- AP came back (APSkills.use_skill refunds on valid == false).
            assert.are.equal(ap_before, State.current_activation.ap)
        end)

        it("refuses a reaction-only swift out of the opponent's discard as well", function()
            State.players.player2.discard = { "Curse of Lethargy" }
            local uid = make_recaller("player1")

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Curse of Lethargy", "player2" }, function(r)
                result = r
            end)

            assert.is_false(result.valid)
            assert.are.equal(1, #State.players.player2.discard)
            assert.are.equal(0, #State.players.player2.banish)
        end)
    end)

    -- =====================================================
    -- 4. A non-reaction swift actually resolves
    -- =====================================================

    describe("a recalled proactive swift", function()
        it("runs its swift resolver — the effect is observable, not just error-free", function()
            -- Drown in Oblivion (elite swift, any_time): "random discard from
            -- the opponent's hand; if it was a spell, they lose 2 echo".
            -- Its resolver lives ONLY in SpellsSwift._swift_resolvers, so
            -- before A1/A2 this recall was a 2-AP no-op.
            State.players.player1.discard = { "Drown in Oblivion" }
            State.players.player2.hand = { "Twin Flames" }
            State.players.player2.echo = 7

            local uid = make_recaller("player1")

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Drown in Oblivion", "player1" }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            -- The resolver ran: the opponent's hand lost its card...
            assert.are.equal(0, #State.players.player2.hand)
            assert.is_true(contains(State.players.player2.discard, "Twin Flames"))
            -- ...and the spell-type penalty applied.
            assert.are.equal(5, State.players.player2.echo)

            -- The recall tail still ran: discard -> banish.
            assert.is_false(contains(State.players.player1.discard, "Drown in Oblivion"))
            assert.is_true(contains(State.players.player1.banish, "Drown in Oblivion"))
        end)

        it("hands the swift resolver the caster as player_key and the picked targets", function()
            State.players.player1.discard = { "Somber Surrender" }
            local uid = make_recaller("player1")
            local source = make_unit({ unit_id = "sac", owner = "player1", position = { 2, 1, 0 }, max_health = 10 })
            local bene = make_unit({
                unit_id = "bene",
                owner = "player1",
                position = { 4, 1, 0 },
                max_health = 10,
                health = 4,
            })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Somber Surrender", "player1", { source, bene, 3 } }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            -- sacrifice_heal: damage the source, recover that much on the
            -- beneficiary. Both slots are POSITIONAL, which is why the swift
            -- gate must never hand back a compacted array.
            assert.are.equal(7, State.units[source].health)
            assert.are.equal(7, State.units[bene].health)
            assert.is_true(contains(State.players.player1.banish, "Somber Surrender"))
        end)
    end)

    -- =====================================================
    -- 5. Spell Immunity on the recalled-swift path
    -- =====================================================

    describe("Spell Immunity against a recalled swift", function()
        it("asks the immune target under the RECALLED spell's name, then voids the whole effect", function()
            -- The swift branch must use SpellsSwift's own gate, which is
            -- VOID-OR-INTACT. The channel walk this site used to be the only
            -- user of hands the resolver _filter_immune_targets's COMPACTED
            -- `kept`, so it would have called sacrifice_heal with its slots
            -- shifted down one. Spying on the resolver is what separates the
            -- two: the swift gate never calls it at all.
            local calls = {}
            local original = SpellsSwift._swift_resolvers["sacrifice_heal"]
            SpellsSwift._swift_resolvers["sacrifice_heal"] = function(...)
                table.insert(calls, { ... })
            end
            finally(function()
                SpellsSwift._swift_resolvers["sacrifice_heal"] = original
            end)

            State.players.player1.discard = { "Somber Surrender" }
            local uid = make_recaller("player1")
            local source = make_unit({
                unit_id = "immune_sac",
                owner = "player1",
                position = { 2, 1, 0 },
                max_health = 10,
                skills = { { name = "Spell Immunity", level = 1 } },
            })
            local bene = make_unit({
                unit_id = "immune_bene",
                owner = "player1",
                position = { 4, 1, 0 },
                max_health = 10,
                health = 4,
            })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Somber Surrender", "player1", { source, bene, 3 } }, function(r)
                result = r
            end)

            -- Suspended on the defender's prompt, titled with the spell that
            -- is actually resolving.
            assert.is_table(State.pending_decision, "the recalled swift never asked its immune target")
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal("Somber Surrender", State.pending_decision.context.spell_name)
            assert.is_nil(result)

            State.resolve_decision({ ignore = true })

            -- Voided, not re-pointed: the resolver was never reached.
            assert.are.equal(0, #calls)
            assert.are.equal(10, State.units[source].health)
            assert.are.equal(4, State.units[bene].health)
            -- The spell was still RECALLED, so the tail still banishes it.
            assert.is_true(contains(State.players.player1.banish, "Somber Surrender"))
        end)
    end)

    -- =====================================================
    -- 6. Channels are untouched
    -- =====================================================

    describe("a recalled channel spell", function()
        it("still resolves through Spells._resolvers and still banishes", function()
            State.players.player1.discard = { "Twin Flames" }
            local uid = make_recaller("player1")
            local victim = make_unit({
                unit_id = "victim",
                owner = "player2",
                position = { 3, 1, 0 },
                max_health = 10,
            })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { victim } }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            -- multi_damage, damage = 2, and it is an ASYNC resolver
            -- (returns true, completes through resolver_done).
            assert.are.equal(8, State.units[victim].health)
            assert.is_false(contains(State.players.player1.discard, "Twin Flames"))
            assert.is_true(contains(State.players.player1.banish, "Twin Flames"))
        end)

        -- Review fix (REV76 item 3): the recall's cast line is said as its effect begins (Spells.announce_cast at
        -- dispatch, the resolved event marked `announced`), as the channel and proactive swift doors say theirs.
        it("says its cast line before the resolver runs, once", function()
            State.players.player1.discard = { "Twin Flames" }
            local uid = make_recaller("player1")
            local victim = make_unit({
                unit_id = "victim",
                owner = "player2",
                position = { 3, 1, 0 },
                max_health = 10,
                card_name = "Boneclaw Raider",
            })
            local said = {}
            local real_print = _G.printToAll
            _G.printToAll = function(m)
                said[#said + 1] = tostring(m)
            end
            local real_resolver = Spells._resolvers.multi_damage
            local before_resolver = nil
            Spells._resolvers.multi_damage = function(...)
                before_resolver = table.concat(said, "\n")
                return real_resolver(...)
            end
            local ok, err = pcall(
                APSkills.use_skill,
                uid,
                "Spell Recall",
                { "Twin Flames", "player1", { victim } },
                function() end
            )
            Spells._resolvers.multi_damage = real_resolver
            _G.printToAll = real_print
            assert(ok, err)
            assert.are.equal(8, State.units[victim].health)
            assert.is_string(before_resolver, "the resolver ran")
            assert.truthy(before_resolver:find("casts Twin Flames on Boneclaw Raider", 1, true), before_resolver)
            local casts = 0
            for _, s in ipairs(said) do
                if s:find("casts Twin Flames", 1, true) then
                    casts = casts + 1
                end
            end
            assert.are.equal(1, casts, table.concat(said, "\n"))
        end)
    end)

    -- =====================================================
    -- 7. The recall WAITS for an async swift (S28 A6 regression cover)
    -- =====================================================

    describe("a recalled swift that suspends", function()
        it("holds the recall's banish tail until the swift's resolver_done fires", function()
            -- Every swift the tests above recall is SYNCHRONOUS —
            -- drown_in_oblivion and sacrifice_heal both fall off the end of
            -- their own body — so none of them can tell A2's routing through
            -- SpellsSwift.resolve_swift_effect apart from the pre-A2 shape
            -- that called the resolver bare and ran `finish_recall()` on the
            -- very next statement. Both leave the same banish pile.
            --
            -- Only an ASYNC swift separates them. It returns `true`, takes
            -- ownership of the completion, and EVERYTHING downstream of the
            -- recall — the banish, the physical discard→banish move,
            -- `on_spell_played_from_discard`, `on_spell_resolved` and the
            -- AP-refund wrapper's callback — has to wait for it. Re-inlining
            -- this dispatch would banish the card while the swift was still
            -- parked on a prompt, which is the same class of defect A1 fixed
            -- at the other two dispatch sites (and which those sites DO have
            -- cover for; this third one had none).
            State.players.player1.discard = { "Drown in Oblivion" }
            local uid = make_recaller("player1")

            local stashed = nil
            local original = SpellsSwift._swift_resolvers["drown_in_oblivion"]
            SpellsSwift._swift_resolvers["drown_in_oblivion"] = function(_d, _t, _pk, _ctx, resolver_done)
                stashed = resolver_done
                return true
            end
            finally(function()
                SpellsSwift._swift_resolvers["drown_in_oblivion"] = original
            end)

            local resolved = 0
            Events.on("on_spell_resolved", function()
                resolved = resolved + 1
            end, { source_id = "s28_a6_recall_async" })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Drown in Oblivion", "player1" }, function(r)
                result = r
            end)

            -- The dispatch handed the resolver a REAL completion...
            assert.is_function(
                stashed,
                "the recalled swift was given no resolver_done — the dispatch is not going through resolve_swift_effect"
            )
            -- ...and nothing downstream of the swift has happened yet.
            assert.is_nil(result, "the recall's callback ran while the swift was still resolving")
            assert.are.equal(0, resolved)
            assert.is_false(
                contains(State.players.player1.banish, "Drown in Oblivion"),
                "the card was banished while the swift was still resolving"
            )

            stashed()

            assert.is_table(result)
            assert.is_true(result.valid)
            assert.are.equal(1, resolved)
            assert.is_true(contains(State.players.player1.banish, "Drown in Oblivion"))
        end)
    end)
end)
