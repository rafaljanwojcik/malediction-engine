-- S35 Stage A, step 5 — micro-guards 5c + 5d, and the four S31 fence gaps.
--
-- 5c — Rites of Healing multi-arm DUPLICATE refusal (session owner's ruling:
--   refuse the whole cast pre-mutation, NOT silent dedupe). "Up to three allies
--   EACH recover 5" prints distinctness; through the SCRIPTED door a hand-built
--   { "multi", a1, a1, a2 } healed a1 twice. The seat can never compose this:
--   a Rites multi cast routes only through the SPELL picker
--   (onSpellTargetClick), which ignores a click on an already-picked unit
--   unconditionally (main.lua:1721-1725) and re-paints only the unpicked
--   (main.lua:1744-1748) — the two SKILL accumulate pickers dedupe only
--   under ctx.distinct (Onslaught stacks repeats deliberately), but no
--   Rites cast routes through them — so the guard is scripted-door-only,
--   the same closeout class as the S31 §7b ownership guards.
--
-- 5d — Decree of Valcaris card-kind guard. The replacement slot's card_filter
--   was the ONLY thing between the scripted door and a deleted ally: the
--   resolver never asked what KIND of card it was handed. Measured in S31
--   (spells.lua def comment): dispatching { ally, "Scout's Boots" } removed the
--   ally, consumed the Boots, deployed NOTHING and printed nothing.
--
-- S31 FENCE GAPS (docs/progress/phase_2r.md §7b) — four widening mutations the
--   suite could not see. Re-measured 2026-09-05 against this tree (5095 specs):
--   every one of the four still ran 5095/0. All four were still open; each test
--   below names the mutation it dies under.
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

describe("S35 step 5 — micro-guards and the S31 fence gaps", function()
    ---Every printToAll message, in order.
    local said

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

    ---@param opts table
    ---@return string unit_id
    local function make_unit(opts)
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---Put a unit's owner into a legal activation.
    ---@param unit_id string
    local function activate(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---Hand the caster the card and the echo a legal cast needs.
    ---@param player_key string
    ---@param card_name string
    local function give_spell(player_key, card_name)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = 30
    end

    ---@param player_key string
    ---@param card_name string
    ---@return boolean
    local function hand_has(player_key, card_name)
        for _, c in ipairs(State.players[player_key].hand) do
            if c == card_name then
                return true
            end
        end
        return false
    end

    ---@return number
    local function count_units()
        local n = 0
        for _ in pairs(State.units) do
            n = n + 1
        end
        return n
    end

    ---Read a resolver's body out of lua/effects/spells.lua — the source-scan
    ---mechanism s33_mutation_fixes_spec.lua established for lua/phases.lua.
    ---@param effect string the _resolvers key
    ---@return string block source from the resolver's opening line to the next
    local function resolver_block(effect)
        local fh = io.open("lua/effects/spells.lua", "r")
        assert.is_not_nil(fh, "could not read lua/effects/spells.lua")
        local src = fh:read("*a")
        fh:close()
        local open = src:find('_resolvers["' .. effect .. '"]', 1, true)
        assert.is_not_nil(open, "no resolver named " .. effect)
        local close = src:find('_resolvers["', open + 1, true)
        assert.is_not_nil(close, effect .. " is the last resolver -- the scan needs a new end anchor")
        return src:sub(open, close - 1)
    end

    ---@param haystack string
    ---@param needle string plain text, no patterns
    ---@return number occurrences
    local function count_plain(haystack, needle)
        local n, idx = 0, 1
        while true do
            local s, e = haystack:find(needle, idx, true)
            if not s then
                return n
            end
            n = n + 1
            idx = e + 1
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

        said = {}

        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only (no TTS objects); nothing in this file is
        -- about buttons. Bridge is snapshot/restored by _tts_mock.
        Bridge.show_spell_target_buttons = function() end
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge.move_card_to_hand = function()
            return true
        end
        Bridge.move_card_to_discard = function()
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =========================================================
    -- 5c — Rites of Healing refuses a duplicated ally
    -- =========================================================

    describe("5c -- Rites of Healing duplicate ids", function()
        it("refuses the WHOLE multi cast when the same ally is listed twice", function()
            -- 🔴 THE RULING: refusal, not dedupe. A silent dedupe would be a
            -- half-shape — "heal what I meant, not what I said" — and the
            -- validate-then-heal structure exists to refuse those whole.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            -- MEASURED before the guard: a1 healed TWICE (1 -> 11), a2 once.
            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, a1, a2 })

            assert.are.equal(1, State.units[a1].health, "the duplicated ally must not be healed at all")
            assert.are.equal(1, State.units[a2].health, "the cast is refused WHOLE -- the clean entry heals nothing")
            assert.is_true(said_anything_about("is listed twice"), "the refusal must say why")

            -- ISOLATING MUTATION (lua/effects/spells.lua, rites_of_healing,
            -- the "multi" arm's validation loop): delete the `seen[tid]`
            -- refusal branch. MEASURED 2026-09-05: exactly this test reddens
            -- (5101/1 across the suite). The dedupe-not-refuse implementation
            -- also dies here, on BOTH assertions (each ally healed once, 6/6).
        end)

        it("CONTROL: a duplicate BEYOND the read range does not refuse the cast", function()
            -- The resolver's own arity doctrine: "the range checked is the
            -- range each arm actually reads. Checking beyond it would let an
            -- entry the resolver never touches refuse the whole cast." A dup
            -- parked at index 5 is never read by either pass, so it may not
            -- trip the seen-set either.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            local a3 = make_unit({ unit_id = "a3", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, a2, a3, a1 })

            assert.are.equal(6, State.units[a1].health)
            assert.are.equal(6, State.units[a2].health)
            assert.are.equal(6, State.units[a3].health)
            assert.is_false(said_anything_about("[Rites of Healing]"))
        end)
    end)

    -- =========================================================
    -- 5d — Decree of Valcaris refuses a non-unit replacement
    -- =========================================================

    describe("5d -- Decree of Valcaris card-kind guard", function()
        it("refuses to deploy a named ATTACHMENT in the ally's place", function()
            -- Real cards, deliberately (a synthetic row tests code against
            -- itself): Scout's Boots is a BASIC attachment, so the rank clause
            -- cannot stop it — only the kind can.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({
                unit_id = "dv_ally",
                owner = "player1",
                card_name = "Cabra Mauler",
                position = { 3, 1, 3 },
            })
            activate(caster)
            give_spell("player1", "Decree of Valcaris")
            table.insert(State.players.player1.hand, "Scout's Boots")
            local units_before = count_units()

            -- MEASURED before the guard (S31, def comment in spells.lua): the
            -- ally left State.units, its card landed in hand, the Boots were
            -- consumed, NO unit was deployed, and nothing was printed. The
            -- board was simply one ally down.
            Spells.play_spell("player1", "Decree of Valcaris", { ally, "Scout's Boots" })

            assert.is_not_nil(State.units[ally], "the ally was deleted for a replacement that can never deploy")
            assert.are.equal("Cabra Mauler", State.units[ally].card_name)
            assert.is_true(hand_has("player1", "Scout's Boots"), "the named attachment must not be consumed")
            assert.is_false(hand_has("player1", "Cabra Mauler"), "the ally's card must not be returned to hand")
            assert.are.equal(units_before, count_units(), "no unit may appear or disappear")

            -- ISOLATING MUTATION (lua/effects/spells.lua, decree_of_valcaris):
            -- delete the `card_type ~= "unit"` guard. MEASURED 2026-09-05:
            -- exactly this test reddens (5101/1 across the suite). Inverting
            -- it to `~= "attachment"` instead reddens SEVEN — that guard
            -- refuses every legitimate unit replacement (the control below,
            -- the sibling Decree specs) while still waving the Boots through.
        end)

        it("CONTROL: a real unit replacement still resolves", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({
                unit_id = "dv_ally",
                owner = "player1",
                card_name = "Cabra Mauler",
                position = { 3, 1, 3 },
            })
            activate(caster)
            give_spell("player1", "Decree of Valcaris")
            table.insert(State.players.player1.hand, "Arcane Sentinel")

            Spells.play_spell("player1", "Decree of Valcaris", { ally, "Arcane Sentinel" })

            assert.is_nil(State.units[ally], "the ally must return to hand")
            assert.is_true(hand_has("player1", "Cabra Mauler"))
            assert.is_false(hand_has("player1", "Arcane Sentinel"), "the replacement leaves the hand")
            local deployed = nil
            for _, u in pairs(State.units) do
                if u.card_name == "Arcane Sentinel" then
                    deployed = u
                end
            end
            assert.is_not_nil(deployed, "the replacement must actually deploy")
        end)
    end)

    -- =========================================================
    -- S31 fence gap 1 — _side_ok's absent-is-not-wrong-sided fall-open
    -- =========================================================

    describe("fence gap 1 -- _side_ok answers true for an absent unit", function()
        it("skips, rather than refuses, a multi-heal entry that is no longer a live unit", function()
            -- The documented contract (spells.lua, "ABSENT IS NOT WRONG-SIDED"):
            -- a target defeated between pick and dispatch passes the side check
            -- and the heal pass's own `State.units[...]` test skips it. The
            -- compaction keeps unknown strings (`Spells._filter_immune_targets`
            -- keeps any entry that is not a live unit), so the ghost reaches
            -- the resolver intact.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, "dv_ghost", a2 })

            assert.are.equal(6, State.units[a1].health, "the ally BEFORE the absent entry heals")
            assert.are.equal(6, State.units[a2].health, "and the ally BEHIND it heals too")
            assert.is_false(said_anything_about("[Rites of Healing]"), "an absent entry is not a refusal")

            -- KILLING MUTATION (lua/effects/spells.lua, _side_ok):
            --   `if not unit then return true end` -> `return false`
            -- Measured 2026-09-05 WITHOUT this test: the whole 5095-spec suite
            -- stayed green under that mutation. With it, the validation pass
            -- refuses the ghost and neither ally heals.
        end)
    end)

    -- =========================================================
    -- S31 fence gaps 2-4 — the widened loop bounds
    -- =========================================================

    describe("fence gaps 2-4 -- both passes read the SAME bounded range", function()
        -- 🔴 WHY THESE ARE SOURCE SCANS AND NOT BEHAVIOR. The three widening
        -- mutations (phase_2r.md §7b: rites validation `for i = 2, 4`, rites
        -- heal `for i = 2, 4`, dilemma damage validation `for i = 2, 3`) are
        -- BEHAVIORALLY EQUIVALENT today, each alone: the widened iterations
        -- only ever see nil entries, `_side_ok` answers true for nil by the
        -- documented absent-is-not-wrong-sided contract, and the heal/collect
        -- passes guard `targets[i]` themselves. Measured 2026-09-05: each
        -- widening alone left 5095/0. No behavioral spec can go red under an
        -- equivalent mutant — the real assertion is the SET RELATIONSHIP
        -- (both passes read the identical `math.min`-capped range), which is
        -- what the widenings break and what a source scan can pin. The DANGER
        -- is pairwise: widened bounds plus any future `_side_ok` tightening
        -- refuses legal casts (that pair kills the spell-immunity
        -- partial-ignore test) — so the bound text is load-bearing even while
        -- each widening alone is invisible. Same mechanism as
        -- s33_mutation_fixes_spec's scan of lua/phases.lua.

        it("rites_of_healing bounds BOTH multi passes with math.min(4, #targets)", function()
            local block = resolver_block("rites_of_healing")
            assert.are.equal(
                2,
                count_plain(block, "for i = 2, math.min(4, #targets) do"),
                "the multi arm's validation and heal passes must BOTH read `for i = 2, math.min(4, #targets)`"
                    .. " -- a widened or drifted bound reads entries the arm does not own"
            )
            -- (gaps 2 and 3: widening EITHER loop to `for i = 2, 4` drops the
            -- count to 1 and dies here.)
        end)

        it("dilemma_of_fate bounds BOTH damage passes with math.min(3, #targets)", function()
            local block = resolver_block("dilemma_of_fate")
            assert.are.equal(
                2,
                count_plain(block, "for i = 2, math.min(3, #targets) do"),
                "the damage arm's validation and collect passes must BOTH read `for i = 2, math.min(3, #targets)`"
            )
            -- (gap 4: widening the validation loop to `for i = 2, 3` drops the
            -- count to 1 and dies here.)
        end)
    end)
end)
