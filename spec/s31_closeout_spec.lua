-- S31 closeout: the two findings S31 knowingly shipped without regression cover.
--
-- BOTH FIXES LANDED WITH A MEASURED ZERO. Each build agent neutralised its own
-- change inside a scratchpad copy of lua/ + spec/ + .busted and re-ran the whole
-- suite from inside the copy: reverting the pre-cast gate left 4676/0, and
-- reverting all seven ownership guards left 4676/0. Nothing in the suite could
-- tell the fixed engine from the broken one. This file is that cover, and every
-- test below names the single-character mutation of lua/ it dies on.
--
-- FINDING 1 -- Phases._action_spell prompted BEFORE it checked legality.
--   A cast that Spells.can_play_spell would refuse still walked its whole
--   target_slots list first. Measured live 2026-08-17 with a channel already
--   played that activation: Dilemma of Fate raised its mode prompt AT THE
--   OPPONENT'S SEAT, took their answer, raised the caster's target prompt, took
--   that answer, and only then printed "already played a channel this
--   activation". The outcome was never wrong -- no echo moved, the card stayed
--   in hand -- but with `answered_by` slots the OPPONENT had been made to answer
--   an adversarial question about a cast that could not happen. The fix is a
--   pre-check at the top of Phases._action_spell, gated to first entry.
--
-- FINDING 2 -- seven resolvers enforced ownership only in the picker.
--   A `target_slots` entry's `filter` narrows what a SEAT may click. The
--   SCRIPTED door -- Spells.play_spell with a hand-built array -- walks no slot
--   and reaches the resolver with whatever it was handed. Stage 3's bot uses
--   that door, so does Spell Recall, so do the two nested cast doors. Seven
--   resolvers restated their own slot's side; this file drives that door.
--
-- 🔴 WHY EVERY GUARD TEST GOES THROUGH Spells.play_spell AND NOT THE PICKER.
-- Driving the picker cannot fail: the picker is the half that already worked.
-- The hand-built array is the entire hazard, so it is the entire fixture.
--
-- ⚠️ MEASURED, so nobody reads more into these tests than is there: a
-- resolver-side refusal still SPENDS the echo and still discards the card.
-- Spells.play_spell deducts before it dispatches, and all seven guards sit
-- inside the resolver. Verified by probe against the shipped file -- casting
-- Ravenous Swarm { ally, enemy } from 30 echo leaves 27 and puts the card in the
-- discard, guard or no guard. What the guards defend is the BOARD, and the board
-- is what these tests assert. The echo is deliberately not asserted here: a
-- later session that moves a guard ahead of the deduction is improving things,
-- and should not have to argue with this file about it.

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

describe("S31 closeout", function()
    ---Every printToAll message, in order.
    local said
    ---Every decision the engine RAISED, in order: {type, player_key}.
    ---
    ---🔴 RAISES, NOT THE END STATE. "no prompt was raised" and "no prompt is
    ---still up" are different claims, and only the first is the finding: the
    ---broken order raised the opponent's mode prompt, took the answer, raised
    ---the caster's, took that, and ended back at action_choose_action -- an end
    ---state indistinguishable from the fixed engine's.
    local raises
    ---How many times Bridge.release_spell_drop was called.
    local released
    ---Every Spells.play_spell dispatch, in order, once `spy_casts` is armed.
    local casts
    ---CARD_DB keys this test invented, cleared in after_each. The sibling specs
    ---for these cards leak theirs; a leaked synthetic card is exactly the
    ---fixture-shape defect this session had to repair in two other files.
    local db_keys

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

    ---Register a synthetic CARD_DB row and remember to remove it.
    ---@param name string
    ---@param row table
    ---@return string name
    local function db(name, row)
        CARD_DB[name] = row
        table.insert(db_keys, name)
        return name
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

    ---Record every Spells.play_spell dispatch and FORWARD it.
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

    ---@param dtype string
    ---@return number how many raises of that type
    local function raises_of(dtype)
        local n = 0
        for _, r in ipairs(raises) do
            if r.type == dtype then
                n = n + 1
            end
        end
        return n
    end

    ---@param pk string
    ---@return number how many raises addressed to that seat
    local function raises_at(pk)
        local n = 0
        for _, r in ipairs(raises) do
            if r.player_key == pk then
                n = n + 1
            end
        end
        return n
    end

    ---Answer whatever is on screen, the way a seat click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Is a +2 POW handler still bound to this unit?
    ---
    ---Rebounding Throw registers one on `on_compute_stat` and drops it with
    ---Events.off after the roll. Its ownership guard sits ABOVE that
    ---registration precisely so a refusal cannot strand it -- a stranded handler
    ---has no Events.off left to run and buffs that unit for the rest of the
    ---game. Firing the event is the only way to see it: the handler is
    ---anonymous and Events keys it by source_id, not by anything a test can read
    ---off the unit.
    ---@param unit_id string
    ---
    ---S53: the +2 now rides `pow_mod` (R-S52-5 -- +2 on both pows gave a crit
    ---+4), so this probes pow_hit (base 3) AND pow_mod (base 0) and sums them;
    ---probing pow_hit alone would read 3 with the handler stranded.
    ---@return number pow_hit + pow_mod a stat computation would see, base 3
    local function computed_pow(unit_id)
        local hit = { unit_id = unit_id, stat_name = "pow_hit", value = 3 }
        Events.fire("on_compute_stat", hit)
        local mod = { unit_id = unit_id, stat_name = "pow_mod", value = 0 }
        Events.fire("on_compute_stat", mod)
        return hit.value + mod.value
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

    ---@param unit_id string
    ---@param item_name string
    ---@return boolean
    local function carries(unit_id, item_name)
        return has_in(State.units[unit_id] and State.units[unit_id].attachments, item_name)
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
        raises = {}
        casts = {}
        db_keys = {}
        released = 0

        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Bridge is snapshot/restored by _tts_mock, so these cannot leak.
        -- WRAPPED, not stubbed: a bare stub would hide whether the dragged card
        -- was actually sent home.
        local real_release = Bridge.release_spell_drop
        Bridge.release_spell_drop = function()
            released = released + 1
            return real_release()
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would drop every entry anyway. Nothing in this file is about buttons.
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
        for _, name in ipairs(db_keys or {}) do
            CARD_DB[name] = nil
        end
        db_keys = {}
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    -- =========================================================
    -- FINDING 1 -- the pre-cast legality gate in Phases._action_spell
    -- =========================================================

    describe("finding 1 -- an illegal cast raises no prompt", function()
        ---The live scenario, rebuilt: a caster who has ALREADY played a channel
        ---this activation, holding Dilemma of Fate, with both an ally and an
        ---enemy on the board so every slot the walk would raise has a candidate.
        ---
        ---Dilemma of Fate is the card the finding was measured on, and MEASURED
        ---across lua/, the only shipped def carrying `answered_by` at all -- one
        ---occurrence of the field, on its slot 1. That is what makes the wasted
        ---prompt a cost rather than a cosmetic one: the seat that answered it
        ---was not the seat that cast.
        ---@param opts? table {second_channel?: boolean}
        ---@return string caster, string ally, string enemy
        local function seed_dilemma(opts)
            opts = opts or {}
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({ unit_id = "a1", owner = "player1", max_health = 20 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 20 })
            activate(caster)
            give_spell("player1", "Dilemma of Fate")
            if opts.second_channel then
                -- The exact live condition. can_play_spell reads this field and
                -- refuses with "already played a channel this activation"
                -- unless the activating unit has Dual Spell, which u1 does not.
                State.current_activation.channel_played = true
                State.current_activation.channels_played_from_hand = 1
            end
            -- Record RAISES, not just the end state.
            State._on_pending_decision = function(d)
                table.insert(raises, { type = d.type, player_key = d.player_key })
            end
            return caster, ally, enemy
        end

        it("asks the opponent nothing when the cast can never happen", function()
            seed_dilemma({ second_channel = true })
            -- The premise, measured rather than assumed: if Dual Spell or the
            -- channel bookkeeping ever changes shape this test would otherwise
            -- silently start measuring a LEGAL cast that raises prompts anyway.
            local pre = Spells.can_play_spell("player1", "Dilemma of Fate")
            assert.is_false(pre.valid)
            assert.are.equal("already played a channel this activation", pre.reason)

            Phases._action_spell("player1", "Dilemma of Fate", nil)

            -- 🔴 THE FINDING. Slot 1 is the opponent's mode prompt; on the
            -- broken order it was raised, answered, and only then discarded.
            assert.are.equal(0, raises_of("action_select_spell_slot_mode"), "no mode prompt may be raised at all")
            assert.are.equal(0, raises_of("action_select_spell_target"), "and no target prompt either")
            assert.are.equal(0, raises_at("player2"), "the opponent must not be addressed by an impossible cast")
            -- The seat is handed back rather than stranded.
            assert.are.equal(1, #raises, "exactly one raise: the caster's own action prompt")
            assert.are.equal("action_choose_action", raises[1].type)
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            -- Said loudly, and the reason is can_play_spell's own.
            assert.is_true(
                said_anything_about("Cannot cast Dilemma of Fate: already played a channel this activation"),
                "the refusal must name the card and the reason"
            )
            -- can_play_spell is PURE, so the cast costs nothing and the card is
            -- still holdable. A dragged card is flown home rather than left on
            -- the battlefield.
            assert.are.equal(30, State.players.player1.echo, "a refused cast spends nothing")
            assert.is_true(has_in(State.players.player1.hand, "Dilemma of Fate"), "and the card stays in hand")
            assert.are.equal(1, released, "a dragged card must be released, not stranded on the table")

            -- KILLING MUTATION (lua/phases.lua, the gate's own condition):
            --   `and Spells.can_play_spell then` -> `and Spells.can_play_spel then`
            -- One character deleted. The field is nil, the `and` is falsy, the
            -- whole pre-check is skipped -- i.e. exactly the pre-S31 engine.
            -- MEASURED: the mode prompt is then raised at player2 and this test
            -- reports 1 raise of action_select_spell_slot_mode where it wants 0.
        end)

        it("still walks a LEGAL cast's slots, and slot 1 still goes to the opponent", function()
            -- The boundary. A gate that refuses everything passes the test
            -- above; this is the half that goes red on it.
            seed_dilemma()

            Phases._action_spell("player1", "Dilemma of Fate", nil)

            assert.are.equal(1, raises_of("action_select_spell_slot_mode"), "the legal cast must still raise slot 1")
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "and it is still the OPPONENT who answers")
            assert.is_false(said_anything_about("Cannot cast"), "a legal cast must not be refused")
            assert.are.equal(0, released, "and its dragged card must stay captured while the walk runs")

            -- KILLING MUTATION (lua/phases.lua, inside the gate):
            --   `if pre and not pre.valid then` -> `if pre and not pre.valie then`
            -- One character. `pre.valie` is nil, `not nil` is true, so EVERY
            -- cast is refused. MEASURED: no slot is raised and the run ends at
            -- action_choose_action.
        end)

        it("a legal walked cast still reaches the resolver with its flattened array", function()
            local _, _, enemy = seed_dilemma()
            -- S273: the walk stops in front of the opponent's slot and casts with
            -- the answers so far (none); the paid cast resumes it and appends the
            -- rest IN PLACE. So the cast's targets table is kept by reference.
            local seen = nil
            local real = Spells.play_spell
            Spells.play_spell = function(pk, name, targets, done)
                seen = targets
                table.insert(casts, { pk = pk, card_name = name })
                return real(pk, name, targets, done)
            end

            Phases._action_spell("player1", "Dilemma of Fate", nil)
            answer({ card_name = "damage" }) -- slot 1, the opponent's mode choice
            answer({ target_id = enemy }) -- slot 2, the caster's victim

            -- 🔴 THE RE-ENTRY. _walk_target_slots hands Phases._action_spell the
            -- answers so far (S273: an EMPTY array marked as a deferred walk),
            -- which must fall past the gate and cast. A gate that fired on
            -- re-entry would re-walk or strand the cast.
            assert.are.equal(1, #casts, "the walk must dispatch exactly one cast")
            assert.are.same({ "damage", enemy }, seen, "flattened positionally, in slot order")
            assert.are.equal(16, State.units[enemy].health, "and the effect must land: 4 damage")
            assert.is_false(said_anything_about("Cannot cast"))

            -- KILLING MUTATION (lua/phases.lua, inside the gate):
            --   `if pre and not pre.valid then` -> `if pre and not pre.valie then`
            -- Same one character as above; here it reports 0 casts.
        end)

        it(
            "a cast that goes illegal DURING the walk is refused by play_spell's seam, not by a second pre-check",
            function()
                -- The gate is written as `(not targets or #targets == 0)` -- the
                -- SAME entry condition the two prompt branches use -- so it fires on
                -- FIRST entry only and the authoritative check on re-entry is
                -- play_spell's. This is the only scenario where the two are
                -- distinguishable: the state can_play_spell reads has to move
                -- mid-walk for the answers to arrive at an illegal cast.
                --
                -- ⚠️ NOT REACHABLE FROM A SEAT TODAY, and deliberately so. Nothing
                -- inside the walk mutates hand, echo, phase or activation -- that is
                -- exactly why the gate is sound. The hand is emptied here from the
                -- OUTSIDE, from the decision hook, to manufacture the one case that
                -- tells "first entry only" apart from "every entry".
                --
                -- S273: Rites of Healing, not Dilemma of Fate. Dilemma's walk now
                -- asks nothing before the payment (its opponent's slot commits the
                -- cast), so no Dilemma prompt can sit between the first entry and
                -- play_spell any more. Rites' two slots are the caster's own and
                -- are still asked before the payment.
                local _, ally = seed_dilemma()
                State.players.player1.hand = { "Rites of Healing" }
                State.units[ally].health = 10
                spy_casts()
                State._on_pending_decision = function(d)
                    table.insert(raises, { type = d.type, player_key = d.player_key })
                    if d.type == "action_select_spell_target" then
                        State.players.player1.hand = {}
                    end
                end

                Phases._action_spell("player1", "Rites of Healing", nil)
                answer({ card_name = "single" })
                answer({ target_id = ally })

                assert.are.equal(1, #casts, "the re-entry must still REACH play_spell")
                assert.is_true(
                    said_anything_about("Spell failed: card not in hand"),
                    "and be refused by play_spell's seam"
                )
                assert.is_false(said_anything_about("Cannot cast"), "the pre-check must not fire a second time")
                assert.are.equal(10, State.units[ally].health, "nothing lands either way")
                -- 🔴 AND THE SEAM'S OWN TEARDOWN, because this test is now the
                -- only thing holding it. MEASURED with a beacon on both
                -- branches over the WHOLE suite: the on_spell_done
                -- `not result.valid` block is reached exactly ONCE, here. The
                -- three "refusal seam" tests in spec/s29_stranded_spell_card_spec.lua
                -- that used to reach it now land in the pre-check instead --
                -- they still pass, they just measure a different branch.
                assert.are.equal(1, released, "the S29 stranded-card teardown must still run on this branch")

                -- KILLING MUTATION (lua/phases.lua, the gate's own condition):
                --   `(not targets or #targets == 0)` -> `(not targets or #targets >= 0)`
                -- One character (`=` -> `>`). The gate then fires on every entry:
                -- MEASURED (on Dilemma of Fate, before S273 moved its prompts past
                -- the payment), the re-entry is refused by the pre-check, "Cannot
                -- cast ...: card not in hand" is printed and play_spell is never
                -- reached (0 casts).
            end
        )
    end)

    -- =========================================================
    -- FINDING 2 -- resolver-side ownership guards
    -- =========================================================
    --
    -- Every test in this block drives Spells.play_spell with a hand-built array,
    -- because that is the door with no picker in front of it.
    --
    -- 🔴 TWO SHARED KILLING MUTATIONS, in `_side_ok` (lua/effects/spells.lua),
    -- one character each. MEASURED against this file, not estimated:
    --     `return unit.owner == player_key` -> `~=` (the ally arm)   reddens 15
    --     `return unit.owner ~= player_key` -> `==` (the enemy arm)  reddens 14
    -- ⚠️ AND THREE TESTS SURVIVE BOTH: the two Rites of Healing multi-mode
    -- tests and Dilemma of Fate's two-victim test. Inverting a side still
    -- REFUSES those arrays, just for the wrong entry, so a shared mutation
    -- cannot see them -- which is exactly why each of the three names a RANGE
    -- mutation of its own below. Every test in this block names an isolating
    -- mutation as well, so a single dead guard cannot hide behind six live ones.

    describe("finding 2 -- Trial of Stone", function()
        it("refuses an enemy in the ally slot, and nobody fights", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local e1 = make_unit({ unit_id = "e1", owner = "player2", max_health = 30, position = { 0, 1, 0 } })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", max_health = 30, position = { 1, 1, 0 } })
            activate(caster)
            give_spell("player1", "Trial of Stone")
            State.players.player1.deck = { "Filler A", "Filler B" }
            Combat._die_override = 20
            Combat._die_override_persist = true

            -- MEASURED with the guard neutralised: two of the OPPONENT'S OWN
            -- units fought each other (30 -> 28 and 30 -> 24) and the CASTER
            -- drew a card for it.
            Spells.play_spell("player1", "Trial of Stone", { e1, e2 })

            assert.are.equal(30, State.units[e1].health, "the opponent's units must not be made to fight")
            assert.are.equal(30, State.units[e2].health)
            assert.are.equal(2, #State.players.player1.deck, "and the caster must not draw off it")
            assert.is_true(said_anything_about("[Trial of Stone]"), "the scripted door has no HUD -- say it in chat")
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, trial_of_stone):
            --   `if not _side_ok(ally_id, player_key, "ally") then`
            --     -> `if not _side_ok(all_id, player_key, "ally") then`
            -- One character deleted from the identifier. `all_id` is nil, and
            -- _side_ok answers TRUE for anything that is not a live unit (its
            -- documented "absent is not wrong-sided" rule), so this guard alone
            -- goes dead while the other six stay live.
        end)

        it("refuses an ally in the enemy slot", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 30, position = { 0, 1, 0 } })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 30, position = { 1, 1, 0 } })
            activate(caster)
            give_spell("player1", "Trial of Stone")
            Combat._die_override = 20
            Combat._die_override_persist = true

            Spells.play_spell("player1", "Trial of Stone", { a1, a2 })

            assert.are.equal(30, State.units[a1].health, "your own two units must not be set on each other")
            assert.are.equal(30, State.units[a2].health)
            assert.is_true(said_anything_about("is not an enemy"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, trial_of_stone):
            --   `_side_ok(defender_id, player_key, "enemy")`
            --     -> `_side_ok(defende_id, player_key, "enemy")`
            -- One character deleted; nil id, guard dead, the ally slot's guard
            -- above it untouched.
        end)

        it("CONTROL: the correctly-sided pair still fights", function()
            -- A guard that refuses everything passes both tests above.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({
                unit_id = "a1",
                owner = "player1",
                max_health = 30,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/1", rng = 0, spd = 4, def = 3, hp = 30 },
            })
            local enemy = make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 5, pow = "4/1", rng = 0, spd = 4, def = 3, hp = 30 },
            })
            activate(caster)
            give_spell("player1", "Trial of Stone")
            Combat._die_override = 20
            Combat._die_override_persist = true

            Spells.play_spell("player1", "Trial of Stone", { ally, enemy })

            assert.is_true(State.units[enemy].health < 30, "the ally's attack must land")
            assert.is_true(State.units[ally].health < 30, "and the defender must strike back")
            assert.is_false(said_anything_about("[Trial of Stone]"), "a legal cast says nothing")

            -- KILLING MUTATION: `_side_ok`'s ally return,
            --   `return unit.owner == player_key` -> `return unit.owner ~= player_key`
            -- One character. Every correctly-sided ally is then refused.
        end)
    end)

    describe("finding 2 -- Rebounding Throw", function()
        ---An enemy thrower carrying an item, and a second enemy to shoot.
        ---@return string caster, string thrower, string victim, string item
        local function seed_enemy_thrower()
            local item = db("RT Probe Item", { card_type = "attachment", echo_cost = 1, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local thrower = make_unit({
                unit_id = "et1",
                owner = "player2",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            })
            local victim = make_unit({
                unit_id = "et2",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            EffectRegistry.equip_attachment(thrower, item)
            activate(caster)
            give_spell("player1", "Rebounding Throw")
            Combat._die_override = 18
            Combat._die_override_persist = true
            return caster, thrower, victim, item
        end

        it("refuses an enemy thrower, and does not deal their item into your hand", function()
            local _, thrower, victim, item = seed_enemy_thrower()

            -- MEASURED with the guard neutralised: the victim was shot 20 -> 15,
            -- the OPPONENT's item was stripped off their own unit, and it was
            -- inserted into the CASTER's hand (the tail inserts into
            -- State.players[player_key].hand, and player_key is the caster's).
            Spells.play_spell("player1", "Rebounding Throw", { thrower, victim, item })

            assert.are.equal(20, State.units[victim].health, "no shot may be fired")
            assert.is_true(carries(thrower, item), "the opponent keeps their own item")
            assert.is_false(has_in(State.players.player1.hand, item), "and it must not be laundered into your hand")
            assert.is_true(said_anything_about("is not your ally"))
            -- 🔴 THE REGISTRATION HAZARD. The guard sits ABOVE the Events.on
            -- that grants +2 POW; below it, a refusal would leave a live
            -- handler bound with no Events.off left to run.
            assert.are.equal(3, computed_pow(thrower), "a refused cast must strand no +2 POW handler")

            -- ISOLATING MUTATION (lua/effects/spells.lua, rebounding_throw):
            --   `_side_ok(ally_id, player_key, "ally")`
            --     -> `_side_ok(all_id, player_key, "ally")`
            -- One character deleted; that guard alone goes dead.
        end)

        it("refuses an ally in the victim slot", function()
            local item = db("RT Probe Item 2", { card_type = "attachment", echo_cost = 1, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local thrower = make_unit({
                unit_id = "a1",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            })
            local victim = make_unit({
                unit_id = "a2",
                owner = "player1",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            EffectRegistry.equip_attachment(thrower, item)
            activate(caster)
            give_spell("player1", "Rebounding Throw")
            Combat._die_override = 18
            Combat._die_override_persist = true

            Spells.play_spell("player1", "Rebounding Throw", { thrower, victim, item })

            assert.are.equal(20, State.units[victim].health, "you may not shoot your own unit with this")
            assert.is_true(carries(thrower, item), "and the item stays put")
            assert.is_true(said_anything_about("is not an enemy"))
            assert.are.equal(3, computed_pow(thrower), "a refused cast must strand no +2 POW handler")

            -- ISOLATING MUTATION (lua/effects/spells.lua, rebounding_throw):
            --   `_side_ok(target_id, player_key, "enemy")`
            --     -> `_side_ok(targe_id, player_key, "enemy")`
        end)

        it("CONTROL: your own thrower still throws, and the item comes back to you", function()
            local item = db("RT Probe Item 3", { card_type = "attachment", echo_cost = 1, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local thrower = make_unit({
                unit_id = "a1",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            })
            local victim = make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            EffectRegistry.equip_attachment(thrower, item)
            activate(caster)
            give_spell("player1", "Rebounding Throw")
            Combat._die_override = 18
            Combat._die_override_persist = true

            Spells.play_spell("player1", "Rebounding Throw", { thrower, victim, item })

            assert.is_true(State.units[victim].health < 20, "the shot must land")
            assert.is_false(carries(thrower, item), "the item leaves the thrower")
            assert.is_true(has_in(State.players.player1.hand, item), "and returns to its owner's hand")
            assert.is_false(said_anything_about("[Rebounding Throw]"))
            -- The +2 POW is dropped after the roll on the legal path too, so
            -- this control also fences the Events.off that the guard protects.
            assert.are.equal(3, computed_pow(thrower))

            -- KILLING MUTATIONS: EITHER `_side_ok` arm, one character each
            -- (`==` -> `~=` on the ally return, `~=` -> `==` on the enemy
            -- return). MEASURED: this control reddens on both.
        end)
    end)

    describe("finding 2 -- Shatter", function()
        it("refuses your own unit and breaks nothing", function()
            local item = db("Shatter Probe Shield", { card_type = "attachment", echo_cost = 1, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({ unit_id = "a1", owner = "player1", max_health = 10, position = { 0, 1, 0 } })
            EffectRegistry.equip_attachment(ally, item)
            activate(caster)
            give_spell("player1", "Shatter")

            -- MEASURED with the guard neutralised: the caster's own unit took
            -- 10 -> 8 and its own item was destroyed into its own discard.
            Spells.play_spell("player1", "Shatter", { ally, item })

            assert.are.equal(10, State.units[ally].health, "your own unit takes nothing")
            assert.is_true(carries(ally, item), "and keeps its gear")
            assert.is_false(has_in(State.players.player1.discard, item), "nothing reaches the discard")
            assert.is_true(said_anything_about("is not an enemy"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, shatter):
            --   `_side_ok(target_id, player_key, "enemy")`
            --     -> `_side_ok(targe_id, player_key, "enemy")`
        end)

        it("CONTROL: an enemy's gear still breaks", function()
            local item = db("Shatter Probe Shield 2", { card_type = "attachment", echo_cost = 1, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 10, position = { 0, 1, 0 } })
            EffectRegistry.equip_attachment(enemy, item)
            activate(caster)
            give_spell("player1", "Shatter")

            Spells.play_spell("player1", "Shatter", { enemy, item })

            assert.are.equal(8, State.units[enemy].health, "2 spell damage")
            assert.is_false(carries(enemy, item))
            assert.is_true(has_in(State.players.player2.discard, item), "to the ITEM OWNER's discard, not the caster's")
            assert.is_false(said_anything_about("[Shatter]"))

            -- KILLING MUTATION: `_side_ok`'s enemy return,
            --   `return unit.owner ~= player_key` -> `return unit.owner == player_key`
            -- One character. Every correctly-sided enemy is then refused.
        end)
    end)

    describe("finding 2 -- Rites of Healing", function()
        it("refuses to heal an enemy in single mode", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 15, health = 5 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            -- MEASURED with the guard neutralised: the OPPONENT's unit went
            -- 5 -> 15 for four of the caster's echo.
            Spells.play_spell("player1", "Rites of Healing", { "single", enemy })

            assert.are.equal(5, State.units[enemy].health, "you may not heal the opponent")
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, rites_of_healing,
            -- the "single" arm):
            --   `if not _side_ok(targets[2], player_key, "ally") then`
            --     -> `if not _side_ok(targets[3], player_key, "ally") then`
            -- One character. Index 3 is nil in a two-entry array, _side_ok
            -- answers true for a non-unit, and only this arm's guard dies.
        end)

        it("heals NOBODY in multi mode when one of the three is an enemy", function()
            -- 🔴 VALIDATE-THEN-HEAL. A single-pass guard would heal the allies
            -- listed BEFORE the bad entry and then refuse -- the half-applied
            -- state these guards exist to avoid. The ally is deliberately FIRST
            -- so a one-pass implementation goes red here and nowhere else.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, enemy, a2 })

            assert.are.equal(1, State.units[a1].health, "the ally listed BEFORE the bad entry must not be healed")
            assert.are.equal(1, State.units[enemy].health)
            assert.are.equal(1, State.units[a2].health)
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, rites_of_healing,
            -- the "multi" arm's VALIDATION loop only):
            --   `for i = 2, math.min(4, #targets) do`
            --     -> `for i = 2, math.min(2, #targets) do`
            -- One character. The range then stops before the enemy at index 3,
            -- nothing is refused, and all three are healed. Narrowing from the
            -- FRONT instead (`i = 3`) is the companion test's mutation, not
            -- this one's -- between them every index of the range is pinned.
            --
            -- AND THE STRUCTURE, measured rather than asserted: collapsing the
            -- two loops into one -- validate entry i, then heal entry i -- also
            -- reddens exactly this test and nothing else in the file (26 -> 25,
            -- a1 healed to 6 before the refusal). That is why the ally is
            -- listed FIRST here.
        end)

        it("heals nobody when the WRONG-SIDED entry is the last of the three", function()
            -- The companion to the test above. Between them, every index of the
            -- multi arm's validation range is load-bearing: this one dies if the
            -- range is narrowed from the FRONT, the one above if it is narrowed
            -- from the BACK or if the two passes are collapsed into one.
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 15, health = 1 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            Spells.play_spell("player1", "Rites of Healing", { "multi", enemy, a1, a2 })

            assert.are.equal(1, State.units[enemy].health)
            assert.are.equal(1, State.units[a1].health)
            assert.are.equal(1, State.units[a2].health)
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, rites_of_healing,
            -- the "multi" arm's VALIDATION loop only):
            --   `for i = 2, math.min(4, #targets) do`
            --     -> `for i = 3, math.min(4, #targets) do`
            -- One character. Index 2 -- the enemy -- is then never checked and
            -- all three are healed.
        end)

        it("CONTROL: three of your own allies are still healed 5 each", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local a1 = make_unit({ unit_id = "a1", owner = "player1", max_health = 15, health = 1 })
            local a2 = make_unit({ unit_id = "a2", owner = "player1", max_health = 15, health = 1 })
            local a3 = make_unit({ unit_id = "a3", owner = "player1", max_health = 15, health = 1 })
            activate(caster)
            give_spell("player1", "Rites of Healing")

            Spells.play_spell("player1", "Rites of Healing", { "multi", a1, a2, a3 })

            assert.are.equal(6, State.units[a1].health)
            assert.are.equal(6, State.units[a2].health)
            assert.are.equal(6, State.units[a3].health, "the LAST ally in range must be healed too")
            assert.is_false(said_anything_about("[Rites of Healing]"))

            -- KILLING MUTATION: `_side_ok`'s ally return,
            --   `return unit.owner == player_key` -> `return unit.owner ~= player_key`
        end)
    end)

    describe("finding 2 -- Pact of Demise", function()
        ---A basic ally and an elite enemy, engaged with each other.
        ---
        ---🔴 THE SWAPPED CROSS-SIDE ARRAY IS THE WHOLE HOLE, and it is narrower
        ---than "add an ownership check" sounds. MEASURED with the guards
        ---neutralised: a SAME-OWNER pair was already refused, and not by any
        ---side check -- two units with one owner are never
        ---Engagement.is_engaged_with, so the engagement clause caught them. What
        ---was NOT caught is { enemy_elite, own_basic }: the rank test compares
        ---rank[targets[2]] <= rank[targets[1]], so swapping the pair inverts it
        ---and launders a basic ally into an elite kill.
        ---@return string caster, string ally, string enemy
        local function seed_pact()
            db("Pact Probe Basic", { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} })
            db("Pact Probe Elite", { card_type = "unit", rank = "elite", echo_cost = 4, hp = 10, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20, position = { 9, 1, 9 } })
            local ally = make_unit({
                unit_id = "a1",
                owner = "player1",
                card_name = "Pact Probe Basic",
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "e1",
                owner = "player2",
                card_name = "Pact Probe Elite",
                position = { 0.5, 1, 0 },
            })
            activate(caster)
            give_spell("player1", "Pact of Demise")
            Engagement.update()
            return caster, ally, enemy
        end

        it("refuses the SWAPPED cross-side pair that used to defeat both", function()
            local _, ally, enemy = seed_pact()
            -- The premise, measured: they really are engaged, so the clause that
            -- catches same-owner pairs cannot be what refuses this one.
            assert.is_true(
                Engagement.is_engaged_with(ally, enemy),
                "the pair must be engaged for this to mean anything"
            )

            -- MEASURED with the guards neutralised: BOTH were defeated -- the
            -- caster's own basic traded for the opponent's elite, which the
            -- legally-ordered array is correctly refused for doing.
            Spells.play_spell("player1", "Pact of Demise", { enemy, ally })

            assert.is_not_nil(State.units[ally], "your own basic must survive")
            assert.is_not_nil(State.units[enemy], "and so must their elite")
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, pact_of_demise):
            --   `_side_ok(ally_id, player_key, "ally")`
            --     -> `_side_ok(all_id, player_key, "ally")`
            -- One character deleted; nil id, guard dead, both units die.
        end)

        it("refuses an ally in the enemy slot", function()
            db("Pact Probe Basic B", { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20, position = { 9, 1, 9 } })
            local a1 = make_unit({
                unit_id = "a1",
                owner = "player1",
                card_name = "Pact Probe Basic B",
                position = { 0, 1, 0 },
            })
            local a2 = make_unit({
                unit_id = "a2",
                owner = "player1",
                card_name = "Pact Probe Basic B",
                position = { 0.5, 1, 0 },
            })
            activate(caster)
            give_spell("player1", "Pact of Demise")
            Engagement.update()

            Spells.play_spell("player1", "Pact of Demise", { a1, a2 })

            assert.is_not_nil(State.units[a1], "a pact between two of your own units defeats neither")
            assert.is_not_nil(State.units[a2])
            -- ⚠️ NARROW ON PURPOSE. This pair was ALREADY refused before S31 --
            -- by the engagement clause, silently. What the guard adds here is
            -- that the seat is TOLD why, which is the whole point of a
            -- resolver-side refusal on a door with no HUD.
            assert.is_true(said_anything_about("is not an enemy"), "and now it says so instead of returning in silence")

            -- ISOLATING MUTATION (lua/effects/spells.lua, pact_of_demise):
            --   `_side_ok(enemy_id, player_key, "enemy")`
            --     -> `_side_ok(enem_id, player_key, "enemy")`
            -- One character deleted. The units still survive (the engagement
            -- clause still catches them), but the MESSAGE disappears -- which is
            -- exactly what this test's last assertion is for.
        end)

        it("CONTROL: your own basic still takes an engaged enemy basic with it", function()
            db("Pact Probe Basic C", { card_type = "unit", rank = "basic", echo_cost = 2, hp = 5, skills = {} })
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20, position = { 9, 1, 9 } })
            local ally = make_unit({
                unit_id = "a1",
                owner = "player1",
                card_name = "Pact Probe Basic C",
                position = { 0, 1, 0 },
            })
            local enemy = make_unit({
                unit_id = "e1",
                owner = "player2",
                card_name = "Pact Probe Basic C",
                position = { 0.5, 1, 0 },
            })
            activate(caster)
            give_spell("player1", "Pact of Demise")
            Engagement.update()

            Spells.play_spell("player1", "Pact of Demise", { ally, enemy })

            assert.is_nil(State.units[ally], "the sacrifice still happens")
            assert.is_nil(State.units[enemy], "and still takes the enemy with it")
            assert.is_false(said_anything_about("[Pact of Demise]"))

            -- KILLING MUTATIONS: EITHER `_side_ok` arm, one character each
            -- (`==` -> `~=` on the ally return, `~=` -> `==` on the enemy
            -- return). MEASURED: this control reddens on both.
        end)
    end)

    describe("finding 2 -- Dilemma of Fate", function()
        ---@return string caster, string ally, string enemy
        local function seed()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({ unit_id = "a1", owner = "player1", max_health = 20, health = 10 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 20, health = 20 })
            activate(caster)
            give_spell("player1", "Dilemma of Fate")
            return caster, ally, enemy
        end

        it("refuses to heal an enemy on the heal arm", function()
            local _, _, enemy = seed()
            State.units[enemy].health = 10

            -- 🔴 THE SIDE IS RELATIVE TO THE CASTER, NOT TO THE CHOOSER. The
            -- OPPONENT answers slot 1 and its labels are written from their
            -- side, but slot 2 carries no answered_by, so allies/enemies are the
            -- caster's -- as they are everywhere else in the engine.
            Spells.play_spell("player1", "Dilemma of Fate", { "heal", enemy })

            assert.are.equal(10, State.units[enemy].health, "the heal resolves on a unit the CASTER owns")
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, dilemma_of_fate,
            -- the "heal" arm):
            --   `if not _side_ok(targets[2], player_key, "ally") then`
            --     -> `if not _side_ok(targets[3], player_key, "ally") then`
        end)

        it("refuses to damage your own unit on the damage arm", function()
            local _, ally = seed()

            Spells.play_spell("player1", "Dilemma of Fate", { "damage", ally })

            assert.are.equal(10, State.units[ally].health, "the damage is dealt to units you do NOT own")
            assert.is_true(said_anything_about("is not an enemy"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, dilemma_of_fate,
            -- the "damage" arm's VALIDATION loop only):
            --   `for i = 2, math.min(3, #targets) do`
            --     -> `for i = 3, math.min(3, #targets) do`
            -- One character, on the first of the two loops. The single victim at
            -- index 2 is then never checked and takes its 4.
        end)

        it("damages NOBODY when only the second of two victims is yours", function()
            -- ⚠️ NOT AN ATOMICITY TEST, and the difference was measured rather
            -- than assumed. Unlike Rites of Healing -- whose second pass HEALS
            -- inside the loop, so collapsing the two reddens its test -- this
            -- arm's second loop only builds `list`, and the damage is applied
            -- once afterwards by a single apply_damage_seq. MEASURED: merging
            -- the two loops here leaves this file at 26/0. There is no
            -- half-applied state to defend on this card.
            --
            -- What IS load-bearing, and what this test pins, is that the
            -- validation range covers every index the collect loop reads. The
            -- enemy is listed FIRST so a range that stops one short still sees
            -- a legal entry, passes, and then damages both.
            local _, ally, enemy = seed()

            Spells.play_spell("player1", "Dilemma of Fate", { "damage", enemy, ally })

            assert.are.equal(20, State.units[enemy].health, "the legal victim listed first must not be damaged either")
            assert.are.equal(10, State.units[ally].health)
            assert.is_true(said_anything_about("is not an enemy"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, dilemma_of_fate,
            -- the "damage" arm's VALIDATION loop only):
            --   `for i = 2, math.min(3, #targets) do`
            --     -> `for i = 2, math.min(2, #targets) do`
            -- One character. Only the enemy at index 2 is checked, the caster's
            -- own unit at index 3 is collected unexamined, and both take 4.
        end)

        it("CONTROL: both arms still resolve on correctly-sided targets", function()
            local _, ally, enemy = seed()

            Spells.play_spell("player1", "Dilemma of Fate", { "heal", ally })
            assert.are.equal(18, State.units[ally].health, "heal 8")

            -- A second cast needs a fresh activation: one channel per activation.
            Actions.end_activation()
            local caster2 = make_unit({ unit_id = "u2", owner = "player1", max_health = 20 })
            activate(caster2)
            give_spell("player1", "Dilemma of Fate")

            Spells.play_spell("player1", "Dilemma of Fate", { "damage", enemy })
            assert.are.equal(16, State.units[enemy].health, "damage 4")
            assert.is_false(said_anything_about("[Dilemma of Fate]"))

            -- KILLING MUTATIONS: EITHER `_side_ok` arm, one character each
            -- (`==` -> `~=` on the ally return, `~=` -> `==` on the enemy
            -- return). MEASURED: this control reddens on both.
        end)
    end)

    describe("finding 2 -- Ravenous Swarm", function()
        ---@return string caster, string ally, string enemy
        local function seed()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local ally = make_unit({ unit_id = "a1", owner = "player1", max_health = 20 })
            local enemy = make_unit({ unit_id = "e1", owner = "player2", max_health = 20 })
            activate(caster)
            give_spell("player1", "Ravenous Swarm")
            return caster, ally, enemy
        end

        it("refuses the swapped array that dealt 4 to your own unit", function()
            local _, ally, enemy = seed()

            -- MEASURED with the guards neutralised: { ally, enemy } dealt 4 to
            -- the CASTER's unit (20 -> 16) and 2 to the opponent's (20 -> 18),
            -- every unit alive, no message printed, full echo spent. This card's
            -- own def header names it as the clean control for the whole class.
            Spells.play_spell("player1", "Ravenous Swarm", { ally, enemy })

            assert.are.equal(20, State.units[ally].health, "your own unit takes nothing")
            assert.are.equal(20, State.units[enemy].health, "and the order is not quietly honoured either")
            assert.is_true(said_anything_about("is not an enemy"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, ravenous_swarm):
            --   `_side_ok(enemy_id, player_key, "enemy")`
            --     -> `_side_ok(enem_id, player_key, "enemy")`
            -- One character deleted; nil id, that guard dead, 4 damage lands on
            -- the caster's own ally.
        end)

        it("refuses an enemy in the ally slot", function()
            local caster = make_unit({ unit_id = "u1", owner = "player1", max_health = 20 })
            local e1 = make_unit({ unit_id = "e1", owner = "player2", max_health = 20 })
            local e2 = make_unit({ unit_id = "e2", owner = "player2", max_health = 20 })
            activate(caster)
            give_spell("player1", "Ravenous Swarm")

            Spells.play_spell("player1", "Ravenous Swarm", { e1, e2 })

            assert.are.equal(20, State.units[e1].health, "6 damage across two enemies is not what this card does")
            assert.are.equal(20, State.units[e2].health)
            assert.is_true(said_anything_about("is not your ally"))

            -- ISOLATING MUTATION (lua/effects/spells.lua, ravenous_swarm):
            --   `_side_ok(ally_id, player_key, "ally")`
            --     -> `_side_ok(all_id, player_key, "ally")`
        end)

        it("CONTROL: the correctly-ordered array still deals 4 and 2", function()
            local _, ally, enemy = seed()

            Spells.play_spell("player1", "Ravenous Swarm", { enemy, ally })

            assert.are.equal(16, State.units[enemy].health, "4 to the enemy")
            assert.are.equal(18, State.units[ally].health, "2 to the ally")
            assert.is_false(said_anything_about("[Ravenous Swarm]"))

            -- KILLING MUTATIONS: EITHER `_side_ok` arm, one character each
            -- (`==` -> `~=` on the ally return, `~=` -> `==` on the enemy
            -- return). MEASURED: this control reddens on both.
        end)
    end)
end)
