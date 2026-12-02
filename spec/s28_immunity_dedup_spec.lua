-- S28 Wave 2, Stage F — the Spell Immunity gate, de-duplicated; and the
-- ResolutionStack leak.
--
-- THE PREMISE THE STAGE STARTED FROM WAS WRONG, and this file is where that is
-- pinned. The handoff said "four copies each re-detect immunity". There is
-- exactly ONE detection path — `Spells.check_spell_immunity`, reached only
-- through `Spells._filter_immune_targets` — and section A asserts that all four
-- gates route through it. What was quadruplicated is the POST-FILTER block: the
-- code that runs after the walk has decided who ignores.
--
-- Of those four post-filter blocks, TWO are structurally identical and are
-- folded into `Spells.gate_channel_immunity`:
--   * `Spells.play_spell`'s `finish` (effects/spells.lua)
--   * Spell Recall's channel branch (effects/skills.lua)
-- and TWO must stay separate, for reasons that are load-bearing:
--   * `_gate_aoe_victims` has no anchor concept at all — its victims are the
--     resolver's OWN enumeration, so "drop the ignorers, keep the rest" is the
--     only correct shape and there is nothing an anchor rule could apply to;
--   * `_gate_swift_immunity` is VOID-OR-INTACT and POSITIONAL — it must never
--     hand back the walk's COMPACTED `kept` array, which is precisely what the
--     channel gate does hand back.
--
-- THIS IS A REFACTOR, so the usual spec-first rule is inverted on purpose:
-- sections A–E are CHARACTERISATION specs. They were written and run against
-- the four-copy code FIRST, passed there, and must pass identically against the
-- folded code. A characterisation spec that fails before the change is a broken
-- fixture, not a finding.
--
-- Section F is the exception and IS spec-first: `ResolutionStack.reset()` had
-- no production caller at all, so a cast that strands (a throw inside a
-- suspended resolver, swallowed by State.resolve_decision's pcall) leaked its
-- frame permanently. Ten of those and `ResolutionStack.depth() >= MAX_DEPTH`
-- forever, at which point `SpellsSwift.check_timing_window` short-circuits
-- EVERY reactive window for the rest of the session — silently. Those specs
-- failed before the fix.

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

describe("S28 F — the Spell Immunity gate", function()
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
        ResolutionStack.reset()
        State._decision_auto_resolver = nil
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function make_immune(opts)
        opts = opts or {}
        opts.skills = { { name = "Spell Immunity", level = 1 } }
        return make_unit(opts)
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

    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 20
    end

    ---A Spell Recall bearer, activated, with AP to spend.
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

    ---Wrap a channel resolver, recording the EXACT table it is handed, and
    ---still run the original. Identity is the point: the anchor and delegating
    ---contracts both promise the resolver its ORIGINAL positional array, and
    ---only `==` on the table can tell that apart from an equal-looking copy.
    local function spy_resolver(effect)
        local calls = {}
        local original = Spells._resolvers[effect]
        Spells._resolvers[effect] = function(def, targets, pk, done)
            table.insert(calls, { def = def, targets = targets, player_key = pk })
            return original(def, targets, pk, done)
        end
        finally(function()
            Spells._resolvers[effect] = original
        end)
        return calls
    end

    ---Record every spell name the ONE walk is invoked with, and still run it.
    local function spy_walk()
        local calls = {}
        local original = Spells._filter_immune_targets
        Spells._filter_immune_targets = function(targets, spell_name, on_done)
            table.insert(calls, { targets = targets, spell_name = spell_name })
            return original(targets, spell_name, on_done)
        end
        finally(function()
            Spells._filter_immune_targets = original
        end)
        return calls
    end

    local function capture_prints()
        local lines = {}
        local original = _G.printToAll
        _G.printToAll = function(msg, colour)
            table.insert(lines, { msg = msg, colour = colour })
        end
        finally(function()
            _G.printToAll = original
        end)
        return lines
    end

    local function find_line(lines, needle)
        for _, l in ipairs(lines) do
            if string.find(l.msg, needle, 1, true) then
                return l
            end
        end
        return nil
    end

    -- =====================================================================
    -- A. There is exactly ONE detection path.
    -- =====================================================================

    describe("the single detection path", function()
        it("routes the channel gate through check_spell_immunity", function()
            local seen = {}
            local original = Spells.check_spell_immunity
            Spells.check_spell_immunity = function(tid, name, on_result)
                table.insert(seen, { unit_id = tid, spell_name = name })
                return original(tid, name, on_result)
            end
            finally(function()
                Spells.check_spell_immunity = original
            end)

            local caster = make_unit({ unit_id = "det_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local enemy = make_unit({ unit_id = "det_enemy", owner = "player2", max_health = 10 })

            Spells.play_spell("player1", "Twin Flames", { enemy })

            assert.are.equal(1, #seen, "the walk asks the primitive once per unit-id target")
            assert.are.equal(enemy, seen[1].unit_id)
            assert.are.equal("Twin Flames", seen[1].spell_name)
        end)

        it("routes the AoE gate through the same walk, under the resolver's own card name", function()
            local calls = spy_walk()
            local caster = make_unit({ unit_id = "det_aoe_caster", owner = "player1", position = { 20, 1, 20 } })
            activate(caster)
            give_spell("player1", "Cataclysmic Blast")
            make_unit({ unit_id = "det_aoe_victim", owner = "player2", max_health = 10, position = { 0, 1, 0 } })

            -- targets[1] is a bare POSITION, so the play_spell walk has nobody
            -- to ask; the second call is the resolver's own enumeration.
            Spells.play_spell("player1", "Cataclysmic Blast", { { 0, 1, 0 } })

            assert.are.equal(2, #calls, "one walk for the cast's targets, one for the blast's victims")
            assert.are.equal("Cataclysmic Blast", calls[1].spell_name)
            assert.are.equal("Cataclysmic Blast", calls[2].spell_name)
            assert.are.same({ "det_aoe_victim" }, calls[2].targets)
        end)

        it("routes the swift gate through the same walk", function()
            local calls = spy_walk()
            local caster = make_unit({ unit_id = "det_sw_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Somber Surrender")
            local src =
                make_unit({ unit_id = "det_sw_src", owner = "player1", max_health = 10, position = { 2, 1, 0 } })
            local ben = make_unit({
                unit_id = "det_sw_ben",
                owner = "player1",
                max_health = 10,
                health = 4,
                position = { 5, 1, 0 },
            })

            Spells.play_spell("player1", "Somber Surrender", { src, ben, 3 })

            assert.is_true(#calls >= 1, "the proactive swift branch runs the same walk")
            assert.are.equal("Somber Surrender", calls[1].spell_name)
        end)
    end)

    -- =====================================================================
    -- B. The CHANNEL gate, as reached from Spells.play_spell.
    -- =====================================================================

    describe("the channel gate (play_spell)", function()
        it("stays synchronous when no target has the skill", function()
            local caster = make_unit({ unit_id = "ch_sync_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local enemy = make_unit({ unit_id = "ch_sync_enemy", owner = "player2", max_health = 10 })

            local result = Spells.play_spell("player1", "Twin Flames", { enemy })

            assert.is_table(result, "an unprompted cast must still return synchronously")
            assert.is_true(result.valid)
            assert.is_nil(State.pending_decision)
            assert.are.equal(8, State.units[enemy].health)
        end)

        it("hands a FLAT victim list the COMPACTED array, ignorers dropped, order kept", function()
            -- TWO survivors, not one. With a single survivor the title's "order
            -- kept" claim was unobservable -- a one-element array is its own
            -- reverse, so reversing the walk's `kept` array left this green.
            -- The ignorer sits FIRST so compaction has to shift both survivors
            -- down, which is exactly where an order bug would show. Twin Flames'
            -- max_targets is 2, so both survivors still land.
            local calls = spy_resolver("multi_damage")
            local caster = make_unit({ unit_id = "ch_flat_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local immune = make_immune({ unit_id = "ch_flat_immune", owner = "player2", max_health = 10 })
            local normal = make_unit({ unit_id = "ch_flat_normal", owner = "player2", max_health = 10 })
            local normal2 = make_unit({ unit_id = "ch_flat_normal2", owner = "player2", max_health = 10 })
            local passed = { immune, normal, normal2 }

            Spells.play_spell("player1", "Twin Flames", passed)
            assert.are.equal("spell_immunity", State.pending_decision.type)
            State.resolve_decision({ ignore = true })

            assert.are.equal(1, #calls)
            assert.are.same({ normal, normal2 }, calls[1].targets, "compacted survivors, in the order passed")
            assert.is_not.equal(passed, calls[1].targets, "a flat list is COPIED, never the original table")
            assert.are.equal(10, State.units[immune].health)
            assert.are.equal(8, State.units[normal].health)
            assert.are.equal(8, State.units[normal2].health)
        end)

        it("voids the WHOLE resolver when an ANCHOR target ignores, but still runs the cast tail", function()
            local calls = spy_resolver("corpse_explosion")
            local caster = make_unit({ unit_id = "ch_anch_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Corpse Explosion")
            local cost = Spells.get_echo_cost("player1", "Corpse Explosion")
            local echo_before = State.players.player1.echo
            local anchor = make_immune({
                unit_id = "ch_anch_anchor",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            local bystander = make_unit({
                unit_id = "ch_anch_by",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
            })

            Spells.play_spell("player1", "Corpse Explosion", { anchor })
            State.resolve_decision({ ignore = true })

            assert.are.equal(0, #calls, "the resolver never runs at all — game_rules.md:537")
            assert.is_not_nil(State.units[anchor], "the anchor is NOT defeated")
            assert.are.equal(20, State.units[bystander].health, "no splash")
            -- The spell was still CAST.
            assert.are.equal(echo_before - cost, State.players.player1.echo)
            assert.are.same({ "Corpse Explosion" }, State.players.player1.discard)
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("hands an ANCHOR resolver its ORIGINAL array, by identity, when nobody ignores", function()
            local calls = spy_resolver("corpse_explosion")
            local caster = make_unit({ unit_id = "ch_anch2_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Corpse Explosion")
            local anchor = make_immune({
                unit_id = "ch_anch2_anchor",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            local passed = { anchor }

            Spells.play_spell("player1", "Corpse Explosion", passed)
            State.resolve_decision({ ignore = false })

            assert.are.equal(1, #calls)
            assert.are.equal(passed, calls[1].targets, "positional slots must not be renumbered by a copy")
            assert.is_nil(State.units[anchor], "declining leaves the normal effect intact")
        end)

        it("stands DOWN entirely for a delegating effect — no prompt named after the wrapper", function()
            local walk = spy_walk()
            local calls = spy_resolver("spell_plunder")
            local caster = make_unit({ unit_id = "ch_del_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Spell Plunder")
            State.players.player2.discard = { "Twin Flames" }
            local immune = make_immune({ unit_id = "ch_del_immune", owner = "player2", max_health = 10 })
            local passed = { "Twin Flames", immune }

            Spells.play_spell("player1", "Spell Plunder", passed)

            assert.are.equal(1, #calls)
            assert.are.equal(passed, calls[1].targets, "the delegating resolver gets its array untouched")
            -- The OUTER walk never ran. The nested cast raises the prompt under
            -- the name of the spell actually resolving.
            for _, c in ipairs(walk) do
                assert.is_not.equal("Spell Plunder", c.spell_name, "the wrapper must never title a prompt")
            end
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal("Twin Flames", State.pending_decision.context.spell_name)
        end)

        it("announces the ignorers in chat, by card name, in Yellow", function()
            local lines = capture_prints()
            local caster = make_unit({ unit_id = "ch_say_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local immune = make_immune({
                unit_id = "ch_say_immune",
                owner = "player2",
                card_name = "Twinblades Skirmisher",
                max_health = 10,
            })

            Spells.play_spell("player1", "Twin Flames", { immune })
            State.resolve_decision({ ignore = true })

            local line = find_line(lines, "(Spell Immunity)")
            assert.is_table(line, "the ignore must be announced")
            assert.are.equal("[Engine] Twinblades Skirmisher ignores Twin Flames (Spell Immunity)", line.msg)
            assert.are.equal("Yellow", line.colour)
        end)

        it("says nothing when nobody ignores", function()
            local lines = capture_prints()
            local caster = make_unit({ unit_id = "ch_quiet_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local immune = make_immune({ unit_id = "ch_quiet_immune", owner = "player2", max_health = 10 })

            Spells.play_spell("player1", "Twin Flames", { immune })
            State.resolve_decision({ ignore = false })

            assert.is_nil(find_line(lines, "(Spell Immunity)"))
        end)
    end)

    -- =====================================================================
    -- C. The SAME gate, as reached from Spell Recall (effects/skills.lua).
    --    Every assertion here mirrors one in section B; that is the whole
    --    argument for folding the two.
    -- =====================================================================

    describe("the channel gate (Spell Recall)", function()
        it("hands a FLAT victim list the COMPACTED array, ignorers dropped, order kept", function()
            -- Mirrors section B's flat-list spec exactly, including its TWO
            -- survivors: with one survivor the compacted array cannot show an
            -- order change, and this spec's whole job is to be the mirror.
            local calls = spy_resolver("multi_damage")
            State.players.player1.discard = { "Twin Flames" }
            local uid = make_recaller("player1")
            local immune = make_immune({ unit_id = "rc_flat_immune", owner = "player2", max_health = 10 })
            local normal = make_unit({ unit_id = "rc_flat_normal", owner = "player2", max_health = 10 })
            local normal2 = make_unit({ unit_id = "rc_flat_normal2", owner = "player2", max_health = 10 })
            local passed = { immune, normal, normal2 }

            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", passed }, function() end)
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal("Twin Flames", State.pending_decision.context.spell_name)
            State.resolve_decision({ ignore = true })

            assert.are.equal(1, #calls)
            assert.are.same({ normal, normal2 }, calls[1].targets)
            assert.is_not.equal(passed, calls[1].targets)
            assert.are.equal(10, State.units[immune].health)
            assert.are.equal(8, State.units[normal].health)
            assert.are.equal(8, State.units[normal2].health)
        end)

        it("voids the WHOLE resolver on an ANCHOR ignore, but still banishes", function()
            local calls = spy_resolver("corpse_explosion")
            State.players.player1.discard = { "Corpse Explosion" }
            local uid = make_recaller("player1")
            local anchor = make_immune({
                unit_id = "rc_anch_anchor",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            local bystander = make_unit({
                unit_id = "rc_anch_by",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
            })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Corpse Explosion", "player1", { anchor } }, function(r)
                result = r
            end)
            State.resolve_decision({ ignore = true })

            assert.are.equal(0, #calls)
            assert.is_not_nil(State.units[anchor])
            assert.are.equal(20, State.units[bystander].health)
            -- The recall still happened: discard -> banish, and the caller's
            -- completion still fired. Losing that tail strands the activation.
            assert.is_table(result)
            assert.is_true(result.valid)
            assert.are.equal(0, #State.players.player1.discard)
            assert.are.same({ "Corpse Explosion" }, State.players.player1.banish)
        end)

        it("hands an ANCHOR resolver its ORIGINAL array, by identity, when nobody ignores", function()
            local calls = spy_resolver("corpse_explosion")
            State.players.player1.discard = { "Corpse Explosion" }
            local uid = make_recaller("player1")
            local anchor = make_immune({
                unit_id = "rc_anch2_anchor",
                owner = "player1",
                max_health = 10,
                position = { 5, 1, 0 },
            })
            local passed = { anchor }

            APSkills.use_skill(uid, "Spell Recall", { "Corpse Explosion", "player1", passed }, function() end)
            State.resolve_decision({ ignore = false })

            assert.are.equal(1, #calls)
            assert.are.equal(passed, calls[1].targets)
            assert.is_nil(State.units[anchor])
        end)

        it("stands DOWN entirely for a delegating effect", function()
            local walk = spy_walk()
            local calls = spy_resolver("spell_plunder")
            State.players.player1.discard = { "Spell Plunder" }
            State.players.player2.discard = { "Twin Flames" }
            local uid = make_recaller("player1")
            local immune = make_immune({ unit_id = "rc_del_immune", owner = "player2", max_health = 10 })
            local passed = { "Twin Flames", immune }

            APSkills.use_skill(uid, "Spell Recall", { "Spell Plunder", "player1", passed }, function() end)

            assert.are.equal(1, #calls)
            assert.are.equal(passed, calls[1].targets)
            for _, c in ipairs(walk) do
                assert.is_not.equal("Spell Plunder", c.spell_name)
            end
        end)

        it("announces the ignorers with the same chat line as play_spell", function()
            local lines = capture_prints()
            State.players.player1.discard = { "Twin Flames" }
            local uid = make_recaller("player1")
            local immune = make_immune({
                unit_id = "rc_say_immune",
                owner = "player2",
                card_name = "Twinblades Skirmisher",
                max_health = 10,
            })

            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { immune } }, function() end)
            State.resolve_decision({ ignore = true })

            local line = find_line(lines, "(Spell Immunity)")
            assert.is_table(line)
            assert.are.equal("[Engine] Twinblades Skirmisher ignores Twin Flames (Spell Immunity)", line.msg)
            assert.are.equal("Yellow", line.colour)
        end)
    end)

    -- =====================================================================
    -- D. The AoE gate — NOT foldable. It has no anchor concept: its victims
    --    are the resolver's OWN enumeration, so every entry is a victim and
    --    "drop the ignorers, keep the rest" is the only shape there is.
    -- =====================================================================

    describe("the AoE gate (must stay separate)", function()
        it("drops only the ignoring bystander; the blast still hits the rest", function()
            -- The chat line is asserted HERE and not only in sections B/C/E,
            -- because the AoE gate is the one that keeps its OWN copy of the
            -- post-filter block -- it is deliberately not folded into
            -- `Spells.gate_channel_immunity`, so nothing else in this file
            -- covers its `Spells._announce_ignorers(...)` call. Without this,
            -- deleting that call left the whole suite green across all six
            -- seat-reachable AoE cards: the damage assertions below cannot see
            -- an announcement, and the player would silently never be told why
            -- a bystander shrugged off the blast.
            local lines = capture_prints()
            local caster = make_unit({ unit_id = "aoe_caster", owner = "player1", position = { 30, 1, 30 } })
            activate(caster)
            give_spell("player1", "Cataclysmic Blast")
            local immune = make_immune({
                unit_id = "aoe_immune",
                owner = "player2",
                card_name = "Twinblades Skirmisher",
                max_health = 20,
                position = { 0, 1, 0 },
            })
            local normal =
                make_unit({ unit_id = "aoe_normal", owner = "player2", max_health = 20, position = { 2, 1, 0 } })

            Spells.play_spell("player1", "Cataclysmic Blast", { { 0, 1, 0 } })
            assert.are.equal("spell_immunity", State.pending_decision.type)
            State.resolve_decision({ ignore = true })

            assert.are.equal(20, State.units[immune].health, "the ignorer takes nothing")
            assert.are.equal(15, State.units[normal].health, "the rest of the blast is unaffected")

            -- Same line, same colour as the channel gate (section B) and the
            -- swift gate (section E) -- that identity is the whole point of
            -- `Spells._announce_ignorers` being shared by all four gates.
            local line = find_line(lines, "(Spell Immunity)")
            assert.is_table(line, "the AoE ignore must be announced")
            assert.are.equal("[Engine] Twinblades Skirmisher ignores Cataclysmic Blast (Spell Immunity)", line.msg)
            assert.are.equal("Yellow", line.colour)
        end)

        it("gates the WHOLE victim list FIRST and damages SECOND", function()
            -- Interleaving (ask, damage, ask the next) would let a bystander be
            -- defeated by the splash while a later bystander's prompt is still
            -- parked in the single decision slot, making "was I even asked?"
            -- depend on the pairs() order of the enumeration. So: with two
            -- immune bystanders, NOTHING may have taken damage while the second
            -- prompt is still up.
            local caster = make_unit({ unit_id = "aoe_ord_caster", owner = "player1", position = { 30, 1, 30 } })
            activate(caster)
            give_spell("player1", "Cataclysmic Blast")
            local a = make_immune({ unit_id = "aoe_ord_a", owner = "player2", max_health = 20, position = { 0, 1, 0 } })
            local b = make_immune({ unit_id = "aoe_ord_b", owner = "player2", max_health = 20, position = { 2, 1, 0 } })

            Spells.play_spell("player1", "Cataclysmic Blast", { { 1, 1, 0 } })

            assert.are.equal("spell_immunity", State.pending_decision.type)
            State.resolve_decision({ ignore = false })

            -- The second prompt is up and no damage has been dealt yet.
            assert.is_table(State.pending_decision, "the second bystander must still be asked")
            assert.are.equal("spell_immunity", State.pending_decision.type)
            assert.are.equal(20, State.units[a].health, "gated first: no damage while a prompt is pending")
            assert.are.equal(20, State.units[b].health)

            State.resolve_decision({ ignore = false })
            -- S132: July 2026 FAQ p17, CATACLISMIC BLAST: "who decides the order
            -- in which the damage is dealt to each unit? A: The player who played
            -- the spell." -- after the gate, the caster picks the first victim.
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            assert.are.equal(20, State.units[a].health, "still nothing dealt before the pick")
            State.resolve_decision({ target_id = a })
            assert.are.equal(15, State.units[a].health)
            assert.are.equal(15, State.units[b].health)
        end)
    end)

    -- =====================================================================
    -- E. The swift gate — NOT foldable. VOID-OR-INTACT and POSITIONAL: it
    --    must never hand back the walk's COMPACTED array, which is exactly
    --    what the channel gate hands back for a flat list.
    -- =====================================================================

    describe("the swift gate (must stay separate)", function()
        it("hands back the ORIGINAL array by identity when nobody ignores", function()
            local seen
            local targets = { "a", "b", "c" }
            SpellsSwift.gate_swift_immunity({ effect = "sacrifice_heal" }, "Somber Surrender", targets, function(out)
                seen = out
            end)
            assert.are.equal(targets, seen, "never a copy — slot indices are the contract")
        end)

        it("VOIDS rather than compacting when a slot ignores", function()
            local src = make_immune({ unit_id = "sw_src", owner = "player1", max_health = 10, position = { 2, 1, 0 } })
            local ben = make_unit({
                unit_id = "sw_ben",
                owner = "player1",
                max_health = 10,
                health = 4,
                position = { 5, 1, 0 },
            })
            local calls = {}
            local original = SpellsSwift._swift_resolvers["sacrifice_heal"]
            SpellsSwift._swift_resolvers["sacrifice_heal"] = function(...)
                table.insert(calls, { ... })
            end
            finally(function()
                SpellsSwift._swift_resolvers["sacrifice_heal"] = original
            end)

            local caster = make_unit({ unit_id = "sw_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Somber Surrender")

            Spells.play_spell("player1", "Somber Surrender", { src, ben, 3 })
            assert.are.equal("spell_immunity", State.pending_decision.type)
            State.resolve_decision({ ignore = true })

            -- The channel gate would have called the resolver with {ben, 3},
            -- i.e. `ben` as the sacrifice and 3 as the beneficiary. The swift
            -- gate must not call it at all.
            assert.are.equal(0, #calls, "a compacted array here would re-point the effect")
            assert.are.equal(10, State.units[src].health)
            assert.are.equal(4, State.units[ben].health)
            -- The cast still happened.
            assert.are.same({ "Somber Surrender" }, State.players.player1.discard)
        end)

        it("announces the ignorer with the same chat line as the channel gate", function()
            local lines = capture_prints()
            local src = make_immune({
                unit_id = "sw_say_src",
                owner = "player1",
                card_name = "Twinblades Skirmisher",
                max_health = 10,
                position = { 2, 1, 0 },
            })
            local ben = make_unit({
                unit_id = "sw_say_ben",
                owner = "player1",
                max_health = 10,
                health = 4,
                position = { 5, 1, 0 },
            })
            local caster = make_unit({ unit_id = "sw_say_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Somber Surrender")

            Spells.play_spell("player1", "Somber Surrender", { src, ben, 3 })
            State.resolve_decision({ ignore = true })

            local line = find_line(lines, "(Spell Immunity)")
            assert.is_table(line)
            assert.are.equal("[Engine] Twinblades Skirmisher ignores Somber Surrender (Spell Immunity)", line.msg)
            assert.are.equal("Yellow", line.colour)
        end)
    end)

    -- =====================================================================
    -- F. The ResolutionStack leak. SPEC-FIRST — these failed before the fix.
    -- =====================================================================

    describe("ResolutionStack stranding", function()
        it("leaves no residue after a normal cast", function()
            local caster = make_unit({ unit_id = "rs_caster", owner = "player1" })
            activate(caster)
            give_spell("player1", "Twin Flames")
            local enemy = make_unit({ unit_id = "rs_enemy", owner = "player2", max_health = 10 })

            Spells.play_spell("player1", "Twin Flames", { enemy })

            assert.are.equal(0, ResolutionStack.depth(), "the cast pops its own frame")
        end)

        it("clear_stranded is a no-op on a clean stack and says nothing", function()
            local lines = capture_prints()
            assert.are.equal(0, ResolutionStack.clear_stranded("spec"))
            assert.is_nil(find_line(lines, "stranded resolution frame"))
        end)

        it("clear_stranded drops the frames and names them", function()
            local lines = capture_prints()
            ResolutionStack.push({ type = "spell", source_id = "Twin Flames", context = {} })
            ResolutionStack.push({ type = "swift", source_id = "Ward of Valcaris", context = {} })

            assert.are.equal(2, ResolutionStack.clear_stranded("spec boundary"))
            assert.are.equal(0, ResolutionStack.depth())

            local line = find_line(lines, "stranded resolution frame")
            assert.is_table(line, "a silent recovery is a leak nobody will ever diagnose")
            assert.is_truthy(string.find(line.msg, "spell:Twin Flames", 1, true))
            assert.is_truthy(string.find(line.msg, "swift:Ward of Valcaris", 1, true))
            assert.is_truthy(string.find(line.msg, "spec boundary", 1, true))
        end)

        it("recovers a stranded frame at the activation boundary", function()
            -- The leak: a throw inside a suspended resolver is swallowed by
            -- State.resolve_decision's pcall, so `resolver_done` — and its
            -- ResolutionStack.pop() — never runs. Ten of those and every
            -- reactive swift window is dead for the rest of the session.
            ResolutionStack.push({ type = "spell", source_id = "stranded", context = {} })
            assert.are.equal(1, ResolutionStack.depth())

            Events.fire("on_activation_end", { unit_id = "whoever" })

            assert.are.equal(0, ResolutionStack.depth(), "the boundary is the recovery point")
        end)

        it("recovers through a real Actions.end_activation, not just a bare event", function()
            local uid = make_unit({ unit_id = "rs_end_unit", owner = "player1" })
            activate(uid)
            ResolutionStack.push({ type = "spell", source_id = "stranded", context = {} })

            Actions.end_activation()

            assert.are.equal(0, ResolutionStack.depth())
        end)

        it("keeps reactive windows alive after MAX_DEPTH worth of leaks are cleared", function()
            for i = 1, ResolutionStack.MAX_DEPTH do
                ResolutionStack.push({ type = "spell", source_id = "leak" .. i, context = {} })
            end
            -- This is the dead state: every window short-circuits.
            local blocked = SpellsSwift.check_timing_window("spell_play", { player_key = "player1" })
            assert.is_false(blocked.responded)

            Events.fire("on_activation_end", { unit_id = "whoever" })

            assert.are.equal(0, ResolutionStack.depth())
            assert.is_true(ResolutionStack.push({ type = "spell", source_id = "fresh", context = {} }))
        end)
    end)
end)
